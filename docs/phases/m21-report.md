# M21 — Depolama kurtarma ve kaynak zekâsı

Tarih: 2026-12-25 · Dal: `claude/project-thread-94axk2` (yerel, gönderilmedi) · Kararlar: D-423 – D-432 · Hedef sürüm: 1.6.0

Bu raporu geliştiren oturum yazdı. **M21 bağımsız incelenmedi ve kabul edilmedi.** Kabul, bağımsız incelemeden sonra ürün sahibinindir.

## 1. Kaynak

| | Commit |
|---|---|
| Başlangıç | `d5216aefe6eec44833f3b0ddc564cf1218c3570c` |
| Aday | `6c3c68774520b81f65ede1cda20fae36cdc7ce5b` |

Tam test `76dc583797d2d19d7f5b94f7aa0961bf2bc56df5` üzerinde koştu. Aday ondan yalnızca bir ölçüm betiğindeki tek karakterle ayrılır; `Sources` ve `Tests` aynıdır. Adaydan sonraki commit'ler yalnızca belgedir.

## 2. İş paketleri

| Paket | Durum | Açık kalan |
|---|---|---|
| A Arayüz ve performans | Tamam | Pencereyi panelden ve menüden elle açma, VoiceOver (V-4012); uzun kullanım (V-4011) |
| B Depolama haritası | Tamam | Yalnızca root'un okuyabildiği yerler "ölçülmedi" kalır. Git worktree'leri ve işaretli kopyalar haritada değil, `loadvian artifacts` komutunda |
| C Kurtarma planı | Tamam | – |
| D Tarayıcı ve yapay zekâ | Tamam, koruma daraltılmadı | – |
| E1 iOS 27.2 | **Hazır, doğrulanmadı** | İki geçici simülatör için onay (V-2505) |
| E2 Tek simülatör sıfırlama | Yazıldı, **kapalı** | Fiziksel deneme (V-4008) |
| E3 Runtime kaldırma | Yazıldı, **kapalı** | Fiziksel deneme (V-4009), ayrı onay |
| F Proje içi derleme çıktısı | Yazıldı, **kapalı** | Gerçek proje denemesi (V-4010), onay ekranı ve yarım kalanı bitirme (TD-4021) |
| G Kapanış düzeni | Tamam | Süreç bir sonraki kapanışta ilk kez uygulanacak |
| H Doğrulama | Yapay verilerle tamam | Bağımsız inceleme |

## 3. Üründe ne değişti

- **Harita:** Diskin neye gittiğini gösterir. Ölçülemeyen yer ayrı satırdır ve gereksiz sayılmaz. Gerçek klasörde 1.521.753 öğe 53 saniyede okundu.
- **Plan:** İstenen boş alan için beş grup: Loadvian yapabilir, elle yapılır, bakılması gerekir, korunuyor, bilinmiyor. Hedefe güvenle ulaşılamıyorsa bunu ve eksik miktarı söyler. 200 GB hedefinde 52 GB eksik kaldığını gösterdi.
- **Runtime kartı:** Neden durduğunu, hangi simülatörlerin kullandığını ve Xcode'daki yolu yazar. Yanıltıcı 90 gün ifadesi kalktı.
- **Açık uygulamalar:** Kapatılamayan büyük uygulama nedeniyle birlikte görünür. Claude ve ChatGPT yardımcıları adıyla tanınır; bu, ajanın boşta olduğu anlamına gelmez ve kapatma yine reddedilir.
- **Yeni komutlar:** `map`, `artifacts` salt okunur. `maintenance` yalnızca ne olacağını gösterir.

## 4. Mimari ve güvenlik

- İkinci bir motor yok. Servis ayırır, istemci çalıştırır. IPC 8 ve depo şeması 6 değişmedi, yeni bağımlılık yok.
- Yeni işlemler tek kullanımlık, 120 saniyelik ve okunan her şeyin özetine bağlı onay ister. Ayırmadan sonra her şey yeniden okunur; fark varsa durur.
- Runtime kaldırma: açık bir simülatör, kiralama, derleme veya eksik bilgi varsa reddeder. iOS 26.5 kural gereği reddedilir.
- Derleme çıktısı ada veya `.gitignore` satırına göre değil, aracın kendi yazdığı dosyalara göre tanınır. `.build` klasörünün kendisi hedef değildir; bu depoda içinde elle konmuş kayıtlar bulundu.
- **Geliştirme sırasında bulunan hata:** SwiftPM kilidi olarak önce `.build/.lock` kullanılmıştı. Bu dosya kilit değil, yalnızca süreç numarası tutar. Gerçek kilit dosyasına geçildi ve gerçek bir `swift build` komutunun beklediği görüldü. İnceleyen bu noktaya özellikle bakmalı.

