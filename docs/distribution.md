# Distribution

Status: **prepared, not published** (M5-D). Nothing below exists publicly until the Product Owner runs the publication sequence.

## v1.6.0 public release (prepared 2026-12-29, not published)

| Item | Value |
|---|---|
| Binary source | `09ad7d49cd62d35bd3ed3c391d510528b4f92a62` (D-463); later commits change documents and packaging metadata only |
| Asset 1 | `build/release/v1.6.0/rc.2-f199e28/Loadvian-1.6.0.dmg`, 24,093,867 bytes, signed, notarized, stapled ([manifest](../release/v1.6.0/RC2_MANIFEST.md)) |
| Asset 2 | `build/release/v1.6.0/rc.2-f199e28/Loadvian-1.6.0.dmg.sha256` |
| SHA-256 | `e2b37ce9521b1af8b5182cdc0c755d6ec8a6741c477f02810f2c29c0af86d6f8` |
| Body | [release/v1.6.0/RELEASE_NOTES.md](../release/v1.6.0/RELEASE_NOTES.md) |

Same steps as 1.3.0 below: branch, fast-forward of `main`, tag `v1.6.0`, GitHub Release, Homebrew tap, then the website. Each needs the Product Owner, who records the pushed commit in `loadvian.acceptedCommit`.

## v1.4.0 public release (published 2026-12-24, D-305)

<https://github.com/onemsoft/loadvian/releases/tag/v1.4.0>. Tag `v1.4.0` (annotated) and `main` on `df54aedf6393379bdc8a550c79f1a31dc4d4e783`; the DMG is `rc-e975e70`, never rebuilt ([manifest](../release/v1.4.0/RC_MANIFEST.md)). The published asset was downloaded once: SHA-256 and staple are correct.

Homebrew tap updated to 1.4.0; `brew style` passed. **Not run:** `brew audit --cask --strict --online`, `brew install` and `brew upgrade`, because Homebrew asks to trust the tap first (`brew trust onemsoft/tap`), a setting of the user. The website is live with 1.4.0 (`loadvian-web` `7cc1df2`, 2026-12-24): all 44 pages of the sitemap answer 200 and the download link and checksum are those of the release. Nothing was submitted to IndexNow.

## v1.3.0 public release (M15, published 2026-12-23, D-288)

Published 2026-12-23: <https://github.com/onemsoft/loadvian/releases/tag/v1.3.0>. Steps 1 to 5 below were done on the Product Owner's instruction for each step; step 6 (website) is not started. The DMG was uploaded as it was built and is never rebuilt; the tag and the asset are never changed. Download URL: `https://github.com/onemsoft/loadvian/releases/download/v1.3.0/Loadvian-1.3.0.dmg` (downloaded once after publication: checksum, `stapler validate` and `spctl` passed).

| Item | Value |
|---|---|
| Binary source | `0510304b143842bb4a8e91a8bc0e7a2351cf2123`; later commits change documents and packaging metadata only (`git diff 0510304..HEAD -- Sources Tests Package.swift scripts` is empty) |
| Asset 1 | `build/release/v1.3.0/rc-0510304/Loadvian-1.3.0.dmg`, 20,048,687 bytes, Developer ID signed, notarized (`9bc89798-c259-47ad-8c53-b6ad9b452b6a`), stapled |
| Asset 2 | [release/v1.3.0/Loadvian-1.3.0.dmg.sha256](../release/v1.3.0/Loadvian-1.3.0.dmg.sha256) |
| SHA-256 | `4478e91a8aae84140a2860916df74579ba7341efa248d19f7e8d4b082eb15b6b` |
| Body | [release/v1.3.0/RELEASE_NOTES.md](../release/v1.3.0/RELEASE_NOTES.md) |
| Tag | `v1.3.0` on `3663bdee06e5b2329a574d36d0617bfb2ca3b889` (annotated) |

1. **Push the branch** `claude/project-thread-ytrfog` (the guard in `scripts/guardrails` runs).
2. **Bring it to `main`**: fast-forward `main` to the pushed head (the branch contains `origin/main`; no merge commit, no force), or a pull request if a review on GitHub is wanted.
3. **Tag** `v1.3.0` on that commit and push the tag.
4. **GitHub Release**: `gh release create v1.3.0 <asset 1> <asset 2> --repo onemsoft/loadvian --title "Loadvian 1.3.0" --notes-file release/v1.3.0/RELEASE_NOTES.md --verify-tag`. Then download the asset once and compare the SHA-256.
5. **Homebrew**: copy [packaging/homebrew/Casks/loadvian.rb](../packaging/homebrew/Casks/loadvian.rb) (1.3.0, new SHA-256) to `onemsoft/homebrew-tap`; `brew style` and `brew audit --cask --strict --online` against the published asset.
6. **Website** (`loadvian-web`, separate repository): version, download link and feature texts; not prepared in this repository.
7. Record the result here and in `CLAUDE.md`.

Stopping points: after step 3 nothing is visible to users yet; a release in step 4 can be withdrawn (deleted) but a download cannot be recalled. Upgrade path for users of 1.0.0: `docs/upgrade-and-rollback.md` (store v3 → v6 with a verified backup before migration).

Not verified for the public release: an upgrade of a real 1.0.0 installation to 1.3.0 on a second Mac (isolated stores and the reference Mac only), and `brew upgrade` from the 1.0.0 cask.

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
