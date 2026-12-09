# Faz 03 Raporu — Storage Intelligence & Safe Cleanup

Tarih: 2026-12-09 · **Kabul: APPROVED WITH EXPLICIT LIMITATIONS (PO, 2026-12-09 18:40 UTC), R-015…R-018 düzeltmeleriyle (§24)** · Referans host: MacBook Pro M4 (Mac16,1), 16 GB, macOS 27.2.1, Xcode 27.2, Swift 6.4.2 · Bellek basıncı tüm faz boyunca **WARN** (seviye 2), swap ~16,6/17,4 GB (~%95).

## 1. Yönetici özeti

**Karar: READY WITH EXPLICIT LIMITATIONS.**

Salt okunur depolama zekâsı tamamlandı: bağımsız `StorageKit` modülü, sabit kök listesiyle sınırlı ve basınca duyarlı tarayıcı, beş ayrı ölçüm alanı, hacim kapasitesi, simülatör/runtime/DerivedData atfı (confirmed/probable/ambiguous/unknown), koruma ve risk modeli, deterministik ve **çalıştırılamaz** (`executable: false`) temizlik planı. Yeni CLI komutları: `storage summary`, `storage scan`, `storage devices`, `storage runtimes`, `storage plan`. Mac'te 198/198 test geçti (65'i yeni) + 1 opt-in performans testi.

Açık sınırlamalar: basınç hiç `normal` olmadığı için gerçek hostta **detaylı tarama yapılmadı** (kural gereği reddedildi, exit 75); gerçek boyutlar yalnızca lightweight düzeyde (simctl runtime boyutları, hacim kapasitesi, dizin sayıları). Hiçbir temizlik, Trash'e taşıma, simülatör veya runtime işlemi yapılmadı. Güvenilir onay yüzeyi (Q-016) hâlâ açık.

## 2. Baseline uzlaştırması

- Git: `main`, HEAD `e67e83b` (Faz 02 kabul + SimSlim kaydı), Mac ve GitHub (private) aynı; çalışma ağacı faz başında temizdi.
- Faz 02: APPROVED WITH EXPLICIT LIMITATIONS. Q-005 KAPALI (SimSlim 0.16.0 bottle ile kurulu, salt okunur kullanılıyor). Q-024 ONAYLI (D-035).
- Depo görünürlüğü: private (gh api ile doğrulandı). Push yapılmadı.

## 3. Uygulanan modüller

