# M4-B / Phase 07 Raporu: Gerçek Kaynak Orkestrasyonu

Tarih: 2026-12-10 · Durum: **uygulandı, aktive edilmedi; kontrollü pilot onay kapısında durduruldu**

## 1. Başlangıç doğrulaması

- M4-A uygulaması ve kabulü, yerel commit `396e405` içinde birlikte bulunuyor (push edilmedi). Ek bir doküman commit'ine gerek olmadı.
- Karar kaydı: D-094 (M4-A FINAL APPROVED, Claude Code VERIFIED, M4-B GO).

## 2. Teslim edilen yetenekler

| Alan | İçerik | Karar |
|---|---|---|
| Üretim aktivasyonu | Kalıcı ve varsayılan olarak kapalı (şema v3). `simulators` ve `workloads` kapsamları ayrı. Yalnızca yeni iş kapıdan geçer; geri verme ve hesaplama işlemleri hiçbir zaman engellenmez. Test namespace değişmedi. | D-095 |
| Güvenilir onay yüzeyi | Onay kararı yalnızca `SRMApp` veya `srmd` yanındaki etkileşimli `srm approvals`, `srm production` ve `srm managed` komutlarından kabul edilir. Kimlik uid, pid, başlangıç zamanı ve yürütülebilir yol ile doğrulanır; CLI ayrıca TTY ve yazılan bir kod ister. MCP yalnızca talep oluşturabilir. Onaylar işleme, hedefe, kapsama ve süreye bağlıdır ve yalnızca bellekte tutulur. | D-096 |
| Gerçek simülatörler | Kayıt yalnızca açık ve tam UDID ile yapılır (`user_enrolled`, değiştirilemez); isimden çıkarım yoktur. Boşta sayılmak için cihaz Shutdown olmalı, hiçbir host süreci referans vermemeli ve SRM aktivite izlememeli. Booted durumu bilinmeyen sayılır. Boot ve shutdown tek kullanımlık onay gerektirir ve istemci argv ile çalıştırır. Erase, delete, clone ve optimize yok. | D-097 |
| Gerçek build adaptörü | Sabit argv ile `xcrun xcodebuild`, yönetilen DerivedData, `-jobs 2`, `-onlyUsePackageVersionsFromResolvedFile`. Proje yetkisi zorunlu. Tek seferlik başlatma; marker ile attach; tamamlama süreç bitti kanıtı ister. Kopuşta iş orphaned olur ama hesapta kalır. Yeniden başlatmada iş kurtarılır. D-081 korunur. | D-098 |
| Ajan iş akışı | 8 adımlı iş akışı. MCP'ye 5 yeni araç eklendi (karar aracı yok). `docs/templates/CLAUDE.md` ve `AGENTS.md` şablonları hazırlandı. Hiçbir proje ya da ajan yapılandırması değiştirilmedi. | D-099 |
| Protokol / şema | IPC v4 ek niteliktedir (v2–v4 desteklenir, 6 yeni metod). SQLite v3'e geçiş tek transaction'da yapılır. | D-095 |
| Uygulama | Yeni "Üretim" sayfası: aktivasyon, bekleyen onaylar (onayla/reddet), yönetilen/yönetilmeyen simülatörler, gerçek build yaşam döngüsü (running/orphaned/recovered). Gerçek, demo ve erişilemeyen veri ayrı gösterilir. EN/TR için 106 yeni anahtar eklendi; Light/Dark korunuyor. | – |

Dokümanlar (İngilizce):
- Yeni: `docs/production-activation.md`.
- Güncellenen: `ipc-protocol.md` §9, `mcp.md`, `agent-integration.md` §6–7, `security-model.md` §7.7, `simulator-leasing.md` §10, `state-store.md` §3b, `build-coordinator.md` §7, `decision-log.md` (D-094…D-099), `open-questions.md` (Q-034…Q-037), `CLAUDE.md`, `AGENTS.md`.

