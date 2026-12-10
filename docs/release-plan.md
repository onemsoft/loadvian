# M5 Release Plan

Status: **documentation only.** This file collects Product Owner release decisions for M5. Nothing here is started; each work package needs its own GO. Work packages other than M5-A and M5-D are not defined yet.

## M5-D — Website & Distribution Infrastructure

Status: **decision recorded, not started** (D-114, Product Owner, 2026-12-10). No website implementation, repository creation or deployment until M5-D is authorized. Does not interrupt M5-A.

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
