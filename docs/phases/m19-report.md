# M19 — Hepsi bir arada geliştirici optimizasyonu

Tarih: 2026-12-24 · Başlangıç: v1.4.0 kaynağı `e975e70` · Kararlar: D-401 – D-409 · Plan: `docs/m19-all-in-one-plan.md`

**CONDITIONAL TECHNICAL ACCEPTANCE — DEVELOPMENT COMPLETE. Production Acceptance: NO-GO.**

Kabul edilen kaynak: `f3304691bf63c69515bdf7fae0af0b21d67328d4` (ürün sahibi, 2026-12-24, D-409; geliştirme sürümü olarak). Yayımlanmadı. Bu belgeyi tamamlayan kapanış commit'i yalnızca belge içerir.

Paket önbelleği temizleme kapısı bütün araçlar için kapalı. Silinen tek gerçek klasör, ürün sahibinin terminalde onayladığı npm önbelleğidir; bu sırada npm bir eski günlük dosyasını da sildi (aşağıda). Simülatör kullanılmadı, kurulu uygulamaya dokunulmadı.

## Önce ve sonra

| Alan | v1.4.0 | M19 |
|---|---|---|
| 1. Geliştirici araçları | Xcode derleme çıktısı silinebilir; diğer araçlar için komut kopyalanır | 8 aracın önbelleği ölçülür. 6'sı Loadvian'dan, aracın kendi komutuyla boşaltılabilir (kapı kapalı) |
| 2. Yapay zekâ araçları | Ölçüm ve sınıflama, hepsi korumalı | Temizlik değişmedi: Claude Code klasörleri ertelendi (S-4002). Bu uygulamalara çıkış isteği gönderilmez |
| 3. Bellek ve işlemler | Öneri | Açık uygulamaların belleği; uygun olanlardan onayla olağan çıkış, önce ve sonra ölçüm |
| 4. Simülatörler | "Boşta görünüyor" önerisi, servis optimizasyonu | Değişmedi. Kapatma ertelendi (S-3110) |
| 5. Akıllı Optimizasyon | Derleme çıktısı | Aynı motor paket önbelleklerini de tanır; kapı kapalıyken "Loadvian temizlemez" altında kalır |
| 6. Ürün deneyimi | — | Paket önbellekleri, büyüme, klasör keşfi, açık uygulamalar; Türkçe ve İngilizce |
| Ek: depolama keşfi | Yok | Kullanıcının eklediği klasörlerde salt okunur keşif |

## Sağlayıcı matrisi

| Araç | Düzey | Kanıt |
|---|---|---|
| Xcode derleme çıktısı | Doğrulanmış temizlik | v1.4.0 |
| SwiftPM (Xcode 27.3), npm 11.21.3, Yarn 1.22.22, Composer 2.11.3, pip 21.2.4, uv 0.14.0 | Onaylı, aracın kendi komutuyla; kapı kapalı | Gerçek araç, yapay klasör; onay, hizmet ve kayıt dahil bütün akış. Gerçek ev klasörüne erişen aracı durduran bir korumalı alanda |
| Homebrew, pnpm | Ölçüm ve kopyalanan komut | Homebrew eski sürümleri de siler; pnpm önizleme vermez |
| Yarn 2+ | Korunan | Temizlik test projesini bozdu |
| Claude Code, Codex, Cursor / Grok Build | Salt okunur, korunan | Değişmedi |

## Keşif kategorileri

| Kategori | Durum |
|---|---|
| Bağımlılık klasörleri (`node_modules`, `vendor`, `.venv` …) | Bulunur ve sınıflanır; silinmez |
| Kullanılmayan projeler | "Kullanım izi yok" olarak gösterilir: kaynak ve Git tarihleri eski, bağımlılıklar 30 gündür okunmamış, içinde çalışan program yok |
| Büyük ve uzun süredir kullanılmayan dosyalar | 250 MB'tan itibaren; "kendiniz inceleyin" veya "korunan" |
| Eski kurulum paketleri ve arşivler | Gösterilir; Xcode arşivi sembol içerdiği için uyarılır |
| Aynı içerikli dosyalar | İsteğe bağlı; boyut, baş ve son bölüm, ardından SHA-256. Paylaşılan depolama kazanç sayılmaz |
| Projesi olmayan derleme verisi | Gösterilir; bağlı olmayan disk ayrılır |
| Büyüme | Tarama toplamları, en fazla 60 kayıt |

## Doğrulama

