# M21 — Depolama kurtarma ve kaynak zekâsı

Tarih: 2026-12-25 · Dal: `claude/project-thread-94axk2` (yerel, gönderilmedi) · Kararlar: D-423 – D-435 · Hedef sürüm: 1.6.0

Bu raporu geliştiren oturum yazdı. **Ürün sahibi M21'i 2026-12-25'te `4d922f92367b3f4c5e062c2775998a39e250186d` üzerinde geliştirme sürümü olarak kabul etti (D-435).** Bu bir yayın kabulü değildir; üç yeni yetki kapalıdır.

## 1. Kaynak

| | Commit |
|---|---|
| Başlangıç | `d5216aefe6eec44833f3b0ddc564cf1218c3570c` |
| İncelenen aday | `31bd4280e76e850e3462e9656ab06b3d6b4bd9a7` |
| Kabul edilen kaynak (inceleme düzeltmeleriyle) | `4d922f92367b3f4c5e062c2775998a39e250186d` |

Tam test yeni aday üzerinde koştu. iOS 27.2 denemeleri `31bd428` öncesindeki çalışma kopyasıyla yapıldı. Adaydan sonraki commit'ler yalnızca belgedir.

## 2. İş paketleri

| Paket | Durum | Açık kalan |
|---|---|---|
| A Arayüz ve performans | Tamam | Pencereyi panelden ve menüden elle açma, VoiceOver (V-4012); uzun kullanım (V-4011) |
| B Depolama haritası | Tamam | Yalnızca root'un okuyabildiği yerler "ölçülmedi" kalır. Git worktree'leri ve işaretli kopyalar haritada değil, `loadvian artifacts` komutunda |
| C Kurtarma planı | Tamam | – |
| D Tarayıcı ve yapay zekâ | Tamam, koruma daraltılmadı | – |
| E1 iOS 27.2 | **Tamam:** iPhone ve iPad gerçek simülatörde doğrulandı (V-2505) | – |
| E2 Tek simülatör sıfırlama | Gerçek simülatörde denendi (V-4008), **kapalı** | Terminalde kod yazma adımı elle denenmedi; açma kararı |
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
| Optimizasyon tablosu | iOS 26.5 (23F73) iPhone; **yeni:** iOS 27.2 (24B8117) iPhone ve iPad. Kabul edilip yayımlanırsa kişisel 27.2 simülatörleri de onayla optimize edilebilir |

Release derlemesinde `maintenance reset … --execute` `not_released` ile reddedildi.

## 6. Testler

| | Sonuç |
|---|---|
| Swift testleri | 1037 test: 1020 geçti, 17 atlandı, 0 hata |
| Atlananlar | 10 fiziksel simülatör testi (ayrıca koşuldu, bölüm 8), 5 isteğe bağlı hız ölçümü, 1 eski sürüm testi, 1 süreç denetimi ölçümü (ayrıca elle koşuldu) |
| Ölçüm betikleri | 75 / 75 (ilk koşuda 1 hata: sözdizimi, düzeltildi) |
| Push koruması | 19 / 19 |

Sıfırlama iki geçici simülatörde gerçekten denendi. Derleme çıktısı silme ve runtime kaldırma **yalnızca yapay verilerle** denendi.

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

Ölçümler önceki aday `6c3c687` üzerinde yapıldı ve yeni adayda tekrarlanmadı; aradaki fark yalnızca simülatör optimizasyonu ve sıfırlama kodudur. Açık pencere hedefin sınırındadır: başka koşularda işlemci %0,84 ile %1,31 arasında çıktı. Kapalı pencere bir koşuda 88,5 MiB idi. Günlük kullanımda görülen yaklaşık %1'lik kapalı pencere yükü kısa koşularda eski sürümde de yeniden oluşmadı; uzun kullanım ölçülmeli. Ayrıntı: `docs/benchmarks/m21-performance.md`.

## 8. Gerçek kullanımda doğrulama

