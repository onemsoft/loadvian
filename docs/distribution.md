# Distribution

Status: **prepared, not published** (M5-D). Nothing below exists publicly until the Product Owner runs the publication sequence.

## GitHub Release v1.0.0

| Item | Value |
|---|---|
| Repository | `github.com/onemsoft/loadvian` (proposed name; today `onemsoft/simulator-resource-manager`, private) |
| Tag | `v1.0.0` on the commit that contains the M5-D documentation; the binary was built from source commit `a9f9dd5` and later commits change documentation only |
| Title | `Loadvian 1.0.0` |
| Body | [release/v1.0.0/RELEASE_NOTES.md](../release/v1.0.0/RELEASE_NOTES.md) |
| Asset 1 | `Loadvian-1.0.0.dmg` (from `build/release/`, 10,428,677 bytes, Developer ID signed, notarized, stapled) |
| Asset 2 | `Loadvian-1.0.0.dmg.sha256` ([release/v1.0.0/](../release/v1.0.0/Loadvian-1.0.0.dmg.sha256)) |
| SHA-256 | `d8fbf6fac9505e00757a8d04b56541ad34d65a770b4cce3468fb5ccdc64cda31` |

Example (run only after approval; the DMG is uploaded as is, never rebuilt):

```sh
gh release create v1.0.0 build/release/Loadvian-1.0.0.dmg release/v1.0.0/Loadvian-1.0.0.dmg.sha256 \
  --repo onemsoft/loadvian --title "Loadvian 1.0.0" --notes-file release/v1.0.0/RELEASE_NOTES.md --verify-tag
```

Download URL after publication: `https://github.com/onemsoft/loadvian/releases/download/v1.0.0/Loadvian-1.0.0.dmg`

## Homebrew

Published 2026-12-10 at [onemsoft/homebrew-tap](https://github.com/onemsoft/homebrew-tap). Install:

```sh
brew tap onemsoft/tap
brew trust onemsoft/tap
brew install --cask onemsoft/tap/loadvian
```

- Tap repository: `github.com/onemsoft/homebrew-tap` (public), file `Casks/loadvian.rb`.
- Source of truth for the cask: [packaging/homebrew/Casks/loadvian.rb](../packaging/homebrew/Casks/loadvian.rb).
- The cask installs `Loadvian.app`, links the bundled `loadvian` CLI, requires Apple silicon and macOS 26 (Tahoe) or later, quits the app on uninstall and lists user state under `zap`.
- Validation done (Homebrew 7.0.15, 2026-12-10): `brew style` with no offenses; `brew audit --cask --strict` with no offenses in a temporary local tap that was removed afterwards. Not yet run: `brew audit --cask --online --new` and a real `brew install`, because the release URL does not exist yet. Run both right after the GitHub release is public.
- Users of a third-party tap must trust it once: recent Homebrew versions ask for `brew trust onemsoft/tap` (or the cask) before loading it. Mention this in the install docs if the prompt appears.
- Submission to the official `homebrew/cask` repository is a separate, later decision (it requires notability criteria the project may not yet meet).

Update procedure for later versions: bump `version` and `sha256`, run `brew style` and `brew audit --cask --online --strict`, commit to the tap.

## Website

`loadvian.com` is a separate static site (`loadvian-web`, Astro, Netlify). Its download buttons stay disabled until the GitHub release exists (`PUBLIC_RELEASE_AVAILABLE`).

Public validation (2026-12-10, Homebrew 7.0.15): `brew style` no offenses; `brew audit --cask --strict --online` passed against the published release asset; `brew install --cask` (into a temporary appdir, to keep the existing installation untouched) installed the notarized app (Gatekeeper: Notarized Developer ID) and linked `loadvian` (`loadvian 1.0.0`); `brew uninstall --cask` removed both without touching user data; no `zap`. `brew audit --new` reports only the official homebrew/cask notability rule, which does not apply to this tap.
