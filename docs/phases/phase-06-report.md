# Faz 06 Raporu — Native macOS App (M3 Alpha)

Tarih: 2026-12-10 · Baz commit: `df7afc8` (Faz 05, yerel) · Durum: **APPROVED WITH EXPLICIT LIMITATIONS** (2026-12-10, D-090); M3 tamamlandı, Alpha kabul edildi. Push yok.

## 1. Teslim edilenler

- **`SRMApp`** (SwiftPM executable, SwiftUI + Observation + Swift Charts) ve UI'sız **`SRMAppCore`** kütüphanesi. Yeni bağımlılık yok, deployment target macOS 26.
- **Gezinme**: Overview, Resources, Simulators, Storage, Workloads, Queue, Policies, Sessions, Settings, About (sidebar: İzleme / Koordinasyon / Uygulama; ⌘1…, ⌘R).
- **Tasarım sistemi** (`DesignSystem.swift`): semantik renkler, tipografi, boşluk, kart/yüzey, durum noktası ve pill, metrik kutusu, kapasite çubuğu, boş/hata/yükleniyor durumları, "Canlı / Eski / Kullanılamıyor / Demo verisi" etiketleri, SF Symbols. Light, Dark, System.
- **IPC istemcisi** (`DaemonTransport`): mevcut Unix socket protokolü, `daemon.hello` ile v3 (v2 fallback) müzakeresi, seri kuyruk, 5 s timeout, sınırlı backoff 1→30 s, bağlantı kaybında son veri "Eski" etiketiyle kalır. GUI ikinci bir otorite tutmaz (D-086).
- **Daemon başlatma** (D-087): yalnız açık kullanıcı eylemiyle, foreground child, argv, root yok, LaunchAgent yok; önce socket yoklanır, `srmd` instance lock'u ikinci daemon'u reddeder. Uygulama yalnız kendi başlattığı daemon'u SIGTERM ile durdurur.
- **Demo modu**: ayrı `--test-namespace` daemon (`$TMPDIR/srm-demo`, `synthetic-demo-*` cihazlar, Normal/Uyarı/Kritik sinyal fixture'ı); senaryo gerçek policy/coordinator üzerinden fixture iş yükleri gönderir, hiçbir şey çalıştırmaz. Tüm demo değerleri etiketli, banner görünür.
- **Lokalizasyon** (D-045, D-088): tek String Catalog, 581 anahtar, EN + TR; sistem dili varsayılan, Ayarlar'dan yeniden başlatmadan değiştirilebilir.
- **Paketleme**: `scripts/build-app.sh` → `build/Simulator Resource Manager.app` (`Helpers/srmd` dahil, ad-hoc imza, yalnız yerel). Talimatlar: `docs/app.md`, README.
- **Dokümantasyon**: `docs/app.md` (yeni), D-085…D-089, roadmap (M3, Faz 06, Faz 10 dağıtım), backlog S-1601…S-1609, Q-036 güncellemesi, README, CLAUDE.md, AGENTS.md.
- Küçük çekirdek değişiklikleri: `SRMCLI.observeStorageSummary` (yalnız hafif özet, additive), sürüm `0.6.0-alpha+phase06`.

## 2. Gerçek host doğrulaması (Mac16,1, 16 GB, macOS 27.2.1, bellek baskısı boyunca WARN)

| Kontrol | Sonuç |
|---|---|
| Release derleme ve .app başlatma | Geçti |
| 10 sayfa gezinme | Geçti |
| Gerçek veri: bellek bileşimi, baskı, CPU, swap doluluğu/etkinliği, disk, 20 simülatör, 2 runtime, depolama özeti, süreç grupları | Geçti |
| Daemon yok durumu ve backoff | Geçti |
| Uygulamadan standart daemon başlatma, v3 bağlantı, policy dry-run (gerçek WARN → "Bekle") | Geçti |
| Bağımsız başlatılan `srmd`: uygulama bağlandı, uygulama kapanınca daemon çalışmaya devam etti | Geçti |
| Bağlı daemon kapanınca: "Eski · N sn" etiketleri ve backoff | Geçti |
| Demo modu + senaryo: kabul, FIFO kuyruk, lease ile `reuse`, tamamlanma | Geçti |
| EN ↔ TR anında geçiş, Light ↔ Dark | Geçti |
| Çıkışta uygulamanın başlattığı standart ve demo daemon'ları düzgün durdu (`drained=true`) | Geçti |
| Kaynak kullanımı (kısa pencere, WARN): uygulama footprint ~80 MB, arka planda ~%0,3 CPU; `srmd` ~5–6 MB | Gözlem, benchmark değil (M5) |

Doğrulama sırasında bulunan ve düzeltilen hatalar:

1. Bellek ve swap doluluğu grafikleri sıfırda çiziliyordu: `UInt64?.map(Double.init)` → `Double(bitPattern:)` seçiliyordu. Düzeltildi.
2. **Taze host'ta daemon başlamıyordu** (`state_directory_rejected: create_failed`): `srmd` yalnız `authority` yaprağını oluşturuyor, üst ürün klasörü yoktu. Launcher artık yalnız bu klasörü 0700 ile oluşturuyor; regresyon testi eklendi. `srmd`'nin kendisi için borç: S-1605.
3. Başlatma hatası İş Yükleri sayfasında görünmüyordu; artık daemon gerektiren her sayfada gösteriliyor.
4. "Bu uygulama başlattı: PID 0" (PID `run()` öncesi okunuyordu). Düzeltildi.
5. İngilizce'de "Zero kB/s" yazıyordu; sayısal biçim zorunlu kılındı.
6. TR'de iki sütun "Durum" idi; "Kullanılabilirlik" olarak düzeltildi. Simülatör listesi artık görünür sayfada en fazla dakikada bir yenileniyor (120 s eski etiketi dürüst kalsın diye).

## 3. Testler

D-074 gereği yalnız etkilenen suite: `swift test -j 2 --skip-build --filter SRMAppCoreTests` → **18 test, 0 hata, 0 atlanan** (bağlantı mantığı, backoff, freshness, cadence, dil çözümü, çıkış kodları, bellek semantiği, örnekleyici, insight sırası, demo fixture izolasyonu, transport v3 müzakere ve kayıp tespiti, demo senaryosunun production'ı reddetmesi, ürün klasörü regresyonu, katalog bütünlüğü). Diğer suite'ler çalıştırılmadı (yalnız additive `SRMCLI` değişikliği).

## 4. Ekran görüntüleri

`docs/phases/phase-06-screenshots/`: Overview (TR, daemon yok / bağlı; EN Dark demo; EN Dark daemon kaybı), Resources (TR), Simulators (EN Dark, demo havuzu), Storage (EN Dark), Workloads ve Queue (TR, demo senaryosu), Policies dry-run (TR), Settings (EN Dark).

## 5. Sınırlamalar

- Production namespace mutasyonları kapalı; gerçek build adaptörü yok; gerçek simülatör kiralama aktif değil; S-01 açık.
- Onay yüzeyi yok (Q-016/Q-036): `request_user_approval` bekleme olarak görünür.
- Uygulamadan ayrıntılı depolama taraması yok; geçmiş yalnız bellekte (300 nokta); uygulama ikonu yok; ad-hoc imza.
- Eşikler kalibre edilmemiş hipotez (S-1506). Performans ölçümleri kısa pencereli gözlem, benchmark değil.
- Sistem menüleri (Düzen, Pencere…) sistem dilini izler; uygulamanın kendi menüleri seçilen dili izler.

## 6. Host değişiklikleri ve temizlik

- Oluşturuldu: `~/Library/Application Support/SimulatorResourceManager/authority` (0700, standart daemon durumu), `$TMPDIR/srm-app/srmd.log`, `$TMPDIR/srm-demo/` (demo fixture ve durum). Hiçbiri silinmedi.
- Uygulama tercihleri (`com.onemsoft.labs.simulator-resource-manager`) sistem dili/görünümüne geri alındı.
- Başlattığım tüm süreçler (uygulama, `srmd` örnekleri) durduruldu; çalışan SRM süreci yok. Hiçbir iOS simülatörü boot edilmedi (`simctl list devices booted`: 0).

## 7. Git durumu

- Faz 05 yerel commit: `df7afc8` (M2 kabulü D-084 dahil). Push yok.
- M3 değişiklikleri **commit edilmedi**. Başka oturumdan gelen ilgisiz "Future milestone candidates" değişiklikleri (`docs/roadmap.md`, `docs/product-backlog.md`) çalışma ağacında korunuyor ve M3 commit'ine seçici staging ile dahil edilmeyecek.

## 8. Karar bekleyen

Karar verildi (2026-12-10, D-090): Faz 06 APPROVED WITH EXPLICIT LIMITATIONS, M3 tamamlandı, yerel commit yetkilendirildi; M4 GO (yalnız M4-A).
