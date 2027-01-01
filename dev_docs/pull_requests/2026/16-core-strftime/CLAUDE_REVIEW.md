# Review of PR #16

**Use core's strftime with the short in-date month names**

**Closed without merging (2027-01-01).** This module does not take its formatting from core #1173: money is written by
`beamlab_countries` (`107ce5d`), and the short month names stay in this module's catalogue, where they already read right in
ru and et. `beamlab_countries` 2.2.1 writes numeric dates only; if it gains dates with a month name, `Format.strftime/2` can
move there. The rest of this file is the review as written while the PR was open.

**Author:** @mdon · **Reviewer:** Claude · **Date:** 2027-01-01 · **State at review:** open, head `b6781dd`, reviewed
merged with `main` (`d7dd89c`) · **Scope:** the whole diff, every caller of `Format.strftime/2`, and core's
`Utils.Date` in 3.15.0 and with core PR #1173.
The one fix, to AGENTS.md, described the PR's code and was dropped with it.

## Verdict

The change is right, but **do not merge it yet**. It needs core PR #1173, which is still open; the latest core release is
3.15.0. Merge once a core release carries it, with the floor raised in the same change (below).

With #1173 every caller gives the right form: all of them write `%b` after `%d`. The page and mail locale is set on core's
backend as well as this module's (`Auth.put_gettext_locale/2`, `RecipientLocale`), so dates follow the text around them.

## Blocking the merge

**On core 3.15.0 almost every Russian and Estonian date gets worse.** Not fixed, as it needs the core release. The
description names "03 Май", but core 3.15.0 writes a standalone, capitalised name for every month:

| | `main` now | PR on core 3.15.0 | PR on core with #1173 |
|---|---|---|---|
| ru, 3 June | 03 июн 2026 | 03 Июнь 2026 | 03 июн. 2026 |
| ru, 3 March | 03 мар 2026 | 03 Март 2026 | 03 мар. 2026 |
| ru, 3 May | 03 мая 2026 | 03 Май 2026 | 03 мая 2026 |
| et, 3 March | 03 märts 2026 | 03 Märts 2026 | 03 märts 2026 |

This reaches booking pages, the admin lists and every booking mail. Merging after the core release, as the description asks,
is not enough by itself: the pin `>= 3.15.0` would still let a host stay on 3.15.0 and get the middle column, with no
error. When core is released:

1. Raise the floor in `mix.exs` to that release, keeping `< 4.0.0`, and refresh `mix.lock`.
2. Move the bounds in `core_pin_conformance_test.exs` (`@must_admit`, `@must_reject`, the texts) and the "Depends on"
   line in AGENTS.md.
3. Remove the `:needs_unreleased_core` tag and its exclusion in `test_helper.exs`. The tagged test is the only one that
   checks a translated `%b`; left in place, the tag keeps it out of every run while the result stays green.
4. Run `mix precommit` and `mix test` on the Hex pin.

## IMPROVEMENT - MEDIUM

**AGENTS.md said the opposite of the PR's code.** Fixed on the review branch, not on `main`, where the text is right. It
still said the short months stay in this module because core has no in-date form.

## NITPICK

- **Not fixed, wording only:** the description says Russian only gains dots. Three abbreviations also change: "фев" →
  "февр.", "сен" → "сент.", "ноя" → "нояб.".
- **Not fixed, accepted:** in a language core has and this module does not (de, fr, …), short months are now translated
  while the text around them stays English. Full month names already behave this way.

## Checks

- Core 3.15.0 from Hex: 466 tests, 0 failures, 1 excluded (the tagged test). Run on 3.15.0, that test fails with
  "03 Май 2026".
- Core with #1173 merged (a local merge, `aba606b4d`), tagged test included: 467 tests, 0 failures.
- `mix gettext.extract --check-up-to-date`: up to date. `mix precommit` on the Hex pin: passes.
