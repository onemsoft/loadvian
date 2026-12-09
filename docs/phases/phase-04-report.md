# Faz 04 Raporu — Simulator Pool & Exclusive Leasing

Tarih: 2026-12-09 · **Durum: kabul kapısında, Product Owner onayı bekleniyor** · Referans host: MacBook Pro M4 (Mac16,1), 16 GB, macOS 27.2.1, Xcode 27.2, Swift 6.4.2 · Bellek basıncı faz boyunca **WARN** (seviye 2), swap ~15,4–16,5 GB / 16–17 GB.

Etiketler: **implemented** (kod var), **fixture-verified** (sentetik veriyle test), **live-verified** (referans Mac'te gerçek süreçlerle, test namespace), **deferred** (sonraki faz).

## Yönetici özeti

**Karar: READY WITH EXPLICIT LIMITATIONS.**

Tek otoriteli, yerel, çok süreçli kiralama temeli tamamlandı: ön planda çalışan `srmd`, sürümlü Unix socket IPC (v1), SQLite WAL durum deposu, oturumlar, münhasır lease durum makinesi, fencing token'ları, FIFO kuyruk, reconciliation/quarantine, recovery modu ve tanılama CLI'ı. Mac'te tam paket **307/307** geçti (98'i yeni; 4 performans testi opt-in). Lease mutasyonları yalnızca sentetik cihazlı izole test namespace'inde çalışır; gerçek simülatörler yalnızca `unmanaged` olarak gözlemlenir. Hiçbir simülatör oluşturulmadı, boot edilmedi, kapatılmadı, silinmedi; LaunchAgent kurulmadı.

Açık sınırlamalar: üretimde iş yükü atfı doğrulanmadığı için (S-01) her lease sonu cihazı **karantinaya** alır ve üretimde karantinadan çıkış yolu yoktur (Q-016/Q-033); yük testi yalnızca hafif düzeyde yapıldı (host WARN); oturum token'ları ve peer kontrolleri aynı kullanıcıya karşı yalnızca işbirlikçi korumadır.

## 1. Faz 03 düzeltmeleri

| Kod | Düzeltme | Durum |
|---|---|---|
| R-015 | Reclaimable yalnızca üst sınır (allocated); private boyut garanti minimum değil (D-048) | Tamam, testli |
| R-016 | Plan açıklamaları `StorageReasonCode` + argümanlar (S-1306), İngilizce metin yalnızca CLI'da (D-047) | Tamam, testli |
| R-017 | Tarama durdurma kontrolleri N girdide **veya** 0,25 s monotonik sürede (D-049) | Tamam, testli |
| R-018 | DerivedData hash'i sürüme bağlı sezgisel; eşleşme temizlik yetkisi vermez (D-050, Q-027 açık) | Tamam, belgeli |

Mac'te 209/209 test; Faz 03 kabul commit'i `777ccd1` (yerel, Onur onayıyla, push yok).

## 2. Baseline / Git

- Mac `main` HEAD `777ccd1` (Faz 03 kabul), `origin/main` `e67e83b`; yerel `main` origin'in 1 commit önünde. Push yapılmadı.
- Faz 04 kodu ve dokümanları yerel commit olarak eklendi, push yok (§17).
- Depo private (önceki fazda `gh api` ile doğrulandı).

## 3. Modüller

| Modül | İçerik | Bağımlılık |
|---|---|---|
| `LeaseKit` | 70 reason code, kayıtlar, `LeaseTiming`/`LeaseLimits`, geçiş tabloları, fence doğrulama, `InvariantChecker` (I1–I8) — saf, I/O yok | `SRMCore` |
| `StateStore` | SQLite sarmalayıcı, şema v1, transaction'lar, DB düzeyinde değişmezler, recovery girişi/onayı | `LeaseKit`, sistem `SQLite3` |
| `IPCKit` | Protokol zarfları, framing, Unix socket, peer kimliği, runtime yolları, instance lock, rate limiter, istemci | `LeaseKit` |
| `SRMDaemon` | `LeaseAuthority`, `RequestRouter`, `DaemonServer`, `SnapshotCache`, yapılandırma, iş yükü probe'ları | yukarıdakiler + salt okunur toplayıcılar |
| `srmd` | `run`, `recover [--acknowledge]`, `version` | `SRMDaemon` |
| `SRMCLI` | `daemon status`, `pool list`, `sessions list`, `leases list/inspect/acquire/renew/release`, `LeaseReasonText` | `IPCKit` |

Yeni üçüncü taraf bağımlılığı yok (D-024). Sürüm `0.4.0-dev+phase04`. Yaklaşık 5 800 satır yeni üretim kodu.

