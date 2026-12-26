# Design decisions (2026-12-26)

Leftovers from the review rounds of PR #12, settled with the external AI panel.
Panel: codex (GPT-6.3-Astra), grok (Grok 4.7), agy (Gemini 4 Neon, told to use no tools), vibe (Mistral Large 4), kimi (K3.1 Pro). Each seat gave a verdict per item on a brief with file:line context; decisions below follow the arguments, not the vote count. Items marked **Max** are not built: they are data-model, hard-to-undo, money/pricing or visible privacy/security calls.

| # | Question | Decision | Why |
|---|---|---|---|
| BK1 | Unit-tracked stay confirmed with no unit | Refused with `:at_capacity` when the service has active units and none is free for the whole stay; mirrored in the advisory/picker check | The form promises every booking gets a unit. Services without active units keep pooled capacity. Built: 8e9c480. |
| BK2 | Anonymous holds unthrottled | Per-peer RateLimit bucket on hold creation (configurable, `per_hold_peer`); when tripped the hold is skipped and the flow continues. No concurrent-holds cap: holds do not carry the peer, and storing it would be a schema change. Default 20 an hour | Reuses the limiter; holds are best-effort, so a real visitor never notices. Built: f108832. |
| BK3 | Nobody told about pending requests | Owner (or `bookings_notify_email`) mailed on new pending bookings, with a link to Reservations; settings help widened | Someone must act on a pending request; confirmed bookings would be noise. Built: 4f70af4. |
| BK4 | Policy doc promises admin-assigned services | Moduledoc and AGENTS.md corrected to "services they already own" | An owner picker is a feature with its own authorization questions. Built: a54ed7b. |
| BK5 | Restore always makes a service active | Status before trashing stored in the service's settings JSONB; restore uses it (recognised statuses only), else inactive; flash names the result | Never publishes by surprise; no schema. Built: 4ccab35. |
| BK6 | Login-required service is a dead end | Requirement shown up front with a locale-aware login link carrying `return_to` (BookLive, EventLive, widget); server-side check kept | Core 3.13.0 already honours `return_to`. Built: 7141ca7. |
| BK7 | Event cancel fan-out in the caller | One broadcast per service instead of one per booking; mails stay synchronous. Oban fan-out deferred | Grok, agy, vibe: tens of sign-ups; codex preferred Oban (capacity is not capped by schema). Revisit if large events appear; noted in the moduledoc. Built: 5c58549, cca4679. |

Strings in et and ru: 570d868. Suite: 434 tests, 0 failures (core 3.13.0 Hex lock). The 9 new behaviour tests fail with `lib/` reverted to 7486d3d. Nothing in this round went to Max.

## Final round (2026-12-26): items escalated to Max, decided with the panel

Max delegated these with one fixed rule: no deletion is on by default; every automatic deletion is opted into, and an upgrade never starts deleting on its own.

| # | Question | Decision | Why | Built |
|---|---|---|---|---|
| DEL11 | The hourly iCal sync deleted every imported booking that ended more than a day ago (the parser reads from yesterday on; `Imports.sync_bookings` deleted every row missing from what was parsed) | `ICalImport` passes the window it parsed (`window: {now - 1 day, now + 365 days}`) to `sync_bookings/4`. Only rows overlapping that window less a margin (one day for timed rows: the site zone of an all-day event; two days for dated rows: the zone plus the whole day a short event's date stands for) can be missing; rows outside are never touched, so past imported bookings are kept. A booking inside the window that left the feed is **cancelled** (status `cancelled`, `cancelled_at` stamped, seat freed, row kept), not deleted; the entry coming back reactivates the same row by `external_id` (`import_changeset` clears `cancelled_at`/`cancel_reason`). Stats gain `cancelled`; the Sync now notice reports it. Without `:window` the list is the whole calendar and missing rows are removed as before: that is only the explicit act of clearing a service's feed URL (`Services.drop_feed_imports/3`). `sync_rules/4` shares the helper but has no windowed caller: unchanged, full mirror. | All seats: fix it. codex, kimi: pass the parser's actual window from `ICalImport` rather than change the generic full-mirror semantics; codex: cancel, not delete, since the booking schema has a reversible status and a reappearing event can reactivate by its external id. Max's rule: nothing from the past is lost by a routine sync. | 218a788, cb1e64b, 1325264, c1c4dde |
