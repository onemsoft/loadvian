# M19 — Hepsi bir arada geliştirici optimizasyonu

Tarih: 2026-12-24 · Başlangıç: v1.4.0 kaynağı `e975e70` · Kararlar: D-401 – D-407 · Plan: `docs/m19-all-in-one-plan.md`

Durum: **uygulandı, kabul edilmedi, yayımlanmadı.** Paket önbelleği temizleme kapısı kapalı. Hiçbir gerçek kullanıcı dosyası silinmedi, simülatör kullanılmadı, kurulu uygulamaya dokunulmadı.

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
| Tam test | 941 test, 0 hata, denetim düzeltmelerinden sonra; altı gerçek paket aracı dahil, yalnızca yapay klasörler. İlk çalıştırmada `CleanupCommandTests` hata verdi: bu testler Mac'in o anki bellek baskısını okuyordu ("uyarı"). Test artık kendi değerini veriyor; ürün davranışı değişmedi |
| Keşif hızı | Düzeltmelerden sonra, normal bellek baskısında (V-4004): 106.240 yapay öğe 2,23 / 1,51 / 1,53 sn, en çok 3,6 MB bellek. `c312ba6` ile 0,33 – 0,83 sn idi; paylaşılan alan ve süreç kontrolü süreyi uzattı |
| Ekranlar | `m19-screenshots/`, örnek veriyle |

Yapılmadı: gerçek bir klasörde keşif, gerçek bir uygulamadan çıkış, gerçek bir önbelleğin temizliği, uygulamanın kendi performans ölçümü, elle erişilebilirlik kontrolü, içerik karşılaştırmasının hız ölçümü.

## Sınırlar

- macOS her okumayı kaydetmez. "Kullanım izi yok", kullanılmadığının kanıtı değildir.
- Paket önbelleği boyutu üst sınırdır; projelerle paylaşılan dosyalar yer açmaz.
- Araç ayarıyla başka yere taşınan önbellek görülmez (S-4003).
- Bir kurulum temizlikle aynı anda başlarsa başarısız olabilir ve tekrarlanması gerekir.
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

Sonradan eklendi: tek bir gerçek önbellek için deneme yolu (`--pilot-cache`, D-407). Yalnızca geliştirme derlemesinde vardır, yapay klasörlerde test edildi, gerçek önbellekte çalıştırılmadı ve henüz denetlenmedi.

## Gerçek önbelleklerin ölçümü (2026-12-24)

Ürün sahibinin onayıyla, normal bellek baskısında; yalnızca ad, boyut ve tarih okundu, hiçbir şey silinmedi. Diskteki boyutlar üst sınırdır.

| Önbellek | Dosya | Diskte | Loadvian |
|---|---|---|---|
| Homebrew | 3.469 | 1,57 GB | Yalnızca ölçer (D-402) |
| npm 11.21.3, `~/.npm/_cacache` | 6.398 | 1,26 GB | Temizleyebilir, kapı kapalı; V-4002 için önerilen |
| Composer | 963 | 344 MB | Temizleyebilir, kapı kapalı |
| SwiftPM | 493 | 59,9 MB | Temizleyebilir, kapı kapalı |
| pip | 34 | 17,6 MB | Temizleyebilir, kapı kapalı |
| pnpm, Yarn, uv | – | klasör yok | – |

V-4003: uygulama kapatma kodu iki test uygulamasında denendi: biri kapandı, kapanmayı reddeden açık kaldı. Ekrandan elle deneme ve gerçek klasörde keşif açık. Deneme yolu gerçek npm ile yapay klasörde geçti; hedefli 86 test, 0 hata (`2a5a671`).

## Değerlendirme

Yayına hazır değil. Önce düzeltmelerin fark denetimi, kapı kararı (Q-402), V-4002 ve V-4003 gerekir. "Hepsi bir arada" iddiası **henüz karşılanmıyor**: görünürlük geniş, ama yayımlanabilecek temizlik hâlâ yalnızca Xcode derleme çıktısı.
