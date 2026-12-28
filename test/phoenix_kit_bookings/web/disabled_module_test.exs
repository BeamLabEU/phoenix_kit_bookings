defmodule PhoenixKitBookings.Web.DisabledModuleTest do
  @moduledoc """
  A disabled module closes its public surface. Not async: enablement is one
  site-wide setting, and the suite's other tests need it on.
  """
  use PhoenixKitBookings.LiveCase, async: false

  import Swoosh.TestAssertions

  alias PhoenixKitBookings.{Bookings, Services}
  alias PhoenixKitBookings.Schemas.WaitlistEntry
  alias PhoenixKitBookings.Test.Repo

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

  test "a guest's cancel while the module is off leaves the waitlist open" do
    service = slot_service_fixture()
    {booking, entry} = booked_with_waiter(service)

    assert_email_sent(fn email -> assert email.subject =~ "Booking confirmed" end)

    with_module_disabled(fn -> {:ok, _} = Bookings.cancel_booking(booking) end)

    assert %{status: "open"} = Repo.get(WaitlistEntry, entry.uuid)

    # Nor is the guest sent to a page that answers 404.
    assert_email_sent(fn email ->
      assert email.subject =~ "Booking cancelled"
      refute email.text_body =~ "Book again"
      true
    end)
  end

  test "so does a cancel on a service that takes no public bookings" do
    for change <- [%{"status" => "inactive"}, %{"bookable_online" => false}] do
      service = slot_service_fixture()
      {booking, entry} = booked_with_waiter(service)

      {:ok, _} =
        case change do
          %{"status" => status} -> Services.set_status(service, status)
          attrs -> Services.update_service(service, attrs)
        end

      {:ok, _} = Bookings.cancel_booking(booking)

      assert %{status: "open"} = Repo.get(WaitlistEntry, entry.uuid)
    end
  end

  defp booked_with_waiter(service) do
    date = Date.add(Date.utc_today(), 1)
    starts = DateTime.new!(date, ~T[10:00:00], "Etc/UTC")
    range = {starts, DateTime.add(starts, 3600, :second)}
    {:ok, booking} = Bookings.create_booking(service, range, customer_attrs())

    {:ok, entry} =
      Bookings.join_waitlist(service, %{
        "date" => Date.to_iso8601(date),
        "customer_name" => "Waiter",
        "customer_email" => "waiter@example.com"
      })

    {booking, entry}
  end
end
