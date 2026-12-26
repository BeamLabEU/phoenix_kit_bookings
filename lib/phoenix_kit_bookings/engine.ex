defmodule PhoenixKitBookings.Engine do
  @moduledoc """
  Adapter between the Bookings domain and `phoenix_live_calendar`'s booking
  rules engine (Layer 3: `BookingConfig` / `Availability` / `Constraints` /
  `TimeSlots`), plus the day/night path (`DayEngine`) the lib doesn't cover.

  ## Time frame

  All minute-unit math runs in the **site frame** — wall-clock time in the
  site's configured zone (core's `"time_zone"` setting: an IANA id, or a
  legacy fixed offset on a site that never touched the picker). v1
  services are physical (hotel / massage parlor / gym), so
  slots are shown and validated in venue-local time regardless of the
  viewer (the Cal.com `lockTimeZoneToggleOnBookingPage` behavior). Storage
  is always true UTC: `frame_to_utc/1` on the way in, `utc_to_frame/1` on
  the way out. Frame datetimes are UTC-tagged wall clocks; each conversion
  resolves the zone at the instant converted, so a named zone follows
  daylight saving on the date of the booking, not on the day it was made.

  Day/night services never touch clock time — dates are frame-free by the
  workspace's all-day convention.

  ## Unbounded duration

  `BookingConfig.effective_max_duration/1` treats `nil` as "same as
  `duration`", so a free-form service with no ceiling (`max_duration:
  nil`) maps to a large sentinel instead; real fit is still enforced by
  the availability-window check. (Candidate upstream tweak: an explicit
  unbounded semantic in the lib.)
  """

  alias PhoenixKitBookings.Engine.DayEngine
  alias PhoenixKitBookings.Schemas.{AvailabilityRule, Booking, Service}
  alias PhoenixLiveCalendar.{Availability, BookingConfig, Event}
  alias PhoenixLiveCalendar.Utils.{Constraints, TimeSlots}

  # 366 days in minutes — "no ceiling" sentinel for free-form services.
  @unbounded_minutes 527_040

  # ── Config mapping ───────────────────────────────────────────────────

  @doc "Maps a Service row onto the lib's `%BookingConfig{}` (minute units)."
  def booking_config(%Service{} = service) do
    {min_dur, max_dur} =
      if service.flexible_duration do
        {service.min_duration || service.duration, service.max_duration || @unbounded_minutes}
      else
        {nil, nil}
      end

    %BookingConfig{
      duration: service.duration,
      min_duration: min_dur,
      max_duration: max_dur,
      slot_interval: service.slot_interval,
      buffer_before: service.buffer_before,
      buffer_after: service.buffer_after,
      min_notice: service.min_notice,
      max_advance: service.max_advance,
      seats: service.seats,
      availability: [],
      timezone: nil
    }
  end

  @doc """
  Maps availability rules onto lib `%Availability{}` structs, with the same
  meaning `DayEngine.open_date?/2` gives them.

  The lib only reads a closed window on a date override, and answers no window
  at all for a day no rule mentions, so two things are settled here:

  - A closed weekday beats the open rules that cover it: those rules lose that
    weekday.
  - With no open rule at all the service is open except where closed, as it is
    with no rules: a synthetic full-day window keeps slot generation and
    validation consistent. Without it one blackout date would close every other
    day too.
  """
  def lib_availability([]), do: [full_day_window()]

  def lib_availability(rules) when is_list(rules) do
    closed = closed_weekdays(rules)
    windows = Enum.map(rules, &rule_window(&1, closed))

    if Enum.any?(rules, & &1.available),
      do: windows,
      else: [full_day_window(closed) | windows]
  end

  defp closed_weekdays(rules) do
    rules
    |> Enum.filter(&(not &1.available and is_nil(&1.date) and is_list(&1.days_of_week)))
    |> Enum.flat_map(& &1.days_of_week)
  end

  defp rule_window(%AvailabilityRule{} = rule, closed) do
    %Availability{
      days_of_week: open_days(rule, closed),
      date: rule.date,
      start_time: rule.start_time || ~T[00:00:00],
      end_time: rule.end_time || ~T[23:59:59],
      available: rule.available,
      resource_id: nil
    }
  end

  defp open_days(%AvailabilityRule{available: true, days_of_week: days}, closed)
       when is_list(days),
       do: days -- closed

  defp open_days(%AvailabilityRule{days_of_week: days}, _closed), do: days

  defp full_day_window(closed \\ []) do
    %Availability{
      days_of_week: [1, 2, 3, 4, 5, 6, 7] -- closed,
      start_time: ~T[00:00:00],
      end_time: ~T[23:59:59],
      available: true
    }
  end

  # ── Validation ───────────────────────────────────────────────────────

  @doc """
  Validates a booking request against the service's rules and the current
  active bookings. Advisory — `PhoenixKitBookings.Bookings.create_booking/4`
  re-runs it inside a locked transaction.

  `range` is `{starts_at_utc, ends_at_utc}` (DateTime, minute services) or
  `{:dates, starts_on, ends_on}` (day/night services).

  Returns `:ok | {:error, reason_atom, message}`.
  """
  def validate_request(service, rules, range, active_bookings, opts \\ [])

  def validate_request(
        %Service{time_unit: "minutes"} = service,
        rules,
        {%DateTime{} = starts_at, %DateTime{} = ends_at},
        active_bookings,
        opts
      ) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    extra_events = Keyword.get(opts, :extra_events, [])
    tz = site_tz()

    Constraints.validate_booking(
      to_frame(starts_at, tz),
      to_frame(ends_at, tz),
      booking_config(service),
      bookings_to_events(active_bookings, service, tz) ++ extra_events,
      now: to_frame(now, tz),
      availabilities: lib_availability(rules)
    )
  end

  def validate_request(
        %Service{time_unit: unit} = service,
        rules,
        {:dates, %Date{} = starts_on, %Date{} = ends_on},
        active_bookings,
        opts
      )
      when unit in ["day", "night"] do
    DayEngine.validate(service, rules, starts_on, ends_on, active_bookings,
      today: Keyword.get(opts, :today, today())
    )
  end

  def validate_request(_service, _rules, _range, _bookings, _opts),
    do: {:error, :invalid_range, "Request shape does not match the service's time unit"}

  # ── Slot / day generation for pickers ────────────────────────────────

  @doc """
  Bookable slots of a minute service on a frame-local date:
  `[{start_time, end_time, :available | :booked | :unavailable}]`.

  A slot whose stored instants would not be as long as the slot says is
  `:unavailable`: the lib builds the grid from minutes and does not know
  the spring-forward Sunday is 23 hours long (03:00–03:59 never happens in
  a European zone, so a 03:30–04:30 pick would be stored as 04:00–04:30 and
  a 02:30–03:30 one as thirty minutes) or that the fall-back Sunday repeats
  an hour.

  A slot `validate_request/5` would refuse is `:unavailable` too: one already
  past, inside `min_notice`, or beyond `max_advance`. Those are judged here
  against the site's clock. The lib reads the UTC clock against wall clocks in
  the site frame, which is off by the site's offset (west of UTC it hides slots
  that are still free), and it has no past check of its own.

  `tz` and `now` default to the site's setting and the clock; tests pass both.
  """
  def bookable_slots(service, rules, date, bookings, tz \\ site_tz(), now \\ DateTime.utc_now())

  def bookable_slots(
        %Service{time_unit: "minutes"} = service,
        rules,
        %Date{} = date,
        bookings,
        tz,
        %DateTime{} = now
      ) do
    frame_now = to_frame(now, tz)
    config = %{booking_config(service) | availability: nil, min_notice: 0, max_advance: nil}
    availability = lib_availability(rules)

    date
    |> TimeSlots.bookable_slots(config, availability, bookings_to_events(bookings, service, tz))
    |> Enum.map(fn {start_time, end_time, status} ->
      if slot_intact?(date, start_time, end_time, tz) and
           in_booking_window?(service, date, start_time, frame_now) and
           wrap_within_hours?(date, start_time, end_time, config, availability),
         do: {start_time, end_time, status},
         else: {start_time, end_time, :unavailable}
    end)
  end

  @doc """
  Marks `:booked` every `:available` slot (of `bookable_slots/6` on the
  frame-local `date`) that one of `events` overlaps once the slot is
  widened by the service's buffers — the same test the validator applies to
  `blocking_events/2` (a provider busy on another service).
  """
  def block_slots(slots, _service, _date, []), do: slots

  def block_slots(slots, %Service{} = service, %Date{} = date, events) do
    Enum.map(slots, fn
      {start_time, end_time, :available} = slot ->
        end_date = if Time.compare(end_time, start_time) == :gt, do: date, else: Date.add(date, 1)

        from =
          date
          |> DateTime.new!(start_time, "Etc/UTC")
          |> DateTime.add(-service.buffer_before * 60)

        until =
          end_date
          |> DateTime.new!(end_time, "Etc/UTC")
          |> DateTime.add(service.buffer_after * 60)

        busy? =
          Enum.any?(events, fn event ->
            DateTime.compare(event.start, until) == :lt and
              DateTime.compare(event.end, from) == :gt
          end)

        if busy?, do: {start_time, end_time, :booked}, else: slot

      slot ->
        slot
    end)
  end

  # The lib compares a slot's end as a time of day, so one whose end wraps
  # past midnight (23:00–00:00 in a window closing at 23:30) is drawn free
  # though the validator, which splits it at midnight, refuses it. Ask the
  # validator's availability check for exactly those slots.
  defp wrap_within_hours?(date, start_time, end_time, config, availability) do
    if Time.compare(end_time, start_time) == :gt do
      true
    else
      starts = DateTime.new!(date, start_time, "Etc/UTC")
      ends = DateTime.new!(Date.add(date, 1), end_time, "Etc/UTC")

      Constraints.validate_booking(starts, ends, config, [],
        now: DateTime.new!(date, ~T[00:00:00], "Etc/UTC"),
        availabilities: availability
      ) == :ok
    end
  end

  defp in_booking_window?(%Service{} = service, date, start_time, frame_now) do
    earliest = DateTime.add(frame_now, service.min_notice * 60, :second)

    DateTime.compare(DateTime.new!(date, start_time, "Etc/UTC"), earliest) != :lt and
      within_advance?(service, date, frame_now)
  end

  defp within_advance?(%Service{max_advance: nil}, _date, _frame_now), do: true

  defp within_advance?(%Service{max_advance: days}, date, frame_now) do
    Date.compare(date, Date.add(DateTime.to_date(frame_now), days)) != :gt
  end

  defp slot_intact?(date, start_time, end_time, tz) do
    # The end is on the next date when the slot crosses midnight.
    end_date = if Time.compare(end_time, start_time) == :gt, do: date, else: Date.add(date, 1)
    frame_span_intact?(date, start_time, end_date, end_time, tz)
  end

  @doc """
  True when the instants a frame-local span's wall clocks resolve to are as
  far apart as the wall clocks themselves say.

  False only on a daylight-saving day in a named zone. On the spring-forward
  day a clock inside the gap resolves to the instant after the jump, so
  03:00–03:30 collapses to nothing and 02:30–03:30 to thirty minutes — while
  02:30–03:00 is fine, its end IS the jump. On the fall-back day a start in
  the repeated hour resolves to its first occurrence, so 03:30–04:00 would
  store ninety minutes. Either way the stored booking is not the one the
  customer picked, so every picker refuses the span: `bookable_slots/6`
  marks such a slot `:unavailable`, and the public flow rejects a
  hand-picked one (free-form services have no slot grid to mark).

  `tz` defaults to the site's setting; tests pass a zone explicitly.
  """
  @spec frame_span_intact?(Date.t(), Time.t(), Date.t(), Time.t(), String.t()) :: boolean()
  def frame_span_intact?(date, start_time, end_date, end_time, tz \\ site_tz()) do
    nominal =
      NaiveDateTime.diff(
        NaiveDateTime.new!(end_date, end_time),
        NaiveDateTime.new!(date, start_time),
        :minute
      )

    resolved =
      DateTime.diff(from_frame(end_date, end_time, tz), from_frame(date, start_time, tz), :minute)

    resolved == nominal
  end

  @doc """
  Per-date remaining capacity of a day/night service over a date range:
  `%{date => remaining_seats}`. Closed dates map to `0`.
  """
  def day_capacity(%Service{} = service, rules, %Date{} = from, %Date{} = until, bookings) do
    DayEngine.capacity_by_date(service, rules, from, until, bookings)
  end

  # ── Event mapping ────────────────────────────────────────────────────

  @doc """
  Maps active bookings onto lib `%Event{}`s in the site frame.

  `overlap: seats > 1` is deliberate: with one seat the event must BLOCK
  (`Constraints.validate_no_overlap` rejects only `overlap: false`
  events); with pooled seats events must pass the overlap check and be
  COUNTED by `validate_capacity`/`slot_status` instead.

  Each event is pre-expanded by the service buffers
  (`[start - buffer_before, end + buffer_after)`) because the lib buffers
  only the REQUEST side: with both sides expanded, two consecutive
  bookings need a gap of `buffer_after + buffer_before` — the existing
  booking's cleanup plus the new booking's prep — which is the intended
  semantics for a shared per-service buffer config.

  `tz` defaults to the site's setting; callers that already resolved it
  pass it in, so a list of bookings costs one settings read and not two
  per booking.
  """
  def bookings_to_events(bookings, service, tz \\ site_tz())

  def bookings_to_events(bookings, %Service{} = service, tz) do
    pooled = service.seats > 1
    before_s = service.buffer_before * 60
    after_s = service.buffer_after * 60

    bookings
    |> Enum.filter(&(Booking.active?(&1) and not is_nil(&1.starts_at)))
    |> Enum.map(fn booking ->
      %Event{
        id: booking.uuid,
        title: "",
        start: booking.starts_at |> to_frame(tz) |> DateTime.add(-before_s, :second),
        end: booking.ends_at |> to_frame(tz) |> DateTime.add(after_s, :second),
        overlap: pooled,
        status: :confirmed
      }
    end)
  end

  @doc """
  Maps timed bookings onto ABSOLUTELY blocking events (`overlap: false`,
  no buffer expansion) — provider cross-service conflicts: a person can't
  be in two places regardless of the current service's seat pool.

  `tz` defaults to the site's setting, as in `bookings_to_events/3`.
  """
  def blocking_events(bookings, tz \\ site_tz()) do
    bookings
    |> Enum.filter(&(Booking.active?(&1) and not is_nil(&1.starts_at)))
    |> Enum.map(fn booking ->
      %Event{
        id: booking.uuid,
        title: "",
        start: to_frame(booking.starts_at, tz),
        end: to_frame(booking.ends_at, tz),
        overlap: false,
        status: :confirmed
      }
    end)
  end

  # ── Site time frame ──────────────────────────────────────────────────
  #
  # The frame is the site's wall clock tagged UTC, so the lib's minute
  # arithmetic never sees a zone. Both conversions resolve the site's zone
  # AT THE INSTANT BEING CONVERTED through core's helpers (`shift_to_offset/2`
  # in, `parse_datetime_local/2` out).
  #
  # They used to add one scalar, `offset_to_seconds/1` of the setting. Since
  # core 2.13.9 that setting holds an IANA id on any site that touched the
  # picker, and the scalar was first 0 (every slot rendered and stored as
  # UTC — three hours off in Tallinn) and, from 2.14.1, TODAY's offset — so a
  # booking made in September for a November 10:00 slot was stored an hour
  # early, and every existing booking from the other daylight-saving season
  # displayed an hour off.

  @doc """
  The site's timezone value — an IANA id such as `Europe/Tallinn`, or a
  legacy fixed offset such as `"2"` on a site that never touched the
  picker. `"0"` when settings are unreachable (`Settings.get_setting/2`
  already answers the default then).

  Every read is a settings query, so the operations that convert many
  values (`validate_request/5`, `bookable_slots/6`) read it ONCE and pass
  it down rather than letting `utc_to_frame/1` re-read per conversion.
  """
  @spec site_tz() :: String.t()
  def site_tz, do: PhoenixKit.Settings.get_setting("time_zone", "0")

  @doc "Shifts a true-UTC datetime into the site frame (UTC-tagged wall clock)."
  @spec utc_to_frame(DateTime.t()) :: DateTime.t()
  def utc_to_frame(%DateTime{} = dt), do: to_frame(dt, site_tz())

  @doc "Reads a site-frame wall clock back as the true UTC instant."
  @spec frame_to_utc(DateTime.t()) :: DateTime.t()
  def frame_to_utc(%DateTime{} = dt), do: from_frame(dt, site_tz())

  @doc "Builds a true-UTC datetime from a frame-local date + time."
  @spec frame_to_utc(Date.t(), Time.t()) :: DateTime.t()
  def frame_to_utc(%Date{} = date, %Time{} = time), do: from_frame(date, time, site_tz())

  @doc """
  `utc_to_frame/1` for an explicit zone value (an IANA id or a legacy
  offset) — the site setting is read by the one-argument form.
  """
  @spec to_frame(DateTime.t(), String.t()) :: DateTime.t()
  def to_frame(%DateTime{} = dt, tz) do
    dt
    |> PhoenixKit.Utils.Date.shift_to_offset(tz)
    |> DateTime.to_naive()
    |> DateTime.from_naive!("Etc/UTC")
  end

  @doc """
  `frame_to_utc/1,2` for an explicit zone value.

  A wall clock that does not exist (spring-forward gap) resolves to the
  instant the clocks jump to; one that happens twice (fall-back overlap)
  resolves to the first occurrence — core's `parse_datetime_local/2` rules.
  """
  @spec from_frame(DateTime.t(), String.t()) :: DateTime.t()
  def from_frame(%DateTime{} = dt, tz) do
    from_frame(DateTime.to_date(dt), DateTime.to_time(dt), tz)
  end

  @doc "`from_frame/2` for a frame-local date + time."
  @spec from_frame(Date.t(), Time.t(), String.t()) :: DateTime.t()
  def from_frame(%Date{} = date, %Time{} = time, tz) do
    wall = "#{Date.to_iso8601(date)}T#{Calendar.strftime(time, "%H:%M:%S")}"
    {micro, precision} = time.microsecond

    case PhoenixKit.Utils.Date.parse_datetime_local(wall, tz) do
      # The wall-clock string carries whole seconds; put the microseconds back
      # so a frame round-trips exactly.
      {:ok, utc} -> %{DateTime.add(utc, micro, :microsecond) | microsecond: {micro, precision}}
      # An unresolvable zone value degrades to UTC — the same default the
      # scalar path answered with 0.
      _ -> DateTime.new!(date, time, "Etc/UTC")
    end
  end

  @doc "Today's date in the site frame."
  @spec today() :: Date.t()
  def today, do: DateTime.utc_now() |> utc_to_frame() |> DateTime.to_date()
end