## 5. Yetkiler

| Yetki | Durum |
|---|---|
| `simulatorReset`, `runtimeRemoval` | Kapalı (yeni) |
| `developerArtifacts` | Boş, bütün türler kapalı (yeni) |
| `packageCaches` | Değişmedi: Composer, SwiftPM |
| Optimizasyon tablosu | Değişmedi: yalnızca iOS 26.5 (23F73) iPhone |

Release derlemesinde `maintenance reset … --execute` `not_released` ile reddedildi.

## 6. Testler

| | Sonuç |
|---|---|
| Swift testleri | 1024 test: 1010 geçti, 14 atlandı, 0 hata |
| Atlananlar | 7 fiziksel simülatör testi, 5 isteğe bağlı hız ölçümü, 1 eski sürüm testi, 1 süreç denetimi ölçümü (ayrıca elle koşuldu) |
| Ölçüm betikleri | 75 / 75 (ilk koşuda 1 hata: sözdizimi, düzeltildi) |
| Push koruması | 19 / 19 |

Silme, sıfırlama ve kaldırma **yalnızca yapay verilerle** denendi.

## 7. Performans

| | Önce | Sonra | Hedef |
|---|---|---|---|
| Pencere açık, işlemci | %1,18 | %0,98 | ≤ %1 |
| Pencere açık, bellek | 146,8 MiB | 146,3 MiB | ≤ 150 |
| Pencere kapalı, işlemci | %0,20 | %0,08 | ≤ %0,5 |
| Pencere kapalı, bellek | 87,5 MiB | 79,7 MiB | ≤ 85 |
| Servis | %0,20–0,36, 5,8 MiB | %0,24–0,37, 5,9 MiB | ≤ %0,5, ≤ 50 |
| Keşif, 105.600 öğe | 1,19–1,46 sn | 1,20–1,22 sn | ≤ 2 |
| Süreç denetimi cevapsız, 2 / 6 yük döngüsü | 3 / 13 (25'te) | 0 / 4 (25'te) | daha az |

Açık pencere hedefin sınırındadır: başka koşularda işlemci %0,84 ile %1,31 arasında çıktı. Kapalı pencere bir koşuda 88,5 MiB idi. Günlük kullanımda görülen yaklaşık %1'lik kapalı pencere yükü kısa koşularda eski sürümde de yeniden oluşmadı; uzun kullanım ölçülmeli. Ayrıntı: `docs/benchmarks/m21-performance.md`.

## 8. Gerçek kullanımda doğrulama

- **Yapıldı (salt okunur):** harita ve plan, `~/Sites/htdocs` üzerinde derleme çıktısı listesi, bir simülatör ve bir runtime için `maintenance` önizlemesi, SwiftPM kilidi, pencereyi yeniden açma.
- **Bekliyor:** V-2505, V-4008, V-4009, V-4010, V-4011, V-4012. Planlar: `docs/phases/m21-validation-plans.md`. `simctl runtime delete --dry-run` komutunun gerçek çıktısı görülmedi.

Gerçek kullanıcı verisi silinmedi. Simülatör oluşturulmadı, açılmadı, sıfırlanmadı. Kurulu 1.5.0 ve imzalı paket değişmedi. İmza, push, yayın yok.

## 9. Açık borç

TD-4021 (onay ekranı ve yarım kalanı bitirme), TD-4022 (Next.js kilidi yok), TD-4023 (haritanın sınırı), TD-4024 (`artifacts` 37 saniye), TD-4018'in ağır yükte kalan kısmı.

## 10. İnceleme ve yayın

- **İnceleme:** hazır. Özet ve sorular: `docs/reviews/m21-audit-brief.md`. İnceleyen: Claude Fable 5.2 (ayrı oturum) veya Codex.
- **Yayını engelleyenler:** bağımsız inceleme, ürün sahibinin kabulü, elle kontroller (V-2901, V-4012), uzun kullanım ölçümü, sonra imza ve kurulum için ayrı onay.
- iOS 27.2 desteği 1.6.0'a girecekse V-2505 incelemeden **önce** yapılmalı, çünkü tabloyu değiştirir.
