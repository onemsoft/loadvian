# Engineering Standard (Loadvian)

The model-independent Onemsoft AI Engineering Standard, adapted to Loadvian (D-215). It describes how work is done; the binding limits are in [CLAUDE.md](../CLAUDE.md).

## 1. Principles

| Principle | In this repository |
|---|---|
| One source of rules | `CLAUDE.md`. `AGENTS.md` only adds the auditor role. Current state is overwritten, history stays in the decision log and phase reports |
| Whole milestones | One plan, one implementation, one report. No intermediate approvals for reversible decisions |
| Decision authority | Engineering: the agent. Scope, acceptance, release, production, data loss: the Product Owner |
| Risk-based verification | The table in `CLAUDE.md`. A passing run is not repeated without a change |
| Independent review | Codex audits an exact commit SHA; findings are checked against evidence and never closed without a reason |
| Honest results | Skipped, simulated and physical checks are named as such |

HayırMatik rules about content, licensing, PostgreSQL and iOS delivery do not apply here and were not copied.

## 2. Push guard

The repository is public, so a push publishes. `scripts/guardrails/pre_push.py` lets a push pass only if every ref is the commit the Product Owner accepted (`git config loadvian.acceptedCommit`) or its ancestor, remote history is not deleted or rewritten, and no commit to be published holds a secret, signing material, `private/` content, a database outside test fixtures or a build product. It checks every new commit, not only the last, never prints a matched value and blocks when it cannot finish.

The hook reads the guard from the accepted commit, so an unaccepted change cannot relax it. What the remote already has is taken only from the object names git just read from it; a new ref is scanned over its whole history (about 5 s), and a shallow clone is refused.

| Step | Who | Command |
|---|---|---|
| Accept a commit (installs or updates the hook) | Product Owner | `scripts/guardrails/install.sh <full SHA>` |
| Test the guard | Developer | `scripts/guardrails/selftest.sh` |

Limits: this is a local safety net against mistakes, not a security boundary. `git push --no-verify`, another clone or a process with the user's rights can bypass it. It does not replace the explicit push approval, and server-side branch protection on GitHub remains the PO's setting.

## 3. Production protections already in the code

Not repeated in the guard: cleanup execution follows one closed release gate (D-290), tests use isolated namespaces, and the store refuses unknown schemas and keeps a backup before migration.
