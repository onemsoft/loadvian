# M8-F.2A — Production History & Registry Integration — Faz Raporu

**Tarih:** 2026-12-11/12 · **Dal:** `v1.2/m8-b-ai-storage-intelligence` (commit yok) · **Kararlar:** D-204–D-207 · **Öneri:** CONDITIONAL GO

M8-F.1 kabulü D-204 olarak kaydedildi. Bu faz yalnızca M8-F.2A kapsamındadır. Kurulum, üretim deposu migrasyonu, imzalama, notarization, commit, push, tag ve yayın yapılmadı.

## A. TD-M8C-01 kök nedeni

M8-C geçmişi doğru depoda (yetkili StateStore, şema v6) tutuyordu. Ancak depoya yalnızca **çevrimdışı** erişiyordu: işlem, durum dizininin instance kilidini alıyordu. Bu kilit, aynı dizinin daemon'u çalışırken alınamaz. Bu yüzden model yalnızca yalıtılmış test namespace'lerinde çalışabiliyordu. Sonuç olarak sürüm derlemelerinde ne geçmiş ne de proje kaydı vardı. Sorun depo şeması değil, erişim yolundaydı: yetkili sahip (daemon) devre dışı kalıyordu.

## B. Mimari

- **Tek sahip:** Çalışan `loadviand`, `ai_storage_snapshots` ve `ai_projects` tablolarının tek sahibidir.
- **İstemci arayüzü (`AIHistoryAccess`), iki uygulama:**
  - `AIHistoryServiceSession` (üretim): soket üzerinden; önce `daemon.hello`, protokol 6 zorunlu; yalnızca tipli istekler.
  - `AIHistorySession` (çevrimdışı, instance kilidi): yalnızca `--test-namespace --state-dir` ve geliştirmedeki `LOADVIAN_DEV_AI_HISTORY=1` için.
- **Arka uç seçimi:** `AIWorkspaceHistory` (uygulama) ve `AIHistoryCLI` / `storage ai scan --save` (CLI) arka ucu seçer. Büyüme, sürüm olayları ve atıf istemcide, değişmemiş M8-C motorlarıyla hesaplanır.
- **Olmayanlar:** ikinci veritabanı, ikinci daemon, servis çalışırken doğrudan depo erişimi ve paralel kalıcılık yolu yok. Kurulu v1.1 servisine dokunulmadı (PID 97405 çalışmaya devam ediyor).
- **Kaydetme:** yalnızca açık eylemle olur. Otomatik tarama veya kayıt yok.
- **Kapı:** `defaultNamespaceUpgradeAuthorized = false` olarak kaldı.

## C. IPC kararı (D-205)

**Seçim: ekleyici protokol 6.** v5'e ek yapmak reddedildi. Gerekçe:
- Kod tabanında her ekleyici grup sürümü artırıyor.
- v1.1 daemon'u bu yöntemleri belirsiz `unknown_method` yerine açıkça reddetmeli.

**Yöntemler:** `ai_history.save | list | reset` ve `ai_projects.list | register | unregister`. Hepsi `minimumVersion 6`.

**Daemon davranışı:**
- 2–6 arası protokolleri kabul eder.
- v5 ile gelen v6 yöntemi `method_requires_newer_protocol` alır; v7 `unsupported_protocol_version` alır. İkisi de handler çalışmadan önce reddedilir.

**İstemci davranışı:** Önce `hello` gönderilir. Servis 6'dan eskiyse istemci başka hiçbir şey göndermez ve açık bir "uyumsuz servis" durumu döner. Sessiz geri dönüş veya kısmi yürütme yoktur.

**Yetki:**
- Yalnızca daemon'un yanındaki Loadvian uygulaması veya `loadvian storage …` çağırabilir (`verifyHistory`). `mcp` hiçbir zaman çağıramaz.
- Bu yetki onay yetkisi vermez; o ayrı bir kontroldür.
- Lease, workload veya üretim yetkisi yoktur; oturum gerekmez.
- MCP değişmedi; AI MCP aracı yok.

**Çerçeve sınırı:** 3 × 64 KiB yük için istek çerçevesi 256'dan 320 KiB'a çıkarıldı.

**Karma sürüm tablosu** (`docs/upgrade-and-rollback.md` §6.4):

| Durum | Sonuç |
|---|---|
| v1.1 istemci → v1.2 servis | Etkilenmez |
| v1.2 uygulama → v1.1 servis | Protokol 5'te çalışır; geçmiş "uyumsuz" görünür |
| v1.2 CLI → v1.1 servis | `unsupported_protocol_version` ile reddedilir (TD-M8F2A-02) |

## D. İşlemler

