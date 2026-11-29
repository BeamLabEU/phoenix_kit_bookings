# Follow-up — general review since 0.2.0

2026-11-29: how Claude's findings (`CLAUDE_REVIEW.md`) were resolved. This is not a PR folder. 391 → 402 tests, all
green against a reachable database. `mix precommit` is clean.

## BUG

- **Counted RRULE:** COUNT is applied across the whole walk, and pre-window starts are dropped before the per-rule cap
  (`Parser.generate/5`). Test: `COUNT=3000` from 2021 imports the window's 364 occurrences, and a COUNT that ends before
  the window imports none.
- **Expensive feed:**
  - `expand_all/3` drops pre-window starts before building maps and halts once the running total passes 20 000.
  - The parse runs in a monitored process with a 20 s deadline and a 256 MB `max_heap_size`. Either limit gives
    `{:error, :too_many_events}`, which deletes nothing.
  - Measured on 5 MB feeds: the all-past one stops at the deadline (it used to take minutes), and the in-window one is
    refused in 1.6 s.
- **NUL / non-UTF-8:** the body is scrubbed once at the parser's entry: NUL is dropped, and invalid bytes become U+FFFD
  through `String.replace_invalid/1`. `ICalImport.sync_service/2` rescues, so any raise is stamped as the sync's error.
  Test: a Latin-1 SUMMARY and a `\xff` UID come out as valid UTF-8.
- **Imported cancel:** `Policy.cancel_booking/3` refuses `source: "import"` after authorizing, with the new
  `:imported_booking` (`Errors`, et/ru). Tests: the Policy test, and a LiveView test with a crafted `cancel`.
- **Day/night events:** `Events.refuse_day_service/1` runs on create, and on update whenever the service changes, booked
  or not. Test: create on a hotel service, and moving an empty event onto one.
- **Event cancellation:** `Bookings.cancel_event_bookings/2` is one conditional `update_all` inside `update_event`'s
  locked transaction. Mail, waitlist and activity follow the commit through `Bookings.announce_cancelled/2`. The
  timestamp snapshot is gone. The old "sparing later sign-ups" test described the after-commit sweep: a cancelled event
  can no longer gain sign-ups (they take the same lock). It was replaced by two tests: the cancel commits event and
  bookings together, and re-saving a cancelled event cancels whatever is still active on it.

## IMPROVEMENT

- **Stale lists:**
  - The price-option and regular-slot handlers re-read the row by uuid, scoped to the service, and reload the lists on
    failure.
  - Every update and delete in `Services`, `PriceOptions` and `RegularSlots` passes `stale_error_field: :uuid`, so a
    vanished row is `{:error, changeset}` and never a raise.
  - Test: deleting an already-deleted option.
- **Schedule/host reloads:** a `:bookings_changed` reloads only when its service is among the page's `@services`. Event
  and host changes still arrive on the services topic and always reload. AGENTS.md's PubSub table is updated. No test of
  its own.
- **int4 bounds:** `less_than_or_equal_to: 2_147_483_647` on every service and event integer; `position` is bounded on
  both sides, because negative positions are a valid sort order.
- **SEQUENCE:** `ICS` derives it from the booking: seconds from `inserted_at` to `updated_at`, always emitted. Test: a
  pending → moved → approved series is 0 → 60 → 120.

## NITPICK

- The crashed-sync flash now gives a fixed message, and the term is logged.
- The Hosts tab has `visible: &Policy.manage_all?/1` (core's `visible?/2` rescues to false). Test included.
- The event card says "Details" (et/ru) for a display-only service.
- Catch-all `filter` clause; `is_binary` guards on `availability_month`, `notify_email` and `max_services_per_user`.
  `notify_email` gets a light format check, and nothing is saved when it fails. Test included.
- A "users" price option that names an address with no account is refused, and the addresses are named. Test included.
- `foreign_key_constraint(:price_option_uuid | :event_uuid)` in `stamp_changeset/4`; `clear_range/1` clears `time_zone`.
- `{:gettext, "~> 1.0"}` is declared (the lock is unchanged at 1.0.2).

## Left, recorded

See "Left, on purpose" in the review. AGENTS.md now records the provider bypass and the `notify: false` move mail, and
lists the duplicate-UID and SEQUENCE-precision limits under accepted races.
