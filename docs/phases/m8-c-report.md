# M8-C Raporu — Storage Growth & Project Attribution

Tarih: 2026-12-11 · Dal: `v1.2/m8-b-ai-storage-intelligence` (M8-B çalışmasının üzerinde, commit yok) · Kararlar: D-176–D-181

## J. Öneri: CONDITIONAL GO

Kabul kriterleri sentetik fikstürlerle karşılandı. Koşullar: (1) Cursor/Codex gerçek host envanteri (V-2201) M8-F'de doğrulanmalı; (2) üretim deposunda geçmiş kaydı (v5→v6 varsayılan namespace yükseltmesi) ayrı bir release kararı gerektirir (TD-M8C-01). Gerçek host doğrulaması **yapılmadı**, geçmiş sayılmamalı.

## A. Uygulama özeti ve mimari yeniden kullanımı

- `FileTreeScanner` tek geçişte yaş histogramı ve proje konteynerleri için bir seviye daha derin gruplama üretir (yeni tarama yok).
- `AIStorageReportBuilder` raporu yaş dağılımı, atıf özeti, metodoloji ve kaydedildi/kaydedilmedi durumu ile genişletir (eklemeli JSON alanları).
- Yeni saf modüller: `AIAgeDistribution`, `AIProjectAttribution`, `AIStorageHistory` (snapshot, karşılaştırılabilirlik, büyüme, sürüm olayları).
- Kalıcılık mevcut `StateStore` içinde (şema v6, `AIHistory.swift`); ikinci depo yok, ek daemon yok.
- CLI: `storage ai scan --save`, `storage ai history [reset --confirm]`, `growth [--window 7|30]`, `age`, `projects list|register|unregister`. Yeni MCP aracı yok.
- `NamespaceIsolation` davranış değişmeden `SRMDaemon` → `IPCKit` taşındı (CLI aynı test/üretim ayrımını kullanabilsin diye).

## B. Snapshot kalıcılığı ve şema kararı (D-177, D-178)

