# M7-B.1 Security Remediation — Rapor

Tarih: 2026-12-11 · Durum: **uygulandı, bağımsız Codex güvenlik yeniden incelemesi (re-review) kapısında durdu.**
Production cleanup yürütmesi **kapalı** kalır (D-140, D-155). Push yok, release yok, M7-C ve web sitesi değişikliği yok.

## 1. Branch ve baz

| | |
|---|---|
| Branch | `v1.1/m7-b-security-remediation` (izole worktree `.claude/worktrees/m7-b-security-remediation`) |
| Çıkış noktası | `dbe1b96d2832f6d8e2aef0f49a38bd3ff9d9c39c` (review scope) |
| İncelenen kod | `be96da388dd63cab166ae5cc180c48f7d89e4ec1` · doküman merge `d86c8ad` |
| Codex raporu | `docs/reviews/m7-b-codex-security-review.md` (Codex yerel thread geçmişinden birebir alındı) |
| Re-review commit'i | Bu rapordaki commit (hash thread'de ve `git log` ile; rapor kendi hash'ini içeremez) |
| Karar aralığı | D-150–D-155 (M7-C: D-143–D-149); açık sorular Q-050–Q-052 |

## 2. Bulgu matrisi

Durumlar: **Düzeltildi** · **Kısmen azaltıldı** · **Çözülmedi** · **Ertelendi**.

