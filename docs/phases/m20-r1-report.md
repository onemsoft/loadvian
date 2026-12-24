# M20-R1: Denetim bulgularının giderilmesi — rapor

Tarih: 2026-12-24 · Dal: `claude/project-thread-wrh08v` (yerel, gönderilmedi) · Denetlenen aday: `4cab058` · Yeni aday: §12

Bu raporu geliştiren oturum yazdı; bağımsız değerlendirme değildir. Kabul ve üretim kararı Onur'undur.

## 1. Özet

F-1, F-2 ve F-3 için gereken kod, test ve belge değişiklikleri tamamlandı; bağımsız yeniden denetim bekliyor. Bütün paket araçları kapalı kaldı. Hiçbir gerçek önbellek silinmedi, simülatör çalıştırılmadı, kurulu Loadvian'a dokunulmadı.

| Bulgu | Sonuç |
|---|---|
| F-1 (Orta) | Silmeden önceki "kullanılmıyor" kararı artık yalnızca macOS SDK çağrılarıyla ve eksiksiz okumayla verilir |
| F-2 (Orta) | Onaylanan bir dosya bile kaldıysa sonuç "Silindi" olamaz |
| F-3 (Düşük) | Kanıt kaybının tam kapsamı rapora işlendi; yeni araç her çalıştırmayı ayrı ve değişmez klasörde tutar |

Diğerleri: F-6 metni düzeltildi. F-7'nin kaynağı bulundu (§11). F-4 ve F-5 kayıt altında açık (TD-4012, TD-4013).

## 2. F-1: Açık dosya doğrulaması

- Kesin kontrol, belgelenmemiş çekirdek çağrısını (flavor 22) kullanmaz. Derleme çıktısı ve paket önbellekleri aynı kontrolü paylaşır.
- Üç cevap vardır: kullanılıyor, kullanılmıyor (her süreç sonuna kadar okundu), bilinmiyor. Bilinmiyor, silmeyi reddeder (`open_files_unknown`).
- Süreç kapanırsa, numarası yeniden kullanılırsa veya okuma sırasında yeni süreç başlarsa liste yeniden okunur. 12 turda netleşmezse cevap "bilinmiyor"dur.
- Keşif ekranı hızlı çağrıyı kullanmayı sürdürebilir, ama yalnızca "kullanılıyor" demek için. Hiçbir silmeye izin vermez.
- **İncelemede bulunan ek eksik:** Eski kod, tek bir açık dosyayı okuyamadığında bunu sessizce geçiyordu. Bu Mac'te 57 örnek vardı, hepsi 6 macOS sistem programında. Artık yalnızca salt okunur sistem bölümündeki programlarda kabul edilir, başka her programda silme reddedilir. **Bu istisnayı denetçinin özellikle değerlendirmesini öneririm.**
- Denetimdeki risk kuramsaldı ve gerçek ortamda yeniden üretilmedi. Hatalar testlerde yapay çekirdek cevaplarıyla kuruldu.

## 3. F-2: Temizlik sonuçları

| Durum | Ekranda |
|---|---|
| Onaylanan her şey gitti | Silindi. Aracın bilerek tuttuğu dosyalar ayrıca gösterilir |
| Bir kısmı kaldı | Kısmen silindi, kalan dosya sayısı ve boyutuyla |
| Hiçbir şey gitmedi | Hiçbir şey silinmedi |
| Araç hata verdi | Başarısız, neden koduyla |
| Sonuç okunamadı | Sonuç doğrulanamadı |

- Karşılaştırma toplam boyutla değil dosya dosya yapılır. Tahmin, silinen ve boş alan değişimi ayrı değerlerdir.
- Uygulama, komut satırı, işlem kaydı, geçmiş ve Akıllı Optimizasyon aynı sonucu kullanır; Türkçe ve İngilizce.
- **pip:** Kurulu 21.2.4, pip 23.3 ile gelen `http-v2` biçimini tanımaz. Bu biçim varsa Loadvian artık baştan reddeder. Dosyaları kendisi silmez, pip yükseltilmedi. TD-4011 yalnızca sonuç metni düzeyinde giderildi; uyumluluk ve gerçek deneme açık.

