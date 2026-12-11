# M8-D Raporu: Safe Cleanup Intelligence (Loadvian v1.2)

Tarih: 2026-12-11 · Dal: `v1.2/m8-b-ai-storage-intelligence` (commit edilmedi) · Kararlar: D-182–D-188

## L. Öneri: **CONDITIONAL GO** (M8-D kabulü için)

M8-D hedeflerinin tamamı sağlandı: tespit, inceleme, yürütülemez plan ve sentetik önce/sonra doğrulama ayrı katmanlar olarak çalışıyor. Koşullar şunlar:

1. Gerçek sağlayıcılarda **sıfır doğrulanmış aday** var. Kanıt yetersiz olduğu için bu sonuç bilinçli; aday üretmek için kurallar gevşetilmedi.
2. V-2201 hâlâ bir M8-F yayın şartı. Bu turdaki tek gerçek host incelemesi (V-2202) bu şartın yerine geçmez.
3. Gerçek temizlik yürütmesi yetkisiz. TD-M7B-01/02/03 ve TD-M8D-01/02 açık.

## A. Temel durum ve mimari yeniden kullanımı

Korunanlar:
- M8-A/B/C uygulaması ve D-166.
- D-176–D-181 kararları.
- Kurulu v1.1.0 ve üretim StateStore v5 (`defaultNamespaceUpgradeAuthorized = false`). Üretim deposu açılmadı.
- Geliştirme şeması v6 ve IPC v5.
- PR #1.
- V-2107 ve V-2201.
- Tüm TD ve Q kayıtları.

Mimari kararlar:
- **Yeniden kullanılan altyapı:** `FileTreeScanner` (descriptor tabanlı, `O_NOFOLLOW_ANY`, mount sınırı geçmez, hard-link tekilleştirme), `ScanBudget`, basınç kapısı, `ScanAdmission`, iptal, M8-B kök kataloğu, sınıflandırıcı, uyumluluk kaydı, M8-C yaş referansı ve atıf motoru, `AIByteDelta`.
- **Bilerek yeniden kullanılmayanlar:** M7 `CleanupPlanner` ve executor yalnızca `StorageRoot`/`StorageCategory` üzerinde çalışıyor. AI köklerini bunlara bağlamak executor'un erişimini genişletirdi (D-173). Bu yüzden AI önizlemesi ayrı bir tip (D-186).
- **Değişmeyenler:** M7 executor izin listesi (`CleanupOperation`) değişmedi. AI kökleri hâlâ yalnızca `metadata-inventory` yetkisi veriyor.
- **Ayrı yetkilendirmeler:** Envanter, planlama ve yürütme yetkileri birbirinden ayrı tutuldu.

## B. Eski artefakt tespiti ve yaş filtresi (D-183, D-184)

- **Eşik seçeneği:** `--older-than N` 1–3650 gün arası değer alır. Hazır seçenekler 30/60/90/180/365, varsayılan 90.
- **Kesinlik:** "Daha eski" `floor((referans − mtime)/86400) > N` demek. Her dosya için aynı sınırlı taramada sayılır; histogram kovalarından türetilmez. Bu yüzden 60 gün gibi kovalarla hizalanmayan eşikler de kesin.
- **Belirsiz zaman damgaları:** Gelecek tarihli, eksik ya da geçersiz zaman damgaları `uncertain` olarak kalır; ne eski ne yeni sayılır.
- **"Tamamen eski" koşulu:** Bir kapsam yalnızca yeni ya da belirsiz dosyası yoksa ve en yeni girdisi (dizinler dahil) eşikten eskiyse "tamamen eski" sayılır.
- **Bulgular tanımlayıcıdır:** `not_modified_within_selected_interval` gibi bulgular yetki vermez. İnceleme gerektiren kapsamlarda `age_alone_is_insufficient` gerekçesi eklenir.
- **Sınırlar:** Erişim zamanı kullanılmaz ve son kullanım iddia edilmez. Örtük ikinci tarama yok.

## C. Runtime sürümleri ve sağlayıcı kalıntıları (D-188)

