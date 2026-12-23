# Brand Identity: Loadvian

Status: **provisionally selected** by the Product Owner on 2026-12-10 (D-111). Approved by the Product Owner only; **no legal trademark clearance has been performed**. Per D-117 only a basic conflict screening is done before public release (Q-038, not a blocker); formal clearance is never claimed. Everything below marked *proposal* needs design work and review before it ships.

## 1. Name and organization

| Item | Value | Status |
|---|---|---|
| Product name | **Loadvian** | Approved (PO, provisional) |
| Organization / publisher | **Onemsoft Labs** | Approved |
| Domain | `loadvian.com` (acquired by Onemsoft) | Verified by PO statement |
| Former working title | Simulator Resource Manager (`srm`, `srmd`) | Retired for user-facing use once the rename lands (see [rename-plan.md](rename-plan.md)) |

Usage rules:

- Always written **Loadvian**: one word, capital L only. Never `LoadVian`, `Load-vian`, `LV` or `LOADVIAN` in running text. A lowercase wordmark is allowed only inside the logo artwork.
- Lowercase `loadvian` only where a technical identifier requires it (CLI, Homebrew, URLs, bundle id segments).
- Publisher line: "Loadvian by Onemsoft Labs". Short form in About and footers: "Onemsoft Labs".
- Do not abbreviate the product as "SRM" in any user-facing text after the rename.
- Do not describe the name as a registered trademark; use no ® or ™ until Q-038 is resolved.

## 2. Positioning

| Item | Text | Status |
|---|---|---|
| Tagline (recommended) | **Build smarter. Run lighter.** | Recommended; candidate until PO final review |
| Tagline alternatives | "Your Mac, shared fairly between agents." · "Headroom for every build." | Proposal |
| Short description | **The resource manager for AI-powered development.** | Approved baseline |
| Platform line | Native for macOS. Local-first. Open source. | Proposal |

**Long description (proposal):**

> Loadvian is a native macOS app, CLI and MCP server that keeps AI-assisted development running smoothly on one Mac. It shows what is really consuming memory, CPU, swap and disk, admits new builds and simulators only when the machine can afford them, and gives every agent exclusive, fenced access to the simulators it uses. Claude Code, Codex and Cursor coordinate through one local daemon instead of competing for the same resources. Loadvian runs entirely on your Mac: no account, no telemetry, no cloud. Storage insights are read-only and every risky action needs your explicit approval.

Rules for product copy:

- Claims must match `docs/capability-inventory.md`. Unverified items (Codex/Cursor clients, benchmarks, "faster builds") are not claimed until verified.
- Lead with coordination and predictability, not with cleaning or freeing space.
- The product is **not simulator-only**: name resources, builds, agents and simulators together.

## 3. Tone of voice

Precise, calm, evidence-based. A senior engineer explaining what the machine is doing.

| Do | Don't |
|---|---|
| "Memory pressure is WARN; new builds wait until it returns to normal." | "Your Mac is struggling! Free up RAM now!" |
| Name the source and freshness of a number (live / stale / estimated / demo) | Present estimates or partial sums as totals |
| Explain why a request waits or is refused | Blame other apps or the user |
| Short, active sentences; technical terms where they are correct | Hype words: "blazing", "turbo", "boost", "magic", "AI-powered" as decoration |
| Turkish copy as natural Turkish, not literal translation | Mixed-language UI strings |

## 4. Naming conventions

| Surface | Convention | Example |
|---|---|---|
| App | Product name only | Loadvian |
| Menu bar extra | Product name in accessibility label | "Loadvian — Normal" |
| CLI | `loadvian` (D-115) | `loadvian status --json` |
| Daemon | `loadviand` (D-115) | `loadviand run` |
| MCP server name / title | `loadvian` / "Loadvian" | `claude mcp add loadvian -- …` |
| Feature areas | Plain English nouns, no brand prefix | Resources, Simulators, Storage, Workloads, Leases, Policies |
| Internal code | `SRM*` module and type prefixes stay (internal, see rename plan §4) | `SRMCore`, `SRMDaemon` |
| Release artifacts | `Loadvian-<version>[-arm64].dmg`, tag `v<version>` | `Loadvian-1.0.0.dmg` |

## 5. Visual direction (proposal)

Must feel premium, modern, technical, lightweight and trustworthy, like a native macOS developer tool. Must **not** feel cartoonish, like a generic cleaner app, gaming-oriented, or simulator-only.

### 5.1 Semantic color

- **Status colors stay system semantic colors** and are never replaced by brand colors: normal = `systemGreen`, warning = `systemOrange`, critical = `systemRed`, unavailable/unknown = `systemGray`, demo = `systemPurple` (current `DS.Palette`). Status is never conveyed by color alone (symbol or text accompanies it).
- **Initial direction: Midnight Teal** (PO, D-116; supersedes the earlier cobalt-indigo proposal): primary dark `#0F172A`, brand accent `#14B8A6`, highlight `#5EEAD4`, light neutral `#F8FAFC`. Final logo and icon assets need separate PO design approval.
- Teal sits near the system green used for "normal": the accent must never be used for status, and status keeps its symbol/text so the two are never confused. `#14B8A6` on white is below WCAG AA for body text; use it for fills, icons and large text, and a darker shade for small text on light backgrounds (to be fixed in the design step).
- In the app, the brand accent replaces `Color.accentColor` only through the asset catalog `AccentColor`; the user's system accent setting must still be respected where macOS applies it.

