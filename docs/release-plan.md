# M5 Release Plan

Status: **documentation only.** This file collects Product Owner release decisions for M5. Nothing here is started; each work package needs its own GO. Work packages other than M5-A, M5-C (items recorded) and M5-D are not defined yet.

## M5-C — Installation & Upgrade Hardening (completed with documented limitations, D-127)

Recorded by the Product Owner at the M5-A rename acceptance (2026-12-10, D-115). Scope to be detailed at M5-C GO:

| # | Item | Origin |
|---|---|---|
| C-1 | Fresh installation directory creation: `loadviand run` started outside the app refuses when `~/Library/Application Support/Loadvian` does not exist (only the app launcher creates it) | M5-A verification |
| C-2 | Prevent simultaneous legacy and new production authorities in both directions (today only `loadviand` refuses to start beside a running legacy `srmd`; an old `srmd` started later is not blocked) | D-115 residual |
| C-3 | Notification permission and delivery verification under the new bundle identity `com.onemsoft.labs.loadvian` (with S-1801, S-1802) | D-115 |
| C-4 | Removal of obsolete build artifacts (`build/Simulator Resource Manager.app`, `.build/*/srm`, `.build/*/srmd`) only through an explicitly authorized release workflow; legacy authority data stays a user decision | D-115 |

M5-C status: C-1 **fixed** (D-121). C-2 **mitigated** with a one-sided activation gate (D-121); a later legacy `srmd` is not blocked. C-3: status reads "not requested" under the new bundle id; the permission prompt and delivery need the user (and a Developer ID signature, S-1802). C-4: artifacts are listed; deleting them needs Product Owner approval. Report: `docs/phases/m5-c-report.md`.

## M5-D — Website & Distribution Infrastructure

Status: **COMPLETED 2026-12-10 (D-131).** Loadvian v1.0.0 publicly released: https://loadvian.com/, https://github.com/onemsoft/loadvian/releases/tag/v1.0.0, Homebrew `onemsoft/tap/loadvian`. Evidence in `docs/phases/v1.0.0-release-closure-report.md`.

### Decision

| Area | Decision |
|---|---|
| Domain | `loadvian.com` (acquired) |
| Hosting | Netlify, existing Personal subscription |
| Stack | Astro + TypeScript + Tailwind CSS |
| Architecture | Static-first; no mandatory backend, database, authentication or tracking |
| Languages | English primary, Turkish secondary (consistent with D-045) |
| Repository | Separate repository `loadvian-web` (not part of this product repository) |
| Deployment | GitHub → Netlify |
| Downloads | Signed/notarized DMG files distributed through **GitHub Releases** of the product repository; the website links to them and does not host binaries |
| Quality bar | Premium, responsive, SEO-friendly; follows [brand-identity.md](brand-identity.md) |

### Required content

Documentation, features, downloads, roadmap, changelog, benchmarks and privacy information.

Constraints carried over from the product (proposal until M5-D GO):

- Claims match `docs/capability-inventory.md`; unverified items (Codex/Cursor, benchmarks not yet run) are shown as such. The benchmarks page publishes only measured results from Phase 09.
- The privacy page states what the product does (local-only, no telemetry, no account) and that the website itself uses no tracking.
- Changelog and roadmap are derived from GitHub Releases and `docs/roadmap.md`; no internal decision-log detail is required on the site.
- No ® / ™ or "legally final" brand claims until Q-038 is resolved.

### Dependencies

Final app icon and accent (release-identity-checklist items 2–4), rename R1/R2 for command and app names, signing and notarization (Q-012, S-1602) before any download link goes live, repository visibility change (Phase 10, PO action).

## M7-D — v1.1 release acceptance items (recorded by PO, 2026-12-11, M7-B.1)

Mandatory before any v1.1 release; not implemented yet:

1. **Schema v3→v4 migration.** Verify the one-transaction migration of a real-shape v1.0 store copy (isolated namespace, never the installed production store) and that every stored cleanup row becomes `uncertain` on open (D-150).
2. **Mixed-version upgrade.** v1.0 app/CLI/MCP clients against a v1.1 daemon and the reverse order during upgrade; v5-only errors arrive as retryable `server_busy` (D-155); version negotiation unchanged.
3. **Safe downgrade and recovery policy.** Decide and document what happens when a v1.0 daemon meets a v4 store (today: `unsupported_schema` → recovery, Q-050); no data loss, no automatic deletion, explicit user-facing guidance.

Production cleanup execution stays disabled and irreversible simulator deletion stays deferred (D-154, Q-051, Q-052) unless a separate PO decision says otherwise.
