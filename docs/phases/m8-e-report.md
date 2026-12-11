# M8-E Raporu — Native UI & Integration (Loadvian v1.2)

Tarih: 2026-12-11 · Dal: `v1.2/m8-b-ai-storage-intelligence` (yerel, commit edilmedi) · Kararlar: D-189–D-196

**Öneri: CONDITIONAL GO.** M8-E'nin kapsamı uygulandı ve odaklı testler geçti. Koşullar şunlar:
1. Uygulamadan başlatılan gerçek bir AI taraması bu turda yapılamadı. Bellek koşulu uygun değildi ve uygulama taramayı `pressure_denied` ile reddetti. Bu madde V-2301 olarak M8-F'ye taşındı.
2. V-2201 (Cursor/Codex için tam gerçek host envanteri) hâlâ bir M8-F yayın şartı.
3. Üretim geçmişi, yetkisiz v5→v6 yükseltmesine bağlı (TD-M8C-01).

## A. Temel durum ve mimari yeniden kullanımı

- **Kabul kaydı.** M8-D kabulü D-189 olarak kaydedildi.
- **Motor değişmedi.** M8-B/C/D motoru aynen kullanıldı: `AIStorageInventoryScanner`, `FileTreeScanner`, `AIStorageReportBuilder`, `AICleanupReviewBuilder`, `AICleanupPlanner`, `AICompatibilityRegistry`, `AIHistorySession` ve `NamespaceIsolation`.
- **Ortak giriş noktası (D-192).** `AIWorkspaceService` CLI ile uygulamanın tek giriş noktası oldu. `storage ai review|plan` ve `history projects register` bu servisi kullanıyor. Çıktı biçimleri değişmedi.
- **Sunum mantığı.** Sunum kuralları `SRMAppCore/AIWorkspacePresentation.swift` içinde toplandı ve birim testleriyle korunuyor.
- **Değişmeyenler.** Şema v6 yalnızca test namespace'inde kullanılıyor. IPC 5 olarak kaldı. MCP'de değişiklik yok. Bağımlılık eklenmedi. M7 executor izin listesi aynı.

## B. Süreçler arası tarama koordinasyonu ve TD-M8B-01

TD-M8B-01 çözüldü (D-190). `ScanAdmission` artık iki katmanlı:
- **Süreç içi bayrak:** aynı süreçte tek tarama.
- **İşletim sistemi kilidi:** `<confstr(_CS_DARWIN_USER_TEMP_DIR)>/loadvian-admission/scan-admission.lock` üzerinde özel, beklemesiz bir `flock`.

Güvenlik özellikleri:
- **Konum sabit.** Yol `TMPDIR`'dan ya da kullanıcı girdisinden alınmaz.
- **Dosyalar özel.** Dizin 0700 ve kullanıcıya ait. Kilit dosyası `O_NOFOLLOW` ile açılır; normal dosya, 0600 ve tek bağlantı olması şart.
- **Atomik.** Kilit sahibi PID'sini dosyaya yazar.
- **Meşgul durumu açık.** Başka bir süreç tararken sonuç `scan_busy_other_process` (holder PID ile) olur. Aynı süreçte `scan_busy_in_process` döner. Hiçbir zaman bekleme veya yeniden deneme yapılmaz.
- **Bayat kilit yok.** Sahip süreç çıkınca, çökünce ya da öldürülünce kilidi çekirdek bırakır. Dosya bilinçli olarak silinmez.
- **Güvensiz konumda kapalı kalır.** Sonuç `scan_admission_unavailable` olur.
- **Host genelinde.** Kilit namespace'e değil host'a bağlı, çünkü korunan bütçe host'un bütçesi. Store izolasyonu değişmedi.
- **Basınç önce kontrol edilir.** Basınç kontrolü kilitten önce yapılır, bu yüzden reddedilen tarama kilidi hiç almaz.

