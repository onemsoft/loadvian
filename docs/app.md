# Native macOS App (Beta: Phase 06 Alpha + Phase 08 menu bar and notifications)

Status: Alpha accepted (D-090). M5-B Premium Product Polish approved (D-119): Overview condition summary, brand tint and sidebar identity, corrected product copy. M4-C / Phase 08 (menu bar extra, local notifications, integration status) APPROVED WITH EXPLICIT LIMITATIONS; M4 Beta accepted (D-109). Decisions: D-085–D-089, D-105–D-109.

Look, navigation and components (M13): `design-system.md`.

The app is a read-only observer of the host plus a client of `loadviand`. It never mutates simulators, never deletes files and never executes builds. Production-namespace mutations stay disabled.

## Build and launch

Requirements: Apple silicon, macOS 26+, Xcode with the Swift 6 toolchain. No extra dependencies.

```sh
scripts/build-app.sh            # release build (-j 2), assembles build/Loadvian.app
scripts/build-app.sh debug      # debug build
open "build/Loadvian.app"
```

The bundle contains `Contents/MacOS/SRMApp`, the daemon as `Contents/Helpers/loadviand` and the compiled String Catalog. It is ad-hoc signed for local use only (Developer ID signing and notarization: M5, S-1602). `build/` is git-ignored.

For development without a bundle: `swift run SRMApp` (the app then looks for `loadviand` next to its own executable in `.build/<config>/`; build it with `swift build -j 2 --product loadviand`).

## Daemon

- The app works without a daemon: host metrics, simulators and storage are observed locally and read-only.
- **Start Daemon** (Overview, Workloads, Settings or the toolbar menu) launches `loadviand run` as a foreground child process, only on that explicit action. No LaunchAgent, no root, no shell. The app probes the socket first; `loadviand`'s instance lock refuses a second authoritative daemon.
- On a fresh host `loadviand run` (from the app or a terminal) creates `~/Library/Application Support/Loadvian` and `authority/` (0700, owner-checked) itself (D-121).
- Settings → Startup (D-122): "Open Loadvian at login" (`SMAppService`, Login Items) and "Start the background service when Loadvian opens"; both off by default.
- The daemon log is `$TMPDIR/loadvian-app/loadviand.log` (Settings → Show Daemon Log).
- Quitting the app stops only a daemon the app started (SIGTERM, graceful drain; preference "Stop the daemon this app started when quitting", default on). A daemon started elsewhere (for example `loadviand run` in a terminal) keeps running.
- Disconnects are retried with bounded backoff (1, 2, 4, 8, 16, 30 s). The last values stay visible with a "Stale" label; nothing is shown as live after its freshness window.

## Demo mode

Settings → Demo mode starts a separate `--test-namespace` daemon in `$TMPDIR/loadvian-demo` with three `synthetic-demo-*` devices and a signals fixture (Normal / Warning / Critical). Every demo value carries a "Demo data" label and a banner is shown. **Run Scenario** (Workloads) opens a session, leases a synthetic device and submits fixture workloads through the real policy engine and coordinator; workloads are started and completed as lifecycle steps only, nothing is executed. Leaving demo mode or quitting stops the demo daemon.

## Data sources and cadence

| Data | Source | Cadence |
|---|---|---|
| Memory, pressure, CPU, swap | `HostCollector` (sysctl/Mach, no subprocess) | Settings interval (1–10 s) while visible, ≥ 15 s when hidden |
| Disk capacity | Volume resource values | 30 s |
| Process attribution | `HostIntelKit` | Only while the Resources page is visible; slower at WARN pressure |
| Simulators | `xcrun simctl list -j` (read-only) | On open, then at most once a minute while Overview/Simulators is visible |
| Storage | Lightweight summary (no recursive traversal) | On demand; once when the Simulators page first opens (runtime image sizes) |
| Per-device storage (M7-A, D-135) | One bounded scan of `~/Library/Developer/CoreSimulator/Devices` | Only when the user presses Measure; cached and persisted, never refreshed automatically |
| Pool, sessions, leases, policy, workloads, production, approvals | `loadviand` (protocol v4, v2/v3 fallback) | Settings interval while visible, ≥ 30 s otherwise |

