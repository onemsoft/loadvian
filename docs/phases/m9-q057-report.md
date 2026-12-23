# M9 — Pratik Optimizasyon (Q-057): Sonuç Raporu

Tarih: 2026-12-23 · Dal: `claude/project-thread-qy6ebx` (yerel, push yok) · Karar önerisi: D-231

**M9-R2 kaynak SHA'sı:** `0d2c0e5d0543d99b4d7ec4212c284185cbc0eedc`. Bu rapor yalnız belge ekler; ürün kodu bu SHA ile aynıdır. Bağımsız Codex doğrulaması ve PO kabulü bekleniyor.

## 1. Sonuç

**Dosya değiştirmeden bir çözüm var.** Servisler kalıcı olarak kapatılmaz, yalnız simülatörün o anki açılışı için durdurulur. Simülatör yeniden başlatılınca hepsi kendiliğinden geri gelir. Hiçbir ayar yazılmadığı için özgün durum değişmez ve kullanıcının veya başka araçların ayarları ezilmez.

Bu bir öneridir. Kaynak kanıtı güçlü, fakat gerçek simülatörde denenmedi ve koda eklenmedi.

**Bedeli:** Optimizasyon, simülatör her yeniden başlatıldığında tekrarlanmalıdır. Yalnız açık simülatörde çalışır; RAM kullanan da odur.

## 2. Bulgular

| Konu | Sonuç |
|---|---|
| SimSlim sınırı | Doğrulandı. Yalnız "kapalı" veya "etkin" yazar, ayarı silemez. Apple'ın `launchctl enable` komutu da silmiyor |
| Sorunun boyutu | Bu Mac'teki üç simülatörün hiçbirinde kayıtlı ayar yok. Bugünkü sürüm üçünü de reddeder |
| `launchctl bootout` (Apple belgeli) | Servisi yalnız o açılış için durdurur. İncelenen kodda, ada göre çağrıldığında kalıcı ayar yazmıyor |
| `simctl boot --disabledJob` (Apple belgeli) | Listeyi bir klasöre yazıyor, iOS 27.2 ise başka klasörden okuyor. Büyük olasılıkla etkisiz; denemede tek adımla sınanacak |

Kanıtlar SimSlim kaynağından, Apple'ın komut yardımından ve kurulu Xcode ile iOS 27.2 dosyalarının çalıştırılmadan okunmasından geliyor. iOS 27.2'de hiçbir simülatör açılmadı.

## 3. Yöntemler

| Yöntem | Birebir dönüş | Karar |
|---|---|---|
| **Yalnız o açılış için durdurma** | Var, kalıcı değişiklik yok | **Önerilen** |
| Ayar dosyasını kapalı simülatörde geri yazma | Var, başka araç yazmıyorsa | Önerilmiyor |
| Mevcut SimSlim yöntemi | Yalnız bütün ayarlar önceden varsa | Bugünkü korumasıyla kalır |
| Kopyalama veya sıfırlama | Yok | Reddedildi |

Dosya yöntemi önerilmiyor, çünkü yol ve biçim Apple'ın belgelemediği iç ayrıntılardır. Son denetim ile yazma arasında başka bir aracın değişikliği kaybolabilir; bu sonradan fark edilir, önlenemez. İlk deneme başarısız olursa yeniden değerlendirilir.

## 4. Güvenlik

Önizleme, onay, ayırma, iş denetimi, kayıt ve kurtarma kuralları aynen kalır. Ayar dosyasının işlemden önce ve sonra birebir aynı olması zorunlu olur. İşlem yarıda kalırsa simülatör en kötü ihtimalle bir sonraki açılışa kadar kısmen optimize kalır.

## 5. Fiziksel doğrulama planı

**Ön deneme (V-2504, yaklaşık 20 dakika):** iOS 26.5 üzerinde tek kullanımlık bir simülatör.
1. Bir servis durdurulur; ayar dosyası değişirse deneme biter.
2. "Dengeli" profil uygulanır. Servislerin geri gelmediği ve RAM farkı 45 saniye ve 5 dakika sonra ölçülür.
3. Ana ekran, Ayarlar ve Safari denenir.
4. Simülatör yeniden başlatılır, bütün servislerin geri geldiği doğrulanır.
5. Simülatör silinir.

Geçerse uygulama yazılır, ardından V-2501 tam olarak yapılır.

**Runtime seçenekleri:**

| Runtime | Değerlendirme |
|---|---|
| **iOS 26.5** | Önerilen. Xcode 27.3'ün desteklediği aralıkta (iOS 17 ve sonrası) ve SimSlim'in kendi ölçümlerinde kullandığı sürüm |
| iOS 18.5/18.6 | Destek alt sınırı. Bir forum kaydına göre Xcode 27 ile indirilemiyor, eski Xcode gerekebilir |
| iOS 27.2 | Yasak, kullanılmadı |

iOS 26.5'in indirme boyutunu bulamadım; kurulu 27.2 imajı 7,7 GB, diskte 117 GB boş. İndirme başlatılmadı ve erişilebilirliği denenmedi.

## 6. Yapılmayanlar

Ürün kodu değişmedi, bu nedenle test çalıştırılmadı. Simülatör açılmadı, runtime indirilmedi. Push, kurulum, production değişikliği yapılmadı. M10 başlamadı. V-2501 açık.

Teknik ayrıntılar: `docs/simslim-integration.md` §11.
