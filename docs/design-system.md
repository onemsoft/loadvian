# Design System (M13, D-274)

Source of truth: `Sources/SRMApp/DesignSystem.swift` (tokens, components), `Charts.swift`, `Glyphs.swift`, `Shell.swift`. This page explains the rules, not the code.

## Idea: headroom

A Mac has a ceiling, and work fills it in layers. The app shows layers under a ceiling: the memory chart on the Overview, the bars in Storage, AI Workspace and the menu bar panel. One Midnight panel carries the most important statement of a page; everything else is quiet.

## Rules

| Topic | Rule |
|---|---|
| Hierarchy | One question per page, answered first. At most one Midnight panel (`midnight()`) per page |
| Surfaces | `canvas` → `surface` (card) → `surfaceSunken`. No card inside a card |
| Type | SF Pro. The expanded width only for the product name, page titles, the condition and large numbers. Live numbers use fixed-width digits (`liveNumber()`) |
| Interactive color | Teal accent. Never used for status |
| Status color | System green, orange, red, always with a symbol or text. Never used for a data series |
| Data color | Fixed order: teal, amber, blue, rose, green, violet; a neutral for "rest". Color follows the thing, not its rank: compressed memory, Claude or DerivedData have the same color everywhere |
| Charts | One axis, gaps for missing samples, 2 pt gap between segments, values readable without hovering |
| Unknown | "—" or words, never 0. A partial sum says that it is partial |
| Explanations | How something is measured goes behind ⓘ (`HelpTip`). Uncertainty, safety, closed gates and what cannot be undone stay visible |
| Approvals | A sheet of its own: what happens, what stops working, an acknowledgement, then the prominent button. The acknowledgement text is never cut |
| Motion | Only as an answer to the user (hover, opening). Measured values never animate. Reduce Motion turns all of it off |
| Empty states | Say what the page will show and offer the one next step |

The six data colors were checked with a color-vision validator on the light (`#FFFFFF`) and dark (`#141D2E`) card surface; the memory layers (blue, teal, violet) were checked as neighbours. Blue, teal and rose next to each other failed, therefore compressed memory is violet.

## Structure

- **Monitor:** Overview, Recommendations, Resources, Simulators, Storage, AI Workspace. **Coordinate:** Work (all work and queue), Active Management, Sessions, Policies. **App:** Integrations, Settings (with About).
- Sidebar numbers count things that exist now; an unknown count shows nothing.
- ⌘K opens "Go to": pages, AI views, refresh and simulators. It never changes anything.
- The service state is a toolbar button with details; it replaced the service card on the Overview.
- A simulator opens beside the list, and over it in a narrow window.

## Showcase (development builds only)

`scripts/showcase.py <folder> <shot file>` takes screenshots of the real windows with synthetic data. It starts no service, subprocess or scan, uses the preferences of the unbundled binary, and every window says that the data is a sample. Keys: `lang look scene page ai device review filter panel sheet palette welcome size scroll wait`. The code is compiled out of release builds.
