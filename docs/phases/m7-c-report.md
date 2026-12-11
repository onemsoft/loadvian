# M7-C — Simulator App Intelligence, Efficiency & Everyday UX · Uygulama Raporu

Tarih: 2026-12-11 · Karar kayıtları: D-143 (GO, paralel çalışma), D-144 (keşif mekanizması), D-145 (önizleme/test kopyası kümeleri), D-146 (filtreler), D-147 (kaynak politikası), D-148 (düzen uyumluluğu ve kapanış iyileştirmeleri) · Durum: **koşullu kabul; hedefli kapanış tamamlandı (§12)**

## 1. Dal ve başlangıç noktası

- Dal: `v1.1/m7-c-simulator-app-intelligence`, M7-B kapanış commit'i `dbe1b96` üzerinden açıldı (kod tabanı `be96da3`, doküman birleştirmesi `d86c8ad`, `75745ab` korunuyor).
- D-135…D-142 değiştirilmedi. M7-C kararları D-143…D-147 (ayrılan aralık D-143…D-149). Paralel M7-B.1 dalına ve worktree'sine dokunulmadı.
- M7-B güvenlik açısından hassas kodu değişmedi: `CleanupExecution.swift`, `CleanupAuthorization.swift`, `CleanupReview.swift`, `CleanupReservations.swift`, `RequestRouter.swift`, `DemoStorage.swift`, `AppModel+Cleanup.swift`, `ConfirmCleanupSheet`, IPC protokolü. `StorageView.swift` içinde yalnızca dağılım çubuğunun alt yazısı değişti.
- Commit yapılmadı, push yok, sürüm yok, kurulu üretim uygulaması değişmedi.

## 2. Keşif mekanizması (doğrulanan)

- `xcrun simctl listapps` **açık cihaz gerektiriyor**. Kapalı iOS 26.5 cihazda `SimError 405 "Unable to lookup in current state: Shutdown"` döndü. Bu yüzden kullanılmadı.
- Envanter cihazın disk düzeninden okunuyor (`data/Containers`): kapsayıcı yöneticisinin meta veri plist'i (paket kimliği, yükleyicinin bildirdiği boyut), `.app/Info.plist` (ad, sürüm, derleme, ikon adları) ve en fazla bir PNG ikon. Düzen iOS 26.5'te doğrulandı. Diğer platformlar için bu bir varsayım.
- Okunmayanlar: veritabanları, belgeler, tercihler, uygulama ikili dosyaları. Hiçbir şey çalıştırılmıyor. `Assets.car` çözülmüyor.
- Güvenlik: her açışta `O_NOFOLLOW_ANY | O_NONBLOCK` kullanılıyor; yalnızca normal dosyalar okunuyor, boyut sınırları var (256 KB / 1 MB / ikon 512 KB). Her yol bileşeni doğrulanıyor, listeler sınırlı ve sembolik bağlantı izlenmiyor.
- Kullanıcı ve sistem ayrımı: `Bundle/Application` içindeki her şey kullanıcı yüklemesi (konum kanıtı). Sistem uygulamaları runtime'da olduğu için listelenmez. `*.xctrunner` paketleri "UI test çalıştırıcı" olarak işaretleniyor (sezgisel). Yüklü paketi olmayan veri kapsayıcıları "Sistem uygulaması verileri" (`com.apple.*`, sezgisel) ya da "Yüklü uygulaması olmayan veriler" olarak ayrılıyor.

## 3. Uygulanan yetenekler