## 4. Daemon mimarisi

Ayrıntı: `docs/daemon-architecture.md`. Ön plan süreci; açılışta güvenli dizin kontrolü (yeniden izin vermez), `flock` instance kilidi (ikinci örnek exit 75, mevcut daemon'a **asla sinyal göndermez**), yalnızca kilit altında ve yalnızca kendi uid'ine ait, bağlantı reddeden socket düğümü için eski socket temizliği (D-057), depo açılışı, önceki örneklerin otoritesinin sonlandırılması (D-051). Accept, bağlantı başına serve ve tick thread'leri; sinyaller ayrı bir dispatch kuyruğunda. Graceful stop: yeni bağlantı yok, işler boşaltılır, temiz kapanış kaydı, kendi socket'i silinir, kilit bırakılır.

**Live bulgu [V]:** İlk sürümde SIGTERM `srmd`'yi SIGTRAP ile düşürüyordu: top-level kodda yazılan signal handler closure'ı Swift 6'da main actor'e izole sayılıyor, handler sinyal kuyruğunda çalışınca runtime izolasyon kontrolü (`dispatch_assert_queue`) trap ediyordu. Handler kurulumu nonisolated bir fonksiyona taşındı; repro'da exit 0, socket siliniyor, log `drained=true`.

## 5. IPC sözleşmesi

Ayrıntı: `docs/ipc-protocol.md` (D-054). 4 bayt big-endian uzunluk + JSON. İstek ≤ 64 KiB, yanıt ≤ 1 MiB, 32 bağlantı, idle 30 s, frame 5 s, yazma 5 s, bağlantı başına 20 istek/s (burst 50). 17 sabit metot; genel "execute" yok; istemci kimlikleri `[A-Za-z0-9._:-]{1,64}`. Hatalar `{code, args, retryable}`, serbest metin yok (D-045/D-047 ile uyumlu). Mutasyon metotları varsayılan namespace'te `not_test_namespace`, recovery'de `recovery_mode`. Oturum başına `requestId` + parametre özeti ile idempotency.

## 6. SQLite şeması ve transaction'lar

Ayrıntı: `docs/state-store.md`. WAL, `synchronous=FULL`, `foreign_keys=ON`, `trusted_schema=OFF`, `NOFOLLOW` ile açılış; her yazma tek `BEGIN IMMEDIATE` transaction'ı. 13 tablo. DB düzeyinde: cihaz başına tek aktif lease (kısmi unique index), `(device, fence)` tekil, fence ve epoch azalmaz, namespace değişmez, bitmiş lease/oturum yeniden aktif olmaz, lease kimliği değişmez, sahiplik kanıtı yalnızca eklenir (trigger'lar). Açılışta önce salt okunur inceleme; yabancı/yeni/bozuk dosya **asla değiştirilmez veya silinmez**. Migration hatası tamamen geri alınır.

**Live bulgu [V]:** `SQLITE_OPEN_NOFOLLOW` yolun herhangi bir bileşenindeki symlink'i reddediyor (`/tmp`, `/var` → `/private/...`; hata 1550). Üst dizin `realpath` ile çözülüyor, dosya adının kendisi çözülmüyor (symlink veritabanı dosyası hâlâ reddedilir).

## 7. Lease durum makinesi

Ayrıntı ve diyagramlar: `docs/simulator-leasing.md` §9. Cihaz: `available → leased → reconciling → available | quarantined`; `leased → available` geçişi tabloda yok, yani **bırakılan veya süresi dolan lease cihazı kullanılabilir yapmaz** (D-055). Lease: `active → ended(reason)`; ended terminal. Oturum: `active → closed | expired | holder_lost | authority_lost`; hepsi terminal. TTL varsayılan 30 dk (1 s – 8 sa), 120 s grace. Kuyruk: havuz başına katı FIFO, bekleyen varken doğrudan acquire `queue_has_waiters` (D-060).

## 8. Fencing ve oturumlar

Fence `{namespaceId, epoch, deviceId, generation}`; generation her grant'te transaction içinde artar; epoch yalnızca recovery onayıyla artar; yeni depo yeni namespace id alır. Renew/release dört alanı ve oturumu doğrular. Oturum: 256 bit token bir kez döner, yalnızca SHA-256 saklanır, sabit zamanlı karşılaştırma. Bağlı oturum bağlantı kapanınca `holder_lost`; bağlı olmayan CLI oturumu `SRM_SESSION_ID`/`SRM_SESSION_TOKEN` ile sürdürülür (D-058). Yeniden bağlanma veya resume bitmiş otoriteyi **geri getirmez**. Deadline'lar bellek içi monotonik (`CLOCK_MONOTONIC_RAW`, uyku dahil); kalıcı zaman damgaları bilgi amaçlı (D-052).

