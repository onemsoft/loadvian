# M5-D Genel Yayın ve Global Lansman Hazırlık Raporu

Tarih: 2026-12-10. Durum: **KAPANDI (2026-12-10, D-131).** Loadvian v1.0.0 2026-12-10'da public olarak yayımlandı. Aşağıdaki metin yayın öncesi hazırlık kaydıdır; canlı doğrulama ve kapanış için bkz. [v1.0.0 kapanış raporu](v1.0.0-release-closure-report.md).

## 1. Özet

- Ürün deposu public açık kaynak dağıtımına hazır; secret ya da kimlik bilgisi bulunmadı.
- Kabul edilmiş DMG değişmedi: 10.428.677 bayt, SHA-256 `d8fbf6fac9505e00757a8d04b56541ad34d65a770b4cce3468fb5ccdc64cda31`. `shasum -c` OK, `stapler validate` OK, Gatekeeper `source=Notarized Developer ID`.
- Web sitesi `~/Sites/htdocs/onemsoft-labs/loadvian-web/` içinde (Astro 7.5, TypeScript strict, Tailwind 4, statik, EN/TR). Build 0 hata verdi ve indirme bağlantıları kapalı.
- Homebrew cask hazır: `brew style` ve `brew audit --cask --strict` temiz.
- PO kararları K1–K5 kapandı (D-129, D-130). **Öneri: GO**, son yayın yetkisi ve §8 kullanıcı doğrulaması ile.

## 2. Ön-yayın güvenlik incelemesi

Kapsam: HEAD'deki 440 izlenen dosya ve 27 commit'in tüm geçmişi.

| Alan | Bulgu | Önem |
|---|---|---|
| Secret ve kimlik bilgisi | HEAD'de ve geçmişte private key, sertifika, GitHub/AWS/Anthropic token'ı, Apple ID ya da parola yok. Notarization yalnızca keychain profil adıyla (`loadvian-notary`) anılıyor. | Yok |
| İmza bilgileri | Team ID `V8UM4MK8DB` dokümanlarda geçiyor; zaten imzalı binary'de herkese açık. `.p12` ya da sertifika izlenmiyor. | Bilgi |
| Git geçmişi | Silinmiş dosya yok, büyük blob'lar yalnızca marka görselleri (en büyüğü 2 MB). Tüm commit'lerin yazar adresi `info@onemsoft.com` (kurumsal adres, public olunca görünür). | Düşük |
| Özel proje referansları | Chessaro pilotu ve `~/Sites/htdocs/arovero/chessaro`, `~/Sites/htdocs/hayirmatik/...` yolları `docs/phases/phase-07-b-*`, `decision-log`, `open-questions`, `CLAUDE.md` ve `AGENTS.md` içinde geçiyor. Gizli bilgi değil, ancak başka projelerin adını ifşa ediyor. | Düşük, PO kararı |
| Kişisel dosya yolları | Kullanıcı ev dizininin mutlak yolu hiçbir yerde yok. Yalnızca `~/Sites/htdocs/...` biçiminde göreli yollar var (4 doküman). | Düşük |
| İç altyapı | IP, hostname ya da iç servis yok. | Yok |
| Ekran görüntüleri ve loglar | Host ölçümleri ve simülatör UDID'leri var (host'a özgü rastgele değerler). İsim, e-posta ya da proje adı yok. M5-B Integrations görüntüsü eski Cursor durumunu gösteriyor; sitede kullanılmadı. | Düşük |
| Benchmark çıktıları | `benchmarks/results/` ve `state/` git-ignored. Kayıtlı fixture'lar sanitize edilmiş, PROVENANCE yalnızca model bilgisini içeriyor. | Yok |
| Build çıktıları | `build/`, `.build/`, `tmp/` ve `private/` git-ignored; izlenen build çıktısı yok. | Yok |
| Üçüncü taraf lisanslar | Swift bağımlılığı yok. SimSlim (MIT) harici ve isteğe bağlı, pakete dahil değil. | Yok |
| Font lisansı | Sosyal, launch ve lockup PNG'lerindeki SF Pro raster metin **giderildi** (K4, D-130). Görseller Inter 4.1 (OFL-1.1, resmî sürüm, değiştirilmemiş, `OFL.txt` ile `assets/brand/fonts/inter/`) kullanılarak yeniden üretildi; görsel kimlik korundu. Uygulama ikonları, sembol ve uygulama kaynakları değişmedi. | Kapandı |
| Ürün içi metin | Kabul edilmiş build'in Hakkında sayfası "Codex ve Cursor henüz doğrulanmadı" diyor; Cursor artık "kısmen doğrulandı". Küçük bir tutarsızlık, DMG'ye dokunulmadı; v1.0.1 adayı. | Bilgi |