### 5.2 App icon

- macOS 26 icon language (layered, Liquid Glass; authored in Icon Composer), rounded-rect system shape, Light/Dark/tinted variants.
- Concept directions (proposal, pick one in design): (a) **balanced lanes**: three parallel streams merging into one calm lane, suggesting coordinated load; (b) **headroom gauge**: an abstract arc with a clear safe zone; (c) **stacked layers** forming an implicit "L".
- Avoid: phone or simulator device outlines, brooms/sparkles/trash (cleaner), flames/lightning/speedometers in red (gaming, alarm), robots or mascots, literal chips.
- Must remain recognizable at 16 px (Finder list, Dock at minimum size).

### 5.3 Menu bar icon

- Monochrome **template image** (custom SF Symbol exported from the SF Symbols app) so macOS handles light/dark, tinting and the highlighted state.
- Simplified mark from the app icon concept, optically sized for the 16–18 pt menu bar.
- State variants keep today's four levels (normal/warning/critical/unavailable, D-106) through **shape changes** (fill level, slash, badge), not color, matching `MenuBarPresentation`.
- Must not look like Activity Monitor, a battery or a CPU meter clone.

### 5.4 Typography

- App UI: **SF Pro** (system font) only; no bundled fonts in the app.
- Numbers, IDs, paths, CLI: **SF Mono** / `.monospacedDigit()`; tabular figures for all metrics.
- Wordmark: SF Pro Display Semibold with tightened tracking as a starting point (system font usage in a logo must be checked against Apple's font license before publishing; alternative: a licensed or OFL geometric sans).
- Website: system font stack (no web font download).
- Marketing raster text: **Inter** (OFL-1.1), bundled with its license in `assets/brand/fonts/inter/` (D-130).

### 5.5 UI identity constraints

- Native macOS first: standard controls, sidebar navigation, system materials, Light/Dark. No custom window chrome, splash screens or skins.
- Brand presence in the app follows `design-system.md` (D-274, replaces the earlier limit to identity surfaces): one Midnight panel per page, teal for interaction, never for status. Dashboards stay data-first.
- Every value keeps its freshness label (live/stale/unavailable/demo); demo data stays visibly labelled.
- English primary, Turkish secondary (D-045); the product name is never translated.
- Accessibility: VoiceOver labels on every status, sufficient contrast in both appearances, no information by color alone.
- No telemetry, no account prompts, no upsell surfaces (D-089).

## 6. Implemented asset system (M5-A visual identity, D-118)

Status: **approved** (Product Owner, D-118). No further logo exploration. Supersedes the open concept choices in §5.2 (concept (c) "stacked layers forming an implicit L" = **Layered Core**), the custom SF Symbol route in §5.3 and the SF Pro wordmark starting point in §5.4. Assets and procedure: [assets/brand/README.md](../assets/brand/README.md).

- **Symbol (verified, generated).** Front L (Mint → Teal gradient), two back L layers offset down-left (Teal → deep teal, deep teal → night teal), isolated rounded core square (Pearl on dark, Midnight on light backgrounds). 512-unit geometry in `scripts/brand/generate-brand-assets.swift`; a compact geometry (one back layer, heavier strokes) is used at ≤ 64 px, in the favicon and in the menu bar. Variants: full color, on-light, flat, mono, white, black.
- **Palette (canonical).** Midnight `#0F172A`, Teal `#14B8A6`, Mint `#5EEAD4`, Pearl `#F8FAFC`, Slate `#94A3B8`. Derived gradient shades live only in the generator. In the app: `DS.Brand` tokens, used only on identity surfaces; status keeps the semantic system colors.
- **Wordmark.** Custom geometric outlined letterforms (no font file, no Apple font redistribution); the `i` dot echoes the core square. Secondary text (tagline, "by Onemsoft Labs") is system font in raster exports and a live system font stack in SVG.
- **App icon.** `AppIcon.icon` (Icon Composer document: gradient Midnight background fill, three layer groups with neutral shadows, glass off), compiled by `actool` in `scripts/build-app.sh` into `Assets.car` + `AppIcon.icns` (`CFBundleIconName`/`CFBundleIconFile` = `AppIcon`). macOS draws the system shape and the Dark/Clear/Tinted appearances. Verified on the reference Mac: shown in the Dock with the system shape (no legacy placeholder plate).
- **Menu bar.** Template glyph (black on transparent, AppKit tints it), 16 pt in the status item, in every state; Warning, Critical and Unavailable add a knocked-out shape badge (M5-B, D-119). The optional metric text is unchanged (D-106).
- **About page and menu bar panel header** use the full-color symbol (on-light variant in Light Mode).
- **Limits.** CoreSVG does not render SVG `<text>`, so raster text is drawn with CoreText; raster text in marketing images now uses Inter (OFL-1.1, D-130); formerly system-font text, moved to an OFL font before public use (checklist item 4a). Website favicon/social exports are a handoff for `loadvian-web`; no website work started. Widget reference is visual only.