## 9. Karantina

Lease sonu → `reconciling`; probe `idle | busy | unknown`. Üretim probe'u `UnverifiedWorkloadProbe` her zaman `unknown` döner (S-01 doğrulanmadı: atıf eksikliği boşta olmak demek değildir) → cihaz **hemen** `quarantined(workload_unknown)`. `busy` 5 s'de bir yeniden denenir, 10 dk sınırında `quarantined(reconcile_timeout)`. Karantinadan çıkış yalnızca test namespace'inde (`pool.resolve_quarantine`, sentetik cihaz); üretim yüzeyi güvenilir onay yüzeyine bağlı (Q-016, Q-033). Otomatik yeniden atama, reset veya silme yok.

## 10. Çökme kurtarma

Ayrıntı: `docs/recovery-model.md` (D-056). Restart (temiz veya çökme) tüm otoriteyi bitirir (D-051): oturumlar `authority_lost`, lease'ler `authority_lost_restart`, cihazlar `reconciling`, kuyruk iptal. Recovery tetikleyicileri: bozuk dosya, integrity hatası, desteklenmeyen şema, migration hatası, değişmez ihlali, fence sürekliliği, kalıcılık hatası. Recovery modunda mutasyon yok, satırlar dokunulmadan kanıt olarak kalır, havuz görünümü etkin olarak `quarantined`. Çıkış yalnızca daemon dururken `srmd recover --acknowledge`: integrity kontrolü, tüm lease'leri iptal, tüm cihazları karantina, fence'leri en yüksek lease fence'ine yükselt, epoch + 1, değişmez kontrolü. Okunamayan depo otomatik onarılmaz (Q-029).

Not: Roadmap'teki eski çıkış kriteri "daemon restart keeps leases" bilinçli olarak tersine çevrildi (D-051); roadmap güncellendi.

## 11. Eşzamanlı istemci doğrulaması

| Senaryo | Sonuç |
|---|---|
| Aynı depoya iki SQLite bağlantısı, 8 eşzamanlı acquire, tek cihaz | 1 grant, 7 `device_not_available` [fixture] |
| In-process daemon, 12 eşzamanlı IPC istemcisi, tek cihaz | 1 grant, 11 red [fixture] |
| 8 ayrı `srm` süreci aynı cihaz için | 1 exit 0, 7 exit 2 [live, test namespace] |
| CLI süreçleri arasında acquire → renew → release; sahte (eski generation) fence | renew/release başarılı; sahte fence reddedildi [live] |
| İkinci `srmd` | exit 75, ilk daemon çalışmaya devam ediyor [live] |
| SIGKILL + yeniden başlatma | eski lease'ler `authority_lost_restart`, cihazlar `reconciling` [live] |
| SIGTERM | exit 0, socket silindi [live] |
| Bağlı oturumlu istemcinin kopması | `holder_lost`, cihaz reconciliation'a [fixture] |
| DB'yi doğrudan değiştirme girişimleri (ikinci aktif lease, fence düşürme, epoch düşürme, yeniden aktifleştirme, kanıt silme) | trigger/index ile reddedildi [fixture] |

Ağır stres testi yapılmadı (host WARN, brief gereği).

## 12. Test sonuçları

- Tam paket Mac'te: **307/307** (`swift test -j 2 --parallel --num-workers 2`), derleme uyarısız. Faz 03 sonunda 209 testti.
- Yeni test hedefleri: `LeaseKitTests` (13), `StateStoreTests` (25), `IPCKitTests` (17), `SRMDaemonTests` (Authority 13, Server 19, MultiProcess 5, Performance 4 opt-in). Not: paralel çalıştırıcı geçen/atlanan sayısını ayrıca yazdırmıyor; "307/307" tüm testlerin tamamlanıp hata satırı olmamasına dayanıyor; perf testleri ortam değişkeni olmadan `XCTSkip` ile atlanıyor.
- Geliştirme sırasında bulunan ve düzeltilen hatalar: SIGTERM trap'i (§4), SQLite NOFOLLOW/symlink (§6), fixture görünen adı doğrulaması (boşluklu adlar için ayrı `isSafeDisplayName`), Swift 6 eşzamanlılık derleme hataları.

## 13. Performans

