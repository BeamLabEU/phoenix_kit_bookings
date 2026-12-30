defmodule PhoenixKitBookings.ServicesTest do
  use PhoenixKitBookings.DataCase, async: true

  alias PhoenixKitBookings.Services

  describe "create_service/2" do
    test "creates with a generated slug" do
      {:ok, service} =
        Services.create_service(%{"name" => "Hot Stone Massage!", "time_unit" => "minutes"})

      assert service.slug =~ ~r/^hot-stone-massage/
      assert service.status == "active"
    end

    test "rejects an invalid time_unit and inverted duration bounds" do
      {:error, changeset} =
        Services.create_service(%{"name" => "X", "time_unit" => "weeks"})

      assert %{time_unit: _} = errors_on(changeset)

      {:error, changeset} =
        Services.create_service(%{
          "name" => "X",
          "time_unit" => "minutes",
          "flexible_duration" => true,
          "min_duration" => 120,
          "max_duration" => 30
        })

      assert %{max_duration: _} = errors_on(changeset)
    end

    test "bounds max_advance so the picker's date math stays in the calendar" do
      {:error, changeset} =
        Services.create_service(%{"name" => "Far", "max_advance" => 9_999_999})

      assert %{max_advance: _} = errors_on(changeset)
      assert {:ok, _} = Services.create_service(%{"name" => "Ten years", "max_advance" => 3650})
    end

    test "enforces slug uniqueness" do
      {:ok, _} = Services.create_service(%{"name" => "A", "slug" => "the-slug"})
      {:error, changeset} = Services.create_service(%{"name" => "B", "slug" => "the-slug"})

      assert %{slug: _} = errors_on(changeset)
    end
  end

  describe "update_service/3 — time unit" do
    test "refuses a timed <-> dated switch while bookings are upcoming" do
      service = slot_service_fixture()
      starts = DateTime.new!(Date.add(Date.utc_today(), 1), ~T[10:00:00], "Etc/UTC")

      {:ok, _} =
        PhoenixKitBookings.Bookings.create_booking(
          service,
          {starts, DateTime.add(starts, 3600, :second)},
          customer_attrs()
        )

      assert {:error, changeset} = Services.update_service(service, %{"time_unit" => "night"})
      assert %{time_unit: [message]} = errors_on(changeset)
      # In the form's words, and saying what blocks the switch.
      assert message =~ "Minutes and Nights or Days"
      assert message =~ "1 upcoming booking"
      refute message =~ "date bookings"
      refute message =~ "mported"
      assert Services.get_service(service.uuid).time_unit == "minutes"

      # Other fields still save.
      assert {:ok, _} = Services.update_service(service, %{"name" => "Renamed"})
    end

    test "says that imported bookings can't be cancelled here" do
      service = slot_service_fixture()
      starts = DateTime.new!(Date.add(Date.utc_today(), 1), ~T[10:00:00], "Etc/UTC")

      {:ok, _} =
        PhoenixKitBookings.Imports.sync_bookings(service, "crm", [
          %{external_id: "a", range: {starts, DateTime.add(starts, 3600, :second)}}
        ])

      assert {:error, changeset} = Services.update_service(service, %{"time_unit" => "night"})
      assert %{time_unit: [message]} = errors_on(changeset)
      assert message =~ "1 imported booking"
      refute message =~ "upcoming booking"
      assert message =~ "Imported bookings can't be cancelled here"
    end

    test "judges the switch on the stored unit, not a stale page's" do
      stale = hotel_service_fixture()
      {:ok, timed} = Services.update_service(stale, %{"time_unit" => "minutes"})
      starts = DateTime.new!(Date.add(Date.utc_today(), 1), ~T[10:00:00], "Etc/UTC")

      {:ok, _} =
        PhoenixKitBookings.Bookings.create_booking(
          timed,
          {starts, DateTime.add(starts, timed.duration * 60, :second)},
          customer_attrs()
        )

      # night -> day by the page's struct, minutes -> day in the table.
      assert {:error, changeset} = Services.update_service(stale, %{"time_unit" => "day"})
      assert %{time_unit: _} = errors_on(changeset)
      assert Services.get_service(stale.uuid).time_unit == "minutes"
    end

    test "a currency too long in code points is a field error" do
      # 6 graphemes, 12 code points: over VARCHAR(10).
      flags = String.duplicate("\u{1F1EA}\u{1F1EA}", 6)

      assert {:error, changeset} =
               Services.update_service(slot_service_fixture(), %{"currency" => flags})

      assert %{currency: _} = errors_on(changeset)
    end

    test "allows day <-> night, and any switch on an empty service" do
      hotel = hotel_service_fixture()
      d = Date.add(Date.utc_today(), 2)

      {:ok, _} =
        PhoenixKitBookings.Bookings.create_booking(
          hotel,
          {:dates, d, Date.add(d, 1)},
          customer_attrs()
        )

      assert {:ok, %{time_unit: "day"}} = Services.update_service(hotel, %{"time_unit" => "day"})

      empty = slot_service_fixture()

      assert {:ok, %{time_unit: "night"}} =
               Services.update_service(empty, %{"time_unit" => "night"})
    end
  end

  describe "availability rules" do
    test "minute services require times; day services forbid them" do
      slot = slot_service_fixture()
      hotel = hotel_service_fixture()

      {:error, changeset} = Services.add_rule(slot, %{"days_of_week" => [1]})
      assert %{start_time: _} = errors_on(changeset)

      {:ok, _} =
        Services.add_rule(slot, %{
          "days_of_week" => [1],
          "start_time" => "09:00:00",
          "end_time" => "17:00:00"
        })

      {:error, changeset} =
        Services.add_rule(hotel, %{
          "days_of_week" => [1],
          "start_time" => "09:00:00",
          "end_time" => "17:00:00"
        })

      assert %{start_time: _} = errors_on(changeset)

      {:ok, _} = Services.add_rule(hotel, %{"days_of_week" => [1, 2, 3]})
    end

    test "rejects a rule that applies to nothing and bad weekdays" do
      slot = slot_service_fixture()

      {:error, changeset} =
        Services.add_rule(slot, %{"start_time" => "09:00:00", "end_time" => "17:00:00"})

      assert %{days_of_week: _} = errors_on(changeset)

      {:error, changeset} =
        Services.add_rule(slot, %{
          "days_of_week" => [0, 8],
          "start_time" => "09:00:00",
          "end_time" => "17:00:00"
        })

      assert %{days_of_week: _} = errors_on(changeset)
    end
  end

  describe "lifecycle" do
    test "trash → restore → permanent delete" do
      service = slot_service_fixture()

      {:ok, trashed} = Services.trash_service(service)
      assert trashed.status == "trashed"
      refute Enum.any?(Services.list_services(), &(&1.uuid == service.uuid))
      assert Enum.any?(Services.list_services(status: "trashed"), &(&1.uuid == service.uuid))

      {:ok, restored} = Services.restore_service(trashed)
      assert restored.status == "active"

      {:ok, _} = Services.trash_service(restored)
      {:ok, _} = Services.delete_service(restored)
      assert Services.get_service(service.uuid) == nil
    end

    test "restore brings back the status the service had before the trash" do
      service = slot_service_fixture()
      {:ok, hidden} = Services.set_status(service, "inactive")

      {:ok, trashed} = Services.trash_service(hidden)
      {:ok, restored} = Services.restore_service(trashed)
      assert restored.status == "inactive"
      refute Map.has_key?(restored.settings, "status_before_trash")

      {:ok, active} = Services.set_status(restored, "active")
      {:ok, trashed} = Services.trash_service(active)
      # Trashing again from the trash keeps the status from before.
      {:ok, trashed} = Services.trash_service(trashed)
      assert {:ok, %{status: "active"}} = Services.restore_service(trashed)
    end

    test "trash and restore answer for the stored row, not a stale struct" do
      stale = slot_service_fixture()
      {:ok, hidden} = Services.set_status(stale, "inactive")

      # A sync records its read in `settings` after the caller loaded the row.
      hidden
      |> Ecto.Changeset.change(settings: %{"import_fetched_at" => %{"ical/bookings" => "x"}})
      |> Repo.update!()

      {:ok, trashed} = Services.trash_service(stale)
      assert trashed.settings["import_fetched_at"] == %{"ical/bookings" => "x"}

      {:ok, restored} = Services.restore_service(stale)
      assert restored.status == "inactive"
      assert restored.settings == %{"import_fetched_at" => %{"ical/bookings" => "x"}}

      # Restored and activated meanwhile: a second restore changes nothing.
      {:ok, _} = Services.set_status(restored, "active")
      assert {:ok, %{status: "active"}} = Services.restore_service(trashed)
    end

    test "a service trashed without a recorded status comes back inactive" do
      service = slot_service_fixture()
      {:ok, trashed} = Services.trash_service(service)

      legacy =
        trashed
        |> Ecto.Changeset.change(settings: %{})
        |> Repo.update!()

      assert {:ok, %{status: "inactive"}} = Services.restore_service(legacy)
    end

    test "get_active_service_by_slug ignores inactive and trashed" do
      service = slot_service_fixture()
      assert Services.get_active_service_by_slug(service.slug)

      {:ok, _} = Services.set_status(service, "inactive")
      assert Services.get_active_service_by_slug(service.slug) == nil
    end

    test "get_service survives a forged uuid" do
      assert Services.get_service("not-a-uuid") == nil
    end
  end
end