## 4. F-3: Kanıt bütünlüğü

- Dört aracın önce/sonra dosyalarının **hepsi** ikinci çalıştırmayla ezilmişti; ilk rapor yalnızca birini söylüyordu. Düzeltme: `m20-real-world-validation.md`. Eksik kanıt yeniden üretilmedi, eski klasörlere dokunulmadı.
- Yeni araç `scripts/validation/cache_trial.py`: benzersiz kimlik, ayrı klasör, bir kez yazılan dosyalar, SHA-256 listesi, tek adımda tamamlama, yarım kalan çalıştırmanın görünmesi. 6 testi geçti; gerçek önbelleklerin salt okunur önizlemesinde de çalıştı.

## 5. Mimari kararlar

D-413 (F-1), D-414 (F-2), D-415 (F-3). D-411 yalnızca keşifle sınırlandı, D-412'nin metni düzeltildi. IPC sürümü (8), veri şeması (6) ve kayıtlı sonuç adları değişmedi; `removal.rest` isteğe bağlı yeni bir alandır.

## 6. Güvenlik kontrolleri

| Kontrol | Sonuç |
|---|---|
| Çekirdek hatası, eksik cevap, izin hatası, kapanan ve değişen süreç, dolu liste | Geçti (yapay çekirdek) |
| Açık ve belleğe eşlenmiş gerçek dosyanın bulunması | Geçti |
| Xcode derleme çıktısı temizliği, yapay veriyle | Geçti |
| Gerçek pip, npm, Composer ve SwiftPM, yapay önbellekle | Geçti |
| Yayın derlemesi: `--pilot-cache` (npm, Composer, SwiftPM) ve `--pilot-folder` | Hepsi reddedildi (`feature_disabled`, çıkış kodu 2) |
| Yayın derlemesi: geliştirme ortam değişkenleri | Kodda kapalı olduğu görüldü; ayrıca çalıştırılmadı |
| Paket araçlarının üretim yetkisi | Boş küme, hepsi kapalı |

## 7. Test sonuçları

Aday SHA §12, temiz çalışma ağacı, iki paralel çalışan, bellek baskısı normal.

| Kontrol | Toplam | Geçti | Başarısız | Atlandı |
|---|---|---|---|---|
| Tam test seti | 967 | 955 | 0 | 12 |
| Ölçüm betikleri | 74 | 74 | 0 | 0 |
| Gönderim koruması | 19 durum | 19 | 0 | 0 |
| Kanıt aracı | 6 | 6 | 0 | 0 |

**Atlanan 12 test geçmiş sayılmaz:** 7'si onaylı simülatör ister (`PhysicalOptimizationTests`), 5'i isteğe bağlı hız ölçümüdür. Eski 1.2.0-rc2 hizmetiyle uyumluluk testi bu kez çalıştı ve geçti. uv, Yarn ve pnpm bu Mac'te kurulu olmadığı için gerçek araçlarıyla denenmedi.

## 8. Performans

| Ölçüm (105.600 öğe, üçer tekrar) | `4cab058` | M20-R1 |
|---|---|---|
| Keşif | 0,72–0,76 sn | **1,28–1,34 sn** |
| Yalnızca silme öncesi doğrulama | 0,10–0,11 sn | **0,87–0,93 sn** |

Keşif yavaşladı, ama 2 saniyelik hedefin altında. Bu, güvenilmeyen kısayoldan vazgeçmenin bedelidir. Ayrıntı: `docs/benchmarks/m20-performance.md`.

## 9. Sağlayıcı hazırlık matrisi

| Sağlayıcı | Üretim yetkisi | Durum |
|---|---|---|
| Xcode derleme çıktısı | Açık (D-304) | Yeni doğrulama yapay veriyle geçti; gerçek klasörde tekrar edilmedi |
| Composer 2.11.3 | Kapalı | Kanıtlı deneme bekliyor (V-4007) |
| SwiftPM (Xcode 27.3) | Kapalı | Kanıtlı deneme bekliyor (V-4007) |
| npm 11.21.3 | Kapalı | Kanıtlı deneme bekliyor (V-4007); kilit yok (TD-4005) |
| pip 21.2.4 | Kapalı | Uyumluluk açık (TD-4011) |
| uv, Yarn 1 | Kapalı | Kurulu değil |