## 3. Doğrulama (gerçekten çalıştırılanlar)

- Ortam: `swift build -j 2`, bellek baskısı kontrol edildikten sonra `swift test -j 2 --parallel --num-workers 2`. Etkilenen hedefler: StateStore, SRMDaemon, SRMCLI, SRMMCP, SRMAppCore, IPCKit, LeaseKit, PolicyKit.
- Sonuç: **252 test, 0 hata, 0 atlama.** Çıkış kodu 0. MCP testlerinin atlanmadığı ayrıca kontrol edildi.
- Yeni testler ve kapsadıkları:
  - `ProductionStoreTests` (3): v2→v3 geçişi, kalıcı ve kapsamlı aktivasyon, kayıt kuralları.
  - `ProductionServerTests` (3):
    - aktivasyonun varsayılan olarak kapalı olması ve ajanın onay kararı verememesi;
    - kullanıcı aktivasyonu, gözlenen envanterden kayıt, kapsam ayrımı ve doğrulanmış kiralama;
    - yeniden başlatmada aktivasyonun kalıcı olması ve onayların silinmesi;
    - shutdown için onay, durum ve host referansı şartları, tekrar oynatma ve tek kullanım.
  - `ExecutionCoordinatorTests` (6):
    - proje yetkisi ve alan doğrulama, aynı build kimliği için eşzamanlı istek;
    - tek seferlik başlatma;
    - tamamlamanın pozitif kanıt istemesi;
    - oturum kaybında orphaned durumu ve hesapta kalma;
    - launch yarışı (marker ile sahiplenme veya 60 s ve boş tarama sonrası bırakma);
    - yeniden başlatmada hayatta kalan build'lerin kurtarılması.
  - `ProductionRulesTests` (2): S-01 kanıt kuralları, `KERN_PROCARGS2` içinde yalnızca `SRM_*` marker'larının tutulması.
  - `ProductionCLITests` (2): sabit argv, kurallara uymayan scheme ve yol reddi, kanonik UDID zorunluluğu (`booted` ve `all` reddedilir).
- Mevcut testlerde yapılan güncellemeler:
  - Beklenen hata kodu `.productionNotActivated` oldu.
  - Şema ve protokol sürümü artık `currentVersion` ile karşılaştırılıyor.
  - Metod ve araç sayıları güncellendi: IPC 26→32, MCP 11→13 / 15→20.
  - Hiçbir güvenlik doğrulaması gevşetilmedi.
- Bilerek yapılmayanlar:
  - Tam suite, benchmark, stres testi, gerçek build, simülatör boot ve gerçek host aktivasyonu.
  - Uygulama arayüzü yalnızca derlendi ve katalog testinden geçti; görsel kontrol pilotta yapılacak.

## 4. Üretim aktivasyon durumu

Referans Mac'te **aktive edilmedi.** `production_activation` hiç yazılmadı, kayıtlı gerçek cihaz yok, onay verilmedi. Kontrol anında:
- booted simülatör yok;
- çalışan `srmd` veya `xcodebuild` süreci yok;
- bellek baskısı seviye 1, boş disk 111 GiB.

## 5. Blocker'lar ve backlog

