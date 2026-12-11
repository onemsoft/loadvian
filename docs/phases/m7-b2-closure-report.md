# M7-B.2 Targeted Security Closure — Rapor

Tarih: 2026-12-11 · Durum: **uygulandı, hedefli bağımsız doğrulama kapısında durdu.**
Production cleanup yürütmesi **kapalı** (D-140, D-155, D-158). Geri alınamaz simülatör silme **ertelenmiş** (D-154).
Push, release, M7-C merge, WidgetKit veya yeni ürün özelliği yok.

## 1. Kapsam ve baz

| | |
|---|---|
| Branch | `v1.1/m7-b-security-remediation` (aynı izole worktree) |
| Baz | `6902eacb4a8dc5fd0d2ff6fc95f1f2b60db4c3a5` (M7-B.1, Codex re-review: CONDITIONAL GO) |
| Girdi | Codex yeniden incelemesi (PO mesajı, 2026-12-11): H1 ve H4'te kalan High bulgular, Medium demo geçişi ve metadata, Debug/production ayrımı |
| Kararlar | D-156–D-159 (yeni); D-150–D-155 ve Q-050–Q-052 korunur |
| Commit | Bu rapordaki commit (rapor kendi hash'ini içeremez; hash thread'de ve `git log` ile) |

## 2. H1 — Restart kurtarma ve idempotency (D-156)

