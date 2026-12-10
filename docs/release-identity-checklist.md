# Release Identity Checklist (M5)

Status: **proposal** (M5-A, 2026-12-10). Tracks the brand-dependent items needed before the public v1.0 release. Nothing here is started. Spec: [brand-identity.md](brand-identity.md); sequencing: [rename-plan.md](rename-plan.md).

| # | Item | Requirement | Depends on | Target | Status |
|---|---|---|---|---|---|
| 1 | Trademark / name check | Basic conflict screening only (USPTO, EUIPO, TÜRKPATENT, App Store, Homebrew, GitHub, npm); no registration, no formal clearance claim, no ® / ™ (D-117); not a development blocker | Q-038 | Before public release | Open |
| 2 | App icon | macOS 26 layered icon (Icon Composer), Light/Dark/tinted, legible at 16 px, per brand spec §5.2 / §6 | Concept selection | M5 | Done (`assets/brand/app-icon/AppIcon.icon`, D-118 approved) |
| 3 | Menu bar icon | Monochrome template glyph derived from the symbol (§6); Normal shows the glyph, other states keep their state symbols | Item 2 | M5 | Done (D-118 approved); state indicators refined in M5-B |
| 3a | Brand asset kit | Symbol, wordmark, lockups, favicon, social, widget reference; reproducible generator | Item 2 | M5 | Done (`assets/brand/`, D-118 approved) |
| 4a | Marketing raster typography | Raster text in social/launch images uses the macOS system font; replace with an OFL font (for example Inter, download needs approval) or outlined text before public use | Item 3a | Before public release | Open |
| 4 | Brand accent | Midnight Teal direction (D-116); final Light/Dark values contrast-checked; `AccentColor` asset | Item 2 | M5 | Open (direction set) |
| 5 | App display identity | `Loadvian.app`, display name, About window credits "Loadvian by Onemsoft Labs" | Rename R1 | M5 | Name done (D-115); About credits open |
| 6 | Technical identifiers | Bundle id, CLI/daemon names, MCP server name, paths | Rename R2 | M5 | Done (D-115), pending acceptance |
| 7 | README branding | Title, tagline, short description, icon, install (Homebrew/DMG), EN + TR (D-045); claims match `capability-inventory.md` | Items 2, 5, 6 | Phase 10 | Open |
| 8 | Website branding | `loadvian.com` (M5-D, D-114: Astro/TS/Tailwind on Netlify, repo `loadvian-web`, see `release-plan.md`): hero (tagline + description), screenshots, download links, privacy statement (no telemetry), EN + TR | Items 2, 7, 9 | Phase 10 | Open |
| 9 | Screenshots | Light and Dark; demo namespace with "Demo data" label visible or real data without personal paths/names; menu bar panel; EN and TR sets | Item 5 | Phase 10 | Open |
| 10 | GitHub social preview | 1280×640 image: icon, wordmark, tagline; repository description = short description; topics | Items 2, repo rename | Phase 10 | Open |
| 11 | Repository rename | `onemsoft/simulator-resource-manager` → `onemsoft/loadvian`, PO action, together with visibility change | PO approval | Phase 10 | Open |
| 12 | Release notes naming | Title `Loadvian <version>`; tag `v<version>`; first public notes mention "formerly Simulator Resource Manager (private Beta)" once | Item 6 | Phase 10 | Open |
| 13 | Homebrew naming | Cask `loadvian` (app), formula `loadvian` (CLI + `loadviand`); check name availability in homebrew-core / homebrew-cask; start in `onemsoft/tap` if needed | Items 6, 15 | Phase 10 | Open |
| 14 | DMG naming | Distributed via GitHub Releases (D-114); `Loadvian-<version>.dmg` (add `-arm64` only if an Intel build ever exists); volume name "Loadvian"; background with icon | Items 2, 15 | Phase 10 | Done (M5-C, D-127): `Loadvian-1.0.0.dmg` built and notarized locally; GitHub Releases upload not done (publishing gated) |
| 15 | Signing & notarization | Developer ID team (Onemsoft), hardened runtime, notarized DMG; signed identity for notifications/status item | Q-012, S-1602, S-1802 | Phase 10 | Done (M5-C, D-127): Developer ID team V8UM4MK8DB, Hardened Runtime, notarization Accepted, stapled, Gatekeeper accepted |
| 16 | License & copyright | Add MIT `LICENSE` ("Copyright (c) 2026 Onemsoft Labs", legal holder name to confirm, Q-041); no per-file headers exist today, so none to update; About window and README show the same line | Q-041 | Phase 10 | Open |
| 16a | Third-party license compliance | Confirm the dependency-free state (D-024) or list every bundled third-party component with its license and notice; website and fonts included (D-117) | – | Before public release | Open |
| 17 | Version string | `SRMIdentity.version` → `1.0.0` scheme, `CFBundleShortVersionString`/`CFBundleVersion` aligned | Item 6 | Phase 10 | Done (M5-C, D-123): `1.0.0` |
| 18 | Agent integration docs | `--print-config` output, `docs/agent-integration.md` and MCP examples use `loadvian`; Codex/Cursor marked unverified until verified | Item 6 | M5 | Done (D-115) |