| Alan | Uygulama |
|---|---|
| Yüklü Uygulamalar bölümü | Cihaz detayında: ikon, ad, paket kimliği, sürüm (derleme), test çalıştırıcı etiketi, meta veri sorunu simgesi, Uygulama/Veri boyutu, sayı ("5 uygulama · 5 test çalıştırıcı"), okunma zamanı, Ada/Depolamaya göre sıralama, yeniden okuma, "Uygulama Depolamasını Ölç", iptal |
| Durumlar | Demo, ertelendi (baskı), meşgul (başka tarama), bilinmiyor (dosyalar okunamadı), boş (kanıta göre üç ayrı metin), liste sınırı aşıldı |
| Ek filtreler | "Diğer Filtreler" menüsü: Son Kullanılanlar (7 gün), Uygulamalı, Boş, Test Kopyaları, Önizleme Cihazları; her birinde sayı. Ana filtre çubuğu değişmedi; varsayılan Çalışanlar |
| Finder'da Göster | Doğrulanmış cihaz klasörünü seçer; demoda kapalı |
| "Şimdiye kadar ölçülen" | Simülatör özeti (tam ölçülmemiş cihaz varsa), uygulama kapsayıcı toplamı, Depolama sayfası dağılım çubuğu |
| EN/TR | 71 yeni anahtar, iki dilde ve yer tutucuları eşleşiyor |

## 4. Yeniden kullanılan bileşenler

`StorageScanner` + `FileTreeScanner` (sınırlı tarama, iptal, baskı kontrolleri), `StorageRootResolver` (kanonik yol, sembolik bağlantı reddi), `StorageInventoryBuilder.isUUIDLike`, `FileTreeScanner.oNoFollowAny`, `DeviceMeasurementGate`, `SimulatorBrowser`/`SimulatorQuery` (filtre ve kalıcılık), mevcut `simctl list` keşfi, tasarım sistemi bileşenleri. Yeni alt süreç, yeni zamanlayıcı ya da ikinci bir koordinasyon motoru yok.

## 5. Depolama ölçüm anlamı

- **Uygulama:** paket kapsayıcısının tam taramayla ölçülen ayrılmış boyutu. `≈` ile gösterilen değer yükleyicinin bildirdiği `StaticDiskUsage` değeridir; ölçülmemiştir ve toplamlara katılmaz.
- **Veri:** uygulamanın kendi veri kapsayıcısı. Kapsayıcı yoksa "Yok" yazar (örneğin hiç çalıştırılmamış uygulama).
- **Paylaşılan uygulama grupları ve uzantı verileri:** bir kez sayılır, hiçbir uygulamaya eklenmez.
- **Sistem verileri, eşleşmeyen veriler ve diğer kapsayıcılar:** ayrı satırlarda gösterilir.
- Tamamlanmamış grup hiçbir zaman değer olarak gösterilmez. Toplam yalnızca tam grupları içerir ve eksik ölçümde "Şimdiye kadar ölçülen" diye etiketlenir. Uygulamalar + paylaşılanlar + diğerleri = kapsayıcı toplamı (testli).
- Runtime'ın bildirilen boyutu, ölçülen ayrılmış alan, tahmini geri kazanılabilir alan ve gözlenen boş alan değişimi ayrı kalıyor. M7-B temizlik davranışı değişmedi.

## 6. Kaynak verimliliği

| İşlem | Maliyet |
|---|---|
| Uygulama varlığı yoklaması | Cihaz başına tek düzey listeleme (yaklaşık 4 sistem çağrısı) ve Previews/XCTestDevices sayımı. Sayfa açılışında ve yenilemede yapılır, en fazla dakikada bir. Kritik ya da bilinmeyen baskıda ve demoda yapılmaz |
| Meta veri | Yalnızca seçili cihaz için, `.utility` önceliğinde ve ana iş parçacığı dışında. Bellekte en fazla 8 cihaz tutulur (LRU, kalıcı değil); 30 dakikada eski sayılır ve otomatik yenilenmez |
| Boyut ölçümü | Yalnızca istek üzerine yapılır: tek tarama, 45 s, 400.000 öğe, özel boyut kapalı. Normal baskı ve kısıtsız sistem gerekir. Başka bir tarama sürerken reddedilir. İptal edilebilir |
| İkonlar | Görünen satırda tembel çözümlenir. 96 girişlik önbellek, başarısızlıklar da önbellekte, küçük resim en fazla 64 px |
| Sürekli yoklama | Yok |

## 7. Testler

