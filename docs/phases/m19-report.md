# M19 — Hepsi bir arada geliştirici optimizasyonu

Tarih: 2026-12-24 · Başlangıç: v1.4.0 kaynağı `e975e70` · Kararlar: D-401 – D-405 · Plan: `docs/m19-all-in-one-plan.md`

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
| npm 11.21.3, Composer 2.11.3, pip 21.2.4 | Onaylı, aracın kendi komutuyla; kapı kapalı | Gerçek araç, yapay klasör, onay ve kayıt dahil bütün akış |
| SwiftPM (Xcode 27.3), uv 0.14.0, Yarn 1.22.22 | Aynı; kapı kapalı | Gerçek araç, yapay klasör, yalnızca temizleyici; onay ve hizmet adımıyla birlikte denenmedi |
| Homebrew, pnpm | Ölçüm ve kopyalanan komut | Homebrew eski sürümleri de siler; pnpm önizleme vermez |
| Yarn 2+ | Korunan | Temizlik test projesini bozdu |
| Claude Code, Codex, Cursor / Grok Build | Salt okunur, korunan | Değişmedi |

## Keşif kategorileri

| Kategori | Durum |
|---|---|
| Bağımlılık klasörleri (`node_modules`, `vendor`, `.venv` …) | Bulunur ve sınıflanır; silinmez |
| Kullanılmayan projeler | En az iki tarih aynı şeyi söylüyorsa gösterilir |
| Büyük ve uzun süredir kullanılmayan dosyalar | 250 MB'tan itibaren; "kendiniz inceleyin" veya "korunan" |
| Eski kurulum paketleri ve arşivler | Gösterilir; Xcode arşivi sembol içerdiği için uyarılır |
| Aynı içerikli dosyalar | İsteğe bağlı; boyut, baş ve son bölüm, ardından SHA-256. Paylaşılan depolama kazanç sayılmaz |
| Projesi olmayan derleme verisi | Gösterilir; bağlı olmayan disk ayrılır |
| Büyüme | Tarama toplamları, en fazla 60 kayıt |

## Doğrulama

| Kontrol | Sonuç |
|---|---|
| Tam test | 932 test, 0 hata (kodun son hali; 2 dk 2 sn) |
| Paket önbelleği, gerçek araçlarla | 13 test, 0 hata; yalnızca yapay klasörler |
| Keşif hızı | 106.200 öğe: ilk çalıştırma 0,83 sn, sonraki ikisi 0,33 ve 0,34 sn; bellek tepe değeri yaklaşık 3,3 MB. Release derlemesi, yapay klasör, küçük dosyalar; gerçek projede farklı olabilir |
| Ekranlar | `m19-screenshots/`, örnek veriyle |

Yapılmadı: gerçek bir klasörde keşif, gerçek bir uygulamadan çıkış, gerçek bir önbelleğin temizliği, uygulamanın kendi performans ölçümü, elle erişilebilirlik kontrolü, içerik karşılaştırmasının hız ölçümü.

## Sınırlar

- Araç ayarıyla başka yere taşınan önbellek görülmez (S-4003).
- Bir kurulum temizlikle aynı anda başlarsa başarısız olabilir ve tekrarlanması gerekir.
- Uygulama belleği alt sınırdır; macOS'in başlattığı yardımcılar eksiktir. Sistemdeki bellek farkına diğer programlar da etki eder.
- Var olan bir koruma testi bilinçli genişletildi: `AICleanupReviewTests` izin listesine `clean_package_cache` eklendi. Yapay zekâ verileri için hiçbir işlem eklenmedi.

## M19 dışında kalanlar (D-405)

- Bağımlılık klasörlerini silme (S-4001): kendi işlemini, kesinti ve değiştirme kanıtlarını ister.
- Boştaki simülatörü kapatma (S-3110): `simctl shutdown` bir cihazı hedefler, onaylanan çalışmasını değil.
- Claude Code klasörlerini temizleme (S-4002): başlanmadı.

## Değerlendirme

Yayına hazır değil. Önce bağımsız denetim, kapı kararı (Q-402) ve V-4002, V-4003 gerekir. "Hepsi bir arada" iddiası **henüz karşılanmıyor**: görünürlük geniş, ama yayımlanabilecek temizlik hâlâ yalnızca Xcode derleme çıktısı.