| İşlem | Davranış |
|---|---|
| save | 1–3 yük, aile başına bir tane, aynı `scanId`. Doğrulanır, kanonik olarak yeniden kodlanır, tek işlemde saklanır ve aynı işlemde budanır (90 tam + 10 kısmi). Hep ya da hiç. |
| list | Aile zorunlu, en yeni önce, keyset cursor. Sayfa başına ≤ 100 satır ve ≤ 640 KiB. |
| growth | İstemcide, listelenen snapshot'lardan hesaplanır (motor aynı). |
| reset | `confirm: true` zorunlu (`confirmation_required`). Sonuç `providerDataTouched: false`. |
| projects list / register / unregister | Kök `realpath` + `lstat` ile doğrulanır; asla listelenmez. Kayıt silmek dosya silmez. Kök yalnızca güvenilir yüzeye döner ve CLI kökü yazdırmaz. |

Keyfi SQL, keyfi tarama yolu veya sınırsız yük kabul edilmez.

## E. Kullanılabilirlik

- **Uygulama, sürüm derlemesi:** Growth ve Projects görünümleri servis yolunu kullanır. Açık durumlar EN/TR olarak gösterilir: servis çalışmıyor, eski servis, istemci reddedildi, depo kullanılamıyor. Settings notu ve provenance metni de güncellendi (RB-F1-02 kodda çözüldü). Sıfırlama ve proje kaldırma onay diyaloglarını koruyor.
- **CLI:** komut adları aynı. Varsayılan yol servistir; yolu `--socket` ile değiştirmek mümkün. `--test-namespace --state-dir` çevrimdışı kalır. Bu seçenekler birlikte verilirse kullanım hatası döner. Sıradan komutlar için servisi durdurmak gerekmez.
- **Üretim koşulu:** Üretimde çalışması için RB-F1-01 gerekir. Kapı kapalıyken v1.2 servisi v5 üretim deposunda kurtarma moduna girer ve geçmiş yazımları reddedilir.

## F. Doğrulama ve gizlilik

**Snapshot doğrulaması (D-206):**
- payload, metodoloji ve katalog revizyonu ile parmak izi
- scanId token'ı
- zaman damgaları: 2026-01-01'den sonra, sıralı, en fazla +5 dk gelecekte, en fazla 1 gün süre
- tamlık ve geçerlilik tutarlılığı
- varyant, kök ve kategoriler: aynı ailenin katalog kimlikleri, benzersiz ve sınırlı
- büyüklükler ≤ 2^53
- paylaşılan alan ≤ ayrılan alan
- atıfta `verified` yok; yalnızca bilinen proje kimlikleri

**Provenance:** Sonuçlar `client_reported_validated` etiketiyle döner. Servis ölçümü kendisi yapmaz.

**Sınırlar:** Geçmiş, uyumluluğu yükseltmez ve temizlik yetkisi üretmez. Kural kataloğu (0 aday), yürütücü izin listesi ve önizleme değişmedi.

**Gizlilik:**
- Payload'lar yalnızca toplam değerlerdir. Dosya satırı, transcript, kimlik bilgisi, sağlayıcı DB içeriği, süreç argümanı, workspace hash'i ve session ID yoktur.
- Telemetri yoktur.

## G. Derleme ve test sonuçları

- **Derleme:** `swift build -j 2 --build-tests` hatasız. Bellek baskısı seviye 1–2, sonda 1.
- **Sürüm:** `loadviand --version` → `1.2.0 protocol 6`.

**Yeni testler (13, hepsi geçti):**
- `AIHistoryServiceTests` (9): kaydet/listele/provenance, keyset sayfalama, retention, 10 geçersiz durum + scan_id / duplicate / count / malformed / oversized (hiçbir şey yazılmaz), `verified` atıf reddi, reset onayı, güvenilmeyen eş ve v5/v7 reddi, kurtarma modu, proje yaşam döngüsü (dosyalar korunur).
- `AIHistoryServicePathTests` (4):
  - yalıtılmış test daemon'una karşı uçtan uca akış: kayıt → ilk kayıtta yetersiz geçmiş → ikinci kayıtta karşılaştırılabilir büyüme → kayıt silme → sıfırlama (sağlayıcı verisine dokunulmaz)
  - güvenilmeyen istemci
  - çalışmayan servis
  - v5 sahte servis: yalnızca `daemon.hello` alır
- `IPCKitTests` ve `ConnectionLogicTests` v6'ya güncellendi. `AIHistoryCLITests` servis yoluna uyarlandı.

**Paket sonuçları:**

| Paket | Test | Hata | Not |
|---|---|---|---|
| SRMDaemonTests | 133 | 0 | 4 atlandı (önceden var olan performans testleri) |
| SRMCLITests | 67 | 0 | |
| SRMAppCoreTests | 107 | 0 | Yerelleştirme kataloğu dahil |
| IPCKitTests | 24 | 0 | |
| StateStoreTests | 61 | 0 | v1.0/v1.1 migrasyon kanıtları dahil |
| StorageKitTests | 166 | 0 | 1 atlandı (performans) |
| SRMMCPTests | 7 | 0 | |