- Şema **v6**: `ai_storage_snapshots`, `ai_projects` (yalnızca ekleme). v5→v6 mevcut tek-işlemli migrasyonda, doğrulanmış `VACUUM INTO` yedeğinden (`authority.pre-v6-from-v5.sqlite3`) sonra çalışır; hata durumunda geri alınır, dosya v5 kalır.
- CLI depoyu yalnızca **çevrimdışı** açar (state dizininin instance lock'unu tutar; `loadviand recover` deseni). Eşzamanlı ikinci yazar yok.
- Bu derlemede yalnızca `--test-namespace --state-dir` kabul edilir. Daemon ve `loadviand recover` varsayılan namespace v5 deposunu yükseltmeyi reddeder (`defaultNamespaceUpgradeAuthorized = false`; dosya değişmez, yedek alınmaz). Kurulu v1.1 ve üretim StateStore'u açılmadı, taşınmadı.
- Snapshot: aile başına toplu ölçüm, JSON ≤ 64 KiB; dosya listesi, sağlayıcı adları, yollar, hash'ler, konuşma kimlikleri yok. Saklama: aile başına 90 tam + 10 kısmi; budama aynı işlemde (global sınır 300 satır, ≤ ~19 MiB). Manuel tarama; zamanlayıcı/izleyici yok.

## C. Büyüme ve karşılaştırılabilirlik

Karşılaştırma yalnızca aynı aile, metodoloji, katalog revizyonu/parmak izi, private-size modu, varyant kurulum durumu, birebir sürümler, gömülü runtime'lar, varsayılan yapılandırma ve kök kapsamı eşleştiğinde ve iki snapshot da tamsa yapılır; her fark makine-okunur gerekçedir. Kısmi snapshot asla baz veya güncel nokta olmaz. Tek baz → `insufficient_history`. `--window 7|30` en az o kadar eski karşılaştırılabilir snapshot ister. Delta allocated/logical; yüzde yalnızca sıfır olmayan bazda (`zero_baseline`). Gerçek tarihler gösterilir; ekstrapolasyon yok; allocated düşüşü geri kazanılmış alan değildir. Sağlayıcı yükseltmesi geçmişi korur, yeni karşılaştırma penceresi başlatır. **Hiçbir gerçek büyüme ölçümü üretilmedi.**

## D. Yaş analizi (D-179)

Aynı geçişte, tarama başlangıcı sabit referans. Hard-link ve iç içe kök tekilleştirmesinden sonra düzenli dosyalar; kova sınırları tamamlanmış gün: 0–7, 8–30, 31–90, 91–180, 181–365, >365, `unknown` (eksik/geçersiz/gelecek tarihli; gelecek tarihliler ayrıca sayılır). Erişim zamanı kullanılmaz. Değişiklik yaşı son kullanım değildir; tüm kovalar korumalıdır.

## E. Proje kaydı ve atıf kanıtı (D-180, Q-055 kısıtlı)

- Açık kayıt (ad ≤ 80, kanonik mevcut kök, isteğe bağlı sağlayıcı; `/` ve ev dizini reddedilir; en çok 200). Kök yalnızca `lstat` edilir, taranmaz, çıktıda yer almaz. Kayıt silme kökü temizler, dosyaya dokunmaz.
- Kanıt: yalnızca proje konteynerlerinin dizin **adları** (`~/.claude/projects`, `claude-cli-nodejs`, `~/.cursor/projects`), bellekte kayıplı anahtarla karşılaştırılır.
- Durumlar: `probable` (tekil eşleşme), `unattributed` (eşleşme yok, çakışma, opak oturum/çalışma alanı verisi), `shared` (sağlayıcı-genel konumlar), `inaccessible`; `verified` üretilmez. Her grup tek duruma girer, bayt çift sayılmaz; çakışan adlar hiçbir projeye eklenmez.
- Gözlemler betimleyicidir (son değişiklik, 90 gün içinde değişmemiş, kök erişilemez, olası tarihsel çalışma alanı, belirsiz sahiplik, bilinmeyen etkinlik); temizlik sinyali değildir.

## F. Sağlayıcı sürüm değişikliği

Sürüm/runtime değişikliği, kaybolma, yeniden kurulum, bilinmeyen sürüm, çoklu sürüm, paylaşılan kökte karışık yazar sürümleri ve katalog değişikliği `storage ai history` içinde raporlanır. Mevcut `AICompatibilityRegistry` kullanıldı; bilinmeyen sürümler korumalı kalır, temizlik kuralı yok. Katalog revizyonu `m8b-2026-12-11` her snapshot'a kaydedilir; M8-A'da boş görülen üç kök bekleyen kapsam olarak kaydedildi, ölçülmez, izin listesi genişletilmedi.

## G. Güvenlik ve gizlilik sınırları

Transcript, Cursor veritabanı/`workspace.json`, Codex `threads.cwd`/rollout, kimlik bilgisi, yapılandırma değeri, proje kaynak kodu okunmadı. Varsayılan JSON'da mutlak yol, kodlanmış ad veya oturum kimliği yok (testlerle doğrulandı). AI temizlik adayı üretilmez (`candidateBytes` `unsupported`), AI kökleri `StorageRoot.all` dışında kalır. Mevcut basınç kabulü, tarama bütçeleri, iptal ve süreç-başı tarama kabulü değişmedi.

## H. Gerçekten çalıştırılan testler ve build

Bellek basıncı tüm çalışma boyunca WARN (2); build ve testler `-j 2` ile çalıştı.

| Komut | Sonuç |
|---|---|
| `swift build -j 2` (tüm paket) | Başarılı; tek uyarı mevcut `SRMApp/AppModel.swift:514` (bu iş dışında) |
| `swift test --filter 'StateStoreTests\.'` | 54 test, 0 hata (9 yeni M8-C testi; v6'ya göre güncellenen beklenen sürüm/yedek adı) |
| `swift test --filter 'StorageKitTests\.'` | 139 test, 0 hata, 1 atlanan (mevcut, birim klon/private-size desteği) |
| `swift test --filter 'SRMCLITests\.'` | 57 test, 0 hata (4 yeni M8-C CLI testi) |
| `swift test --filter 'SRMDaemonTests\.(NamespaceIsolationTests\|IsolationAndCacheTests)'` | 5 test, 0 hata |
| `swift test --filter 'SRMDaemonTests\.ServerTests'` | 27 test, 0 hata |

Kapsanan alanlar: snapshot yazma/okuma, izole v5 fikstüründen migrasyon, migrasyon hatası ve geri alma, üretim yükseltmesi reddi, saklama sınırı, geçerli büyüme, yetersiz geçmiş, karşılaştırılamayan snapshot, sürüm ve katalog değişikliği, kısmi/tam ayrımı, kova sınırları, gelecek/eksik zaman damgası, hard-link güvenli yaş, kayıt yaşam döngüsü, kayıplı kodlama çakışması, paylaşılan/atanmamış muhasebe, erişilemeyen proje kökü, gizlilik, temizlik yalıtımı. iOS simülatörü kullanılmadı; tam test paketi ve benchmark çalıştırılmadı.

## I. Ertelenen gerçek host doğrulaması ve teknik borç

- **Gerçek host taraması yapılmadı:** başlangıçta bellek basıncı WARN idi; beklenmedi, yeniden denenmedi. Tüm sonuçlar sentetik fikstürdür.
- V-2201 (M8-F şartı): Cursor/Codex tam gerçek host envanteri. V-2107 açık.
- TD-M8C-01 üretim deposunda geçmiş; TD-M8C-02 payload sürüm geçişi; TD-M8C-03 bekleyen kök kapsamı; TD-M8C-04 etkinlik sinyali. TD-M8B-01 (süreçler arası tarama kabulü) M8-E öncesi açık. Q-055 açık.
- Gelecek temizlik yetenekleri (S-2210–S-2219) yalnızca backlog'a kaydedildi.

## K. Kaynak ve doküman değişiklikleri

- Yeni: `Sources/StorageKit/AIWorkspace/AIAgeDistribution.swift`, `AIProjectAttribution.swift`, `AIStorageHistory.swift`; `Sources/StateStore/AIHistory.swift`; `Sources/SRMCLI/AIHistoryCommands.swift`; `Sources/IPCKit/NamespaceIsolation.swift` (taşındı); testler `AIHistoryStoreTests`, `AIHistoryTests`, `AIHistoryCLITests`.
- Değişen: `FileTreeScanner.swift`, `AIStorageInventory.swift`, `AIRootCatalog.swift`, `Schema.swift`, `StateStore.swift`, `DaemonServer.swift`, `Configuration.swift`, `loadviand/main.swift`, `CommandLine.swift`, `AIStorageCommands.swift`, `Package.swift` (SRMCLI → StateStore), `ProductionStoreTests`/`UpgradeFromV100Tests` (v6 beklentileri).
- Doküman: `docs/ai-workspace-intelligence.md` §13, `decision-log.md` (D-176–D-181), `roadmap.md`, `product-backlog.md`, `open-questions.md` (Q-055), `CLAUDE.md`, bu rapor. CLI yardımı güncellendi.

Commit, push, merge, tag, yayın, kurulum yapılmadı; M8-D başlatılmadı.
