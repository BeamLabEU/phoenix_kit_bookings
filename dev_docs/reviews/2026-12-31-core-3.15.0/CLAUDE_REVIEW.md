# The merged code against core 3.15.0

**Not a PR.** The recently merged work (PRs #12 and #13, up to `827c437`) checked against core 3.15.0, with the core
floor moved to `>= 3.15.0 and < 4.0.0` (`6c8c66c`). **Reviewer:** Claude · **Date:** 2026-12-31 · **Scope:** the core
APIs this module calls that changed between 3.14.1 and 3.15.0 (`Mailer`, `Module`, `RateLimiter`, `nav_tabs`, the Oban
schema rules), not a second full review of those PRs. PR #15 has its own review.

## Verdict

The module runs on 3.15.0 unchanged: the 449 tests that were there pass, with no compile warning. One rule core now
holds its own code to was broken here.

## BUG - MEDIUM

**On an older Oban schema the calendar feeds stopped syncing.** Fixed in `1f782bf`. `ICalSyncWorker` is unique without naming
its states, so it used Oban's defaults, which include `:suspended`. An Oban schema older than version 14 does not have
that state and refuses the insert, for the hourly cron job and "Sync now" alike. A host gets there by updating the Oban
library without its migration, which core's pin allows. Core 3.15.0 writes the states out in every unique worker for this
reason. The worker now does too, and `oban_unique_states_test.exs` checks every worker of the module.
`ReminderWorker` already named its states.

## Notes

- `bcrypt_elixir` 4.0 came with the lock refresh and no longer needs `comeonin`, so that entry left `mix.lock`.
- Core's short month names still have no in-date form, so `Format.strftime/2` keeps its own (ru "03 мая").
