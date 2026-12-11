# PR #11 — Name the service edit page by its record, and update the HTTPFetcher note

**Author:** mdon · **Head:** 59708c6 (two commits on ae29c5d; open when reviewed) · **Reviewer:** Claude ·
**Date:** 2026-12-11 · **Scope:** `Web.Admin.ServiceFormLive`, `AGENTS.md`, the three gettext catalogues,
`admin_live_test.exs`

The service edit page drops its record crumb, sets `page_title` to "Edit <name>" (the browser tab) and
`page_heading` to the name (the admin bar), and reassigns both after a save. The `AGENTS.md` note on
`HTTPFetcher` is rewritten around the real reason it keeps its own fetch.

## Verdict

Correct and safe to merge. No BUG. Two small gaps were closed on top of the merge, each with a test that
failed first; one doc line was added. Reviewed merged onto main (6d80d26, the lock refresh to core
3.11.0): it merges clean.

## What was checked

- **Against core's rule.** The assigns match `dev_docs/guides/2026-09-25-admin-header-trail.md` in core
  ("Edit pages"): crumbs stop at the list, `page_title` is the tab, `page_heading` the bar, a blank name
  becomes "Untitled", and no `page_heading_path` because a service has no admin page of its own. Posts
  hand-rolls the same three assigns.
- **The heading survives.** Core's admin `on_mount` clears `page_heading` on every `handle_params`
  after the first. `ServiceFormLive` has no `handle_params/3` and nothing patches it (create ends in
  `push_navigate`, a fresh mount), so a heading set in `mount/3` stays. This was read in core's
  unreleased `main` (888c5bfb6), not run: no published core has `page_heading`.
- **Older cores.** Hex's newest core is 3.11.0 and it has no `page_heading`, so every host today shows
  `Bookings / Services / Edit <name>` in the bar. The PR calls nothing new in core, so the
  `>= 3.5.0` floor is untouched. (The PR text says the header shows "Edit <name>" "as before"; before, it
  showed `Services / <name> / Edit`. The new form is what core's guide accepts for an older core.)
- **"Edit pages", plural.** The PR text is shared with the other modules' PRs. Bookings has one edit
  page; events and hosts are edited inline on their lists, and their "Edit" buttons keep the `Edit`
  msgid, which is why the catalogue did not lose it.
- **Catalogues.** `mix gettext.extract --check-up-to-date` passes and a re-merge changes nothing. The two
  new msgids are filled in `et` ("Muuda %{name}", "Nimetu") and `ru` ("Изменить %{name}",
  "Без названия"); the verb forms match the existing `Edit` entries and core's.
- **The `AGENTS.md` note.** Both claims hold in core 3.11.0: `RemoteFetch.download/2` documents
  `resolver:` since 3.10.0 (its CHANGELOG), and refuses a URL with `userinfo` (`:invalid_url`).
- **Suite.** 403 tests, 0 failures on the merge, database reachable, no exclusion banner.

## Findings

### IMPROVEMENT - MEDIUM — a rename made elsewhere did not reach the header after "Sync now"
The PR refreshes the header where a save replaces `@service`, but `handle_async(:sync_ical, …)` also
replaces it, with the row re-read from the database. If another admin renamed the service while the page
was open, the sync brought the new row into `@service` and left the tab, the bar and the in-page title on
the old name. The stale name is older than this PR (the crumb and `heading` were mount-only before); the
PR introduced the rule "reassign after anything that can change the name" and missed the second writer.

**Fixed.** `assign_service/2` assigns the service and its header together, and both the save and the sync
go through it. Test: `new_admin_live_test.exs`, "Sync now picks up a rename made elsewhere".

### NITPICK — a padded name was not trimmed
`display_name/1` tested `String.trim(name) == ""` but returned the name untrimmed, where core's
`PageHeading.display_name/1` returns the trimmed one. `cast/3` does not trim, so `"  Padded studio "`
saves as typed and the tab title was `"Edit   Padded studio "`. Browsers collapse the spaces, so nobody
would have seen it; the point is that the later swap to core's helper should change nothing.

**Fixed** (trim, as core does). Test: `admin_live_test.exs`, "a name saved with spaces around it is shown
trimmed".

### NITPICK — the comment described only the unreleased core
The header comment said the trail reads `Bookings / Services / <service>`. That is true on a core nobody
can install yet. **Fixed:** the comment now says what released cores show, and `AGENTS.md` gained an
"Admin header" convention line with the pointer to `PageHeading.assign_edit/3` for when the floor
allows it.

### NITPICK — the "Untitled" branch cannot be reached
`name` is `NOT NULL` and `validate_required`, which counts an all-space string as missing, so a stored
service always has a name. The branch is the fallback core's guide asks for. **Not fixed**, and
not tested: there is no row to test it with.

### NITPICK — the tests read the socket
`page_heading` is asserted through `:sys.get_state(view.pid).socket.assigns`, as the existing `trail/1`
helper does. The test layout does not render the admin bar, so there is no markup to assert on. **Not
fixed**; it matches the file.

## Other PRs without a `CLAUDE_REVIEW.md`

#2, #3, #5, #6, #8 and #10 have no review file of mine in their own directories. They were covered by the
two whole-module reviews (`core-3.4-general-review`, 2026-11-06, all of `lib/`; and
`since-0.2.0-general-review`, 2026-11-29, which is chiefly PR #10), so they were not reviewed again.
