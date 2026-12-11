# M7-A — Simulator Intelligence & Everyday Usability · Uygulama Raporu

Tarih: 2026-12-11 · Karar kayıtları: D-134 (M7-A GO, WidgetKit yerleşimi), D-135 (uygulama içi isteğe bağlı cihaz ölçümü) · Durum: **PO kabulünü bekliyor**

## 1. Dal ve başlangıç noktası

- Doküman commit'i `d62dadd` (main, yerel) doğrulandı ve yeniden commit'lenmedi.
- WidgetKit kararı ayrı bir doküman commit'iyle main'e işlendi: `cfc0728`. S-1804, D-120'deki gibi **v1.1 adayı, P1** olarak kaldı, sürüm kapısı değil, v1.3'e taşınmadı. D-133'teki açık madde kapandı. Genel `ROADMAP.md` değişmedi.
- Geliştirme dalı: `v1.1/m7-a-simulator-intelligence` (taban `cfc0728`). M7-A değişiklikleri henüz commit'lenmedi. Push yapılmadı.
- `v1.0.0` etiketi ve sürüm dosyaları değişmedi. Kurulu üretim uygulamasına dokunulmadı.

## 2. Yeniden kullanılan bileşenler

| Bileşen | Kullanımı |
|---|---|
| `SimulatorDiscovery` (`simctl list -j`) | Cihaz, açılış durumu, runtime kullanılabilirliği, cihaz türü, `lastUsedAt`, `dataPathSize` |
| Hafif depolama özeti (`observeStorageSummary`) | Runtime imaj boyutları, sayfa ilk açıldığında bir kez |
| `StorageScanner` + `StorageInventoryBuilder` | Cihaz başına ayrılmış, mantıksal ve özel boyut. Yeni tarayıcı yazılmadı. |
| `ProtectionRules.forDevice`, `RuntimeDependencyResolver` | Koruma durumu ve runtime ↔ cihaz ilişkisi |
| Daemon havuzu, tahsisler ve oturumlar | Yönetim ve tahsis bilgisi. Yeni istek yok, ikinci bir koordinasyon motoru yok. |
| Tasarım sistemi (`Card`, `StatusPill`, `EmptyStateView`, `KeyValueRow`) | Görsel kimlik korundu |

## 3. Mimari kararlar

- Saf mantık `SRMAppCore/SimulatorBrowser.swift` içinde: filtre, arama, sıralama, özet, önbellek, tahsis sunumu ve temizlik hazırlığı. Birim testlidir. Görünüm katmanında hesaplama yok.
- **D-135:** Uygulama yalnızca kullanıcı "Cihaz depolamasını ölç" düğmesine bastığında, yalnızca cihaz klasörünü kapsayan sınırlı bir tarama yapar. Bu tarama iptal edilebilir ve baskı altında reddedilir. Önceki "uygulamadan ayrıntılı tarama yapılmaz" metinleri buna göre güncellendi.
- Servis gözlenmediğinde yönetim durumu `unknown` olur, asla `unmanaged` gösterilmez. Bu durumda yönetilen sayısı da gösterilmez.
- Açılış durumu (Çalışıyor/Kapalı), runtime kullanılabilirliği ve yönetim durumu ayrı sütunlar ve ayrı filtrelerdir. Unavailable bir cihaz da çalışıyor olabilir (testli).
- Terminoloji: "Booted/Açık" yerine her yerde "Running/Çalışıyor" kullanılıyor (Genel Bakış ve içgörü metinleri dahil).

## 4. Uygulanan özellikler

