# M9 — Kapanış Raporu

Tarih: 2026-12-23 · Dal: `claude/project-thread-qy6ebx` (yerel, push yok) · Kararlar: D-238, D-239

**Nihai kaynak SHA:** `49020ce8f62b238f8b40034567509e30dc88a9f7`. Fiziksel denetim bu kaynakla yapıldı. Bu raporu ve kayıtları içeren sonraki commit yalnızca belge değiştirir.

## 1. Sonuç

M9-R3 düzeltmeleri korundu ve gerçek simülatörde doğrulandı. Loadvian artık hiçbir simülatörü kapatmıyor veya başlatmıyor. **Teknik kabul önerisi:** Codex doğrulaması olumluysa M9'u geliştirme sürümü olarak kabul et.

## 2. Geri yükleme (D-238)

Onaydan sonra simülatörü kullanıcı yeniden başlatıyor. Loadvian en fazla 10 dakika bekliyor ve yeni açılıştaki servisleri okuyor.

| Durum | Sonuç |
|---|---|
| Yeni açılış, bütün servisler yerinde | Doğrulandı, koruma kalkar |
| Yeniden başlatılmadı | Değişiklik yok, simülatör hâlâ optimize |
| Kapatıldı ama başlatılmadı | Belirsiz, koruma sürer. Kurtarma da simülatör açılıp okunana kadar korumayı kaldırmaz |

Böylece M9-R3'te kalan "onaylanmamış bir açılışı fark edilmeden kapatma" riski ortadan kalktı. Bedeli, kullanıcı için bir elle adım.

## 3. V-2506: geçti

Tek kullanımlık iPhone 17, iOS 26.5 (23F73).

| Senaryo | Sonuç |
|---|---|
| Onaydan sonra dışarıdan yeniden başlatma | Reddedildi, hiçbir servis durdurulmadı |
| Durdurmanın ortasında, denetim ile komut arasında yeniden başlatma | Komut yeni açılışa ulaştı ve bir servisi durdurdu. Sonuç "belirsiz" oldu, koruma sürdü; kurtarma tam olarak bu servisi buldu, geri yükleme doğrulandı |
| Kesintisiz optimizasyon ve kullanıcı yeniden başlatmasıyla geri yükleme | 106 servis durduruldu, hepsi geri geldi |
| Geri yüklemede yalnızca kapatma | "Belirsiz"; kurtarma simülatör kapalıyken reddedildi, açılınca doğruladı |

Etkilenen modüllerin testleri geçti (240 testlik tur; fiziksel testler bu turda atlandı). Bellek kazancı yeniden ölçülmedi; V-2501 sonuçları geçerli.

## 4. V-2507: bağlama mümkün görünüyor, uygulanmadı

`simctl spawn -w` komutu askıda başlatıyor. Tek denemede:
- Süreç doğrudan o anki açılışın alt süreci oldu ve devam ettirilene kadar hiçbir şey değiştirmedi.
- Simülatör yeniden başlatılınca süreç eski açılışla birlikte sona erdi. Yeni açılıştaki servis etkilenmedi.

Bu, tek servisle ve yalnız iOS 26.5'te görüldü; genel bir kanıt değil. Ürüne eklemek süreçlere sinyal göndermeyi, yeni bir hata durumunu ve fiziksel denetimin tekrarını getirir. **Öneri:** şimdilik ekleme; V-2505 ile birlikte yeniden değerlendir (D-239).

## 5. Kalan riskler

1. **Durdurma atomik değil.** Son denetim ile komut arasında başka bir araç simülatörü yeniden başlatırsa komut yeni açılışa ulaşabilir. Engellenmiyor; V-2506'da fark edildi ve geri alındı.
2. **iOS 27.x ve iPad optimize edilemez**, yalnızca okunabilir. V-2505, M14 yayın kabulü kapsamında açık.
3. Uygulama ekranındaki yeni geri yükleme adımı gerçek simülatörle elle denenmedi; denetim servis kodunu doğrudan kullandı.
4. Claude masaüstü uygulamasının simülatör paneli açıkken optimizasyon reddediliyor (S-2225).

## 6. Temizlik

Yalnızca oluşturulan test simülatörü silindi. Üç iOS 27.2 cihazı kapalı ve yerinde, iOS 26.5 runtime'ı kurulu. Kurulu RC2 servisi aynı (SHA-256 `5bf2bb3b…f3fc0`), production klasörüne yazılmadı. Push, kurulum ve yayın yapılmadı. M10 başlamadı.

Teknik ayrıntılar: `docs/simslim-integration.md` §10.4 ve §11.3.
