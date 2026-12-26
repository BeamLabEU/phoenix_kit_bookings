defmodule PhoenixKitBookings.Web.Admin.SettingsLive do
  @moduledoc """
  Module settings: the self-service policy. Only `bookings.manage_all`
  holders may view or save (the settings decide what everyone ELSE may
  do, so base-permission holders have no business here).
  """

  use PhoenixKitWeb, :live_view
  use Gettext, backend: PhoenixKitBookings.Gettext

  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitBookings.Policy

  @impl true
  def mount(_params, _session, socket) do
    if Policy.manage_all?(socket.assigns[:phoenix_kit_current_scope]) do
      {:ok,
       assign(socket,
         page_section: gettext("Settings"),
         page_section_path: Routes.path("/admin/settings"),
         page_crumbs: [],
         page_title: gettext("Bookings"),
         user_services_enabled: Policy.user_services_enabled?(),
         max_services: Policy.max_services_per_user(),
         notify_email: Settings.get_setting("bookings_notify_email", "")
       )}
    else
      {:ok,
       socket
       |> put_flash(:error, gettext("You don't have access to the Bookings settings."))
       |> push_navigate(to: Routes.path("/admin"))}
    end
  end

  @impl true
  def handle_event("save", %{"settings" => params}, socket) do
    notify_email = params |> Map.get("notify_email") |> trimmed()

    cond do
      not Policy.manage_all?(socket.assigns[:phoenix_kit_current_scope]) ->
        {:noreply, socket}

      # A typo here silently stops the regular-slot warnings, so a value that
      # cannot be an address is refused before anything is saved.
      notify_email != "" and not Regex.match?(~r/\A[^\s@]+@[^\s@]+\.[^\s@]+\z/, notify_email) ->
        {:noreply,
         put_flash(socket, :error, gettext("The notification address is not a valid email."))}

      true ->
        save(socket, params, notify_email)
    end
  end

  defp trimmed(value) when is_binary(value), do: String.trim(value)
  defp trimmed(_value), do: ""

  defp save(socket, params, notify_email) do
    enabled = params["user_services_enabled"] == "true"
    max = parse_max(params["max_services_per_user"])

    Settings.update_boolean_setting_with_module(
      "bookings_user_services_enabled",
      enabled,
      "bookings"
    )

    Settings.update_setting_with_module(
      "bookings_max_services_per_user",
      Integer.to_string(max),
      "bookings"
    )

    Settings.update_setting_with_module("bookings_notify_email", notify_email, "bookings")

    {:noreply,
     socket
     |> put_flash(:info, gettext("Settings saved."))
     |> assign(user_services_enabled: enabled, max_services: max, notify_email: notify_email)}
  end

  defp parse_max(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, _} when n >= 0 -> n
      _ -> 1
    end
  end

  defp parse_max(_value), do: 1

  @impl true
  def render(assigns) do
    ~H"""
    <div class="flex flex-col w-full px-4 py-8 gap-6 max-w-2xl">
      <div>
        <h2 class="text-2xl font-bold">{gettext("Bookings Settings")}</h2>
        <p class="text-sm text-base-content/60 mt-1">
          {gettext("Control whether users with the base Bookings permission can set up their own bookable services.")}
        </p>
      </div>

      <form phx-submit="save" class="card bg-base-100 shadow-lg">
        <div class="card-body gap-4">
          <label class="label cursor-pointer justify-start gap-3">
            <input type="hidden" name="settings[user_services_enabled]" value="false" />
            <input
              type="checkbox"
              name="settings[user_services_enabled]"
              value="true"
              checked={@user_services_enabled}
              class="toggle"
            />
            <span class="fieldset-legend">
              {gettext("Users may create their own services")}
            </span>
          </label>

          <label class="fieldset max-w-xs">
            <span class="fieldset-legend text-sm">
              {gettext("Services per user (0 = unlimited)")}
            </span>
            <input
              type="number"
              name="settings[max_services_per_user]"
              value={@max_services}
              min="0"
              class="input"
            />
          </label>

          <label class="fieldset max-w-md">
            <span class="fieldset-legend text-sm">
              {gettext("Owner notifications go to (site services)")}
            </span>
            <input
              type="email"
              name="settings[notify_email]"
              value={@notify_email}
              class="input"
              placeholder={gettext("blank = no email")}
            />
            <span class="text-xs text-base-content/50">
              {gettext("Where booking requests waiting for approval, and warnings about someone booking another customer's regular slot, go for a service without an owner. A user-owned service tells its owner.")}
            </span>
          </label>

          <p class="text-xs text-base-content/50">
            {gettext("Users manage only the services they own. Granting \"Manage all bookings\" lifts a user to site-wide management.")}
          </p>

          <div>
            <button type="submit" class="btn btn-primary">{gettext("Save")}</button>
          </div>
        </div>
      </form>
    </div>
    """
  end
end