- **Blocker yok.** Pilot öncesinde doğrulanması gereken varsayım: simülatör içindeki süreçlerin (`RuntimeRoot` ve cihaz veri yolu) host referansı sayılmaması (Q-034).
- Bilinen sınırlar (kabul edilebilir, backlog adayı):
  - Booted cihazlar için idle atfı kapalı. Booted bir cihazı yeniden kullanmak için önce kullanıcı onaylı shutdown gerekir.
  - Onaylar ve yürütmeler kalıcı değil (S-1501). Daemon yeniden başlarsa onaylar yeniden istenir.
  - Güvenilir yüzey aynı kullanıcıya karşı bir güvenlik sınırı değil. pid kimliği yalnızca karar anında kontrol ediliyor.
  - Yönetilen DerivedData kapasitesi ve temizliği otomatik değil. Dizin `<stateDir>/derived-data` altında büyür.
  - Mevcut uyarı `AppModel.swift:351` (M3'ten kalma).
- Dokunulmadı: `docs/product-backlog.md` ve `docs/roadmap.md` başka bir oturumdan değiştirilmiş durumda. Bu commit'e dahil edilmeyecekler. Backlog adayları bu raporda listelendi.

## 6. Kontrollü pilot önerisi (ÇALIŞTIRILMADI, onay bekliyor)

Kapsam:
- Proje: **Chessaro**, `~/Sites/htdocs/arovero/chessaro/Chessaro.xcodeproj`, paylaşılan scheme `Chessaro`, Debug.
- Simülatör: iPhone 17 Pro, iOS 26.5, `10137D42-E435-4FE1-AA97-5BF5ED7775C5` (şu an Shutdown).
- iOS 27.2 kullanılmayacak. Tek build yapılacak, kuyruğu göstermek için ikinci build yok. Bellek baskısı seviye 2 veya üzerindeyse ertelenecek.

Adımlar (Onur terminalde, etkileşimli onaylarla; her biri ayrı karar):
1. `srmd run` (ön planda, varsayılan namespace). Mevcut `authority` deposu v2→v3'e geçirilir.
2. `srm production activate --scopes workloads` ve kodu onaylama.
3. `srm managed authorize-project --project <Chessaro.xcodeproj> --scheme Chessaro --configuration Debug --action build --hours 2`
4. `srm build run --project <Chessaro.xcodeproj> --scheme Chessaro --configuration Debug --action build --destination generic --timeout-seconds 1800`
   Bu adım cihaz kullanmayan bir generic simulator build'idir.
5. Opsiyonel ikinci aşama (ayrı onayla):
   - `production activate --scopes simulators,workloads`;
   - `managed enroll 10137D42-… --pool pilot`;
   - lease alma;
   - `managed boot` ile bu cihaz için tek kullanımlık onay;
   - `--action test --destination leased` (Chessaro test hedefi varsa);
   - `managed shutdown`.
6. Bitiş:
   - `srm production deactivate`;
   - isteğe bağlı `managed unenroll`;
   - `srmd` durdurulur;
   - booted cihaz kalmadığı doğrulanır.

Etkilenen yollar ve kaynaklar:
- `~/Library/Application Support/SimulatorResourceManager/authority/`:
  - SQLite v3 geçişi;
  - `derived-data/bid-…` (Chessaro'nun yeni yönetilen DerivedData'sı; 5 paket için ağdan indirme);
  - `derived-data/logs/` (0600 build logu).
- `$TMPDIR/srm/` (socket).
- Chessaro kaynakları değiştirilmez. `-onlyUsePackageVersionsFromResolvedFile` `Package.resolved` dosyasını yeniden yazmaz.
  - Chessaro deposunda zaten commit edilmemiş değişiklikler var; build bu çalışma ağacını olduğu gibi derler.
- Simülatör verisi yalnızca 5. adımda etkilenir (boot ve test kurulumu). Erase, silme ve klonlama yok.
- Ajan yapılandırmalarına dokunulmaz.

Alternatif: HayırMatik (`~/Sites/htdocs/hayirmatik/apps/ios/MobileApp.xcodeproj`), aynı adımlarla.

## 7. Git durumu

- Dal: `main`. Son commit: `396e405`. Push yapılmadı.
- M4-B değişiklikleri commit edilmedi. 47 değişmiş ve 17 yeni dosya var (ayrıca 2 ilgisiz değişiklik).
- Commit, `docs/product-backlog.md` ve `docs/roadmap.md` hariç seçici staging ile yapılacak.

## 8. Karar bekleyen

1. M4-B için yerel commit yetkisi (push yok).
2. Kontrollü pilot onayı: adım 1–4 (yalnızca generic build), adım 5 ayrı onayla.
3. M4-C otomatik olarak başlatılmayacak.