Hepsi gerçekten çalıştırıldı (`swift build -j 2`, `swift test -j 2`). Simülatör kullanılmadı.

- `SimulatorAppInventoryTests` (StorageKit, yeni): **16/16 geçti.** Kapsam: keşif, hiç açılmamış cihaz, boş ve bilinmeyen ayrımı, bozuk ve eksik meta veri, aşırı büyük plist, metin temizleme, sembolik bağlantı (kapsayıcı, `.app`, ikon, cihaz klasörü), FIFO ve göreli yol, ikon yolunun yeniden doğrulanması, ikon seçimi, gerçek `StorageScanner` ile paylaşılan kapsayıcı atfı ve çift sayım olmaması, eksik grubun değer olmaması, baskıda ret, iptal, liste sınırı.
- `AppInventoryTests` (SRMAppCore, yeni): **17/17 geçti.** Kapsam: filtreler, 7 günlük pencere sınırı ve gelecek tarih, Çalışanlar → Tümü genişlemesi ve varsayılanın korunması, eski kayıtlı sorgunun çözülmesi, kopya sezgisi, demo izolasyonu, baskı ve eşzamanlılık kapıları, LRU önbellek, iptalin önbelleği ezmemesi, "şimdiye kadar ölçülen" ifadeleri, özet ve sıralama, ikon boyut sınırı, yalnızca PNG kabulü, önbellek sınırı ve sembolik bağlantı, Finder yolu doğrulaması, küme sayımı, EN/TR dinamik anahtarlar.
- Etkilenen mevcut paketler: StorageKitTests 91 geçti, 1 test isteğe bağlı performans testi olduğu için atlandı. SRMAppCoreTests 81/81 (`LocalizationCatalogTests` ve `SimulatorBrowserTests` dahil). Phase03CLITests 14/14.
- Tam v1.0 regresyonu ve benchmark çalıştırılmadı (talimat gereği).

## 8. Gerçek ortamda salt-okunur doğrulama ve görsel geçiş

- Önizleme paketi `com.onemsoft.labs.loadvian.m7cpreview` scratchpad'de oluşturuldu, kurulmadı. Çalışan üretim uygulamasına ve servisine dokunulmadı. Kontrolden sonra paket ve tercihleri silindi.
- Yalnızca iOS 26.5 cihazları seçildi (iPhone 17 Pro, iPhone 17e); 27.2 cihazı seçilmedi. Hiçbir simülatör açılmadı (açık cihaz sayısı 0).
- iPhone 17 Pro'da 10 paket kapsayıcısı okundu (5 uygulama, 5 test çalıştırıcı). Kimlikler ve sürümler `plutil` çıktısıyla aynı. İkonlar yalnızca gevşek PNG'si olan uygulamalarda göründü.
- "Uygulamalı" filtresi 9 cihaz gösterdi; dosya sistemindeki sayım da 9 (11 cihazda uygulama yok).
- **Boyut ölçümü gerçek cihazda çalıştırılmadı.** Bellek baskısı oturum boyunca WARN düzeyindeydi (`kern.memorystatus_vm_pressure_level = 2`). Uygulama ölçümü doğru şekilde reddetti ("Ertelendi"). Ölçüm yalnızca test fikstürleriyle doğrulandı.
- Finder'da Göster düğmesine gerçek ekranda basılmadı, çünkü kullanıcının ekranında Finder penceresi açardı. Yol doğrulaması testli.

Ekran görüntüleri gerçek proje adları ve paket kimlikleri içerdiği için git dışında, `private/m7-c/` altında tutuluyor (git-ignored; herkese açık belgelerde ve pazarlamada yalnızca demo/sentetik görüntüler kullanılır):

