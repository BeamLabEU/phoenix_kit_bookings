# Release review: 0.4.0

**Reviewer:** Claude · **Date:** 2026-12-28 · **Scope:** `0.3.1..a9688b5` (PR #12, its two review passes and a lock
refresh), plus the fixes below. PR #12's own findings are in
`dev_docs/pull_requests/2026/12-availability-waitlist-ical-sync/CLAUDE_REVIEW.md` and are not repeated.

**Status:** released as 0.4.0. The maintainer decided a second review was not needed.

## Findings

### BUG - MEDIUM: a stale service form got past the timed/dated guard
`Services.update_service/3` decided whether the unit switched from the caller's struct. A form opened while the service
was `night` could save `day` after someone else had made it `minutes` and taken timed bookings. By the struct that is
night to day, which is free, so the bookings of the other shape stopped counting and their time could be sold again.
**Fixed:** the switch is judged from the row read under the service lock.

### BUG - MEDIUM: an event could come back on a day/night service
A cancelled or past event does not block a service from becoming day/night, but `Events.update_event/3` checked the
service's unit only when the event changed service. Reopening such an event, or moving it to a new time, put a timed event
on a service that counts dates. **Fixed:** the check covers new, moved and reopened events. `create_event/2` also takes
the service lock now, so it cannot slip in beside a switch.

### IMPROVEMENT - MEDIUM: clearing a feed was not atomic, and its rows blocked a switch
The imported rows were removed after the update had committed and the result was ignored, so a failure left rows nobody
can cancel. Also, a feed's own rows blocked a timed/dated switch, even when the same save removed the feed. **Fixed:** the
update and the removal are one transaction, and rows about to go do not count. With the feed kept, the switch is still
refused: its rows would not count until the next sync.

### IMPROVEMENT - MEDIUM: "Book again" led to a 404
The cancellation mail linked to the booking page even when the module is off or the service takes no public bookings.
**Fixed:** the line is left out then. The waitlist asks the same `Services.takes_public_bookings?/1`.

### NITPICK: some text limits relied on Ecto's default count
Ecto 3.15, which the lock resolves to, counts code points by default; older versions count graphemes. PR #12 set the
option on most fields. **Fixed:** set on the remaining free-text ones too. No behaviour change on the locked version.

## Not fixed

- **NITPICK:** a hold taken in the instant of a timed/dated switch is not seen by it. It expires in five minutes.
- **NITPICK:** a declined request that was never confirmed also gets the cancelling `.ics`, for an entry the customer's
  calendar never had.
- **NITPICK:** a time freed by the iCal sync does not notify the waitlist. That was so in 0.3.1 too.
- The proxy and live-refresh notes in PR #12's review still stand.

## Worth a second look

- `Services.locked_update/3`: `Imports.sync_bookings/4` runs nested in its transaction, so its activity entry and first
  broadcast happen before the commit. `update_service/3` broadcasts again after it.
- The lock in `Events.create_event/2` has no test of its own: it needs two connections.
- 0.4.0 rather than 0.3.2, because sites will see the changes listed under "Changed" in the CHANGELOG.

## Tests

Four tests cover the fixes, one of them an extended existing test; each fails without its fix. The currency-length test
passes with or without the option on Ecto 3.15.
