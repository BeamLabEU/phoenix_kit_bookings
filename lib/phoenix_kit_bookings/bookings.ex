defmodule PhoenixKitBookings.Bookings do
  @moduledoc """
  Booking lifecycle: create (race-proof), confirm, cancel — plus holds,
  waitlist, unit auto-assignment, pricing, and the queries that feed
  pickers and admin lists.

  ## Double-booking protection

  `Engine.validate_request/5` is pure and advisory. `create_booking/4`
  therefore re-runs it **inside a transaction that locks the service row**
  (`FOR UPDATE`): concurrent requests serialize, each re-reads the active
  occupancy (bookings + unexpired holds) and re-validates, so the last
  seat can only be taken once. When the service has a provider, ALL of
  that provider's services are locked in uuid order (deadlock-safe), and
  the provider's other bookings block the request absolutely. The locked
  read is also what the status, the signup policy and the approval rule are
  judged from: the caller's struct is as old as the page that holds it.

  ## Lifecycle

  `pending` (services with `require_approval` — RSVP-style) → `confirmed`
  → `cancelled`. Pending bookings HOLD capacity. A cancellation frees
  capacity immediately, emails the customer, and notifies open waitlist
  entries for the freed dates (notify-all-first-to-book). A transition is
  one conditional UPDATE on the stored status, so a stale page cannot repeat
  it or bring back what another session cancelled.

  ## Live updates

  Every booking mutation broadcasts `{:bookings_changed, service_uuid}` on
  both `service_topic(service_uuid)` and `admin_topic/0`. A hold taken or
  released goes to the service topic only: the admin list shows no holds.
  Minimal payload.
  """

  import Ecto.Query

  alias PhoenixKitBookings.{Activity, Engine, Notifier, PriceOptions, Pricing}
  alias PhoenixKitBookings.{RegularSlots, Services}
  alias PhoenixKitBookings.Schemas.{Booking, Event, Hold, PriceOption, Service, Unit}
  alias PhoenixKitBookings.Schemas.WaitlistEntry
  alias PhoenixKitBookings.Workers.ReminderWorker

  @admin_topic "phoenix_kit_bookings:bookings"

  # How long a public visitor's picked slot stays reserved while they
  # fill in the details form.
  @hold_ttl_seconds 5 * 60

  @service_unavailable "This service is not currently bookable"
  @no_unit_free "No single unit is free for the whole stay"
  @already_cancelled "This booking is already cancelled"
  @total_too_large "The total is larger than a booking can hold"
  # total_price is NUMERIC(12,2).
  @max_total Decimal.new("9999999999.99")

  def admin_topic, do: @admin_topic

  @doc "Per-service PubSub topic — public pickers subscribe to exactly one."
  def service_topic(service_uuid), do: "phoenix_kit_bookings:service:#{service_uuid}"

  # ── Queries ──────────────────────────────────────────────────────────

  @doc """
  Lists bookings for the admin, by when they start. Options: `:service_uuid`,
  `:service_uuids`, `:status`, `:upcoming` (from today, site frame),
  `:order` (`:asc` default, soonest first; `:desc` for a list that reaches
  into the past, so the limit cuts the oldest), `:limit` (default 200).
  """
  def list_bookings(opts \\ []) do
    limit = Keyword.get(opts, :limit, 200)

    from(b in Booking, limit: ^limit)
    |> order_bookings(Keyword.get(opts, :order, :asc))
    |> maybe_filter_service(opts[:service_uuid])
    |> maybe_filter_services(opts[:service_uuids])
    |> maybe_filter_status(opts[:status])
    |> maybe_filter_upcoming(opts[:upcoming])
    |> repo().all()
  end

  # A timed and a dated booking sort on one line: a date reads as its midnight.
  defp order_bookings(query, direction) when direction in [:asc, :desc] do
    from(b in query,
      order_by: [
        {^direction, fragment("COALESCE(?, ?::timestamptz)", b.starts_at, b.starts_on)},
        desc: b.inserted_at
      ]
    )
  end

  defp maybe_filter_service(query, nil), do: query
  defp maybe_filter_service(query, uuid), do: from(b in query, where: b.service_uuid == ^uuid)

  defp maybe_filter_services(query, nil), do: query

  defp maybe_filter_services(query, uuids) when is_list(uuids),
    do: from(b in query, where: b.service_uuid in ^uuids)

  defp maybe_filter_status(query, nil), do: query
  defp maybe_filter_status(query, status), do: from(b in query, where: b.status == ^status)

  defp maybe_filter_upcoming(query, true) do
    today = Engine.today()
    now = DateTime.utc_now()

    from(b in query, where: b.ends_at > ^now or b.ends_on > ^today)
  end

  defp maybe_filter_upcoming(query, _), do: query

  @doc "Fetches a booking by UUID; nil on miss or forged id."
  def get_booking(uuid) do
    repo().get(Booking, uuid)
  rescue
    Ecto.Query.CastError -> nil
  end

  @doc """
  Active (pending + confirmed) bookings of a service that overlap the
  given window. `window` is `{from_utc, until_utc}` or
  `{:dates, from, until}`, both exclusive-end.
  """
  def list_active_overlapping(service_uuid, {%DateTime{} = from, %DateTime{} = until}) do
    from(b in Booking,
      where: b.service_uuid == ^service_uuid,
      where: b.status in ["pending", "confirmed"],
      where: b.starts_at < ^until and b.ends_at > ^from
    )
    |> repo().all()
  end

  def list_active_overlapping(service_uuid, {:dates, %Date{} = from, %Date{} = until}) do
    from(b in Booking,
      where: b.service_uuid == ^service_uuid,
      where: b.status in ["pending", "confirmed"],
      where: b.starts_on < ^until and b.ends_on > ^from
    )
    |> repo().all()
  end

  @doc """
  The full occupancy the validator sees: active bookings PLUS unexpired
  holds (mapped to pseudo-bookings), minus `opts[:exclude_hold]` (the
  caller's own hold). This is what pickers and the locked create both
  consume, so a held slot greys out everywhere.
  """
  def list_occupancy(service_uuid, window, opts \\ []) do
    list_active_overlapping(service_uuid, window) ++
      (service_uuid
       |> list_active_holds_overlapping(window, opts[:exclude_hold])
       |> Enum.map(&hold_to_pseudo_booking/1))
  end

  @doc """
  Booking counts per status — powers the admin filter tabs.
  `opts[:service_uuids]` restricts to visible services (own-only admins).
  """
  def count_by_status(opts \\ []) do
    from(b in Booking, group_by: b.status, select: {b.status, count(b.uuid)})
    |> maybe_filter_services(opts[:service_uuids])
    |> repo().all()
    |> Map.new()
  end

  # ── Create ───────────────────────────────────────────────────────────

  @doc """
  Creates a booking of `service` for the validated `range`.

  `range`: `{starts_at_utc, ends_at_utc}` or `{:dates, starts_on, ends_on}`
  — must match the service's `time_unit` (the engine rejects a mismatch).

  `customer_attrs`: name / email / phone / notes (the only cast fields).

  Options: `:user_uuid` (REQUIRED when `signup_policy` is
  `"login_required"`), `:source` (`"public"` default | `"admin"`),
  `:actor_uuid`, `:hold_uuid` (the caller's own hold — excluded from the
  capacity check and consumed on success), `:notify` (see below),
  `:now`/`:today` (test injection), `:price_option_uuid` (a
  `PriceOption` of this service; see below).

  ## Price options

  `price_option_uuid:` books at that option's rate. The option must belong to
  the service and be active, and — unless `source` is `"admin"` — the
  customer (`user_uuid`) must be entitled to it
  (`PriceOptions.entitled?/2`), judged inside the lock. Otherwise the result
  is `{:error, :price_option_unavailable, message}` and nothing is booked.
  A blank value means the service's own price.

  ## Regular slots

  A booking that falls into an active `RegularSlot` of somebody else is
  created as usual and flagged: `metadata["regular_slot_conflicts"]` lists
  the slots, `bookings.regular_slot_conflict` is logged and the owner is
  emailed. It never blocks.

  On success the booking carries the computed `total_price`/`currency`
  (priced services) and an auto-assigned `unit_uuid` (unit-tracked
  services); the confirmation email + reminder job fire best-effort.

  ## `:notify`

  `true` by default. `notify: false` creates the booking without telling
  the customer: no confirmation email and no reminder job. It exists for
  callers that are not a customer booking for themselves — an importer
  loading existing reservations (which would otherwise mail every one of
  those customers and schedule reminders for them), or an operator
  entering a booking taken by phone. It is a server-side option only;
  nothing on the public flow sets it.

  Everything else is unchanged by it: validation, capacity, pricing, the
  activity log and the PubSub broadcast. A caller that wants reminders
  but not the confirmation can pass `notify: false` and then call
  `PhoenixKitBookings.Workers.ReminderWorker.schedule/2` itself.

  Returns `{:ok, booking}`, `{:error, %Ecto.Changeset{}}` or
  `{:error, reason_atom, message}`.
  """
  def create_booking(%Service{} = service, range, customer_attrs, opts \\ []) do
    user_uuid = Keyword.get(opts, :user_uuid)
    source = Keyword.get(opts, :source, "public")

    with :ok <- policy_gate(service, user_uuid, source),
         {:ok, changeset} <- build_changeset(service, range, customer_attrs, user_uuid, source) do
      insert_locked(service, range, changeset, opts)
    end
  end

  # A disabled module takes no bookings from its public pages (the pages
  # themselves 404 — `Web.PublicGate`); admins still can.
  defp policy_gate(service, user_uuid, "public" = source) do
    if PhoenixKitBookings.enabled?(),
      do: service_gate(service, user_uuid, source),
      else: {:error, :service_unavailable, @service_unavailable}
  end

  defp policy_gate(service, user_uuid, source), do: service_gate(service, user_uuid, source)

  defp service_gate(service, user_uuid, source) do
    cond do
      service.status != "active" and source != "admin" ->
        {:error, :service_unavailable, @service_unavailable}

      # Display-only services show availability; the site takes no bookings.
      service.bookable_online == false and source == "public" ->
        {:error, :service_unavailable, @service_unavailable}

      service.signup_policy == "login_required" and is_nil(user_uuid) and source != "admin" ->
        {:error, :login_required, "Please log in to book this service"}

      true ->
        :ok
    end
  end

  defp initial_status(%Service{require_approval: true}, source) when source != "admin",
    do: "pending"

  defp initial_status(%Service{}, _source), do: "confirmed"

  defp build_changeset(service, range, customer_attrs, user_uuid, source) do
    changeset =
      %Booking{}
      |> Booking.customer_changeset(customer_attrs)
      |> Booking.stamp_changeset(service.uuid, range, [
        {:status, initial_status(service, source)},
        {:source, source},
        {:user_uuid, user_uuid}
      ])

    if changeset.valid? do
      {:ok, changeset}
    else
      {:error, %{changeset | action: :insert}}
    end
  end

  defp insert_locked(service, range, changeset, opts) do
    result =
      repo().transaction(fn ->
        locked_service = lock_and_gate(service, opts)
        option = resolve_price_option!(locked_service, opts)
        prune_expired_holds(locked_service.uuid)

        units = Services.list_active_units(locked_service.uuid)
        effective = effective_service(locked_service, units)
        rules = Services.list_rules(locked_service.uuid)
        window = conflict_window(effective, range)

        occupancy =
          list_occupancy(locked_service.uuid, window, exclude_hold: opts[:hold_uuid])

        extra_events = provider_blocking_events(effective, range)

        booking =
          effective
          |> Engine.validate_request(
            rules,
            range,
            occupancy,
            Keyword.take(opts, [:now, :today]) ++ [extra_events: extra_events]
          )
          |> insert_validated(
            changeset,
            effective,
            units,
            range,
            Keyword.put(opts, :price_option, option)
          )

        {booking, locked_service}
      end)

    case result do
      {:ok, {booking, locked_service}} ->
        after_create(booking, locked_service, opts)
        {:ok, booking}

      {:error, {:changeset, cs}} ->
        {:error, cs}

      {:error, {:rejected, reason, message}} ->
        {:error, reason, message}
    end
  end

  # The gate again, on the row as it stands under the lock: `service` is as old
  # as the page holding it, and a visitor can type for minutes while the service
  # is deactivated, trashed, deleted or moved behind a login.
  defp lock_and_gate(service, opts) do
    user_uuid = Keyword.get(opts, :user_uuid)
    source = Keyword.get(opts, :source, "public")

    with %Service{} = locked <- lock_service_tree(service),
         :ok <- policy_gate(locked, user_uuid, source) do
      locked
    else
      nil -> repo().rollback({:rejected, :service_unavailable, @service_unavailable})
      {:error, reason, message} -> repo().rollback({:rejected, reason, message})
    end
  end

  # Locks the service row — and, when a provider is attached, ALL the
  # provider's service rows in uuid order so cross-service provider
  # conflicts serialize without deadlocks. Nil when the row is gone.
  defp lock_service_tree(%Service{provider_uuid: nil} = service) do
    repo().one(from(s in Service, where: s.uuid == ^service.uuid, lock: "FOR UPDATE"))
  end

  defp lock_service_tree(%Service{provider_uuid: provider_uuid} = service) do
    from(s in Service,
      where: s.provider_uuid == ^provider_uuid or s.uuid == ^service.uuid,
      order_by: [asc: s.uuid],
      lock: "FOR UPDATE"
    )
    |> repo().all()
    |> Enum.find(&(&1.uuid == service.uuid))
  end

  @price_option_unavailable "That price option is not available to you"

  # The option the customer sent, judged on the row read under the lock: it
  # must be this service's, active, and (outside the admin) one the customer
  # is entitled to. Blank = the service's own price.
  defp resolve_price_option!(service, opts) do
    case Keyword.get(opts, :price_option_uuid) do
      blank when blank in [nil, ""] ->
        nil

      option_uuid ->
        with %PriceOption{active: true} = option <-
               PriceOptions.get_option(service.uuid, option_uuid),
             true <-
               Keyword.get(opts, :source, "public") == "admin" or
                 PriceOptions.entitled?(option, Keyword.get(opts, :user_uuid)) do
          option
        else
          _ ->
            repo().rollback({:rejected, :price_option_unavailable, @price_option_unavailable})
        end
    end
  end

  # Unit-tracked services derive capacity from their active unit count.
  defp effective_service(service, []), do: service
  defp effective_service(service, units), do: %{service | seats: length(units)}

  # Runs inside the locked transaction — rollback carries the outcome out.
  defp insert_validated(:ok, changeset, effective, units, range, opts) do
    option = opts[:price_option]
    priced = Pricing.apply_option(effective, option)
    unit_uuid = pick_unit!(units, effective, range)

    total = Pricing.total(priced, range) |> check_total!()

    changeset =
      changeset
      |> Ecto.Changeset.change(
        status: initial_status(effective, Ecto.Changeset.get_field(changeset, :source)),
        unit_uuid: unit_uuid,
        total_price: total,
        currency: if(priced.price, do: priced.currency),
        price_option_uuid: option && option.uuid
      )
      |> flag_regular_slots(effective.uuid, range)

    case repo().insert(changeset) do
      {:ok, booking} ->
        consume_hold(opts[:hold_uuid])
        booking

      {:error, cs} ->
        repo().rollback({:changeset, cs})
    end
  end

  defp insert_validated({:error, reason, message}, _changeset, _eff, _units, _range, _opts) do
    repo().rollback({:rejected, reason, message})
  end

  # A price × a long range can exceed the column; that is a refusal, not a
  # database error.
  defp check_total!(nil), do: nil

  defp check_total!(%Decimal{} = total) do
    if Decimal.compare(total, @max_total) == :gt,
      do: repo().rollback({:rejected, :total_too_large, @total_too_large}),
      else: total
  end

  # Somebody else's usual time: book it anyway, but say so on the row.
  defp flag_regular_slots(changeset, service_uuid, range) do
    booker = %{
      user_uuid: Ecto.Changeset.get_field(changeset, :user_uuid),
      email: Ecto.Changeset.get_field(changeset, :customer_email)
    }

    case RegularSlots.conflicts(service_uuid, range, booker) do
      [] ->
        changeset

      slots ->
        metadata = Ecto.Changeset.get_field(changeset, :metadata) || %{}

        Ecto.Changeset.put_change(
          changeset,
          :metadata,
          Map.put(metadata, "regular_slot_conflicts", RegularSlots.conflict_metadata(slots))
        )
    end
  end

  # With active units every booking gets one: capacity is counted per date
  # (or per moment), but a unit has to be free for the WHOLE range, so a stay
  # can pass capacity (room A taken night 1, room B night 2) with no single
  # room for both nights. That is a full service, not a unit-less booking.
  defp pick_unit!([], _service, _range), do: nil

  defp pick_unit!(units, service, range) do
    pick_unit(units, service, range) ||
      repo().rollback({:rejected, :at_capacity, @no_unit_free})
  end

  @doc """
  Whether `range` can be given one unit for its whole length: true for a
  service without active units (its capacity pools), else whether some active
  unit is not taken by an active booking anywhere in the range. Advisory, like
  the picker's other checks: `create_booking/4` decides under the lock.
  """
  def unit_available?(%Service{} = service, range) do
    case Services.list_active_units(service.uuid) do
      [] -> true
      units -> pick_unit(units, service, range) != nil
    end
  end

  # The first (by name) active unit not taken by an active booking, nil when
  # each is taken somewhere in the range. Legacy bookings without a unit
  # consume capacity but no unit.
  defp pick_unit(units, service, range) do
    occupied =
      service.uuid
      |> list_active_overlapping(unit_window(service, range))
      |> Enum.map(& &1.unit_uuid)
      |> Enum.reject(&is_nil/1)
      |> MapSet.new()

    Enum.find_value(units, fn %Unit{} = unit ->
      if MapSet.member?(occupied, unit.uuid), do: nil, else: unit.uuid
    end)
  end

  # A booking holds its unit for as long as the capacity check counts it: the
  # buffers widen the booking (`Engine.bookings_to_events/3`), the request stays
  # as asked. A narrower window hands a room over before its cleaning time is
  # up; a wider one finds no free unit where capacity said there was one.
  defp unit_window(service, {%DateTime{} = from, %DateTime{} = until}) do
    {DateTime.add(from, -service.buffer_after * 60, :second),
     DateTime.add(until, service.buffer_before * 60, :second)}
  end

  defp unit_window(_service, {:dates, _from, _until} = window), do: window

  @doc """
  The provider's bookings on its OTHER services that overlap `range`
  (UTC `{from, until}`, widened here by the service's buffers), as
  absolutely blocking events (`Engine.blocking_events/2`): a person can't
  be in two places. `[]` for a provider-less or dated service. The locked
  create passes them to the validator; the public picker and its advisory
  check read the same, so a provider-busy slot is never offered.
  """
  def provider_blocking_events(%Service{provider_uuid: nil}, _range), do: []
  def provider_blocking_events(%Service{time_unit: unit}, _range) when unit != "minutes", do: []

  def provider_blocking_events(%Service{} = service, {%DateTime{} = from, %DateTime{} = until}) do
    # The lib widens the REQUEST by the buffers before it compares, so the read
    # has to reach as far, or a neighbour inside the buffer is never seen.
    from = DateTime.add(from, -service.buffer_before * 60, :second)
    until = DateTime.add(until, service.buffer_after * 60, :second)

    sibling_uuids =
      from(s in Service,
        where: s.provider_uuid == ^service.provider_uuid and s.uuid != ^service.uuid,
        where: s.status != "trashed",
        select: s.uuid
      )
      |> repo().all()

    case sibling_uuids do
      [] ->
        []

      uuids ->
        from(b in Booking,
          where: b.service_uuid in ^uuids,
          where: b.status in ["pending", "confirmed"],
          where: b.starts_at < ^until and b.ends_at > ^from
        )
        |> repo().all()
        |> Engine.blocking_events()
    end
  end

  def provider_blocking_events(_service, _range), do: []

  # The window of existing occupancy the validator needs. Each side pads
  # by BOTH buffers: the request expands by its own buffer on that side
  # AND a neighboring booking expands toward the request by the opposite
  # buffer (`Engine.bookings_to_events/2` pre-expands events).
  defp conflict_window(service, {%DateTime{} = starts_at, %DateTime{} = ends_at}) do
    pad = (service.buffer_before + service.buffer_after) * 60

    {DateTime.add(starts_at, -pad, :second), DateTime.add(ends_at, pad, :second)}
  end

  defp conflict_window(_service, {:dates, starts_on, ends_on}), do: {:dates, starts_on, ends_on}

  defp after_create(booking, service, opts) do
    log_and_broadcast(booking, "bookings.booking_created", opts)
    warn_regular_slot_conflict(booking, service, opts)
    # Like the conflict warning, this goes to the owner, so a quiet create
    # (`notify: false`, the customer's mail) still sends it.
    if booking.status == "pending", do: Notifier.approval_requested(booking, service)

    if notify?(opts) do
      Notifier.booking_created(booking, service)
      ReminderWorker.schedule(booking, service)
    end
  end

  # The owner hears about it even on a quiet create: `notify: false` silences
  # the CUSTOMER's mail, and this one goes to the owner.
  defp warn_regular_slot_conflict(
         %Booking{metadata: %{"regular_slot_conflicts" => [_ | _] = c}} = booking,
         service,
         opts
       ) do
    Activity.log("bookings.regular_slot_conflict",
      actor_uuid: opts[:actor_uuid] || booking.user_uuid,
      resource_type: "booking",
      resource_uuid: booking.uuid,
      metadata: %{"service_uuid" => booking.service_uuid, "slots" => length(c)}
    )

    Notifier.regular_slot_conflict(booking, service, c)
  end

  defp warn_regular_slot_conflict(_booking, _service, _opts), do: :ok

  # ── Events ───────────────────────────────────────────────────────────

  @event_unavailable "This event is not taking sign-ups"
  @event_full "This event is fully booked"
  @service_full "The service is fully booked at the event's time"

  @doc """
  Books one seat at a scheduled `event`: an ordinary booking of the event's
  service, stamped with `event_uuid`, for the event's times.

  Race-proof like `create_booking/4`: the service row (and its provider's)
  and the event row are locked, and the seats are counted under the lock.
  The service's availability rules do not apply — the event is its own
  availability — but its status, signup policy and approval rule do.
  Capacity is `event.capacity`, or the service's when nil. The total is
  `event.price`, or the service's price for the event's length.

  Options as `create_booking/4` (`:user_uuid`, `:source`, `:actor_uuid`,
  `:notify`, `:now`). Errors: `:event_unavailable` (cancelled, started or
  gone), `:at_capacity`, plus the policy reasons.
  """
  def create_event_booking(%Event{} = event, customer_attrs, opts \\ []) do
    user_uuid = Keyword.get(opts, :user_uuid)
    source = Keyword.get(opts, :source, "public")
    range = {event.starts_at, event.ends_at}

    with %Service{} = service <- Services.get_service(event.service_uuid),
         :ok <- policy_gate(service, user_uuid, source),
         {:ok, changeset} <- build_changeset(service, range, customer_attrs, user_uuid, source) do
      insert_event_locked(
        event,
        service,
        Ecto.Changeset.put_change(changeset, :event_uuid, event.uuid),
        opts
      )
    else
      nil -> {:error, :event_unavailable, @event_unavailable}
      other -> other
    end
  end

  defp insert_event_locked(event, service, changeset, opts) do
    now = Keyword.get(opts, :now, DateTime.utc_now())

    result =
      repo().transaction(fn ->
        locked_service = lock_and_gate(service, opts)

        locked_event =
          lock_open_event!(event, locked_service, now, Keyword.get(opts, :source, "public"))

        range = {locked_event.starts_at, locked_event.ends_at}
        total = locked_event |> event_total(locked_service, range) |> check_total!()

        # The times come from the row under lock too: the caller's struct
        # may predate a reschedule, and the price is judged on this range.
        changeset
        |> Ecto.Changeset.change(
          starts_at: DateTime.truncate(locked_event.starts_at, :second),
          ends_at: DateTime.truncate(locked_event.ends_at, :second),
          status: initial_status(locked_service, Ecto.Changeset.get_field(changeset, :source)),
          total_price: total,
          currency: if(total, do: locked_service.currency)
        )
        |> flag_regular_slots(locked_service.uuid, range)
        |> repo().insert()
        |> case do
          {:ok, booking} -> {booking, locked_service}
          {:error, cs} -> repo().rollback({:changeset, cs})
        end
      end)

    case result do
      {:ok, {booking, locked_service}} ->
        after_create(booking, locked_service, opts)
        {:ok, booking}

      {:error, {:changeset, cs}} ->
        {:error, cs}

      {:error, {:rejected, reason, message}} ->
        {:error, reason, message}
    end
  end

  # The event row under lock: open, and with a seat left.
  defp lock_open_event!(event, locked_service, now, source) do
    locked_event =
      repo().one(from(e in Event, where: e.uuid == ^event.uuid, lock: "FOR UPDATE"))

    # The caller's struct named the service; an event moved since then is
    # not this service's to sell.
    unless locked_event && locked_event.service_uuid == locked_service.uuid &&
             (locked_event.public or source == "admin") && event_open?(locked_event, now) do
      repo().rollback({:rejected, :event_unavailable, @event_unavailable})
    end

    capacity = locked_event.capacity || Services.effective_seats(locked_service)

    taken = event_seats_taken(locked_event.uuid)

    if taken >= capacity do
      repo().rollback({:rejected, :at_capacity, @event_full})
    end

    if service_full_for_event?(
         locked_service,
         locked_event,
         taken + 1
       ) do
      repo().rollback({:rejected, :at_capacity, @service_full})
    end

    locked_event
  end

  @doc """
  Whether `seats` of the event (its sign-ups after this one, or the
  bookings a move brings along) do NOT fit beside the service's other
  bookings and holds at the busiest moment of the event: the event's seats
  count against the service's capacity like any booking. False for an
  event that ignores the service's capacity
  (`Event.ignore_service_capacity?/1`), for one whose own capacity is
  larger than the service's seats (it plainly brings its own room), and for
  a day/night service. Called
  under the service lock by the sign-up and by `Events.update_event/3` for
  a moved event.
  """
  def service_full_for_event?(%Service{} = service, %Event{} = event, seats_needed) do
    seats = Services.effective_seats(service)

    if Event.ignore_service_capacity?(event) or service.time_unit != "minutes" or
         own_room?(event, seats) do
      false
    else
      window = conflict_window(service, {event.starts_at, event.ends_at})

      taken =
        service.uuid
        |> list_occupancy(window)
        |> Enum.reject(&(&1.event_uuid == event.uuid))
        |> peak_overlap(window)

      taken + seats_needed > seats
    end
  end

  defp own_room?(%Event{capacity: capacity}, seats), do: is_integer(capacity) and capacity > seats

  # The most rows that overlap one instant of the window.
  defp peak_overlap(rows, {from, until}) do
    rows
    |> Enum.flat_map(fn %{starts_at: s, ends_at: e} ->
      [{max_dt(s, from), 1}, {min_dt(e, until), -1}]
    end)
    |> Enum.sort_by(fn {at, delta} -> {DateTime.to_unix(at, :microsecond), delta} end)
    |> Enum.reduce({0, 0}, fn {_at, delta}, {current, peak} ->
      current = current + delta
      {current, max(current, peak)}
    end)
    |> elem(1)
  end

  defp max_dt(a, b), do: if(DateTime.compare(a, b) == :lt, do: b, else: a)
  defp min_dt(a, b), do: if(DateTime.compare(a, b) == :gt, do: b, else: a)

  defp event_total(%Event{price: nil}, service, range), do: Pricing.total(service, range)
  defp event_total(%Event{price: price}, _service, _range), do: Decimal.round(price, 2)

  defp event_open?(%Event{status: "scheduled", starts_at: starts_at}, now),
    do: DateTime.compare(starts_at, now) == :gt

  defp event_open?(_event, _now), do: false

  @doc "Seats taken at an event (pending + confirmed bookings)."
  def event_seats_taken(event_uuid) do
    from(b in Booking,
      where: b.event_uuid == ^event_uuid and b.status in ["pending", "confirmed"],
      select: count(b.uuid)
    )
    |> repo().one()
  end

  @doc "Seats taken per event, for a list of event uuids."
  def event_seats_taken_map(event_uuids) when is_list(event_uuids) do
    from(b in Booking,
      where: b.event_uuid in ^event_uuids and b.status in ["pending", "confirmed"],
      group_by: b.event_uuid,
      select: {b.event_uuid, count(b.uuid)}
    )
    |> repo().all()
    |> Map.new()
  end

  # ── Lifecycle ────────────────────────────────────────────────────────

  @doc """
  Approves a pending booking (capacity was already held).

  `notify: false` skips the approval email; see `create_booking/4`.
  """
  def confirm_booking(%Booking{} = booking, opts \\ []) do
    booking
    |> transition(["pending"], Booking.status_changes("confirmed"))
    |> case do
      {:ok, _} = result -> result
      :stale -> {:error, :not_pending, "This booking is no longer waiting for approval"}
    end
    |> tap_lifecycle("bookings.booking_confirmed", opts, &Notifier.booking_confirmed/2)
  end

  @doc """
  Cancels a pending or confirmed booking; frees capacity immediately.

  `notify: false` skips the cancellation email to THIS booking's customer
  (see `create_booking/4`). It deliberately does not silence the waitlist:
  those are other people who asked to be told when these dates free up,
  and a quiet cancellation still frees them.
  """
  def cancel_booking(booking, opts \\ [])

  def cancel_booking(%Booking{status: status} = booking, opts)
      when status in ["pending", "confirmed"] do
    booking
    |> transition(["pending", "confirmed"], Booking.status_changes("cancelled", opts))
    |> case do
      {:ok, _} = result -> result
      :stale -> {:error, :not_cancellable, @already_cancelled}
    end
    |> tap_lifecycle("bookings.booking_cancelled", opts, &Notifier.booking_cancelled/2)
    |> tap_waitlist()
  end

  def cancel_booking(%Booking{} = _booking, _opts),
    do: {:error, :not_cancellable, @already_cancelled}

  @doc false
  # For `Events`: cancels every active booking of an event in ONE statement,
  # inside the caller's transaction (which holds the event row), so the
  # event's status and its bookings commit together and no sign-up can slip
  # in between. Returns the cancelled rows for `announce_cancelled/2`.
  def cancel_event_bookings(event_uuid, opts) do
    now = DateTime.truncate(DateTime.utc_now(), :second)

    {_n, rows} =
      from(b in Booking,
        where: b.event_uuid == ^event_uuid and b.status in ["pending", "confirmed"],
        select: b
      )
      |> repo().update_all(set: [{:updated_at, now} | Booking.status_changes("cancelled", opts)])

    rows
  end

  @doc false
  # The after-commit half of a cancellation made by `cancel_event_bookings/2`:
  # activity, broadcast, the customer's mail (unless `notify: false`) and the
  # waitlist — what `cancel_booking/2` does after its own UPDATE. With
  # `broadcast: false` the caller broadcasts once for the whole batch
  # (`Events` does, per service, after cancelling an event).
  def announce_cancelled(%Booking{} = booking, opts) do
    {:ok, booking}
    |> tap_lifecycle("bookings.booking_cancelled", opts, &Notifier.booking_cancelled/2)
    |> tap_waitlist()
  end

  # One conditional UPDATE: the status is checked and changed in the same
  # statement, so of two writers exactly one wins, and a struct read before
  # another session moved the booking cannot move it back.
  defp transition(%Booking{uuid: uuid}, from_statuses, changes) do
    now = DateTime.truncate(DateTime.utc_now(), :second)

    query =
      from(b in Booking,
        where: b.uuid == ^uuid and b.status in ^from_statuses,
        select: b
      )

    case repo().update_all(query, set: [{:updated_at, now} | changes]) do
      {1, [booking]} -> {:ok, booking}
      {0, []} -> :stale
    end
  end

  @doc """
  Whether a CUSTOMER may still self-cancel: active, upcoming, and outside
  the service's `cancel_notice` window (admins cancel unrestricted).
  """
  def cancellable_by_customer?(%Booking{status: status}, _service)
      when status not in ["pending", "confirmed"],
      do: false

  def cancellable_by_customer?(%Booking{starts_at: %DateTime{} = starts_at}, %Service{} = service) do
    cutoff = DateTime.add(starts_at, -service.cancel_notice * 60, :second)
    DateTime.compare(DateTime.utc_now(), cutoff) == :lt
  end

  def cancellable_by_customer?(%Booking{starts_on: %Date{} = starts_on}, %Service{} = service) do
    days_notice = div(service.cancel_notice + 1439, 1440)
    Date.compare(Engine.today(), Date.add(starts_on, -days_notice)) == :lt
  end

  def cancellable_by_customer?(_booking, _service), do: false

  # ── Holds ────────────────────────────────────────────────────────────

  @doc """
  Reserves the picked range for #{div(@hold_ttl_seconds, 60)} minutes
  while the visitor fills the details form. Advisory (created after the
  advisory validation passed) — the locked create is still the authority.
  """
  def create_hold(%Service{} = service, range, opts \\ []) do
    ttl = Keyword.get(opts, :ttl_seconds, @hold_ttl_seconds)

    attrs =
      case range do
        {%DateTime{} = starts_at, %DateTime{} = ends_at} ->
          %{
            starts_at: DateTime.truncate(starts_at, :second),
            ends_at: DateTime.truncate(ends_at, :second)
          }

        {:dates, starts_on, ends_on} ->
          %{starts_on: starts_on, ends_on: ends_on}
      end

    %Hold{service_uuid: service.uuid}
    |> Ecto.Changeset.change(
      Map.put(
        attrs,
        :expires_at,
        DateTime.add(DateTime.utc_now(), ttl, :second) |> DateTime.truncate(:second)
      )
    )
    |> repo().insert()
    |> tap_broadcast_hold(service.uuid)
  end

  @doc "Releases a hold (back button, LiveView terminate). Idempotent."
  def release_hold(nil), do: :ok

  def release_hold(hold_uuid) do
    {_count, service_uuids} =
      from(h in Hold, where: h.uuid == ^hold_uuid, select: h.service_uuid)
      |> repo().delete_all()

    # Open pickers show the slot as taken until somebody tells them.
    Enum.each(service_uuids, &broadcast_to_pickers/1)
    :ok
  rescue
    Ecto.Query.CastError -> :ok
  end

  defp consume_hold(nil), do: :ok

  defp consume_hold(hold_uuid) do
    from(h in Hold, where: h.uuid == ^hold_uuid) |> repo().delete_all()
    :ok
  end

  defp list_active_holds_overlapping(service_uuid, window, exclude_uuid) do
    now = DateTime.utc_now()

    base =
      from(h in Hold,
        where: h.service_uuid == ^service_uuid,
        where: h.expires_at > ^now
      )

    base =
      case window do
        {%DateTime{} = from, %DateTime{} = until} ->
          from(h in base, where: h.starts_at < ^until and h.ends_at > ^from)

        {:dates, %Date{} = from, %Date{} = until} ->
          from(h in base, where: h.starts_on < ^until and h.ends_on > ^from)
      end

    base =
      case exclude_uuid do
        nil -> base
        uuid -> from(h in base, where: h.uuid != ^uuid)
      end

    repo().all(base)
  end

  defp hold_to_pseudo_booking(%Hold{} = hold) do
    %Booking{
      uuid: hold.uuid,
      service_uuid: hold.service_uuid,
      status: "confirmed",
      starts_at: hold.starts_at,
      ends_at: hold.ends_at,
      starts_on: hold.starts_on,
      ends_on: hold.ends_on
    }
  end

  defp prune_expired_holds(service_uuid) do
    now = DateTime.utc_now()

    from(h in Hold, where: h.service_uuid == ^service_uuid and h.expires_at <= ^now)
    |> repo().delete_all()
  end

  # ── Waitlist ─────────────────────────────────────────────────────────

  @doc """
  Joins the waitlist for a date. One open entry per email+date+service —
  repeat joins are collapsed.
  """
  def join_waitlist(%Service{} = service, attrs) do
    changeset = WaitlistEntry.changeset(%WaitlistEntry{}, attrs, Engine.today())

    with true <- changeset.valid?,
         email = Ecto.Changeset.get_field(changeset, :customer_email),
         date = Ecto.Changeset.get_field(changeset, :date),
         nil <- open_waitlist_entry(service.uuid, email, date) do
      changeset
      |> Ecto.Changeset.put_change(:service_uuid, service.uuid)
      |> repo().insert()
    else
      false -> {:error, %{changeset | action: :insert}}
      %WaitlistEntry{} = existing -> {:ok, existing}
    end
  end

  # No unique index stands behind this, so two rows can exist: take one.
  defp open_waitlist_entry(service_uuid, email, date) do
    email = String.downcase(email)

    from(w in WaitlistEntry,
      where: w.service_uuid == ^service_uuid and w.date == ^date and w.status == "open",
      where: fragment("lower(?)", w.customer_email) == ^email,
      limit: 1
    )
    |> repo().one()
  end

  @doc "Open-entry counts per service — admin visibility."
  def waitlist_counts do
    from(w in WaitlistEntry,
      where: w.status == "open",
      group_by: w.service_uuid,
      select: {w.service_uuid, count(w.uuid)}
    )
    |> repo().all()
    |> Map.new()
  end

  @doc "Waitlist entries of a service, open first, newest first."
  def list_waitlist(service_uuid) do
    from(w in WaitlistEntry,
      where: w.service_uuid == ^service_uuid,
      order_by: [asc: w.status, desc: w.inserted_at]
    )
    |> repo().all()
  end

  # A cancellation freed the booking's dates: notify every open entry for
  # those dates (notify-all-first-to-book) and flip them to notified.
  defp tap_waitlist({:ok, %Booking{} = booking} = result) do
    case Services.get_service(booking.service_uuid) do
      nil ->
        result

      service ->
        # Nobody can book what the public pages don't sell (a guest may still
        # cancel while the module is off): the entries wait, unspent.
        if takes_public_bookings?(service), do: notify_waitlist(booking, service)
        result
    end
  end

  defp tap_waitlist(result), do: result

  defp takes_public_bookings?(%Service{} = service) do
    service.status == "active" and service.bookable_online != false and
      PhoenixKitBookings.enabled?()
  end

  defp notify_waitlist(booking, service) do
    # A date already gone (a late cancel of a past booking) opens
    # nothing anyone can still book.
    today = Engine.today()

    booking
    |> freed_dates()
    |> Enum.reject(&(Date.compare(&1, today) == :lt))
    |> Enum.each(&notify_waitlist_date(service, &1))
  end

  defp notify_waitlist_date(service, date) do
    from(w in WaitlistEntry,
      where: w.service_uuid == ^service.uuid,
      where: w.date == ^date,
      where: w.status == "open"
    )
    |> repo().all()
    |> Enum.each(&notify_waitlist_entry(&1, service, date))
  end

  # Claim the entry (open → notified) before mailing, so two cancellations
  # at once mail it once; a failed mail hands it back to open, so a later
  # cancellation still tells that person.
  defp notify_waitlist_entry(entry, service, date) do
    claim = from(w in WaitlistEntry, where: w.uuid == ^entry.uuid and w.status == "open")
    now = DateTime.truncate(DateTime.utc_now(), :second)

    case repo().update_all(claim, set: [status: "notified", updated_at: now]) do
      {1, _} ->
        if Notifier.waitlist_opening(entry, service, date) != :ok do
          from(w in WaitlistEntry, where: w.uuid == ^entry.uuid and w.status == "notified")
          |> repo().update_all(set: [status: "open"])
        end

      _ ->
        :ok
    end
  end

  # Every date the booking touched. The end is exclusive, so one ending at
  # midnight frees nothing on the next date.
  defp freed_dates(%Booking{starts_at: %DateTime{} = starts_at, ends_at: ends_at}) do
    tz = Engine.site_tz()
    first = starts_at |> Engine.to_frame(tz) |> DateTime.to_date()
    last = ends_at |> DateTime.add(-1, :second) |> Engine.to_frame(tz) |> DateTime.to_date()

    first |> Date.range(last) |> Enum.to_list()
  end

  defp freed_dates(%Booking{starts_on: %Date{} = starts_on, ends_on: ends_on}) do
    Date.range(starts_on, Date.add(ends_on, -1)) |> Enum.to_list()
  end

  defp freed_dates(_), do: []

  # ── Guest manage tokens ──────────────────────────────────────────────

  @token_salt "phoenix_kit_bookings.manage"
  # A link lives until this many days after the booking ended. It runs from the
  # booking and not from the signing: a stay booked six months ahead has to stay
  # cancellable from the confirmation mail, and `max_advance` can be blank.
  @token_grace_days 90

  @doc "Signed token a guest uses to view/cancel their booking without an account."
  def manage_token(%Booking{uuid: uuid}) do
    Phoenix.Token.sign(token_endpoint(), @token_salt, uuid)
  end

  @doc "Resolves a manage token back to its booking; nil when invalid/expired."
  def booking_from_token(token) when is_binary(token) do
    with {:ok, uuid} <-
           Phoenix.Token.verify(token_endpoint(), @token_salt, token, max_age: :infinity),
         %Booking{} = booking <- get_booking(uuid),
         true <- token_live?(booking) do
      booking
    else
      _ -> nil
    end
  end

  def booking_from_token(_), do: nil

  defp token_live?(%Booking{ends_at: %DateTime{} = ends_at}) do
    DateTime.compare(DateTime.utc_now(), DateTime.add(ends_at, @token_grace_days, :day)) != :gt
  end

  defp token_live?(%Booking{ends_on: %Date{} = ends_on}) do
    Date.compare(Date.utc_today(), Date.add(ends_on, @token_grace_days)) != :gt
  end

  # Explicit `config :phoenix_kit, endpoint:` wins (tests set it); a host
  # app is discovered via core's :parent_module resolution — core's own
  # PhoenixKitWeb.Endpoint is compiled but NOT running in a host, so
  # falling back to it would crash Phoenix.Token on the ETS lookup.
  defp token_endpoint do
    case PhoenixKit.Config.get(:endpoint) do
      {:ok, endpoint} ->
        endpoint

      _ ->
        case PhoenixKit.Config.get_parent_endpoint() do
          {:ok, endpoint} -> endpoint
          :error -> PhoenixKitWeb.Endpoint
        end
    end
  end

  # ── Plumbing ─────────────────────────────────────────────────────────

  defp repo, do: PhoenixKit.RepoHelper.repo()

  # Only an explicit `false` silences. Anything else — absent, nil, a stray
  # value — keeps the default, so a typo cannot quietly stop confirmations.
  defp notify?(opts), do: Keyword.get(opts, :notify, true) != false

  defp tap_lifecycle({:ok, booking} = result, action, opts, notify_fun) do
    log_and_broadcast(booking, action, opts)

    with true <- notify?(opts),
         %Service{} = service <- Services.get_service(booking.service_uuid) do
      notify_fun.(booking, service)
    end

    result
  end

  defp tap_lifecycle(result, _action, _opts, _notify), do: result

  defp log_and_broadcast(%Booking{} = booking, action, opts) do
    Activity.log(action,
      actor_uuid: opts[:actor_uuid] || booking.user_uuid,
      resource_type: "booking",
      resource_uuid: booking.uuid,
      metadata: %{"service_uuid" => booking.service_uuid, "status" => booking.status}
    )

    if Keyword.get(opts, :broadcast, true), do: broadcast_changed(booking.service_uuid)
  end

  defp tap_broadcast_hold({:ok, _hold} = result, service_uuid) do
    broadcast_to_pickers(service_uuid)
    result
  end

  defp tap_broadcast_hold(result, _service_uuid), do: result

  @doc false
  # Shared with `Imports`: a sync moves bookings the pickers and the admin show.
  def broadcast_changed(service_uuid) do
    broadcast_to_pickers(service_uuid)
    broadcast(@admin_topic, service_uuid)
  end

  defp broadcast_to_pickers(service_uuid),
    do: broadcast(service_topic(service_uuid), service_uuid)

  defp broadcast(topic, service_uuid) do
    case PhoenixKit.Config.pubsub_server() do
      nil -> :ok
      pubsub -> Phoenix.PubSub.broadcast(pubsub, topic, {:bookings_changed, service_uuid})
    end
  rescue
    _ -> :ok
  end
end