| Bulgu | Durum | Ne yapıldı | Kanıt (test) |
|---|---|---|---|
| H1 Rezervasyon yaşam döngüsü | **Düzeltildi** | Sahip (app instance + pid + süreç başlangıç zamanı), işlem, hedef ve daemon generation'a bağlı kayıt; durumlar reserved/executing/uncertain; `cleanup.begin` işlemden hemen önce doğrular ve executing kaydını dönmeden önce SQLite'a yazar (TTL yok); uygulamadaki `reservationHeld` boolean'ı kaldırıldı; restart → uncertain; sahip süreç ölürse → uncertain; erken release yalnızca reserved durumda; başarısız finish raporları app tarafından tekrar gönderilir; uncertain kayıt reconcile edilene kadar tutulur; store yüklenemezse fail-closed | `CleanupReservationTests` (8), `testStoredOperationsSurviveARealStoreReopen`, `testExecutingOperationOutlivesTheTTL…`, `testBeginChecksOwnerInstanceGenerationScopeAndState`, `testRestartTurnsStartedOperationsUncertain…`, `testOwnerExitUncertainReportsAndPersistenceFailures` |
| H2 Atomik workload koordinasyonu | **Düzeltildi** | Rezervasyon `WorkloadCoordinator` kilidi altında oluşturulur; submit, start ve tüm FIFO değerlendirmeleri (tick, completion, cancel) aynı kilit altında kontrol eder; global kilit/polling yok | `testWorkloadAdmissionStartAndFIFOAreAtomic…`, `testStartAndCompletionDrivenEvaluationAreGated` |
| H3 Simülatör yaşam döngüsü | **Düzeltildi** (katılımcı istemciler için) | Rezervasyon `LeaseAuthority` kilidi altında (managed/leased/busy ise ret); acquire (açık cihaz), renew, havuz seçimi ve kuyruktan verme, enroll/unenroll, karantina çözümü, power authorize rezerve cihazı reddeder/atlar; completion/release raporları etkilenmez | `testSimulatorTransitionsAreRefusedForAReservedDevice`, `testEnrollmentIsRefusedForAReservedUnmanagedDevice` |
| H4 Dosya sistemi kimliği / TOCTOU | **Düzeltildi** (yer değiştirme yarışı) · in-use yarışı **kısmen azaltıldı** | Kök `O_NOFOLLOW_ANY` ile açılıp `st_dev/st_ino` ile sabitlenir; aynı volume'da özel staging (`.loadvian-cleanup`, 0700); `renameatx_np(RENAME_EXCL)` ile tam dizin girdisi taşınır; staged kimlik onaylı kimlikle eşleşmezse exclusive geri konur veya korunur; yalnız doğrulanmış nesne Trash'e gider ve sonuç kimliği doğrulanır; hiçbir şey ezilmez/silinmez | `DerivedDataStagingTests` (8): doğru nesne, dizin değişimi, symlink değişimi, ad dolu → koruma, kök/ata symlink, staging çakışması ve güvensiz staging, Trash hatası → restore / doğrulanamayan sonuç → uncertain, kesinti sonrası reconcile |
| H5 Geri alınamaz simülatör silme | **Ertelendi** | `simctl delete` adaptörü kaldırıldı; planlama aday gösterir, yürütme `simulator_deletion_deferred` ile reddeder; preflight eksikleri düzeltildi (build/test etkinliği, kabul edilmiş workload, Simulator.app) | `testSimulatorDeletionIsDeferred`, `CleanupReviewTests` simülatör preflight testi |
| M Onay zamanı/kimliği | **Düzeltildi** | Kimlik sheet açılırken alınır, onay butonu ondan sonra açılır; değişirse `changed_since_review`; tüketimde tüm kapsam (plan, işlem, hedef, kimlik, risk, geri alınabilirlik, tahmin); monoton saat; tek kullanım; tehdit modeli dokümante | `testApprovalExpiryUsesTheMonotonicClock`, `testApprovalExpiringBeforeConsumptionIsRefused`, `testChangesBetweenApprovalAndExecutionAreRefused`, `CleanupReviewTests` |
| M Belirsiz sonuçlar | **Düzeltildi** | not_started / completed / uncertain ayrımı; başlatma sonrası iptal/zaman aşımı/doğrulanamayan sonuç = uncertain (failed değil); hold korunur; otomatik tekrar yok; reconcile akışı | `testUncertainOutcomeKeepsTheHold…`, `testReconcilerResolvesFromObservedState…` |
| M Demo izolasyonu | **Düzeltildi** (birim), UI elle doğrulanmadı | Mod/gate/pin her öğede ve begin öncesi yeniden okunur; demoya geçiş yürütmeyi iptal eder; canlı sonuçlar demoda gizlenir; Simülatörler demo özeti gerçek envanter/kapasite göstermez; demo yürütme imkânsız | `testModeChangeIsReadAtEveryOperationBoundary`, `testGateOffOrDemoTouchesNothing` |
| M IPC v4/v5 uyumu | **Düzeltildi** | v5'e özgü hata kodları v2–v4 isteklerine yeniden denenebilir `server_busy` (`args.cause`) olarak gider; negotiation değişmedi | `testOnlyTheVerifiedAppCanReserveAndOlderClientsGetACodeTheyKnow`, `testCompatibilityMappingCoversEveryV5Code` (router, header v3/v4) |
| Release savunması | **Düzeltildi** | Staging motoru Release'de derlenmez; gate sabit false; §8 | Binary incelemesi (§8) |
| L Tarama bütçesi kapsamı | **Düzeltildi** (doküman) | 180 s / 2M bütçesinin yalnız ağaç yürüyüşünü kapsadığı yazıldı | — |
| L Geçmiş/önbellek sınırı | **Düzeltildi** | Geçmiş ≤ 1 MiB, tarama önbelleği ≤ 8 MiB okunur; ikisi de 0600 yazılır | Derleme + mevcut dashboard testleri |
| L Saklanan metadata | **Kısmen azaltıldı** | Dosya izni 0600; içerik zaten sanitize `~/…` yollar, dosya içeriği yok; daha fazla küçültme gerekmedi | — |
| L Demo fixture dokümanı | **Düzeltildi** | Üç tam fixture adı yazıldı (`Demo*` kuralı yok) | — |
| L Whitespace | **Düzeltildi** | İki EOF boş satırı kaldırıldı; `git diff --check` temiz | — |

## 3. Mimari kararlar

- **D-150** yaşam döngüsü: mevcut StateStore'a schema v4 `cleanup_operations` tablosu; yalnız executing/uncertain kalıcı; mevcut 1 s tick yeniden kullanılır; ikinci koordinasyon motoru yok.
- **D-151** atomik koordinasyon: kontrol yetkili geçişin kendi kilidinde. Kilit sırası coordinator → authority → reservation book → store (book ve store yaprak kilit).
- **D-152** descriptor tabanlı staging (§2 H4).
- **D-153** onay bağlama, monoton süre, belirsiz sonuç, demo yeniden doğrulama.
- **D-154** simülatör silme ertelendi (Q-051).
- **D-155** Release compile-out ve karma sürüm hata eşlemesi.

