# Review of PR #15

**Use core's shared pieces: migration reader and components**
**Author:** @mdon · **Reviewer:** Claude · **Date:** 2026-12-31 · **State at review:** open, head `edcc375`, on top of
`main` (`827c437`) · **Scope:** the whole diff, with core 3.15.0's `ModuleChain`, `table_default` (and its `TableFit`
hook), `status_badge` and `Utils.Date`. The tables were checked in a browser with core's own hooks and daisyUI.
Fixes: `7ec09dc`, `afef15d`, on `review/pr-15`.

## Verdict

Good to merge with the fixes below. The core release it waited for is out (3.15.0), and `main` now requires it. The
migration reader is PR #14's, reviewed there; its fixes are carried over. The date names and the badges are right.
The table swap was not: it cut names off, and hid columns with no other way to read them.

## BUG - HIGH

**Host, unit and price option names were cut to a few letters.** Fixed. `fit` gives its lead column room through the
header row. The hosts, units, price options and regular slots tables have none, so the lead cell's `max-w-0` was left
alone and the column collapsed: 35 px on a phone ("Kat…" for "Katariina Tamm"), and names wrapped into 115 px of a
1100 px table. These tables now go without `fit`, and so does the availability rules table, which has four short columns.

**On a phone an admin could not see who booked.** Fixed. `fit` hides the columns that have no room. On Reservations that
is the status, then the customer, then the service, beside an Approve button. Before the PR the table scrolled sideways.
The description says there is a card view on narrow screens, but core renders one only when it is given `items`, and none
were passed. Reservations, Services and Events now have one: always on a phone, and by core's toggle on wider screens.
The cells and the row actions are function components used by both views.

## BUG - MEDIUM

**A booking's time could be cut off.** Fixed. "When" is the lead column, with `whitespace-nowrap`, and a lead cell hides
what does not fit: "05 Jan 2027 → 08 Jan 202". It wraps now.

## NITPICK

- **Fixed:** a customer's note on Reservations started with a blank line (older than the PR): `whitespace-pre-line` showed
  the template's own line breaks.
- **Fixed:** AGENTS.md now says when a table may use `fit`, and which names come from core's catalogue.
- **Not fixed:** the badges for events, hosts, units, rules and price options are still hand-written spans. They look the
  same as before.

## Checks

On Hex core 3.15.0: 467 tests, 0 failures, none excluded; `mix precommit` clean.
In the browser, from the rendered pages: no cut cell and no sideways scroll at 500, 780, 820, 1000 and 1300 px; cards at
500 px; at 780 px two columns dropped with "+2" shown.