Kilidi şu yollar paylaşır: `storage scan|plan`, `storage ai scan|review|plan`, MCP üzerinden çalışan CLI ve uygulama. Daemon değişmedi ve IPC v6 gerekmedi.

## C. Native navigasyon ve UI

- **Hedef.** Kenar çubuğunda tek bir "AI Workspace / AI Çalışma Alanı" hedefi var (D-191). Monitor grubunda Storage'dan sonra listeleniyor.
- **Kısayollar (D-196).** `Destination` enum'unda son case, bu yüzden ⌘1…⌘0 kısayolları değişmedi.
- **Alt görünümler.** Altı segment var: Genel Bakış, Sağlayıcılar, Büyüme, Projeler, Temizlik İncelemesi, Uyumluluk.
- **Diğer sayfalara entegrasyon.**
  - Overview sayfasında özet kart var; tarama başlatmaz.
  - Storage sayfasında AI Workspace'e bağlantı kartı var.
  - Settings'te salt okunur bir "AI Workspace History" bölümü var.
- **Demo modu.** Bir bildirim gösterir; keşif ya da tarama yapmaz.
- **Tarama yaşam döngüsü.**
  - Durumlar: idle, discovering, scanning, completed, partial, cancelled, busy, pressure_denied, permission_denied, failed.
  - Yalnızca açık bir düğmeyle başlar.
  - İlerleme yüzde değil, girdi sayısı olarak gösterilir (0,4 sn kısıtlamalı).
  - İptal edilebilir.
  - Nesil sayacı eski bir sonucun yenisinin üzerine yazmasını engeller.
  - Sekme değiştirmek tarama başlatmaz.
  - Baskı altında `DeviceMeasurementGate` ve motor kapısı taramayı reddeder.

## D. Sağlayıcı ve envanter görünümleri

- **Genel Bakış.**
  - Kartlarda aile sayısı, kurulu varyantlar, mantıksal, bildirilen ayrılmış ve özel bayt değerleri, korumalı ve bilinmeyen toplamlar var.
  - Aile başına çubuk grafik ve değişiklik yaşı dağılımı var.
  - Taranmamış ya da kısmi değerler "Taranmadı" veya "Kullanılamıyor" olarak gösterilir, hiçbir zaman 0 olarak değil.
- **Sağlayıcılar.**
  - Her varyant için kurulu sürüm, sürüm kanıtı, son doğrulama ve varsayılan yapılandırma gösterilir.
  - Kökler `~/…` biçiminde, paylaşılan ve bir kez sayılan etiketleriyle gösterilir.
  - Kategoriler ve kapsam sınırlamaları da listelenir.

## E. Büyüme geçmişi ve kalıcılık

- **Üretim store'u açılmaz (D-193).** `defaultNamespaceUpgradeAuthorized` false olarak kaldı.
- **Release derlemeleri.** Değişken tanımlı olmayan geliştirme derlemeleri de dahil, geçmiş gerekçesiyle birlikte "Bu sürümde kullanılamaz" olarak gösterilir.
- **Geliştirme derlemesi** (`#if DEBUG`, `LOADVIAN_DEV_AI_HISTORY=1`).
  - İzole test namespace store'u kullanılır: `<per-user temp>/loadvian-ai-dev-state`.
  - Store `NamespaceIsolation` ile doğrulanır ve çevrimdışı açılır.
  - Arayüzde "geliştirme verisi" olarak etiketlenir.
- **Büyüme görünümü.**
  - Kaydet, yeniden yükle ve onaylı sıfırla düğmeleri var.
  - Kayıtlı anlık görüntüler yalnızca nokta olarak çizilir; enterpolasyon çizgisi yok.
  - Pencereler son, 7 gün ve 30 gün; karşılaştırılamayan durumlar nedenleriyle gösterilir.
  - "Yetersiz geçmiş" durumu ve sürüm olayları gösterilir.
