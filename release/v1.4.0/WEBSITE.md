# Website content for 1.4.0 (applied 2026-12-24, `loadvian-web` `7cc1df2`)

For `loadvian-web` (separate repository, state `63f1ca2`). Applied after the release with the Product Owner's approval. In Turkish the feature is called “Akıllı Optimizasyon”, as in the app.

## Release data (`src/config.ts`)

`version` 1.4.0, `tag` v1.4.0, `fileName` Loadvian-1.4.0.dmg; `sizeBytes` and `sha256` from [RC_MANIFEST.md](RC_MANIFEST.md) of the accepted artifact.

## Texts

| Place | English | Turkish |
|---|---|---|
| `Home.astro` news, eyebrow | What’s new in 1.4.0 / New in 1.4 | 1.4.0’daki yenilikler / 1.4 ile gelenler |
| `Home.astro` storage card | DerivedData, simulators, runtimes and caches by category. Delete the build output of one Xcode project at a time, after you approve its preview. Nothing is deleted automatically. | Kategorilere göre DerivedData, simülatörler, runtime’lar ve önbellekler. Önizlemesini onayladıktan sonra tek bir Xcode projesinin derleme çıktısını silin. Hiçbir şey kendiliğinden silinmez. |
| `Features.astro` storage | Say how much space you need: Smart Optimize shows which build output would bring it and why the rest stays. Loadvian deletes the build output of one project after you approve it. The files are deleted permanently, not moved to the Trash; Xcode builds them again. Source code, index, logs and package checkouts stay. | Ne kadar yere ihtiyacınız olduğunu söyleyin: Smart Optimize hangi derleme çıktısının bunu sağlayacağını ve gerisinin neden kaldığını gösterir. Loadvian, onayınızdan sonra tek bir projenin derleme çıktısını siler. Dosyalar Çöp Sepeti’ne taşınmaz, kalıcı olarak silinir; Xcode onları yeniden oluşturur. Kaynak kod, dizin, günlükler ve paket kopyaları kalır. |
| `Features.astro` storage, points | Refused while a build runs, when the folder changed after approval, or with an Xcode version other than 27.3 (27C47) / An AI agent can never start a cleanup | Derleme sürerken, klasör onaydan sonra değiştiyse ya da Xcode sürümü 27.3 (27C47) değilse reddedilir / Bir AI ajanı hiçbir zaman temizlik başlatamaz |
| `Features.astro`, `Docs.astro` optimization | Remove “using the optional SimSlim tool”; the service list is part of Loadvian. The limit stays: iOS 26.5 (23F73) iPhone simulators only. | “İsteğe bağlı SimSlim aracıyla” ifadesini çıkarın; servis listesi Loadvian’ın parçasıdır. Sınır aynı: yalnızca iOS 26.5 (23F73) iPhone simülatörleri. |
| `Docs.astro` cleanup | `loadvian cleanup preview <folder>` shows the exact contents; `loadvian cleanup run <folder>` deletes them after a typed code. Deleted files cannot be restored. | `loadvian cleanup preview <klasör>` tam içeriği gösterir; `loadvian cleanup run <klasör>` yazılan bir koddan sonra siler. Silinen dosyalar geri getirilemez. |
| `Roadmap.astro` | Released · v1.4.0: Smart Optimize; deleting build output after approval; simulator optimization without SimSlim. Remove “Approval-gated cache cleanup … Trash first”. | Yayımlandı · v1.4.0: Smart Optimize; onaydan sonra derleme çıktısını silme; SimSlim gerektirmeyen simülatör optimizasyonu. “Önce Çöp Sepeti” maddesini çıkarın. |
| `Changelog.astro` | Section `v1-4-0` from [CHANGELOG.md](../../CHANGELOG.md); the 1.3.0 section stays as it is | Aynı içerik, Türkçe |

Guides that say “version 1.3.0 … deletes nothing” need the same correction in EN and TR: `safely-clean-xcode-deriveddata`, `ai-assisted-ios-development-macos`, `connect-claude-code-to-loadvian-mcp` (version only). The screenshot of the storage page marked “Plan only” must be replaced.

## Do not claim

- No memory, energy, battery or build time savings. The benchmark numbers stay labelled as measured with 1.0.0.
- No total such as “frees N GB”: one real folder (350.3 MB) and synthetic folders were cleaned.
- No “safe for every Xcode version”, no iOS 27.x or iPad optimization, no “automatic cleanup”.
- “Seems idle” is a cautious hint and no headline feature. Cursor and Codex were not checked as live MCP clients.