| Kontrol | Sonuç |
|---|---|
| Tam test, **`3d23b46`** kodu | 944 test, 0 hata, V-4002'den sonraki düzeltmeyle. uv ve Yarn bu çalıştırmada yoktu, çünkü indirilen dosyaları silinmişti; ikisi `1c2ee21` üzerinde bağımsız doğrulandı ve kodları değişmedi |
| Hedefli test, **`f330469`** kodu (O-5, O-6) | 70 test, 0 hata, altı gerçek araçla (uv ve Yarn'ın resmi paketleri sağlama toplamıyla doğrulandı, sonra silindi) |
| Bağımsız test | `1c2ee21`: 92 test ve altı gerçek araçla 20 test, 0 hata |
| Keşif hızı | Aşağıda, "Keşif hızı" |
| Ekranlar | `m19-screenshots/`, örnek veriyle |

**944 ve 70 test farklı sürümlerde çalıştırıldı.** Kabul edilen `f330469` üzerinde tam test çalıştırılmadı. İki sürüm arasındaki kod farkı: iki uyarı metni ve testin kendisi.

Yapılmadı: uygulamanın kendi performans ölçümü, elle erişilebilirlik kontrolü, içerik karşılaştırmasının hız ölçümü, npm dışındaki gerçek önbelleklerin temizliği.

## Sınırlar

- macOS her okumayı kaydetmez. "Kullanım izi yok", kullanılmadığının kanıtı değildir.
- Paket önbelleği boyutu üst sınırdır; projelerle paylaşılan dosyalar yer açmaz.
- Araç ayarıyla başka yere taşınan önbellek görülmez (S-4003).
- npm'in önbellek kilidi yok. Son kontrolden sonra başlayan bir kurulum başarısız olabilir ve tekrarlanması gerekir (TOCTOU; `docs/security-model.md`, TD-4005).
- Uygulama belleği alt sınırdır; macOS'in başlattığı yardımcılar eksiktir. Sistemdeki bellek farkına diğer programlar da etki eder.
- Var olan bir koruma testi bilinçli genişletildi: `AICleanupReviewTests` izin listesine `clean_package_cache` eklendi. Yapay zekâ verileri için hiçbir işlem eklenmedi.

## M19 dışında kalanlar (D-405)

- Bağımlılık klasörlerini silme (S-4001): kendi işlemini, kesinti ve değiştirme kanıtlarını ister.
- Boştaki simülatörü kapatma (S-3110): `simctl shutdown` bir cihazı hedefler, onaylanan çalışmasını değil.
- Claude Code klasörlerini temizleme (S-4002): başlanmadı.

## Bağımsız denetim

`c312ba6`: **koşullu olumlu** (Fable 5.2, ayrı oturum; [rapor](https://claude.ai/artifact/CYGQMMZaDS5qNEEa5yhcH8)). Yüksek önemde bulgu yok; kapı kapalı kaldığı sürece geliştirme kaynağı olarak kabul edilebilir.

| Bulgu | Durum |
|---|---|
| O-1 Paylaşılan dosyalar kazanç sayılıyordu | Düzeltildi: yalnızca klasörün kendine ait alanı sayılır |
| O-2 Çökmeden sonra araç hâlâ çalışıyor olabilir | Düzeltildi: aracın çalıştığı özel klasör başlamadan kaydedilir; orada süreç varken işlem kapanmaz |
| O-3 SwiftPM gerçek ev klasörünü okuyabiliyordu | Doğrulandı ve düzeltildi; korumalı alan testi eklendi |
| O-4 Kullanılmama kararı zayıf işaretlere dayanıyordu | Düzeltildi: okuma, açık dosya ve çalışan program da sayılır; metinler "kullanım izi yok" diyor |
| D-1 Birim kimliği, D-2 uygulama listesi, D-3 pip seçimi | Düzeltildi; D-3'ün kalanı TD-4002 |
| D-4 Araç dosyası izinleri, D-5 uzantı listesi | Kısmen; kalanı TD-4001, TD-4004 |
| D-6 v1.4.0 yayın belgeleri dalda yok | Düzeltildi: belgeler ürün sahibinin talimatıyla birleştirildi (TD-4003) |
| D-7 Sınıf adı | O-1 ve O-4 ile karşılandı |

Fark denetimi `cec296a`: **koşullu olumlu**, yalnızca okuma ile; testler bağımsız çalıştırılmadı. Kalan tek madde (O-2: özel klasör belirsiz durumda siliniyordu) düzeltildi ve test edildi; ilgili 30 test geçti, tam test yinelenmedi.

Deneme yolu (`--pilot-cache`, D-407), `cec296a..e156570`: bulgu yok, koşullu olumlu sürüyor.

Son denetim `3d23b46`: **koşullu olumlu**, yüksek önemde bulgu yok (Fable 5.2, ayrı oturum). M19, kapı kapalıyken kabul edilebilir; denetçi kapının bu sürümde açılmasını henüz önermiyor. Denetçi altı aracın gerçek komutunu yapay bir ev klasöründe çalıştırdı: D-408 olmadan npm günlük kaybı yeniden oluştu, D-408 ile hiçbir araç önbellek dışında bir şey değiştirmedi. Her araçtan tek sürüm ve küçük yapay önbellek denendi. V-4003 ve V-4004 bağımsız doğrulanmadı.

| Bulgu | Durum |
|---|---|
| O-5 (orta, kapı şartı) Gerçek araç testi klasörün dışını karşılaştırmıyordu | **Kapandı** (`f330469`): altı araç için ev klasöründeki diğer her şey (ad, tür, boyut, tarih, dosya kimliği) önce ve sonra karşılaştırılır. D-408 geçici olarak geri alınınca test hata verdi. Kurulu bir araç artık sessizce atlanamaz |
| O-6 (orta, npm için kapı şartı) Süren kurulum uyarısı yoktu | **Kapandı** (`f330469`): komut satırı önizlemesi, terminal onayı ve uygulamanın onay ekranı uyarır (Türkçe, İngilizce). Uygulamadaki uyarı ekranda görülmedi |
| D-8 (düşük) D-408 gerçek önbellekte yinelenmedi | Açık (V-4005) |
| D-9 (düşük) Keşif yavaşlamasının bir kısmı açıklanmadı | Açık (TD-4006) |

Fark denetimi `3d23b46..f330469`: O-5 ve O-6 kapandı, **koşullu olumlu** sonuç `f330469` için geçerli. Denetçi paket önbelleği ve yerelleştirme testlerini altı gerçek araçla geçirdi; bu çalıştırma yanlışlıkla bellek baskısı "uyarı" iken başlatıldı. D-408'i geri alma denemesini yinelemedi ve uygulamadaki uyarıyı ekranda görmedi.

**Denetimin sınırı:** bütün M19 denetimleri Claude Fable 5.2 ile, geliştirmeden ayrı oturumlarda yapıldı. Geliştirme de Claude ile yapıldı; başka bir sağlayıcının modeliyle (örneğin Codex) bağımsız denetim **yapılmadı**.

## Gerçek önbelleklerin ölçümü (2026-12-24)

Ürün sahibinin onayıyla, normal bellek baskısında; yalnızca ad, boyut ve tarih okundu. Diskteki boyutlar üst sınırdır.

| Önbellek | Dosya | Diskte | Loadvian |
|---|---|---|---|
| Homebrew | 3.469 | 1,57 GB | Yalnızca ölçer (D-402) |
| npm 11.21.3, `~/.npm/_cacache` | 6.398 | 1,26 GB | V-4002 ile temizlendi |
| Composer | 963 | 344 MB | Temizleyebilir, kapı kapalı |
| SwiftPM | 493 | 59,9 MB | Temizleyebilir, kapı kapalı |
| pip | 34 | 17,6 MB | Temizleyebilir, kapı kapalı |
| pnpm, Yarn, uv | – | klasör yok | – |

## İlk gerçek önbellek temizliği (V-4002, 2026-12-24)

Hedef `~/.npm/_cacache`. Önizleme önceden kontrol edildi; onay kodunu ürün sahibi kendi terminalinde yazdı. Kaynak `1c2ee21`, yalıtılmış hizmet, kapı kapalı.

| Kontrol | Sonuç |
|---|---|
| Komut | npm 11.21.3, `npm cache clean --force --cache ~/.npm` |
| Silinen | 13.159 öğe (6.398 dosya, 6.761 klasör), 0 hata; önizlemeyle aynı |
| Boyut | 1.263.153.152 bayt (1,26 GB) diskte |
| Boş alan, hemen önce ve sonra | 98.045.067.264 → 99.307.958.272 bayt: **+1.262.891.008** (1,26 GB) |
| Süre | 5 saniye (14:31:51 – 14:31:56) |
| Kayıt | `cleanup verify`: disk kayıtla uyumlu; `cleanup recover`: açık işlem yok |
| `_npx` (124.129 öğe) ve `~/.npm` içindeki diğer klasörler | Aynı (ad, boyut, tarih, dosya kimliği) |
| Projeler: `package.json`, lock dosyaları, `node_modules` klasörleri | `~/Sites` altında 217 kaydın hepsi aynı; `node_modules` için klasörün kendisi ve öğe sayısı karşılaştırıldı, içi değil |
| **`_logs`** | **Aynı kalmadı.** npm bu klasöre kendi günlüğünü yazdı ve en eski bir günlük dosyasını sildi |
| Yeniden oluşma | Yapay projede `express` ve `lodash`: 66 paket kuruldu, önbellek yeniden oluştu; `node_modules` silinip ağ olmadan yeniden kuruldu; `npm cache verify` 132 öğeyi doğruladı |

**Günlük bulgusu:** npm her komutta en yeni 10 günlüğü tutar, eskileri siler. Loadvian npm'e ayrı günlük klasörü vermediği için bu, korunması istenen `_logs` içinde oldu. Silinen dosya geri getirilemez. Düzeltildi (D-408): npm artık günlüğünü Loadvian'ın geçici klasörüne yazar. Yeni test hatayı gerçek npm ile önce gösterdi, düzeltmeden sonra geçti. Düzeltme gerçek önbellekte yeniden çalıştırılmadı.

## Ekrandan elle doğrulama (V-4003, 2026-12-24)

Geliştirme derlemesi, kendi ayarları ve yalıtılmış hizmetle. Geliştiren oturum yaptı; bağımsız doğrulanmadı.

| Kontrol | Sonuç |
|---|---|
| Kaydedilmemiş belgesi olan uygulamadan çıkış (bu deneme için açılan Grapher) | Uygulama kaydetmeyi sordu, zorlanmadı; Loadvian "hâlâ açık" dedi |
| Belgesi olmayan uygulamadan çıkış | Kapandı; bellek önce ve sonra ayrı gösterildi, kazanç diye sunulmadı |
| Keşif, bellek baskısı "uyarı" | Başlatılmadı, nedeni gösterildi |
| Keşif, normal baskı, Loadvian'ın kendi deposu | `.build` 1,82 GB, `du` ile aynı; proje kullanımda olduğu için "korunan" |

## Keşif hızı

106.240 yapay öğe, yayın derlemesi, üçer çalıştırma (V-4004; bağımsız doğrulanmadı):

| Durum | Süre |
|---|---|
| `c312ba6` | 0,33 – 0,83 sn |
| Şimdi, bütün projeler kullanımda (süreç kontrolü gerekmez) | 1,08 – 1,68 sn |
| Şimdi, bütün projeler kullanılmıyor görünüyor | 3,08 – 3,65 sn; daha önceki bir ölçümde 1,51 – 2,23 sn |

Gerilemenin nedeni denetimin istediği iki güvenlik kontrolü:

- **Açık dosya ve çalışan program kontrolü (O-4):** tarama başına bir kez bütün süreçlere bakılır. Aynı oturumdaki farka göre yaklaşık 1,5 – 2 sn; klasörün büyüklüğüne değil, çalışan süreç sayısına bağlıdır. En büyük pay budur.
- **Dosyanın kendine ait alanı (O-1):** dosya başına bir ek sistem çağrısı. Ayrı ölçümde bu kadar öğe için yaklaşık 0,3 sn.

Kalan fark bu iki ölçümle açıklanmıyor; sistem yükü ve dosya önbelleği olabilir, kanıtlanmadı. Ölçümler farklı yük altında yapıldı. Kontroller kaldırılmadı, optimizasyon yapılmadı.

## Değerlendirme

**Geliştirme tamamlandı ve koşullu kabul edildi; üretim için NO-GO.** Hiçbir araç için genel temizlik yetkisi açılmadı (Q-402). Denetçi son görüşünde uv, pip, Composer, Yarn 1 ve SwiftPM'i önerebileceğini, npm için önce gerçek önbellekte bir yineleme gerektiğini yazdı; ürün sahibi yetkiyi bütün araçlar için kapalı tuttu. "Hepsi bir arada" iddiası **henüz karşılanmıyor**: görünürlük geniş, ama yayımlanabilecek temizlik hâlâ yalnızca Xcode derleme çıktısı.

## Açık kalanlar

| Kayıt | Konu |
|---|---|
| V-4005 | D-408 (npm günlük düzeltmesi) gerçek önbellekte yeniden doğrulanacak |
| V-4006 | SwiftPM, Yarn 1, Composer, pip ve uv gerçek kullanıcı önbelleğinde hiç çalıştırılmadı |
| V-4003, V-4004 | Geliştiren oturum tamamladı, bağımsız doğrulanmadı |
| TD-4005 | npm'in eş zamanlı kurulum riski (TOCTOU); uyarı var, kilit yok |
| TD-4006 | Keşif yavaşladı; nedeninin bir kısmı açıklanmadı |
| TD-4007 | Uygulamanın kendi işlemci ve bellek kullanımı M19 ile ölçülmedi |
| TD-4008 | M19 ekranlarının elle erişilebilirlik kontrolü yapılmadı |
| TD-4001, TD-4002, TD-4004 | Denetimin düşük önemli kalanları |