**Claude CLI derlemeleri (`~/.local/share/claude/versions`):**
- Yalnızca dizin listesi ve `lstat` kullanılır; derlemeler hiç çalıştırılmaz.
- Launcher hedefi `protected`.
- Diğer derlemeler `review_required`. Gerekçeleri: referans çözülemiyor, çalışan oturumlar gözlenemiyor, saklamayı sağlayıcı yönetiyor.
- En yeni ikinin dışında kalanlar `potentially_unreferenced_runtime` olarak işaretlenir. Kanıt: resmi kurulum dokümanına göre installer en yeni iki sürümü, launcher hedefini ve çalışan oturumların sürümlerini kendisi saklar.

**Claude Desktop gömülü derlemeleri (`claude-code`, `claude-code-vm`):**
- Yalnızca adları okunur ve `review_required` olarak raporlanır.
- CLI ile Desktop farklı derlemeler kullanabildiği için `differs_from_cli_launcher_target` bulgusu eklenir.

**Sağlayıcı varlığı:**
- Ayrılan durumlar: kurulu, sürümü bilinmiyor, kurulum tespit edilmedi, kurulum olmadan kalan veri, kurulu başka bir varyantla paylaşılan veri.
- "Tespit edilmedi" hiçbir zaman "kaldırıldı" anlamına gelmez. Örneğin yalnızca native Claude launcher kontrol ediliyor.
- P0–P3 içeren kalıntı veri `protected` kalır. Gerekçe: `absence_is_not_deletion_authorization`.

## D. Yetim çalışma alanı gözlemleri

- M8-C atfı seçilen eşikle yeniden kullanılır.
- Kayıtlı projeler ve atanamamış aile verisi her zaman `review_required`. Gerekçeleri:
  - `attribution_is_probable_at_most`
  - `missing_path_is_not_abandonment`
  - `unattributed_is_not_orphaned`
- Kodlama çakışmaları ayrıca raporlanır.
- Hiçbir transcript, veritabanı, `workspace.json`, `threads.cwd`, rollout dosyası ya da proje kaynağı okunmadı.

## E. Sağlayıcıya özel kanıtlar ve sınırlamalar (D-185)

Kaynaklar, 2026-12-11'de okunan resmi Claude Code dokümanları:
- https://code.claude.com/docs/en/claude-directory
- https://code.claude.com/docs/en/setup

| Kural | Belgelenen davranış | Neden yalnızca inceleme |
|---|---|---|
| `~/.claude/debug` | "Nothing user-facing"; `cleanupPeriodDays` (varsayılan 30) sonrası sağlayıcı kendisi siler | Saklamayı sağlayıcı yönetiyor; `~/.claude` dizinine Claude Desktop'ın doğrulanmamış derlemeleri de yazıyor; aktif kullanım süreç incelemesi olmadan belirlenemiyor |
| `~/.claude/shell-snapshots` | Temiz çıkışta silinir, çökme kalıntılarını sweep temizler | Yukarıdakiyle aynı |
| `~/.claude/cache`, `stats-cache.json` | Yalnızca `cache/changelog.md` belgelenmiş; `stats-cache.json` `/usage` toplamlarını tutuyor | Kapsam tam belgelenmemiş, veri kaybı mümkün |
| `~/.local/share/claude/versions` | Installer en yeni iki sürümü, launcher hedefini ve çalışan oturumların sürümlerini saklar | Saklamayı sağlayıcı yönetiyor, referanslar çözülemiyor |

Diğer sağlayıcılar:
- Cursor ve Codex için kural yok. Kurulu sürümler için resmi bir "yeniden üretilebilir" ya da "atılabilir" belge bulunmuyor. Q-053 ve Q-054 açık; brief gereği geniş araştırma tekrarlanmadı.
- Claude Desktop logları için de belge yok.
- Dizin adı (cache, logs, tmp) hiçbir zaman kanıt sayılmadı.

## F. Doğrulanmış aday kuralları ve yalnızca inceleme sınıfları

