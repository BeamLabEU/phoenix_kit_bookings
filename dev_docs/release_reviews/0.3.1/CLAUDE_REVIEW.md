# Release review: 0.3.1

**Reviewer:** Claude · **Date:** 2026-12-28 · **Scope:** `0.3.0..1e5b6c6` (10 commits: PR #11 and its
follow-up, four dependency refreshes with two floor raises, the `JSON` test config, AGENTS.md), plus the
fixes below

## Verdict

No BUG found. The library diff is one file, `ServiceFormLive`. One improvement and a set of stale notes
were fixed. The fixes and the 0.3.1 bump were left uncommitted for a second review, so no commits are
named here.

## What was checked

- **The floor, 3.14.1.** `mix.exs`, README, AGENTS.md and `core_pin_conformance_test.exs` agree. The lock
  resolves to the same version, so the suite runs on the floor itself.
- **Core's CHANGELOG, 3.13.0 to 3.14.1,** against what this module calls. `Mailer.deliver_email` still
  answers `{:ok, _}` or `{:error, _}`, which `Notifier` handles. The move from Jason to `JSON` touches
  nothing in `lib/`, which never named Jason.
- **Header lifetime.** Core clears `page_heading` on every `handle_params` after the first.
  `ServiceFormLive` has no `handle_params/3` and is never patched, so the heading set in `mount/3` stays.
- **Dependencies.** No retired or vulnerable package, nothing outdated.

## Findings

### IMPROVEMENT - MEDIUM: the edit page hand-copied a helper the floor now guarantees
`ServiceFormLive` carried its own `display_name/1` and its own "Edit %{name}" and "Untitled" strings
because no released core had `PageHeading`. Core 3.14.1 has it, and AGENTS.md said to switch then.
**Fixed:** `assign_service/2` calls `PageHeading.assign_edit/3`, and mount goes through it too, so there is
one writer of `@service`. The two msgids left the module's catalogues; core's have both in `et` and `ru`.
The existing rename, sync and trimming tests cover it unchanged.

### NITPICK: AGENTS.md described an older module
**Fixed:** "no catalogue yet" (there are two), "all six tables" (ten), "all eight LiveViews" (thirteen),
V3 "once released" (0.3.0 shipped it), the V3 test wrapper missing from the schema build, three public
pages missing from the `app_layout` list, and the advice about cores without `page_heading`.

### NITPICK: `Notifier` logs a customer's full address when a mail fails
`log_failure/3` writes `to` as it is; core masks addresses in its own delivery log. It predates 0.3.0.
**Not fixed**, as it is outside this release's changes.

### NITPICK: two reviews are filed against the new rule
`core-3.4-general-review` and `since-0.2.0-general-review` sit in `pull_requests/2026/` but are not PRs.
**Not moved**; they predate the rule.

## Version

0.3.1: no new feature, schema or API change. The floor raise is the one thing a host has to act on, and
0.1.6 set the precedent of raising it in a patch release.
