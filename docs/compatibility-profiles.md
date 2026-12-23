# Compatibility Profiles

Status: Phase 02. Source of truth: `Sources/ProviderKit/CompatibilityProfiles.swift` (also printed by `srm providers simslim status --json`). Evidence: SimSlim v0.16.0 source (`profiles.go`, `features.go`, `slim.go`) and README, reviewed 2026-12-09. **Nothing has been verified on a device yet** (no SimSlim install, no booted device, no live benchmark authorized).

M9 note: the profiles a user can apply are `balanced` and `maximum` (`docs/simslim-integration.md` §10.3). The matrix below remains the evidence for what the disabled groups affect.

## 1. Profiles

| Profile | Purpose | Provider changes |
|---|---|---|
| **Standard / Full-fidelity QA** (`standard`) | QA, release checks, anything that needs the capabilities marked affected below | None: stock simulator |
| **Lightweight Development** (`lightweight_development`) | Day-to-day UI and logic work where RAM is the constraint | SimSlim default slimming (all categories disabled), optionally with `--except <categories>` to keep what a project needs |

A project that needs an affected capability either uses Standard, or Lightweight with the listed `keep` categories (which costs part of the savings; upstream per-category estimates are iOS 26.5 clean-boot medians and **not additive**).

## 2. Status vocabulary

| Status | Meaning |
|---|---|
| `verified_compatible` | Verified on a booted simulator by srm. **No entries yet.** |
| `verified_affected` | Upstream source explicitly disables a daemon backing the capability (cited). |
| `likely_compatible` | No backing daemon is in SimSlim's allowlist. SimSlim only disables allowlisted launchd labels, so the capability should keep working, but this is an inference, not a test. |
| `unknown` | No evidence either way. |
| `runtime_dependent` | Depends on the simulator runtime version. |

"Not mentioned upstream" is never treated as compatible: every `likely_compatible` row rests on the allowlist-only design, which is verifiable in source.

## 3. Lightweight Development matrix (SimSlim v0.16.0)

| Capability | Status | Daemons cited | Keep categories | Evidence |
|---|---|---|---|---|
| SwiftUI | `likely_compatible` | — | — | (allowlist-only) Upstream keeps core workflow daemons running. |
| UIKit | `likely_compatible` | — | — | (allowlist-only) Upstream keeps core workflow daemons running. |
| SpriteKit | `likely_compatible` | — | — | Renders in-process. (allowlist-only) |
| StoreKit / in-app purchase | `verified_affected` | com.apple.storekitd | store | storekitd is in the store category; listed upstream under what you lose. |
| Push notifications (remote) | `verified_affected` | com.apple.apsd | store | apsd is in the store category in v0.16.0; upstream feature check 'push'. |
| Local notifications | `likely_compatible` | — | — | (allowlist-only) |
| CloudKit / iCloud sync | `verified_affected` | com.apple.cloudd | icloud | cloudd is in the icloud category; upstream feature check 'icloud'. |
| Core Location | `likely_compatible` | — | — | (allowlist-only) Simulated locations are set by simctl/Xcode. |
| MapKit (map display) | `likely_compatible` | — | — | (allowlist-only) Maps background sync (mapssyncd) is disabled. |
| Widgets (WidgetKit) | `verified_affected` | com.apple.chronod | widgets | chronod is in the widgets category; upstream: widgets stop updating. |
| Live Activities | `verified_affected` | com.apple.liveactivitiesd | widgets | liveactivitiesd is in the widgets category. |
| Background tasks (BGTaskScheduler) | `unknown` | — | — | Scheduling daemons are not in the allowlist, but delivery depends on other services; no evidence either way. |
| Accessibility APIs / VoiceOver | `likely_compatible` | — | — | (allowlist-only) |
| Accessibility asset downloads | `verified_affected` | com.apple.accessibility.axassetsd | — | axassetsd is disabled; upstream lists accessibility asset downloads under what you lose. |
| Photos library and pickers | `verified_affected` | com.apple.assetsd, com.apple.photoanalysisd | photos | assetsd is in the photos category; upstream lists Photos/Contacts/Calendar pickers under what you lose. |
| Audio/video playback | `likely_compatible` | — | — | (allowlist-only) |
| WebKit page rendering | `likely_compatible` | — | — | (allowlist-only) |
| Web Push, Safe Browsing, Safari sync | `verified_affected` | com.apple.webkit.webpushd, com.apple.Safari.SafeBrowsing.Service | web | Listed in the web category. |
| Universal links / associated domains | `verified_affected` | com.apple.swcd | web | swcd is in the web category; upstream feature check 'universal-links'. |
| Networking (URLSession) | `likely_compatible` | — | — | (allowlist-only) |
| Slimming persistence across simulator reboot | `runtime_dependent` | — | — | Persistent on iOS/tvOS 18.5+, watchOS 11.5+, visionOS 2.5+; older runtimes are session-only (--no-reboot). |

(allowlist-only) = "SimSlim disables allowlisted labels only; no backing daemon is in the v0.16.0 allowlist. Not tested on a device."

## 4. Verification plan (needs authorization)

For each `likely_compatible` / `unknown` row: on an **approved disposable** simulator, run `simslim doctor <udid> --requires <features>` plus an app-level smoke test (neutral sample app, D-023) in both profiles, then promote rows to `verified_compatible` / `verified_affected`. This is part of the live benchmark package (`benchmark-plan.md` §8) and is not authorized in Phase 02.
