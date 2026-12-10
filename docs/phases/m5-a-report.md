# M5-A Raporu — Marka ve Ürün Kimliği

Tarih: 2026-12-10 · Durum: **M5-A inceleme kapısında** · Temel commit: `5e1c156`

## 1. Kapsam

Yalnızca dokümantasyon ve planlama. Kod, test, benchmark, protokol, paketleme, lisans/faturalama ve depo görünürlüğüne dokunulmadı. Push yapılmadı.

## 2. Güncellenen marka karar kayıtları

| Kayıt | İçerik |
|---|---|
| D-111 (Approved) | Marka **Loadvian** (Onemsoft Labs, `loadvian.com`) geçici olarak seçildi; M5-A GO; hukuki tescil kontrolü yapılmadı |
| D-112 (Proposed) | Kontrollü yeniden adlandırma stratejisi (R1 görünen kimlik, R2 teknik tanımlayıcılar; iç modüller ve güvenlik yüzeyleri sabit) |
| D-113 (Proposed) | Marka kimlik sistemi ve M5 sürüm kimliği kontrol listesi |
| Q-001 | Geçici olarak yanıtlandı (Loadvian) |
| D-114 (Approved) | M5-D web sitesi ve dağıtım altyapısı kararı (`docs/release-plan.md`); yalnızca doküman, başlatılmadı |
| Q-038…Q-041 (yeni) | Marka/tescil kontrolü, CLI/daemon adları, bundle id, telif sahibi satırı |

Ayrıca güncellendi: `roadmap.md` (M5 "devam ediyor", M5-A GO), `product-vision.md`, `capability-inventory.md`, `product-backlog.md` (S-1601, S-1610), `README.md` (başlık, slogan, durum, geçiş notu), `CLAUDE.md` (proje durumu).

## 3. Önerilen kimlik spesifikasyonu (`docs/brand-identity.md`)

- **Ad:** Loadvian (tek kelime, yalnızca L büyük; kullanıcıya dönük metinde "SRM" yok; ® / ™ yok).
- **Slogan (öneri):** "Build smarter. Run lighter." · **Kısa açıklama:** "The resource manager for AI-powered development." · Uzun açıklama taslağı yetenek envanteriyle sınırlı.
- **Ton:** kesin, sakin, kanıta dayalı; "temizleyici" ve abartı dili yok; tazelik etiketleri (live/stale/demo) korunur.
- **Renk:** durum renkleri sistem renkleri olarak kalır; marka vurgusu kobalt-çivit aralığında (başlangıç önerisi `#3D4FD8` / `#7C8BFF`, kontrast doğrulaması gerekli).
- **İkon:** macOS 26 katmanlı ikon; üç yön önerisi (birleşen şeritler, headroom göstergesi, katmanlı "L"); cihaz silueti, süpürge/parıltı, alev/şimşek, maskot yok.
- **Menü çubuğu:** şablon (monokrom) özel SF Symbol, dört durum renkle değil şekille.
- **Tipografi:** SF Pro, metrikler için SF Mono / tabular rakamlar; uygulamaya font gömülmez.
- **UI kısıtları:** native kontroller, marka yalnızca ikon/About/boş durumlar/web/sürüm varlıklarında; EN birincil, TR ikincil; telemetri ve upsell yok.

## 4. Kontrollü yeniden adlandırma planı (`docs/rename-plan.md`)

| Sınıf | Kapsam |
|---|---|
| **Şimdi (R1, düşük risk)** | `SRMIdentity.productName`, `Loadvian.app`, `CFBundleName/DisplayName`, MCP `serverTitle`, ürün adını içeren 2 lokalize metin, README/doküman başlıkları |
| **Sonra (R2, koordineli)** | `srm`→`loadvian`, `srmd`→`loadviand`, bundle id (`com.onemsoft.loadvian` önerisi), MCP sunucu adı `loadvian`, `Application Support/Loadvian/authority`, `$TMPDIR/loadvian/loadviand.sock`, defaults/bildirim önekleri |
| **Ertele** | GitHub depo adı (Phase 10'da görünürlük değişikliğiyle birlikte), Swift paket adı, Homebrew, DMG, web sitesi, LaunchAgent etiketi, LICENSE |
| **Sabit kalmalı (güvenlik)** | `SRM*` modül/tip adları, IPC protokol v4 semantiği, JSON anahtarları, hata kodları, MCP araç adları ve şemaları, SQLite şema v3, kiralama/fence semantiği, dosya sistemi güvenliği, tarihsel dokümanlar |

Geriye uyumluluk: tek kurulum referans Mac. Eski authority dizini otomatik taşınmaz/silinmez (yeni authority; eski dizin raporlanır). Claude Code MCP kaydı araç tarafından değiştirilmez; kullanıcı `--print-config` ile yeniden ekler. `srm` adı halka açık dağıtılmaz (jenerik ve macOS'un eski secure-remove aracının adı).

## 5. Sürüm kimliği kontrol listesi (`docs/release-identity-checklist.md`)

18 madde: tescil kontrolü, uygulama ikonu, menü çubuğu ikonu, vurgu rengi, görünen kimlik, teknik tanımlayıcılar, README, web sitesi, ekran görüntüleri, GitHub sosyal önizleme, depo adı, sürüm notları, Homebrew, DMG, imzalama/noterleme, lisans ve telif (bugün dosya başlığı yok; MIT `LICENSE` Phase 10'da), sürüm dizesi, ajan entegrasyon dokümanları. Hepsi "Open".

## 6. Doğrulama

Yalnızca doküman değişikliği; derleme veya test çalıştırılmadı (talimat gereği). Kimlik envanteri `5e1c156` üzerinde salt-okunur grep ile çıkarıldı. Simülatör, daemon veya ağ kullanılmadı.

## 7. Önerilen sonraki adım

1. Q-039 (CLI/daemon adı) ve Q-040 (bundle id) kararları.
2. **R1 — görünen kimlik** uygulaması (küçük, hedefli testlerle).
3. Paralel olarak ikon konsept tasarımı (S-1611).
4. Ardından R2; Q-038 tescil kontrolü Phase 10'dan önce.

## 8. Git durumu

Değişiklikler commit edilmedi; push yok. Yeni: `docs/release-plan.md`, `docs/brand-identity.md`, `docs/rename-plan.md`, `docs/release-identity-checklist.md`, `docs/phases/m5-a-report.md`. Değişen: `CLAUDE.md`, `README.md`, `docs/capability-inventory.md`, `docs/decision-log.md`, `docs/open-questions.md`, `docs/product-backlog.md`, `docs/product-vision.md`, `docs/roadmap.md`.