Geçmiş yeniden yazılmadı, hiçbir dosya silinmedi.

## 3. Public depo dokümantasyonu

| Dosya | İçerik |
|---|---|
| `README.md` | Yeniden yazıldı. Ürünün ne olduğu, çözdüğü problem, paralel ajan çekişmesi, koordinasyon modeli, yetkilendirme tablosu, kurulum, CLI ve MCP, istemci durumu (protokol ile gerçek istemci farkı), gerçek ekran görüntüleri, ölçülmüş yük ve bilinen sınırlamalar |
| `LICENSE` | MIT, `Copyright (c) 2026 Onur Ömer Kırıcı` (Q-041 kapandı, D-129); yayıncı Onemsoft Labs |
| `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md` | Kısa ve pratik. Güvenlik bildirimi GitHub private vulnerability reporting üzerinden |
| `CHANGELOG.md`, `ROADMAP.md` | 1.0.0 girdisi ("Unreleased", tarih yayında girilecek) ve public yol haritası |
| `.github/ISSUE_TEMPLATE/` (bug, feature, config), `.github/pull_request_template.md` | Güvenlik checklist'i dahil. GitHub Actions eklenmedi |
| `docs/installation.md`, `docs/benchmarks/README.md`, `docs/distribution.md` | Kurulum, doğrulama, kaldırma; benchmark özeti ve iddia edilmeyenler; release ve Homebrew planı |
| `docs/agent-integration.md` | Kurulu uygulamadaki CLI yolunu anlatacak şekilde güncellendi |
| `release/v1.0.0/` | `RELEASE_NOTES.md`, `Loadvian-1.0.0.dmg.sha256` (DMG ile doğrulandı) |
| `packaging/homebrew/Casks/loadvian.rb` | Tap için cask |
| `docs/decision-log.md` (D-128), `docs/release-plan.md`, `CLAUDE.md` | Durum güncellemeleri |

## 4. Web sitesi

Yol: `~/Sites/htdocs/onemsoft-labs/loadvian-web/`. Yeni klasör, `git init` yapıldı (commit yok).

- Sayfalar: Ana sayfa, Özellikler, İndir, Belgeler, Ölçümler, Yol haritası, Sürüm notları, Gizlilik ve Açık kaynak; her biri EN (`/`) ve TR (`/tr/`) olarak, ayrıca 404. Toplam 19 sayfa.
- Görsel dil Midnight Teal ve Layered Core. Gerçek ekran görüntüleri kullanıldı: EN sayfalarda İngilizce, TR sayfalarda Türkçe arayüz; WebP'ye dönüştürüldü (402 KB → 26–98 KB).
- Teknik: 0 istemci JavaScript'i, sistem font yığını (font indirme yok), `prefers-reduced-motion` desteği. Mobil menü `<details>` ile yapıldı.
- SEO: her sayfada canonical, hreflang (en, tr, x-default), Open Graph, Twitter ve JSON-LD (`SoftwareApplication`) var. hreflang alternatifli sitemap ve `robots.txt` üretiliyor.
- Netlify: `netlify.toml` içinde build komutu `npm run build`, publish dizini `dist`, Node 24, CSP/HSTS/nosniff/frame-deny/Referrer/Permissions başlıkları, `www` → apex yönlendirmesi ve `_astro` için uzun önbellek. Domain ve HTTPS adımları `loadvian-web/README.md` içinde.
- İndirme kapısı: `PUBLIC_RELEASE_AVAILABLE` `true` olmadıkça DMG bağlantısı üretilmiyor ve buton "yayın gününde açılacak" diyor.

