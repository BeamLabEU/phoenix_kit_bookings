defmodule PhoenixKitBookings.Services do
  @moduledoc """
  CRUD for bookable services and their availability rules.

  Every mutation logs an Activity entry (actor via `opts[:actor_uuid]`,
  passed down from the LiveView layer) and broadcasts
  `{:bookings_service_changed, service_uuid}` on `services_topic/0` so
  the service lists stay live. An open booking flow keeps the rules it mounted
  with: the locked create reads them fresh, so what it shows is advice.
  """

  use Gettext, backend: PhoenixKitBookings.Gettext

  import Ecto.Query

  alias PhoenixKitBookings.Activity
  alias PhoenixKitBookings.Schemas.{AvailabilityRule, Booking, Event, Hold, Service, Unit}

  @services_topic "phoenix_kit_bookings:services"

  @doc "PubSub topic announcing service config changes."
  def services_topic, do: @services_topic

  # ── Queries ──────────────────────────────────────────────────────────

  @doc """
  Lists services. Trashed rows are excluded unless `status: "trashed"` or
  `include_trashed: true` is passed. Options: `:status`,
  `:include_trashed`, `:owner_uuid` (only services owned by that user —
  `Policy.visible_services/2` uses this for base-permission holders),
  `:host_ref` (services linked to that host record).
  """
  def list_services(opts \\ []) do
    base = from(s in Service, order_by: [asc: s.name])

    query =
      cond do
        status = opts[:status] -> from(s in base, where: s.status == ^status)
        opts[:include_trashed] -> base
        true -> from(s in base, where: s.status != "trashed")
      end

    query =
      case opts[:owner_uuid] do
        nil -> query
        owner_uuid -> from(s in query, where: s.owner_uuid == ^owner_uuid)
      end

    query =
      case opts[:host_ref] do
        nil -> query
        host_ref -> from(s in query, where: s.host_ref == ^host_ref)
      end

    repo().all(query)
  end

  @doc "Non-trashed services owned by a user (the self-service cap check)."
  def count_owned(nil), do: 0

  def count_owned(owner_uuid) do
    from(s in Service, where: s.owner_uuid == ^owner_uuid and s.status != "trashed")
    |> repo().aggregate(:count)
  end

  @doc "Active services for the public listing, with their real capacity."
  def list_public_services do
    [status: "active"] |> list_services() |> with_effective_seats()
  end

  @doc "Active services referenced by public event cards."
  def list_active_by_uuid(uuids) do
    repo().all(from(s in Service, where: s.uuid in ^uuids and s.status == "active"))
  end

  @doc "Fetches a service by UUID; nil on miss or forged id."
  def get_service(uuid) do
    repo().get(Service, uuid)
  rescue
    Ecto.Query.CastError -> nil
  end

  def get_service!(uuid), do: repo().get!(Service, uuid)

  @doc "Fetches an ACTIVE service by public slug (the public booking path)."
  def get_active_service_by_slug(slug) when is_binary(slug) do
    repo().get_by(Service, slug: slug, status: "active")
  end

  @doc """
  The non-trashed service linked to a host record (`host_ref`, e.g. a
  machine's id in the host app); nil when none. When several share the ref,
  the oldest wins — a host that links one service per record never sees that.
  """
  def get_service_by_host_ref(host_ref) when is_binary(host_ref) do
    from(s in Service,
      where: s.host_ref == ^host_ref and s.status != "trashed",
      order_by: [asc: s.inserted_at, asc: s.uuid],
      limit: 1
    )
    |> repo().one()
  end

  def get_service_by_host_ref(_), do: nil

  @doc "Counts services per status — powers the admin tabs."
  def count_by_status do
    from(s in Service, group_by: s.status, select: {s.status, count(s.uuid)})
    |> repo().all()
    |> Map.new()
  end

  # ── Mutations ────────────────────────────────────────────────────────

  @doc """
  Creates a service. `opts[:owner_uuid]` stamps the owning user (nil = a
  site-wide service) — deliberately an option, never cast from attrs.
  """
  def create_service(attrs, opts \\ []) do
    %Service{}
    |> Service.changeset(attrs)
    |> maybe_stamp_owner(opts[:owner_uuid])
    |> repo().insert()
    |> tap_log("bookings.service_created", opts)
    |> tap_broadcast()
  end

  defp maybe_stamp_owner(changeset, nil), do: changeset

  defp maybe_stamp_owner(changeset, owner_uuid),
    do: Ecto.Changeset.put_change(changeset, :owner_uuid, owner_uuid)

  @doc """
  Updates a service.

  - Switching `time_unit` between timed (`"minutes"`) and dated (`"day"` /
    `"night"`) is refused with an error on `:time_unit` while the service
    has upcoming active bookings, unexpired holds or scheduled events:
    capacity is read per shape, so rows of the old shape would stop
    counting and the same time would sell again. The switch is judged from
    the row stored now, under the lock every booking create takes too.
  - Clearing `ical_url` removes the rows that feed imported, in the same
    transaction: without a feed nothing would ever replace them, and imports
    can't be cancelled by hand. They don't count against a switch saved
    together with it.
  """
  def update_service(%Service{} = service, attrs, opts \\ []) do
    changeset = Service.changeset(service, attrs)
    clears_feed? = clears_feed?(changeset)

    result =
      if clears_feed? or Ecto.Changeset.changed?(changeset, :time_unit),
        do: locked_update(changeset, clears_feed?, opts),
        else: repo().update(changeset, stale_error_field: :uuid)

    # The removal broadcast from inside the transaction; open pages that
    # reloaded before the commit still showed the old rows.
    with true <- clears_feed?, {:ok, updated} <- result do
      PhoenixKitBookings.Bookings.broadcast_changed(updated.uuid)
    end

    result
    |> tap_log("bookings.service_updated", opts)
    |> tap_broadcast()
  end

  defp locked_update(changeset, clears_feed?, opts) do
    uuid = changeset.data.uuid

    repo().transaction(fn ->
      stored = repo().one(from(s in Service, where: s.uuid == ^uuid, lock: "FOR UPDATE"))

      updated =
        changeset
        |> refuse_shape_switch(stored, clears_feed?)
        |> repo().update(stale_error_field: :uuid)
        |> unwrap_or_rollback()

      if clears_feed?, do: drop_feed_imports(updated, changeset, opts)
      updated
    end)
  end

  defp unwrap_or_rollback({:ok, updated}), do: updated
  defp unwrap_or_rollback({:error, changeset}), do: repo().rollback(changeset)

  defp clears_feed?(%Ecto.Changeset{data: %Service{ical_url: old}} = changeset) do
    old not in [nil, ""] and Ecto.Changeset.get_field(changeset, :ical_url) in [nil, ""]
  end

  # A row gone meanwhile is the update's own stale error to report.
  defp refuse_shape_switch(changeset, nil, _clears_feed?), do: changeset

  defp refuse_shape_switch(changeset, %Service{} = stored, clears_feed?) do
    new_unit = Ecto.Changeset.get_change(changeset, :time_unit)

    with true <- new_unit != nil and timed?(new_unit) != timed?(stored.time_unit),
         occupancy = upcoming_occupancy(stored.uuid, clears_feed?),
         true <- Enum.any?(Map.values(occupancy), &(&1 > 0)) do
      # Already translated: the form's error helper passes a message it has no
      # catalogue entry for through unchanged.
      Ecto.Changeset.add_error(changeset, :time_unit, shape_switch_error(occupancy))
    else
      _ -> changeset
    end
  end

  defp timed?(time_unit), do: time_unit == "minutes"

  # Says what blocks the switch, in the form's own words (Minutes, Nights, Days).
  defp shape_switch_error(%{bookings: bookings, imported: imported, holds: holds, events: events}) do
    what =
      [
        bookings > 0 &&
          ngettext("%{count} upcoming booking", "%{count} upcoming bookings", bookings),
        imported > 0 &&
          ngettext("%{count} imported booking", "%{count} imported bookings", imported),
        holds > 0 &&
          ngettext(
            "%{count} hold on a slot someone is booking",
            "%{count} holds on slots people are booking",
            holds
          ),
        events > 0 && ngettext("%{count} scheduled event", "%{count} scheduled events", events)
      ]
      |> Enum.filter(& &1)
      |> Enum.join(", ")

    message =
      gettext(
        "Can't switch between Minutes and Nights or Days while this service has %{what}. Wait until they have passed, or cancel them under Reservations and Events first.",
        what: what
      )

    if imported > 0, do: message <> " " <> imported_hint(), else: message
  end

  # `Policy.cancel_booking/3` refuses an imported booking, so "cancel them"
  # alone would send the admin to a button that is not there.
  defp imported_hint do
    gettext(
      "Imported bookings can't be cancelled here: remove them in the calendar they come from, or clear the Calendar feed URL."
    )
  end

  # How many upcoming rows of each kind the service has.
  defp upcoming_occupancy(service_uuid, ignore_feed?) do
    now = DateTime.utc_now()
    today = PhoenixKitBookings.Engine.today()

    bookings =
      from(b in Booking,
        where: b.service_uuid == ^service_uuid and b.status in ["pending", "confirmed"],
        where: b.ends_at > ^now or b.ends_on > ^today
      )

    feed = PhoenixKitBookings.ICalImport.external_source()

    bookings =
      if ignore_feed?,
        do: from(b in bookings, where: b.source != "import" or b.external_source != ^feed),
        else: bookings

    holds = from(h in Hold, where: h.service_uuid == ^service_uuid and h.expires_at > ^now)

    events =
      from(e in Event,
        where: e.service_uuid == ^service_uuid and e.status == "scheduled",
        where: e.ends_at > ^now
      )

    %{
      bookings: repo().aggregate(from(b in bookings, where: b.source != "import"), :count),
      imported: repo().aggregate(from(b in bookings, where: b.source == "import"), :count),
      holds: repo().aggregate(holds, :count),
      events: repo().aggregate(events, :count)
    }
  end

  defp drop_feed_imports(updated, changeset, opts) do
    case PhoenixKitBookings.Imports.sync_bookings(
           updated,
           PhoenixKitBookings.ICalImport.external_source(),
           [],
           expected_ical_url: updated.ical_url,
           actor_uuid: opts[:actor_uuid]
         ) do
      {:ok, _stats} ->
        :ok

      {:error, _reason} ->
        changeset
        |> Ecto.Changeset.add_error(:ical_url, "the imported bookings could not be removed")
        |> Map.put(:action, :update)
        |> repo().rollback()
    end
  end

  @doc """
  Whether the public pages sell this service now: the module is on, the
  service is active and it is booked online. Mail that asks someone to book
  checks it first.
  """
  def takes_public_bookings?(%Service{} = service) do
    service.status == "active" and service.bookable_online != false and
      PhoenixKitBookings.enabled?()
  end

  @doc "Controlled status flip (active / inactive)."
  def set_status(%Service{} = service, status, opts \\ [])
      when status in ["active", "inactive"] do
    service
    |> Service.status_changeset(status)
    |> repo().update(stale_error_field: :uuid)
    |> tap_log("bookings.service_status_changed", opts)
    |> tap_broadcast()
  end

  @doc """
  Soft-delete (workspace status-sentinel convention). The status it had is
  kept in `settings["status_before_trash"]`, for `restore_service/2`.
  """
  def trash_service(%Service{} = service, opts \\ []) do
    service
    |> update_stored(fn stored ->
      stored |> Service.status_changeset("trashed") |> remember_status_before_trash(stored)
    end)
    |> tap_log("bookings.service_trashed", opts)
    |> tap_broadcast()
  end

  @doc """
  Back from the trash with the status it had before (active or inactive), so
  a hidden service never turns public and bookable on restore. A service
  trashed before that status was kept comes back inactive; one no longer in
  the trash keeps the status it has.
  """
  def restore_service(%Service{} = service, opts \\ []) do
    service
    |> update_stored(&restore_changeset/1)
    |> tap_log("bookings.service_restored", opts)
    |> tap_broadcast()
  end

  # `settings` also holds the import marks, which a sync writes under the
  # service row lock, so both the status and the map come from the locked row:
  # a caller's older struct would put its own copy back.
  defp update_stored(%Service{uuid: uuid} = service, build) do
    repo().transaction(fn ->
      case repo().one(from(s in Service, where: s.uuid == ^uuid, lock: "FOR UPDATE")) do
        nil ->
          service
          |> Ecto.Changeset.change()
          |> Ecto.Changeset.add_error(:uuid, "is stale", stale: true)
          |> repo().rollback()

        stored ->
          stored |> build.() |> repo().update() |> unwrap_or_rollback()
      end
    end)
  end

  defp restore_changeset(%Service{status: "trashed"} = stored) do
    settings = stored.settings || %{}

    status =
      case settings["status_before_trash"] do
        prior when prior in ["active", "inactive"] -> prior
        _ -> "inactive"
      end

    stored
    |> Service.status_changeset(status)
    |> Ecto.Changeset.put_change(:settings, Map.delete(settings, "status_before_trash"))
  end

  defp restore_changeset(%Service{} = stored), do: Ecto.Changeset.change(stored)

  # Trashing a row already in the trash keeps the status it had before.
  defp remember_status_before_trash(changeset, %Service{status: "trashed"}), do: changeset

  defp remember_status_before_trash(changeset, %Service{status: status, settings: settings}) do
    Ecto.Changeset.put_change(
      changeset,
      :settings,
      Map.put(settings || %{}, "status_before_trash", status)
    )
  end

  @doc """
  Permanent delete — Trash view only. Cascades to rules, units, holds,
  the waitlist and bookings (DB `ON DELETE CASCADE`).
  """
  def delete_service(%Service{} = service, opts \\ []) do
    service
    |> repo().delete(stale_error_field: :uuid)
    |> tap_log("bookings.service_deleted", opts)
    |> tap_broadcast()
  end

  # ── Availability rules ───────────────────────────────────────────────

  @doc "Rules of a service, overrides first, then weekly rules."
  def list_rules(%Service{uuid: service_uuid}), do: list_rules(service_uuid)

  def list_rules(service_uuid) do
    from(r in AvailabilityRule,
      where: r.service_uuid == ^service_uuid,
      order_by: [asc_nulls_last: r.date, asc: r.start_time, asc: r.inserted_at]
    )
    |> repo().all()
  end

  @doc """
  Adds one availability rule. `service_uuid` is stamped explicitly — never
  cast from attrs.
  """
  def add_rule(%Service{} = service, attrs, opts \\ []) do
    %AvailabilityRule{}
    |> AvailabilityRule.changeset(attrs, service.time_unit)
    |> Ecto.Changeset.put_change(:service_uuid, service.uuid)
    |> repo().insert()
    |> tap_log("bookings.availability_rule_added", opts,
      resource_type: "bookings_service",
      resource_uuid: service.uuid
    )
    |> tap_broadcast_service(service.uuid)
  end

  def delete_rule(%AvailabilityRule{} = rule, opts \\ []) do
    rule
    |> repo().delete(stale_error_field: :uuid)
    |> tap_log("bookings.availability_rule_removed", opts,
      resource_type: "bookings_service",
      resource_uuid: rule.service_uuid
    )
    |> tap_broadcast_service(rule.service_uuid)
  end

  # ── Named units ──────────────────────────────────────────────────────

  @doc "All units of a service, active first, then by name."
  def list_units(service_uuid) do
    from(u in Unit,
      where: u.service_uuid == ^service_uuid,
      order_by: [desc: u.active, asc: u.name]
    )
    |> repo().all()
  end

  @doc "Active units only — the capacity-defining set."
  def list_active_units(service_uuid) do
    from(u in Unit,
      where: u.service_uuid == ^service_uuid and u.active == true,
      order_by: [asc: u.name]
    )
    |> repo().all()
  end

  @doc """
  The service's effective capacity: the active-unit count when any units
  exist (unit-tracked service), else the pooled `seats`.
  """
  def effective_seats(%Service{} = service) do
    case length(list_active_units(service.uuid)) do
      0 -> service.seats
      count -> count
    end
  end

  @doc """
  `services` with `seats` read as `effective_seats/1` would, in one query: the
  copy a list shows, so a unit-tracked service does not say "1 seat".
  """
  def with_effective_seats(services) when is_list(services) do
    uuids = Enum.map(services, & &1.uuid)

    counts =
      from(u in Unit,
        where: u.service_uuid in ^uuids and u.active == true,
        group_by: u.service_uuid,
        select: {u.service_uuid, count(u.uuid)}
      )
      |> repo().all()
      |> Map.new()

    Enum.map(services, &%{&1 | seats: Map.get(counts, &1.uuid, &1.seats)})
  end

  @doc "A unit's display name; nil for a deleted/unknown unit."
  def unit_name(nil), do: nil

  def unit_name(unit_uuid) do
    from(u in Unit, where: u.uuid == ^unit_uuid, select: u.name) |> repo().one()
  rescue
    Ecto.Query.CastError -> nil
  end

  @doc "Unit names keyed by uuid — batch lookup for admin lists."
  def unit_names(uuids) when is_list(uuids) do
    from(u in Unit, where: u.uuid in ^uuids, select: {u.uuid, u.name})
    |> repo().all()
    |> Map.new()
  end

  def add_unit(%Service{} = service, attrs, opts \\ []) do
    %Unit{}
    |> Unit.changeset(attrs)
    |> Ecto.Changeset.put_change(:service_uuid, service.uuid)
    |> repo().insert()
    |> tap_log("bookings.unit_added", opts,
      resource_type: "bookings_service",
      resource_uuid: service.uuid
    )
    |> tap_broadcast_service(service.uuid)
  end

  def set_unit_active(%Unit{} = unit, active?, opts \\ []) when is_boolean(active?) do
    unit
    |> Ecto.Changeset.change(active: active?)
    |> repo().update(stale_error_field: :uuid)
    |> tap_log("bookings.unit_updated", opts,
      resource_type: "bookings_service",
      resource_uuid: unit.service_uuid
    )
    |> tap_broadcast_service(unit.service_uuid)
  end

  @doc "Deletes a unit; its past bookings keep history via ON DELETE SET NULL."
  def delete_unit(%Unit{} = unit, opts \\ []) do
    unit
    |> repo().delete(stale_error_field: :uuid)
    |> tap_log("bookings.unit_removed", opts,
      resource_type: "bookings_service",
      resource_uuid: unit.service_uuid
    )
    |> tap_broadcast_service(unit.service_uuid)
  end

  # ── Plumbing ─────────────────────────────────────────────────────────

  defp repo, do: PhoenixKit.RepoHelper.repo()

  defp tap_log(result, action, opts, extra \\ [])

  defp tap_log({:ok, record} = result, action, opts, extra) do
    Activity.log(action,
      actor_uuid: opts[:actor_uuid],
      resource_type: Keyword.get(extra, :resource_type, "bookings_service"),
      resource_uuid: Keyword.get(extra, :resource_uuid, record.uuid),
      metadata: %{"name" => Map.get(record, :name)}
    )

    result
  end

  defp tap_log(result, _action, _opts, _extra), do: result

  defp tap_broadcast({:ok, %Service{uuid: uuid}} = result) do
    broadcast_changed(uuid)
    result
  end

  defp tap_broadcast(result), do: result

  defp tap_broadcast_service({:ok, _} = result, service_uuid) do
    broadcast_changed(service_uuid)
    result
  end

  defp tap_broadcast_service(result, _service_uuid), do: result

  @doc false
  # Shared with the sibling contexts (price options, regular slots, imports).
  def broadcast_changed(service_uuid) do
    case PhoenixKit.Config.pubsub_server() do
      nil ->
        :ok

      pubsub ->
        Phoenix.PubSub.broadcast(
          pubsub,
          @services_topic,
          {:bookings_service_changed, service_uuid}
        )
    end
  rescue
    _ -> :ok
  end
end