| Dosya | İçerik |
|---|---|
| `01-installed-apps-tr.jpg` | TR, iPhone 17 Pro yüklü uygulamalar ve baskı nedeniyle ertelenen ölçüm notu |
| `02-filter-with-apps-tr.jpg` | TR, "Uygulamalı" ek filtresi (9 cihaz; kapanışta adı "Uygulama İçerenler" oldu) |
| `03-preview-devices-empty-en.jpg` | EN, eski "Preview Devices" boş durumu (kapanışta filtre kaldırıldı, §12) |
| `04-installed-apps-en.jpg` | EN, iPhone 17e (iOS 26.5): ikonlar, test çalıştırıcılar ve `≈` boyutlar |

## 9. Desteklenmeyen ve ertelenenler

- `Assets.car` ikonları: genel simge gösteriliyor, katalog çözümü ertelendi.
- Uygulama gruplarının uygulamalara atfı: code-signature entitlement'ları gerekiyor, ertelendi.
- Previews ve XCTestDevices kümelerinin satır olarak listelenmesi: yalnızca sayılıyor (D-145).
- Test kopyaları standart kümede yalnızca ad sezgisiyle tanınıyor. Bu S-112'deki "addan çıkarım yapılmaz" kuralını yalnızca filtre için gevşetiyor (D-145).
- Device Hub (S-114): desteklenen bir arayüz yok, aday olarak kaldı.
- CLI/MCP uygulama envanteri: yeni aday.
- WidgetKit (S-1804): v1.1 P1 adayı, uygulanmadı.
- Uygulama kaldırma, başlatma, açma veya kapatma: kapsam dışı.

## 10. Kalan sınırlamalar ve riskler

- Gerçek cihazda boyut ölçümü yapılmadı (baskı WARN). Normal baskıda tek bir doğrulama önerilir.
- Düzen iOS 26.5'te doğrulandı. watchOS, tvOS, visionOS ve iOS 27.2 için varsayım; 27.2 talimat gereği kullanılmadı.
- Sabit bağlantılar ilk ulaşıldıkları kapsayıcıda sayılıyor.
- ~~`Containers` yoksa cihaz hiç açılmamış kabul ediliyor~~: kapanışta kaldırıldı, artık bilinmiyor (§12).
- Sistem uygulaması verisi ayrımı `com.apple.` önekine dayanıyor (sezgisel, etiketli).

## 11. Değişen dosyalar

Yeni: `Sources/StorageKit/SimulatorAppInventory.swift`, `Sources/SRMAppCore/AppInventory.swift`, `Sources/SRMApp/AppModel+Apps.swift`, `Sources/SRMApp/InstalledAppsView.swift`, `Tests/StorageKitTests/SimulatorAppInventoryTests.swift`, `Tests/SRMAppCoreTests/AppInventoryTests.swift`, bu rapor ve ekran görüntüleri.

Değişen: `Sources/SRMAppCore/SimulatorBrowser.swift` (isteğe bağlı `refinement`, satırda `apps`), `Sources/SRMApp/AppModel.swift` (durum alanları, yoklama tetikleyicisi, cihaz ölçümünde tek tarama kuralı), `Sources/SRMApp/SimulatorsView.swift`, `Sources/SRMApp/StorageView.swift` (yalnızca alt yazı), `Localizable.xcstrings` (+79 anahtar net; kapanışta 6 anahtar kaldırıldı, 14 eklendi), `docs/simulator-intelligence.md` §5, `docs/app.md`, `docs/decision-log.md`, `docs/product-backlog.md`, `CLAUDE.md`.

## 12. Hedefli kapanış (PO koşullu kabul, 2026-12-11)

**Kullanılabilirlik**
- Normal uygulamalar ile olası UI test çalıştırıcıları ayrıldı. Çalıştırıcılar varsayılan olarak kapalı bir bölümde, kendi sayısıyla ("Olası UI test çalıştırıcıları (5)") gösteriliyor.
- Görseli olmayan her uygulama aynı yerel macOS genel uygulama ikonunu kullanıyor. Assets.car çözücü veya özel framework eklenmedi.
- Boyut etiketleri ayrıldı: "Paket (bildirilen)" (yükleyici, ölçülmedi), "Paket (ölçülen)", "Veri (ölçülen)". Alt bilgide "Ölçülen uygulama depolaması (paket + veri)", paylaşılan kapsayıcılar ayrı satırlarda, en sonda "Tüm uygulama kapsayıcıları, paylaşılanlar dahil".
- TR filtreler: Uygulama İçerenler, Uygulama Bulunmayanlar, Son 7 Günde Kullanılanlar, Olası Test Kopyaları.
- "Önizleme Cihazları" artık filtre değil. Önizleme ve Xcode test cihazı kümeleri menüde seçilemeyen bir bilgi bölümünde yalnızca sayı olarak gösteriliyor.

