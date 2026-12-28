# Release review: 0.3.1 (second review)

**Reviewer:** Mistral Vibe · **Date:** 2026-12-28 · **Scope:** `0.3.0..1e5b6c6` plus the prepared
uncommitted changes (the `PageHeading` switch in `ServiceFormLive`, the regenerated catalogues, the
AGENTS.md corrections, the 0.3.1 bump), as second reviewer after `CLAUDE_REVIEW.md` beside this file.

## Verdict

No BUG found. The prepared change is correct, and every claim of the first review that I re-checked
held. One NITPICK fixed (an AGENTS.md line over the wrap column). Two observations on record, neither
blocking. Gate green: `mix precommit` clean (compile `--warnings-as-errors`, format, credo --strict,
dialyzer with only the two `.dialyzer_ignore.exs` skips) and `mix test` 405 tests, 0 failures,
database reachable, no exclusion banner.

## What was checked

- **The floor, 3.14.1.** `mix.exs`, README, AGENTS.md, `core_pin_conformance_test.exs` and `mix.lock`
  agree; the lock resolves to 3.14.1, so the suite ran on the floor itself. The conformance test now
  rejects 3.14.0 and admits 3.14.1, 3.14.2 and every later 3.x minor.
- **The `PageHeading` call.** Core 3.14.1's `assign_edit/3` writes `page_title` ("Edit %{name}"),
  `page_heading` (trimmed, "Untitled" when blank) and `page_heading_path` (nil without `path:`), all
  through core's gettext; `display_name/1` is the same trim the module hand-rolled. The new
  `assign_titles/3` reproduces the old assigns exactly, including the absent `path:`.
- **The heading-reset hook.** Core's admin `on_mount` clears `page_heading`/`page_heading_path` on
  every `handle_params` after the first. `ServiceFormLive` defines no `handle_params/3` and contains
  no `push_patch` — its two navigations are `push_navigate`, full remounts that re-run `mount/3` — so
  the heading set at mount survives the page's lifetime. Verified against the hook in core's
  `users/auth.ex`, not just the first review's say-so.
- **One writer of `@service`.** `mount/3`, `save(:edit)` and `handle_async(:sync_ical)` all replace
  the service through `assign_service/2`, which now writes the titles with it; `action` is assigned
  before the `mount` call, and the other two sites run after mount.
- **Catalogues.** Core's `et` and `ru` carry "Edit %{name}" and "Untitled" with translations; the
  module's `.pot`/`.po` dropped exactly those two msgids, nothing in `lib/` references them any more,
  the `.pot` reference lines match the current file, and `gettext_catalogues_test.exs` iterates the
  `.pot`, so the removal is consistent.
- **CHANGELOG against tag 0.3.0.** The claims hold: the tab read only "Edit"
  (`page_title: gettext("Edit")`), the bar ended "<service> / Edit" (name crumb + title), and
  `save(:edit)` assigned only `service` + `form`, so a rename left the old header until a reload.
- **Tests.** The header trail, rename-after-save, trimming and sync-rename tests assert
  `page_title`/`page_heading`/`heading` and pass unchanged against the new code; the version
  behaviour test passes against the bumped `mix.exs`.
- **Scope of the Jason switch.** `bf58067` changed one line of `config/test.exs`; nothing
  host-visible, so its absence from the CHANGELOG is right. The `jason` dep removal in `1e5b6c6`
  only stops this module force-pulling an optional core dep.

## Findings

### NITPICK: an AGENTS.md line over the wrap column — FIXED
The rewritten `app_layout` sentence ran to ~103 columns against the file's ~80-column wrap.
Rewrapped, no content change, in `b9a5c9b`.

### NITPICK: the et "Untitled" fallback changes word — on record, not fixed
The module's et catalogue read "Nimetu"; core's reads "Pealkirjata". A blank name is refused by the
changeset (`validate_required [:name]`), so the fallback is reachable only for legacy rows, and
core's catalogue is the source of truth now. `ru` is identical in both ("Без названия"), as is
"Edit %{name}" in both languages.

### Agreed with the first review's deferred items
- `Notifier.log_failure/3` logging a customer's full address predates this release; it stays out of
  0.3.1.
- The two non-PR reviews under `pull_requests/2026/` predate the filing rule; leaving them in place.

## Version

0.3.1 is a patch: no schema, API or feature change; the floor raise to core 3.14.1 is the one action
a host must take (0.1.6 set the precedent of raising the floor in a patch release). The fix landed as
`b9a5c9b`; the bump and CHANGELOG entry land as the release commit "Bump version to 0.3.1". Publishing
to Hex and tagging are left to the maintainer.