- **Gerçek uygulamada bulunan kusur (düzeltildi).**
  - İlk izole yol iki seviyeliydi (`loadvian-ai-dev/state`). `SecureDirectory.ensure` tek seviye oluşturduğu için geçmiş `permission_denied` verdi.
  - Yol tek seviyeye indirildi ve bir regresyon testi eklendi.
  - Ayrıca hata kodları artık yerelleştiriliyor (`operation_disabled`, `usage`, `measurement_unavailable` anahtarları eklendi).
  - Düzeltmeden sonra uygulamada Büyüme sekmesi doğru açıldı.

## F. Proje kaydı ve atama

- **Kayıt formu.** Ad, `NSOpenPanel` ile klasör ve isteğe bağlı sağlayıcı alanları var. Doğrulama `validatedProjectRoot` ile yapılır (yalnızca realpath ve lstat). `/`, ev klasörü ve onun üst dizinleri reddedilir.
- **Liste.** Kökün erişilebilirliği ve atama etiketleri gösterilir. Atama "en fazla olası" diye etiketlenir; "doğrulanmış" hiç üretilmez (Q-055 açık).
- **Kaldırma.** Onay ister ve hiçbir dosyayı silmez. Kökler hiçbir zaman taranmaz.
- **Kullanılabilirlik.** Kayıt yalnızca izole geliştirme namespace'inde mümkün. Release'te geçmişle birlikte kullanılamaz.

## G. Yaş analizi ve temizlik incelemesi

- **Eşik seçimi.** Hazır değerler 30/60/90/180/365 gün; özel değer 1–3650 arası bir stepper ile seçilir.
- **Eşik değişince.** Mevcut tarama tam o eşikle yapılmadıysa "N gün ile tara" gösterilir. Otomatik yeniden tarama yok.
- **İnceleme listesi.**
  - Dört disposition'ın sayıları gösterilir.
  - Liste aile, disposition, sınıf ve "yalnızca eski" filtreleriyle daraltılır.
  - Liste en fazla 200 satır gösterir ve onay kutusu yoktur.
  - Runtime, sağlayıcı varlığı ve çalışma alanı açılır bölümleri var.
- **Plan önizleme kartı (D-194).**
  - `executable: false` ve `executionCapability: disabled` gösterilir.
  - Uygula düğmesi yok.
  - `unsupported` ya da `not_evaluated` hiçbir zaman doğrulanmış sıfır olarak gösterilmez.
- **Seçim.** `isSelectable`, yürütme yetkisi yokken her zaman false döner.

## H. Uyumluluk paneli

- **İçerik.** Her varyant için kök keşfi, meta veri envanteri, sınıflandırma, atama ve temizlik planlaması, durum ve kanıtla birlikte gösterilir.
- **Yürütme satırı.** Her zaman "Bu sürümde yetkilendirilmemiş / Devre dışı" yazar.
- **Sürüm değişikliği.** Bir bildirim gösterilir.
- **Kaynak.** Değerler `AICompatibilityRegistry`'den gelir; arayüz hiçbir değeri yükseltmez. Gerçek uygulamada Claude Code CLI 2.1.337 ve Claude Desktop 19.9903.1 (gömülü 2.1.341 ve 2.1.345) görüldü.

## I. Gizlilik, erişilebilirlik ve yerelleştirme

- **Gizlilik (D-195).**
  - Konumlar `~/…` biçiminde gösterilir; diğer mutlak yollar `…/<son bileşen>` olarak kısaltılır.
  - Oturum kimlikleri, dosya adları, içerik, transcript'ler ve yapılandırma değerleri okunmaz ve gösterilmez.
  - Tanılamada yol yok; yalnızca kod gösterilir.
- **Erişilebilirlik.**
  - Değer kartlarında birleşik etiketler var.
  - Durum etiketlerinde yalnızca renk değil, metin de var.
  - Grafiklerin erişilebilirlik etiketleri var; her inceleme satırı tek bir birleşik erişilebilirlik öğesi.
  - Yıkıcı düğmeler destructive rolünde ve onay diyaloğuyla çalışır.