**Keşif doğruluğu (D-148)**
- `Containers` yoksa sonuç artık `unknown("no_container_directory")`; cihazın boş olduğu veya hiç açılmadığı çıkarılmıyor.
- `Containers` var ama `Bundle/Application` ve `Data/Application` yoksa `unknown("layout_unrecognized")`.
- iOS 26.5 dışındaki runtime'larda boş sonuç `unknown("layout_unverified")` oluyor; bulunan uygulamalar "liste eksik olabilir" notuyla gösteriliyor.
- Sonuç: bu Mac'te "Uygulama Bulunmayanlar" artık yalnızca iOS 26.5'te doğrulanmış boş cihazları gösterir. Önceki 11 "boş" cihazın tamamı `Containers` eksikliğine dayandığı için artık bilinmiyor.
- `com.apple.` öneki "Muhtemelen sistem uygulaması verileri" olarak, `.xctrunner` "olası" olarak etiketlendi; açıklama metni öneklerin sahiplik kanıtı olmadığını söylüyor.

**Kaynak verimliliği**
- Varlık yoklaması önceki sonucu yeniden kullanıyor: şimdi kapalı olan ve önceki yoklamada da kapalı olan, sonucu bilinen cihaz yeniden listelenmiyor (uygulamalar yalnızca açık cihaza kurulabilir). Açık, yeni, durumu değişen ve bilinmeyen cihazlar listeleniyor. 10 dakikada veya açık yenilemede tümü yeniden okunuyor. Sayfaya yeniden dönüldüğünde 20 cihaz yerine yalnızca açık veya değişen cihazlar listeleniyor; ilk açılış hepsini okur.
- Sınırlı tarama ve önbellek politikaları değişmedi. Yeni periyodik iş, sürekli tarama veya bağımlılık yok.

**Gerçek ölçüm**
- **Ertelendi.** Bellek baskısı kapanış boyunca da WARN (`kern.memorystatus_vm_pressure_level = 2`). Talimat gereği Mac yeniden başlatılmadı, süreç sonlandırılmadı, baskı zorlanmadı. Süre, tamlık, atıf, paylaşılan depolama ve ek yük ölçümleri raporlanamadı; backlog'a not edildi.

**Gizlilik**
- `docs/phases/m7-c-screenshots/` kaldırıldı ve görüntüler git-ignored `private/m7-c/` klasörüne taşındı; commit'e girmiyor.

**Doğrulama**
- `SimulatorAppInventoryTests` 17/17, `SRMAppCoreTests` hedefli (AppInventory 20, LocalizationCatalog 4, SimulatorBrowser 16) 40/40 geçti. Yeni testler: eksik `Containers` bilinmiyor, tanınmayan düzen bilinmiyor, doğrulanmamış runtime boş iddia etmez, yoklama yeniden kullanımı, test çalıştırıcı ayrımı, TR filtre terimleri.
- Görsel kontrol (önizleme paketi, kurulmadı, sonra silindi; yalnızca iOS 26.5 iPhone 17 Pro seçildi): 5 uygulama listesi, kapalı "Olası UI test çalıştırıcıları (5)" bölümü açılıp kapandı, genel ikon tutarlı, "Paket (bildirilen)" etiketleri doğru. Simülatör açılmadı. Menü arka planda açılamadığı için filtre menüsü görsel olarak kontrol edilmedi (metinler testli).
- Tam regresyon ve benchmark çalıştırılmadı.

**M7-C kapanışında duruldu.**
