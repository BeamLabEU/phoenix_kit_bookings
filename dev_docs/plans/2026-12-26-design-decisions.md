# Design decisions (2026-12-26)

Leftovers from the review rounds of PR #12, settled with the external AI panel.
Panel: codex (GPT-6.3-Astra), grok (Grok 4.7), agy (Gemini 4 Neon, told to use no tools), vibe (Mistral Large 4), kimi (K3.1 Pro). Each seat gave a verdict per item on a brief with file:line context; decisions below follow the arguments, not the vote count. Items marked **Max** are not built: they are data-model, hard-to-undo, money/pricing or visible privacy/security calls.

| # | Question | Decision | Why |
|---|---|---|---|
| BK1 | Unit-tracked stay confirmed with no unit | Refused with `:at_capacity` when the service has active units and none is free for the whole stay; mirrored in the advisory/picker check | The form promises every booking gets a unit. Services without active units keep pooled capacity. |
| BK2 | Anonymous holds unthrottled | Per-peer RateLimit bucket on hold creation (configurable, `per_hold_peer`); when tripped the hold is skipped and the flow continues. Concurrent-holds-per-peer cap only if holds already carry the peer (no schema) | Reuses the limiter; holds are best-effort, so a real visitor never notices. |
| BK3 | Nobody told about pending requests | Owner (or `bookings_notify_email`) mailed on new pending bookings, with a link to Reservations; settings help widened | Someone must act on a pending request; confirmed bookings would be noise. |
| BK4 | Policy doc promises admin-assigned services | Moduledoc and AGENTS.md corrected to "services they already own" | An owner picker is a feature with its own authorization questions. |
| BK5 | Restore always makes a service active | Status before trashing stored in the service's settings JSONB; restore uses it (recognised statuses only), else inactive; flash names the result | Never publishes by surprise; no schema. |
| BK6 | Login-required service is a dead end | Requirement shown up front with a locale-aware login link carrying `return_to` (BookLive, EventLive, widget); server-side check kept | Core 3.13.0 already honours `return_to`. |
| BK7 | Event cancel fan-out in the caller | One broadcast per service instead of one per booking; mails stay synchronous. Oban fan-out deferred | Grok, agy, vibe: tens of sign-ups; codex preferred Oban (capacity is not capped by schema). Revisit if large events appear; noted in the moduledoc. |