"Visible" means the main window is on screen **or** the menu bar panel is open. The menu bar, the main window, Settings and notifications read one shared `AppModel` (one host sampler, one daemon poller); the menu bar adds no collector and no timer.

History is a 300-point in-memory ring buffer; nothing is written to disk.

## Menu bar (M4-C, D-106)

- `MenuBarExtra` (window style), on by default (Settings → Menu bar). The status item shows the Loadvian template glyph with a shape badge for **normal (none) / warning (triangle) / critical (filled circle with "!") / unavailable (dimmed glyph, hollow ring)** (M5-B, D-119; SF Symbols only as a fallback) and, optionally, RAM in use, CPU or memory pressure next to it. The level is derived from a fresh host reading only (`MenuBarStatus`, policy thresholds); a stale or missing reading is *unavailable*, never a remembered state. The daemon is optional, so its connection is shown in the panel, not in the icon.
- The panel shows memory pressure, RAM, CPU (+ load), swap occupancy and in/out rates, available disk, daemon connection, resource policy, active and waiting workloads, active leases, pending approvals and quarantined simulators. Without a successful daemon poll the coordination counts are hidden (never shown as zero).
- The panel is read-only: it only navigates and offers Refresh and Quit. Since M13 it opens with the same condition as the Overview and the memory layers. No approve, start, stop, boot or cleanup shortcut exists there.
- Lifecycle: with the menu bar on, closing the main window keeps the app running in the menu bar and removes the Dock icon (accessory policy); opening a screen from the panel or a notification brings the window and Dock icon back. Quit is explicit (panel Quit, ⌘Q). Without the menu bar the app quits with its last window as in the Alpha. Quitting keeps the existing daemon rules: an app-started demo daemon is always stopped, an app-started standard daemon only per preference, an independently started daemon never. No LaunchAgent, no launch at login.

## Notifications (M4-C, D-107)

- Local `UNUserNotificationCenter` notifications only: no remote registration, no telemetry. Off by default; turning them on in Settings requests permission (alert + sound). Requires the bundled app (a `swift run` process has no bundle identity; Settings then says "unavailable").
- Categories (each switchable): critical memory pressure, prolonged waiting (default 5 min), admission after waiting, build/test completion, build/test failure (incl. expiry), simulator quarantine, pending approval, daemon connection loss (after 20 s, only if it was connected; a user-initiated stop or target switch is not a loss).
- `NotificationEngine` (pure, `SRMAppCore`) emits transitions only: the first coordination observation is a baseline, unchanged conditions never repeat, stale/unknown values are neither changes nor recoveries, each category + subject has a configurable cooldown (5–60 min, default 15), and more than three events of one category in one observation collapse into one summary.
- Content: localized title/body with the workload category, an 8-character id prefix, a simulator name or an approval operation; no project paths, labels, PIDs or credentials. Opening a notification only navigates to the matching screen. Demo-namespace notifications are prefixed "Demo ·". Settings has a labeled synthetic test notification.

## Integrations (S-1704, D-108)