| Modül/dosya | İçerik |
|---|---|
| `StorageKit` (yalnızca `SRMCore`'a bağımlı, D-037) | `StorageModels`, `StorageRoots`, `FileTreeScanner`, `StorageScanner`, `VolumeCapacityProbe`, `DerivedData`, `RuntimeStorage`, `Classification`, `StorageInventory`, `CleanupPlanner` |
| `SRMCLI` | `StorageEnvironment` (canlı bağımlılıklar, süreç adı tabanlı aktivite), `Phase03Commands` (5 komut, render katmanı), parser genişletmesi |
| `SRMCore` | Yeni hata kodu `unsafe_conditions` (exit 75); sürüm `0.3.0-dev+phase03` |
| `SimulatorKit` | Yeni `KnownCommand`: `simctl runtime list -j` (D-046); diğer `runtime` fiilleri testle yasak |

## 4. Gözlem seviyeleri ve basınç politikası (D-038)

normal → detailed (yalnızca açık istekle), warning → lightweight, critical/unknown → minimal. Unknown asla normal sayılmaz. Detaylı istek normal dışı basınçta `unsafe_conditions` ile reddedilir; force seçeneği yok; tarama sırasında basınç her 1 024 girdide yeniden okunur; aynı anda tek tarama.

## 5. Kök listesi ve dosya sistemi güvenliği (D-039, D-040)

- Yalnızca 17 sabit, home'a göreli kök (CoreSimulator, XCTestDevices, Previews, DerivedData, Archives, DeviceSupport, Xcode cache/Products, SwiftPM). Kullanıcı kökü kabul edilmez.
- Kök kanonik gerçek dizin olmalı; `O_NOFOLLOW_ANY` ile açılır; alt dizinler `openat(O_NOFOLLOW)` + `(dev, ino)` karşılaştırması; symlink izlenmez; mount sınırı geçilmez; hard link'ler bir kez sayılır; derinlik/grup/girdi/süre bütçeleri; taşmaya dayanıklı toplamlar.
- **Bulgu [V]:** macOS 27.2'de `O_NOFOLLOW | O_NOFOLLOW_ANY` birlikte `EINVAL` döndürüyor; ilk test koşusunda 22 hata buna bağlıydı. `O_NOFOLLOW_ANY` tek başına son bileşendeki symlink'i de reddediyor (`ELOOP`). Düzeltildi ve belgelendi (methodology §7).

## 6. Beş ölçüm alanı (D-041)

`logicalBytes`, `allocatedBytes`, `privateBytes` (`getattrlistat(ATTR_CMNEXT_PRIVATESIZE)`), `reclaimable` (aralık: private…allocated), `observedFreeDelta` (bu fazda her zaman `unsupported`). Eksik taramada değerler `unavailable`; kısmi toplam yalnızca açıklama metninde, asla toplam olarak raporlanmaz. Bilinmeyen değer 0 gösterilmez.

## 7. Hacim kapasitesi

Gerçek host [V]: Data hacmi APFS, toplam ~494,4 GB, boş ~74,7 GB (önceki keşifte 75,4 GB). Hacim kimliği yalnızca hash olarak raporlanır.

## 8. Simülatör cihaz atfı

Gerçek host [V, lightweight]: 20 cihaz, hepsi shutdown, hepsi unmanaged, 20'si `protected` (`user_simulator_data`); listelenmemiş UUID dizini 0; `simctl` tarafından raporlanan toplam 31,43 GB (bu `simctl` raporu; tarama ölçümü değil). Cihaz verisi içeriği (uygulama veritabanları, tercihler) okunmadı.

## 9. Runtime atfı ve bağımlılık modeli (D-043)

Gerçek host [V]: 2 runtime (iOS 26.5, iOS 27.2), toplam 16,81 GB (simctl `sizeBytes`, mantıksal), her biri **bir kez** sayıldı; `unknownRuntimeReferences` 0, `unmatchedImages` 0. Tümü `runtime_removal_disabled` ile korumalı; referansı olmayan runtime bile aday olamaz.

## 10. DerivedData atfı (D-042)

Xcode hash'i (`WorkspacePath` MD5 → 2×14 base-26 harf) yeniden hesaplandı. Gerçek host [V]: 4 proje dizini, **4 confirmed**, 0 probable/ambiguous/unknown. Workspace yolu yalnızca bellekte kullanıldı; yazdırılmadı, stat edilmedi. Paylaşılan cache'ler (`ModuleCache.noindex` vb.) ayrı kategori.

## 11. Aktivite ve koruma modeli

Aktivite yalnızca süreç adlarından (Xcode, xcodebuild, xctest, Simulator) ve boot edilmiş cihaz sayısından; argüman okunmadı (Q-021 ertelendi). Gerçek host: 212 aynı kullanıcı süreci okunamadı → aktivite `unknown` → aktiviteye bağlı kalemler incelemeye düşer. Herhangi bir Xcode/xcodebuild aktivitesi tüm DerivedData'yı korur (proje bazında ayırt edilemiyor).

## 12. Risk sınıflandırması

low / medium / high / protected / unknown taban riskleri, yeniden oluşturma maliyetleri (yeniden indeksleme, soğuk build, yeniden indirme, sembolikasyon kaybı, kullanıcı verisi kaybı). `reversible` her zaman `false` (cleanup-planning §3).

## 13. Temizlik planlayıcı (D-044)

Plan veri yapısıdır: `executable` her zaman `false` (decode edilse bile), deterministik sıralama ve `planID`, dört durum (potential_candidate / requires_manual_review / protected / insufficient_evidence), komut metni yok (testle doğrulandı). `storage apply/delete/purge/force-clean` yok.

Gerçek host [V]: `storage plan --json` → exit 1 (partial), `errors=[unsafe_conditions]`; 40 kalem: 24 protected, 16 insufficient_evidence, 0 aday, 0 inceleme; reclaimable `unavailable`; çıktı `/Users/` içermiyor; `executable: false`.

## 14. CLI

`storage summary|scan|devices|runtimes|plan`, `--json`, `--category`, `--max-duration` (1–600), `--max-entries` (1 000–5 000 000). İlerleme stderr'e saniyede en fazla bir satır. Exit kodları: scan reddi 75; plan aynı koşulda lightweight envanterle üretilir ve 1 (partial) döner — plan yine de korunan kalemleri gösterdiği için bilinçli tercih; farklı bir sözleşme istenirse kabulde belirtilmeli.

## 15. Test sonuçları

Mac, `swift test -j 2 --parallel --num-workers 2`: **198/198 geçti** (Faz 02'nin 133'ü + 65 yeni: StorageKit 55, CLI 10) + 1 opt-in performans testi (varsayılan olarak atlanır). İlk koşuda 22 hata: 20'si `O_NOFOLLOW_ANY` EINVAL bulgusu (kod hatası), 2'si test hatası (UInt64 underflow; silme zamanlaması). Hiçbir test silinmedi, atlanmadı, zayıflatılmadı. Derleme düzeltmeleri: exclusivity ihlali (`addSaturating` static), `Result<_, CLIOutput>` yerine özel enum.

Not: izin testi (chmod 000) eski temizlik kodu yüzünden Mac'in geçici dizininde iki `srm-storagekit-tests-*-fixture` klasörü bıraktı; hiçbir şey silinmedi. Test yardımcısı düzeltildi (kilitli dizinin izni listelemeden önce geri açılıyor); kalan iki klasör test-owned ve PO isterse elle silinebilir, sistem geçici dizini zamanla da temizler.

Kapsanan senaryolar: boş dizin, iç içe gruplama, küçük/sparse dosyalar, hard link, symlink ve döngü, izin hatası, kaybolan dosyalar, `..` ile kaçış, dizinin symlink ile değiştirilmesi, mount sınırı, grup/hard-link/derinlik sınırları, taşma, APFS clone, girdi/süre bütçesi, iptal, basınç değişimi, eşzamanlı istekler, atıf seviyeleri, worktree'ler, runtime tek sayım, planın determinizmi ve çalıştırılamazlığı, fixture dosyalarının hiçbir komutla değişmediği.

## 16. Canlı hafif doğrulama

summary/devices/runtimes exit 0; plan exit 1 (beklenen); scan exit 75 (beklenen: "detailed storage scan refused: memory pressure is warning"). Boot edilmiş simülatör 0 (başta ve sonda).

## 17. Performans

Ölçümler WARN basıncında yapıldı; detaylı tarama yolunun gerçek host maliyeti değil, fixture ve lightweight maliyetidir.

**Fixture tarama** (test-owned geçici ağaç: 20 000 × 4 KiB dosya + 1 021 dizin = 21 021 girdi; `StoragePerformanceTests`, `SRM_STORAGE_PERF=1` ile opt-in) [V]:

| Build | Private size | Süre | Girdi/s | Açık dizin tepe | Test süreci max RSS |
|---|---|---|---|---|---|
| debug | kapalı | 0,055–0,060 s | ~352–382 bin | 3 | ~28 MB |
| debug | açık | 0,115–0,117 s | ~180–183 bin | 3 | ~28 MB |
| release | kapalı | 0,048 s | ~434 bin | 3 | ~30 MB |
| release | açık | 0,102 s | ~206 bin | 3 | ~30 MB |

`getattrlistat` ile private size ölçümü taramayı yaklaşık 2 kat yavaşlatıyor. Bellek, tarama boyutundan bağımsız sınırlı yapılarla tutuluyor (açık dizin sayısı derinlikle sınırlı). RSS değerleri XCTest sürecinin tamamıdır.

**Release CLI, gerçek host, lightweight** (3'er koşu) [V]:

| Komut | Exit | Gerçek süre | user+sys | max RSS |
|---|---|---|---|---|
| `storage summary --json` | 0 | 0,23–0,79 s | 0,18–0,24 s | 14,1–14,2 MB |
| `storage devices --json` | 0 | 0,23–1,15 s | 0,17–0,19 s | 14,0–14,1 MB |
| `storage runtimes --json` | 0 | 0,22–0,23 s | 0,17–0,18 s | 14,0–14,1 MB |
| `storage plan --json` | 1 (WARN reddi, beklenen) | 0,21–0,22 s | 0,16–0,18 s | 14,0 MB |

Süreye `simctl list -j` ve `simctl runtime list -j` hâkim; ilk koşulardaki 0,8–1,2 s, CoreSimulator cevap süresindeki dalgalanma. `storage plan --json` çıktısı 54 642 bayt, `/Users/` geçmiyor, `executable: false`. Normal basınçta detaylı plan maliyeti ölçülmedi (Q-026).

## 18. Gerçek detaylı ölçümler

**Ertelendi.** Basınç hiç `normal` olmadı ve detaylı ölçüm penceresi için PO yetkisi yok (Q-026). Hiçbir depolama değeri uydurulmadı.

## 19. Güvenlik incelemesi

- Yasak işlemler yapılmadı: silme, Trash, simülatör erase/delete/clone/boot/shutdown, runtime silme, SimSlim optimizasyonu, daemon, LaunchAgent, SQLite, IPC, MCP, UI, sudo, Full Disk Access, telemetri, push.
- Okunan dosya içeriği yalnızca DerivedData `info.plist` (≤ 64 KiB). Simülatör uygulama verisi, tercih ve kimlik bilgisi okunmadı. Süreç argümanı okunmadı.
- JSON çıktısında mutlak yol yok (`~/…`), hacim kimliği hash, workspace yolu yok.
- Commit öncesi staged dosyalarda özel yol, cihaz kimliği ve kimlik bilgisi taraması yapıldı (§22).

## 20. Yerelleştirme kararı (D-045)

Onaylandı ve kaydedildi: decision log, ürün vizyonu, mimari §11.4, roadmap (06/07/08/10), backlog (E13, S-1301…S-1305), CLAUDE.md, AGENTS.md. Faz 03 bileşenleri yerelleştirmeye hazır: tanımlayıcılar/JSON anahtarları/hata kodları İngilizce sabit, kullanıcıya dönük metin yalnızca CLI render katmanında ve `StorageCategory.label`'da. Büyük refactor yapılmadı.

Bilinen açık [O]: plan ve risk çıktısındaki `reasons` alanı şu an İngilizce cümleler taşıyor (ör. "project build state is lost"); disposition, kategori ve koruma nedenleri ise zaten sabit kodlar. D-045'e tam uyum için `reasons` da sabit kod + argüman olmalı. Bu JSON şemasını değiştirdiği için Faz 03'te yapılmadı; backlog S-1306 olarak Faz 07'ye (veya PO isterse Faz 03 kabul düzeltmesine) bırakıldı.

## 21. Bekleyen kararlar ve engeller

| Konu | Durum |
|---|---|
| Q-005 | KAPALI |
| Q-024 | ONAYLI |
| Q-021 (süreç argümanları) | Ertelendi |
| Q-023 (normal basınçta S-02 tekrarı) | Bekliyor |
| Q-025 (B4-lite canlı benchmark) | Bekliyor |
| Q-026 (detaylı depolama ölçüm penceresi) | **Yeni**, bekliyor |
| Q-027 (DerivedData hash'inin daha çok projede doğrulanması) | Yeni |
| Q-028 (kalıcı silme desteklenecek mi) | Yeni, Q-016 ile birlikte |
| S-01 | Yalnızca pasif (boot yetkisi yok) |
| Q-016 güvenilir onay yüzeyi | Çözülmedi; temizlik yürütme kapalı |
| Q-001 marka | Bekliyor |

## 22. Commit ve çalışma ağacı

- PO kararı (2026-12-09 18:34 UTC): kabulden önce commit atılmadı. Kabul ve R-015…R-018 sonrası Faz 03 kabul commit'i PO onayıyla ayrıca atılır; push yok; depo private.
- Paralel bir yerelleştirme taslağı (D-037 numarasıyla) Mac'te `.build/phase03-mac-localization-draft.diff` olarak saklandı; içeriği D-045 kapsamında mimari §11.4, vizyon ve backlog'a (S-1307, S-1308) birleştirildi.
- Commit öncesi tarama: staged dosyalarda mutlak kullanıcı yolu, cihaz UDID'si, kimlik bilgisi, özel proje adı yok (grep ile kontrol edildi). Test fixture'larındaki UUID'ler sentetiktir.
- Commit dışı: `.build/`, `benchmarks/results/`, Mac'e özgü `spikes/phase-01/out` (git-ignored).

## 23. Faz 04 hazırlık önerisi ve kapı

Faz 04'e otomatik geçilmedi. Öneri: Faz 04 brief'inde (a) `StorageInventory`/`CleanupPlan` snapshot'larının daemon'da saklanması ve soket üzerinden sunulması (S-404), (b) Q-016 kararı gelmeden yürütücü yazılmaması, (c) normal basınçta tek seferlik detaylı ölçüm penceresi (Q-026) ile Q-023 ölçümlerinin birleştirilmesi. **Faz 03 kabul kapısında duruluyor.**

## 24. Kabul düzeltmeleri (R-015…R-018, 2026-12-09)

| Madde | Yapılan | Kanıt |
|---|---|---|
| R-015 APFS reclaimable | Reclaimable artık yalnızca üst sınır (allocated); `lowerBytes` hiçbir zaman set edilmiyor (decode edilse bile). Private size ayrı gözlem olarak kalıyor. Taşma/eksik ölçümde `unavailable` + basis kodu. Caveat kodları: snapshot, paylaşılan clone blokları, hard link, açık dosyalar, eşzamanlı yazma, purgeable (D-048) | `testPrivateSizeIsNeverAGuaranteedMinimum`, güncellenmiş Measurement/Planning testleri |
| R-016 Dilden bağımsız nedenler (S-1306) | Tüm makine okunur açıklamalar `StorageReasonCode` + tipli argüman (`{code, args}`); İngilizce metin yalnızca CLI sunum katmanında (`StorageReasonText`, eksiksiz switch). Plan şeması 2, kurallar `phase03-rules-2`, envanter `schemaVersion` 2; farklı plan şeması decode edilmez (D-047). `Measured.detail` serbest tanı metni olarak kaldı (sınırlama) | `ReasonCodeTests` (snake_case, JSON'da cümle yok, eski şema reddi), `StorageReasonTextTests` |
| R-017 Basınç kontrol sıklığı | Durdurma kontrolleri N girdide **veya** 0,25 s monotonik sürede bir (0,01–5 s); saat her döngüde okunuyor; geri giden saat güvenli. Engelleyen tek bir sistem çağrısı kontrolü geciktirebilir; anlık iptal iddiası yok (D-049) | `testStopChecksRunOnElapsedTimeEvenBelowTheEntryInterval`, `testClockThatDoesNotAdvanceOrGoesBackwardsIsSafe` |
| R-018 DerivedData atfı | Hash, sürüme bağlı bir sezgisel yöntem olarak belgelendi; mevcut 4/4 gözlem korundu; eşleşen girdiler `attribution_heuristic` nedeni taşıyor; eşleşme hiçbir şeyi yetkilendirmiyor; Q-027 açık (D-050) | `testHashMatchedDerivedDataIsLabelledHeuristicAndAuthorizesNothing` |

Mac'te: `swift build -j 2` temiz, `swift test -j 2 --parallel --num-workers 2` **209/209 geçti** (198 + 11 yeni), hiçbir düzeltme gerekmedi. Canlı `storage plan --json` (WARN): exit 1 (beklenen), plan şeması 2, `executable: false`, `candidateReclaimable` = `{basis: no_candidates, validity: unavailable}`, reason'lar kod, çıktıda `/Users/` yok.

Not: plan `label` alanı yerel DerivedData proje adını içerebiliyor (yol değil). Yerel çıktıdır, depoya girmez; public artefaktlarda kullanılmamalı.
