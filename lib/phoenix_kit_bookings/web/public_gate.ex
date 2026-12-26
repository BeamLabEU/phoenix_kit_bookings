defmodule PhoenixKitBookings.Web.PublicGate do
  @moduledoc """
  `on_mount` hook of the public `live_session` (`Web.Routes.generate/1`):
  while the module is disabled its public pages answer 404, as if the routes
  were not there. The admin pages close on their own (`Scope.can?/2` gates
  on enablement); the public ones would otherwise keep listing services and
  taking bookings.

  The manage page stays open, so a guest can still look at or cancel a
  booking made before the module was turned off — the link is in their
  confirmation mail. `Bookings.create_booking/4` and the event sign-up refuse
  `source: "public"` while disabled too, and the embeddable widget shows its
  not-taking-bookings notice.
  """

  alias PhoenixKitBookings.Web.Public.ManageLive

  defmodule NotFoundError do
    @moduledoc "Raised on a public Bookings page while the module is disabled (a 404)."
    defexception message: "Bookings is not enabled", plug_status: 404
  end

  def on_mount(:enabled, _params, _session, socket) do
    if socket.view == ManageLive or PhoenixKitBookings.enabled?() do
      {:cont, socket}
    else
      raise NotFoundError
    end
  end
end
