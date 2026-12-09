# Phase 04-A Raporu — Security & Concurrency Remediation

Tarih: 2026-12-09 · Hazırlayan: Claude (uygulayıcı) · Durum: **APPROVED FOR INDEPENDENT REVIEW** (Product Owner, 2026-12-09 21:39 UTC; bkz. §17) · Commit: `5ea25d0`

> Bu rapor uygulayıcının kendi raporudur. Phase 04-A **bağımsız olarak denetlenmemiştir**. 04-R de yalnızca bir öz-denetimdi. Bağımsız inceleme (Codex) henüz yapılmadı.

## 1. Yönetici özeti

- 04-R bulgularının hepsi (F-01…F-15) ele alındı. Zorunlu bulgular kodla düzeltildi: F-01, F-02, F-03, F-04, F-05, F-06, F-09, F-10, F-13.
- Faz kapsamındaki F-07, F-08, F-11 ve F-15 de kodla düzeltildi.
- F-12 (retention) yalnızca strateji olarak, F-14 (gözlem API sınırı) ise sınır olarak belgelendi.
- Ek eşzamanlılık maddeleri de tamamlandı: router erişimi düzeltildi, `@unchecked Sendable` kullanımları gözden geçirildi, kilit hiyerarşisi yazıya döküldü.
- Yapılan değişiklikler: IPC protokolü v2, şema v2 (v1'den tek transaction ile geçiş), lease fazları, atomik idempotency, istek sıra numarası (sequence), authority instance id ile fencing, test namespace yol izolasyonu, CLI kimlik dosyası, kapanış yaşam döngüsü, toplam limitler ve kilit dışında çalışan probe'lar.
- Mac'te hedefli test sonucu: **143 test çalıştı, 139 geçti, 0 başarısız, 4 atlandı.** Atlanan 4 test opt-in performans testleridir. Ayrıca `SRMCLITests` paketinin tamamı: 40/40 geçti; diff incelemesi düzeltmesinden sonra `AuthorityTests` 28/28 geçti.
- Performans ölçümü **yapılmadı**: bellek basıncı WARN seviyesindeydi ve swap yaklaşık %96 doluydu.
- S-01 hâlâ açık. Üretimde kullanılan workload probe'u `UnverifiedWorkloadProbe` olarak kaldı.
- **Verdict: READY WITH EXPLICIT LIMITATIONS** (gerekçe §16'da).

## 2. Baseline

| | |
|---|---|
| Commit | `0a8b2ec` (Phase 04), origin/main ile aynı |
| Host | MacBook Pro M4 16 GB, macOS 27.2.1, Xcode 27.2, Swift 6.4.2 |
| Girdi | 04-R öz-denetim raporu, Artlim kararı REMEDIATION REQUIRED, 04-A brief'i (2026-12-09 20:49 UTC) |
| Severity düzeltmesi | 04-R özeti "8 P2 + 7 P3" diyordu; doğrusu **6 P2** (F-01, 02, 03, 05, 06, 09) ve **9 P3**. Bulguların kendisi değişmedi |

## 3. F-01…F-15 matrisi

Ayrıntılı matris (kök neden, düzeltme, kaynak dosya, testler, doğrulama ve kalan risk) şu dosyadadır: `docs/reviews/phase-04-remediation-matrix.md`.

| ID | Öncelik (04-A) | Sonuç |
|---|---|---|
| F-01 | kapı | Düzeltildi: lease fazları her işlem sınırında değerlendiriliyor; oturum boşta kalma süresi ve 12 saatlik ömür sınırda kontrol ediliyor |
| F-02 | kapı | Düzeltildi: deadline, commit'ten sonra siliniyor; hata durumunda 250 ms'den 30 s'ye kadar backoff ile yeniden deneniyor |
| F-03 | kapı | Düzeltildi: sequence kontrolü, mutasyon ve idempotency kaydı tek transaction'da; `try?` yok |
| F-04 | kapı | Düzeltildi: replay yanıtında `current` (güncel otorite) dönüyor |
| F-05 | kapı | Düzeltildi: test namespace için açık dizin zorunlu; kanonik yol kontrolü; handshake'te namespace kontrolü |
| F-06 | kapı | Düzeltildi: fence içinde authority instance id var (şema v2) |
| F-07 | faz | Düzeltildi: token yalnızca 0600 izinli kimlik dosyasında; ortam değişkeni ve argv ile alınmıyor |
| F-08 | faz | Düzeltildi: created → running → draining → stopped yaşam döngüsü |
| F-09 | kapı | Düzeltildi: global, süreç başına ve pahalı okumalar için toplam limitler |
| F-10 | kapı | Düzeltildi: probe kilit dışında, iki aşamalı çalışıyor; eski (stale) sonuçlar reddediliyor |
| F-11 | faz | Düzeltildi: dizin fd'si ile silme, `umask(077)`, lock dosyası kontrolleri |
| F-12 | belge | Yalnızca strateji belgelendi (state-store §7); budama yok |
| F-13 | belge yerine kod (kapı) | Düzeltildi: kaynak başına tek refresh; askıda kalan refresh `unavailable` olarak raporlanıyor; backoff var |
| F-14 | belge | Belgelendi (security-model §7.6, ipc-protocol §4) |
| F-15 | faz | Düzeltildi: oturum başına monoton sequence (high-water mark) |

## 4. Mimari ve protokol

- **IPC v2 (D-061).** v1 istemciler `unsupported_protocol_version` hatasıyla reddedilir. Herkese açık bir sürüm henüz olmadığı için çift sürüm desteği eklenmedi.
- Fence formatı: `{namespaceId, authorityInstanceId, epoch, deviceId, generation}`.
- Her mutasyon oturum başına bir `sequence` taşır.
- `session.open` ve `session.resume` çağrıları `expectedNamespaceKind` taşır.
- Yeni `lease.validate` metodu eklendi; toplam metot sayısı 18.
- Yanıtlar `current` alanını taşır: `phase`, `authorized` ve kalan TTL/grace.
- Sunucu yaşam döngüsü (D-070): created → running → draining → stopped. Draining sırasında yeni iş `shutting_down` ile reddedilir.
- Store'u authority kendisi kapatır, böylece kapatılmış bir handle'a hiçbir çağrı ulaşmaz.
- `DaemonServer` içindeki kilitsiz router erişimi giderildi. Router, listener'dan önce oluşturulup parametre olarak geçiriliyor.
- Kilit hiyerarşisi:
  - `LeaseAuthority.lock` → `StateStore.lock`.
  - `DaemonServer.stateLock` ve `RequestRouter.expensiveLock` yaprak kilitlerdir.
  - `SnapshotCache.lock` bağımsızdır ve collector çağrısı sırasında tutulmaz.
- Güncellenen belgeler: `ipc-protocol.md`, `daemon-architecture.md`, `architecture.md`.

## 5. Kalıcılık ve migration

- **Şema v2 (D-066)** iki yeni alan getirir: `leases.authority_instance_id` ve `sessions.last_request_seq`. İkisi de trigger ile korunur: instance id değiştirilemez, sequence azalamaz.
- v1 → v2 geçişi tek transaction'da yapılır. Geçiş başarısız olursa v1 dosyası dokunulmadan kalır ve daemon recovery moduna (`migration_failed`) geçer. Bu iki davranış testle doğrulandı.
- Store hiçbir zaman silinmez veya yeniden oluşturulmaz.
- `journal_size_limit = 8 MiB` eklendi. Bu ayar WAL'ı checkpoint sonrasında kırpar; aktif bir WAL için **kesin bir üst sınır değildir**.
- Ayrıntı: `state-store.md` §3a.

## 6. Lease zamanlama semantiği

Lease fazları (D-062):

| Faz | Koşul | İzin verilenler |
|---|---|---|
| ACTIVE | `now < deadline` | Tüm sahip işlemleri; `validate` 0 döner |
| GRACE | `deadline ≤ now < deadline + grace` | Rezervasyon korunur; yalnızca sahip renew veya surrender yapabilir; yeni iş için **yetki verilmez** |
| EXPIRED | `now ≥ deadline + grace` | Sınırda `ended` durumuna, ardından `reconciling` durumuna geçer |
| ENDED | Lease sonlanmış | Hiçbir işlem |

- Deadline kaydı yoksa lease süresi dolmuş sayılır (`lease_deadline_missing`).
- Faz değerlendirmesi `tick()` çağrısına bağlı değildir; `tick()` yalnızca temizlik yapar.
- Saat monotoniktir (D-052).
- Sınır değerleri ve eşzamanlı renew davranışı testlerle doğrulandı (§12).

## 7. Idempotency

- `idempotentWrite` tek bir `BEGIN IMMEDIATE` transaction'ı içinde üç adımı yapar: sequence kontrolü, mutasyon ve kayıt (encode edilmiş yanıtla birlikte).
- Hata enjeksiyonu yapıldı: kayıt adımında hata ve COMMIT anında busy. İki durumda da ne grant ne kayıt kalıyor.
- Pencereden çıkarılmış (evicted) bir istek yeniden çalıştırılamaz; `request_sequence_stale` ile reddedilir (F-15).
- Replay orijinal sonucu `replayed=true` ile döndürür, yanında güncel `current` görünümünü de verir. Fence yalnızca aynı oturum lease'i hâlâ yenileyebiliyorsa döner (F-04).
- `queue.cancel` idempotency tablosuna yazılmaz. İşlem durum gereği zaten idempotent: ikinci cancel `queue_not_waiting` döner.

## 8. Veritabanı geri yükleme ve fencing

- Her daemon başlangıcında rastgele 128 bit bir authority instance id (`ins_…`) üretilir. Bu id her lease ile birlikte saklanır.
- Fence doğrulaması bu id'nin çalışan instance ile aynı olmasını şart koşar.
- Sonuç olarak geri yüklenmiş veya kopyalanmış bir veritabanı eski bir token'ı **asla** yeniden geçerli kılamaz. Bu davranış testle doğrulandı (`testRestoredDatabaseNeverRevalidatesAnOldToken`).
- Restart tüm otoriteyi sonlandırır (D-051, değişmedi).
- Sınır: aynı kullanıcının veritabanını veya çalıştırılabilir dosyayı keyfi olarak değiştirmesine karşı koruma iddia **edilmez**.

## 9. Namespace izolasyonu

- `--test-namespace` ile çalışırken `--state-dir` zorunludur. `run` için `--runtime-dir` da zorunludur; `recover` için gerekmez.
- Yollar herhangi bir şey oluşturulmadan **önce** kontrol edilir:
  - Kanonik yol, var olan en derin üst dizinin `realpath` değeri üzerinden bulunur.
  - Çözülemeyen (dangling) bir sembolik bağlantı reddedilir (`unresolvable_path`).
  - Üretim kökleri, ürün klasörü, iç içe yerleşim (her iki yönde) ve state/runtime çakışması reddedilir.
- Handshake `expectedNamespaceKind` alanını kontrol eder (`namespace_mismatch`).
- Sentetik fixture kuralları değişmedi.
- İlk Mac koşusunda gerçek bir açık bulundu: dangling symlink ile oluşturulan takma ad fark edilmiyordu. Bu açık düzeltildi ve testi eklendi (§12).
- Sınır: bu izolasyon hatalara karşıdır. Kötü niyetli, aynı kullanıcıyla çalışan koda karşı koruma sağlamaz.

## 10. Kapanış ve eşzamanlılık

- **Kapanış (F-08).** Süren işlere grace süresinin yarısı tanınır. Ardından izlenen istemci soketleri kapatılır. Drain tamamlanmadan yapılan stop "unclean" olarak kaydedilir. Yalnızca daemon'un kendi soket node'u silinir.
- **Probe'lar (F-10):**
  - İşler kilit altında toplanır, probe'lar kilit dışında ayrı bir seri kuyrukta çalışır.
  - Sonuç yalnızca state, `since` ve generation değişmemişse uygulanır.
  - Aynı anda en fazla bir batch çalışır.
  - Reconcile sınırı, bir probe askıda kalsa bile cihazı karantinaya alır.
- **Sendable gözden geçirmesi.** `@unchecked Sendable` olarak işaretli tüm tiplerde değişebilir durum tek bir `NSLock` arkasında. `let` alanları publication'dan önce `init` içinde atanıyor.
- **Tam diff incelemesinde bulunan düzeltme.** Güvenlikle ilgili kalıcılık hatalarını `try?` ile yutan bir yer bulundu: `reconciling → quarantined` geçişi başarısız olduğunda hata atılıyor ve reconcile zamanlayıcısı sıfırlanıyordu, bu da sınırı yeniden başlatıyordu. `quarantineReconcilingLocked` ile düzeltildi: hata health'e ve log'a yazılıyor, zamanlayıcı korunuyor, cihaz `reconciling` durumunda kalıyor ve asla verilmiyor. Kalan `try?` kullanımları sunum okumaları, yalnızca audit yazımları veya başarısızlığında durumun fail-closed kaldığı canlılık adımlarıdır.
- **Snapshot cache (F-13).** Bir iptal isteği, görevin bittiğinin kanıtı sayılmaz. Askıdaki collector, kendi thread'i dönene kadar o thread'i tutar.

## 11. Kaynak sınırlama

| Limit | Değer |
|---|---|
| Global istek | 200/s, burst 400 |
| Süreç başına bağlantı | 8 |
| Süreç başına yeniden bağlanma | 10/s, burst 20 |
| Süreç başına oturum | 32 |
| Daemon genelinde eşzamanlı pahalı okuma | 4 (aşımda `server_busy` döner, beklemez) |
| Peer haritası | 1024 kayıt |
| Bağlantı başına (Phase 04'ten) | 20/s, burst 50; toplam 32 bağlantı |

- Süreç kimliği pid ile süreç başlangıç zamanından oluşur ve yalnızca atıf (attribution) içindir; kimlik doğrulama yapmaz.
- Çok sayıda süreç kullanan bir saldırgan bu limitlerle yalnızca sınırlanır, engellenmez.

## 12. Gerçek test sonuçları

Testler Mac'te, Remote Control oturumu üzerinden hedefli olarak koşuldu. Parametreler: `swift build -j 2`, `swift test -j 2 --parallel --num-workers 2`, filtre `LeaseKitTests|IPCKitTests|StateStoreTests|SRMDaemonTests|SessionCredentialTests`.

| Koşu | Çalışan | Geçen | Başarısız | Atlanan |
|---|---|---|---|---|
| 1 (ilk derleme) | 143 | 137 | **2** | 4 |
| 2 (düzeltmeler sonrası, son) | **143** | **139** | **0** | **4** |

- Her iki koşuda da çalışan = geçen + başarısız + atlanan (143 = 137 + 2 + 4; 143 = 139 + 0 + 4).
- Koşu 1'deki 2 başarısız test:
  1. `AuthorityTests.testEvictedRequestIsRefusedBySequence`: test yardımcısı açıkça verilen `seq` değerini kaydetmiyordu. Bu bir test hatasıydı; yardımcı düzeltildi. Test zayıflatılmadı.
  2. `NamespaceIsolationTests.testSymlinkAliasIsResolved`: **gerçek bir kod açığıydı.** Dangling symlink çözülemediği için takma ad fark edilmiyordu. `canonical` artık bu durumda `nil` döndürüyor, `validateTest` de `unresolvable_path` hatası fırlatıyor. Ayrıca ayrı bir dangling-link testi eklendi.
- Atlanan 4 test opt-in performans testleridir ve `SRM_DAEMON_PERF=1` ayarlanmadığı için çalışmadı: `testDaemonStartupIdleAndRoundTrip`, `testObservationCacheOverhead`, `testRestartAndRecoveryTimes`, `testStoreTransactionTimes`. Bu testler geçmiş sayılmaz.
- Smoke testleri ve çok süreçli (`MultiProcessTests`, gerçek `srmd`/`srm` süreçleri) testler yukarıdaki sayılara dahildir. `SRMDaemonTests` paketi 69 test çalıştırdı (4'ü atlandı) ve 10,9 s sürdü.
- Koşulmayanlar: tam suite koşulmadı (D-074). `HostIntelKit`, `ResourceKit`, `StorageKit`, `SimulatorKit`, `ProviderKit` ve `SRMCore` hedeflerinde değişiklik yok. CLI kodu değiştiği için `SRMCLITests` paketinin tamamı kapanışta ayrıca koşuldu: **40 çalıştı, 40 geçti, 0 başarısız, 0 atlandı** (exit 0; CLITests 14, Phase02CLITests 9, Phase03CLITests 10, SessionCredentialTests 5, StorageReasonTextTests 2). Bu koşuda basınç NORMAL (seviye 1), swap %95 doluydu.
- Diff incelemesi düzeltmesinden sonra `AuthorityTests` yeniden koşuldu: **28 çalıştı, 28 geçti, 0 başarısız, 0 atlandı** (xunit raporuyla doğrulandı; yeni `testFailedQuarantineTransitionIsRetriedAndStaysFailClosed` dahil). Build uyarısız. Basınç WARN, swap %94.
- Toplam benzersiz test: 143 + 35 + 1 = 179 çalıştı, 175 geçti, 0 başarısız, 4 atlandı (yinelenen testler bir kez sayıldı).

## 13. Gerçek performans gözlemleri

- **Ölçüm yapılmadı.** Tüm çalışma boyunca bellek basıncı WARN (seviye 2) idi; swap yaklaşık 14,76 / 15,36 GB doluydu (%96).
- Bu koşullarda release modunda yapılan bir ölçüm anlamlı olmazdı ve host'u zorlardı.
- Phase 04'te ölçülen 4,26 MB ve %0,19 değerleri kısa pencereli gözlemlerdir; bütçe kanıtı sayılmaz.
- Ölçüm backlog'a ertelendi (S-1403, M5).

## 14. Kalan riskler ve açık kararlar

- **S-01 açık (Q-034):** üretimde probe `UnverifiedWorkloadProbe` olduğu için üretim cihazları her lease'ten sonra karantinaya düşer. Bu fail-closed bir davranıştır.
- Aynı kullanıcıyla çalışan kötü niyetli koda karşı izolasyon **sağlanmaz**:
  - kimlik dosyası okunabilir;
  - veritabanı ve çalıştırılabilir dosya değiştirilebilir;
  - son kontrol ile `unlinkat` arasında yarış kalır.
  Tekrarlanan `stat` kontrolleri bu yarışları daraltır ama tamamen ortadan kaldırmaz.
- **Retention (Q-032):** bitmiş satırlar büyümeye devam ediyor. Strateji belgelendi, onay bekliyor (S-1401).
- `journal_size_limit` kesin bir WAL sınırı değildir.
- Askıda kalan bir probe veya collector thread'i öldürülmez.
- Kalıcı olarak hata veren bir store, recovery veya restart olana kadar sınırlı hızla yeniden denenir.
- **Q-030:** MCP ve uygulama için yalnızca bağlı (bound) istemci şartı hâlâ açık.
- Performans ölçülmedi (§13).
- Açık sorular: Q-021, Q-022, Q-023, Q-025, Q-026, Q-029, Q-031, Q-033.

## 15. Git durumu

- Çalışma dalı: `main` (Mac), baseline `0a8b2ec`, `origin/main` ile eşit.
- Bu aşamada **commit ve push yapılmadı.**
- Değişiklik özeti:
  - `Sources/` ve `Tests/` altında 28 değiştirilmiş dosya (+2397 / −436 satır).
  - Yeni dosyalar: `SessionCredentialFile.swift`, `SessionCredentialTests.swift`, `IsolationAndCacheTests.swift`.
  - Belgeler: `CLAUDE.md`, `AGENTS.md` ve 13 doküman güncellendi; bu rapor ve remediation matrisi eklendi.
- Remediation commit'i için Product Owner'dan **açık onay** istenecek. Push otomatik yapılmayacak, depo görünürlüğü değiştirilmeyecek.
- Mac üzerinde salt okunur doğrulama (2026-12-09 ~21:25 UTC):
  - `HEAD` = `origin/main` = `0a8b2ec`; remote `origin` = `https://github.com/onemsoft/simulator-resource-manager.git` (özel depo).
  - `git status --short`: 42 değiştirilmiş, 5 takip edilmeyen dosya.
  - `git diff --stat`: 42 files changed, 2617 insertions(+), 500 deletions(-) (diff incelemesi düzeltmesinden sonra). Bulut çalışma ağacıyla birebir aynı.
  - Dokümanlar Mac'e aktarıldıktan sonra 16/16 dosyanın sha256 değeri doğrulandı.

## 16. Codex inceleme hazırlığı

İnceleme için hazır olanlar:
- Bulgu bazlı matris: kaynak dosya, test adı ve kalan risk.
- Tehdit modeli güncellemesi: security-model §7.3 ve §7.6.
- Protokol ve şema belgeleri: ipc-protocol §6a/§6b, state-store §3a ve §7.
- Karar kayıtları: D-061…D-073.

İncelemecinin özellikle bakması önerilen noktalar:
1. `LeaseAuthority` sınır kontrolleri ve deadline retry.
2. `StateStore.idempotentWrite` transaction sınırları.
3. `NamespaceIsolation.canonical` ve `validateTest`.
4. `StaleSocket` / `InstanceLock`.
5. `DaemonServer.admit/stop`.
6. `SessionCredentialFile`.

**Verdict: READY WITH EXPLICIT LIMITATIONS.**
- Kod tarafında zorunlu ve faz kapsamındaki tüm bulgular düzeltildi; hedefli testler başarısızlık olmadan geçti.
- Sınırlar:
  1. Bağımsız inceleme yapılmadı.
  2. Performans ölçülmedi.
  3. S-01 açık.
  4. F-12 yalnızca strateji olarak var.
  5. Aynı kullanıcıya karşı izolasyon iddia edilmiyor.
- Bağımsız incelemeye girmeye engel bir durum yok. Phase 05 başlatılmadı ve onaysız başlatılmayacak.

## 17. Kabul kaydı (Product Owner, 2026-12-09 21:39 UTC)

Karar: **Phase 04-A — APPROVED FOR INDEPENDENT REVIEW.** Raporlanan düzeltmeler ve hedefli doğrulama sonuçları kabul edildi.

- IPC v2 ve SQLite şema v2 kabul edildi.
- Güncellenen fencing ve lease authority sözleşmeleri kabul edildi.
- Mevcut oturum kimlik bilgisi yönetimi (`--session-file`) kabul edildi.
- F-12 retention uygulaması M5'e ertelendi (S-1401).
- F-14 gözlem gizliliği sınırı belgelendiği haliyle kabul edildi.
- Gelecekteki MCP istemcileri için bağlantıya bağlı (connection-bound) oturumlar tercih edilir (Q-030, S-1404).
- Testler ve performans ölçümleri tekrarlanmayacak; doğrulanmış engelleyici bir kusur olmadan yeni remediation işi açılmayacak.
- Yerel remediation commit'i PO onayıyla oluşturuldu: `5ea25d0` (taban `0a8b2ec`). Depo özel kalıyor; onaysız push yok.
- M2 devam ediyor. Sıradaki adım: `0a8b2ec..5ea25d0` aralığının odaklı bağımsız Codex incelemesi. Phase 05 otomatik olarak başlatılmayacak.