Opt-in testler (`SRM_DAEMON_PERF=1`, `Tests/SRMDaemonTests/PerformanceTests.swift`), host **WARN**, swap ~15,8/17,4 GB. Hafif yük, ağır stres yok. Her değer tek koşunun ölçümüdür; ekstrapolasyon yapılmadı. "Release" sütunu release derlenmiş `srmd` binary'sini ölçer; istemci (test paketi) her iki sütunda debug'dır. Bellek = `phys_footprint`; RSS yalnızca karşılaştırma için.

| Ölçüm | Debug | Release |
|---|---|---|
| Başlangıç → ilk `hello`, yeni depo | 25,5 ms | 19,3 ms |
| Başlangıç → ilk `hello`, mevcut depo | 30,9 ms | 24,6 ms |
| Boşta footprint, test namespace (30 s pencere) | 4,44 MB (RSS 10,4 MB), 5 thread | 4,29 MB (RSS 10,1 MB), 5 thread |
| Boşta CPU, test namespace (tick 250 ms) | %0,22 | %0,20 |
| Boşta, varsayılan namespace + gözlem önbelleği | 4,31 MB (RSS 10,7 MB), %0,23 CPU | 4,26 MB (RSS 9,8 MB), %0,19 CPU |
| Gözlem önbelleği maliyeti (footprint farkı) | ölçülebilir fark yok (≈ −0,1 MB, gürültü içinde) | aynı |
| `hello` round-trip, aynı bağlantı (n=200) p50 / p95 / p99 | 0,56 / 0,71 / 1,01 ms | 0,49 / 0,63 / 0,71 ms |
| `daemon.status` round-trip (n=60) p50 / p95 | 2,04 / 2,39 ms | 1,68 / 1,96 ms |
| Bağlan + `hello` + kapat (n=100) p50 / p95 | 0,16 / 0,27 ms | 0,16 / 0,25 ms |
| `resources.snapshot` (önbellekten, n=40) p50 / p95 | 1,0 / 1,3 ms (ikinci koşuda 4,4 / 5,1 ms) | 4,5 / 5,1 ms |
| `lease.acquire` IPC (n=64) p50 / p95 / max | 2,68 / 3,47 / 5,38 ms | 2,52 / 2,94 / 5,45 ms |
| `lease.release` IPC (n=64) p50 / p95 / max | 2,68 / 3,37 / 4,26 ms | 2,41 / 3,42 / 9,43 ms |
| Footprint, 64 lease döngüsünden sonra | 5,39 MB (RSS 12,4 MB), 7 thread | 5,19 MB (RSS 11,1 MB), 7 thread |
| Depo boyutu, 64 lease + 258 audit olayından sonra | DB 212 KiB + WAL 2,6 MiB | aynı |
| Çökme sonrası yeniden başlatma, 32 aktif lease / 4 oturum | 36,5 ms; 32 lease ve 4 oturum sonlandırıldı | 31,2 ms |
| `srmd recover` (tanı, normal depo; süreç başlatma dahil) | 71 ms, exit 0 | 70 ms |
| SQLite grant transaction'ı, doğrudan (n=128) p50 / p95 / max | 0,21 / 0,37 / 1,18 ms | — |
| SQLite release transaction'ı (n=128) p50 / p95 / max | 0,17 / 0,41 / 2,11 ms | — |
| 128 fixture kaydı (tek transaction) | 7,3 ms | — |
| Değişmez kontrolü / `integrity_check` (128 cihaz) | 0,43 / 0,31 ms | — |
| Binary boyutu | 7,0 MB | 5,3 MB |

Yorum:
- IPC lease gecikmesinin (~2,5 ms) çoğu SQLite transaction'ı değil (~0,2 ms): `synchronous=FULL` altında WAL fsync'i ve bağlantı başına serileştirme. Hedef için yeterli; Faz 09'da profil çıkarılmalı.
- WAL 2,6 MiB'a kadar büyüdü; checkpoint varsayılan (1 000 sayfa) eşikle çalışıyor. Uzun süreli büyüme ölçülmedi.
- İlk koşuda release'te tek bir 300 ms "yeni depo" başlangıcı görüldü (soğuk önbellek olduğu varsayılıyor); tekrar koşuda 19 ms. Tek örnek olduğu için kesin değil.
- Normal basınç değerleri yok; tüm sayılar WARN altında ve swap neredeyse dolu iken alındı.

## 14. Güvenlik değişmezleri