- **Yerelleştirme.**
  - Yeni anahtarların tamamı EN/TR olarak eklendi (356 + 3).
  - Katalog yalnızca ekleme olarak değişti; mevcut sıra korundu.
  - `testAIWorkspaceKeysAreLocalized` inceleme kodlarını kaynak koddan da çıkarıp kontrol eder.
- **Performans.**
  - Veri modeli toplu ve sınırlı.
  - Dosya başına satır yok.
  - Sürekli tarama yok, polling yok.
  - Geçmiş ve proje yüklemeleri arayüzü bloklamaz.

## J. Gerçek derleme ve test sonuçları

Bellek baskısı WARN seviyesindeydi; derlemeler `-j 2` ile yapıldı.

**Derleme:**
- `swift build -j 2 --product SRMApp`: başarılı. Tek uyarı önceden vardı (`AppModel.swift:533`).
- `swift build -j 2 --build-tests`: başarılı.

**Odaklı testler (tümü 0 hata):**

| Paket / test | Sayı | Kapsadığı brief maddeleri |
|---|---|---|
| `ScanAdmissionTests` | 7 | 1–4 ve 6; gerçek ikinci süreç `/usr/bin/lockf` ile |
| `AIWorkspaceServiceTests` | 3 | 2, 6, 11, 13, 15, 16 |
| `AIWorkspacePresentationTests` | 7 | 5, 7–10, 12–17 |
| `LocalizationCatalogTests` | 5 | 18 |

**Etkilenen mevcut paketler (0 hata):**
- StorageKit: AIStorage, AIHistory, AICleanupReview, ScannerBehaviour, SimulatorAppInventory, ScanAdmission — 76 test.
- StateStore: AIHistoryStoreTests — 9 test.
- SRMCLI: AIStorageCLI, AIHistoryCLI, Phase03CLI, AIWorkspaceService — 23 test.
- SRMAppCoreTests tamamı — 105 test.

Düzeltmeden sonra `AIWorkspacePresentationTests` ve `LocalizationCatalogTests` yeniden çalıştırıldı: 12 test, 0 hata.

**Çalıştırılmayanlar:**
- Tüm hedeflerin tam suite'i.
- SRMDaemonTests ve SRMMCPTests. Daemon ve MCP kodu değişmedi.
- iOS simülatör testi yapılmadı.

## K. Temsilî ekran görüntüleri

Gerçek geliştirme derlemesinden alındı. Görüntüler git tarafından yok sayılan `private/m8-e/` klasöründe.
- **Kullanılan derleme:** Geçici bir paket kullanıldı (`com.onemsoft.labs.loadvian.m8epreview`, ad-hoc imzalı). Kurulu `/Applications/Loadvian.app` ve onun servisi hiç değiştirilmedi.
- **Dosyalar:**
  - `01-overview.jpg`: taranmadı durumu.
  - `02-providers.jpg`
  - `03-growth.jpg`: izole geçmiş, düzeltmeden sonra.
  - `04-projects.jpg`
  - `05-cleanup.jpg`: eşik seçimi ve boş durum.
  - `06-compatibility.jpg`
  - `07-scan-pressure-denied.jpg`
- **Gerçek ile sentetik ayrımı.** Sağlayıcı ve uyumluluk verileri gerçek keşiften geliyor; bu keşif dizin taraması yapmaz. Tarama sonucu, inceleme satırları ve önizleme değerleri gerçek uygulamada gösterilmedi. Bunlar sentetik fixture'larla test edildi.
- **Temizlik.** Uygulama kapatıldı. Geçici paket, tercih dosyası ve izole geçmiş dizini silindi. Yalnızca benim oluşturduğum dosyalar silindi.

## L. Kalan M8-F yayın engelleri

