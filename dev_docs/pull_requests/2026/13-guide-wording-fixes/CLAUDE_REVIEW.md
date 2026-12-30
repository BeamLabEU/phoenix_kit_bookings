# Review of PR #13

**Fix wording and a missing notice found while writing the 0.4.0 guide**
**Author:** @mdon · **Reviewer:** Claude · **Date:** 2026-12-30 · **State at review:** open, head `007ff38`, on top of
`main` (`c6d0e63`, 0.4.0) · **Scope:** the whole diff with the code around it. Fixes: `b74be08`.

## Verdict

Good to merge with the fixes below. No bug found in what the PR changes. Two of its four fixes stopped short of a case
next to the one they cover.

## IMPROVEMENT - MEDIUM

**The Time unit refusal told the admin to cancel what cannot be cancelled.** Fixed. It counts imported bookings among the
"upcoming bookings" and says to cancel them under Reservations. `Policy.cancel_booking/3` refuses an imported booking and
the list shows no button for it, so on a service with a calendar feed the advice led nowhere. Imported bookings are now
counted on their own ("2 imported bookings"), and the message adds that they go from the calendar they come from or by
clearing the Calendar feed URL. New strings are in `et` and `ru`.

**A refused event sign-up still used the booking wording.** Fixed. The PR reworded the log-in notice, but a refusal at
submit went through `Errors.message/1`. With the service's seats taken by an ordinary booking at the event's time, the
page said "That time is fully booked. Please pick another.", and an event has no other time to pick. `EventLive` now
words `:at_capacity`, `:login_required` and `:service_unavailable` for an event, with strings the catalogues already had.

## NITPICK

- **Fixed:** `take_hold/2` treated a failed hold insert as "nothing to say", though the time is just as unreserved. Any
  missing hold now shows the notice, which also folds the nested `case` back into one `with`.
- **Fixed:** AGENTS.md said changeset messages stay English; the translated Time unit refusal is now named as the exception.
- **Not fixed (older than the PR):** "N places left" on the event page counts the event's seats only. When the service
  itself is full at that time the page still offers the form, and the refusal comes at submit. Showing it up front means
  running `Bookings.service_full_for_event?/3` on every load of the event and schedule pages.
- **Not fixed (older than the PR):** a hold lasts five minutes, and a visitor who takes longer over the form is not told
  that it ran out.

## What was checked

- Core's `translate_error/1` passes the already translated message through: it has no catalogue entry and no `%{}` left.
- The counts run under the service lock, and only when the save switches between timed and dated.
- `hold_refused` cannot go stale: `take_hold/2` is the only way to the details step and sets it each time.
- A pending reservation has Approve and Cancel, so the approval mail's new wording is right.
- The PR's proxy verdict (BK-6) matches `RateLimit`: the peer is LiveView's `:peer_data`, resolved by the host.
- The `et` and `ru` plural forms of the new strings.

## Gate

Every step of `mix precommit` passes (run in parallel, not through the alias), and the catalogues are up to date.
449 tests, 0 failures, DB reachable. The event test was seen failing before its fix.
