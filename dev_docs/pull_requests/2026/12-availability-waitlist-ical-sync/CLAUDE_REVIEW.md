# Review of PR #12

**Fix booking availability, waitlist, reminders and the iCal sync; admin and public page fixes**
**Author:** @mdon · **Reviewer:** Claude · **Date:** 2026-12-28 · **State at review:** open, head `f337fce`, reviewed with
`main` (`1e5b6c6`, core floor 3.14.1) merged in · **Scope:** all of the `lib/` diff with the code around it.

## Verdict

Good to merge with the two fixes below. The merge with `main` is clean and the suite was green before any fix (436 tests,
DB reachable). Both defects are in the iCal sync, and both are regressions this PR introduces.

## BUG - MEDIUM

**A stay for tonight stayed held after it left the feed.** Fixed. `Imports.within?/3` narrowed the window by two days for a
dated row. The window starts a day ago, so a row had to end more than 24 hours from now to count as missing, and a stay
for tonight ends at the next midnight. A guest who cancelled tonight's room on the outside calendar left it blocked, and
nobody could free it: an imported booking cannot be cancelled by hand. On `main` the row was deleted and the room freed.
The margin is now a comparison of site dates. An event over by the window's start ended on that site date at the latest,
so its row ends by the following date; anything ending later was read. Past stays are still kept.

**A large SUMMARY on a recurring event stalled the sync.** Fixed. `ICalImport.truncate/2` went from `String.slice/3` to
`String.graphemes/1` over the whole text, once per occurrence, outside the parser's guarded process (its deadline and heap
ceiling do not cover the mapping). Measured on a 4.5 MB text: 29 µs before, 953 ms after, per occurrence. A feed under the
5 MB cap with one daily event would hold the job for minutes, and the caps allow 20 000 occurrences. It now reads only the
first `max + 1` code points; the cut still falls on a whole grapheme.

## NITPICK

- **Fixed:** the comment over `pick_unit/3` still said the capacity check guarantees a free unit, which this PR disproves.
- **Not fixed:** a page left open when the module is turned off can still join the waitlist. No booking comes of it.
- **Not fixed:** `notify: false` on a service with `require_approval` still mails the owner once per booking, so a bulk
  import through `create_booking/4` with the default source sends one mail per row. The code says this is intended; an
  importer can pass `source: "admin"`, which confirms at once.
- **Not fixed:** `Services.drop_feed_imports/3` runs after the update commits and its result is ignored. If it fails, the
  feed URL is gone and its rows stay, with nothing left to remove them. It needs a database failure between two adjacent
  statements; putting both in one transaction would close it.

## Checked and found right

- `pick_unit!/3` is not on the event sign-up path, so events that bring their own room still take sign-ups.
- A slot ending at midnight stays free on an always-open service, with buffers, and before a closed day; one that runs
  past closing is `:unavailable`.
- The time-unit guard takes the same service row lock as every create.
- The waitlist claim is one conditional UPDATE, and no unique index can make the hand-back to `open` raise.
- `PublicGate` leaves the manage page open, and the login link's `return_to` is encoded.
- Cancelling an event still broadcasts once for its service, through `tap_log/3`.

## Tests

Two added in `ical_import/sync_test.exs`. The one for tonight's stay was run against the unfixed code and fails there. The
large-summary one was not; its evidence is the measurement above.
