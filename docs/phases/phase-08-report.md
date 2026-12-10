# Phase 08 / M4-C Raporu — Native Menu Bar & Notifications

Tarih: 2026-12-10 · Durum: **APPROVED WITH EXPLICIT LIMITATIONS; M4 tamamlandı, Beta kabul edildi (D-109)** · Kararlar: D-105 (M4-B final onay, M4-C GO), D-106, D-107, D-108, D-109 · Temel commit: `50b3815` (push yok)

## 1. Uygulanan işlevsellik

**Menü çubuğu (D-106)**
- SwiftUI `MenuBarExtra` (window stili), mevcut tek `AppModel` üzerinde (`AppModel.shared`; app delegate başlatır, pencere olmadan da çalışır). Yeni collector, poller ya da koordinasyon otoritesi yok.
- Durum ikonu: normal / uyarı / kritik / kullanılamıyor (taze host okuması + politika eşikleri; bayat/eksik okuma = kullanılamıyor). Kompakt gösterim tercihi: yalnız simge, RAM, CPU, bellek baskısı.
- Panel: bellek baskısı, RAM, CPU (+yük), swap doluluğu ve giriş/çıkış hızı, kullanılabilir disk, daemon bağlantısı, kaynak politikası, etkin/bekleyen iş yükleri, etkin kiralamalar, bekleyen onaylar, karantinadaki simülatörler. Daemon verisi yoksa sayılar gizlenir (sıfır gösterilmez).
- Panel salt okunur: yalnızca gezinme (Pano, İş Yükleri, Kuyruk, Onaylar, Entegrasyonlar, Ayarlar), Yenile ve Çık. Mutasyon kısayolu yok; üretim otomatik etkinleştirilmez.

**Yerel bildirimler (D-107)**
- `UNUserNotificationCenter`, varsayılan kapalı; kullanıcı açınca izin istenir. Uzak bildirim ve telemetri yok.
- 8 kategori: kritik bellek baskısı, uzun bekleme, bekleme sonrası kabul, build/test tamamlanma, build/test hatası, simülatör karantinası, bekleyen onay, daemon bağlantı kaybı.
- Saf `NotificationEngine`: geçiş tabanlı, ilk gözlem baz çizgisi, değişmeyen durum tekrar etmez, bayat/bilinmeyen değer değişiklik sayılmaz, kategori+konu başına ayarlanabilir cooldown, toplu olay özeti, kategori tercihleri, güvenli gezinme (bildirim yalnızca ilgili ekranı açar). İçerikte proje yolu, etiket, PID ya da kimlik bilgisi yok.

**Entegrasyon durumu (S-1704, D-108)**: MCP araç listesi sunucunun kendi tablosundan (`MCPCapabilities`, 13 salt okunur + 7 koordinasyon), gerçek daemon oturumları (beyan edilen tür; doğrulanmış kimlik iddiası yok), Claude Code doğrulandı (D-093), Codex/Cursor henüz doğrulanmadı, üretim etkinleştirme durumu, `srm mcp --print-config` komutları. Ajan yapılandırması okunmaz/yazılmaz.

**Yaşam döngüsü**: menü çubuğu açıkken ana pencere kapanınca uygulama menü çubuğunda çalışmaya devam eder (Dock simgesi gizlenir); açık Çık (panel, ⌘Q). Daemon sahipliği kuralları değişmedi. LaunchAgent / oturum açılışında başlatma yok.

**Yerelleştirme ve görünüm**: 120 yeni EN/TR anahtarı (menü çubuğu, durumlar, bildirimler, ayarlar, bayat/kullanılamıyor). Açık/Koyu/Sistem korundu. IPC/JSON tanımlayıcıları İngilizce.

## 2. Ekran görüntüleri (`docs/phases/phase-08-screenshots/`)
- `menubar-panel-tr-dark-demo.jpg` — TR, koyu, demo namespace koordinasyon sayıları (kısıtlı politika, 4 bekleyen)
- `menubar-panel-en-light.jpg` — EN, açık, gerçek host (uyarı basıncı), daemon yok
- `panel-navigation-queue-tr-dark.jpg` — panelden “Bekleyen iş yükleri” → Kuyruk, panel kapanır
- `integrations-en-light.jpg`, `settings-en-dark.jpg`, `settings-notifications-tr-dark.jpg`

## 3. Hedefli test sonuçları (gerçekten çalıştırıldı)
- `SRMAppCoreTests.MenuBarStatusTests` 4/4, `NotificationEngineTests` 10/10, `LocalizationCatalogTests` 4/4 (yeni dinamik anahtar testi dahil) — geçti.
- `SRMMCPTests.CapabilitiesTests` 1/1 — geçti.
- Tam suite, benchmark, fuzzing, stres testi çalıştırılmadı (talimat gereği).

