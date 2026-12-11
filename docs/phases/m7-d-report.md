# M7-D — v1.1 Entegrasyon ve Sürüm Adayı · Rapor

Tarih: 2026-12-11 · Kararlar: D-160–D-165 · Durum: **M7 GELİŞTİRME TAMAMLANDI — YEREL GÜNLÜK KULLANIMA HAZIR** (D-166). v1.1.0 notarize edildi, referans Mac'e kuruldu ve kabul edildi; genel yayın ayrı PO onayı bekliyor

## 1. Dal ve soy ağacı

- Dal: `v1.1/m7-d-integration-release`, `e05cde9` (M7-C) üzerinden açıldı; `5288409e981b9c365a91f4a7633aba2b59714c44` (M7-B.2) `--no-ff` ile birleştirildi.
- Entegrasyon commit'i: **`cd0e66b8a2eed29a083a8e4285473a972bcefd01`** (birleştirme; ebeveynler `e05cde9`, `5288409`). Bu raporun doküman commit'i onun üstündedir ve kaynak kodu değiştirmez.
- Doğrulandı: `dbe1b96` iki dalın da atası; `v1.0.0` (`1796018a…`) `dbe1b96`'nın atası; dal uçları verilen SHA'larla aynı. Push, etiket, yayın yok.

## 2. Çakışma çözümleri

- Tek metin çakışması `docs/decision-log.md`: M7-C'nin D-143–D-148'i ve M7-B.1/B.2'nin D-150–D-159'u sırasıyla korundu; D-149 kullanılmadı. Hiçbir dosya bir daldan körü körüne alınmadı.
- Otomatik birleşen ortak dosyalar tek tek incelendi: `AppModel.swift`, `SimulatorsView.swift`, `StorageView.swift`, `Localizable.xcstrings` (geçerli JSON, yinelenen anahtar yok, eksik `tr` yok). M7-C envanter davranışı ve M7-B.2 güvenlik kısıtları değişmedi.
- Entegrasyonda ortaya çıkan, `5288409`'dan gelen bir L10n test hatası (`"cleanup.reconcile." + code` birleştirmesi katalog testinde yanlış pozitif) interpolasyonla düzeltildi.

## 3. Migration sonuçları (v3 → v5)