**Gerçek ikili dosyalarla izole kontrol** (`/tmp` altında test namespace'i, sonra temizlendi):
- `loadvian storage ai projects register/list`, `history`, `history reset` (önce `--confirm` olmadan reddedildi, sonra onaylı) çalıştı. Kurulu güvenilir yüzey kontrolü gerçek yolla geçti.
- Python ile yapılan güvenilmeyen istemci `untrusted_approval_surface` aldı; v5 isteği `method_requires_newer_protocol` aldı.
- Daemon temiz durdu (`drained=true`). Kurulu servis çalışmaya devam ediyor.

**Not:** İlk test turunda eski bir CLI testi varsayılan soketi kullandığı için kurulu v1.1 servisine yalnızca `daemon.hello` gönderdi. Bu salt okunur bir çağrıydı ve beklendiği gibi "uyumsuz" sonucunu verdi. Test, var olmayan bir sokete yönlendirildi; testler artık kurulu servise hiç bağlanmıyor.

**Yapılmayanlar:** benchmark, iOS simülatörü, gerçek host taraması, release derlemesi ve uygulamanın canlı ekran görüntüsü (V-2401).

## H. Kalan engeller

- **RB-F1-01:** üretim deposu yükseltme kapısı (PO, M8-F.2). Bu açılmadan üretimde geçmiş çalışmaz.
- **RB-F1-02:** metinler kodda çözüldü; PO ifade onayı bekliyor.
- **RB-F1-03:** compile-out kontrolleri.
- **V-2107, V-2201, V-2301:** gerçek host doğrulamaları açık.
- **V-2401:** geçmiş durumlarının canlı uygulama kontrolü.
- **TD-M8F2A-01:** istemci ölçümü servis tarafından doğrulanamaz. Aynı kullanıcı modeli altında kabul edildi; geçmiş hiçbir yetki vermez.
- **TD-M8F2A-02:** v1.2 CLI, v1.1 servisinde reddedilir.

## I. Yayın notu özeti (yayımlanmadı)

`release/v1.2.0/RELEASE_NOTES.md` §13'e göre düzeltildi:
1. Geçmiş ve kayıt, servis ve açık kayıt davranışıyla anlatılıyor.
2. Tam ve kısmen doğrulanmış yetenekler ayrıldı.
3. Cursor ve Codex için "V-2201 bekliyor" yazıyor.
4. Yalnızca metadata okuma ile sınırlı sürüm metadata okuması (Info.plist, paket manifestleri) ayrıldı.
5. Süreç komut satırı iddiası AI Workspace ile sınırlandı ve TD-M8A-02'ye atıf yapıldı.
6. Review satırları "artifact kapsamı ve gözlemler" olarak tanımlandı.
7. IPC 6 uyumluluğu karara göre yazıldı.
8. Üretim migrasyonu hâlâ "M8-F.2'de onaylanacak" olarak işaretli.

## J. Öneri

**CONDITIONAL GO.** Güvenli servis entegrasyonu daha geniş bir mimari gerektirmeden tamamlandı. Koşullar:
- RB-F1-01 ile üretimde gerçek kontrol
- V-2401 canlı uygulama kontrolü
- RB-F1-02 ifade onayı

## K. Değişiklikler

**Yeni dosyalar:**
- `Sources/IPCKit/AIHistoryMessages.swift`
- `Sources/StorageKit/AIWorkspace/AISnapshotValidation.swift`
- `Sources/SRMDaemon/AIHistoryHandlers.swift`
- `Sources/SRMCLI/AIHistoryAccess.swift`
- `Tests/SRMDaemonTests/AIHistoryServiceTests.swift`
- `Tests/SRMCLITests/AIHistoryServicePathTests.swift`
- `docs/phases/m8-f2a-report.md`

**Değiştirilen kaynak dosyalar:**
- `Protocol.swift`: v6, 6 yöntem, 320 KiB
- `RequestRouter.swift`
- `TrustedSurface.swift`: `verifyHistory`
- `LeaseAuthority.swift`: `log` erişimi
- `StateStore/AIHistory.swift`: keyset cursor
- `AIHistoryCommands.swift`, `AIStorageCommands.swift`, `AIWorkspaceService.swift`
- `AIWorkspacePresentation.swift`, `AppModel+AIWorkspace.swift`, `AIWorkspaceView.swift`, `SettingsAboutViews.swift`
- `Localizable.xcstrings`: 11 anahtar
- `Package.swift`: SRMDaemon → StorageKit bağımlılığı; test bağımlılıkları

**Değiştirilen testler:** `IPCKitTests`, `SRMAppCoreTests`, `AIWorkspacePresentationTests`, `AIHistoryCLITests`.

**Dokümanlar:**
- `decision-log.md`: D-204–D-207
- `ipc-protocol.md` §11
- `upgrade-and-rollback.md` §6.4 ve §10
- `ai-workspace-intelligence.md` §17
- `cli.md`
- `product-backlog.md`: TD-M8C-01, RB-F1-02, TD-M8F2A-01/02, V-2401
- `roadmap.md`
- `CLAUDE.md`
- yayın notu taslağı