## 10. Gerçek doğrulama planı ve onay isteği

**Bu bölüm onay ister. Onaydan önce hiçbir şey silinmez.** Değerler salt okunur önizlemeden, 2026-12-24.

| | Composer | SwiftPM | npm |
|---|---|---|---|
| Konum | `~/Library/Caches/composer` | `~/Library/Caches/org.swift.swiftpm` | `~/.npm/_cacache` |
| Şu anki içerik | 0,34 MB, 6 dosya | 7,7 MB, 50 dosya | 6,7 MB, 265 dosya |
| Etkinlik | Engel yok | Engel yok (10 dakika hareketsizlikten sonra; öncesinde doğru biçimde reddedildi) | Engel yok |
| Kalması beklenen | Hiçbir dosya | 27 dosya, 0,5 MB (derleme notları, veritabanı yan dosyaları, paket koleksiyonu) | Hiçbir dosya |
| Dışarıda izlenen kayıt | 2.574 | 428 | 124.608, npm günlükleri içerikleriyle |

**Yöntem**

1. Önce hiçbir derleme, `npm` veya `composer` komutu çalışmamalı; SwiftPM için son 10 dakikada da. Bellek baskısı normal olmalı.
2. Tek komut üç aracı sırayla dener. Loadvian her önbelleği gösterir ve **terminalde kod yazmanızı ister**; kod yazılmazsa o araç silinmez.
3. Başarı koşulu: sonuç "Silindi", onaylanan dosyalardan kalan 0, yalnızca beklenen dosyalar duruyor, dışarıda değişiklik yok, `verify` ve `recover` temiz, kanıt klasörü tam. npm günlüğünün Loadvian'ın özel klasörüne yazıldığı da görülmeli.
4. İlk beklenmeyen sonuçta durur; sonraki araca geçmez.

**Kanıt:** `build/validation/runs/<kimlik>/`, sabitlenmiş ikili dosyalar `build/validation/candidate-735a406/`.

**Riskler**

- Silme geri alınamaz. Araçlar gerekince paketleri yeniden indirir; internet gerekir.
- npm önbelleğini kilitlemez. O sırada başlayan bir kurulum hata verebilir (TD-4005). Başka projenin npm komutu da dış kayıtları değiştirir ve deneme durur.
- Önbellekler şu an küçük. Deneme güvenliği ve doğru sonucu kanıtlar, büyük yer kazancını kanıtlamaz.

## 11. Açık sınırlar

- V-4007: üç aracın kanıtlı denemesi. TD-4011: pip uyumluluğu. TD-4005: npm kilidi.
- TD-4012: boş alan 60 saniyeye kadar fazla görünebilir. TD-4013: onay isteği iki kez gönderilebilir. TD-4015: kesintiden sonra kalan dosya sayısı bilinmez.
- Başka kullanıcıların süreçleri ve kontrolden sonra başlayan süreçler görülmez.
- **F-7 açıklandı (TD-4014):** Altı npm günlüğünün başlık satırları başka bir projenin sıradan komutlarını gösteriyor (`typecheck`, `vitest`, `vite`, `test`, `lint`). Loadvian'dan kaynaklanmadı.

## 12. Aday SHA

**`735a406c1951333048627e919ab30e499fd2daf4`** — kod, testler ve betikler. Bütün testler bu SHA üzerinde çalıştı. Bu rapor sonraki, yalnızca belge içeren kayıttadır.

## 13. Bağımsız yeniden denetim kapsamı

Fark: `221e1fc..735a406`. Denetim için: `docs/reviews/m20-r1-audit-brief.md`.

1. `OpenHandleScanner.swift`: "kullanılmıyor" cevabının bütün yolları, süreç turları ve sistem programı istisnası.
2. `PackageCaches.swift`: sonuç kararı ve araçların bilerek tuttuğu dosyaların listesi.
3. `BuildProductsRemover.swift`: yayımlanmış Xcode temizliğinde gerileme olmadığı.
4. `cache_trial.py` ve düzeltilmiş kanıt raporu.
5. Üretim yetkilerinin kapalı kaldığı.
