defmodule PhoenixKitBookings.Web.Public.BookingFlow do
  @moduledoc """
  The shared public booking flow: state, events, and markup used by BOTH
  `Public.BookLive` (the routed page) and `Public.BookingWidgetLive` (the
  `live_render/3` embeddable). The two LiveViews stay thin shells that
  delegate `handle_event/3` + `handle_info/2` here — one flow, two mounts,
  because an embeddable LiveView must not export `handle_params/3`
  (Phoenix refuses to mount it outside a router live route).

  ## Steps

  `:pick` (mode-aware slot/date/range picker) → `:details` (customer form
  or login gate) → `:done` (confirmation + manage link). The picker panel
  varies by the service's shape:

  - fixed slots — date input + slot button grid (`Engine.bookable_slots`)
  - free-form — date + start/end time inputs, validated server-side
  - day/night — check-in/check-out date inputs + remaining-capacity note

  ## Availability mode

  A service with `bookable_online: false`, or a flow mounted with
  `mode: :availability` (the widget's `"mode" => "availability"`), shows
  `AvailabilityCalendar` — free / partly booked / booked per day — and no
  picker: nothing can be booked from it.

  ## Price options

  The details step offers the service's active `PriceOption`s the viewer is
  entitled to (`PriceOptions.entitled_options/2`) beside the standard price;
  the choice travels as `price_option_uuid` and the locked create re-checks
  the entitlement.

  ## Live updates

  Mounting flows subscribe to the service's PubSub topic; any booking
  mutation re-runs the current picker query, so a slot taken in another
  session greys out in real time.
  """

  use Phoenix.Component
  use Gettext, backend: PhoenixKitBookings.Gettext

  import Phoenix.LiveView

  alias PhoenixKitBookings.{AvailabilityView, Bookings, Engine, Errors, Paths, PriceOptions}
  alias PhoenixKitBookings.{Pricing, RateLimit, Services}
  alias PhoenixKitBookings.Schemas.{Booking, PriceOption, Service}
  alias PhoenixKitBookings.Web.Components.AvailabilityCalendar
  alias PhoenixKitBookings.Web.Format

  # ── Mount-side setup ─────────────────────────────────────────────────

  @doc """
  Initializes flow assigns for a mounted LiveView. `user` is the viewer's
  `%{uuid, email}`-shaped struct or nil; `prefill` optionally seeds the
  customer form (embed contract).
  """
  def assign_flow(socket, %Service{} = service, user, prefill \\ %{}, opts \\ []) do
    if connected?(socket) do
      case PhoenixKit.Config.pubsub_server() do
        nil -> :ok
        pubsub -> Phoenix.PubSub.subscribe(pubsub, Bookings.service_topic(service.uuid))
      end
    end

    # Unit-tracked services derive capacity from their active unit count;
    # the copy keeps every downstream seats read consistent.
    service = %{service | seats: Services.effective_seats(service)}

    socket
    |> assign(
      service: service,
      rules: Services.list_rules(service.uuid),
      step: :pick,
      pick_date: Engine.today(),
      selected_range: nil,
      booking: nil,
      flow_error: nil,
      flow_error_reason: nil,
      hold_uuid: nil,
      hold_refused: false,
      waitlist_done: false,
      current_user: user,
      customer_form: customer_form(user, prefill),
      view_mode: view_mode(service, opts[:mode]),
      avail_month: Date.beginning_of_month(Engine.today()),
      avail_statuses: %{},
      price_options: PriceOptions.entitled_options(service, user),
      price_option_uuid: nil
    )
    |> refresh_pick()
  end

  defp view_mode(%Service{bookable_online: false}, _mode), do: :availability
  defp view_mode(_service, :availability), do: :availability
  defp view_mode(_service, _mode), do: :book

  @doc """
  Releases the current hold and service subscription before replacing a flow,
  including navigation to an unavailable service.
  """
  def clear_flow(socket) do
    Bookings.release_hold(socket.assigns[:hold_uuid])

    if connected?(socket) and socket.assigns[:service] do
      case PhoenixKit.Config.pubsub_server() do
        nil ->
          :ok

        pubsub ->
          Phoenix.PubSub.unsubscribe(pubsub, Bookings.service_topic(socket.assigns.service.uuid))
      end
    end

    assign(socket, service: nil, hold_uuid: nil)
  end

  @doc """
  The visitor's address for `RateLimit`. `get_connect_info/2` answers only during
  `mount/3`, so each LiveView reads it there and keeps it in `:peer_ip`.
  """
  def peer_ip(socket) do
    case get_connect_info(socket, :peer_data) do
      %{address: address} -> address
      _ -> nil
    end
  end

  @doc "Releases flow resources when either public LiveView terminates."
  def on_terminate(socket) do
    clear_flow(socket)
    :ok
  end

  defp customer_form(user, prefill) do
    seed =
      %{}
      |> maybe_put("customer_name", prefill["customer_name"] || user_name(user))
      |> maybe_put("customer_email", prefill["customer_email"] || user_email(user))

    to_form(Booking.customer_changeset(%Booking{}, seed))
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp user_name(%{username: name}) when is_binary(name), do: name
  defp user_name(_), do: nil
  defp user_email(%{email: email}) when is_binary(email), do: email
  defp user_email(_), do: nil

  # ── Picker data refresh (also runs on PubSub pings) ──────────────────

  @doc "Re-queries the data behind the current picker panel (or calendar)."
  def refresh_pick(
        %{assigns: %{view_mode: :availability, service: %Service{} = service}} = socket
      ) do
    month = socket.assigns.avail_month
    from = Date.beginning_of_month(month)
    until = Date.end_of_month(month)

    assign(socket,
      slots: [],
      day_capacity: %{},
      avail_statuses: AvailabilityView.day_statuses(service, from, until)
    )
  end

  def refresh_pick(%{assigns: %{service: %Service{time_unit: "minutes"} = service}} = socket) do
    date = socket.assigns.pick_date
    day_start = Engine.frame_to_utc(date, ~T[00:00:00])
    day_end = Engine.frame_to_utc(Date.add(date, 1), ~T[00:00:00])
    pad = (service.buffer_before + service.buffer_after) * 60

    active =
      Bookings.list_occupancy(
        service.uuid,
        {DateTime.add(day_start, -pad, :second), DateTime.add(day_end, pad, :second)},
        exclude_hold: socket.assigns[:hold_uuid]
      )

    slots =
      if service.flexible_duration do
        []
      else
        # The provider's bookings on its other services block too, as in
        # the locked create. A slot may end on the next date.
        busy =
          Bookings.provider_blocking_events(
            service,
            {day_start, DateTime.add(day_end, service.duration * 60, :second)}
          )

        service
        |> Engine.bookable_slots(socket.assigns.rules, date, active)
        |> Engine.block_slots(service, date, busy)
      end

    assign(socket, slots: slots, day_capacity: %{})
  end

  def refresh_pick(%{assigns: %{service: %Service{} = service}} = socket) do
    from = Engine.today()
    until = Date.add(from, service.max_advance || 60)

    active =
      Bookings.list_occupancy(service.uuid, {:dates, from, until},
        exclude_hold: socket.assigns[:hold_uuid]
      )

    assign(socket,
      slots: [],
      day_capacity: Engine.day_capacity(service, socket.assigns.rules, from, until, active)
    )
  end

  # ── Events (LiveViews delegate their handle_event/3 here) ────────────

  def handle_event(_event, _params, %{assigns: %{service: nil}} = socket),
    do: {:noreply, socket}

  def handle_event("availability_month", %{"month" => iso}, socket) do
    case Date.from_iso8601(if(is_binary(iso), do: iso, else: "")) do
      {:ok, date} ->
        # Never before the current month: the calendar shows what is ahead.
        month =
          if Date.compare(date, Date.beginning_of_month(Engine.today())) == :lt,
            do: Date.beginning_of_month(Engine.today()),
            else: Date.beginning_of_month(date)

        {:noreply, socket |> assign(avail_month: month) |> refresh_pick()}

      _ ->
        {:noreply, socket}
    end
  end

  # Availability mode shows; it never books, whatever the client sends.
  def handle_event(_event, _params, %{assigns: %{view_mode: :availability}} = socket),
    do: {:noreply, socket}

  def handle_event("pick_date", %{"picker" => %{"date" => date_str}}, socket) do
    case Date.from_iso8601(date_str) do
      {:ok, date} ->
        {:noreply, socket |> assign(pick_date: date, flow_error: nil) |> refresh_pick()}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("pick_slot", %{"start" => start_str, "end" => end_str}, socket) do
    date = socket.assigns.pick_date

    with {:ok, start_t} <- parse_time(start_str),
         {:ok, end_t} <- parse_time(end_str),
         true <- on_grid?(socket.assigns.slots, start_t, end_t),
         end_date = end_date_of(date, start_t, end_t),
         true <- Engine.frame_span_intact?(date, start_t, end_date, end_t) do
      range =
        {Engine.frame_to_utc(date, start_t), Engine.frame_to_utc(end_date, end_t)}

      advisory_advance(socket, range)
    else
      _ -> {:noreply, assign(socket, flow_error: Errors.message(:invalid_range))}
    end
  end

  def handle_event("pick_free", %{"picker" => params}, socket) do
    with true <- socket.assigns.service.flexible_duration,
         {:ok, date} <- Date.from_iso8601(params["date"] || ""),
         {:ok, start_t} <- parse_time(params["start_time"]),
         {:ok, end_t} <- parse_time(params["end_time"]),
         end_date = end_date_of(date, start_t, end_t),
         true <- Engine.frame_span_intact?(date, start_t, end_date, end_t) do
      range = {Engine.frame_to_utc(date, start_t), Engine.frame_to_utc(end_date, end_t)}

      advisory_advance(assign(socket, pick_date: date), range)
    else
      _ -> {:noreply, assign(socket, flow_error: Errors.message(:invalid_range))}
    end
  end

  def handle_event("pick_dates", %{"picker" => params}, socket) do
    with {:ok, starts_on} <- Date.from_iso8601(params["starts_on"] || ""),
         {:ok, ends_on} <- Date.from_iso8601(params["ends_on"] || "") do
      advisory_advance(socket, {:dates, starts_on, ends_on})
    else
      _ -> {:noreply, assign(socket, flow_error: Errors.message(:invalid_range))}
    end
  end

  def handle_event("back", _params, socket) do
    Bookings.release_hold(socket.assigns[:hold_uuid])

    {:noreply,
     socket
     |> assign(
       step: :pick,
       flow_error: nil,
       flow_error_reason: nil,
       hold_uuid: nil,
       hold_refused: false
     )
     |> refresh_pick()}
  end

  def handle_event("join_waitlist", %{"waitlist" => params}, socket) do
    service = socket.assigns.service

    attrs = %{
      "date" => params["date"],
      "customer_name" => params["customer_name"],
      "customer_email" => params["customer_email"]
    }

    with :ok <- RateLimit.check(params["customer_email"], socket.assigns[:peer_ip]),
         {:ok, _entry} <- Bookings.join_waitlist(service, attrs) do
      {:noreply, assign(socket, waitlist_done: true)}
    else
      {:error, :rate_limited} ->
        {:noreply, rate_limited(socket)}

      {:error, _changeset} ->
        {:noreply,
         assign(socket, flow_error: Errors.message(:invalid_waitlist), flow_error_reason: nil)}
    end
  end

  def handle_event("validate_details", %{"booking" => params}, socket) do
    changeset = Booking.customer_changeset(%Booking{}, params)

    {:noreply,
     assign(socket,
       customer_form: to_form(changeset, action: :validate),
       price_option_uuid: chosen_option_uuid(socket, params)
     )}
  end

  # Only the details step has a form to submit. Replayed after `:done`, the
  # event would book the same range again.
  def handle_event("submit_details", _params, %{assigns: %{step: step}} = socket)
      when step != :details,
      do: {:noreply, socket}

  def handle_event("submit_details", %{"booking" => params}, socket) do
    case RateLimit.check(params["customer_email"], socket.assigns[:peer_ip]) do
      :ok -> submit_details(socket, params)
      {:error, :rate_limited} -> {:noreply, rate_limited(socket)}
    end
  end

  defp rate_limited(socket) do
    assign(socket, flow_error: Errors.message(:rate_limited), flow_error_reason: nil)
  end

  # Only an option the page offered; anything else is the standard price
  # (and the locked create judges the entitlement again anyway).
  defp chosen_option_uuid(socket, params) do
    uuid = params["price_option_uuid"]

    if Enum.any?(socket.assigns[:price_options] || [], &(&1.uuid == uuid)), do: uuid, else: nil
  end

  defp submit_details(socket, params) do
    %{service: service, selected_range: range, current_user: user} = socket.assigns
    option_uuid = chosen_option_uuid(socket, params)

    case Bookings.create_booking(service, range, params,
           user_uuid: user && user.uuid,
           source: "public",
           hold_uuid: socket.assigns[:hold_uuid],
           price_option_uuid: option_uuid
         ) do
      {:ok, booking} ->
        {:noreply, assign(socket, booking: booking, step: :done, flow_error: nil, hold_uuid: nil)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, customer_form: to_form(changeset))}

      {:error, reason, _message} ->
        # Race lost or rules changed — back to the picker with fresh data.
        Bookings.release_hold(socket.assigns[:hold_uuid])

        {:noreply,
         socket
         |> assign(
           step: :pick,
           flow_error: Errors.message(reason),
           flow_error_reason: reason,
           hold_uuid: nil
         )
         |> refresh_pick()}
    end
  end

  # The grid is the service's own: its params arrive from the client, and neither
  # the lib nor the locked create checks that a fixed slot sits on the grid, so a
  # hand-made 10:30 on an hourly service would take two slots. Membership only:
  # a slot taken meanwhile is `advisory_advance/2`'s to explain.
  defp on_grid?(slots, start_t, end_t) do
    Enum.any?(slots, fn {slot_start, slot_end, _status} ->
      Time.compare(slot_start, start_t) == :eq and Time.compare(slot_end, end_t) == :eq
    end)
  end

  # A picked span ends on the next date when it crosses midnight. The zone
  # has to resolve BOTH ends as far apart as the clocks say — a span across a
  # daylight-saving jump would be stored as a different booking than the one
  # picked, and only the fixed-slot grid marks those (`Engine.bookable_slots`);
  # a free-form service has no grid, and either picker's params arrive from
  # the client.
  defp end_date_of(date, start_t, end_t) do
    if Time.compare(end_t, start_t) == :gt, do: date, else: Date.add(date, 1)
  end

  defp advisory_advance(socket, range) do
    %{service: service, rules: rules} = socket.assigns

    active =
      Bookings.list_occupancy(service.uuid, conflict_probe(service, range),
        exclude_hold: socket.assigns[:hold_uuid]
      )

    busy = Bookings.provider_blocking_events(service, range)

    case validate_pick(service, rules, range, active, busy) do
      :ok ->
        if service.signup_policy == "login_required" and is_nil(socket.assigns.current_user) do
          {:noreply,
           assign(socket,
             flow_error: Errors.message(:login_required),
             flow_error_reason: :login_required
           )}
        else
          {:noreply,
           socket
           |> take_hold(range)
           |> assign(
             selected_range: range,
             step: :details,
             flow_error: nil,
             flow_error_reason: nil
           )}
        end

      {:error, reason, _} ->
        {:noreply,
         socket
         |> assign(flow_error: Errors.message(reason), flow_error_reason: reason)
         |> refresh_pick()}
    end
  end

  # The locked create also refuses a range no single unit is free for
  # (`Bookings.unit_available?/2`); say so at the pick, not after the form.
  defp validate_pick(service, rules, range, active, busy) do
    with :ok <- Engine.validate_request(service, rules, range, active, extra_events: busy) do
      if Bookings.unit_available?(service, range),
        do: :ok,
        else: {:error, :at_capacity, "No single unit is free for the whole stay"}
    end
  end

  # Reserve the picked range while the visitor types (best-effort — a
  # failed hold never blocks the flow; the locked create still decides).
  # A peer past its hold budget (`RateLimit.check_hold/1`) gets none, and the
  # details step tells it that the time is not reserved while it types.
  defp take_hold(socket, range) do
    Bookings.release_hold(socket.assigns[:hold_uuid])

    case RateLimit.check_hold(socket.assigns[:peer_ip]) do
      :ok ->
        case Bookings.create_hold(socket.assigns.service, range) do
          {:ok, hold} -> assign(socket, hold_uuid: hold.uuid, hold_refused: false)
          _ -> assign(socket, hold_uuid: nil, hold_refused: false)
        end

      {:error, :rate_limited} ->
        assign(socket, hold_uuid: nil, hold_refused: true)
    end
  end

  # Pads each side by BOTH buffers — mirrors Bookings.conflict_window/2
  # (the request and its neighbors each expand toward the other).
  defp conflict_probe(service, {%DateTime{} = from, %DateTime{} = until}) do
    pad = (service.buffer_before + service.buffer_after) * 60
    {DateTime.add(from, -pad, :second), DateTime.add(until, pad, :second)}
  end

  defp conflict_probe(_service, {:dates, from, until}), do: {:dates, from, until}

  # ── PubSub (LiveViews delegate their handle_info/2 here) ─────────────

  def handle_info(
        {:bookings_changed, service_uuid},
        %{assigns: %{service: %Service{uuid: service_uuid}}} = socket
      ) do
    {:noreply, refresh_pick(socket)}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  defp parse_time(nil), do: :error
  defp parse_time(str) when byte_size(str) == 5, do: Time.from_iso8601(str <> ":00")
  defp parse_time(str) when is_binary(str), do: Time.from_iso8601(str)
  defp parse_time(_), do: :error

  # ── Markup ───────────────────────────────────────────────────────────

  attr(:service, Service, required: true)
  attr(:rules, :list, required: true)
  attr(:step, :atom, required: true)
  attr(:pick_date, Date, required: true)
  attr(:slots, :list, required: true)
  attr(:day_capacity, :map, required: true)
  attr(:selected_range, :any, required: true)
  attr(:customer_form, :any, required: true)
  attr(:booking, :any, required: true)
  attr(:flow_error, :any, required: true)
  attr(:flow_error_reason, :any, default: nil)
  attr(:waitlist_done, :boolean, default: false)
  attr(:current_user, :any, required: true)
  attr(:view_mode, :atom, default: :book)
  attr(:avail_month, Date, default: nil)
  attr(:avail_statuses, :map, default: %{})
  attr(:price_options, :list, default: [])
  attr(:price_option_uuid, :string, default: nil)

  attr(:hold_refused, :boolean,
    default: false,
    doc: "The visitor is past its hold limit: the picked time is not reserved for it"
  )

  attr(:return_to, :string,
    default: nil,
    doc: "Where log-in sends the visitor back to; the service's book page when nil"
  )

  def flow(%{view_mode: :availability} = assigns) do
    ~H"""
    <div class="flex flex-col gap-4" id={"booking-flow-#{@service.uuid}"}>
      <div>
        <h3 class="text-xl font-bold">{@service.name}</h3>
        <p :if={@service.description} class="text-sm text-base-content/70 mt-1">
          {@service.description}
        </p>
        <p :if={!@service.bookable_online} class="text-xs text-base-content/50 mt-1">
          {gettext("Availability only — this service is not booked on this site.")}
        </p>
      </div>
      <AvailabilityCalendar.month
        id={"availability-#{@service.uuid}"}
        month={@avail_month || Engine.today()}
        statuses={@avail_statuses}
        nav_event="availability_month"
        min_month={Engine.today()}
      />
    </div>
    """
  end

  def flow(assigns) do
    ~H"""
    <div class="flex flex-col gap-4" id={"booking-flow-#{@service.uuid}"}>
      <div>
        <h3 class="text-xl font-bold">{@service.name}</h3>
        <p :if={@service.description} class="text-sm text-base-content/70 mt-1">
          {@service.description}
        </p>
        <p class="text-xs text-base-content/50 mt-1">{Format.mode_summary(@service)}</p>
        <p :if={Pricing.tag(@service)} class="text-sm font-medium mt-1">{Pricing.tag(@service)}</p>
        <p :if={@service.checkin_time} class="text-xs text-base-content/50">
          {gettext("Check-in %{time}", time: Calendar.strftime(@service.checkin_time, "%H:%M"))}
          <span :if={@service.checkout_time}>
            · {gettext("check-out %{time}",
              time: Calendar.strftime(@service.checkout_time, "%H:%M")
            )}
          </span>
        </p>
      </div>

      <.login_notice
        :if={@service.signup_policy == "login_required" and is_nil(@current_user)}
        return_to={@return_to || Paths.public_book(@service.slug)}
      />

      <div :if={@flow_error} class="alert alert-warning text-sm">{@flow_error}</div>

      <%= case @step do %>
        <% :pick -> %>
          <.picker
            service={@service}
            pick_date={@pick_date}
            slots={@slots}
            day_capacity={@day_capacity}
            current_user={@current_user}
          />
          <.waitlist_panel
            :if={show_waitlist?(assigns)}
            service={@service}
            pick_date={@pick_date}
            customer_form={@customer_form}
            waitlist_done={@waitlist_done}
          />
        <% :details -> %>
          <.details
            hold_refused={@hold_refused}
            service={@service}
            selected_range={@selected_range}
            customer_form={@customer_form}
            current_user={@current_user}
            price_options={@price_options}
            price_option_uuid={@price_option_uuid}
          />
        <% :done -> %>
          <.done service={@service} booking={@booking} />
      <% end %>
    </div>
    """
  end

  attr(:return_to, :string, required: true)

  attr(:kind, :atom,
    default: :service,
    values: [:service, :event],
    doc: "What the visitor is about to do: book a service, or sign up for an event"
  )

  @doc """
  Says up front that a service (or an event's sign-up) takes signed-in visitors
  only, with a log-in link that comes back to `return_to`.
  """
  def login_notice(assigns) do
    ~H"""
    <div class="alert alert-info text-sm" id="login-required-notice">
      <span :if={@kind == :event}>
        {gettext("Signing up for this event needs an account.")}
        <a href={Paths.login(@return_to)} class="link font-medium">
          {gettext("Log in to sign up")}
        </a>
      </span>
      <span :if={@kind == :service}>
        {gettext("Booking this service needs an account.")}
        <a href={Paths.login(@return_to)} class="link font-medium">{gettext("Log in to book")}</a>
      </span>
    </div>
    """
  end

  # The waitlist offer appears when the picker came up empty (no free
  # slots on the chosen date) or the last attempt failed on capacity.
  defp show_waitlist?(%{waitlist_done: true}), do: true

  defp show_waitlist?(%{flow_error_reason: reason}) when reason in [:at_capacity, :overlap],
    do: true

  defp show_waitlist?(%{
         service: %Service{time_unit: "minutes", flexible_duration: false},
         slots: slots
       }),
       do: Enum.all?(slots, fn {_s, _e, status} -> status != :available end) and slots != []

  defp show_waitlist?(_assigns), do: false

  defp waitlist_panel(assigns) do
    ~H"""
    <div class="border-t border-base-200 pt-3">
      <div :if={@waitlist_done} class="alert alert-success text-sm">
        {gettext("You're on the waitlist — we'll email you the moment a spot opens up.")}
      </div>
      <form
        :if={!@waitlist_done}
        id={"booking-waitlist-#{@service.uuid}"}
        phx-submit="join_waitlist"
        class="flex flex-col gap-2"
      >
        <p class="text-sm text-base-content/70">
          {gettext("Fully booked? Join the waitlist and get an email when a spot frees up.")}
        </p>
        <div class="flex flex-wrap items-end gap-2">
          <label class="fieldset">
            <span class="fieldset-legend text-xs">{gettext("Date")}</span>
            <input
              type="date"
              name="waitlist[date]"
              value={Date.to_iso8601(@pick_date)}
              class="input input-sm"
              required
            />
          </label>
          <label class="fieldset">
            <span class="fieldset-legend text-xs">{gettext("Name")}</span>
            <input
              type="text"
              name="waitlist[customer_name]"
              value={@customer_form[:customer_name].value}
              class="input input-sm"
              required
            />
          </label>
          <label class="fieldset">
            <span class="fieldset-legend text-xs">{gettext("Email")}</span>
            <input
              type="email"
              name="waitlist[customer_email]"
              value={@customer_form[:customer_email].value}
              class="input input-sm"
              required
            />
          </label>
          <button type="submit" class="btn btn-sm">{gettext("Join waitlist")}</button>
        </div>
      </form>
    </div>
    """
  end

  defp picker(%{service: %Service{time_unit: unit}} = assigns) when unit in ["day", "night"] do
    ~H"""
    <form id={"booking-dates-#{@service.uuid}"} phx-submit="pick_dates" class="flex flex-col gap-3">
      <div class="flex flex-wrap items-end gap-3">
        <label class="fieldset">
          <span class="fieldset-legend text-xs">{if @service.time_unit == "night", do: gettext("Check-in"), else: gettext("First day")}</span>
          <input
            type="date"
            name="picker[starts_on]"
            min={Date.to_iso8601(Engine.today())}
            class="input"
            required
          />
        </label>
        <label class="fieldset">
          <span class="fieldset-legend text-xs">{if @service.time_unit == "night", do: gettext("Check-out"), else: gettext("Day after the last day")}</span>
          <input type="date" name="picker[ends_on]" class="input" required />
        </label>
        <button type="submit" class="btn btn-primary">{gettext("Check availability")}</button>
      </div>
      <p class="text-xs text-base-content/50">
        {next_open_days_note(@day_capacity)}
      </p>
    </form>
    """
  end

  defp picker(%{service: %Service{flexible_duration: true}} = assigns) do
    ~H"""
    <form
      id={"booking-range-#{@service.uuid}"}
      phx-submit="pick_free"
      class="flex flex-wrap items-end gap-3"
    >
      <label class="fieldset">
        <span class="fieldset-legend text-xs">{gettext("Date")}</span>
        <input
          type="date"
          name="picker[date]"
          value={Date.to_iso8601(@pick_date)}
          min={Date.to_iso8601(Engine.today())}
          class="input"
          required
        />
      </label>
      <label class="fieldset">
        <span class="fieldset-legend text-xs">{gettext("From")}</span>
        <input type="time" name="picker[start_time]" class="input" required />
      </label>
      <label class="fieldset">
        <span class="fieldset-legend text-xs">{gettext("To")}</span>
        <input type="time" name="picker[end_time]" class="input" required />
      </label>
      <button type="submit" class="btn btn-primary">{gettext("Continue")}</button>
    </form>
    """
  end

  defp picker(assigns) do
    ~H"""
    <div class="flex flex-col gap-3">
      <form id={"booking-date-#{@service.uuid}"} phx-change="pick_date" class="w-fit">
        <label class="fieldset">
          <span class="fieldset-legend text-xs">{gettext("Date")}</span>
          <input
            type="date"
            name="picker[date]"
            value={Date.to_iso8601(@pick_date)}
            min={Date.to_iso8601(Engine.today())}
            class="input"
          />
        </label>
      </form>

      <div :if={available_slots(@slots) == []} class="text-sm text-base-content/50 py-4">
        {gettext("No free times on this date — try another day.")}
      </div>

      <div class="grid grid-cols-2 sm:grid-cols-4 gap-2">
        <button
          :for={{start_t, end_t, status} <- @slots}
          :if={status == :available}
          class="btn btn-outline btn-sm"
          phx-click="pick_slot"
          phx-value-start={Time.to_iso8601(start_t)}
          phx-value-end={Time.to_iso8601(end_t)}
        >
          {Calendar.strftime(start_t, "%H:%M")}
        </button>
      </div>
    </div>
    """
  end

  defp details(assigns) do
    ~H"""
    <div class="flex flex-col gap-3">
      <div class="alert text-sm">
        <span>
          {selected_label(@service, @selected_range)}
          <span :if={@service.require_approval} class="badge badge-warning badge-sm ml-2">
            {gettext("needs approval")}
          </span>
        </span>
      </div>

      <div :if={@hold_refused} class="alert alert-warning text-sm" id="booking-not-held">
        {gettext(
          "This time is not held for you while you fill in the form, so someone else may book it first. Send the form soon to keep it."
        )}
      </div>

      <.form
        for={@customer_form}
        id={"booking-details-#{@service.uuid}"}
        phx-change="validate_details"
        phx-submit="submit_details"
        class="flex flex-col gap-3"
      >
        <PhoenixKitWeb.Components.Core.Input.input
          field={@customer_form[:customer_name]}
          type="text"
          label={gettext("Your name")}
        />
        <PhoenixKitWeb.Components.Core.Input.input
          field={@customer_form[:customer_email]}
          type="email"
          label={gettext("Email")}
        />
        <PhoenixKitWeb.Components.Core.Input.input
          field={@customer_form[:customer_phone]}
          type="tel"
          label={gettext("Phone (optional)")}
        />
        <PhoenixKitWeb.Components.Core.Textarea.textarea
          field={@customer_form[:notes]}
          label={gettext("Notes (optional)")}
        />
        <fieldset :if={@price_options != []} class="fieldset" id={"booking-price-options-#{@service.uuid}"}>
          <legend class="fieldset-legend">{gettext("Rate")}</legend>
          <label class="label cursor-pointer gap-2 justify-start">
            <input
              type="radio"
              name="booking[price_option_uuid]"
              value=""
              class="radio radio-sm"
              checked={is_nil(@price_option_uuid)}
            />
            <span>{gettext("Standard")}</span>
            <span :if={Pricing.tag(@service)} class="text-base-content/60">
              {Pricing.tag(@service)}
            </span>
          </label>
          <label :for={option <- @price_options} class="label cursor-pointer gap-2 justify-start">
            <input
              type="radio"
              name="booking[price_option_uuid]"
              value={option.uuid}
              class="radio radio-sm"
              checked={@price_option_uuid == option.uuid}
            />
            <span>{option.name}</span>
            <span class="text-base-content/60">{Pricing.tag(Pricing.apply_option(@service, option))}</span>
            <span :if={option.description} class="text-xs text-base-content/50">
              {option.description}
            </span>
          </label>
        </fieldset>
        <p :if={selected_total(@service, @selected_range, @price_options, @price_option_uuid)} class="text-sm font-medium">
          {gettext("Total:")} {Pricing.format(
            selected_total(@service, @selected_range, @price_options, @price_option_uuid),
            @service.currency
          )}
        </p>
        <div class="flex gap-2">
          <button type="submit" class="btn btn-primary">
            {if @service.require_approval,
              do: gettext("Request booking"),
              else: gettext("Confirm booking")}
          </button>
          <button type="button" class="btn btn-ghost" phx-click="back">{gettext("Back")}</button>
        </div>
      </.form>
    </div>
    """
  end

  defp done(assigns) do
    ~H"""
    <div class="flex flex-col gap-3">
      <div class={["alert", @booking.status == "pending" && "alert-warning" || "alert-success"]}>
        <span :if={@booking.status == "confirmed"}>
          {gettext("Booked! %{range} is yours.", range: Format.format_range(@booking))}
        </span>
        <span :if={@booking.status == "pending"}>
          {gettext("Request received for %{range}. You'll hear back once it's approved.",
            range: Format.format_range(@booking)
          )}
        </span>
      </div>
      <p :if={unit_line(@booking)} class="text-sm">{unit_line(@booking)}</p>
      <p :if={@booking.total_price} class="text-sm font-medium">
        {gettext("Total:")} {Pricing.format(@booking.total_price, @booking.currency)}
      </p>
      <div class="text-sm">
        {gettext("Manage or cancel this booking any time (a confirmation email with a calendar invite is on its way):")}
        <a
          href={Paths.public_manage(Bookings.manage_token(@booking))}
          class="link link-primary break-all"
        >
          {Paths.public_manage_url(Bookings.manage_token(@booking))}
        </a>
      </div>
    </div>
    """
  end

  defp selected_total(service, range, options, option_uuid) do
    option = Enum.find(options, fn %PriceOption{uuid: uuid} -> uuid == option_uuid end)
    Pricing.total(service, range, option)
  end

  defp unit_line(%Booking{unit_uuid: nil}), do: nil

  defp unit_line(%Booking{unit_uuid: unit_uuid}) do
    case Services.unit_name(unit_uuid) do
      nil -> nil
      name -> gettext("Assigned: %{name}", name: name)
    end
  end

  defp available_slots(slots),
    do: Enum.filter(slots, fn {_s, _e, status} -> status == :available end)

  defp selected_label(%Service{time_unit: unit} = service, {:dates, starts_on, ends_on})
       when unit in ["day", "night"] do
    n = Date.diff(ends_on, starts_on)

    length =
      if unit == "night",
        do: ngettext("%{count} night", "%{count} nights", n),
        else: ngettext("%{count} day", "%{count} days", n)

    "#{Format.strftime(starts_on, "%d %b %Y")} → #{Format.strftime(ends_on, "%d %b %Y")} · #{length} · #{service.name}"
  end

  defp selected_label(_service, {starts_at, ends_at}) do
    start_f = Engine.utc_to_frame(starts_at)
    end_f = Engine.utc_to_frame(ends_at)

    "#{Format.strftime(start_f, "%d %b %Y %H:%M")} – #{Calendar.strftime(end_f, "%H:%M")}"
  end

  defp selected_label(_service, _), do: ""

  defp next_open_days_note(day_capacity) do
    open = Enum.count(day_capacity, fn {_d, n} -> n > 0 end)

    ngettext(
      "%{count} open day in the current booking window.",
      "%{count} open days in the current booking window.",
      open
    )
  end
end