- **Özet şeridi:** Cihazlar (kullanılamayan sayısıyla), Çalışanlar, Yönetilen, Cihaz verisi (ölçülen/toplam ve yaş) ve Runtime'lar (paylaşılan, bildirilen). Bilinmeyen değerler "Ölçülmedi" ya da "Bilinmiyor" olarak gösterilir, asla 0 olarak değil.
- **Filtreler:** Tümü, Çalışanlar, Kapalı, Yönetilen ve Kullanılamayan, her biri sayısıyla. İlk kullanımda Çalışanlar seçilidir. Ek olarak arama (büyük/küçük harf ve aksan duyarsız; Türkçe ı/İ dahil, UDID parçası da eşleşir), runtime filtresi ve cihaz türü filtresi var. Ad, runtime, durum ve depolamaya göre sıralanabilir; bilinmeyen boyutlar her iki yönde de sona gider. Filtre ve sıralama yerel olarak saklanır.
- **Boş durumlar:** Çalışan simülatör yoksa "Tüm Simülatörleri Göster" düğmesi çıkar. Metin, kapalı bir simülatörün kullanılmıyor demek olmadığını belirtir. Arama ya da filtre sonucu boşsa "Filtreleri Temizle" düğmesi gösterilir. Servis yokken Yönetilen filtresi "durum bilinmiyor" açıklaması gösterir.
- **Tablo:** UDID sütunu kaldırıldı. Ad satırı iki satırlıdır (ad + cihaz türü); ad ortadan kısaltılır ve tam adı ipucu olarak görünür. Durum noktası, kullanılabilirlik uyarı simgesi, yönetim etiketi ve depolama hücresi var. Depolama hücresi ölçülen değeri, eski ölçümü (saat simgesi), `≈` ile simctl tahminini, Eksik ve Bilinmiyor durumlarını ayrı gösterir.
- **Detay kartı:** Tam ad, cihaz türü, runtime, kopyalanabilir tam UDID, açılış durumu, runtime kullanılabilirliği (nedeniyle), yönetim durumu ve son kullanım (yalnızca simctl'den; yoksa Bilinmiyor) gösterilir. Depolama bölümünde ayrılmış, mantıksal ve özel boyut, ölçüm yaşı, koruma durumu ve anlam açıklaması var. Tahsis bölümünde tahsis kimliği, proje, katılımcı (oturum etiketi ve istemci türü, doğrulanmamış diye etiketli) ve bitiş zamanı gösterilir.
- **Temizlik hazırlığı (salt okunur):** Etiketi her zaman "Değerlendirilmedi"dir. Gözlenen sinyaller, engelleyen koşullar ve henüz belirlenemeyen koşullar listelenir. Hiçbir cihaz aday ya da "silinebilir" olarak işaretlenmez.
- **Runtime tablosu:** Bildirilen boyut sütunu eklendi. Her runtime bir kez sayılır.

## 5. Ekran görüntüleri (`docs/phases/m7-a-screenshots/`)

- `00-before-v1.0.0-tr.png`: v1.0.0'daki önceki hal (M5-B kabul görüntüsü). Kapalı cihaz listesi, kısalan adlar ve UDID sütunu görünüyor.
- `01-running-detail-tr.jpg`: Çalışanlar filtresi ve detay kartı (TR, açık tema).
- `02-empty-running-tr.jpg`: Çalışan simülatör yokken gösterilen boş durum (TR).
- `03-all-sorted-by-storage-tr.jpg`: Tümü filtresi, depolamaya göre sıralı (TR).
- `04-running-min-window-en-dark.jpg` ve `05-detail-cleanup-min-window-en-dark.jpg`: en küçük pencere (920 pt), EN ve koyu tema. Tablo yatay kaydırma olmadan sığıyor.

Görsel kontrol geçici bir önizleme paketiyle yapıldı. Paketin kimliği `com.onemsoft.labs.loadvian.m7apreview`, scratchpad'de duruyordu ve kurulmadı. Çalışan üretim servisine yalnızca okuma amaçlı bağlandı. Kontrolden sonra paket ve tercihleri silindi. Simülatör başlatılmadı, kapatılmadı. Önceden çalışan iPhone 17 Pro'ya dokunulmadı. Ölç düğmesine basılmadı, gerçek bir tarama da yapılmadı.

Not: İlk görüntü sırasında bir yenilemede 0 çalışan görüldü. Nedeni kesin olarak bilinmiyor; `lastUsedAt` değişimi tek başına yeniden başlatma kanıtı sayılmaz (PO geri bildirimi). Simülatörü ben açıp kapatmadım. Sonraki 15 ardışık okuma tutarlıydı.

## 6. Depolama ölçüm anlamı

Ayrıntılar `docs/simulator-intelligence.md` §2'de.

- **Ayrılmış:** APFS klonları her referansta tam sayılır, bu yüzden geri kazanılabilir alan değildir.
- **Mantıksal:** Seyrek dosyalar tam uzunlukla sayılır.
- **Özel:** Klonlarla paylaşılmayan veridir. Yine de kesin bir kazanım değildir.
- **simctl `dataPathSize`:** Yalnızca "bildirilen mantıksal" olarak gösterilir ve toplamlara katılmaz.
- **Runtime:** Paylaşılır ve bir kez sayılır.
- **Eksik tarama:** Kısmi değer gösterilmez.
- **Bayatlama:** Ölçümler 6 saatte eski sayılır ve otomatik olarak yeniden ölçülmez.

## 7. Kaynak verimliliği

| İşlem | Beklenen maliyet |
|---|---|
| Sayfayı açmak | Mevcut `simctl list` (20 s debounce, görünürken en fazla dakikada bir) ve bir kez hafif depolama özeti (`simctl runtime list` ile tek düzey listeleme). Yeni bir zamanlayıcı ya da yoklama yok. |
| Filtre, arama, sıralama | Bellekte, 20 cihaz için ihmal edilebilir. Alt süreç yok. |
| Tahsis ve yönetim bilgisi | Mevcut daemon yoklaması. Yeni IPC çağrısı yok. |
| Ölç düğmesi | Tek bir G/Ç ağırlıklı meta veri taraması: en fazla 90 s, en fazla 1.000.000 öğe, `.utility` önceliği, ana iş parçacığının dışında. Bellek tarayıcı sınırlarıyla kısıtlı. Baskı normal değilse ya da sistem kısıtlıysa reddedilir. İptal edilebilir. |
| Önbellek | `UserDefaults`, en fazla 2.000 kayıt (cihaz başına birkaç yüz bayt). |

## 8. Testler ve sonuçlar

Hepsi gerçekten çalıştırıldı; `swift build -j 2`, `swift test -j 2`, simülatör yok.

- `SimulatorBrowserTests`: **14/14 geçti.** Kapsam: filtre doğruluğu, çalışma durumu ile kullanılabilirlik ayrımı, servis yokken yönetim durumunun bilinmiyor olması, runtime ve cihaz türü filtreleri, Türkçe dahil arama, dört sıralama ve bilinmeyenlerin sonda kalması, boş Çalışanlar durumu, bilinmeyen değerin asla 0 olmaması, önbellek ve bayatlık, kısmi ölçümün önbelleğe değer olarak yazılmaması, runtime'ın tek sayılması, tahsis sunumu (bitmiş tahsisler gösterilmez), temizlik hazırlığının hiçbir zaman uygunluk kararı vermemesi ve son kullanımın yalnızca simctl'den alınması.
- `Phase03CLITests`: **13/13 geçti.** Bunlardan 3'ü yeni: ölçüm yalnızca cihaz kökünü tarar ve DerivedData atfı yapmaz; warning, critical ve unknown baskıda ölçüm reddedilir; iptal edilen ölçüm değer üretmez.
- `SRMAppCoreTests` (tüm hedef, yerelleştirme kataloğu dahil): **48/48 geçti.** Her anahtarın EN ve TR karşılığı var, yer tutucular eşleşiyor.
- `swift build`: başarılı. Yeni bir uyarı yok. `AppModel.swift:470`'deki uyarı önceden vardı.
- Yetkilendirme sınırları değişmedi: yeni bir IPC/MCP yöntemi ya da mutasyon yolu eklenmedi. Daemon ve LeaseKit testleri bu yüzden yeniden çalıştırılmadı.
- Tam v1.0.0 kıyaslama paketi ve iOS 27.2 runtime testleri çalıştırılmadı.

## 9. Bilinen sınırlamalar

- Cihaz başına ölçüm gerçek Mac'te çalıştırılmadı. Gerçek sistemde ayrıntılı tarama için ayrı onay gerekiyor; yalnızca fixture ile doğrulandı. Büyük bir cihaz setinde 90 s ya da 1.000.000 öğe bütçesi aşılırsa o çalıştırmadaki tüm cihazlar "Eksik" görünür.
- Bayatlık süresi (6 saat) ve "büyük" eşiği (1 GB) varsayımdır ve PO incelemesine açıktır.
- S-109 (koruma ve sabitleme) uygulanmadı. Detayda yalnızca mevcut StorageKit koruma durumu gösteriliyor.
- Katılımcı kimliği yalnızca Loadvian'a katılan ajanlar için biliniyor ve kendi bildirdikleri etiketlere dayanıyor.
- Tablo, tek bir cihaz için de en az iki satır yüksekliğinde.
- Ölç düğmesi demo modunda da gerçek cihaz klasörünü ölçer.

## 10. Kalan güvenlik riskleri

- **Ölç düğmesi gerçek bir dosya sistemi taraması başlatır.** Salt okunurdur, sınırlıdır ve baskı altında reddedilir. Yine de kaynak yönetimi uygulamasının kendi G/Ç yüküdür.
- Yıkıcı bir yetenek eklenmedi. Silme, sıfırlama, runtime kaldırma, temizlik, başlatma ve kapatma yok. Tahsis sonlandırma ve yeni ayrıcalık da yok. Üretim aktivasyonu ve koordinasyon garantileri değişmedi.

## 11. M7-B önerileri

- **İşi küçülten mevcut yetenekler:**
  - StorageKit koruma kuralları ve neden kodları
  - `CleanupPlanner` (yürütülemez planlar)
  - `RuntimeDependencyResolver`
  - İptal ve baskı durdurmalı `StorageScanner`
  - M7-A'nın cihaz ölçümleri, önbelleği ve `CleanupReadiness` sinyal ve engelleri
  - Daemon tahsis ve havuz durumu
  - M4-B'nin güvenilir onay kayıtları
- **Önce gereken:**
  - Öğe başına güvenilir onay yüzeyi (Q-016)
  - Yürütmeden hemen önce yeniden doğrulama: açılış durumu, tahsis, Xcode/xcodebuild etkinliği
  - Önce ve sonra boş alan doğrulaması (S-412)
  - Runtime kaldırma yalnızca desteklenen `simctl runtime` yoluyla (S-414)
- **Sıra önerisi:** Önce kullanılamayan cihazlar için salt okunur bir aday listesi ve onay akışı tasarımı (S-413). Ardından cihaz başına onaylı tek bir `simctl delete` işlemi.

## 12. Değişen dosyalar

- **Kaynak:**
  - `Sources/SRMAppCore/SimulatorBrowser.swift` (yeni)
  - `Sources/SRMApp/SimulatorsView.swift`
  - `Sources/SRMApp/AppModel.swift`
  - `Sources/SRMCLI/Phase03Commands.swift`
  - `Sources/SRMApp/Resources/Localizable.xcstrings`
- **Test:**
  - `Tests/SRMAppCoreTests/SimulatorBrowserTests.swift` (yeni)
  - `Tests/SRMCLITests/Phase03CLITests.swift`
- **Doküman:**
  - `docs/simulator-intelligence.md` (yeni)
  - `docs/app.md`
  - `docs/decision-log.md` (D-135)
  - `docs/product-backlog.md`
  - `CLAUDE.md`
  - bu rapor ve ekran görüntüleri

M7-A kabul kapısında durdum. PO kabulünü bekliyorum.

## Kapanış (2026-12-11, PO geri bildirimi sonrası)

M7-A, PO onayıyla yerel olarak commit'lendi (commit `29dfe28`; push yok). Hedefli düzeltmeler ayrı bir commit'te:

1. **Son kullanım:** `lastUsedAt` ISO 8601 olarak ayrıştırılıyor ve uygulama dili ile yerel saat diliminde gösteriliyor; ham değer gösterilmiyor, ayrıştırılamazsa "Bilinmiyor".
2. **Sade detay:** Mantıksal/özel boyut ve semantik açıklamalar kapalı "Teknik ayrıntılar" grubuna ve yardım etiketlerine taşındı.
3. **Üç ayrı boyut:** "Yaklaşık boyut (simctl)", "Diskte ölçülen" ve "Tahmini geri kazanılabilir (en fazla …)" ayrı satırlar; tahmin yalnızca tam ölçümden türetilir.
4. **Demo izolasyonu:** Demo modunda ölçüm düğmesi devre dışı ve `DeviceMeasurementGate` dosya sistemine dokunmadan reddediyor (test edildi).
5. **Yeniden başlatma çıkarımı:** Rapordaki `lastUsedAt` temelli yorum geri alındı; dokümana bu değerin tek başına kanıt sayılmadığı yazıldı.
6. **Kısmi sonuç:** Her cihaz klasörü ayrı tarama isteği; durdurmadan önce biten cihazlar tam ölçümünü korur, yarım kalan "Eksik" olur, hiç başlanmayanlar eski kaydını korur; eksik sonuç önceki tam ölçümün yerine geçmez. Özet yalnızca tam cihazları toplar ve "x/y ölçüldü" der. Sembolik bağlantılı cihaz klasörleri atlanır.
7. **6 saat:** Ürün varsayılanı olarak gerekçesiyle belgelendi (`docs/simulator-intelligence.md`); yalnızca etiketi değiştirir, otomatik ölçüm yoktur.

### Gerçek Mac ölçümü (PO yetkili, salt okunur)

- Koşullar: bellek baskısı normal (seviye 1) ölçüm öncesi ve sonrası; swap kullanımı yüksekti (6,2/7,2 GB); açık simülatör yoktu; hiçbir simülatör açılıp kapatılmadı, veri değiştirilmedi.
- Sonuç: 20/20 cihaz tam ölçüldü, durma yok, hata yok; 236.445 girdi; toplam ayrılmış alan 38,16 GB.
- Süre: 8,45 s duvar saati. CPU: 0,33 s kullanıcı + 4,18 s sistem (G/Ç ağırlıklı meta veri taraması). Test sürecinin tepe RSS'i 26 MB.
- **Dürüst not:** Çıktı filtremdeki bir hata nedeniyle ölçüm iki kez çalıştı (ilk çalıştırmanın sayıları ekrana düşmedi). Her ikisi de salt okunurdu; raporlanan sayılar ikinci (sıcak önbellekli) çalıştırmaya ait, soğuk önbellek süresi bu yüzden daha uzun olabilir.
