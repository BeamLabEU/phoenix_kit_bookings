# AGENTS.md

Guidance for AI agents working on `phoenix_kit_bookings`.

## Overview

Universal booking module for PhoenixKit. One install mixes bookable services
of entirely different shapes because the shape is per-service configuration,
never a module setting: day/night stays (`time_unit: "day" | "night"`, pooled
`seats`, min/max stay, check-in/out display times), fixed slots
(`time_unit: "minutes"`, `duration` + `slot_interval`) and free-form ranges
(`flexible_duration: true`, `min_duration`/`max_duration`, nil = unbounded).
Public pages let guests or logged-in users pick a slot, hold it while they fill
in details, manage the booking through a signed token and join a waitlist;
the admin manages reservations (approval queue, cancel), services
(availability rules, named units, trash) and the self-service policy.

- **Depends on:** `phoenix_kit` `>= 3.15.0 and < 4.0.0` (Hex; the ecosystem-wide
  minimum core, with the ceiling open across later 3.x
  minors; `core_pin_conformance_test.exs` guards it), `phoenix_live_calendar`
  `~> 0.5` (hard; the booking rules engine), `beamlab_countries` `>= 2.2.1`
  (how each language writes money). Staff is read schemalessly, never
  depended on.
- **Consumed by:** nothing yet.
- **Admin surface:** `admin_tabs/0` registers `Bookings` (`/admin/bookings`,
  parent, redirects to its first subtab) with `Reservations`
  (`/admin/bookings/reservations`), `Services` (`/admin/bookings/services`),
  `Events` (`/admin/bookings/events`), `Hosts` (`/admin/bookings/hosts`,
  `bookings.manage_all` only) and two hidden leaves for the service form
  (`/admin/bookings/services/new`, `/admin/bookings/services/:uuid/edit`);
  `settings_tabs/0` registers `Bookings` under Admin → Settings
  (`/admin/settings/bookings`). Public routes from `route_module/0`:
  `/bookings`, `/book/:slug`, `/bookings/manage/:token`, `/bookings/schedule`,
  `/bookings/hosts/:slug`, `/bookings/events/:uuid`. While the module is
  disabled `Web.PublicGate` (an `on_mount` of that `live_session`) answers 404
  on all of them except the manage page, `create_booking/4` and the event
  sign-up refuse `source: "public"`, and the embeddable widget shows its
  not-taking-bookings notice.
- **Oban:** own queue `bookings_sync` (`oban_queues/0`, the iCal import) and
  an hourly cron of `Workers.ICalSyncWorker` (`oban_crons/0`); reminders stay
  on core's `default`. A unique worker writes its `states:` out, without
  `:suspended` (an Oban schema before v14 refuses the insert);
  `oban_unique_states_test.exs` guards it.
- **Module key** `"bookings"`; settings prefix `bookings_`.

## What this module does NOT do

- No payment collection. Prices and totals are stamped on every booking so a
  billing checkout can plug into `create_booking`'s success path; whether that
  is pay-at-booking, deposit or invoice-later is a product decision pending.
- No two-way external calendar sync (Google/Outlook OAuth). Inbound only: an
  iCal feed URL per service is imported as busy time (`ICalImport`), and
  `Imports` takes any other source's entries.
- No recurring bookings; the data-model choice (series table vs rrule) is
  undecided.
- No viewer-timezone display: everything renders in the site frame, because
  v1 services are physical venues.
- No customer-side unit choice; units are auto-assigned.
- No booking-rules engine of its own. `phoenix_live_calendar` owns
  `BookingConfig` / `Availability` / `Constraints.validate_booking` /
  `TimeSlots.bookable_slots`; `Engine` only maps rows onto lib structs. Do not
  rebuild any of it here.
- No compile-time reference to `phoenix_kit_staff`: a provider is a loose
  uuid and the admin select reads `phoenix_kit_staff_people` schemalessly
  behind a `to_regclass` guard.

## Commands

```bash
mix deps.get
createdb phoenix_kit_bookings_test          # once; DB-backed tests are tagged :integration and excluded while the database cannot be reached
mix test
mix precommit                # compile --warnings-as-errors + format + credo --strict + dialyzer; run before every commit
```

