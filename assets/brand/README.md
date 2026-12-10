# Loadvian brand assets

Status: **approved** (Product Owner, M5-A visual identity, D-118). Spec: [docs/brand-identity.md §6](../../docs/brand-identity.md).

Everything except `references/` and `qa/screenshots/` is generated deterministically by
`swift scripts/brand/generate-brand-assets.swift` (macOS system frameworks only: CoreSVG via `NSImage`,
CoreText, Xcode `ictool`; no third-party dependencies, no image-generation services). Edit the
geometry or palette in the script, never the exports. `swift scripts/brand/compose-qa-sheet.swift`
rebuilds `qa/loadvian-identity-comparison-sheet.png`. `MANIFEST.txt` lists every generated file.

| Folder | Kind | Contents |
|---|---|---|
| `references/` | Original references (not production assets) | PO concept boards: primary identity system, secondary presentation board. Never crop them for production |
| `master/` | Editable source (SVG) + exports | Layered Core symbol: full color (dark bg), on-light, flat, mono, white, black, compact (small sizes); `png/` 256/512/1024 transparent |
| `wordmark/` | SVG + exports | Wordmark, horizontal, vertical, tagline and "by Onemsoft Labs" lockups, light and dark; `png/` transparent and on-background @2x |
| `app-icon/` | Editable source + exports | `AppIcon.icon` (Icon Composer document, the runtime source), `loadvian-app-icon-macos-1024.png` (system rendering), `renditions/` (dark, clear, tinted, 16–128 px), `loadvian-app-icon.svg` + `-legacy-1024.png` (flat marketing rendering) |
| `menu-bar/` | SVG + exports | Monochrome template glyph (compact geometry), 18 pt @1x/@2x/@3x |
| `favicon/` | Website handoff (`loadvian-web`) | `favicon.svg`, PNG 16/32/48/64/192/512, `apple-touch-icon-180.png` |
| `social/` | Marketing exports | GitHub social preview 1280×640, Open Graph 1200×630, avatar 1024, launch artwork 1920×1080 |
| `widget/` | Visual reference only | Widget identity reference with labelled sample data (WidgetKit not implemented) |
| `fonts/inter/` | Third-party font (OFL-1.1) | Inter Regular/Medium/SemiBold/Bold TTF, `OFL.txt`, provenance |
| `qa/` | Review material | Comparison sheet, real app screenshots (`screenshots/`) |

Runtime copies in the app (`Sources/SRMApp/Resources/`): `LoadvianSymbol.svg`, `LoadvianSymbolOnLight.svg`,
`LoadvianMenuBarTemplate.svg` (written by the generator). `scripts/build-app.sh` compiles
`app-icon/AppIcon.icon` with `xcrun actool` into `Assets.car` + `AppIcon.icns`.

Typography: the wordmark is custom outlined geometry (no font file). Secondary text in PNG exports
(tagline, "by Onemsoft Labs", social and launch images, QA labels) is drawn with **Inter 4.1** through
CoreText; SVG lockups keep it as live text with an Inter-first font stack. Inter is licensed under the
SIL Open Font License 1.1 and is included unmodified, with its license, in `fonts/inter/` (D-130).
The app UI uses the macOS system font and bundles no fonts.
