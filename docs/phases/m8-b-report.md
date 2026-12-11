# M8-B Raporu: AI Storage Intelligence Engine (Loadvian v1.2)

Tarih: 2026-12-11 · Durum: **uygulandı, PO kabulü bekleniyor** · Kararlar: D-171–D-175 · Teknik doküman: `docs/ai-workspace-intelligence.md` §12

## A. Baseline ve dal izolasyonu

- Başlangıç: `v1.1/m7-d-integration-release` @ `3b035e2` (PR #1'in head'i; PR açık ve bu çalışmada dokunulmadı, origin'deki dal hâlâ `3b035e2`).
- Yeni yerel dal: `v1.2/m8-b-ai-storage-intelligence` (`3b035e2`'den, upstream yok, commit yok).
- M8-A'nın commit edilmemiş dokümanları (7 dosya) yeni dala taşındı ve korundu. Hiçbir çalışma silinmedi veya resetlenmedi.

## B. Uygulama

**Değiştirilen mevcut modüller:**
- `FileTreeScanner`: isteğe bağlı `ScanIdentityContext` (iç içe köklerin kimliğe göre dışlanması, kökler arası ortak hard-link defteri) ve `rootFilesAsGroups` eklendi. Varsayılan davranış değişmedi.
- `StorageScanner`: süreç başına tek detaylı tarama için `ScanAdmission` eklendi.
- `SRMCLI`: komutlar, `--provider` seçeneği ve yardım metni eklendi. `StorageEnvironment` yalnızca iki ortam değişkenini okuyabiliyor.

**Yeni soyutlamalar (`StorageKit/AIWorkspace/`):**
- `AIProviders`: aileler, varyantlar ve kök spesifikasyonu.
- `AIRootCatalog`: 26 sabit kök, dizin ve tek dosya.
- `AIRootPolicy`: çözümleme, normalizasyon ve override değerlendirmesi.
- `AIArtifactClassification`: P0–P6/PX sınıfları.
- `AIProviderDiscovery`: kurulum ve sürüm keşfi.
- `AIProviderCompatibility`: yetenek bazlı uyumluluk kaydı.
- `AIStorageInventory`: tarayıcı aktörü, rapor modeli ve saf rapor oluşturucu.

**Yeniden kullanılanlar:**
- `FileTreeScanner`: descriptor-relative gezinme, `O_NOFOLLOW_ANY`, mount sınırı, bütçe, private size.
- `ScanPolicy` basınç kapısı.
- `StorageInventoryBuilder.measurement/completeness` (reclaimable alanı kaldırıldı).
- `Measured`, `ScanCompleteness`.
- CLI zarfı ve `Render`.

**Sağlayıcı desteği:**
- Claude Code CLI, Claude Desktop, Cursor IDE.
- Codex CLI: ChatGPT.app içine gömülü olanı keşfediliyor. PATH'te olmayabilir; bağımsız kurulum sadece varlık kontrolüyle bulunuyor ve asla çalıştırılmıyor.
- Codex Desktop: ChatGPT.app, `com.openai.codex`.
- Hiçbir sağlayıcı başlatılmıyor.

**Kök politikası (D-168, D-172):**
- Kökler sabit ve home-relative. Kullanıcının verdiği bir kök yok.
- Her kök yalnızca `metadata-inventory` işlemine yetkili.
- Bir kök taranmadan önce şunlar kontrol ediliyor: `lstat` ile doğru tür, symlink olmaması, `realpath` sonucunun beklenen yolla aynı olması.
- `CLAUDE_CONFIG_DIR` ve `CODEX_HOME` yalnızca durum olarak raporlanıyor. Değerleri gösterilmiyor; kök eklemiyor ve tarama yetkisi vermiyor.

## C. Güvenlik

- **Koruma:** Tüm disposition'lar `protected`. P4 atayan kural yok. Bilinmeyen veya test edilmemiş sürümde P4/P5/P6, PX'e yükseltiliyor (konservatif mod).
- **Bayt semantiği (D-174):** `protectedAllocatedBytes` disposition'dan türetiliyor (P5/P6/PX dahil). `candidateBytes` "unavailable / unsupported", asla 0 değil. Cleanup: `capability: unsupported`, `evaluation: not_evaluated`.
- **Cleanup izolasyonu (D-173):** AI kökleri ve kategorileri ayrı tipler. `StorageRoot` hâlâ yalnızca `~/Library`. M7-B planner ve executor bunları tüketemez. Cleanup allow-list'leri genişlemedi.
- **Gizlilik:** Raporda yalnızca kök id'leri, `~/…` konumları, kategori id'leri ve sayılar var. Ham dosya adı, oturum id'si, workspace hash'i, override değeri veya içerik yok.
- **Okunmayanlar:** Dosya içeriği okunmuyor, hash alınmıyor, SQLite sorgulanmıyor, kopyalama yapılmıyor. Process bilgisi hiç okunmuyor.
- **Okunanlar:** yalnızca `Info.plist`, Codex paket manifestinin `version` alanı, launcher link hedefi ve sürüm adlı dizin isimleri (≤256 KiB, `O_NOFOLLOW_ANY`).
- **Gerçek çıktı denetimi:** Gerçek host JSON'unda mutlak kullanıcı yolu sayısı 0.
- **TD-M8A-01:** AI envanteri için çözüldü (duplicate kök, iç içe kökte kimlik dışlama, ortak hard-link defteri). M8-A'daki symlink çift sayımı fixture ile düzeltildi.
- **TD-M8A-02:** Kısmen ele alındı. AI envanteri process okumuyor ve HostIntelKit yalnızca executable adını kullanıyor. Açık kalan: daemon'un simülatör gözlemi `KERN_PROCARGS2` argümanlarını bellekte okuyor. Bu, ayrı bir inceleme olarak backlog'da.

## D. Gerçek host envanteri (tek, sınırlı çalışma)

- **Ortam:** macOS 27.2.1, Mac16,1, 16 GiB, debug build (kurulu değil). Basınç başlangıçta normaldi.
- **İlk deneme reddedildi:** Basınç WARN'dayken taramayı başlatmayı denedim. Tarama traversal'a hiç başlamadan reddedildi (exit 75), yani güvenlik kapısı çalıştı.
- **Asıl çalışma güvenli biçimde yarıda durdu:** Basınç normale dönünce tek gerçek çalışmayı yaptım. Tarama sırasında basınç tekrar WARN'a çıktı (eşzamanlı geliştirme yükü) ve tarama kendini `pressure_unsafe` ile durdurdu. Sonuç **partial**, exit 1.

**Bulunan sürümler** (hepsi kayıttaki tam sürümlerle eşleşti):

| Varyant | Sürüm |
|---|---|
| Claude Code CLI | 2.1.337 |
| Claude Desktop | 19.9903.1 (runtime'lar 2.1.341, 2.1.345) |
| Cursor | 3.34.8 |
| Codex CLI | 0.177.0-alpha.2.1 (gömülü) |
| Codex Desktop | 26.1209.21633 |

Override'ların tamamı `not_set`, effective configuration `default`.

| Aile | Durum | Allocated | Logical | Dosya | M8-A |
|---|---|---|---|---|---|
| Claude (CLI + Desktop) | **complete** | 18,96 GiB | 19,10 GiB | 17 838 | 18,94 GiB (5,55 + 13,39), 17 812 dosya |
| Cursor | partial (`pressure_unsafe`) | unavailable | unavailable | 73 515 sayıldı (eksik) | 38,99 GiB |
| Codex | partial (`not_started`) | unavailable | unavailable | 0 | 3,14 GiB |
| Toplam | partial | unavailable | unavailable | — | 61,1 GiB |

- **Claude sınıf dağılımı (allocated):** P0 0,02 · P1 5,06 · P2 0,10 · P3 13,47 · P5 0,04 · P6 ~0 · PX 0,27 GiB.
- Protected = 18,96 GiB, yani allocated toplamının tamamı. Konservatif mod devreye girmedi.
- **Cursor:** Ara kategori değerleri tamamlanmadığı için toplam olarak sunulmuyor.
- **Kaynak kullanımı:** 99 848 girdi, 9,9 s gerçek süre (0,33 s user / 2,73 s sys), max RSS 11,7 MiB, peak footprint 5,4 MiB. M8-A Python probe'u 201 027 girdi için 12,9 s ve 17 MiB kullanmıştı.
- **Gerçek çalışmanın bulduğu iki hata** (düzeltildi, regresyon testleri eklendi):
  1. Özet süre kümülatif toplanıyordu (40,8 s gösteriyordu). Artık her kök kendi süresini raporluyor.
  2. Hiç taranmamış bir ailenin protected/PX değeri 0 görünüyordu. Artık "unavailable".
- **Ölçüm sınırları:**
  - APFS clone'lar her referans için ayrı sayılıyor; allocated, geri kazanılabilir alan değil.
  - Hard-link'li dosyalar yüzünden Claude'un private size değeri "unavailable".
  - Benzersiz fiziksel kullanım bilinemez.
  - Tam bir traversal, tüm konumların bilindiğini kanıtlamaz.
- **Uyumluluk kaydına etkisi:** Claude Code CLI ve Claude Desktop'un `metadataInventory` durumu, yalnızca tam sürümleri için `verified` yapıldı. Cursor ve Codex, tam bir gerçek çalışma olmadığı için `partiallyVerified` kaldı. Yeniden çalıştırmak ayrı onay ister.

## E. CLI kullanımı

```sh
loadvian storage ai providers [--provider claude|cursor|codex]... [--json]
loadvian storage ai scan [--provider claude|cursor|codex]... [--max-duration <1-600>] [--max-entries <1000-5000000>] [--json]
```

- `providers` taramasız çalışır; basınç yüksekken de güvenlidir.
- `scan` yalnızca normal basınçta çalışır ve süreç başına tek detaylı tarama yapılabilir.
- Çıkış kodları: 0 tam, 1 partial, 64 kullanım hatası, 75 basınç veya meşgul nedeniyle red.
- `--json` mevcut Envelope biçimini kullanır: `providers`, `roots`, `categories`, `families`, `totals`, `cleanup`, `uncertainty`.

Örnek (sanitize):

```
VARIANT          STATUS     VERSIONS                                   INVENTORY          CLASSIFICATION     CONFIG
Claude Code CLI  installed  2.1.337 (native-launcher)                  verified           partiallyVerified  default
Codex CLI        installed  0.177.0-alpha.2.1 (embedded-cli)           partiallyVerified  partiallyVerified  default
...
Cleanup: unsupported (not_evaluated); candidate bytes: not evaluated
```

## F. Doğrulama

- **Derleme:** `swift build -j 2 --build-tests` temiz. Yeni dosyalarda uyarı yok.
- **Odaklı testler:**
  - `AIStorageTests`: 19/19 geçti.
  - `AIStorageCLITests`: 3/3 geçti.
  - İstenen 16 durumun tamamı kapsandı: keşif, eksik sağlayıcı/sürüm, kök çözümleme, güvensiz override, tek dosya kökü, duplicate/iç içe, paylaşılan kök, hard-link, symlink/mount, disposition, P5/P6/PX dahil protected, bilinmeyen sürüm, cleanup izolasyonu, partial/eksik metrik, iptal/bütçe/admission ve gizli CLI çıktısı.
  - Ek testler: sürelerin kümülatif olmaması ve taranmamış ailenin "unavailable" olması.
- **Regresyon:** `StorageKitTests` + `Phase03CLITests` + `CommandLineTests` paralel çalıştırıldı: 137 test, exit 0. Son iki düzeltme yalnızca AI dosyalarına dokunduğu için sonrasında sadece AI testlerini yeniden çalıştırdım.
- **Atlanan:** Tam test paketi çalıştırılmadı (D-074). iOS simülatör testi yok.
- **Kalan sınırlar:**
  - Cursor ve Codex için tam bir gerçek host ölçümü yok.
  - Süreçler arası tarama koordinasyonu yok (TD-M8B-01, IPC değişikliği gerektiriyor).
  - Bağımsız Codex CLI'ın sürümü "unknown" (TD-M8B-02).
  - Q-053–Q-056 açık.

## G. Karar önerisi

**CONDITIONAL GO (M8-B kabulü için).** Engine, güvenlik sınırları ve testler hazır. Tek koşul, Cursor ve Codex için tek bir sınırlı gerçek host taramasının normal basınçta tamamlanması. Bu tarama için ayrı onayın gerekiyor; örnek komut: `loadvian storage ai scan --provider cursor --provider codex`. Başarılı olursa bu iki aile, tam sürümleri için `verified` yapılabilir. M8-C, M8-D ve M8-E başlatılmadı.

## H. Değişiklik özeti

- **Kaynak (yeni):**
  - `Sources/StorageKit/AIWorkspace/` (7 dosya)
  - `Sources/SRMCLI/AIStorageCommands.swift`
  - `Tests/StorageKitTests/AIStorageTests.swift`
  - `Tests/SRMCLITests/AIStorageCLITests.swift`
- **Kaynak (değişen):**
  - `FileTreeScanner.swift`
  - `StorageScanner.swift`
  - `CommandLine.swift`
  - `StorageEnvironment.swift`
- **Dokümantasyon:**
  - `ai-workspace-intelligence.md` (§12 eklendi; §5–6 düzeltildi)
  - `decision-log.md` (D-171–D-175)
  - `product-backlog.md` (TD-M8A-01/02 durumu, TD-M8B-01/02; TD-M7B-01/02/03 ve V-2107 korundu)
  - `open-questions.md` (Q-053–Q-056 açık)
  - `roadmap.md`
  - `CLAUDE.md`
  - bu rapor
- **Değişmeyenler:**
  - Schema v5, IPC protokol 5, MCP araçları.
  - Kurulu uygulama: `/Applications/Loadvian.app` 1.1.0, dokunulmadı.
  - Production cleanup kapalı.
- **Git:** Commit, push, tag ve PR değişikliği yok. Çalışılan dal yerel `v1.2/m8-b-ai-storage-intelligence`.
- **Simülatör:** Çalışma öncesinden açık olan bir simülatör vardı; dokunulmadı. Ben hiçbir simülatör açmadım.

## M8-B Final Acceptance kapanışı (2026-12-11)

PO kararı: M8-B **koşullu kabul**. Cursor ve Codex için en fazla bir ek, sınırlı, yalnızca metadata okuyan gerçek tarama yetkilendirildi.

- **Cursor ve Codex taraması ertelendi, hiç çalıştırılmadı.**
  - Bellek basıncını 21:41–22:06 (yerel saat) arasında 25 dakika boyunca izledim. Basınç en az 30 saniye kesintisiz normal kalmadı; çoğunlukla WARN (2) seviyesindeydi.
  - Bu yüzden `loadvian storage ai scan --provider cursor --provider codex --json` çalıştırılmadı. Hiçbir ölçüm üretilmedi ve sonuç uydurulmadı.
  - Basınç korumaları, bütçeler ve diğer çalışan işler (HayırMatik, AI ajanları, simülatörler) değiştirilmedi.
  - Yetkilendirilen tek tarama hakkı kullanılmadı ve hâlâ duruyor.
- **Kurulu sürümler** (keşif, tarama değil): Cursor 3.34.8, Codex CLI 0.177.0-alpha.2.1 (ChatGPT.app içinde gömülü), Codex Desktop 26.1209.21633.
- **Ölçüm durumu:**
  - Cursor ve Codex için tam ölçüm yok; logical, allocated ve protected toplamları "unavailable".
  - Son tam referans M8-A probe'u: Cursor 38,99 GiB, Codex 3,14 GiB. Bu değerler native engine ölçümü değil.
  - Claude ölçümü (18,96 GiB, complete) yeniden çalıştırılmadı.
- **Effective configuration netleştirmesi:**
  - `effectiveConfiguration` alanı `assumedConfiguration` olarak yeniden adlandırıldı. Değerleri: `assumed_default` veya `unknown`.
  - İki yeni alan eklendi: `configurationEvidence: loadvian-process-environment-only` ve `runningProviderConfiguration: not_verified`.
  - Metin çıktısındaki sütun `ASSUMED CONFIG` oldu ve altına bir uyarı satırı eklendi.
  - Bu değer çalışan sağlayıcıların gerçek ayarlarının kanıtı değildir.
  - Doğrulama: ilgili 3 CLI testi geçti.
- **Kök kataloğu (28 → 26):**
  - Hiçbir kök birleştirilmedi veya normalize edilerek düşürülmedi.
  - M8-A'da boş bulunan 3 Claude kökü bilinçli olarak dışarıda bırakıldı: `~/.local/state/claude`, `~/.cache/claude`, `~/Library/Caches/claude-hostloop-plugins`.
  - M8-A probe'unun kapsamadığı Codex `HTTPStorages/com.openai.codex.binarycookies` dosyası P0 olarak eklendi.
  - Ayrıntı: `docs/ai-workspace-intelligence.md` §12.7. Allow-list genişletilmedi.
- **Uyumluluk durumu (yetenek bazlı):**
  - `metadataInventory`: Claude Code CLI 2.1.337 ve Claude Desktop 19.9903.1 için `verified`. Cursor, Codex CLI ve Codex Desktop için `partiallyVerified` kaldı, çünkü tamamlanmış bir native tarama yok.
  - Classification: tüm varyantlarda `partiallyVerified`.
  - Attribution ve cleanup planning: tüm varyantlarda `unsupported`.
- **Açık kalan teknik borçlar:**
  - TD-M8A-02, TD-M8B-02, TD-M7B-01/02/03, V-2107, Q-053–Q-056.
  - TD-M8B-01: M8-E'deki native UI entegrasyonundan önce değerlendirilecek. IPC v6 uygulanmadı.
- **Öneri: CONDITIONAL GO.** Tek açık koşul, normal basınçta Cursor ve Codex için tamamlanmış tek bir taramanın yapılması. Bu tarama için yetki kullanılmadı ve hâlâ geçerli.
- **Değişmeyenler:**
  - Schema v5, IPC v5.
  - Production cleanup kapalı.
  - Kurulu v1.1.0'a dokunulmadı.
  - Commit, push, tag ve merge yapılmadı.
  - M8-C başlatılmadı.