`phoenix_kit*` deps resolve from Hex. To run against a local checkout, export
`<APP>_PATH` (the dep's app name upper-cased plus `_PATH`); `pk_dep/3` in
`mix.exs` swaps the Hex pin for a `path:` dep at resolve time. Unset means the
Hex pin, so `mix hex.publish` is unaffected. Run `mix deps.get` with the var
exported before the first `mix test` (a stale lock aborts on the optional
`igniter` dep), and never commit a hand-edited `path:` tuple.

```bash
PHOENIX_KIT_PATH=../phoenix_kit mix deps.get && PHOENIX_KIT_PATH=../phoenix_kit mix test
PHOENIX_LIVE_CALENDAR_PATH=../phoenix_live_calendar mix test
```

Repo-local aliases:

- `mix quality` — `format` + `credo --strict` + `dialyzer` (applies formatting).
- `mix quality.ci` — `format --check-formatted` + `credo --strict` + `dialyzer`: it CHECKS formatting rather than applying it, so run `mix format` first.

## Conventions

- Module key `"bookings"`; tab ids `:admin_bookings*` and
  `:admin_settings_bookings`; URL segments `bookings`, `book`, `manage`
  (hyphens, never underscores); activity actions `bookings.<noun>_<verb>`.
- Paths: `PhoenixKitBookings.Paths` holds every path this module navigates
  to, all through `PhoenixKit.Utils.Routes.path/1`; `*_url/1` helpers give
  absolute links for emails. Never hardcode a path.
- Routing: admin pages ride `live_view:` on `admin_tabs/0` /
  `settings_tabs/0`; the static `/new` tab is listed before the `:uuid`
  wildcard so generation order cannot let the wildcard shadow it. Public
  pages come from `route_module/0` → `Web.Routes.generate/1`, one
  `live_session :phoenix_kit_bookings_public` with core's permissive
  `:phoenix_kit_mount_current_scope` hook (logged-in scope when present,
  guest scope otherwise). Every public path is emitted twice inside that
  session — `<prefix>/:locale/...` first, then the bare `<prefix>/...` —
  because `Paths` goes through `Routes.path/1`, which inserts a locale
  segment the moment Languages is on. Both scopes pipe through
  `:phoenix_kit_locale_validation` (core's unconstrained-`:locale` plug).
  `public_routes/1` returns nil. Never hand-register these in a host
  router, and never drop the localized scope: that is how 0.1.3 404'd
  every public link, including the manage URL mailed to a guest.
- LiveView macro: `use PhoenixKitWeb, :live_view` in every LiveView;
  `Web.Public.BookingFlow` is `use Phoenix.Component` + `import
  Phoenix.LiveView`. The routed public pages (`BookLive`, `ManageLive`,
  `ServicesLive`, `ScheduleLive`, `HostLive`, `EventLive`) wrap in
  `LayoutWrapper.app_layout`; admin LVs and the widget never do.
- Admin header: the service edit page follows core's edit-page rule
  (`dev_docs/guides/2026-09-25-admin-header-trail.md` in core) through
  `PhoenixKitWeb.PageHeading.assign_edit/3`: no record crumb, "Edit <name>"
  for the tab, the name for the bar, no `path:` (a service has no admin page
  of its own). `ServiceFormLive.assign_service/2` is the only way `@service`
  is assigned, so a rename reaches the header. "Edit <name>" and "Untitled"
  translate through core's catalogue, not this module's.
- Admin tables are core's `<.table_default>`. `fit` hides columns that have no
  room, so a table that uses it also passes `items` and a `:card_body`, or a
  phone cannot reach what was dropped; the cells and row actions are function
  components shared by both views. `toggleable` is off while the list is empty
  (the card view has no empty state). `fit` needs a header row: a table without
  one (hosts, units, price options, regular slots) goes without it.
- Gettext: every user-facing string — pages, components, errors, emails,
  `Format`, `Pricing.tag/1`, the `.ics` text — goes through the module's own
  `PhoenixKitBookings.Gettext`, catalogue in `priv/gettext/` (`et`, `ru`;
  English is the msgid). Every LiveView has `use Gettext, backend:
  PhoenixKitBookings.Gettext` on the line right after `use PhoenixKitWeb,
  :live_view` (which binds core's backend); a `gettext` call above that line
  would bind core's. Tab and permission labels translate through
  `gettext_backend:` and are anchored by `translatable_labels/0`
  (`dgettext_noop`). Full month and weekday names come from core
  (`PhoenixKit.Utils.Date`, core's catalogue); the short months of `Format.strftime/2`
  stay here, since core's have no in-date form (ru "03 мая"). After adding a string: `mix gettext.extract && mix
  gettext.merge priv/gettext --no-fuzzy`, then fill every `et` (sina, singular
  imperative) and `ru` («вы») msgstr; `gettext_catalogues_test.exs` fails on an
  empty or fuzzy entry. `priv` must stay in the package `files:`. Changeset
  validation messages stay English, except the Time unit refusal
  (`Services.update_service/3`), which is translated where it is built: it
  counts what blocks the switch, and core's error helper passes it through.
- JS hooks: none. If one is ever needed, ship it in a prebuilt bundle
  declared by `js_sources/0` under a namespaced global, never from an inline
  `<script>` (morphdom does not execute inserted script tags, so an inline
  hook vanishes on LiveView navigation).
- `enabled?/0` reads `bookings_enabled`, rescues, catches `:exit` and returns
  `false`. `Policy.user_services_enabled?/0` and `max_services_per_user/0`
  do the same with their defaults.
- Activity logging: `PhoenixKitBookings.Activity.log/2` is core's
  `PhoenixKit.Activity.log/3` under the module key `"bookings"` — it never
  raises; a failure is logged and returned as `{:error, _}`.
  The actor travels as `opts[:actor_uuid]` from `Policy` into the contexts;
  `Policy` reads it from the scope with `PhoenixKitWeb.Actor`. Metadata carries the
  service name or `service_uuid` + `status`, never customer fields.
- Soft-delete: `Service.status = "trashed"`. `Services.list_services/1`
  hides trashed rows unless `include_trashed: true` or `status: "trashed"`;
  permanent delete is the Trash view only and cascades to rules, units,
  holds, waitlist and bookings (`ON DELETE CASCADE`).
- Ownership fields are stamped, never cast: `Service.owner_uuid` from
  `opts[:owner_uuid]`, `service_uuid` on rules and units from the parent,
  and on bookings the time fields, `service_uuid`, `user_uuid`, `status`,
  `source` and `time_zone` (`Booking.stamp_changeset/4`). The customer
  changeset casts only what a customer types. `provider_uuid` is cast
  normally; it is admin input, not ownership.

### Booking model

- One booking model, three shapes (the Checkfront / Planyo / Mews pattern:
  one record type, behaviour driven by per-resource config). A booking row
  is EITHER `starts_at`/`ends_at` (UTC, minute services) OR
  `starts_on`/`ends_on` (DATE, day/night services) under the
  `bookings_time_shape` CHECK; holds carry the same either/or CHECK. Both
  pairs are exclusive-end. Check-in/out clock times are service ATTRIBUTES
  and never enter availability math.
- `Bookings.create_booking/4` is the race-proof choke point: it re-validates
  inside a transaction holding `FOR UPDATE` on the service row, and when a
  provider is attached on ALL that provider's services in uuid order
  (deadlock-safe). The pure `Engine.validate_request/5` call in the public
  flow is advisory UX only. The status, the signup policy and the approval
  rule are judged from the row read under that lock, never from the struct
  the caller holds: a visitor's page can be minutes old.
- Lifecycle `pending` (services with `require_approval`) → `confirmed` →
  `cancelled`. Pending bookings HOLD capacity; cancelled rows keep their
  times but stop counting. A transition is one conditional UPDATE on the
  stored status (`transition/3`), so of two writers one wins and a stale
  struct cannot repeat a transition or bring back a cancelled booking.

### Engine adapter

- `overlap: seats > 1` on mapped events: with one seat the event must BLOCK
  (`validate_no_overlap` rejects only `overlap: false`); with pooled seats
  events must pass overlap and be COUNTED by capacity.
- Events are pre-expanded by the service buffers because the lib buffers
  only the REQUEST; expanded-vs-expanded means consecutive bookings need
  `buffer_after + buffer_before` of gap. The conflict window
  (`conflict_window/2` in `Bookings`, and the picker window in
  `BookingFlow.refresh_pick/1`) pads each side by BOTH buffers for the same
  reason. Shrinking it lets a booking just outside the raw range escape the
  reload; that is a real double-booking.
- Provider cross-service conflicts use `Engine.blocking_events/2`: absolute
  (`overlap: false`), no buffer expansion, minute services only.
- Unbounded duration (`max_duration: nil` + `flexible_duration`) maps to
  `@unbounded_minutes` (366 days) because the lib treats nil as "same as
  duration"; the availability window still bounds the real fit.
- A service with no rules is always open (a synthetic full-day window keeps
  slot generation and validation consistent). So is a service whose rules are
  all closed ones, except where they close it: `lib_availability/1` adds the
  same window, because the lib answers no window at all for a day no rule
  mentions, and one blackout date would otherwise close every other day.
- A closed weekly rule beats the open rules covering its weekday, on both
  engines. The lib ignores a closed window beside an open one, so
  `lib_availability/1` takes the weekday off those open rules. A closed rule
  closes its whole day whatever times it carries, and needs none.
- `bookable_slots/6` judges past, `min_notice` and `max_advance` itself and
  hands the lib zeros for them: the lib reads the UTC clock against wall clocks
  in the site frame, off by the site's offset, and has no past check. The
  locked create does not rely on this; `Constraints.validate_booking/5` gets the
  frame `now`.
- The lib does not check that a fixed slot sits on the grid, so the public flow
  does (`on_grid?/3`, against the slots it drew). The context stays open for
  importers and phone bookings at any time.
- A stay with no `max_stay` ends within 366 days (`DayEngine`), the ceiling
  free-form minute services have. `max_advance` bounds only the start, and every
  check walks each date of the stay.
- Units are held for as long as capacity counts a booking (`unit_window/2`):
  the booking widened by its buffers, the request as asked. The provider read
  reaches as far as the lib widens the request.

### Time frame

- Minute-unit math runs in the SITE frame: the wall clock of core's
  `"time_zone"` setting (an IANA id, or a legacy fixed offset on a site that
  never touched the picker), UTC-tagged so the lib's minute arithmetic never
  sees a zone. Slots show and validate in venue-local time regardless of the
  viewer (the Cal.com `lockTimeZoneToggleOnBookingPage` behaviour).
- Storage is true UTC via `Engine.frame_to_utc` / `utc_to_frame`
  (`to_frame/2`, `from_frame/2,3` for an explicit zone). Both resolve the
  zone AT THE INSTANT CONVERTED through core's `Utils.Date.shift_to_offset/2`
  and `parse_datetime_local/2`. Never turn the setting into one number and
  add it: a scalar offset is an hour off across every daylight-saving switch
  and plain UTC on IANA sites. `test/core_pin_conformance_test.exs` guards the
  core pin; keep the compound form (a three-segment `~> 3.15.0` would exclude
  every later core minor and break `mix deps.get` in hosts).
- `Engine.site_tz/0` is a settings query. Operations that convert many
  values (`validate_request/5`, `bookable_slots/6`) read it once and pass it
  down; `utc_to_frame/1` re-reads per call.
- Two Sundays a year a day is not 24 hours long, and the lib's grid is built
  from minutes. `Engine.frame_span_intact?/5` refuses a span whose wall
  clocks resolve to instants a different distance apart. Every path that
  turns a wall clock into a range must call it: `bookable_slots/6` marks such
  slots `:unavailable`, and BOTH public pickers (`pick_slot`, `pick_free`)
  check it before building a range, because a free-form service renders no
  grid and `pick_slot`'s params come from the client.
- Timed bookings stamp `time_zone` (the site's zone value at booking time) so
  their wall clock can be re-resolved later. Day/night services use bare
  dates and no tz math ever.
- Tests pass the zone explicitly and use IANA values from BOTH seasons
  (`Europe/Tallinn` in July and November, plus the spring-forward and
  fall-back Sundays); a fixed-offset-only test proves nothing.

### Permissions and self-service

- Core's sub-implies-base semantics force the orientation: base `bookings`
  = the admin area scoped to OWNED services (`owner_uuid`; nil = site
  service); sub `bookings.manage_all` = every service, every reservation and
  the settings page. Owner/superadmin roles hold it implicitly.
- `Policy` is the only authorization surface. Admin LVs route every read
  (`visible_services/2`, `visible_service_uuids/1`) and every mutation
  through it, never `Services` / `Bookings` directly; buttons are hidden AND
  actions re-checked. Managers create SITE services (no owner); base holders
  create services owned by themselves, only when
  `bookings_user_services_enabled` is on and they are under
  `bookings_max_services_per_user`. A trashed service does not count, so
  restoring one is held to the same cap. Owning a service counts only while
  the base key is held, and a scope with no user sees no services.
- Customer self-cancel: `Bookings.cancellable_by_customer?/2` gates
  `ManageLive`, re-checked server-side on the event, not just button-hiding.
  Admins cancel unrestricted.

### Public flow

- Provider-busy: a provider-attached minute service's picker and advisory
  check read `Bookings.provider_blocking_events/2` (the provider's bookings
  on its other services) like the locked create does, so a provider-busy
  slot is drawn booked rather than refused at submit.

- Embeddable LiveViews must not export `handle_params/3` (Phoenix refuses to
  mount one outside a router live route). Hence the `BookLive` /
  `BookingWidgetLive` split with all logic in `BookingFlow`: both delegate
  `handle_event/3` + `handle_info/2` there and call
  `BookingFlow.on_terminate/1` from `terminate/2`. `live_render` skips router
  `on_mount` hooks, so the host passes the viewer through the session.
- Edit link: `BookLive` shows "Edit service" in the host layout for viewers who
  pass `Policy.can_manage?/2` AND core's `AdminEditHelper` gate (admin area +
  the `bookings` module key). It travels through `app_layout`'s
  `admin_edit_url` / `admin_edit_label` attrs. Clear both Edit assigns on every
  `handle_params/3` call.
  Before reloading the flow, `BookingFlow.clear_flow/1` releases its hold and
  unsubscribes from the old service, including navigation to a missing slug.
  Notifications must match the current service; unavailable pages ignore
  notifications and booking events that were already in flight.
- Holds: `create_hold/3` runs after the advisory validation passes (5-minute
  TTL). `list_occupancy/3` maps unexpired holds to pseudo-bookings so EVERY
  capacity read (picker, advisory, locked create) sees them; expired rows
  are ignored and lazily pruned inside the locked create; the flow's own
  hold is excluded via `exclude_hold:` and consumed on success; it is
  released on `terminate/2`, Back, and before a new pick. A visitor who gets no hold
  (past `per_hold_peer`) is told so on the details step (`hold_refused`). A hold taken or
  released is broadcast on the service topic only, so open pickers follow it
  and the admin list does not reload for it.
- Manage tokens: `Phoenix.Token` signed against the HOST endpoint. The
  resolution order is explicit `config :phoenix_kit, endpoint:` (tests) →
  core's `Config.get_parent_endpoint/0` (host apps) →
  `PhoenixKitWeb.Endpoint`. Core's own endpoint is compiled but not running
  in a host; signing against it crashes on the ETS lookup. Salt
  `phoenix_kit_bookings.manage`. A link lives until 90 days after the booking
  ended, measured from the booking and not from the signing: `max_advance` can
  be blank, and a stay booked six months out must stay cancellable from its
  confirmation mail.
- Public mail limits: `RateLimit.check/2` runs before a public booking and a
  waitlist join, per address and per peer, per hour. A guest form mails the
  address it is given, with a typed name in the body. It fails open (capacity
  is the locked create's), unlike the projects portal. `:peer_ip` is read in
  `mount/3`, the only place `get_connect_info/2` answers, and needs
  `connect_info: [:peer_data, ...]` on the host's socket; without it the address
  bucket still works. Admin and importer paths do not pass through it.
- Widget identity: `BookingWidgetLive` resolves `current_user_uuid` with core's
  `assign_embedded_current_user/2`, so an unknown or deactivated account is a
  guest. Never `Auth.get_user/1` alone: it answers for a deactivated account.

### Capacity, providers, pricing, email, waitlist

- Named units (`Schemas.Unit`): capacity = active-unit count when any exist,
  else pooled `seats` (`Services.effective_seats/1`); `pick_unit` assigns
  the first free unit by name inside the locked create. Legacy nil-unit
  bookings consume capacity without a unit. Deleting a unit keeps its past
  bookings (`ON DELETE SET NULL`).
- Providers: `service.provider_uuid` is a loose staff reference (no FK).
- Pricing (`Pricing.total/2`): `price × price_per` units, stamped inside the
  create; a `price_per` that does not fit the range shape degrades to the
  flat price; unpriced services carry no total. Amounts are shown
  through `Pricing.format/2` only: `BeamLabCountries.Formats.format_currency/3` in
  core's Gettext locale ("€80.00", et "80,00 €", with a no-break space); a currency
  the library does not know is written as typed.
- Email (`Notifier` + `ICS`): every send goes through `PhoenixKit.Mailer`
  and is best-effort (rescue + log; a mail failure never fails the
  operation). Confirmation, move and cancellation mails attach an `.ics`
  (one UID per booking) whose SEQUENCE is the seconds from `inserted_at` to
  `updated_at`, so each revision (approval, move, cancellation) outranks the
  file before it; the cancellation's carries `STATUS:CANCELLED`. `Workers.ReminderWorker`
  (Oban, `:default` queue) is scheduled at creation for
  `starts_at - reminder_minutes` and re-checks state at fire time (only a
  `confirmed` booking is reminded; one still pending approval is not), so
  cancellations need no job bookkeeping; day-mode bookings, past reminder
  moments and a missing Oban all no-op.
- `notify: false` on `create_booking/4`, `confirm_booking/2` and
  `cancel_booking/2` skips every message to THAT booking's customer — the
  confirmation/approval/cancellation email and, on create, the reminder
  job — for importers and phone bookings. Only an explicit `false`
  silences; the waitlist is still notified on a quiet cancel (those are
  other people who asked). Its tests start a real Oban in manual testing
  mode: without one `ReminderWorker.schedule/2` fails into its rescue and
  "no reminder was scheduled" passes whether or not the option works.
- Waitlist (`Schemas.WaitlistEntry`): join is idempotent per
  service+email+date, the address compared without case, and a date already
  past is refused; a cancellation notifies every open entry for every date the
  booking touched and that is not yet past (notify-all, first-to-book).
  Entries stay open, unmailed, while the service takes no public bookings
  (module off, service not active, `bookable_online: false`). Each
  entry is claimed `open` → `notified` before its mail goes out (two
  cancellations mail it once) and handed back to `open` if the mail fails.
- Service edits (`Services.update_service/3`): a `time_unit` switch between
  timed and dated is refused on `:time_unit` while the service has upcoming
  active bookings, unexpired holds or scheduled events (capacity is read per
  shape; day ↔ night is free), judged from the stored row under the service
  lock; `Events` refuses to create, move or reopen an event on a day/night
  service under the same lock. Clearing `ical_url` removes the rows that feed
  imported, in the same transaction, and they don't block a switch saved with it.
- Cancellation windows: `cancel_notice` minutes before start; day-mode
  rounds up to whole days.

### Landmines

- A DB the preflight cannot reach excludes the whole `:integration` set behind
  a banner while the run stays GREEN. Check the banner is absent before reading
  a pass as meaningful. A DB that answers and then fails to build stops the run:
  behind core's floor it needs `mix test.reset`, or a fresh `PGDATABASE`.
- `Swoosh.TestAssertions.assert_email_sent` pops the mailbox IN ORDER:
  consume the confirmation before asserting the cancellation or reminder.
- `Scope.can?/2` gates on module enablement, so `bookings_enabled` must be
  set BEFORE sandbox mode (`test_helper.exs` does it); otherwise every
  Policy check fails closed suite-wide and admin LV tests redirect.
- The public LVs render through `LayoutWrapper.app_layout`; its fallback
  (core's root layout) calls `PhoenixKitWeb.Endpoint.static_path/1` on an
  endpoint that is not started in module tests. `config :phoenix_kit,
  layout:` must keep pointing at `Test.Layouts.public`.
- `Engine.from_frame/3` degrades an unresolvable zone value to UTC silently;
  a zone typo in a test fixture passes as a UTC site.

## Architecture

```
lib/phoenix_kit_bookings.ex             PhoenixKit.Module: tabs, settings tab, permissions, route_module, migration_module
lib/phoenix_kit_bookings/
  schemas/service.ex                    one bookable offer; the WHOLE booking shape is per-service
  schemas/availability_rule.ex          weekly rule | date override | block-out (maps 1:1 to lib Availability)
  schemas/booking.ex                    timed pair OR date pair, exclusive ends
  schemas/unit.ex                       named unit (room, chair) of a service
  schemas/hold.ex                       5-minute slot hold, same either/or time CHECK
  schemas/waitlist_entry.ex             open | notified | removed, per service+email+date
  schemas/{price_option,host_profile,event,regular_slot}.ex   V3 tables
  engine.ex                             adapter onto phoenix_live_calendar's booking layer + the site frame
  engine/day_engine.ex                  the date-granular path the lib does not cover (day/night)
  services.ex                           services, rules, units; activity + PubSub on every mutation
  bookings.ex                           create (locked), confirm, cancel, holds, waitlist, manage tokens
  policy.ex                             ALL admin authorization + self-service rules
  pricing.ex                            price × price_per units
  notifier.ex / ics.ex                  best-effort lifecycle email + .ics attachment
  workers/reminder_worker.ex            Oban reminder at starts_at - reminder_minutes
  activity.ex                           PhoenixKit.Activity wrapper
  errors.ex                             reason atom → user-facing message
  gettext.ex                            PhoenixKitBookings.Gettext backend (catalogues: et, ru)
  paths.ex                              every path, via Routes.path/1
  migrations/schema.ex                  module-owned chain
  web/routes.ex                         public routes (generate/1; locale + bare)
  rate_limit.ex                         per-address and per-peer ceiling on the public mail paths
  price_options.ex                      per-service rates + entitlement checks
  regular_slots.ex                      usual weekly holders; conflicts/4 (warn, never block)
  imports.ex                            replace-own-rows sync of imported bookings and rules
  ical_import.ex ical_import/           feed sync, Fetcher behaviour (+ HTTPFetcher), RFC 5545 Parser
  workers/ical_sync_worker.ex           Oban, `bookings_sync` queue, hourly cron sweep
  availability_view.ex                  free / partial / booked / closed per day
  events.ex host_profiles.ex            the public schedule's data
  web/components/availability_calendar.ex   display-only month calendar
  web/public/{schedule,host,event}_live.ex, event_card.ex   public schedule pages
  web/admin/{events,hosts}_live.ex      admin events and host profiles
  expected_schema.ex                    GENERATED manifest for `mix phoenix_kit.doctor` / `repair`
  web/format.ex                         range and date formatting in the site frame
  web/admin/{services,service_form,bookings,settings}_live.ex
  web/public/booking_flow.ex            shared state, events and markup of both booking LVs
  web/public/{book,booking_widget,manage,services}_live.ex
```

### Tables

All `phoenix_kit_bookings_*`, UUIDv7 primary keys, `use PhoenixKit.SchemaPrefix`.

| Table | Purpose | Constraints worth knowing |
|---|---|---|
| `services` | the bookable offer (shape, buffers, notice, seats, stay bounds, `signup_policy`, `require_approval`, `owner_uuid`, `cancel_notice`, `provider_uuid`, `price`/`price_per`/`currency`, `reminder_minutes`, indexed `host_ref`, `bookable_online`, `ical_url`/`ical_synced_at`/`ical_sync_error`, `host_profile_uuid`, `settings` JSONB) | unique `slug`; status `active` / `inactive` / `trashed`; `price_per` in `booking` / `hour` / `day` / `night`; `owner_uuid` FK to users `ON DELETE SET NULL` |
| `availability_rules` | weekly rule (`days_of_week`), date override (`date`), `available: false` = block-out; times only for minute services; `source` `manual` / `import` + `external_source`/`external_id` | cascade from service; unique `(service_uuid, external_source, external_id)` |
| `units` | named units, `active` flag | cascade from service |
| `holds` | timed or dated range + `expires_at` | `bookings_hold_time_shape` |
| `waitlist` | `date`, customer name/email, status `open` / `notified` / `removed` | cascade from service |
| `bookings` | timed or dated range, `time_zone`, customer fields, `user_uuid`, `unit_uuid` (`SET NULL`), `total_price`/`currency`, `source` `public` / `admin` / `import`, `external_source`/`external_id`, `price_option_uuid` / `event_uuid` (`SET NULL`), cancellation stamp, `metadata` JSONB (`regular_slot_conflicts`) | `bookings_time_shape`, `bookings_timed_order`, `bookings_dated_order`, status `pending` / `confirmed` / `cancelled`, `bookings_customer_required` (name+email unless `import`), unique `(service_uuid, external_source, external_id)` |
| `price_options` | per-service rate: `price`, `price_per` (nil = service's), `entitlement` `everyone` / `users` (`user_uuids`) / `role` (`role_name`) / `flag` (`flag_key` in the user's `custom_fields`), `active`, `position` | cascade from service |
| `host_profiles` | public card: `name`, unique `slug`, `headline`, `bio`, `photo_url`, `user_uuid` (`SET NULL`), loose `provider_uuid`, status `active` / `inactive` | — |
| `events` | dated occurrence of a service: `starts_at`/`ends_at`, `capacity` (nil = service's), `price` (nil = service's), `host_profile_uuid`, `location`, status `scheduled` / `cancelled`, `public` | cascade from service; `bookings_event_order` |
| `regular_slots` | weekly usual holder: `day_of_week`, optional `start_time`/`end_time`, `user_uuid` and/or `customer_email` | cascade from service |

### PubSub

Broadcast on the host PubSub (`PhoenixKit.Config.pubsub_server/0`); a
missing server or a failed broadcast is a no-op.

| Topic | Message | Subscribers |
|---|---|---|
| `phoenix_kit_bookings:bookings` (`Bookings.admin_topic/0`) | `{:bookings_changed, service_uuid}` | admin `BookingsLive`; public `ScheduleLive` / `HostLive` (reload only for a service they show) |
| `phoenix_kit_bookings:service:<uuid>` (`Bookings.service_topic/1`) | `{:bookings_changed, service_uuid}` on every booking mutation and every hold taken or released | the public flows (exactly one topic each) |
| `phoenix_kit_bookings:services` (`Services.services_topic/0`) | `{:bookings_service_changed, service_uuid}` on every service, rule and unit mutation | admin `ServicesLive` |

### Settings

| Key | Type | Default | Meaning |
|---|---|---|---|
| `bookings_enabled` | boolean | `false` | module on/off |
| `bookings_user_services_enabled` | boolean | `false` | base-permission holders may CREATE services (off: they still manage the services they already own) |
| `bookings_max_services_per_user` | integer | `1` | per-user creation cap; `0` = unlimited |
| `bookings_notify_email` | string | `""` | where approval requests and regular-slot warnings go for a service without an owner (blank = no mail) |

Core settings read: `"time_zone"` (the site frame), `"from_email"` /
`"from_name"` (Notifier).

### Permissions

`bookings` (base: own services) with sub-permission `bookings.manage_all`
(site-wide + settings page). Declared by `permission_metadata/0`.

### Activity actions

`bookings.service_created`, `service_updated`, `service_status_changed`,
`service_trashed`, `service_restored`, `service_deleted`,
`availability_rule_added`, `availability_rule_removed`, `unit_added`,
`unit_updated`, `unit_removed` (resource `bookings_service`) and
`price_option_added/updated/removed`, `regular_slot_added/updated/removed`,
`import_synced`, `import_rules_synced` (resource `bookings_service`),
`bookings.booking_created`, `booking_confirmed`, `booking_cancelled`,
`regular_slot_conflict` (resource `booking`), `event_created/updated/cancelled/deleted`
(resource `bookings_event`), `host_profile_created/updated/deleted`
(resource `bookings_host_profile`).

### Widget session contract (host → `live_render/3`)

| Session key | Required | Meaning |
|---|---|---|
| `"slug"` | yes | active service slug; unknown slug renders the "not taking bookings" notice |
| `"current_user_uuid"` | no | resolved by core's `assign_embedded_current_user/2` (unknown or deactivated = guest); enables `login_required` services and prefill |
| `"prefill"` | no | map with `"customer_name"` / `"customer_email"` |
| `"wrapper_class"` | no | class on the outer `<div>` |
| `"mode"` | no | `"availability"` = the read-only calendar instead of the booking flow (always so for a service with `bookable_online: false`) |

### Error vocabulary

`Errors.message/2` maps every reason atom the engine, `DayEngine` and the
contexts return (`:invalid_range`, `:too_short`, `:too_long`, `:in_past`,
`:insufficient_notice`, `:too_far_ahead`, `:outside_availability`,
`:overlap`, `:at_capacity`, `:login_required`, `:service_unavailable`,
`:not_cancellable`, `:not_pending`, `:cancel_window_passed`, `:rate_limited`,
`:invalid_waitlist`, `:price_option_unavailable`, `:event_unavailable`,
`:total_too_large`, `:imported_booking`) to a user-facing string; LiveViews
never show a raw atom or engine string.

## Database & migrations

Owns a versioned chain: `PhoenixKitBookings.Migrations.Schema` via
`migration_module/0`, marker `bookings_schema:<N>` as a COMMENT ON
`phoenix_kit_bookings_services`, currently V3 (see the `Migrations.Schema`
moduledoc for what V3 adds). `mix phoenix_kit.update`
applies it in hosts; tests run it via `Ecto.Migrator.run` over the
`Test.SchemaMigration` (V1), `Test.SchemaMigrationV2` and
`Test.SchemaMigrationV3` wrappers in `test_helper.exs`.

- `up/1` is one idempotent pass: every statement is `IF NOT EXISTS` /
  `ADD COLUMN IF NOT EXISTS`, and the marker is stamped last, after every
  statement it certifies. Replaying it on an older database adds only what
  the later versions add.
- `migrated_version_runtime/1` reads the marker through core's
  `PhoenixKit.Migrations.ModuleChain`: a marker-less services table reads as 1
  (it predates the marker), a missing table as 0. A catalog that cannot be read
  (query error, dead pool) raises `ModuleChain.UnreadableError`, never 0:
  `mix phoenix_kit.update` answers 0 with a migration from V1, whose rollback
  drops the tables. An invalid prefix raises too.
- `down/1` with `version: 2` drops what V3 added (imported bookings are
  deleted first: V2's CHECK and NOT NULLs refuse them); `version: 1` also the
  V2 column;
  `version: 0` (the default) drops all ten tables; the current version or above
  changes nothing.
- `expected_schema.ex` is GENERATED by core's
  `dev_docs/squash/generate_module_manifest.exs` (its header has the command) and
  is what `mix phoenix_kit.doctor` and `repair` check these tables against.
  Regenerate it with every chain change; `expected_schema_test.exs` fails until
  it is.
- `opts[:prefix]` is validated by core's rules (`ModuleChain.prefix!/1`: lower
  case, length cap; `ArgumentError` otherwise) before interpolation, and
  `uuid_generate_v7()` is always schema-qualified: a bare call breaks every
  `--prefix` install and works everywhere else.
  `schema_prefix_conformance_test.exs` greps for both.
- V1, V2 and V3 are released and immutable. A shape change is
  the next version: add its
  statements to `up/1`, bump `@current_version`, extend `down/1`, mirror the
  V3 wrapper for the test chain, regenerate the manifest, and extend
  `migrations_test.exs`.

UUIDv7 primary keys; `use PhoenixKit.SchemaPrefix` on every table-backed
schema (the conformance test enforces it).

## Testing

- Test DB `phoenix_kit_bookings_test` (`MIX_TEST_PARTITION` suffix
  honoured). `mix test.setup` creates it, `mix test.reset` drops and
  recreates it. `config/test.exs` honours `PGUSER` (default `postgres`),
  `PGPASSWORD`, `PGHOST`, `PGDATABASE` (a value exported for other work
  redirects the suite too) and `PGPOOL` (a positive integer).
- Without Postgres: `engine_test.exs` (Engine + DayEngine, pure),
  `core_pin_conformance_test.exs`, `schema_prefix_conformance_test.exs`,
  `phoenix_kit_bookings_test.exs`. Everything on `DataCase` / `LiveCase` is
  `:integration` and excluded when core's `PostgresPreflight` cannot reach
  the database (a banner says so).
- Schema build in `test_helper.exs`: `PhoenixKit.Migration.ensure_current/2`
  for core's tables, then the module chain via `Ecto.Migrator.run` (`{1,
  Test.SchemaMigration}`, `{2, Test.SchemaMigrationV2}`, `{3,
  Test.SchemaMigrationV3}`), then
  `bookings_enabled` set BEFORE `Sandbox.mode(:manual)`.
  `PhoenixKit.PubSub.Manager`, `PhoenixKit.ModuleRegistry` and the rate
  limiter's backend are started,
  the URL-prefix persistent term is forced to `"/"`, and `Test.Endpoint`
  starts only when the DB is available.
- Support modules: `DataCase` (sandbox owner, `errors_on/1`, imports
  `Fixtures`); `LiveCase` (`@endpoint Test.Endpoint`, `fake_scope/1`
  defaulting to a site-wide admin `["bookings", "bookings.manage_all"]`,
  pass `permissions: ["bookings"]` for an own-services-only user;
  `put_test_scope/2` stores it under session key `"phoenix_kit_test_scope"`,
  which `Test.Hooks.on_mount(:assign_scope)` turns into
  `phoenix_kit_current_scope` / `phoenix_kit_current_user`); `Test.Router`
  (admin under `/en/admin/...`, public bare, matching `Paths`);
  `Test.Layouts` (`:root`, `:app` with `#flash-info` / `#flash-error` /
  `#flash-warning`, `:public` as the `config :phoenix_kit, layout:` target,
  `render/2` catching error templates); `Fixtures` (`slot_service_fixture`,
  `freeform_service_fixture`, `hotel_service_fixture`,
  `business_hours_rule_fixture`, `customer_attrs`, `next_weekday`; names
  are uniquified per call so a default row cannot mask a wrong-service
  fallback).
- `config :phoenix_kit` wires `repo:`, `endpoint:` (token signing) and
  `layout:`; `PhoenixKit.Mailer` runs on `Swoosh.Adapters.Test`, so assert
  mail with `Swoosh.TestAssertions`.
- `create_booking/4` accepts `:now` / `:today` for time injection; engine
  functions take the zone as their last argument for the same reason.
- Known noise, not failures: a "redefining module" warning per
  `test/support` module (`elixirc_paths(:test)` compiles the directory AND
  `test_helper.exs` `Code.require_file`s the same files). No known flakes.

## Feature notes

- **Imported entries** (`Imports`): `sync_bookings/4` / `sync_rules/4` take an
  `external_source` and the full current list; rows of that source are
  upserted by `external_id` and the missing ones removed, nothing else is
  touched. With `window: {from, until}` (the iCal import passes the span it
  parsed) only bookings whose event the source must have read can be missing
  (timed: the window less a day at each end; dated: by site dates, so a stay
  for tonight counts and one that ended today does not), and those are
  cancelled (seat freed, row kept, reactivated if the entry returns); other
  rows are never touched, so past imports are kept. `sync_rules/4` has no windowed caller and mirrors
  in full. Imported bookings skip the engine (facts), need no customer, send
  no mail and hold one seat each; `Policy.cancel_booking/3` refuses them
  (`:imported_booking`) and the admin list hides the button (the next sync
  would bring them back, on top of whatever was booked meanwhile).
- **iCal** (`ICalImport` + `ICalImport.Parser`): own small parser (limits in
  its moduledoc); the fetcher is `config :phoenix_kit_bookings, :ical_fetcher`
  (default `HTTPFetcher`; tests swap it). The URL is admin input fetched by
  the server, so `HTTPFetcher` (on Mint, the way core's `Storage.RemoteFetch`
  works) checks that every address the host resolves to, and every redirect
  hop's, is public (`PhoenixKit.Utils.PublicAddress`), connects to the
  checked address, allows ports 80/443, caps the body at 5 MB while
  streaming. A LAN feed is let through only by `config :phoenix_kit_bookings,
  ical_allowed_hosts: [...]` (+ `ical_allowed_ports:`). Credentials in the
  URL go as HTTP Basic auth to its own origin only (a redirect `Location`
  with credentials is refused); the form shows them redacted
  (`HTTPFetcher.redact/1`) and never logs them. The service form refuses
  `localhost` and non-public IP literals up front. A cut-off body (no
  `END:VCALENDAR`) or one over 20 000 occurrences is an error and deletes
  nothing; so is one whose expansion runs past 20 s or 256 MB (the parse runs
  in its own monitored process with a deadline and `max_heap_size`: the feed
  is a third party's input). A COUNT spends itself from DTSTART but the
  per-rule cap only on what reaches the window. NUL is dropped and non-UTF-8
  bytes become U+FFFD before anything reaches Postgres, and a raise anywhere
  in a sync is stamped as its error instead of crashing the job. Syncs of
  one service are serialised by its row lock, and a read that began before
  the last applied one is dropped (`Imports`'
  `:fetched_at`, kept per source in the service's `settings`).
- **Price options** are re-judged inside the locked create; the public flow
  offers only entitled ones and drops anything else the client sends.
- **Regular slots** never block: flag + activity + owner email.
- **Availability view** (`AvailabilityView`, `AvailabilityCalendar`) shows
  occupancy, not bookability: notice and max-advance are not applied.
- **Events** live on minute services only: creating one on, or moving one
  onto, a day/night service is refused, booked or not (that capacity reads
  dates and would never see the sign-ups). They bypass the service's
  availability rules and its provider's other bookings (the organiser chose
  the time; the event occupies the provider whether or not anyone signs
  up); their seats still
  occupy the service for its own picker. A sign-up takes its times and
  price from the event row under lock, and its seats count against the
  service's: a sign-up is refused unless the event's seats taken plus this
  one fit beside the service's other bookings and holds at the busiest
  moment (`Bookings.service_full_for_event?/3`), unless the event's own
  capacity is larger than the service's seats (it brings its own room) or
  it has `ignore_service_capacity` (kept in its `settings`). `update_event/3`
  locks the service rows, then the event row (a sign-up's order), and
  judges the stored row: its (effective) capacity cannot drop below the
  seats taken; new times or another service MOVE its active bookings in the
  same transaction, keeping the total each customer agreed to (refused if
  they do not all fit there, or the
  destination is a day/night service), mailing each
  customer a "Booking moved" `.ics` and rescheduling the reminder (a
  reminder job carries the start it was made for; an outdated one sends
  nothing); a status change to `cancelled` cancels its active bookings in
  the same transaction (`Bookings.cancel_event_bookings/2`, one conditional
  UPDATE), and their mail, waitlist and activity follow the commit
  (`Bookings.announce_cancelled/2`). A move mails every moved customer
  unless the update itself passes `notify: false`: a booking's own
  `notify: false` at creation is not stored.
- **Totals**: a price or a stamped total beyond `NUMERIC(12,2)` is a
  validation error / `:total_too_large`, never a database raise.

### Accepted races (decided 2026-11-26)

- `Policy` re-reads the service/event before authorizing; an ownership
  change committed in the milliseconds between that read and the write is
  not seen.
- A regular-slot conflict across the fall-back hour flags a span up to an
  hour wider than the booking (advisory only).
- `Imports`' `:fetched_at` compares wall clocks: two app nodes with skewed
  clocks can rank two overlapping reads the wrong way round.
- Two VEVENTs sharing a UID (and RECURRENCE-ID) import as one: the later in
  the file wins, not the higher `SEQUENCE`.
- An `.ics` SEQUENCE has one-second precision: two revisions of a booking in
  the same second carry the same number.
- `HTTPFetcher` keeps its own Mint fetch instead of core's `RemoteFetch`
  (whose `resolver:` is public since core 3.10): `RemoteFetch` refuses a URL
  carrying credentials, and a private feed sends them as Basic auth.

Feature behaviour lives in the `@moduledoc`s (`Engine`, `Bookings`,
`Policy`, `BookingFlow`, `Migrations.Schema`, `BookingWidgetLive`). The
product survey behind the one-model/three-shapes decision and the list of
what `phoenix_live_calendar` already covers is
`dev_docs/research/2026-07-24-booking-module-research.md`.

## Versioning & releases

SemVer. The version is single-sourced in `mix.exs` (`@version`); `version/0`
reads it at compile time and the behaviour test asserts against
`Mix.Project.config()[:version]`, so nothing else needs bumping.

Release procedure (the steps the maintainer runs):

1. Bump `@version` in `mix.exs`; add a `CHANGELOG.md` entry headed `## x.y.z - YYYY-MM-DD`.
2. `mix precommit` clean.
3. Commit (`"Bump version to x.y.z"`) and push; verify the push landed.
4. `mix hex.publish`.
5. Tag, matching the form of the newest existing tag (`git tag --sort=-creatordate | head -1` shows it), and push the tag.
6. GitHub release via `gh release create` if the repo does those (`gh release list` shows whether it does).

Tags are immutable pointers: never tag before the commit is pushed and the
publish has succeeded.

## Pull requests & commits

- Commit messages start with an action verb (`Add`, `Update`, `Fix`, `Remove`, `Merge`).
- Version bumps and CHANGELOG entries land with the release commit on upstream, not in feature PRs.
- **Review files** (same rule as `phoenix_kit` core). Where a review goes depends on what was reviewed:

  | What was reviewed | Where the review goes |
  |---|---|
  | One pull request | `dev_docs/pull_requests/{year}/{pr_number}-{slug}/{AGENT}_REVIEW.md` |
  | A release (everything since the last release, before the next) | `dev_docs/release_reviews/{version}/{AGENT}_REVIEW.md` |
  | Anything else (direct commits, a batch of merges, a topic, a week) | `dev_docs/reviews/{YYYY-MM-DD}-{topic}/{AGENT}_REVIEW.md` |

- ⚠️ **`dev_docs/pull_requests/` holds pull requests only.** Every folder in it starts with a real PR number. A review of anything that is not one PR goes to `release_reviews/` or `reviews/`. A review of several PRs at once writes one file per PR there and its summary in `reviews/`.
- **Only `pull_requests/` has a `{year}/` level.** `release_reviews/` is by version (`1.2.0`, no `v`), `reviews/` by the day of the review and a topic (`2026-11-05-direct-commits`).
- **A release review is filed under the version it is for**, not under a date. The folder is made when the first review is written, and is used by every agent reviewing that release.
- **Each agent writes its own file** (`CLAUDE_REVIEW.md`, `CODEX_REVIEW.md`, `GEMINI_REVIEW.md`, …) and never edits another agent's. A second review of the same thing by the same agent is a new section in its own file, or a file with the date in its name (`CODEX_REVIEW_2026-11-21.md`). `FOLLOW_UP.md` beside the reviews records how each finding was resolved.
- **A review is written to its file, not only said in the chat.** A review that fixed things names the commits.
- **Severities:** `BUG - CRITICAL/HIGH/MEDIUM`, `IMPROVEMENT - HIGH/MEDIUM`, `NITPICK`.

## TODOs

- Payment collection: product decision pending (pay-at-booking vs deposit vs
  invoice-later). Totals are already stored; billing plugs into
  `create_booking`'s success path once decided.
- Two-way calendar sync (Google/Outlook OAuth): blocked on provider
  credentials. iCal import: `RDATE`, `BYSETPOS`, `BYMONTH`, yearly ordinal
  `BYDAY` and VTIMEZONEs beyond fixed offsets / yearly BYMONTH+BYDAY
  observances are not expanded.
- Recurring bookings: pick the data model (series table vs rrule) before
  building.
- Viewer-timezone slot display: unblocks when a service is not a physical
  venue (virtual services).
- Per-date (seasonal) pricing rules and customer-chosen named units:
  unblocks on a product request.
- Retire `@unbounded_minutes` when `phoenix_live_calendar` ships an explicit
  unbounded-duration semantic.