- **Yapıldı (salt okunur):** harita ve plan, `~/Sites/htdocs` üzerinde derleme çıktısı listesi, bir simülatör ve bir runtime için `maintenance` önizlemesi, SwiftPM kilidi, pencereyi yeniden açma.
- **iOS 27.2 denemesi (ürün sahibinin onayıyla):** iPhone 17 Pro ve iPad Pro 11 simülatörlerinde 104 servis durdu, bellek yaklaşık yarıya indi (iPhone'da 973 ve 1.286 MB, iPad'de 988 ve 1.539 MB azaldı), yeniden başlatınca bütün servisler geri geldi. İki geçici simülatör silindi.
- **Denemenin bulduğu iki hata düzeltildi:** Loadvian yavaş kapanan bir servisi beklemeden sonucu "yarım" sayıyordu. Sıfırlama da servisin simülatör listesi eskidiği için hep reddediliyordu.
- **Sıfırlama beklenenden az yer açtı:** Xcode 5,7 ve 4,8 GB gösterdi, diskte açılan yer yaklaşık 0,3 ve 0,2 GB oldu. Bu sayı kazanç olarak gösterilmemeli.
- **Bekliyor:** V-4009, V-4010, V-4011, V-4012, V-4013. Planlar: `docs/phases/m21-validation-plans.md`. `simctl runtime delete --dry-run` komutunun gerçek çıktısı görülmedi.

Gerçek kullanıcı verisi silinmedi. Onaylanan iki geçici simülatör dışında simülatör açılmadı ve değiştirilmedi; üç kişisel simülatörün kaydı önce ve sonra aynıdır. Kurulu 1.5.0 ve imzalı paket değişmedi. İmza, push, yayın yok.

## 9. Açık borç

TD-4021, TD-4022 ve TD-4028 kabulden sonra kaynakta kapatıldı, incelemesi nihai adayda (§11). Açık: TD-4023 (haritanın sınırı), TD-4024 (`artifacts` 37 saniye), TD-4025 (yarıda ölen işlemden sonra kurtarma, simülatör yeniden başlatılana kadar bekler), TD-4026 (Apple'ın servis durdurma komutu için uyarısı), TD-4027 (yeni simülatörün ilk dakikaları), TD-4018'in ağır yükte kalan kısmı.

## 10. İnceleme ve yayın

- **İnceleme yapıldı:** Claude Fable 5.2, ayrı oturum, `31bd428`: CONDITIONAL GO, 1 orta ve 7 düşük bulgu (`docs/reviews/m21-independent-review.md`). Üç yeni yetki için NO-GO, kapalı kalıyorlar.
- **Orta bulgu düzeltildi:** Git'e eklenmiş bir derleme klasörü, yolunda ü, ş, İ gibi bir harf varsa eklenmemiş sayılabiliyordu. Okuyucu 37 gerçek depoda `git` ile karşılaştırıldı, fark çıkmadı.
- **Düşük bulgular:** Altısı düzeltildi. Biri ertelendi: yarım kalan sıfırlama veya silmeyi kurtaracak bir ekran yok (TD-4021). Bu işlemler kapalı olduğu için bugün oluşamaz; yetki açılmadan önce yapılmalı.
- **Fark incelemesi yapıldı:** aynı inceleyen, `4d922f9`: teknik kabul GO (`docs/reviews/m21-r1-independent-review.md`). Yeni düşük bulgu: iki doğru koruma testle tutulmuyor (TD-4028).
- **Denetimin sınırı:** İnceleyen, geliştirenden farklı bir modeldi ve ayrı oturumda çalıştı, ama aynı sağlayıcıya aittir. Sağlayıcılar arası denetim yapılmadı.
- **Uyumluluk kararı:** iOS 27.2 (24B8117) iPhone GO; iPad GO, V-4013 açık.
- **Yetkilerden önce tamamlanacaklar (D-435):** TD-4021 ve TD-4028 (N-1'in iki güvenlik testi ve Git index bütünlüğü).
- **Açık kontrollerin sırası:** `docs/phases/m21-production-readiness.md`.
- **Yayını engelleyenler:** elle kontroller (V-2901, V-4012), uzun kullanım ölçümü, sonra imza ve kurulum için ayrı onay.
- iOS 27.2 desteği incelemeye dahildi (D-433).

## 11. Kabulden sonra: Production Readiness kod paketi (D-436)

Kabul edilen `4d922f9` değişmedi; bunun üzerine onay ekranları, kesintiden kurtarma, Next.js güvenliği, Git index bütünlüğü ve deneme yolları geldi. Ayrıntı ve sıra: `docs/phases/m21-production-readiness.md`. Üç yetki kapalıdır, bu paket henüz bağımsız incelenmedi ve üzerinde tam regresyon koşulmadı; ikisi de nihai adayda bir kez yapılacak.