## 4. Uygulama doğrulaması (bundled debug app, sentetik demo)
- Derleme + başlatma: tamam. Menü çubuğu pencere açıkken ve kapalıyken çalışıyor; panelden Pano ile pencere geri açılıyor.
- Bağlantısız ve bayat durumlar: daemon yokken “Daemon çalışmıyor” ve sayılar gizli; demo daemon düşünce “Bayat · 30 sn” etiketi görüldü.
- EN/TR (yüzde biçimi `%78` / `78%`) ve Açık/Koyu doğrulandı.
- Temiz sonlandırma: uygulama menüsünden ve panel Çık'tan; SRMApp ve uygulamanın başlattığı demo `srmd` kapandı (`pgrep` boş). Bağımsız daemon yoktu.
- Doğrulama sırasında bulunup düzeltilen 2 hata: (1) `isInserted` binding'i her güncellemede tercih yazıp %99 CPU döngüsü yaratıyordu → yalnızca gerçek değişiklik atanıyor; (2) `Text` içine gömülü SF Symbol durum öğesinde çizilmiyordu (yalnız-simge modunda öğe görünmezdi) → düz `Image` + `Text`.
- **Bildirim teslimi doğrulanmadı:** izin istendi, macOS durumu “reddedildi” döndü (kullanıcı kararı ya da ad-hoc imza). İzin/yönlendirme arayüzü (“Sistem Ayarları'nı aç”) doğrulandı; dedup/cooldown/geçiş mantığı sentetik gözlemlerle birim testte doğrulandı.

## 5. Kaynak gözlemi (kısa, tek örnek, debug build)
- Ana pencere açık (Kuyruk, demo senaryosu çalışırken): ort. ~%0,85 CPU (30 sn), ~92 MB phys footprint.
- Pencere kapalı, yalnız menü çubuğu: ort. ~%0,01 CPU (60 sn), ~91 MB footprint, 6 thread. Bütçe doğrulaması M5'te.

## 6. Kalan engeller
- Gerçek bildirim teslimi ve tıklayınca gezinme, kullanıcı macOS izni verene kadar kanıtlanamaz (S-1801).

## 7. Engelleyici olmayan backlog
- S-1801 bildirim tesliminin gerçek dünyada doğrulanması; S-1802 imzalı kimlik (bildirim/status item); S-1803 isteğe bağlı oturum açılışında başlatma + marka ikonu; S-1804 WidgetKit widget'ları (M5 değerlendirmesi, Onur'un isteği).
- M5'e aynen korunanlar: bayat simülatör envanteri ve güvenli yenileme, kabul eşiği kalibrasyonu, build bekleme süresi optimizasyonu, yardımcı süreç tutma eşiği kalibrasyonu, S-01 boot edilmiş cihaz boşta atfı, son CLI tamamlama ve simülatör kapatma düzeltmelerinin gerçek dünyada teyidi.
- Kapsam dışı: Mac App Store, Onemsoft HQ, ticari lisans, Android.

## 8. Git durumu
Commit/push yapılmadı. Değişenler: `Package.swift`, `Sources/SRMApp/*` (yeni: `MenuBar.swift`, `Notifications.swift`, `IntegrationsView.swift`), `Sources/SRMAppCore/*` (yeni: `MenuBarStatus.swift`, `NotificationEngine.swift`, `IntegrationStatus.swift`), `Sources/SRMMCP/Capabilities.swift`, testler, `docs/*`, `CLAUDE.md`. `docs/product-backlog.md` ve `docs/roadmap.md` başka oturumların commit edilmemiş değişikliklerini de içeriyor; korundu.

## 9. Öneri
Kabul kriterleri bildirim tesliminin gerçek kanıtı dışında karşılandı. **Öneri: M4 Beta'yı APPROVED WITH EXPLICIT LIMITATIONS olarak kabul etmek** (sınırlama: bildirim teslimi izin verildikten sonra kısa bir sentetik kontrolle teyit edilecek, S-1801). M5 otomatik başlatılmadı.

## 10. Kabul ve kapanış (D-109)
- Product Owner kararı (2026-12-10): **M4-C APPROVED WITH EXPLICIT LIMITATIONS; M4 AI Agent Ecosystem COMPLETED; Beta kabul edildi.**
- Bildirim kontrolü: macOS izni sonradan “verildi” oldu. Tek bir sentetik kontrol yapıldı (Ayarlar → Test bildirimi + demo koşulu Kritik → Normal ile kuyruktan kabul geçişleri). Ekran görüntüleri Bildirim Merkezi'ni yakalamadığı için banner teslimi ve tıklayınca gezinme ajan tarafından görsel olarak kanıtlanamadı; S-1801 M5 doğrulaması için korunuyor.
- Demo süreçleri kontrol sonrası durduruldu; üretim etkinleştirmesi kapalı; push yok.