1. **V-2201.** Cursor ve Codex için tam gerçek host envanteri hâlâ gerekli. V-2202 incelendi (§15.9): tam geçişin mümkün olduğunu gösteriyor. Ancak geliştirme derlemesinde tek bir gözlemdi ve kayıtlı yayın kanıtı içermiyor, bu yüzden şartı karşılamıyor.
2. **V-2301.** Uygulamadan başlatılan tam bir gerçek AI taraması gerekli. Bu turda `pressure_denied` alındı ve brief gereği yeniden denenmedi.
3. **TD-M8C-01.** Üretim v5→v6 yükseltmesi için bir yayın kararı ve geri alma notu gerekli.
4. **V-2107.**
5. **Yürütme önkoşulları.** Herhangi bir AI temizlik yürütmesi için önkoşullar ayrı bir kapı olarak belgelendi (§15.10): TD-M7B-01/02/03, TD-M8D-01/02, gerçek aday kanıtı, yetki izolasyonu, kimlik ve yarış koşulu yeniden doğrulaması, önce Trash, kurtarma, öncesi/sonrası doğrulama, bağımsız güvenlik incelemesi.
6. **MCP okuma araçları.** M8-E kapsamında değildi; aday olarak kaydedildi (TD-M8E-01).

Açık kalanlar: Q-053–Q-056, TD-M8C-02/03/04, TD-M8D-03/04, TD-M8E-02.

## M. Öneri

**CONDITIONAL GO.** Kabul kriterleri uygulama ve testler düzeyinde karşılandı:
- Native AI Workspace hedefi var.
- Tarama kabulü bütün yollarda güvenli.
- Ölçülemeyen değerler doğru gösteriliyor.
- Üretim geçişi yetkisiz kaldı.
- Önizleme yürütülemez.
- Seçilebilir bir öğe yok.
- Gerçek sağlayıcı verisi değiştirilmedi.
- Kurulu v1.1 dokunulmadan kaldı.

Koşullar: V-2301 ve V-2201'in M8-F'de kapanması ve üretim geçmişi kararı.

## N. Kaynak ve doküman değişiklikleri

**Yeni dosyalar:**
- `Sources/SRMCLI/AIWorkspaceService.swift`
- `Sources/SRMAppCore/AIWorkspacePresentation.swift`
- `Sources/SRMApp/AIWorkspaceView.swift`
- `Sources/SRMApp/AppModel+AIWorkspace.swift`
- `Tests/StorageKitTests/ScanAdmissionTests.swift`
- `Tests/SRMCLITests/AIWorkspaceServiceTests.swift`
- `Tests/SRMCLITests/TestAdmission.swift`
- `Tests/SRMAppCoreTests/AIWorkspacePresentationTests.swift`
- `docs/phases/m8-e-report.md`

**Değişen dosyalar:**
- `Sources/StorageKit/StorageScanner.swift` (`ScanAdmission`)
- `Sources/StorageKit/AIWorkspace/AIStorageInventory.swift`
- `Sources/SRMCLI/AIReviewCommands.swift`
- `Sources/SRMCLI/AIHistoryCommands.swift`
- `Sources/SRMApp/AppModel.swift`
- `Sources/SRMApp/SRMApp.swift`
- `Sources/SRMApp/OverviewView.swift`
- `Sources/SRMApp/StorageView.swift`
- `Sources/SRMApp/SettingsAboutViews.swift`
- `Sources/SRMApp/Resources/Localizable.xcstrings`
- `LocalizationCatalogTests`
- Mevcut StorageKit ve CLI testlerinin `setUp`'ları (test izolasyonu için `isolateForUnitTests`)

**Dokümanlar:**
- `docs/ai-workspace-intelligence.md` §15
- `docs/decision-log.md` (D-189–D-196)
- `docs/roadmap.md`
- `docs/product-backlog.md` (TD-M8B-01 kapandı; TD-M8E-01/02 ve V-2301 eklendi; V-2201 notu)
- `docs/open-questions.md` (Q-055 notu)
- `docs/app.md`
- `docs/cli.md`
- `CLAUDE.md`

**Yapılmayanlar:** Commit, push, merge, tag, yayın ve kurulum yapılmadı. M8-F başlatılmadı.
