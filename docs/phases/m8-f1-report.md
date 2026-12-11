# M8-F.1 Release Hardening & Acceptance Preparation — Faz Raporu

Tarih: 2026-12-11 · Dal: `v1.2/m8-b-ai-storage-intelligence` (yerel, commit edilmedi) · Kararlar: D-197–D-203

## A. M8-E kabul kaydı

- **D-197:** M8-E Native UI & Integration koşullu kabul aldı. M8-F üç aşamaya bölündü: F.1 Release Hardening, F.2 Local Production Acceptance, F.3 Public Release. Yalnızca F.1 yetkili.
- **Açık koşullar:**
  - V-2201 ve V-2301 geçmedi.
  - TD-M8C-01 üretim geçişi kararı bekliyor.
  - V-2107 açık.
- **Korunanlar:**
  - M8-A–E ve D-166–D-196
  - kurulu v1.1.0 (PID'lerine dokunulmadı), üretim deposu v5, geliştirme şeması v6, IPC 5
  - PR #1, temizlik kısıtları, açık borçlar ve sorular
  - commit edilmemiş tüm iş

## B. Sertleştirme bulguları ve düzeltmeler

| # | Bulgu | Düzeltme |
|---|---|---|
| F1-1 | Kabul kilidi yolu kontrol edilmeden açılıyordu. Dizinin symlink olması, sahiplik/mod ve kilit dosyasının hard link olması denetlenmiyordu. | Dizin `O_DIRECTORY\|O_NOFOLLOW\|O_CLOEXEC` ile açılıp `fstat` ile denetleniyor; dosya `openat` ile açılıyor. Koşullar: düzenli dosya, `0600`, nlink 1. Kilitten sonra `(dev, ino)` aynı değilse `lock_file_replaced` hatası verilip reddediliyor. (D-198) |
| F1-2 | Kabul bekleme süresince baskı değişebiliyordu; baskı yalnızca kabulden önce kontrol ediliyordu. | Kabulden hemen sonra iki tarayıcıda da baskı yeniden kontrol ediliyor; ret halinde kilit bırakılıyor. |
| F1-3 | Ret mesajı tek tipti ("bellek baskısı"); swap veya politika kaynaklı retlerde yanıltıcıydı. | `AIResourceDenial` ret nedenini bellek baskısı, sistem kaynakları veya kaynak politikası olarak ayırıyor; her birinin ayrı başlığı ve açıklaması var. (D-199) |
| F1-4 | Uyumluluk kanıt ve sınırlama metinleri İngilizce kalıyordu. | `AIEvidenceText` ile yerelleştirildi (yaklaşık 35 anahtar); ham metin ipucu olarak duruyor. |
| F1-5 | Geçmiş kaydında `payloadVersion` kontrol edilmiyordu; başka sürüm bir kayıt yanlış yorumlanabilirdi. | Başka sürüm kayıtlar atlanıp "çözülemeyen" sayılıyor. (D-200) |
| F1-6 | **Release blocker:** `defaultNamespaceUpgradeAuthorized = false` ile yayınlanan bir v1.2.0, yükseltilen her kurulumda (v1.0 v3, v1.1 v5) servisi kurtarma moduna düşürür. | Kod değişmedi (brief gereği). RB-F1-01 olarak kaydedildi; F.2'de PO kararı gerekiyor. |
| F1-7 | Geçmişin kullanılamadığını anlatan metin "üretim deposu yükseltilmez" diyor; kapı açılınca yanlış olacak. | RB-F1-02: metin kapıyla aynı değişiklikte güncellenecek. |
| F1-8 | Atıf sınırlaması "M8-C'ye ertelendi" diyordu, artık eskimişti. | "En fazla olası atıf (Q-055); doğrulanmış sahiplik asla üretilmez" olarak güncellendi. |

## C. Tarama kabulü güvenliği ve birlikte çalışma sınırları

- **Konum ve izinler:**
  - Kilit `confstr(_CS_DARWIN_USER_TEMP_DIR)` altında, `0700` ve kullanıcıya ait bir dizinde duruyor.
  - Kabul dizini `0700`, kilit dosyası `0600`, nlink 1.
  - Symlink edilmiş dizin `unsafe_directory`, hard link edilmiş dosya `unsafe_lock_file` ile reddediliyor (test edildi).
- **Atomiklik ve değiştirmeye direnç:** `flock(LOCK_EX|LOCK_NB)` sonrasında `fstatat` aynı inode'u göstermek zorunda. Loadvian dosyayı hiçbir zaman unlink veya rename etmiyor; normal çalışma etkin kilidi değiştiremez.
- **Tanımlayıcı ömrü:**
  - `O_CLOEXEC` sayesinde alt süreç kilidi miras almıyor. Test: kilit tutulurken `/bin/sleep` başlatıldı, kilit bırakıldı, ikinci kabul başarılı oldu.
  - Süreç çıkışı veya çökme kilidi çekirdek tarafından düşürüyor.
- **Birlikte çalışma:**
  - Tek kilit storage scan/plan ile AI scan/review/plan komutlarını, CLI ile uygulamayı ve tüm namespace'leri kapsıyor.
  - Test namespace'i de aynı kullanıcı kilidini kullanıyor; birim testler `isolateForUnitTests` ile ayrılıyor.
- **Sınırlar (belgelendi: `upgrade-and-rollback.md` §9, `ai-workspace-intelligence.md` §16.1):**
  - Kilit **kullanıcı başına**, sistem geneli değil.
  - v1.0.0 ve kurulu v1.1.0 mekanizmaya katılmıyor; bir v1.1 depolama taraması v1.2 AI taramasıyla paralel çalışabilir.
  - Aynı kullanıcının kasıtlı dosya değiştirmesi kapsam dışı.
  - IPC v6 yok (TD-M8F1-01).

## D. UI ve yerelleştirme düzeltmeleri

- **Kartlar ve çubuk:**
  - Genel Bakış kartları eşit yükseklikte (minimum 104 pt) ve her kartın açıklaması var.
  - Tarama çubuğu 920 pt minimum genişliğe sığıyor ("son tarama" ikinci satırda).
  - `MetricTile` değişikliği geriye uyumlu (isteğe bağlı parametreler).
- **TR terimleri:** Ayrılan disk alanı, Paylaşılmayan disk alanı, Dosya envanteri, Dosya yaşı filtresi, Depolama konumları, Proje eşleştirme, Korumalı depolama, Temizlik kapsamı dışında. İnceleme sekmesinin adı "İnceleme".
- **"Korumalı" ifadesi:** "Temizlik kapsamı dışında" olarak anlatılıyor; fiziksel olarak geri kazanılamaz denmiyor (testle korunuyor).
- **Kanıt metinleri:** resmî dokümantasyon, yerel gözlem, yerel motor doğrulaması, uygulanmadı ve sınırlamalar yerelleştirildi.
- **Ret nedenleri:** üç ayrı başlık ve açıklama.
- **Ekran görüntüleri:** geliştirme önizlemesinden alındı (koyu görünüm, git-ignored `private/m8-f1/`): 01-overview-tiles, 02-compatibility-localized. Açık görünüm yeniden yakalanmadı; görünümler yalnızca sistem ve DesignSystem renklerini kullanıyor. Önizleme kapatıldı; geçici paket, tercihler ve yalıtılmış dizin silindi.

## E. Geçiş ve geri alma kanıtı

- **v1.1.0 fixture'ları:**
  - v1.1.0 StateStore kodundan (`cd0e66b`, `git archive` ile dışa aktarıldı) üretildi: `Tests/StateStoreTests/Fixtures/v1.1.0/`.
  - default-v5: aktivasyon, 3 cihaz (1 karantina), oturumlar, lease'ler, kuyruk, idempotency, 15 audit kaydı, kimlikli ve kimliksiz temizlik defteri satırları.
  - test-v5.
  - SHA-256 değerleri README'de.
- **`UpgradeFromV110Tests` (7 test):**
  - Yetkili v5→v6 geçişinde tüm satırlar korunuyor (temizlik kimliği dahil); doğrulanmış `0600` yedek `authority.pre-v6-from-v5.sqlite3` yazılıyor.
  - Bu derlemede default namespace reddediliyor; dosya bayt bayt aynı kalıyor ve yedek yazılmıyor.
  - Test namespace yükseltiliyor.
  - Kesintide rollback oluyor ve sonraki açılış yeniden deniyor.
  - Yedek hatasında hiçbir şey değişmiyor.
  - Salt okunur dizinde (izin hatası) değişiklik olmuyor.
  - Daha yeni şemadaki depo değiştirilmeden reddediliyor.
- **Ardışık geçiş:** `UpgradeFromV100Tests`: v3→v6 tek adım, tek yedek.
- **Disk alanı:** depo boyutu + 64 MiB serbest alan ön kontrolü ve 256 MiB üst sınır (`PreMigrationBackup`). Gerçek disk-dolu durumu test edilmedi.
- **Eski binary:** v1.1.0 kodu bir v6 depoyu `unsupportedSchema user_version=6 supported=5` ile reddediyor; dosya bayt bayt aynı kalıyor, yedek yazılmıyor (`open-v6-check.swift.txt`).
- **Sahiplik:** servis başına `loadviand.lock`; offline geçmiş CLI'ı aynı kilidi tutuyor; yükseltme yalnızca ilk v1.2 servis açılışında, kilit altında çalışıyor.
- **Belgeler:**
  - `docs/upgrade-and-rollback.md` §6–§10: sözleşme, tam M8-F.2 sırası, v1.1'e geri dönüş, kısmi kurulum hataları.
  - Geri yüklemede kaybedilenler: v1.2 altında yazılan her şey. Release derlemesinde geçmiş ve proje tabloları boş olduğundan AI'a özgü veri kaybı olmaz.
  - Ayar anahtarları değişmedi.
- **Gerçek depo:** hiç açılmadı, kopyalanmadı, değiştirilmedi.

## F. Release candidate hazırlığı

- **Sürüm:** `SRMIdentity.version` 1.2.0. `loadvian --version` → `loadvian 1.2.0`; `loadviand --version` → `loadviand 1.2.0 protocol 5`.
- **Değişmeyen yapılandırma:**
  - Bundle ID'ler, entitlement yokluğu, Hardened Runtime
  - arm64, macOS 26.0 (test edilen: 27.2)
  - DMG adı ve checksum prosedürü
- **Belgeler:** `docs/release-signing.md` §6. Taslak notlar: `release/v1.2.0/RELEASE_NOTES.md`; v1.1 özelliklerini de içeriyor. Allocated ≠ reclaimable, old ≠ unused, probable ≠ verified, bilinmeyen sürümler korumalı, AI temizliği yok, otomatik silme yok.
- **Yapılmayanlar:** imzalama, notarization, paketleme, kurulum, yükleme. Release yapılandırmasında derleme de yapılmadı (bellek baskısı WARN); F.2'ye bırakıldı.
- **Blocker'lar:** RB-F1-01 (yükseltme kapısı), RB-F1-02 (geçmiş metinleri), RB-F1-03 (compile-out ve Info.plist kontrolü).
- **Uyumluluk kaydı (sağlayıcı uygulamaları başlatılmadan okundu):** kurulu 5 varyantın tamamı doğrulanmış sürümle eşleşiyor. Claude Code 2.1.337, Claude Desktop 19.9903.1, Cursor 3.34.8, Codex CLI 0.177.0-alpha.2.1, Codex Desktop 26.1209.21633. Otomatik terfi yok, uzak kural yok.

## G. Kalan V-2107, V-2201, V-2301 gereksinimleri

| Madde | Durum | Kapanış koşulu |
|---|---|---|
| V-2107 | Açık, F.1'de çalıştırılmadı | Gerçek veriyle Cleanup Planning, normal baskıda. F.2 sırasında 6. adım |
| V-2201 | Açık | Referans Mac'te Cursor ve Codex ailelerinin `complete` kapsamla tam envanteri; sürümler, giriş sayıları, süreler ve kısmi neden olmaması kayıtlı |
| V-2301 | Açık | Uygulamadan başlatılan, tüm aileleri kapsayan tam gerçek-host AI taraması |

- **D-203 (öneri):** v1.2.0 adayından, normal baskıda başlatılan **tek bir tam uygulama taraması**, Cursor ve Codex aile kapsamı `complete` kaydedilirse ikisini birden kapatabilir. Kısmi veya reddedilen bir çalışma hiçbirini kapatmaz. CLI çalışması yalnızca V-2201'i kapatabilir.
- **F.1'deki durum:** bellek baskısı WARN (seviye 2), swap yaklaşık %89. Gerçek envanter beklemeden ertelendi; kanıt üretilmedi.

## H. Önerilen M8-F.2 kurulum ve fiziksel kabul sırası

Ayrıntılı adımlar `docs/upgrade-and-rollback.md` §7'de.

1. RB-F1-01, 02 ve 03 tek inceleme değişikliğinde çözülür (PO onayı).
2. Kabul edilen commit'ten aday imzalanır, notarize edilir, staple edilir ve checksum'ı kaydedilir. Bu adım Apple'a yükleme izni gerektirir.
3. v1.1.0 ⌘Q ile kapatılır; `pgrep` ile servisin durduğu doğrulanır. `authority/` dizininin soğuk kopyası alınır; mevcut yedekler korunur.
4. v1.1.0 uygulaması kenara taşınır, v1.2.0 kopyalanır, açılır. Beklenen: `authority.pre-v6-from-v5.sqlite3` yazılır, şema 6 olur.
5. Kontroller:
   - Overview, Simülatörler, Depolama ve Cleanup Planning (V-2107)
   - aktivasyon hâlâ kapalı, cihazlar aynı
   - tek tam AI taraması (V-2301 ve V-2201, D-203)
6. Kanıtlar kaydedilir: checksum'lar, yedek bilgisi, ekran görüntüleri (`private/m8-f2/`). Gerekirse §8'e göre v1.1.0'a geri dönülür.

## I. Önerilen public GitHub/Homebrew yayın sırası (D-202, öneri)

- **Durum:**
  - Public sürüm v1.0.0; v1.1.0 yalnızca yerelde.
  - PR #1 (`v1.1/m7-d-integration-release` → `main`, açık) yalnızca v1.1'i içeriyor.
  - Yerel v1.2 dalı v1.1 geçmişinin tamamını içeriyor (`3b035e2` → `cd0e66b`), `origin/main` de onun atası.
- **Öneri:** v1.0.0'dan doğrudan v1.2.0'a geçilir; v1.1.0 public yayınlanmaz.
  1. F.2 kabulünden sonra M8 işi mantıksal commit'lere ayrılır (PO onayı).
  2. v1.2 dalı push edilir ve `main`'e tek PR açılır. PR #1 bu PR'ın yerini aldığı notuyla kapatılır veya yeni hedefe yönlendirilir; merge edilmez.
  3. Merge commit'ine `v1.2.0` tag'i konur. İsteğe bağlı olarak `cd0e66b`'ye yayınlanmayan bir `v1.1.0` tag'i konabilir (köken kaydı için).
  4. GitHub Release açılır: notarize DMG, `.sha256` ve notlar.
  5. Homebrew cask güncellenir (sürüm ve sha256); ardından web sitesi güncellenir.
- **Gerekçe:** public kullanıcı tek geçiş yaşar (v3→v6, tek yedek). Bu yol `UpgradeFromV100Tests` ile doğrulandı.
- **Onay:** her adım ayrı PO onayı gerektirir; F.1'de hiçbiri yapılmadı.

## J. Gerçek test ve derleme sonuçları

- `swift build -j 2 --build-tests`: başarılı (son çalıştırma 5,76 sn; yeni hata yok).
- `swift build -j 2 --product SRMApp`, `loadvian`, `loadviand`: başarılı.
- Odaklı testler (`swift test -j 2 --skip-build --filter …`): **176 test, 0 hata, 0 atlama.**
  - StateStoreTests: tüm modül, 61 test (UpgradeFromV110 7, UpgradeFromV100 8, AIHistoryStore 9, Production 4, StateStore 32, Smoke 1).
  - StorageKitTests: ScanAdmission 11, ScannerBehaviour 9, AIStorage 19, AIHistory 15, AICleanupReview 16.
  - SRMAppCoreTests: AIWorkspacePresentation 8, LocalizationCatalog 6, CleanupExecutor 18 (temizlik yalıtımı).
  - SRMCLITests: AIWorkspaceService 4, AIHistoryCLI 4, AIStorageCLI 5.
- v1.1.0 kodu ile harici paket testleri: fixture üretimi 2 test ve v6 ret kontrolü 1 test geçti.
- **Çalıştırılmayanlar:**
  - tam test paketi (D-074)
  - release yapılandırmasında derleme (bellek WARN)
  - benchmark ve simülatör testleri (brief gereği)
  - gerçek-host envanter
- **Sistem durumu:**
  - Simülatör başlatılmadı; açık olan tek simülatör bana ait değil ve dokunulmadı.
  - Kurulu Loadvian (97383) ve loadviand (97405) çalışmaya devam ediyor; dokunulmadı.
  - Başlattığım önizleme uygulaması kapatıldı. Arka planda süreç kalmadı.

## K. Öneri

**CONDITIONAL GO**: M8-F.1 kabul edilebilir; M8-F.2 için şu koşullar var:

1. RB-F1-01 için PO kararı (`defaultNamespaceUpgradeAuthorized = true`); RB-F1-02 ile birlikte uygulanır.
2. RB-F1-03 aday derlemede yapılır.
3. Notarization için Apple'a yükleme izni.
4. Normal baskıda V-2107 ve D-203'e göre V-2201/V-2301 çalıştırılır.

## L. Kalan teknik borç

- **TD-M8C-01:** Üretimde geçmiş yazımı için IPC v6 gerekiyor. Geçiş sözleşmesi hazır.
- **TD-M8C-02:** payload göç yolu.
- **TD-M8C-03/04**
- **TD-M8E-01:** MCP okuma araçları.
- **TD-M8E-02:** 200 satır sınırı.
- **TD-M8F1-01:** sürümler arası veya sistem geneli kabul.
- **Q-055:** atıf.
- **S-2217:** AI temizlik yürütmesi; gelecekte ayrıca yetkilendirilecek, v1.2'de yok ve tanıtılmayacak.

## M. Kaynak ve doküman değişiklikleri

**Kaynak:**
- `Sources/StorageKit/StorageScanner.swift`: kabul sertleştirme, kabul sonrası baskı kontrolü.
- `Sources/StorageKit/AIWorkspace/AIStorageInventory.swift`: kabul sonrası baskı kontrolü.
- `Sources/StorageKit/AIWorkspace/AIProviderCompatibility.swift`: atıf sınırlama metni.
- `Sources/StorageKit/AIWorkspace/AIStorageHistory.swift`: `currentPayloadVersion`.
- `Sources/SRMCLI/AIHistoryCommands.swift`: payload sürüm kontrolü.
- `Sources/SRMAppCore/AIWorkspacePresentation.swift`: `AIEvidenceText`, `AIResourceDenial`.
- `Sources/SRMApp/AIWorkspaceView.swift`, `AppModel+AIWorkspace.swift`, `DesignSystem.swift`, `Resources/Localizable.xcstrings` (76 anahtar).
- `Sources/SRMCore/Identity.swift`: 1.2.0.

**Testler:**
- `ScanAdmissionTests` (+4)
- `LocalizationCatalogTests` (+1)
- `AIWorkspacePresentationTests` (+1)
- `AIWorkspaceServiceTests` (+1)
- yeni `UpgradeFromV110Tests` (7) ve `Fixtures/v1.1.0/` (2 depo, üretici, açıklama, v6 ret kontrolü)

**Dokümanlar:**
- `docs/upgrade-and-rollback.md` §6–§10
- `docs/release-signing.md` §6
- `docs/ai-workspace-intelligence.md` §16
- `docs/decision-log.md` D-197–D-203
- `docs/product-backlog.md`: S-2217, TD-M8C-01/02, V notları, RB-F1-01/02/03, TD-M8F1-01
- `docs/roadmap.md`: M8-F.1/F.2/F.3
- `CLAUDE.md`
- `release/v1.2.0/RELEASE_NOTES.md` (taslak)
- bu rapor

Commit, push, tag, kurulum veya yayın yapılmadı.