## 4. Kalan yarışlar ve tehdit modeli sınırları

- Hold yalnız **katılımcı** istemcileri (Loadvian'a bağlı ajanlar, uygulama) durdurur. Loadvian dışında başlatılan bir build (Xcode, terminal) preflight ile rename arasında DerivedData'ya yazabilir; süreç kontrolleri pencereyi daraltır, kapatmaz. Staging *yer değiştirme* yarışını kapatır (ya tam nesne taşınır ya hiçbir şey), *kullanımda* yarışını kapatmaz (Q-052).
- `trashItem` descriptor tabanlı değildir; staged nesnenin kimliği önce ve sonra doğrulanır, Trash içindeki hedef yolu sistem seçer.
- Simülatör hedefindeki `deviceBusy` bilgisi authority kilidinden hemen önce coordinator'dan okunur (kilit sırası nedeniyle); managed/leased kontrolü kilit içinde atomiktir.
- Güvenilir onay yüzeyi aynı kullanıcı olarak çalışan kötü amaçlı koda, UI otomasyonuna veya değiştirilmiş app bundle'ına karşı sınır değildir.
- Xcode/`simctl` ile koordinasyon iddiası yoktur.
- Schema v4: v1.0 daemon v4 store'u reddeder (Q-050). Kurulu production store'a dokunulmadı.

## 5. Değişen dosyalar

37 dosya, +2669 / −564 (yeni: `Sources/StorageKit/DerivedDataStaging.swift`, `Tests/StorageKitTests/DerivedDataStagingTests.swift`, `docs/reviews/m7-b-codex-security-review.md`, bu rapor).

- Daemon/IPC/store: `Sources/SRMDaemon/{CleanupReservations,WorkloadCoordinator,LeaseAuthority,LeaseAuthority+Production,RequestRouter,DaemonServer}.swift`, `Sources/IPCKit/{CleanupMessages,Protocol}.swift`, `Sources/LeaseKit/LeaseReason.swift`, `Sources/StateStore/{Schema,StateStore,StoreTypes}.swift`, `Sources/SRMCLI/LeaseReasonText.swift`
- Depolama/yürütme: `Sources/StorageKit/{CleanupAuthorization,DerivedDataStaging,PublicInitializers}.swift`, `Sources/SRMAppCore/{CleanupExecution,StorageDashboard}.swift`
- Uygulama: `Sources/SRMApp/{AppModel,AppModel+Cleanup,StorageView,SimulatorsView}.swift`, `Localizable.xcstrings` (15 en/tr anahtar)
- `Package.swift` (debug-only define: StorageKit, SRMAppCore ve test hedefleri)
- Testler: `CleanupReservationTests`, `CleanupExecutorTests`, `CleanupReviewTests`, `DerivedDataStagingTests`, `IPCKitTests` (yüzey sayısı 34→38), `ProductionStoreTests` (schema sürümü), `StorageDashboardTests` (EOF)
- Doküman: `docs/storage-cleanup.md` §4–§9, `docs/ipc-protocol.md` §10, `docs/state-store.md` §3c, `docs/decision-log.md` D-150–D-155, `docs/open-questions.md` Q-050–Q-052

`SimulatorsView.swift` M7-C'nin de değiştirdiği bir dosya; merge'de küçük bir çakışma beklenebilir (yalnız demo özeti dalı).

## 6. Çalıştırılan testler (gerçekten çalıştırıldı)

Bellek basıncı WARN (seviye 2) olduğu için `-j 2`, `--num-workers 2`, sıralı partiler, performans testleri hariç.

| Komut / kapsam | Sonuç |
|---|---|
| Odaklı: `CleanupReservationTests`, `CleanupCoordinationTests`, `CleanupExecutorTests`, `CleanupReviewTests`, `DerivedDataStagingTests`, `ProductionStoreTests`, `StateStoreTests` | **80/80 geçti** (ilk koşuda 2 test hatası: test kurgusu hatalıydı — kuyruktaki işin kendi 600 s bekleme süresi dolmuştu ve rezervasyon varken submit doğru şekilde reddediliyordu; testler düzeltildi, kod değişmedi) |
| Etkilenen modül regresyonu: `SRMDaemonTests` (Performance hariç) | **114/114 geçti** |
| `SRMAppCoreTests` 66, `IPCKitTests` 24, `StorageKitTests` 84, `SRMCLITests` 50 (Performance hariç) | 1 hata: `testProtocolMethodSurface` yöntem sayısı beklentisi (34 → 38, yeni v5 yöntemleri). Test güncellendi, `IPCKitTests` yeniden: **geçti**; diğerleri **geçti** |
| `RuntimePathTests` (Codex ortamında 5'i bind errno=1 ile düşmüştü) | Unix socket destekli bu ortamda **12/12 geçti**; Codex'teki hatalar sandbox kaynaklı ortam hatasıdır |
| `swift build -j 2` (debug, tüm ürünler) | Başarılı |
| `git diff --check` | Temiz |

Çalıştırılmayanlar: tam v1.0 benchmark/regresyon paketi (brief gereği), Performance testleri, uygulamanın elle UI doğrulaması (demo özeti, unresolved kartı, onay sheet'i). iOS 27.2 runtime kullanılmadı; hiçbir simülatör boot/shutdown/erase edilmedi.

## 7. Güvenlik kısıtlarına uyum

Gerçek kullanıcı verisinde cleanup yok; production DerivedData işlemi yok (staging testleri yalnız geçici dizinlerde, sahte Trash ile); simülator silme/erase/boot/shutdown yok; production daemon kesintisi yok; kurulu uygulama değiştirilmedi; root yok; otomatik cleanup yok; yeni MCP/CLI yıkıcı yüzeyi yok (`cleanup.*` yalnız güvenilir app peer); push yok.

## 8. Release binary incelemesi

İzole Release derleme (kurulmadı): `swift build -c release -j 2 --build-system native --product SRMApp --scratch-path <scratchpad>/release-build` (varsayılan build sistemi Codex'te dsymutil'de düşüyordu). SHA-256 `147cf929bbb0f0f29f853bc18a39391b2f651f481593554a45e7f1b72b61051d`.

- `nm -m | swift demangle` → `DerivedDataStager`, `SimctlDeleteCommand`, `deleteSimulator`, `trashItem`: **0 eşleşme**.
- `nm -u` → `renameatx_np` import'u **yok** (tek `unlinkat` import'u IPCKit stale-socket temizliğinden, mevcut ve ilgisiz).
- `otool -tV`: `CleanupFeatureGate.compiledIn` ve `isEnabled(environment:demo:)` → `mov w0, #0x0; ret` (sabit false).
- `LiveCleanupSystem.stageToTrash` 40 baytlık stub: `"feature_disabled"` literal'i ile `refused` döndürür; `reconcileDerivedData` benzer şekilde.

Sonuç: Release'de çağıran bayrak veya ortam değişkeni yıkıcı davranışı açamaz.

## 9. Ertelenen yetenekler

- Simülatör silme (D-154, Q-051).
- Production'da DerivedData cleanup (Codex re-review + PO kabulü gerekir, Q-052).
- Schema v4 downgrade stratejisi (Q-050).
- Uygulama UI'sinin elle doğrulanması (debug build, gate açık, yalnız sentetik/geçici hedefler) — re-review sonrası, onayla.

## 10. Kaynak verimliliği

Yeni arka plan iş parçacığı, polling veya tarama yok. Hold kontrolü mevcut geçişlerde bellek içi lookup'tır; reservation/tick maliyeti O(≤ 8). SQLite yazımı yalnız begin, finish, restart kurtarma ve reconcile'da (≤ 64 kayıt). Staging aynı volume içinde rename'dir (kopya yok). Release binary'si staging kodunu içermez.

## 11. PO kararı (2026-12-11)

Remediation **koşullu kabul** edildi; yerel commit onaylandı. Schema v3→v4 migration, karma sürüm yükseltmesi ve güvenli downgrade/kurtarma politikası **zorunlu M7-D release kabul maddeleri** olarak `docs/release-plan.md` §M7-D'ye kaydedildi. M7-C henüz merge edilmez.

## 12. Kapı

Durum: **bağımsız Codex güvenlik yeniden incelemesi bekleniyor.** Codex için kapsam: bu rapor, `docs/reviews/m7-b-codex-security-review.md`, D-150–D-155 ve §1'deki commit. Production cleanup kapalı kalır.