Read-only status page: CLI and MCP capabilities (the tool list comes from the MCP server's own table, `MCPCapabilities`), active daemon sessions by declared kind (self-reported, not authenticated; read-only MCP use opens no session), recorded client compatibility with version, date and verified capabilities (D-271), production activation, and `loadvian mcp --print-config <client>` commands to copy. The app never reads or edits any agent configuration file.

## Service states and menu bar (M12, D-272)

| State | Shown | Start offered |
|---|---|---|
| Not running | What works without the service | Yes |
| Incompatible | Both protocol versions and what to do | No, the running one would refuse a second |
| Unreachable | The reason and the next attempt; counts are not known | No |
| Connected, a value missing | "—", never 0 | – |

The menu bar panel shows the first recommendation and opens Recommendations, Dashboard, Workloads, Simulators, Storage, Approvals and Integrations. It still changes nothing itself.

## Localization

English (fallback) and Turkish in `Sources/SRMApp/Resources/Localizable.xcstrings`. The language follows the system by default and can be overridden in Settings without restarting. System-provided menu items follow the system language. `LocalizationCatalogTests` checks completeness, placeholder parity and reason-code coverage.

### Product terminology (M5-B, D-119)

User-facing copy uses product language; internal names (types, modules, IPC methods, MCP tools, JSON keys, reason codes, database fields) are unchanged. Engineering details stay available in Overview → Background service → Technical details, Settings → Advanced, CLI output and logs.

| Internal concept | English UI | Turkish UI |
|---|---|---|
| daemon (`loadviand`) | Background service / Service connected | Arka plan hizmeti / Hizmet bağlı |
| production namespace / activation | This Mac / Active management (page: Active Management) | Bu Mac / Aktif yönetim (sayfa: Aktif Yönetim) |
| test namespace | Demo environment | Demo ortamı |
| host | this Mac | bu Mac |
| lease | device lease | cihaz tahsisi |
| authority store | Loadvian’s state store | Loadvian durum deposu |
| reservation (queue) | reserved slot | ayrılan yer |
| orphaned execution | detached (still counted) | sahipsiz (hâlâ sayılıyor) |
| fixture | sample / synthetic demo | örnek / sentetik demo |
| dry-run evaluation | what-if check | ön deneme |
| booted (boot state) | Running | Çalışıyor / Çalışanlar |
| shutdown | Shut down | Kapalı |
| managed (enrolled) | Managed | Yönetilen |
| runtime unavailable | Unavailable | Kullanılamayan / Kullanılamaz |

Kept as developer terms: CPU, RAM, swap, swap-in/out, MCP, CLI, Xcode, Simulator, simctl, runtime, build, DerivedData, UDID. Protocol versions appear only in Settings → Advanced, Technical details and the incompatible-version detail. Service connectivity, active management and Mac condition are always shown as three separate facts.

## Simulators page (M7-A, D-134, D-135)

Summary strip, filters (All, Running, Shut down, Managed, Unavailable; Running on first use), search, runtime and device-type filters, sortable table, device detail card and read-only cleanup preparation. Filter, runtime, device type and sort persist in `UserDefaults` (`loadvian.simulators.query`); search text does not. Boot state, runtime availability and management state are separate columns and filters. Measurement semantics, resource cost and the M7-B input: [simulator-intelligence.md](simulator-intelligence.md).


### Installed applications and filters (M7-C, D-143…D-147)

- Device details include a compact **Installed Applications** section: icon (when a loose PNG exists), name, bundle identifier, version, UI-test-runner tag, installer-reported (`≈`) or measured App/Data sizes, count and read time. Metadata is read when a device is selected (no boot, cached in memory); "Measure App Storage" runs one bounded scan of that device's containers on request; refresh re-reads metadata. No removal, launch or install.
- **More Filters** menu next to the device-type picker: Used in the Last 7 Days, With Apps, Without Apps, Probable Test Clones (name heuristic); TR: Son 7 Günde Kullanılanlar, Uygulama İçerenler, Uygulama Bulunmayanlar, Olası Test Kopyaları. Preview and Xcode test device sets appear only as a disabled, informational count section, never as selectable rows. Unknown app presence is never "without apps"; empty is claimed only on the verified layout (iOS 26.5, D-148). The default main filter stays Running.
- **Show in Finder** selects the validated device data folder.
- Sums over incomplete measurements read "Measured so far" (Simulators summary, app containers, Storage page bar).
- Details and semantics: `docs/simulator-intelligence.md` §5.

## Simulator optimization (M9, D-215–D-218, D-231)

The simulator details show the optimization state, what is turned off, the memory now and the last before/after result. **Optimize…** opens a sheet with the profile, every group that stops working (each can be kept), the note that it lasts until the simulator restarts and an acknowledgement; the button approves exactly the preview on screen. **Restore…** asks the user to restart the simulator, waits and verifies that every service is back. **Check Result** appears after an interruption. The app asks before quitting during a change. Needs SimSlim and a running service; not available in demo mode. Contract: `docs/simslim-integration.md` §10.

## Storage page (M7-B, D-138–D-141)

Scan Storage (one bounded, cancellable detailed scan; refused in demo mode and under constrained conditions), free space, measured groups ("—" when unknown), largest complete items, Review Cleanup (five classes, no default selection, per-item reasons, impact, data-loss, rebuild cost, reversibility and measurement time), confirmation sheet with irreversible/Trash/race warnings and an explicit acknowledgement, progress, cancellation, per-item results and local history. The dashboard shows a distribution bar of measured groups (runtimes are reported, not measured, and stay out of it), clickable category tiles with contextual details (size kinds, largest complete items), a visible Review Cleanup Opportunities entry and an "About these measurements" disclosure. In demo mode the page shows only the synthetic `DemoStorageFixture` (inventory, volume, coordination facts) with a demo notice and badge; cleanup can never run there (D-142). Device pinning lives in the Simulators device detail. Execution is available only in development builds with `LOADVIAN_DEV_CLEANUP_EXECUTION=1`; release builds show read-only plans. See docs/storage-cleanup.md. **v1.1 (D-164):** when execution is unavailable (every release build, demo included) the review is labelled "Plan only", shows estimates as estimates and offers no Review Cleanup… button and no approval sheet.

## Recommendations (M11, D-259–D-263)

Monitor > Recommendations lists what the advisor found, with priority and category filters, evidence, expected benefit, limits and a button to the page where the user decides. The Overview shows the first three. What could not be judged is listed under "Not known". The page starts no scan. Details: `resource-advisor.md`.

## AI Workspace (M8-E, D-190–D-196)

One sidebar destination with six views: Overview, Providers, Growth, Projects, Cleanup Review and Compatibility.
- **Read-only.** The page reads metadata only. Every scan starts from an explicit button, shows entry counts (never a percentage) and can be cancelled.
- **Refusals.** A scan is refused under constrained host conditions and while another Loadvian process scans (busy, D-190).
- **Threshold.** The age threshold has presets of 30/60/90/180/365 days and a custom value from 1 to 3650. A new threshold needs a new scan.
- **No deletion.** The Cleanup Review has nothing selectable. Its plan preview is not executable and has no apply button.
- **Compatibility.** One matrix of tools and capabilities; the evidence of each tool opens below it. Cleanup execution is named as not authorized.
- **History.** History needs a store upgrade that is not authorized. Release builds therefore show "Not available in this version". Development builds with `LOADVIAN_DEV_AI_HISTORY=1` use an isolated test-namespace store labelled as development data.
- **Elsewhere in the app.** The Storage page links to AI Workspace, and Settings shows the history availability.
- **Demo mode** never scans.

Details: `docs/ai-workspace-intelligence.md` §15.

## Storage map, plan and reasons (M21, D-425–D-428)

- **Map** (`StorageMapView`, Storage page): starts only on a click, can be cancelled, refused above normal memory pressure. Rows are measured, partly measured, or not measured with the reason. The sum is never shown as complete while a row is not.
- **Plan** in the same view: a goal in GB; five groups (Loadvian can do it, by hand, needs a look, protected, unknown). A row that Loadvian can do leads to the existing cleanup with its own approval.
- **Runtime card**: state, reason, names of the simulators that need it, button to Xcode.
- **Open apps**: an app with much memory stays in the list with its reason also without "Show all".
- **Window**: a closed dashboard drops its content and builds it again when it is opened; the page stays selected.

## Known limitations

No persistent metric history, ad-hoc signature for local builds (release signing: `scripts/release/package-release.sh`, D-123). Notification delivery depends on the user's macOS permission. See `docs/product-backlog.md` (S-1601–S-1617, S-1801–S-1803).
