# Review of PR #14

**Read the migration version through core's ModuleChain**

**Superseded:** the PR was closed and folded into #15, where its fixes were carried over as `7ec09dc`. Core 3.15.0 has since been
released with `ModuleChain`, so what blocked the merge is gone.

**Author:** @mdon · **Reviewer:** Claude · **Date:** 2026-12-31 · **State at review:** open, head `0afb9f0`, on top of
`main` (`827c437`) · **Scope:** the whole diff, with core's `ModuleChain` (core `main`, `bac482e70`) and its callers.
Fixes: `fa705ed`, on `review/pr-14`.

## Verdict

The change is right, but **do not merge it yet**: no released core has `ModuleChain`. Core PR #1162 was merged on
2026-12-30, after the latest release, 3.14.1 (2026-12-27). Merge once a core release carries it, with the floor raised in
the same change (below).

The new reader gives the same version as the old one for a missing table, an unmarked table and every marker the chain
writes. Core handles the raise: `Migrations.Modules` reports the module as unreadable and plans no migration, and
`Repair` treats its version as unknown. The marker format and the statements `up/1` runs are unchanged, so
`expected_schema.ex` does not need regenerating.

## Blocking the merge

**On Hex core 3.14.1 the chain does not run at all.** Not fixed, as it needs the core release. `up/1`, `down/1` and the
version reader call a module that does not exist there, and the pin `>= 3.14.1` admits that core. A host on it would get
`UndefinedFunctionError` from the migration. The suite does not start either: `test_helper.exs` stops in `Schema.up/1`.
When core is released:

1. Raise the floor in `mix.exs` to that release, keeping `< 4.0.0`, and refresh `mix.lock`.
2. Move the bounds in `core_pin_conformance_test.exs` (`@must_admit`, `@must_reject`, the texts) and the
   "Depends on" line in AGENTS.md.
3. Run `mix precommit` and `mix test` on the Hex pin.

## IMPROVEMENT - MEDIUM

**The version tests were excluded by default, and would have stayed so.** Fixed. `:needs_unreleased_core` is meant to let
the default run pass on the Hex pin. Here nothing runs on that pin (above), so the tag protected nothing. After the floor
moved it would have kept the ten new tests out of every run, with a green result. The tag and its exclusion are gone.

**What the PR is for had no test.** Fixed. Nothing checked that a failed read raises. Two tests now read through a repo
that returns an error and one that exits; on the old reader both fail, because it answers 0. A marker of
`bookings_schema:0`, the PR's stated difference, is in the table too.

**`down/1` with a map dropped every table whatever version it was given.** Fixed; older than the PR. The doc says a map is
accepted, but `:version` was read only from a keyword list, so `down(%{prefix: "public", version: 2})` rolled back to 0.
Core passes a keyword list, so no core task reaches it. A test covers it and fails on the old code.

## NITPICK

- **Fixed:** AGENTS.md still said a dead pool reads as 0, and described the old prefix rule.
- **Fixed:** `schema_name/1` lower-cased the prefix for a case `ModuleChain.prefix!/1` now refuses.
- **Not fixed:** the PR description says the chain also uses `ModuleChain.migrated_version/3`. It does not, and needs no
  in-migration reader.
- **Not fixed:** the three `COMMENT ON TABLE` statements could use `ModuleChain.version_comment/3`. They share
  `@marker_prefix` with the reader, so they cannot drift from it.

## Checks

Against core `main` through `PHOENIX_KIT_PATH`, on a database of its own: 463 tests, 0 failures, none excluded;
`compile --warnings-as-errors`, `format --check-formatted`, `credo --strict` and dialyzer on `lib/` all pass.
Against Hex core 3.14.1: the suite does not start, as described above.
