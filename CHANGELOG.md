# Changelog

All notable changes to **PhoenixKitBookings** are documented here. The format
follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and this
project adheres to [Semantic Versioning](https://semver.org/).

## 0.5.0 - 2027-01-01

No migration.

### Changed

- **Requires `phoenix_kit >= 3.15.0 and < 4.0.0`** (was `>= 3.14.1`). Update core together with this release (`mix deps.update phoenix_kit`); a host on an older core stays on the previous version.
- **Requires `beamlab_countries` 2.2.1 or later** (a new direct dependency; core already brings the package in).
- **Prices are written the way each language does**: "€80.00" in English, "80,00 €" in Estonian and Russian, instead of "80.00 EUR" everywhere. This covers the booking pages, the admin lists and the mails. A currency code the library does not know is shown as typed.
- The bookings, events, hosts and services lists fit the page, with core's status badges, and have a card view that shows the columns a narrow table leaves out (#15).
- Month and weekday names come from core's translations.

### Fixed

- **A refused change of Time unit says what blocks it** (#13): it counts the upcoming bookings, holds and events, in the form's own words and translated.
- **The approval mail says approve or cancel** (#13); it named a Decline button that does not exist.
- An event's page asks to log in to sign up, not to book a service (#13).
- **A visitor past the hold limit is told that the picked time is not held** while they fill in the form (#13).
- **`mix phoenix_kit.update` no longer takes an unreadable database for a missing installation.** The migration version is read through core's `ModuleChain`, which raises when it cannot read it. A failed read used to count as "not installed", which could produce a migration whose rollback drops the module's tables.
- Rolling the migration back honours the version it is given when the options are a map.
- **The calendar feed sync is queued on a host whose Oban tables are older than Oban's schema version 14.** The insert named a job state such a schema does not have and was refused.

## 0.4.0 - 2026-12-28

A correctness release: bookings, the waitlist, the iCal sync, and what a site
shows while the module is off. There is no new migration (the chain stays at
V3) and the core floor is still 3.14.1. Read "Changed" before upgrading: sites
will notice some of it.

### Changed

- **A disabled module closes its public pages.** They answer 404, public
  bookings and event sign-ups are refused, and the embedded widget shows its
  "not taking bookings" notice. The guest manage page stays open, so a booking
  made earlier can still be viewed or cancelled.
- **The iCal sync no longer deletes bookings.** It used to remove every import
  that ended more than a day ago. Past imports are now kept, and an upcoming one
  that left the feed is cancelled: its seat is freed, the record stays, and it
  is confirmed again if the event returns. Clearing the feed URL still removes
  what the feed imported. `Imports.sync_bookings/4` takes a `:window` for this,
  and its result has a `cancelled` count.
- **Restoring a service brings back the status it had.** It used to come back
  active always. A service trashed before this release comes back inactive.
- **The owner is mailed when a booking waits for approval.** Without an owner
  the mail goes to `bookings_notify_email`; with neither, nobody is mailed.
- **Switching a service between timed and day/night is refused** while it has
  upcoming bookings, holds or events. Switching between day and night is free.
- **`max_advance` is capped at 3650 days.** A huge value crashed the booking
  page.
- **The Bookings settings tab** is shown to site-wide managers only.

### Added

- **A log-in link up front** on services and events that need an account. It
  brings the visitor back to the same page.
- **A limit on slot holds**, 20 an hour per visitor address by default
  (`per_hold_peer` under `:public_rate_limit`). Past it the visitor can still
  book, but the slot is not held meanwhile. Behind a reverse proxy visitors may
  share one address; raise it there.
- **The cancellation mail carries an `.ics`** that cancels the entry in the
  customer's calendar.
- **Reservations show the guest's phone and notes**, and the events list shows
  the service's seats for an event with no capacity of its own.
- **Confirmations** before removing an availability rule or a regular slot, and
  a warning that deleting a scheduled event leaves its bookings active.

### Fixed

- **A stay was confirmed without a room** when no single unit was free for all
  of its nights. It is refused as fully booked, already at the pick.
- **The picker offered slots the booking then refused:** a time the provider
  spends on another service, and a slot running past midnight after closing.
- **Waitlist.** Nobody is told about a date already past, or about a service
  that takes no public bookings; those entries stay open. Two cancellations at
  once mail a person once, and a failed mail leaves the entry open.
- **No reminder for a request still waiting for approval.**
- **The price tag** showed "/ hour" or "/ night" where the total is a flat
  price.
- **Editing an event of a trashed service** moved it to another service.
- **An event could be reopened, or moved to a new time, on a service that had
  become day/night.**
- **Cancelling an event** reloaded every open page once per booking; now once.
- **The cancellation mail** no longer says "Book again" when the service takes
  no public bookings.
- **Text limits** count code points, as the database does, on every Ecto
  version.

## 0.3.1 - 2026-12-28

A maintenance release for core 3.14. There is no new migration here (the chain
stays at V3), but the core upgrade brings its own: run `mix phoenix_kit.update`
and read core's 3.14.0 notes first.

### Changed

- **Core floor raised to `phoenix_kit >= 3.14.1 and < 4.0.0`.** The ceiling
  stays open across core 3.x.
- **The service edit page follows core's edit-page rule.** The admin bar reads
  "Bookings / Services / <service>" and the browser tab "Edit <service>", where
  the bar used to end in "<service> / Edit" and the tab said only "Edit".

### Fixed

- **A renamed service kept its old name in the header** of its edit page, after
  a save and after "Sync now" picked up a rename made elsewhere.

## 0.3.0 - 2026-11-29

Imported busy time, scheduled events and the public schedule, with price
options and regular slots on the booking core. It ships the V3 schema, so run
`mix phoenix_kit.update` after upgrading.

### Added

- **V3 schema.** It adds import references on bookings and rules, the
  `host_ref`, `bookable_online` and iCal columns and `host_profile_uuid` on
  services, and four new tables: `price_options`, `host_profiles`, `events` and
  `regular_slots`. `up/1` is idempotent, and `down(version: 2)` removes exactly
  what V3 added. `expected_schema/0` covers all ten tables.
- **Imports.** `Imports.sync_bookings/4` and `sync_rules/4` replace one
  source's rows by `external_id` and touch nothing else. Imported bookings are
  facts: they skip the engine, need no customer, send no mail and hold one seat
  each. The admin cannot cancel them.
- **iCal feed import.**
  - Each service can carry a feed URL. It is synced hourly on the module's own
    `bookings_sync` queue (`oban_queues/0`, `oban_crons/0`) and on demand from
    the service form.
  - The parser is the module's own. It handles `RRULE` (DAILY, WEEKLY, MONTHLY
    and YEARLY, with weekly `BYDAY` and monthly `BYDAY`/`BYMONTHDAY`), `EXDATE`,
    `RECURRENCE-ID`, feed `VTIMEZONE`s, and skips the spring-forward gap.
  - The fetcher only connects to public addresses, rechecked on every redirect.
    It allows ports 80 and 443 and caps the body at 5 MB.
  - Credentials in the URL are sent as HTTP Basic auth and are redacted in the
    form.
  - A LAN feed needs `config :phoenix_kit_bookings, ical_allowed_hosts:`.
- **Price options.** Per-service rates open to everyone, to chosen accounts, to
  a role, or to a user flag. They are re-judged inside the locked create.
- **Regular slots.** Who usually has a weekly time. A booking by someone else
  is flagged to the owner (or to `bookings_notify_email` for a site service)
  and is never refused.
- **Events and host profiles.**
  - An event is a dated occurrence of a service with its own capacity and price.
    It can be signed up for at `/bookings/events/:uuid`, and its seats count
    against the service's (`ignore_service_capacity` opts out).
  - Rescheduling an event moves its bookings along and emails each customer a
    "Booking moved" `.ics`. Cancelling it cancels them in the same transaction.
  - There is a public schedule at `/bookings/schedule` and host pages at
    `/bookings/hosts/:slug`. Admins get an Events page and a Hosts page (Hosts
    is site-wide managers only).
- **Availability view.** A display-only month calendar showing free, partial,
  booked and closed days. A widget can show it with `"mode" => "availability"`,
  and a service with `bookable_online: false` always does.
- **The module's own Gettext backend** with an Estonian and a Russian
  catalogue. Every page, email, error and `.ics` string translates.

### Changed

- **Core floor raised to `phoenix_kit >= 3.5.0 and < 4.0.0`**, the
  ecosystem-wide minimum. The ceiling stays open across core 3.x.
- **`gettext ~> 1.0` and `mint ~> 1.6` are direct dependencies.**
- **The `.ics` SEQUENCE is the booking's revision.** It is the number of
  seconds from creation to the last change, so an approval sent after a move
  ranks as newer. It used to be Unix seconds on moves and absent otherwise.
- **A price option naming an address with no account is refused**, and the
  error names the address. It used to be dropped silently.
- **The notification address on the settings page must look like an email.**

### Fixed

- **iCal feeds:**
  - **A counted `RRULE` begun before the window imported nothing.**
    `COUNT=3000` from 2021 spent its budget on the past and left the coming year
    open.
  - **A feed built to be expensive could hold the node for minutes.** Expansion
    now stops at the occurrence cap as it goes, and runs under a 20 s deadline
    and a 256 MB heap ceiling.
  - **A NUL or non-UTF-8 byte in a feed stalled its sync for good**, with no
    error shown. Such bytes are now scrubbed, and any failure is stamped on the
    service.
- **Events:**
  - **An event on a day/night service sold seats the room never counted.** Such
    events are now refused.
  - **A crash after an event's cancellation could leave its bookings active.**
  - **Event cards offered "Sign up" for a display-only service.**
- **Admin pages:**
  - **A crafted request could cancel an imported booking.**
  - **The service form crashed when another tab had already deleted** a price
    option, a regular slot, a rule or a unit.
  - **Crafted parameters crashed several handlers.**
- **Database errors:**
  - **Integers past the int4 range raised in the database** instead of failing
    validation.
  - **A rate or an event deleted mid-booking raised inside the locked create.**
- **Public pages:**
  - **The public schedule and host pages reloaded on every booking site-wide.**
    They now reload only for the services they show.

## 0.2.0 - 2026-11-06

The move to core 3.4, plus the fixes from a review of the whole module:
availability rules that closed the wrong days, stays with no end, and bookings
written from stale pages. Some changes show on a running site, so read
**Changed** before upgrading.

### Added

- **Rate limits on the public forms.** A guest form mails whatever address it is
  given, so `RateLimit` caps bookings and waitlist joins at 10 an hour per address
  and 30 an hour per peer (IPv6 by /64). Set them with
  `config :phoenix_kit_bookings, :public_rate_limit, per_address: 10, per_peer: 30`.
  A limiter that is not running allows the attempt.
- **`expected_schema/0`**, so core's `doctor` and `repair` can see this module's
  six tables. It is generated by core's script, and a test fails when it drifts.
- **`reserved_route_prefixes/0`**, which keeps `book` and `bookings` out of
  Publishing's catch-all route.
- **`list_bookings/1` takes `:order`** (`:asc` by default, or `:desc`), and
  `Services.with_effective_seats/1` gives unit-tracked services their unit count.
- **Translatable public flow.** `BookingFlow`'s strings are extractable through
  core's Gettext backend. There is no catalogue yet.

### Changed

- **Core floor raised to `phoenix_kit >= 3.4.0 and < 4.0.0`**, and
  `phoenix_live_calendar` to `~> 0.5`. Run `mix phoenix_kit.update`; core's own
  rule applies, so a host below core V225 passes through 2.65.0 first. No new
  migration here: the chain stays at V2.
- **Availability shows differently to guests.** A minute service with only closed
  rules was bookable on no day and now opens on every other day. A closed weekday
  beside an open rule now really closes.
- **A stay on a service with blank `max_stay` now stops at 366 nights.** Set
  `max_stay` above that where longer stays are real.
- **The per-peer limit needs `connect_info: [:peer_data, ...]`** on the host's
  socket. Without it only the per-address limit applies.
- **API:** `Booking.status_changeset/3` is replaced by `Booking.status_changes/2`.
  `WaitlistEntry.changeset/2` is now `changeset/3` and takes today's date, so it
  can refuse a past one. `confirm_booking/2` and `cancel_booking/2` answer
  `{:error, :not_pending, _}` and `{:error, :not_cancellable, _}` when the booking
  has moved on.
- **The widget reads the viewer through core's
  `assign_embedded_current_user/2`**, which carries the managed-organization rules.
- **The Edit link rides `app_layout`'s attrs**, and `booking_layout/1` is gone.
- **Holds no longer reload admin lists**, and a released hold gives the slot back
  to open pickers.
- **`test_helper.exs` stops the run when the schema fails to build.** Only an
  unreachable database excludes the integration suite, so a test database below
  core's floor now stops with core's error until `mix test.reset`. `PGDATABASE`
  and `PGPOOL` are honoured in `config/test.exs`.

### Fixed

- **One blackout date closed a minute service on every day.** The two engines now
  agree on what a closed rule means.
- **A public stay had no end.** With `max_stay` blank a guest could book through
  to the year 9999, and each check walked millions of dates inside the row lock.
- **`create_booking/4` trusted the caller's struct.** A service trashed,
  deactivated or moved behind a login or approval while a visitor typed still took
  the booking on the old terms, and a deleted one raised. The rules are now judged
  on the locked row.
- **Confirm and cancel had no guard.** Approving what had just been cancelled
  brought it back, and a second cancel mailed the customer again. Both are now
  conditional writes.
- **A deactivated account passed the widget's `login_required` check.**
- **Slot grids read the wrong clock.** Past slots of today were offered,
  `min_notice` was off by the site's offset, and west of UTC free slots were hidden.
- **Manage links died 90 days after signing.** A link now lives until 90 days
  after the booking ends, links already sent included.
- **The admin list hid the newest bookings** past 200 rows. Lists reaching into the
  past now read newest first and say when they are cut, and timed and dated
  bookings sort together.
- **Hand-made requests could book off the slot grid.** `pick_slot` and `pick_free`
  are now held to the service's grid and shape.
- **A unit went back into use inside its buffer,** and the provider read stopped
  short of the request's buffers.
- **`submit_details` ignored the step:** replayed after the end it booked again,
  and before a pick it crashed the page.
- **Waitlist:** a timed booking across midnight notified only its first date, a
  past date was accepted, and two open rows for one address raised for good.
- **A closed rule on a minute service demanded times** it then ignored.
- **`visible_services/2` failed open** on a scope with no user, owning a service
  outlived the base key, and restoring from the trash went past the per-user cap.
- **`migrated_version_runtime/1`** swallowed an invalid prefix and crashed on a dead
  pool, and `down(version: 2)` on a V2 database dropped the V2 column.
- **The provider select** named a person with no name of their own "Person
  0197abcd" despite their account having one, and read the database on every
  keystroke.
- **Unit-tracked services listed their `seats` column** instead of their units.
- **Smaller:** the email and slug formats let a trailing newline through, `.ics`
  lines ran past RFC 5545's 75 octets, every form gained the `id` LiveView needs
  to recover it on reconnect, and stale docs were corrected.

## 0.1.6 - 2026-10-13

Managers get an "Edit service" shortcut on the public booking page, and the
public flow is steadier under navigation and stray messages.

### Added

- **"Edit service" link on `/book/:slug`** for site-wide managers and the
  service's owner. It is gated by `Policy.can_manage?/2` plus core's
  `AdminEditHelper` check (admin area and the `bookings` key) and reaches the
  host layout through `module_assigns`, so it works on every supported core.
  (PR #9)
- **Admin header trail:** Bookings is the landing title; Services, New
  service, `<service>` / Edit and Settings / Bookings hang off it. (PR #8)

### Changed

- **Core floor raised to `phoenix_kit >= 2.38.0 and < 3.0.0`**, which carries
  `PhoenixKitWeb.Actor` and `Activity.log/3`.
- **Activity logging** reads the actor and logs through core.

### Fixed

- The Edit link no longer survives a client patch to another service, or to
  a missing slug, in the rendered host layout.
- Reloading the booking page for another service releases the old hold and
  unsubscribes from the old service topic; unavailable pages ignore queued
  booking notifications and events instead of crashing.
- Booking pages no longer crash on a message that is not for them; dropped
  messages are logged at debug.
- Three admin tests no longer assume a locale prefix on admin redirects.

## 0.1.5 - 2026-09-21

Bookings can be created, approved and cancelled without contacting the
customer, for importers and phone bookings.

### Added

- **`notify: false` on `create_booking/4`, `confirm_booking/2` and
  `cancel_booking/2`.** Skips the confirmation, approval or cancellation
  email to that booking's customer and, on create, the reminder job.
  Only an explicit `false` turns notifications off. Validation,
  capacity, pricing, the activity log and PubSub are unchanged, and a
  quiet cancellation still notifies the waitlist. (PR #7)
- **`Policy.confirm_booking/3`** takes `opts` like
  `Policy.cancel_booking/3`, so the authorized admin surface can approve
  without emailing the customer.

### Changed

- Dependencies: `phoenix_kit` 2.34.0, `etcher` 0.16.0, `fresco` 0.12.2
  in the lock.

## 0.1.4 - 2026-09-20

Public booking pages exist under both URL shapes Languages produces, and
the localized scope now runs the same locale-validation plug as the rest
of PhoenixKit.

### Fixed

- **Public booking pages 404'd when Languages was enabled.**
  `Web.Routes.generate/1` registered `/bookings`, `/book/:slug` and
  `/bookings/manage/:token` only under the bare prefix, while `Paths`
  (and therefore confirmation emails) went through `Routes.path/1`,
  which inserts a locale segment. A guest's manage link — the only way
  to cancel without an account — died the moment a host turned Languages
  on. Both shapes now share one `live_session`, matching core's
  `build_live_surface/5`. (PR #6)

- **Localized booking URLs skipped locale validation.** The new
  `/:locale` scope kept `pipe_through([:browser, :phoenix_kit_auto_setup])`,
  so `/xx/bookings` 200'd and a disabled language code was applied —
  unlike every other PhoenixKit public page. Both scopes now pipe
  through `:phoenix_kit_locale_validation`. Root-mounted hosts
  (`url_prefix: "/"`) get `/:locale`, not `"//:locale"`.

### Changed

- `generate/1` prepends the host's `extra_live_session_on_mount` hooks
  so per-domain language hooks run on booking pages too.

## 0.1.3 - 2026-09-06

The site's time frame stops being one number. Everything below follows from
that: a booking made in September for a November slot was stored an hour early,
and on a site using an IANA timezone id every slot was rendered and stored as
plain UTC.

### Changed

- **⚠️ Requires `phoenix_kit ~> 2.14`** (was `~> 2.4`). Three things this
  module calls only exist, or only *work*, above that floor, and all three
  fail in the consumer's app rather than here — the workspace always resolves
  the newest core:

  - `Utils.Date.shift_to_offset/2` and `parse_datetime_local/2` resolve a
    zone per instant only from **2.14.1**, when core routed them through
    `Utils.TimeZone`. Below that they added `offset_to_seconds/1`, which was
    `Float.parse/1` and answered `0` for every IANA id — so the frame rewrite
    below would collapse to UTC and ship as a no-op. Unlike a missing
    function this raises nothing; it just stores the wrong instants.
  - `<.nav_tabs>`, used by the admin filter strips, reached its adoptable
    form in **2.13.5**.
  - `Utils.Slug.put_slug/3`, the existing **2.4.0** floor.

  Still two-segment, so every later 2.x satisfies it.
  `core_pin_conformance_test.exs` moved with it and now records all three
  reasons.

- **The site frame resolves the zone at the instant being converted.**
  `Engine.frame_to_utc/utc_to_frame` used to add `offset_to_seconds/1` of the
  `"time_zone"` setting — one scalar, applied to every date. Core's own
  docstring now calls that "a snapshot of the offset now" and points callers
  doing arithmetic across a daylight-saving boundary at `TimeZone.shift/2` and
  `from_wall/2`; both directions go through those now. New `to_frame/2` and
  `from_frame/2,3` take an explicit zone (an IANA id or a legacy fixed
  offset), and microseconds survive the round trip.

  A wall clock that never happens resolves to the instant the clocks jump to;
  one that happens twice resolves to the first occurrence — core's rules, not
  invented ones. Day/night services still touch no clock time at all.

- `Engine.bookings_to_events/3` and `blocking_events/2` take an optional zone,
  and `validate_request/5` resolves it once for the whole validation.
  `site_tz/0` is a settings query, and converting both ends of every active
  booking was making one per conversion — 43 queries to validate against 20
  active bookings, on every advisory check and again inside the locked create.

### Added

- **`bookings.time_zone`** (migration **V2**): the site's zone value at the
  moment a timed booking was made. A booking's instants are UTC and the wall
  clock the customer picked lived only in the site's zone at that moment — so
  when that setting moved to IANA ids and the frame turned out to have read it
  as one number, the existing rows could not be repaired: nothing recorded
  which zone each was made in. Nullable (day/night bookings carry no zone, and
  neither do rows written before V2).

  The chain now reports its applied version from a `bookings_schema:<N>`
  comment on the services table, the convention the CRM and projects chains
  use. A marker-less install whose tables exist reads as V1, and
  `down(version: 1)` drops only what V2 added.

- **`Engine.frame_span_intact?/5`** — true when the instants a frame-local
  span's wall clocks resolve to are as far apart as the clocks say. The slot
  grid marks a span that fails it `:unavailable`, and both public pickers
  refuse one outright.

### Fixed

- **A booking could be stored as a different length than the one picked.**
  Two Sundays a year a day is not 24 hours long, and the rules engine builds
  its grid from minutes without knowing that. On `Europe/Tallinn`, picking
  02:30–03:30 on a spring-forward Sunday asked for an hour, stored **thirty
  minutes** (03:00–03:59 never happens, so the end resolved to 04:00), and was
  then validated as a **ninety-minute** span — which a free-form service with
  a 30-minute minimum accepts. The 90-minute event then blocked other
  people's availability.

  Free-form services were fully exposed: they render no slot grid, so the
  grid's guard never saw the pick. `pick_slot` was exposed too — its start and
  end come from the client, so marking a button unavailable was a display
  fact, not a server-side one. Both pickers now check the span before building
  a range.

## 0.1.2 - 2026-08-14

### Changed

- **⚠️ Requires `phoenix_kit ~> 2.4`.** `Service.changeset/2` now calls
  `PhoenixKit.Utils.Slug.put_slug/3`, which core did not ship until 2.4.0.
  The pin was raised from `~> 2.0` because that range admits cores where
  the function does not exist — and the failure would land in the
  **consumer's** app as an `UndefinedFunctionError` on every save touching
  `:name`, never in this repo's own run, since the workspace always
  resolves the newest core. Still two-segment, so every later 2.x
  satisfies it.

  `core_pin_conformance_test.exs` moved with it, and now guards both
  directions: too narrow (a three-segment pin collapsing to one minor)
  and too wide (a core lacking the function this module calls).

### Fixed

- **A Cyrillic or Greek service name could not be created.** The local
  slugifier was ASCII-only (`[^a-z0-9]` after downcase), so those names
  produced `""` and then failed this schema's own slug format
  validation. Core romanizes instead (#2).

- **Two services named alike hit a raw unique-constraint error.** Nothing
  probed `phoenix_kit_bookings_services_slug_index`. Slugs are now
  suffixed `-2`, `-3` … until free, and `max_length: 160` keeps the
  suffix inside the column — the old `String.slice(0, 160)` could
  overflow once a suffix was added (#2).

## 0.1.1 - 2026-08-11

### Changed

- Dependency updates: `phoenix_kit` 2.2.0 and the transitive set it pulls
  (`phoenix` 1.8.10, `hackney` 4.7.3). No source changes in this package.

## 0.1.0 - 2026-08-11

First release. Requires `phoenix_kit ~> 2.0`.

### Added

- **The universal booking module** (#1) — one engine behind both shapes of
  booking: minute-unit services (appointments, classes, resources) and
  day/night services (stays), with `starts_at`/`ends_at` or
  `starts_on`/`ends_on` enforced exclusive by a database CHECK.

- **Services** with availability rules, per-service units, seats/capacity,
  buffers, min notice, max advance, min/max stay, check-in and check-out
  times, flexible durations, approval requirements and a
  `anyone` / `login_required` signup policy.

- **A locked create path.** `Engine.validate_request/5` is pure and advisory;
  `create_booking/4` re-runs it inside a transaction holding
  `SELECT … FOR UPDATE` on the service row — and, when a provider is attached,
  on all that provider's services in `uuid` order, so cross-service provider
  conflicts serialise without deadlocking. Expired holds are pruned inside the
  same transaction and the caller's own hold is excluded from the count.

- **Public booking surface** — a service listing, a booking flow, and a guest
  self-service page reached by a `Phoenix.Token`-signed manage link (90-day
  max age, no account needed) that cancels within the service's cancel window,
  re-checked server-side.

- **Holds, waitlist, pricing, ICS export**, an Oban reminder worker, activity
  logging, and admin pages for services, bookings and settings.

### Fixed before release

- **The migration could not run on a named-schema (`--prefix`) install.** All
  six `CREATE TABLE`s declared the primary key with a bare
  `uuid_generate_v7()`. Core installs that function into whichever schema it
  migrated into, so on a prefixed install `search_path` does not carry it and
  the statement fails outright. Every call is now schema-qualified, which costs
  nothing on a public install; guarded by a test that fails on a bare call.

- **The migration prefix was interpolated into DDL unvalidated.** It is now
  checked against an identifier pattern and raises otherwise, matching core and
  the other module-owned chains.
