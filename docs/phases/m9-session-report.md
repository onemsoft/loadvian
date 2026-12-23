# M9 — Oturum Bazlı Optimizasyon: Sonuç Raporu

Tarih: 2026-12-23 · Dal: `claude/project-thread-qy6ebx` (yerel, push yok) · Kararlar: D-231–D-234

## 1. Sonuç

**V-2504 ve V-2501 geçti.** Loadvian, açık bir simülatörün arka plan servislerini bir sonraki açılışa kadar durduruyor. Hiçbir kalıcı ayar yazmıyor. Simülatör yeniden başlatılınca bütün servisler geri geliyor. Eski kalıcı yöntem koddan çıkarıldı.

**Kabul önerisi:** Codex doğrulaması olumluysa geliştirme sürümü olarak kabul. Yayın için iOS 27.x denemesi (V-2505) ayrıca gerekli.

## 2. Ölçümler

Tek kullanımlık iPhone 17, iOS 26.5 (23F73), 16 GB Mac, normal bellek baskısı. Yalnız simülatörün kendi süreçleri sayıldı.

| Ölçüm | Önce | Sonra | Fark |
|---|---|---|---|
| Dengeli profil (106 servis) | 2883 MB | 1422 MB | **1461 MB, %51** |
| Maksimum profil | 2875 MB | 1035 MB | **1840 MB, %64** |
| Ön deneme: aynı çalışma süresinde optimize edilmemiş açılışa göre | 2984 MB | 1405 MB | 1579 MB, %53 |

Her profil ürün koduyla bir kez ölçüldü. Sonuçlar başka cihaz ve sürümlerde farklı olabilir.

## 3. Güvenlik kanıtları

| Konu | Sonuç |
|---|---|
| Kalıcı ayarlar | Durdurma, kullanım ve yeniden başlatma sonrasında birebir aynı |
| Servislerin geri gelmesi | Uygulama kullanılmadan yaklaşık 6 dakika boyunca hiçbiri dönmedi. Uygulamaların kendiliğinden geri çağırdığı 5 bileşen bulundu ve kapsamdan çıkarıldı; sonrasında 5 sistem uygulaması açıldı, dönen olmadı |
| Temel işlevler | Ana ekran, Ayarlar, Kişiler, Fotoğraflar, Harita ve Safari açıldı, web sayfası yüklendi, push komutu kabul edildi, yeni çökme kaydı yok |
| Geri dönüş | Yeniden başlatmayla doğrulandı. Ayrı kullanıcı onayı ister |
| İşlem ortasında kesinti | Süreç zorla sonlandırıldı. Sonraki süreç yeni işlemi reddetti, durumu okudu ve geri yükledi |
| Dışarıdan yeniden başlatma | Durum "sona erdi" olarak okundu, yapılacak iş kalmadı |

Etkilenen modüllerin testleri geçti (413 test; fiziksel ve ortam gerektirenler bu turda atlandı). Fiziksel testler ayrıca çalıştırıldı.

## 4. Bulgular ve sınırlar

- **iOS 27.x denenmedi** (yasak). Kod 26.5–27.x aralığını kabul ediyor, ölçümler yalnız 26.5'ten. iPad de denenmedi.
- **Claude masaüstü uygulamasının simülatör paneli optimizasyonu engelliyor.** Panel simülatörde sürekli bir komut çalıştırıyor, Loadvian bunu başka bir aracın işi sayıp reddediyor. Koruma gevşetilmedi; panel kapatılınca işlem geçti (S-2225).
- Optimizasyon her yeniden başlatmada sona erer.
- Uygulamadaki onay ekranı gerçek simülatörle denenmedi; testler servis kodunu doğrudan kullandı.
- iOS 26.5'in ilk açılışında sistem önbelleği hazırlanırken Mac'te bellek baskısı "uyarı" seviyesine çıktı. Optimizasyonla ilgisi yok; ölçümler sonrasında yapıldı.

## 5. Temizlik

Test simülatörü silindi, açık simülatör yok. Üç iOS 27.2 cihazı kapalı ve yerinde. Kurulu RC2 servisi değişmedi (SHA-256 `5bf2bb3b…f3fc0`). Production veri klasörüne yazılmadı. **iOS 26.5 runtime'ı kurulu kaldı;** kaldırılması ayrı onay ister.

Push, kurulum ve yayın yapılmadı. M10 başlamadı.

Teknik ayrıntılar: `docs/simslim-integration.md` §10 ve §11.
