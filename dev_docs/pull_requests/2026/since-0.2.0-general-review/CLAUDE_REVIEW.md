# General review of everything since the 0.2.0 release

**Not a PR.** A review of `0.2.0..331bcf9` (59 commits, chiefly PR #10's V3 work: imports, iCal, price options, regular
slots, events, host profiles, the availability view, translations; plus the core floor move to `>= 3.5.0 and < 4.0.0`
and the 2026-11-28 lock refresh to core 3.10.0). **Reviewer:** Claude · **Date:** 2026-11-29 · **Scope:** all of `lib/`
changed in the range, with the code around it, `mix.exs` and the test support. Codex's PR #10 review and its follow-up
were read first and are not repeated here.

## Verdict

The base held up. The suite was green before any fix (391 tests, DB reachable, no exclusion banner). Lock order, capacity
under lock, ownership stamping, the V3 chain's idempotence and `down/1`, the SSRF guard in `HTTPFetcher` and every
admin mutation's route through `Policy` all checked out. Every core API the module calls exists in the 3.5.0 tarball with
the arity used, so the floor is honest. What was wrong sits at the edges: a feed built to be expensive, a counted RRULE,
events on the wrong kind of service, and a few handlers that trusted the client or a list loaded at mount.

## BUG - MEDIUM

**A counted RRULE begun before the window imported nothing.** `generate/5` walked a COUNT rule from DTSTART and took
`min(count, 2000)` starts, and only then were pre-window starts dropped. So `FREQ=DAILY;COUNT=3000` from 2021 spent its
budget on 2021–2026 and imported 0 occurrences for the coming year; the same series written with UNTIL imported 366. The
site was open over time the external calendar had busy: a double-booking. It is the counted twin of 3a2295a.

**A feed could hold the node for minutes.** `expand_all/3` built an occurrence map for every start of every master, past
ones included, and the 20 000 cap was checked only after that. A 347 KB feed (3 000 counted daily rules from 2016) took
32 s of CPU and returned 0 events. The 5 MB body cap allows about 15 times that, on every hourly cron, from a feed a
third party may control.

**A NUL or a non-UTF-8 byte stalled a feed for good.** The parser passed SUMMARY and UID bytes through. Postgres refuses
both, so the insert raised inside the import transaction. `sync_service/2` had no rescue, so the error was never stamped:
the admin saw the last good sync time, the Oban job burnt its attempts, and every later cron failed the same way. A
Latin-1 exporter is enough to cause this.

**An imported booking could be cancelled with a crafted event.** `BookingsLive` hid the Cancel button for
`source: "import"`, but neither the handler nor `Policy.cancel_booking/3` checked. A cancel freed the time until the next
sync put the row back, on top of whatever was booked meanwhile.

**Events could sell seats on a day/night service that its capacity never saw.** `create_event/2` did not check the time
unit, and the move refusal ran only when the event already had bookings. Sign-ups are timed rows, which `DayEngine`
never reads, so a one-room hotel service could sell an event and a stay on the same night.

**An event's bookings were cancelled after its commit.** The status committed, then each booking was cancelled one by one
afterwards, and the set to cancel came from an `inserted_at <= updated_at` snapshot with app-clock timestamps. A crash in
between left active bookings on a cancelled event, still holding capacity, their customers never told. Clock skew
between nodes could also spare a sign-up from the cancellation.

## IMPROVEMENT - MEDIUM

**Stale lists crashed the service form.** Price-option toggle/delete and regular-slot delete acted on structs from the
mount-time assigns, and the form subscribes to nothing. When another tab had deleted the row, `Repo.delete` raised
`StaleEntryError`, the LiveView crashed and the admin lost unsaved input. Rules and units, from before this range, had the
same pattern.

**Every booking on the site reloaded every open schedule and host page.** Both subscribe to the admin topic and reloaded
(about five queries) on any `:bookings_changed`, whatever the service.

**int4 columns had no upper bound.** `Event.capacity`, the two `position`s and the V1 service integers accepted
3 000 000 000, which Postgrex then refused with an encode error instead of a changeset error.

**`.ics` SEQUENCE went backwards.** A move sent `SEQUENCE: <unix seconds>` (about 1.8e9), while a later approval sent
none (0). A calendar that follows RFC 5545 kept the moved entry TENTATIVE. Unix seconds also overflow int32 in 2038.

## NITPICK

- A crashed iCal sync task showed `inspect(reason)` (a stacktrace) in the admin flash.
- The Hosts tab was shown to own-services holders, whom `HostsLive` then bounced.
- An event card offered "Sign up" for a display-only service, whose page then said it takes no sign-ups online.
- Crafted params crashed handlers: an unknown events `filter`, a non-string `availability_month`, a non-string
  `notify_email` or `max_services_per_user`. `notify_email` was also saved without a format check, so a typo silently
  stopped the regular-slot warnings.
- A mistyped address on a "users" price option was dropped silently.
- `Booking.stamp_changeset/4` did not map the `price_option_uuid` / `event_uuid` FKs, so a row deleted between its read
  and the insert raised inside the locked create.
- `clear_range/1` kept `time_zone` when an imported entry turned all-day.
- `gettext` was only a transitive dependency, though every LiveView compiles `use Gettext`.

## Left, on purpose

- **Event sign-ups and moves ignore the provider's other bookings.** The event occupies its provider whether anyone
  signs up or not, so a per-sign-up check is the wrong place for it. An event-creation warning would be the right
  feature. Recorded as by design in AGENTS.md.
- **A move mails customers whose booking was created with `notify: false`.** Nothing stores that choice per booking.
  Storing it would need a column or a `metadata` key, which is a product call. Recorded in AGENTS.md.
- **Duplicate UIDs: the later VEVENT wins, not the higher `SEQUENCE`.** Rare, and the parser exposes no SEQUENCE yet.
  Recorded under accepted races.
- **`up_v3` re-adds two CHECKs on each replay (a table scan under ACCESS EXCLUSIVE).** It runs once per core migration
  step, so it is acceptable.
- **`ICalImport.describe/1` still falls back to `inspect/1`** for an unknown reason. That text is admin-only, holds no
  URL, and is the only clue to a novel failure.
