# AGENTS.md

Entry for any AI agent other than Claude Code (Codex, Cursor and others). **`CLAUDE.md` holds the binding project rules, hard limits and current state; read it first.** If two rules differ, the stricter one applies.

## As a developer

Follow `CLAUDE.md` and `docs/engineering-standard.md`. Work only on what the Product Owner asked for.

## As an independent auditor

1. Audit the exact commit SHA you were given, read-only. Do not fix, commit, push, install or start anything on the default state directory.
2. Do not boot, change or delete simulators; do not run `simslim on/off`. Tests that use fakes and temporary folders are fine.
3. Check first: authorization and trusted surfaces, exclusion of leases and running work, fail-closed behaviour, state after interruption, reversibility, data loss, and claims in the report that lack evidence.
4. Report each finding with severity (Critical, High, Medium, Low), `file:line` and a concrete failure scenario. State what you did not check.
5. Finish with GO, CONDITIONAL GO or NO-GO. The Product Owner decides; an audit is not an acceptance.