Tehdit modeli T1–T17 ve gözden geçirici soruları: `docs/security-model.md` §7. Formal değişmezler I1–I12: `docs/simulator-leasing.md` §9.5. Özet: başka kullanıcılar dışarıda (0600/0700, euid); aynı kullanıcı süreçleri **işbirlikçi eş** (peer pid ve token kimlik doğrulama değildir); keyfi komut çalıştırma yok; argv/ortam/kimlik bilgisi saklanmaz; zaman damgası deadline olarak kullanılmaz; ad eşleşmesi cihazı yönetilen yapmaz; belirsizlik otorite verir değil, alır.

## 15. Bilinen sınırlamalar

1. Üretimde iş yükü atfı yok → her lease sonu karantina; üretim karantinadan çıkamaz (Q-016/Q-033). Faz 04'te üretimde yönetilen cihaz zaten yok.
2. Gerçek simülatörler yönetilmiyor; reset politikaları, warm pool, oluşturma günlüğü ertelendi.
3. Bağlı olmayan CLI oturumunun token'ı ortam değişkeninde; aynı kullanıcıdaki başka süreç kullanabilir (Q-030).
4. Fuzzing yapılmadı (Faz 09); yük testleri hafif.
5. Bitmiş oturum/lease satırları budanmıyor (Q-032); audit 10 000 ile sınırlı.
6. Okunamayan depo için otomatik yol yok, elle kenara alma belgeli (Q-029).
7. LaunchAgent/otomatik başlatma yok (Q-031); daemon kullanıcı tarafından ön planda başlatılır.
8. Tüm ölçümler WARN basınçta; normal basınç değerleri yok.

## 16. Açık kararlar

Yeni: Q-029 (okunamayan depo), Q-030 (bağlı olmayan oturumlar), Q-031 (LaunchAgent), Q-032 (saklama süresi), Q-033 (üretim karantina çözümü). Süren: Q-016 (güvenilir onay yüzeyi), Q-021, Q-022, Q-023, Q-025, Q-026, Q-027, Q-028, S-01. Yeni karar kayıtları D-051…D-060 (Proposed).

## 17. Yerel commit durumu

Product Owner 2026-12-09 19:58 UTC'de yerel commit'i onayladı ("Evet, yerel commit (push yok)"). Faz 04 tek bir yerel commit olarak `main` üzerine eklendi (hash: `git log -1`); push yapılmadı, `main` origin'in 2 commit önünde.

## 18. Yetkisiz mutasyon olmadığının beyanı

- Simülatör oluşturma/boot/clone/shutdown/erase/delete: **yok**. Çalıştırılan tek simctl komutu varsayılan namespace gözlem testinde `simctl list -j` (salt okunur).
- SimSlim optimize/restore: yok. Depolama temizliği: yok. Build çalıştırma/zamanlama: yok.
- Süreç sinyali: yalnızca testlerin ve tanılamanın kendi başlattığı `srmd` alt süreçlerine (SIGTERM/SIGKILL). Başka süreç sinyallenmedi.
- LaunchAgent, TCP, root, telemetri, bulut: yok. Kurulum: yok. Git push: yok.
- Mac'te test dışı yazılan dosyalar yalnızca `.build/` altında (loglar, ölçüm çıktıları, transfer arşivleri) ve testlerin kendi geçici dizinleri.

## 19. Codex (güvenlik) hazırlığı

Gözden geçirme için: `docs/security-model.md` §7 (varlıklar, sınır, T1–T17 kontrol/doğrulama/kalan risk, 4 soru), `docs/ipc-protocol.md`, `docs/state-store.md` (trigger'lar), `docs/recovery-model.md`, `simulator-leasing.md` §9.5 (I1–I12). Odak önerisi: `StaleSocket.clear` TOCTOU penceresi, bağlı olmayan oturum token'ı (Q-030), bağlantı başına rate limit, DB trigger'larının aynı kullanıcı tarafından kaldırılabilmesi (tespit, önleme değil).

## 20. Faz 05 önerisi

Faz 05 (Resource Policy Engine & Build Coordinator) ancak ayrı GO ile başlamalı. Öneri: önce S-01'i (boot edilmiş bir simülatörde atıf doğrulaması) onaylı bir pencerede kapatmak, çünkü üretim reconciliation'ı ve dolayısıyla gerçek cihaz kiralama buna bağlı; ardından Q-016 için minimal güvenilir onay yüzeyi tasarımı; Q-030 ve Q-031 kararları; normal basınçta ölçüm penceresi (Q-023/Q-026). D-009'daki öneri (Faz 05 ile minimal `srm mcp`) hâlâ geçerli ama MCP ayrı onay ister.

**Karar: READY WITH EXPLICIT LIMITATIONS.** Faz 04 kabul kapısında duruyor; Faz 05'e geçilmedi.