Bir aday için aşağıdakilerin hepsi gerekir:
- (kök, kategori) için aday-uygun bir kural.
- Kökün her yazarı kurulu ve sürümü kuralın doğrulanmış listesinde. Paylaşımlı kökte tüm yazarlar değerlendirilir.
- Muhafazakâr olmayan sınıflandırma.
- Çözümlenmiş, iç içe olmayan bir kök ve `(dev, ino)` kimliği.
- Tam ölçüm: taşma ve `<other>` gruplaması yok.
- Sembolik link, hard link, mount geçişi ya da doğrulanamamış girdi yok.
- Eşik kuralın minimumuna eşit ya da büyük ve kapsam tamamen eski.
- Belgelenmiş yeniden üretilebilirlik.
- Kuralın kanıtladığı aktif kullanım durumu.
- Korunan alt girdi kuralı yok (korunan alt girdi üst kapsamı `protected` yapar).

Dispozisyon eşlemesi:
- P0–P3 → `protected`.
- PX → `unknown`.
- P4–P6 → yukarıdaki koşulların hepsi sağlanmadıkça `review_required`.
- Bilinmeyen ya da test edilmemiş sürüm sınıflandırmayı muhafazakâr yapar (PX). Bu durumda kural hiç devreye girmez.

## G. Yürütülemez temizlik planlaması (D-186)

`storage ai plan` komutu `AICleanupPlanPreview` üretir:
- Yalnızca doğrulanmış adayları içerir.
- Plan kimliği deterministiktir ve 15 dakika sonra geçerliliğini yitirir.
- `executable: false` ve `executionCapability: disabled` değerleri decode sırasında zorla uygulanır.
- Kural kataloğu, kök kataloğu ya da yazar sürümleri değişirse plan bayatlamış sayılır.
- İçerik: hariç tutulanların dispozisyona göre sayımı, koruma gerekçeleri, tahmini etkiler, ölçüm belirsizliği ve `synthetic` bayrağı.

Tahmin durumları:
- `not_evaluated`: tarama yok.
- `unsupported`: aday-uygun kural yok. Gerçek host'ta sonuç bu.
- `partial`: aday kuralı olan bir kök tam ölçülemedi.
- `evaluated`: yalnızca adayların toplamı; sıfır geçerli bir değer.

Yürütmeye karşı kapalı tutulan yollar:
- Plan kalıcı olarak saklanmaz.
- Apply ya da force komutu yok; IPC ve MCP değişmedi.
- Onay defteri AI `.item` hedefine onay vermez (`identityMismatch`).
- Sahte bir onayı da executor reddeder (`not_executable`).

## H. Önce/sonra doğrulama modeli (D-187)

`AICleanupVerification` modelinin içeriği:
- Plan kimliği ve mod (Çöp Kutusu ya da kalıcı).
- Önceki ve sonraki ölçüm; mantıksal, ayrılan ve birim boş alan farkları; tamlık bilgisi; eşzamanlı disk etkinliği belirsizliği.
- Sonuç değerleri: `scope_reduced`, `scope_reduced_space_pending_trash`, `no_change`, `scope_grew`, `not_verifiable`.

Fiziksel kazanç hiçbir zaman iddia edilmez. Çöp Kutusu modunda değer `none_until_trash_emptied`, kalıcı modda `not_established` olur. Model yalnızca sentetik değerlerle doğrulandı; gerçek bir işlem ya da denetim kaydı yok.

## I. Güvenlik ve gizlilik sınırları

- Hiçbir sağlayıcı verisi değiştirilmedi, taşınmadı ya da silinmedi.
- Hiçbir derleme çalıştırılmadı. Veritabanlarına dokunulmadı; compaction ya da vacuum yapılmadı.
- Varsayılan çıktıda ham dosya adı, oturum kimliği ya da mutlak yol yok. CLI gizlilik testleriyle ve gerçek host çıktısında ev dizini yolunun bulunmadığı doğrulandı.
- Zamanlanmış tarama, izleyici ya da arka plan servisi yok.
- Sentetik kurallar yalnızca testlerde var; üretim yolu yalnızca depo kataloğunu kullanıyor.
- Simülatör kullanılmadı; açık simülatör sayısı 0.
- Hiçbir süreç durdurulmadı; HayırMatik çalışmasına dokunulmadı.

## J. Gerçek build ve test sonuçları

| Kontrol | Sonuç |
|---|---|
| `swift build -j 2 --build-tests` | Başarılı. Yeni uyarı yok; `AppModel.swift:514` uyarısı önceden vardı. |
| StorageKitTests | 155 test: 154 geçti, 1 atlandı (önceden var olan opt-in performans testi). Bunların 16'sı yeni `AICleanupReviewTests`. |
| SRMCLITests | 59 geçti; 2'si yeni (review/plan ayrıştırma ve gizlilik, basınçta ret). |
| SRMAppCoreTests `CleanupExecutorTests` | 18 geçti; 1'i yeni (AI kapsamı yürütülemez). |
| `git diff --check` | Temiz |

