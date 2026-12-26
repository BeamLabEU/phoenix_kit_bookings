defmodule PhoenixKitBookings.Paths do
  @moduledoc """
  Every path this module navigates to, in one place, all routed through
  `PhoenixKit.Utils.Routes.path/1` for prefix/locale handling. Use
  `url/1`-based helpers for absolute links (emails).
  """

  alias PhoenixKit.Utils.Routes

  # ── Admin ────────────────────────────────────────────────────────────

  def admin_reservations, do: Routes.path("/admin/bookings/reservations")
  def admin_services, do: Routes.path("/admin/bookings/services")
  def admin_service_new, do: Routes.path("/admin/bookings/services/new")
  def admin_service_edit(uuid), do: Routes.path("/admin/bookings/services/#{uuid}/edit")
  def admin_reservations_url, do: Routes.url("/admin/bookings/reservations")
  def admin_events, do: Routes.path("/admin/bookings/events")
  def admin_hosts, do: Routes.path("/admin/bookings/hosts")

  # ── Public ───────────────────────────────────────────────────────────

  def public_index, do: Routes.path("/bookings")

  @doc """
  Core's log-in page, sending the visitor back to `return_to` (a local path)
  once signed in. Core drops a non-local `return_to`.
  """
  def login(return_to) when is_binary(return_to),
    do: Routes.path("/users/log-in") <> "?" <> URI.encode_query(%{"return_to" => return_to})

  def public_book(slug), do: Routes.path("/book/#{slug}")
  def public_book_url(slug), do: Routes.url("/book/#{slug}")
  def public_manage(token), do: Routes.path("/bookings/manage/#{token}")
  def public_manage_url(token), do: Routes.url("/bookings/manage/#{token}")
  def public_schedule, do: Routes.path("/bookings/schedule")
  def public_host(slug), do: Routes.path("/bookings/hosts/#{slug}")
  def public_event(uuid), do: Routes.path("/bookings/events/#{uuid}")
end