**Doğrulama** (Chrome headless + playwright-core; scratchpad'e kuruldu, projeye eklenmedi):

| Kontrol | Sonuç |
|---|---|
| `astro check` + build | 0 hata, 0 uyarı, 0 ipucu; 19 sayfa |
| Dil | Her sayfada doğru `lang`. TR/EN geçişi aynı sayfanın karşılığına gidiyor |
| İç bağlantılar | 48 iç bağlantı ve çapa: kırık yok |
| GitHub doküman bağlantıları | Hedef dosyaların hepsi depoda mevcut (depo public olunca çalışacak) |
| Responsive | 1440, 390 ve 360 px'de yatay taşma yok (Özellikler sayfasındaki taşma düzeltildi) |
| Erişilebilirlik (temel) | Sayfa başına tek `h1`, tüm görsellerde `alt`, "İçeriğe geç" bağlantısı, odak halkası. Düşük kontrastlı `slate-500` metinleri `slate-400` yapıldı |
| SEO | 18 sayfanın hepsinde canonical ve 3 hreflang mevcut |
| Harici çalışma zamanı servisi | Yok. Tek `<script>` JSON-LD verisi |
| İndirme kapısı | Hiçbir sayfada `.dmg` bağlantısı yok; tüm butonlar `data-download="gated"` |

Ekran görüntüleri: `docs/phases/m5-d-screenshots/` (EN ana sayfa masaüstü, TR ana sayfa masaüstü ve mobil, Özellikler, İndir, TR Belgeler, mobil Ölçümler).

Lighthouse çalıştırılmadı.

## 5. Benchmark ve entegrasyon sunumu

- Yalnızca M5-C ölçümleri kullanıldı: hizmet 5,4 MiB · %0,87; pencere açıkken toplam ≈123 MiB; DMG 10.428.677 bayt.
- Donanım, koşullar, pencere süresi ve sınırlamalar her yerde belirtildi.
- RAM tasarrufu, build hızı, SSD ömrü, enerji ya da evrensellik iddiası yok. Ölçümler tekrarlanmadı.
- Entegrasyon durumu: Claude Code doğrulandı, Cursor kısmen doğrulandı, Codex henüz doğrulanmadı. Protokol desteği ile gerçek istemci doğrulaması arasındaki fark açıklandı. "Verified" rozeti yalnızca Claude Code'da.

## 6. Homebrew

- Cask `onemsoft/tap/loadvian`: `app`, `binary` (paket içindeki CLI), `depends_on arch: :arm64`, `depends_on macos: :tahoe`, `uninstall quit` ve `zap`.
- `brew style`: 0 sorun. `brew audit --cask --strict` geçici bir yerel tap'te 0 sorun verdi; tap ve trust kaydı ardından kaldırıldı.
- Çalıştırılmadı: `--online --new` audit ve gerçek kurulum, çünkü release URL'si henüz yok.
- Not: Homebrew 7 üçüncü taraf tap'ler için `brew trust` istiyor. Bu adım kurulum belgesine eklendi.
- Resmî `homebrew/cask` başvurusu yapılmadı.

## 7. Launch materyalleri

`private/m5-d/launch-materials.md` dosyası git-ignored ve yayımlanmadı. İçeriği:

- GitHub açıklaması ve topic'ler
- X (EN), LinkedIn (EN) ve Türkçe geliştirme hikâyesi
- Show HN, Reddit ve Product Hunt taslakları
- 30–45 sn'lik video storyboard'u

Hepsi doğrulanmış iddialarla sınırlı. Sahte referans ya da istatistik yok.

## 8. Kullanıcı doğrulaması (imzalı build, PO)

Ayrıntılar `docs/release-signing.md` §4'te. Bu adımlar sistem ayarlarını değiştirdiği için yalnızca siz yapın.

1. **Bildirim:** Ayarlar → Bildirimler → aç → "İzin iste" → izin verin. Durum "İzin verildi" olmalı. "Test bildirimi gönder" ile Bildirim Merkezi'nde Loadvian bildirimi görünmeli.
2. **Oturum açılışı:** Ayarlar → Başlangıç → "Oturum açılışında Loadvian'ı aç". Gerekirse Sistem Ayarları → Giriş Öğeleri'nden izin verin. Çıkış yapıp tekrar girin, menü çubuğu simgesi görünmeli. Ayarı kapatınca öğe kaybolmalı.
3. **Arka plan hizmeti:** Ayarlar → Başlangıç → "Loadvian açılınca hizmeti başlat". Uygulamayı kapatıp açın, "Hizmet bağlı" görünmeli. `pgrep -x loadviand | wc -l` komutu 1 yazmalı. Uygulamadan çıkınca `pgrep -x loadviand` boş dönmeli. `loadvian production status` `enabled: false` göstermeli.

### 8.1 Sonuç (2026-12-10, kabul edilmiş imzalı build, `/Applications/Loadvian.app`)

Uygulama kabul edilmiş DMG'den kopyalandı (SHA-256 eşleşti, Gatekeeper: Notarized Developer ID, `codesign --verify --deep --strict` geçti). PO doğrulamanın tamamlandığını bildirdi. Kayıt yalnızca gözlenen durumu içerir:

| Kontrol | PO bildirimi | Bağımsız gözlem | Durum |
|---|---|---|---|
| Bildirim izni ve test bildirimi | Tamamlandı | Sistem izin durumu komut satırından okunamadı | PO tarafından doğrulandı; bağımsız teyit yok |
| Oturum açılışında açma | Tamamlandı | Background Task Management kaydı `com.onemsoft.labs.loadvian`: `enabled, allowed` | Kayıt doğrulandı; çıkış/giriş döngüsü bağımsız gözlenmedi |
| Arka plan hizmeti başlatma/durdurma | Tamamlandı | `startServiceOnLaunch = 1`, `stopLaunchedDaemonOnQuit = 1`; ilk gözlemde `loadviand` çalışmıyordu, 19:13 UTC'de uygulamanın alt süreci olarak çalışıyordu | PO tarafından doğrulandı. Sonradan Homebrew doğrulamasında bağımsız gözlendi: uygulama `quit` ile kapanınca `loadviand` durdu; uygulama yeniden açılınca `loadviand run` uygulamanın alt süreci olarak başladı |

Yayını engelleyen bir sorun bulunmadı. `loadvian production status`: "not activated", 0 yönetilen cihaz, 0 onay (yayın sonrası okundu). Production activation kapalı kaldı.

## 9. Yayın sırası (PO onayıyla, adım adım)

Kararlar (hepsi kapandı): K1 `Copyright (c) 2026 Onur Ömer Kırıcı` (D-129) · K2 `onemsoft/loadvian` · K3 mevcut geçmiş korunur, yeniden yazılmaz (son secret/gizlilik taraması temiz) · K4 Inter (OFL) ile yeniden üretim yapıldı · K5 iletişim `info@onemsoft.com` (D-130). Atıf: ürün Loadvian, yayıncı Onemsoft Labs, telif Onur Ömer Kırıcı, "Created by Onur Ömer Kırıcı" yalnızca README ve sitenin Açık kaynak sayfasında; site footer'ı `© 2026 Onemsoft Labs`.

Sıra:

1. ✓ Yerel commit'ler yapıldı (ürün deposu ve `loadvian-web`; hash'ler PO thread'inde).
2. GitHub: `onemsoft/simulator-resource-manager` → `onemsoft/loadvian` olarak yeniden adlandırılır (Settings). Ardından yerelde `git remote set-url origin https://github.com/onemsoft/loadvian.git`.
3. Depo private iken `git push -u origin main` (12 commit). Ardından private vulnerability reporting açılır, About/topic'ler ve social preview girilir.
4. Görünürlük **Public** yapılır.
5. Tag ve release: `git tag -a v1.0.0 -m "Loadvian 1.0.0"`, `git push origin v1.0.0`, ardından `gh release create v1.0.0 build/release/Loadvian-1.0.0.dmg release/v1.0.0/Loadvian-1.0.0.dmg.sha256 --title "Loadvian 1.0.0" --notes-file release/v1.0.0/RELEASE_NOTES.md --verify-tag`. CHANGELOG tarihi önceden girilir. DMG yeniden üretilmez.
6. Doğrulama: release'ten indirilen DMG `shasum -c` ile OK vermeli.
7. Tap: public `onemsoft/homebrew-tap` deposu açılır ve `Casks/loadvian.rb` push edilir. Ardından `brew trust onemsoft/tap`, `brew audit --cask --online --new onemsoft/tap/loadvian`, `brew install --cask onemsoft/tap/loadvian`, `loadvian version` çalıştırılır ve test sonunda `brew uninstall --cask loadvian` yapılır.
8. Site: `onemsoft/loadvian-web` deposu oluşturulur ve push edilir. Netlify'da import edilir, `*.netlify.app` önizlemesi kontrol edilir. Ardından `PUBLIC_RELEASE_AVAILABLE=true` yapılıp yeniden deploy edilir; bu yalnızca adım 5'ten sonra.
9. Domain: Netlify'a `loadvian.com` ve `www` eklenir, DNS kayıtları (Netlify DNS ya da A/CNAME) girilir, Let's Encrypt doğrulanır ve Force HTTPS açılır.
10. Canlı kontroller: ana sayfa, TR geçişi, indirme bağlantısı, checksum ve sitemap. Sitemap Search Console'a gönderilir.
11. Sosyal paylaşımlar: GitHub → Show HN → X / LinkedIn → Reddit → Product Hunt (ayrı gün önerilir).

## 10. Git durumu

- **simulator-resource-manager:** `main`; M5-D değişiklikleri tek yerel commit'te. origin/main'in 12 commit önünde; push yok. `private/m5-d/` (launch taslakları) git-ignored, commit'e dahil değil.
- **loadvian-web:** `main`, tek yerel ilk commit, remote yok. `node_modules/`, `dist/`, `.astro/` ignored.
- DMG ve `build/` değişmedi (SHA-256 `d8fbf6fa…cda31`).

## 11. GO / NO-GO önerisi

**GO** (son yayın yetkisine bağlı). Teknik engel yok: artifact kabul edilmiş ve doğrulanmış, son secret/gizlilik taraması temiz, font lisans riski giderildi, telif ve iletişim kararları uygulandı, site ve dağıtım hazır.

Kalan ön koşullar:

1. PO kullanıcı doğrulaması (§8): bildirim, oturum açılışı ve arka plan hizmeti. Kritik bir hata çıkarsa NO-GO ve v1.0.1.
2. Son yayın yetkisi; ardından §9 adımları 2–11 sırayla.
3. CHANGELOG ve sitedeki 1.0.0 tarihinin yayın günü girilmesi (küçük doküman değişikliği, tag'den önce).
4. Yayın sonrası: `brew audit --online --new`, gerçek `brew install` testi, canlı site ve checksum doğrulaması.