Sentetik testler brief'teki 19 maddenin tamamını kapsıyor.

Gerçek host (V-2202): Basınç normaldeyken tek bir sınırlı `storage ai review` çalıştırıldı (90 gün). Sonuçlar:
- Üç aile de tam tarandı.
- 70 artefakt kapsamı: 38 `protected`, 25 `unknown`, 7 `review_required`.
- Runtime, sağlayıcı ve çalışma alanı gözlemleriyle birlikte toplam 82 gözlem: 44 `protected`, 25 `unknown`, 13 `review_required`. Ek `review_required` gözlemler: 3 Desktop runtime ve 3 atanamamış çalışma alanı.
- Doğrulanmış aday 0; tahmin `unsupported`.
- CLI derlemesi 2.1.337 launcher hedefi olduğu için `protected`. Desktop derlemeleri 2.1.341 ve 2.1.345 `review_required`.
- Beş varyantın beşi de kurulu.

Bu sonuç tek bir gözlemdir; V-2201'i karşılamaz.

Çalıştırılmayanlar: tam test paketi, StateStore testleri (M8-D'de değişiklik yok), MCP testleri, benchmark'lar, simülatörler.

## K. Ertelenen doğrulamalar ve teknik borç

Açık kalanlar:
- **M8-F şartları:** V-2201 ve V-2107.
- **Teknik borç:** TD-M7B-01/02/03, TD-M8A-02, TD-M8B-01/02 (TD-M8B-01 bir M8-E önkoşulu), TD-M8C-01–04.
- **Açık sorular:** Q-053–Q-056.

Yeni kayıtlar:
- **TD-M8D-01:** İzin verilen kanıtlarla aktif kullanım gözlenemiyor.
- **TD-M8D-02:** Her sağlayıcı sürümünde paylaşımlı kök yazar sürümlerinin yeniden doğrulanması gerekiyor.
- **TD-M8D-03:** Desktop gömülü derlemelerinin boyutu ayrı ayrı ölçülmüyor.
- **TD-M8D-04:** Cursor ve Codex için kural kanıtı yok.

Backlog eşlemesi:
- **Uygulandı:** S-2210–S-2216 ve S-2219. Bunların hepsi yalnızca inceleme düzeyinde; S-2216 sıfır gerçek adayla yürütülemez bir önizleme.
- **Model sentetik:** S-2218.
- **Ertelendi:** S-2217 (yetkili yürütme).

## M. Kaynak ve dokümantasyon değişiklikleri

**Yeni dosyalar:**
- `Sources/StorageKit/AIWorkspace/AICleanupRules.swift`
- `Sources/StorageKit/AIWorkspace/AICleanupReview.swift`
- `Sources/StorageKit/AIWorkspace/AICleanupPlanning.swift`
- `Sources/SRMCLI/AIReviewCommands.swift`
- `Tests/StorageKitTests/AICleanupReviewTests.swift`

**Değişen dosyalar:**
- `AIAgeDistribution.swift`: eşik sayımı eklendi.
- `FileTreeScanner.swift` ve `AIStorageInventory.swift`: `ageThresholdDays` parametresi eklendi.
- `AIProviderCompatibility.swift`: yalnızca bir sınırlama metni değişti.
- `CommandLine.swift`: `review`/`plan` komutları ve `--older-than` seçeneği.
- `AIStorageCLITests.swift` ve `CleanupExecutorTests.swift`: yeni testler.

**Dokümanlar:**
- `docs/ai-workspace-intelligence.md` (§14)
- `docs/decision-log.md` (D-182–D-188)
- `docs/roadmap.md`
- `docs/product-backlog.md`
- `docs/open-questions.md`
- `docs/cli.md`
- `CLAUDE.md`

**Değişmeyenler:** Şema, IPC, MCP ve uygulama arayüzü.

Commit, push, tag, merge, kurulum ya da yayın yapılmadı. M8-E başlatılmadı.