- Fikstürler **yayınlanmış v1.0.0 kaynağıyla** (`git archive v1.0.0`, karalama dizininde derlendi) üretildi; `user_version` elle değiştirilmedi. Köken: `Tests/StateStoreTests/Fixtures/v1.0.0/README.md` ve `generator.swift.txt`.
  - `default-v3.sqlite3` (sha256 `85ae0956…16a4`): aktivasyon açık, 3 kayıtlı sahte cihaz (1'i karantinada), 3 oturum, 2 tahsis, 1 kuyruk isteği, 2 idempotency, 15 denetim olayı.
  - `test-v3.sqlite3` (sha256 `02a7bfca…9ad3`).
- `UpgradeFromV100Tests` 8/8 geçti: cihazlar, havuz, aktivasyon, kapsamlar, denetim ve idempotency korunuyor; oturum, tahsis ve kuyruk beklendiği gibi sonlanıyor; test namespace yükseltmesi ve namespace'ler arası ret değişmedi; commit öncesi kesinti v3 bırakıyor ve güvenle yeniden açılıyor; daha yeni şema değiştirilmeden reddediliyor. v4→v5 uyumluluğu M7-B.2 testleriyle korunuyor; kimliksiz belirsiz satırlar M7-B.2 kurtarma testleriyle kapsanıyor.
- Ek süreç testi: işlem ortasında `os._exit(137)` ile öldürülen yazıcı → depo v3, `quick_check ok`, ardından v1.1 daemon sorunsuz yükseltti.
- Kurulu üretim deposuna erişilmedi.

## 4. Yedek ve geri dönüş kanıtı (D-161)

- `PreMigrationBackup`: yükseltmeden önce `VACUUM INTO` ile WAL dahil tutarlı kopya → `fsync` → salt okunur doğrulama (`quick_check`, `user_version`) → `authority.pre-v5-from-v3.sqlite3` (0600). Sınır 256 MiB veri + 64 MiB boş alan payı. Yedek başarısızsa migration başlamaz, orijinal dokunulmaz, geçici dosya kalmaz (test edildi). Yalnızca yükseltmede alınır.
- `PRAGMA data_version` ile yedek ve migration arasında başka yazıcı varsa migration `busy` ile durur.
- Uçtan uca: v1.1 daemon v1.0 test deposunu yükseltti, yedek yolunu günlüğe yazdı. v1.0 daemon v5 depoda `unsupported_schema` kurtarma modunda açıldı, hiçbir şey vermedi, dosya sha'sı değişmedi; `recover` de reddetti. v5 depo kenara taşınıp yedek geri kopyalanınca v1.0 normal açıldı (şema 3), tahsis çalıştı.
- Prosedür: `docs/upgrade-and-rollback.md`. Şema sürümü asla elle düşürülmez; geri yükleme yükseltme sonrası tüm v1.1 kayıtlarını atar.

## 5. Karma sürüm sonuçları (yalıtılmış test namespace'leri)

| Senaryo | Sonuç |
|---|---|
| A: v1.0 CLI → v1.1 daemon | Çalışıyor (status, pool, acquire, list, policy, production status). v1.0.0 IPCKit, v1.1'in eşlediği `server_busy` (retryable, `cleanup_reserved`) yanıtlarını v4 `workload.start` ve v3 `workload.submit` için çözüyor. |
| A': v1.0 MCP → v1.1 daemon | Test edilen salt okunur araçlar çalışıyor (`get_daemon_status`, `list_leases`). |
| v1.0 uygulaması → v1.1 daemon | **Test edilmedi**, iddia edilmiyor. |
| B: v1.1 CLI/MCP → v1.0 daemon | `unsupported_protocol_version` ile reddedildi (status exit 69, acquire exit 2), oturum oluşmadı. **v1.1 uygulaması ise aşağı müzakere ediyor** (tek gözlem): çalışan v1.0 servisine salt okunur bağlandı ("1.0.0 · protocol 4"), hiçbir değişiklik yapmadı. D-163 ve upgrade dokümanı buna göre düzeltildi. |
| C: önce eski, sonra yeni daemon | Yeni daemon exit 75 `already_running`; depo v3 kaldı. |
| D: önce yeni, sonra eski daemon | Eski daemon exit 75. |

Tek yazıcı her iki sırada da `loadviand.lock` ile sağlanıyor. Üretim servisine (PID 60027) dokunulmadı.

## 6. Odaklı test sonuçları

İki odaklı çalıştırma yapıldı (tam regresyon yok). Sayılar çalıştırma başına raporlanır; filtreler kesişebileceği için toplanıp benzersiz test sayısı olarak sunulmaz.

- Çalıştırma 1: StateStoreTests 45, SRMDaemonTests (cleanup, koordinasyon, çok süreçli, yalıtım filtreleri) 24, SRMCLITests 50, SRMAppCoreTests 96 (1 L10n hatası; düzeltme sonrası LocalizationCatalogTests 4/4), IPCKitTests 24.
- Çalıştırma 2: SRMDaemonTests (sunucu, üretim, MCP ve diğer filtreler) 34, StorageKitTests 105 (1 opt-in performans testi atlandı, geçti sayılmadı), SimulatorKitTests 28, SRMMCPTests 5.
- Düzeltme sonrası hata yok. `UpgradeFromV100Tests` 8/8, son amend sonrası yeniden çalıştırıldı.
- Namespace reddi ve güvenilmeyen eş reddi ayrı test edilir (bkz. §10).

## 7. UI doğrulaması

RC'nin yeniden kimliklendirilmiş kopyası (`com.onemsoft.labs.loadvian.m7d-uitest`, ad-hoc imza) ile tek entegre geçiş; üretim uygulaması kullanılmadı.

- EN/açık ve TR/koyu: Genel Bakış, Kaynaklar, Simülatörler (segmentler, runtime/cihaz türü filtreleri, Diğer Filtreler), cihaz ayrıntısı, Yüklü Uygulamalar, Depolama, Temizlik incelemesi, İş Yükleri, Kuyruk, Politikalar, Entegrasyonlar, Ayarlar, Hakkında.
- Demo/canlı ayrımı: demo bandı, "Demo verisi" etiketleri; demo modunda gerçek simülatör verisi okunmuyor.
- "Ölçülmedi"/"Bilinmiyor" ile boş durum ayrı; "Paket (bildirilen)" → ölçüm sonrası "Paket (ölçülen)"; "Şimdiye kadar ölçülen" ve "Tam ölçülemeyen klasör" etiketleri.
- Hakkında: **Sürüm 1.1.0**.
- Temizlik incelemesi (D-164): "Yalnızca plan" rozeti, tahmin olarak etiketli boyutlar, "Temizlik yürütmesi bu sürümde yer almıyor. Burada seçilen hiçbir şey değiştirilmez." notu; onay düğmesi ve onay sayfası yok. Etkin yıkıcı kontrol yok.
- Küçük gözlem (kabul edildi): satır özetleri planlanan işlemi anlatıyor ("DerivedData klasörünü Çöp Sepeti'ne taşı", "Kullanılamayan simülatörü sil (geri alınamaz)"); bu bir eylem değil, plan açıklaması.
- Entegrasyonlar sayfası: MCP araç listesinde temizlik/silme aracı yok.
- Özel adlar içeren ekran görüntüleri git'e eklenmedi.

## 8. Kaynak gözlemleri

- Tek seferlik gözlemler, benchmark değil; başka Mac'ler veya tasarruf hakkında iddia değildir.
- RC uygulaması (pencere açık, demo): `phys_footprint` 110 MB; ölçüm sonrası 118 MB. Boşta CPU %0–1,4 (30 s, 5 s örnekler).
- Demo servisi: 5,5 MB footprint, %0,2 CPU, ~7 uyanma/s (sentetik sinyal üreticisi). Yeni ağır yoklama görülmedi.
- Gerçek uygulama depolama ölçümü: bellek baskısı ölçüm anında **normal (1)** olduğundan bir mevcut **iOS 26.5** simülatöründe (kapalı, açılmadı) yapıldı: 3 uygulama + 3 olası test çalıştırıcısı, ölçülen toplam 140,3 MB, 10 s'den kısa sürede, uygulama CPU'su ölçüm sırasında ihmal edilebilir. iOS 27.2 kullanılmadı, simülatör açılmadı.
- Oturumun önceki bölümünde baskı WARN (2) idi; ölçüm baskı normale dönünce yapıldı.

## 9. RC paketi ve checksum

- `Loadvian-1.1.0.dmg` (karalama dizininde, `cd0e66b` dışa aktarımından `package-release.sh` ile): SHA-256 **`0f14aaf641258b96461b201ac73678c446e35ef71055b58579b8797006b54cd0`**, 12.069.488 bayt.
- Sürüm 1.1.0 / 1.1.0; kimlikler `com.onemsoft.labs.loadvian`, `.loadviand`, `.cli` (değişmedi); yalnız arm64; minimum macOS 26.0; Hardened Runtime; Developer ID Application: Onur KIRICI (V8UM4MK8DB); güvenli zaman damgası; `codesign --verify --deep --strict` OK; DMG imzalı.
- `loadviand version` → `1.1.0 protocol 5`.
- Gatekeeper (M7-D anında, notarization öncesi; sonucu §14): uygulama `accepted (Developer ID)`; DMG `rejected — Unnotarized Developer ID` (beklenen). **Notarization o aşamada gönderilmedi**; Apple'a yükleme olduğundan PO onayı gerekiyor. Onaydan sonra DMG notarize/staple edilir ve checksum değişir; nihai checksum o zaman kaydedilir.
- v1.0.0 DMG ve repo `build/` dizini değişmedi.

## 10. Üretim güvenliği

- Release derlemede temizlik yürütmesi derleme dışı: `DerivedDataStager` sembolü 0 (debug'da 49), `trashItem`/`renameatx_np` yok.
- **Güvenilmeyen eş reddi (canlı, imzalı RC):** RC daemon'u varsayılan namespace'te özel dizinlerle çalıştırıldı; test istemcisi güvenilir uygulama eşi olmadığı için `cleanup.reserve` uygulama ve CLI yüzeyleri için `untrusted_approval_surface` ile reddedildi; v4 ile `method_requires_newer_protocol`; defterde 0 satır. Bu test namespace reddine ulaşmaz.
- **Namespace reddi (birim testi):** `CleanupReservationTests.testDefaultNamespaceRefusesCleanupHolds` güvenilir uygulama eşiyle bile varsayılan namespace'in `cleanup_namespace_refused` döndürdüğünü ve rezervasyon oluşmadığını doğrular (çalıştırma 1'de geçti); `CleanupExecutorTests` yürütücü tarafındaki karşılığını kapsar. Gerçek güvenilir uygulama eşiyle canlı namespace reddi üretim kurulumu gerektirdiğinden yapılmadı.
- CLI ve MCP'de yıkıcı yöntem yok. Özellik kapısı release'te false.
- Üretim uygulaması (59883), servisi (60027) ve deposu değişmedi; simülatör açma/kapatma/silme yok; açık simülatör yok.

## 11. Sınırlamalar ve engeller

- Engel yok. Kalan PO adımları: notarization onayı, RC kabulü, kurulum ve yayın onayı.
- Teknik borç (bloklamıyor, yürütme kapalıyken etkisiz): TD-M7B-01 (Yüksek, yeniden başlatma sonrası erken uzlaştırma), TD-M7B-02 (Orta, yeniden denenebilir kalıcılık hatası tamamlanma raporunu atıyor), TD-M7B-03 (Düşük, meta veri yazma hatası görünürlüğü). Q-050–Q-052 açık.
- v1.1 CLI/MCP eski servise bağlanamıyor (S-2101); uygulamada "servis eski" ipucu yok (S-2102).
- Yüklü uygulama düzeni yalnız iOS 26.5'te doğrulandı.

## 12. Sürüm notları taslağı

`release/v1.1.0/RELEASE_NOTES.md` (TASLAK) ve dahili `release/v1.1.0/ACCEPTANCE_CHECKLIST.md`. Yol haritası korunuyor: v1.2 AI Workspace Intelligence, v1.3 Intelligent Resource Advisor, v1.4 Premium UI/UX & Product Polish, v1.5 Performance & Everyday Experience (aday). Web sitesi ve pazarlama değişmedi.

## 13. Yerel entegrasyon commit'i

`cd0e66b8a2eed29a083a8e4285473a972bcefd01` — `feat(release): M7-D integration of M7-C and M7-B.2 with upgrade safety for v1.1.0`. RC bu commit'ten üretildi. Rapor ve doküman düzeltmeleri ayrı bir yerel doküman commit'indedir (kaynak değişikliği yok). Push yok.

## 14. Nihai sürüm adayı (PO kararı 2026-12-11: notarization yetkili)

- Doğrulanan RC: SHA-256 `0f14aaf6…54cd0`, 12.069.488 bayt; beklenenle aynı. Yeniden derlenmedi; `build/release/v1.1.0/` altına kopyalandı (ön-notarization kopyası `Loadvian-1.1.0.pre-notarization.dmg` olarak saklandı, dağıtım için değil).
- Notarization: `loadvian-notary` profiliyle gönderildi. Submission ID **`77dff521-3653-4b68-8a76-17d7b0935ac9`**, `Accepted`, "Ready for distribution", 0 sorun.
- Staple ve `stapler validate` başarılı. Gatekeeper: DMG `accepted, source=Notarized Developer ID`; bağlanan DMG içindeki uygulama `accepted, source=Notarized Developer ID`.
- İmza: `codesign --verify --deep --strict` OK; Developer ID Application: Onur KIRICI (V8UM4MK8DB); Hardened Runtime uygulama, `loadviand` ve `loadvian`'da; sürümler 1.1.0 (`loadviand 1.1.0 protocol 5`); arm64; minimum macOS 26.0; release `loadviand`'da `DerivedDataStager` sembolü 0.
- **Nihai artefakt:** `build/release/v1.1.0/Loadvian-1.1.0.dmg` — SHA-256 **`0d2983a269690c7c68c1210c199793d7dbbf5b60012c5e1efc2d4d5bfe4b11a0`**, **12.071.262 bayt** (`release/v1.1.0/Loadvian-1.1.0.dmg.sha256`). Ön-notarization checksum'ı dağıtım için kullanılmaz.
- Kayıt: `docs/release-signing.md` §5. Belge düzeltmeleri: geniş "hiçbir şeyi değiştirmez" iddiaları kaldırıldı; yükseltme öncesi aktif iş/tahsis tamamlama adımı eklendi; doğrulanmış karma sürüm matrisi `docs/upgrade-and-rollback.md` §3'te; v1.0 uygulaması uyumluluğu iddia edilmiyor.
- Engel yok. Üretim uygulaması, servisi ve deposu değişmedi; kurulum, etiket, push, GitHub Release, Homebrew ve web sitesi yok. **Fiziksel Mac kurulum kabul kapısında duruldu.**

## 15. Fiziksel Mac kurulumu ve smoke (2026-12-11, PO onaylı)

- Ön kontrol: v1.0.0 (protocol 4), aktif oturum/kiralama/iş yükü/kuyruk/xcodebuild/açık simülatör yok, şema v3, ~90 GB boş. Uygulama düzgün kapatıldı, servis temiz durdu (`clean=true`). Soğuk kopya: `~/Library/Application Support/Loadvian/authority-v1.0.0-preupgrade-20261211/`.
- Kurulum: notarize DMG (`0d2983a2…`) doğrulanıp kuruldu; Gatekeeper `Notarized Developer ID`. Uygulama, `loadviand`, CLI 1.1.0, protocol 5, tek daemon.
- Migration: v3 → v5 normal modda; yedek `authority.pre-v5-from-v3.sqlite3` (0600, v3, `quick_check ok`, soğuk kopyayla mantıksal döküm aynı). Tüm kalıcı kayıtlar korundu; yalnız başlangıç kayıtları eklendi (`sessions_ended=0 leases_ended=0`). Aktif yönetim kapalı; tercihler değişmedi.
- Arayüz smoke (TR, koyu): Genel Bakış ve Kaynaklar canlı; Simülatörler (20 cihaz, segmentler, runtime filtresi) ve iOS 26.5 cihazında Yüklü Uygulamalar (3 uygulama + 3 olası test çalıştırıcısı, "bildirilen"/"Ölçülmedi" etiketleri); Depolama hafif görünümü ("Henüz taranmadı", bilinmeyenler "—"); Ayarlar ve Hakkında (Sürüm 1.1.0). Filtreler eski hâline döndürüldü.
- Depolama taraması uygulama tarafından **ertelendi** ("bellek baskısı ya da sistem yükü normal değil"; swap ~7,3/8 GB, politika `constrained`); tekrar denenmedi. Bu yüzden gerçek veriyle Temizlik Planlama açılamadı; planlama-yalnız arayüz M7-D RC geçişinde doğrulanmıştı (§7). Release binary'lerinde yürütme kodu yok.
- Gözlem: 920 pt genişlikte "Yüklü Uygulamalar" başlığı ve "Uygulama Depolamasını Ölç" düğmesi kırpılıyor (kozmetik, geniş pencerede yok); "Diğer Filtreler" menüsü arka planda açılamadığı için bu geçişte açılmadı (M7-D'de doğrulandı).
- MCP: Claude Code'da kalıcı loadvian kaydı yok, yapılandırmaya dokunulmadı. Kurulu `loadvian mcp` 1.1.0 stdio üzerinden 13 salt okunur araç, `get_daemon_status`/`get_production_status`/`list_leases` hatasız; gerçek Claude Code istemci doğrulaması en son v1.0.0'da (geçici yapılandırma). Entegrasyonlar sayfası Claude Code "Doğrulandı", Codex/Cursor "Henüz doğrulanmadı".
- Kaynak: uygulama 62–111 MB, servis ~6,7 MB, boşta CPU %0–2 (tek seferlik gözlem).
- Geri dönüş hazır: v1.0.0 DMG (`d8fbf6fa…`, staple geçerli), yedek ve soğuk kopya yerinde, prosedür `docs/upgrade-and-rollback.md` §4.

## 16. M7 kapanışı (D-166)

PO kurulum, migration ve smoke sonuçlarını kabul etti. M7: **GELİŞTİRME TAMAMLANDI — YEREL GÜNLÜK KULLANIMA HAZIR**. Genel yayın (tag, push, GitHub Release, Homebrew, web sitesi) ayrı onay bekliyor. Korunanlar: notarize artefakt ve nihai checksum, yükseltme öncesi yedek, soğuk kopya ve geri dönüş prosedürü; TD-M7B-01/02/03 ve ertelenmiş temizlik yürütmesi. Backlog'a uygulanmadan eklendi: S-2103 (920 pt düzen, v1.4), S-2104 (sürüm/tarih farkındalıklı entegrasyon doğrulama durumu), S-2105 (kalıcı Claude Code MCP kaydı, ayrı yetkili görev), S-2106 (etkinlik farkındalıklı swap değerlendirmesi, v1.3), V-2107 (gerçek veriyle Temizlik Planlama doğrulaması **bekliyor, geçmedi**). v1.2 başlatılmadı.
