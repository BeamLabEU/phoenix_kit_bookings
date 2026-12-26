defmodule PhoenixKitBookings.Web.DisabledModuleTest do
  @moduledoc """
  A disabled module closes its public surface. Not async: enablement is one
  site-wide setting, and the suite's other tests need it on.
  """
  use PhoenixKitBookings.LiveCase, async: false

  alias PhoenixKitBookings.Bookings

  defp with_module_disabled(fun) do
    PhoenixKitBookings.disable_system()

    try do
      fun.()
    after
      PhoenixKitBookings.enable_system()
    end
  end

  test "public pages 404, public bookings are refused, the manage page stays", %{conn: conn} do
    service = slot_service_fixture()
    starts = DateTime.new!(Date.add(Date.utc_today(), 1), ~T[10:00:00], "Etc/UTC")
    range = {starts, DateTime.add(starts, 3600, :second)}
    {:ok, booking} = Bookings.create_booking(service, range, customer_attrs())

    with_module_disabled(fn ->
      refute PhoenixKitBookings.enabled?()

      for path <- ["/bookings", "/book/#{service.slug}", "/bookings/schedule"] do
        assert_error_sent(404, fn -> get(conn, path) end)
      end

      later = {DateTime.add(starts, 7200, :second), DateTime.add(starts, 10_800, :second)}

      assert {:error, :service_unavailable, _} =
               Bookings.create_booking(service, later, customer_attrs())

      assert {:ok, _} = Bookings.create_booking(service, later, customer_attrs(), source: "admin")

      {:ok, _view, html} = live(conn, "/bookings/manage/#{Bookings.manage_token(booking)}")
      assert html =~ service.name
    end)
  end
end
