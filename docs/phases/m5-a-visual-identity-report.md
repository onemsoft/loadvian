# M5-A — Nihai Görsel Kimlik ve Marka Varlıkları Raporu

Tarih: 2026-12-10 · Durum: **ONAYLANDI** (Product Owner, D-118) · push yapılmadı.

## 1. Özet

Layered Core sembolü, birincil referans panosuna (kimlik sistemi panosu) sadık kalarak temiz vektör geometriyle yeniden kuruldu: önde Mint→Teal L, sol-alta kaymış iki koyu teal katman ve ayrık çekirdek kare. Tüm varlıklar tek bir deterministik script ile üretiliyor; ücretli servis, fal.ai veya AI görsel üretimi kullanılmadı. Referans panolardan kırpılmış hiçbir öğe üretim varlığı olarak kullanılmadı.

## 2. Varlıklar (`assets/brand/`, ayrıntı: `assets/brand/README.md`, liste: `MANIFEST.txt`)

| Grup | Yol | İçerik |
|---|---|---|
| Referanslar | `references/` | İki PO panosu (yalnızca referans) |
| Master sembol | `master/` | Tam renk (koyu zemin), açık zemin, flat, mono, beyaz, siyah, compact SVG; `png/` 256/512/1024 şeffaf |
| Wordmark / lockup | `wordmark/` | Wordmark, yatay, dikey, tagline, "by Onemsoft Labs"; açık ve koyu; SVG + @2x PNG |
| Uygulama ikonu | `app-icon/` | `AppIcon.icon` (Icon Composer), sistem render'ı 1024, Dark/Clear/Tinted ve 16–128 px render'lar, düz SVG |
| Menü çubuğu | `menu-bar/` | Monokrom template SVG, 18 pt @1x/@2x/@3x |
| Favicon | `favicon/` | SVG, PNG 16/32/48/64/192/512, apple-touch 180 (`loadvian-web` için teslim) |
| Sosyal | `social/` | GitHub 1280×640, OG 1200×630, avatar 1024, lansman 1920×1080 |
| Widget | `widget/` | Yalnızca görsel referans, örnek veri etiketli (WidgetKit yok) |
| QA | `qa/` | Karşılaştırma sayfası, gerçek ekran görüntüleri |

Üretim: `swift scripts/brand/generate-brand-assets.swift` ve `swift scripts/brand/compose-qa-sheet.swift` (yalnızca sistem framework'leri ve Xcode `ictool`/`actool`).

## 3. Uygulama entegrasyonu

- `scripts/build-app.sh`: `AppIcon.icon`, `xcrun actool` ile `Assets.car` + `AppIcon.icns` olarak derleniyor; Info.plist'e `CFBundleIconName`/`CFBundleIconFile` eklendi.
- Menü çubuğu: Normal durumda Loadvian template glifi (16 pt, `isTemplate`); Uyarı/Kritik/Kullanılamaz mevcut durum sembollerini koruyor. Metrik gösterimi ve erişilebilirlik etiketi değişmedi.
- About sayfası ve menü paneli başlığı: SF Symbol yerine marka sembolü (açık modda Midnight çekirdekli varyant).
- `DS.Brand` tokenları (Midnight, Teal, Mint, Pearl, Slate) yalnızca kimlik yüzeylerinde; durum renkleri sistem renkleri olarak kaldı. Dashboard, navigasyon, yerelleştirme, IPC/MCP/SQLite ve politikalar değişmedi.

## 4. Doğrulama (yalnızca minimum)

- 28 SVG `xmllint` ile geçerli; harici referans (`http`, `file`, `<image>`) yok. `icon.json` geçerli JSON.
- PNG boyutları ve şeffaflık kontrol edildi (sembol, menü çubuğu, favicon, sosyal, ikon köşe alfa = 0; menü çubuğu template yalnızca siyah + şeffaf).
- `ictool` Default/Dark/Clear/Tinted render'ları başarılı; `actool` derlemesi başarılı.
- `build-app.sh debug` iki kez çalıştı (ikincisi açık zemin varyantı düzeltmesi için); derleme hatası yok. Bellek baskısı build sırasında WARN seviyesindeydi (küçük artımlı build).
- Uygulama açıldı, `loadviand` (benim başlattığım) ile bağlandı (protokol v4), `production status` → `enabled: false`. Dock'ta ikon sistem şekliyle görünüyor (eski tip gri plaka yok).
- Temizlik: uygulama kapatıldı, başlattığım daemon SIGTERM ile `drained=true` durdu; açık simülatör 0. Uygulama görünüm tercihi ekran görüntüsü için geçici olarak Açık yapıldı ve Sistem'e geri alındı.
- Tam regresyon, benchmark, simülatör boot veya gerçek iş yükü çalıştırılmadı; Swift testleri bu pakette çalıştırılmadı (değişiklik yalnızca sunum katmanında).

## 5. QA materyali

- Karşılaştırma sayfası: `assets/brand/qa/loadvian-identity-comparison-sheet.png`
- Gerçek ekran görüntüleri: `assets/brand/qa/screenshots/app-about-light.png`, `app-about-dark.png`, `dock.png`, `menubar-warning-state.png`

## 6. Kalan görsel sınırlamalar

- Referans Mac bellek baskısı WARN seviyesinde olduğu için menü çubuğunda gerçek Normal durum görüntüsü alınamadı; glif yalnızca karşılaştırma sayfasında gerçek boyutta render edildi. Brand glifin tüm durumlarda görünmesi istenirse (durum rozetiyle) ayrı bir PO kararı gerekir.
- CoreSVG `<text>` çizmiyor; PNG'lerdeki tagline/açıklama metinleri macOS sistem fontuyla CoreText üzerinden çiziliyor. Kamuya açık pazarlama öncesinde OFL bir fonta (ör. Inter, indirme onayı gerekir) veya outline metne geçilmeli (checklist 4a).
- Flat varyantın Pearl çekirdeği açık zeminde kayboluyor; açık zemin için `loadvian-symbol-on-light` kullanılmalı.
- About sayfasındaki "Geçici ürün adı; kalıcı ad henüz belirlenmedi." metni artık güncel değil; bu pakette değiştirilmedi (onayınızla düzeltilebilir). Roadmap'teki "commit pending report" ifadesi de bekliyor.
- Wordmark harfleri özel geometri; profesyonel bir tipograf incelemesi yapılmadı.

## 7. Harici maliyet

Yok. Ücretli servis veya AI görsel üretimi kullanılmadı.

## 8. Git durumu

Değişiklikler commit edilmedi, push yapılmadı. Değişen: `Sources/SRMApp/{DesignSystem,MenuBar,SettingsAboutViews}.swift`, `scripts/build-app.sh`, `docs/{brand-identity,decision-log,release-identity-checklist}.md`. Yeni: `assets/brand/`, `scripts/brand/`, `Sources/SRMApp/Resources/Loadvian*.svg`, bu rapor. M5-A Nihai Görsel Kimlik kabul kapısında durdum; görsel kabul Product Owner'a aittir.
