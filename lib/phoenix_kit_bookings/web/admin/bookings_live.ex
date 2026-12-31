defmodule PhoenixKitBookings.Web.Admin.BookingsLive do
  @moduledoc """
  Admin reservations list: status filter tabs (pending is the approval
  queue), confirm/cancel actions, live updates via the admin PubSub topic.
  """

  use PhoenixKitWeb, :live_view
  use Gettext, backend: PhoenixKitBookings.Gettext

  require Logger

  alias PhoenixKitBookings.{Bookings, Errors, Policy}
  alias PhoenixKitBookings.Web.Format

  @list_limit 200

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      case PhoenixKit.Config.pubsub_server() do
        nil -> :ok
        pubsub -> Phoenix.PubSub.subscribe(pubsub, Bookings.admin_topic())
      end
    end

    # The tab's landing page (redirect_to_first_subtab lands here), so the
    # header trail is "Admin Panel / Bookings" — the module is the title.
    {:ok, assign(socket, page_title: gettext("Bookings"), filter: "upcoming")}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    filter =
      if params["filter"] in ["upcoming", "pending", "confirmed", "cancelled", "all"],
        do: params["filter"],
        else: "upcoming"

    {:noreply, socket |> assign(filter: filter) |> load_bookings()}
  end

  defp load_bookings(socket) do
    scope = scope(socket)

    # The two queues read soonest first. The lists that reach into the past read
    # newest first, or the limit would cut exactly the bookings being looked for.
    opts =
      case socket.assigns.filter do
        "upcoming" -> [upcoming: true]
        "pending" -> [status: "pending"]
        "all" -> [order: :desc]
        status -> [status: status, order: :desc]
      end

    opts = Keyword.put(opts, :limit, @list_limit)

    visible = Policy.visible_services(scope, include_trashed: true)
    services = Map.new(visible, &{&1.uuid, &1})

    # Site-wide managers see everything; base-permission holders only the
    # reservations of their own services.
    opts =
      if Policy.manage_all?(scope),
        do: opts,
        else: Keyword.put(opts, :service_uuids, Enum.map(visible, & &1.uuid))

    count_opts =
      if Policy.manage_all?(scope), do: [], else: [service_uuids: Enum.map(visible, & &1.uuid)]

    bookings = Bookings.list_bookings(opts)

    unit_names =
      bookings
      |> Enum.map(& &1.unit_uuid)
      |> Enum.reject(&is_nil/1)
      |> case do
        [] -> %{}
        uuids -> PhoenixKitBookings.Services.unit_names(uuids)
      end

    assign(socket,
      bookings: bookings,
      truncated: length(bookings) >= @list_limit,
      services: services,
      unit_names: unit_names,
      counts: Bookings.count_by_status(count_opts)
    )
  end

  defp scope(socket), do: socket.assigns[:phoenix_kit_current_scope]

  @impl true
  def handle_info({:bookings_changed, _service_uuid}, socket) do
    {:noreply, load_bookings(socket)}
  end

  # Anything else — another broadcast on a shared topic, a mailer's test
  # adapter reporting to the process that sent an email — is not for this
  # page, and must not crash it. Logged at debug, so a dropped one can be
  # found.
  def handle_info(message, socket) do
    Logger.debug("BookingsLive ignored unhandled message: #{inspect(message)}")
    {:noreply, socket}
  end

  @impl true
  def handle_event("confirm", %{"uuid" => uuid}, socket) do
    with %{status: "pending"} = booking <- Bookings.get_booking(uuid),
         {:ok, _} <- Policy.confirm_booking(scope(socket), booking) do
      {:noreply, socket |> put_flash(:info, gettext("Booking confirmed.")) |> load_bookings()}
    else
      {:error, reason, _} ->
        {:noreply, socket |> put_flash(:error, Errors.message(reason)) |> load_bookings()}

      _ ->
        {:noreply, put_flash(socket, :error, Errors.message(:unknown))}
    end
  end

  def handle_event("cancel", %{"uuid" => uuid}, socket) do
    with %{} = booking <- Bookings.get_booking(uuid),
         {:ok, _} <- Policy.cancel_booking(scope(socket), booking) do
      {:noreply, socket |> put_flash(:info, gettext("Booking cancelled.")) |> load_bookings()}
    else
      {:error, reason, _} ->
        {:noreply, socket |> put_flash(:error, Errors.message(reason)) |> load_bookings()}

      _ ->
        {:noreply, put_flash(socket, :error, Errors.message(:unknown))}
    end
  end

  defp filter_tabs(counts) do
    total = counts |> Map.values() |> Enum.sum()

    [
      %{id: "upcoming", label: gettext("Upcoming"), badge: nil, patch: filter_patch("upcoming")},
      %{
        id: "pending",
        label: gettext("Pending"),
        badge: Map.get(counts, "pending", 0),
        patch: filter_patch("pending")
      },
      %{
        id: "confirmed",
        label: gettext("Confirmed"),
        badge: Map.get(counts, "confirmed", 0),
        patch: filter_patch("confirmed")
      },
      %{
        id: "cancelled",
        label: gettext("Cancelled"),
        badge: Map.get(counts, "cancelled", 0),
        patch: filter_patch("cancelled")
      },
      %{id: "all", label: gettext("All"), badge: total, patch: filter_patch("all")}
    ]
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="flex flex-col w-full px-4 py-8 gap-6">
      <div>
        <h2 class="text-2xl font-bold">{gettext("Reservations")}</h2>
        <p class="text-sm text-base-content/60 mt-1">
          {gettext("All bookings across services. Pending entries hold their seat until approved or cancelled.")}
        </p>
      </div>

      <%!-- Core's <.nav_tabs>, boxed like before. filter_patch/1 URLs are
           already prefixed — :patch passes through verbatim, so the helper
           stays exactly as it was. --%>
      <.nav_tabs class="w-fit" active_tab={@filter} tabs={filter_tabs(@counts)} />

      <%!-- `fit` drops columns that have no room; the card view (always on a
           phone, by the toggle elsewhere) is where those can still be read. --%>
      <.table_default
        id="bookings-table"
        fit
        toggleable={@bookings != []}
        items={@bookings}
        wrapper_class="card bg-base-100 shadow-lg overflow-x-auto overflow-y-clip"
      >
        <.table_default_header>
          <.table_default_row>
            <.table_default_header_cell lead>{gettext("When")}</.table_default_header_cell>
            <.table_default_header_cell priority={1}>{gettext("Service")}</.table_default_header_cell>
            <.table_default_header_cell priority={2}>{gettext("Customer")}</.table_default_header_cell>
            <.table_default_header_cell priority={3}>{gettext("Status")}</.table_default_header_cell>
            <.table_default_header_cell class="text-right">{gettext("Actions")}</.table_default_header_cell>
          </.table_default_row>
        </.table_default_header>
        <.table_default_body>
          <.table_default_row :for={booking <- @bookings} id={"booking-#{booking.uuid}"}>
            <.table_default_cell lead class="text-sm">
              {Format.format_range(booking)}
            </.table_default_cell>
            <.table_default_cell class="text-sm">
              <.service_details booking={booking} services={@services} unit_names={@unit_names} />
            </.table_default_cell>
            <.table_default_cell class="text-sm">
              <.customer_details booking={booking} />
            </.table_default_cell>
            <.table_default_cell>
              <.status_details booking={booking} />
            </.table_default_cell>
            <.table_default_cell class="text-right">
              <.row_actions booking={booking} />
            </.table_default_cell>
          </.table_default_row>
          <.table_default_row :if={@bookings == []}>
            <.table_default_cell colspan={5} class="text-center text-base-content/50 py-8">
              {gettext("No bookings match this view.")}
            </.table_default_cell>
          </.table_default_row>
        </.table_default_body>
        <:card_body :let={booking}>
          <div class="text-sm font-medium">
            {Format.format_range(booking)}
          </div>
          <div class="text-sm">
            <.service_details booking={booking} services={@services} unit_names={@unit_names} />
          </div>
          <div class="text-sm">
            <.customer_details booking={booking} />
          </div>
          <div class="text-sm">
            <.status_details booking={booking} />
          </div>
        </:card_body>
        <:card_actions :let={booking}>
          <.row_actions booking={booking} />
        </:card_actions>
      </.table_default>

      <p :if={@truncated} class="text-sm text-base-content/60">
        {gettext("Showing the first %{count} bookings of this view.", count: length(@bookings))}
      </p>
    </div>
    """
  end

  attr(:booking, :map, required: true)
  attr(:services, :map, required: true)
  attr(:unit_names, :map, required: true)

  defp service_details(assigns) do
    ~H"""
    {service_name(@services, @booking.service_uuid)}
    <div :if={@unit_names[@booking.unit_uuid]} class="text-xs text-base-content/50">
      {@unit_names[@booking.unit_uuid]}
    </div>
    <div :if={@booking.total_price} class="text-xs text-base-content/50">
      {PhoenixKitBookings.Pricing.format(@booking.total_price, @booking.currency)}
    </div>
    """
  end

  attr(:booking, :map, required: true)

  defp customer_details(assigns) do
    ~H"""
    <div>{@booking.customer_name || "—"}</div>
    <div class="text-xs text-base-content/50">{@booking.customer_email}</div>
    <div :if={@booking.customer_phone} class="text-xs text-base-content/50">
      {@booking.customer_phone}
    </div>
    <%!-- On one line: `whitespace-pre-line` shows the template's own line breaks. --%>
    <div :if={@booking.notes} class="text-xs text-base-content/70 whitespace-pre-line max-w-xs mt-1">{@booking.notes}</div>
    <div
      :if={regular_slot_conflict?(@booking)}
      class="badge badge-warning badge-sm mt-1"
      title={regular_slot_title(@booking)}
    >
      {gettext("in a regular slot")}
    </div>
    """
  end

  attr(:booking, :map, required: true)

  defp status_details(assigns) do
    ~H"""
    <.status_badge status={@booking.status} label={Format.status_label(@booking.status)} color={Format.status_badge(@booking.status)} size={:md} />
    <div :if={@booking.source == "admin"} class="text-xs text-base-content/50">
      {gettext("by admin")}
    </div>
    <div :if={@booking.source == "import"} class="text-xs text-base-content/50">
      {gettext("imported (%{source})", source: @booking.external_source)}
    </div>
    <div :if={@booking.event_uuid} class="text-xs text-base-content/50">
      {gettext("event seat")}
    </div>
    """
  end

  attr(:booking, :map, required: true)

  defp row_actions(assigns) do
    ~H"""
    <div class="join">
      <button
        :if={@booking.status == "pending"}
        class="btn btn-xs btn-success join-item"
        phx-click="confirm"
        phx-value-uuid={@booking.uuid}
      >
        {gettext("Approve")}
      </button>
      <button
        :if={@booking.status in ["pending", "confirmed"] and @booking.source != "import"}
        class="btn btn-xs btn-ghost join-item"
        phx-click="cancel"
        phx-value-uuid={@booking.uuid}
        data-confirm={gettext("Cancel this booking?")}
      >
        {gettext("Cancel")}
      </button>
    </div>
    """
  end

  defp filter_patch("upcoming"), do: PhoenixKitBookings.Paths.admin_reservations()

  defp filter_patch(filter),
    do: PhoenixKitBookings.Paths.admin_reservations() <> "?filter=#{filter}"

  defp regular_slot_conflict?(%{metadata: %{"regular_slot_conflicts" => [_ | _]}}), do: true
  defp regular_slot_conflict?(_booking), do: false

  defp regular_slot_title(%{metadata: %{"regular_slot_conflicts" => conflicts}}) do
    holders =
      Enum.map_join(conflicts, ", ", fn c -> c["holder_name"] || c["holder_email"] || "—" end)

    gettext("Usually %{holders}'s time", holders: holders)
  end

  defp service_name(services, uuid) do
    case services[uuid] do
      nil -> "—"
      service -> service.name
    end
  end
end