| Codex bulgusu | Düzeltme | Kanıt (test) |
|---|---|---|
| Restart sonrası, eski sahip hâlâ çalışırken başka bir uygulama örneği engeli kaldırabiliyordu | `reconcile`, kaydın asıl sahibi (aynı app instance + pid + süreç başlangıcı) değilse yalnız sahip süreç **kesin olarak sonlandıysa** kabul edilir; `alive` veya `unknown` → `cleanup_owner_active`, engel kalır. Liveness: `alive` yalnız aynı pid + başlangıç zamanı; `exited` yalnız pozitif kanıtla (süreç yok veya pid başka zamanda başlamış bir sürece ait); geri kalan `unknown`. Tick, bilinmeyen sahibi `uncertain` yapmaz. Doğrulanamayan sahip için rezervasyon verilmez | `testRestartTurnsStartedOperationsUncertainUntilReconciled` (Codex'in işaret ettiği test yeniden yazıldı: canlı ve bilinmeyen sahipte yabancı reconcile reddediliyor), `testReconciliationAfterTheOwnerExited`, `testUnknownOwnerStateKeepsTheOperationProtected` |
| `begin` yanıtı kaybolunca toparlanma kilitlenebiliyordu (`release` reddediliyor, bekleyen rapor yok) | `begin` aynı başlatılmış işlem için (sahip, instance, generation, kapsam, kimlik) idempotent: `replayed: true`, yeni başlatma yok. Uygulama yanıtsız `begin`'i bir kez daha sorar; belirsiz kalırsa dosyaya dokunmadan `finish(not_started)` gönderir (`release` değil); `not_started`, hiç başlamamış rezervasyonu da geri verir; yanıtsız rapor bekleyen olarak kalır | `testLostBeginResponseIsIdempotentAndEndsWithNotStarted`, `testLostBeginResponseIsRetriedOnceAndRunsOnce` (tek staging), `testAmbiguousBeginEndsWithNotStartedAndNeverMoves` |
| `finish` yanıtı kaybolunca tekrar çakışma alıyordu; uzlaştırıcı bekleyen raporlu kaydı atlıyordu | `finish` idempotent: aynı sonuç tekrar → `replayed`; son 32 bitmiş kimlik yalnız bellekte tutulur (yeni işlemle tekrarı ayırmak için yeterli, sınırlı); restart sonrası tekrar `not_found` = tutulan bir şey yok. Asıl sahip, `daemon_restart` kaydının sonucunu yine raporlayabilir; başka bir uncertain kayıt rapora değil uzlaştırmaya gider. Uzlaştırıcıda yalnız **yanıtsız** rapor bekler; yanıtlanan, zaten çözülmüş veya reddedilen rapor düşer, uzlaştırmayı engelleyemez. Dosya işlemi asla otomatik tekrarlanmaz | `testLostFinishResponseIsIdempotent`, `testReconcilerDropsAnsweredReportsAndRespectsOwnersAndIdentity` |
| Ledger okuma hatası ayrı bir durum olarak görünmüyordu | `cleanup.list` → `ledger: unavailable` + `ledgerReason`; workload reddi `cleanup_reserved` + `cause: ledger_unavailable`; fail-closed korunur, hiçbir kayıt otomatik silinmez; okuma `cleanup.list` ile yeniden denenir. Uygulama Storage sayfasında açıklama gösterir | `testLedgerLoadFailureIsExplicitAndFailsClosed` |

## 3. H4 — Kalıcı dosya sistemi kimliği (D-157)

| Codex bulgusu | Düzeltme | Kanıt (test) |
|---|---|---|
| v4 kaydı kök/nesne kimliği saklamıyordu, canlı uzlaştırıcı `approved: nil` gönderiyordu | **Schema v5**: `cleanup_operations` tablosuna `root_dev`, `root_ino`, `target_dev`, `target_ino` (açık, eklemeli `ALTER TABLE`; v4 ifadeleri değişmedi). `begin` DerivedData için kimliği zorunlu tutar ve yanıt vermeden önce yazar. Ürün uzlaştırıcısı yalnız kalıcı kaydı kullanır; kimliksiz otomatik kurtarma kaldırıldı | `testV4CleanupOperationsMigrateToV5WithIdentityColumns` (v4 → v5, eski satır kimliksiz korunur, 64-bit değerler gidip gelir), `testStoredOperationsSurviveARealStoreReopen` (gerçek StateStore'da kimlik restart'ı atlatır), `testBeginChecksOwner…` (kimliksiz begin → `invalid_params`) |
| Doğrulanmamış staged nesne geri konabiliyordu | Yalnız onaylı kimliğe sahip staged nesne exclusive rename ile geri konur ve sonra yeniden doğrulanır; farklı nesne → `unexpected_staged_object`, dokunulmaz | `testDirectorySubstitutedAfterObservationIsPutBackNotTrashed` (güncellendi), `testReplacedRootAndSubstitutedStagedObjectAreLeftUntouched` |
| Kök değişmişken veya yollar boşken `.completed` dönebiliyordu | Kök kimliği uyuşmazsa `root_replaced`, hiçbir şey taşınmaz. `completed` yalnız aynı nesne (`st_dev/st_ino`) Çöp Sepeti'nde bulunursa; bulunamazsa `object_not_found`, okunamazsa `trash_unreadable`; engel kalır, uygulama yönlendirici açıklama gösterir | `testReconcileAfterInterruption`, `testReconcileDetectsAReplacedRoot`, `testCompletionNeedsTheObjectInTheTrash` |
| Test, ürünün kullandığı yolu değil alt fonksiyonu doğruluyordu | Yeni `CleanupRecoveryPathTests`: `CleanupReconciler` → `LiveCleanupSystem` → `DerivedDataStager` zinciri, geçici kök ve sahte Çöp Sepeti ile, servisin kalıcı kimlik kaydından | `CleanupRecoveryPathTests` (4): kesinti sonrası geri koyma, Çöp Sepeti kanıtı, değişmiş kök ve yabancı staged nesne, eksik kimlik |

## 4. Kalan Medium ve Low bulgular

| Konu | Durum | Not |
|---|---|---|
| Demo geçişi `begin` beklenirken | **Düzeltildi** | Başarılı `begin` ile ilk mutasyon arasında iptal/mod/gate/namespace son kez kontrol edilir; yetki yoksa `not_started` raporlanır, hiçbir şey taşınmaz (`testDemoTransitionWhileAwaitingBeginStopsBeforeTheMove`) |
| Belirsiz sonuçlar | **Düzeltildi** (H1/H4 ile tutarlı) | Yanıt kaybı, süreç kesintisi ve kimlik belirsizliği aynı kurallarla uzlaştırılır |
| Metadata okuma/yazma | **Düzeltildi** | Tek `O_NOFOLLOW` descriptor, gerçek bayt sınırı (geçmiş 1 MiB, cache 8 MiB; büyük dosya yok sayılır); yazım baştan 0600 yeni dosya (`O_CREAT|O_EXCL`), mod doğrulanır, atomik rename; hata durumunda dosya kalmaz ve hata raporlanır; saklanan metadata genişlemedi (`PrivateFileTests`) |
| Saklanan metadata kapsamı | **Değişmedi** | Sanitize `~/…` konumlar, dosya içeriği yok |

## 5. Debug/production izolasyonu (D-158)

- Daemon, **default (production) namespace'te** `cleanup.reserve`'ü her derlemede `cleanup_namespace_refused` ile reddeder. Hold'lar yalnız izole `test` namespace'lerinde vardır. Böylece bir Debug uygulaması production daemon'ında build/test'leri bekletemez.
- Executor da bağlı daemon test namespace bildirmiyorsa hiçbir şey yapmaz (rezervasyon yok).
- Mevcut koordinasyon (lease, workload, onaylar) değişmedi; yeni koordinasyon motoru yok; mevcut namespace ve trusted-peer mimarisi kullanıldı.
- Gerçek güven sınırı: trusted app peer doğrulaması + namespace. Aynı kullanıcı olarak çalışan kötü amaçlı kod veya UI otomasyonu kapsam dışıdır.
- Sonuç: uygulama arayüzünden Debug cleanup deneyleri şu an yalnız testlerdeki izole daemon'larla mümkün; default namespace'te hold açmak production cleanup ile birlikte ayrı bir PO kararı gerektirir (Q-052).
- Kanıt: `testDefaultNamespaceRefusesCleanupHolds`, `testDefaultNamespaceServiceIsRefusedBeforeAnything`.

## 6. Kalıcı kayıt ve şema değişiklikleri

- `StoreSchema.currentVersion` 4 → **5**; `v5` = dört nullable `INTEGER` sütun; migration aynı işlemde (v3 → v4 → v5).
- `CleanupOperationRow.identity`, IPC `CleanupIdentityRecord` (`rootDevice`, `rootInode`, `targetDevice`, `targetInode`).
- IPC v5'e eklemeli, opsiyonel alanlar: `CleanupBeginParams.identity`, `CleanupReservation.identity/ownerState`, `replayed`, `CleanupListResult.ledger/ledgerReason`; yeni kodlar `cleanup_owner_active`, `cleanup_namespace_refused` (eski istemcilere `server_busy`).
- Staging girdisinin adı işlem kimliğidir; staged nesnenin kimliği hedef kimliğiyle aynıdır (rename inode'u korur). Staging klasörünün kimliği saklanmaz; her açılışta sahip, mod ve volume doğrulanır.

## 7. Kurtarma ve idempotency semantiği (özet)

| Durum | Sonuç |
|---|---|
| `begin` commit edildi, yanıt kayboldu | Tekrar `begin` → `replayed`; tek staging. Hâlâ belirsiz → `finish(not_started)` |
| `begin` hiç commit edilmedi, yanıt yok | `finish(not_started)` reserved kaydı geri verir |
| `finish` uygulandı, yanıt kayboldu | Aynı rapor → `replayed`; restart sonrası `not_found` = çözülmüş |
| Daemon restart, sahip yaşıyor | Kayıt `uncertain` kalır; yalnız sahip raporlar/uzlaştırır; diğerleri `cleanup_owner_active` |
| Sahip durumu bilinmiyor | Canlı kabul edilir; tick dokunmaz; engel kalır |
| Sahip kesin sonlandı | Herhangi bir güvenilir uygulama örneği kimliğe bağlı uzlaştırma yapabilir |
| Ledger okunamıyor | `ledger: unavailable`, workload'lar bekler, hiçbir şey silinmez, okuma yeniden denenir |

## 8. Çalıştırılan testler (gerçekten çalıştırıldı)

Bellek basıncı WARN (seviye 2): `-j 2`, `--parallel --num-workers 2`, yalnız etkilenen gruplar; tam regresyon ve benchmark yok.

| Grup | Sonuç |
|---|---|
| `CleanupReservationTests` 14, `CleanupCoordinationTests` 4 | geçti |
| `CleanupExecutorTests` 17, `CleanupRecoveryPathTests` 4, `StorageDashboardTests` 5 | geçti |
| `DerivedDataStagingTests` 9, `PrivateFileTests` 2, `CleanupReviewTests` 13 | geçti |
| `StateStoreTests` 32, `StateStoreSmokeTests` 1, `ProductionStoreTests` 4 | geçti |
| `IPCKitTests` (FramingTests 6, RuntimePathTests 12, SocketIOTests 5, Smoke 1) | geçti |
| **Toplam** | **129/129 geçti**, ilk koşuda 0 hata |
| `CleanupExposureTests`, `CapabilitiesTests` (MCP yüzeyi) | 2/2 geçti |
| `swift build -j 2 --build-tests` | başarılı |
| `git diff --check` | temiz |

Release binary yeniden incelendi (izole scratch derleme, kurulmadı, sonra silindi): `swift build -c release -j 2 --build-system native --product SRMApp`. SHA-256 `dc59e334677e5365fde6e4fe93c5204c12c9a61c715f14a5ac205d2a349f8f15`. `DerivedDataStager`, `systemTrashLookup`, `trashItem`, `SimctlDelete`, `deleteSimulator` için 0 sembol; `renameatx_np` import'u yok; `CleanupFeatureGate.compiledIn` → `mov w0, #0x0`; `LiveCleanupSystem.reconcileDerivedData` `"feature_disabled"` döndüren stub. (`PrivateFile` yazıcısı Release'de vardır: yalnız geçmiş/cache metadata dosyaları içindir, yıkıcı değildir.)

Çalıştırılmayanlar: tam regresyon, performans testleri, uygulamanın elle UI doğrulaması, iOS runtime testleri. Simülatör boot/shutdown/erase/silme yok; gerçek DerivedData veya Çöp Sepeti kullanılmadı.

## 9. Kalan dış yarış sınırları (Q-052 korunur)

- Hold yalnız katılımcı istemcileri durdurur. Loadvian dışından (Xcode, terminal) başlatılan bir build son kontrol ile rename arasında başlayabilir veya dizini kullanmaya devam edebilir; staging bunun durduğunu kanıtlamaz.
- `trashItem` yol alır; aynı kullanıcıyla çalışan kötü amaçlı kod son kontrol ile çağrı arasında müdahale edebilir; sonuç kimlik kontrolü bunu sonradan fark eder, engellemez.
- Çöp Sepeti araması yalnız üst düzeyi okur (≤ 10.000 girdi) ve macOS gizlilik denetimi okumayı engelleyebilir; o durumda sonuç `trash_unreadable`, engel kullanıcı onayına kadar kalır.
- Xcode/`simctl` ile koordinasyon iddiası yok; özel CoreSimulator API'leri incelenmedi; simülatör silme ertelenmiş.

## 10. Güncellenen M7-D kabul maddeleri (`docs/release-plan.md` §M7-D)

1. Yayımlanmış v1.0.0 store kopyasından **v3 → v5** geçişi (veri karşılaştırması, eski oturum/lease/kuyruk yetkilerinin sonlanması, uncertain kayıtlar, commit öncesi kesinti ve yeniden açılış).
2. Karma sürüm: v1.0 istemciler ↔ v1.1 daemon ve tersi, uçtan uca; yeni kodlar `server_busy` olarak; iki sürümün aynı state dizininde eşzamanlı yazma yetkisi alamaması (iki başlatma sırası).
3. Güvenli downgrade/kurtarma politikası (Q-050): v1.0'ın v5'i, v1.1'in bilinmeyen ileri şemayı reddetmesi; geri dönüş geçiş öncesi tutarlı yedekten; şema numarası elle düşürülmez.
4. İmzalı paket kontrolleri: sürümler, Release compile-out, default namespace'in hold reddi, Debug/production state ayrımı, M7-C merge sonrası demo/canlı Simülatör özeti ayrımı.

## 11. Değişen dosyalar

- Daemon/IPC/store: `Sources/SRMDaemon/{CleanupReservations,RequestRouter,WorkloadCoordinator}.swift`, `Sources/IPCKit/{CleanupMessages,Protocol}.swift`, `Sources/LeaseKit/LeaseReason.swift`, `Sources/StateStore/{Schema,StateStore,StoreTypes}.swift`, `Sources/SRMCLI/LeaseReasonText.swift`
- Depolama/uygulama çekirdeği: `Sources/StorageKit/{DerivedDataStaging,CleanupAuthorization,PrivateFile}.swift` (`PrivateFile` yeni), `Sources/SRMAppCore/{CleanupExecution,StorageDashboard}.swift`
- Uygulama: `Sources/SRMApp/{AppModel,AppModel+Cleanup,StorageView}.swift`, `Localizable.xcstrings` (10 en/tr anahtar)
- Testler: `CleanupReservationTests`, `CleanupExecutorTests`, `DerivedDataStagingTests`, `ProductionStoreTests`; yeni `CleanupRecoveryPathTests`, `PrivateFileTests`
- Doküman: `docs/storage-cleanup.md` §6–§8, `docs/ipc-protocol.md` §10, `docs/state-store.md` §3d, `docs/decision-log.md` D-156–D-159, `docs/open-questions.md` Q-050, `docs/release-plan.md` §M7-D, bu rapor

## 12. Kapı

Durum: **hedefli bağımsız doğrulama bekleniyor.** Production cleanup kapalı, simülatör silme ertelenmiş. Ek implementasyon, geniş güvenlik denetimi veya yeni milestone başlatılmadı.
