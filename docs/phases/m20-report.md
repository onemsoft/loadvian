# M20 — Üretime hazırlık ve ürün bütünleştirme

Tarih: 2026-12-24 · Dal: `claude/project-thread-wrh08v` (yerel, gönderilmedi) · Kararlar: D-410 – D-412

Bu raporu geliştiren oturum yazdı. **M20 bağımsız denetlenmedi.** Teknik kabul ve üretim kabulü ürün sahibinindir.

## 1. Özet

| İş paketi | Sonuç | Kısa gerekçe |
|---|---|---|
| M20-A Güvenli temizlik | **CONDITIONAL PASS** | Araç başına ayrı yetki hazır, hepsi kapalı. Composer, SwiftPM, pip ve npm'in gerçek önbellek denemeleri ürün sahibinin onayını bekliyor |
| M20-B Simülatör optimizasyonu | **CONDITIONAL PASS** | iOS 26.5 iPhone yolu değişmedi, yeni kusur bulunmadı. Bu sürümde fiziksel tekrar yapılmadı; iOS 27.x ve iPad kapalı |
| M20-C Performans | **CONDITIONAL PASS** | Hizmet ve keşif hedefte. Pano işlemcisi hedefin az üstünde: %1,05–1,39 (hedef %1) |
| M20-D Ürün deneyimi | **CONDITIONAL PASS** | 17 ekran incelendi, kusurlar düzeltildi. VoiceOver ile bir kişinin yapacağı kontrol açık |
| M20-E Aday doğrulaması | **CONDITIONAL PASS** | Tam test aday SHA üzerinde hatasız. İmzalı aday üretilmedi, bağımsız denetim yapılmadı |

Hiçbir gerçek kullanıcı dosyası silinmedi. Simülatör başlatılmadı veya değiştirilmedi. Kurulu Loadvian 1.4.0, `main`, etiketler, Homebrew ve web sitesi aynı.

## 2. Başlangıç durumu

| Kontrol | Sonuç |
|---|---|
| M19 kabul edilen kaynak | `f3304691bf63c69515bdf7fae0af0b21d67328d4` (D-409) |
| M19 kapanışı, M20'nin tabanı | `ba067163addfdae4f231971f9b08ad850d423713`; aradaki fark yalnızca belge |
| `origin/main`, `v1.4.0` | `df54aedf6393379bdc8a550c79f1a31dc4d4e783` |
| Simülatörler | iOS 26.5 ve 27.2 yüklü; üç cihazın hepsi iOS 27.2 ve kapalı |
| Mac | Mac16,1, M4, 16 GB, macOS 27.3.1, Xcode 27.3 |

## 3. Yapılan değişiklikler

- **Yetki:** Paket araçlarının tek ortak anahtarı yerine araç başına anahtar var.
- **Keşif:** Açık dosya kontrolü yaklaşık on kat hızlandı, hiçbir kontrol çıkarılmadı.
- **Hizmet ve uygulama:** Boşta yapılan gereksiz işler kaldırıldı.
- **Bağlantı:** Hizmetin kapattığı boş bağlantı artık hata göstermeden yenilenir (S-3008).
- **Ekranlar:** Henüz açılmamış araçlar "Henüz kullanıma açılmadı" etiketi taşır. Seçilemeyen temizlik satırı nedenini söyler. Süreç tablosu iki dilde sözcük kullanır. Dar pencerede simülatör panelinin arkası ekran okuyucudan gizlenir (S-3006).
- **Test:** İsteğe bağlı hizmet hız testi, yeni bağlantı sınırı yüzünden hata veriyordu; düzeltildi.

Yeni bağımlılık yok. IPC 8, depo şeması 6, izinler ve paketleme değişmedi.

## 4. Mimari ve güvenlik kararları

| Karar | İçerik |
|---|---|
| D-410 | Bir aracın açılması diğerini açmaz. İnceleme, silen bileşen ve hizmet ayrı ayrı sorar. Onay, kapalı bir aracı açmaz |
| D-411 | Eşlenmiş dosyalar macOS SDK'sında yer almayan ama Apple'ın yayımlanmış çekirdek kaynağında bulunan bir çağrıyla okunur. Loadvian önce kendi süreci üzerinde dener; sonuç yanlışsa eski yola döner |
| D-412 | Yalnızca gösterilen veya yavaş değişen değerler daha seyrek okunur. Kararlar eski tazelik sınırlarını kullanır |

Deneme yolu (`--pilot-cache`) yalnızca geliştirme derlemesinde çalışır. Yayın derlemesinin bu yolu, test klasörlerini ve kapalı araçları reddettiği denendi.

## 5. Sağlayıcı hazırlık matrisi

| Sağlayıcı | Sürüm | Gerçek önbellek (yaklaşık) | Yetki | Durum |
|---|---|---|---|---|
| Xcode derleme çıktısı | 27.3 | V-2601'de denendi | Açık (D-304) | **PASS** |
| Composer | 2.11.3 | 344 MB, 963 dosya | Kapalı | **NOT RUN**, onay bekliyor |
| SwiftPM | Xcode 27.3 | 58,5 MB, 493 dosya | Kapalı | **NOT RUN**, onay bekliyor |
| pip | 21.2.4 | 17,6 MB, 34 dosya | Kapalı | **NOT RUN**, onay bekliyor |
| npm | 11.21.3 | 6,7 MB, 265 dosya | Kapalı | **NOT RUN** (V-4005), onay bekliyor. İçerik boyut kanıtı için az |
| uv | kurulu değil | — | Kapalı | **NOT AVAILABLE**; ayrıca TD-4009 |
| Yarn 1.x | kurulu değil | — | Kapalı | **NOT AVAILABLE** |
| Homebrew | — | 1,5 GB, yalnızca ölçüm | İşlem yok | **OUT OF SCOPE** |
| pnpm | kurulu değil | — | İşlem yok | **NOT AVAILABLE** |
| Yarn 2+, yapay zekâ araçları | — | — | Korumalı | **OUT OF SCOPE** |

**Önerim:** Hiçbir paket aracını şimdi açmayın. Bir araç ancak kendi gerçek denemesi ve bağımsız denetimden sonra ayrı kararla açılmalı.

**npm ve eş zamanlı kurulum:** npm önbelleğini kilitlemez. Son kontrol ile temizliğin bitişi arasında başlayan bir kurulum hata verebilir ve tekrarlanması gerekir. Loadvian uyarır, engelleyemez (TD-4005).

## 6. Simülatör optimizasyonu hazırlığı

| Konu | Sonuç |
|---|---|
| Oturum kimliği, ayrılmış cihaz, kayıt bütünlüğü, çökme sonrası kurtarma, geri yükleme, erken başarı bildirmeme | Kod incelendi, yeni kusur yok. Otomatik testler geçti: **PASS** |
| Çalışan derleme, test ve yapay zekâ işlerinin korunması | Otomatik testler geçti: **PASS** |
| iOS 26.5 (23F73) iPhone | Yetki açık (D-285). Kanıt v1.3.0 ve v1.4.0'dan. Bu sürümde fiziksel tekrar: **NOT RUN** |
| iOS 27.x ve iPad (V-2505) | **BLOCKED**: iOS 27.2 cihazları testte yasak. Loadvian bunları reddeder |
| Boşta simülatörü kapatma (S-3110) | **OUT OF SCOPE** |

Önceki bellek kazancı ölçümleri bu sürüm için yeniden doğrulanmadı.

## 7. Performans, önce ve sonra

Yöntem, koşullar ve sınırlar: `docs/benchmarks/m20-performance.md`. İşlemci değerleri tek çekirdeğin yüzdesidir, bellek `phys_footprint`'tir.

| Ölçüm | Önce | Sonra | Hedef |
|---|---|---|---|
| Hizmet, uygulama kapalı | %0,79, 6,3 MiB | **%0,19–0,20, 5 MiB** | ≤ %0,5, ≤ 50 MB: tuttu |
| Pano açık, uygulama | %2,10, 66 MiB | **%1,05–1,39**, ilk dakikada 119–137, sonra 66 MiB | ≤ %1: **az farkla tutmadı**; ≤ 150 MB: tuttu |
| Yalnızca menü çubuğu, uygulama | ölçülmedi | %0,23–0,34, 62–78 MiB | — |
| Keşif, 105.600 öğe, kullanılmayan projeler | 1,40–1,68 sn | **0,68–0,70 sn** | ≤ 2 sn: tuttu |
| Keşif, kullanılan projeler | 0,57–0,59 sn | 0,57–0,59 sn | ≤ 2 sn: tuttu |

- Boşta diske yazma yok. 15 dakikada bellek artışı görülmedi; saatler süren ölçüm yapılmadı.
- **TD-4006 açıklandı:** Yavaşlamanın ana nedeni, her sürecin bütün bellek bölgelerinin tek tek sorulmasıydı (yaklaşık 1,28 milyon çağrı; şimdi 13 bin). Kalan 0,3 saniye, dosya başına özel boyut kontrolüdür ve korunur.
- **Yapılmadı:** Çok simülatörlü yük, keşif sırasında uygulamanın kendisi ve gerçek bellek baskısı ölçülmedi. Baskı altında ağır taramanın reddi testlerle doğrulandı.

## 8. Arayüz ve erişilebilirlik

- Çalışan uygulamanın 17 ekranının erişilebilirlik ağacı okundu. Adı olmayan tek denetimler macOS'un pencere ve kaydırma düğmeleridir.
- Dar pencerede panelin arkasındaki listenin gizlendiği aynı yolla görüldü. Akıllı Optimizasyon seçimleri, gerekçeleri ve kapalı düğmeler okunuyor.
- Açık ve koyu görünüm, Türkçe ve İngilizce, dar ve geniş pencere ekran görüntüleriyle incelendi. Örnekler: `m20-screenshots/` (örnek veri).
- **Uygulamalardan çıkış (V-4003):** Kod yeniden incelendi. Zorla kapatma yok, reddeden uygulama "hâlâ açık" görünür, geliştirme ve yapay zekâ araçlarına istek gönderilmez. Bellek farkı bütün Mac'in ölçümü olarak sunulur. Ekran denemesi M19'dandır, tekrarlanmadı.
- **TD-4008: kısmen kapandı.** VoiceOver ile dinleme, uygulama öndeyken Tab sırası, Hareketi Azalt ve Kontrastı Artır denenmedi (V-2901).

## 9. Test sonuçları

| Kontrol | Sonuç |
|---|---|
| Tam test seti, **aday SHA `7cd4372`** | 955 test: 942 geçti, 13 atlandı, 0 hata. İki paralel çalışan, bellek baskısı normal |
| Kapsam | Birim, bütünleştirme, güvenlik, dosya sistemi, IPC, StateStore, şema geçişi, yerelleştirme, CLI ve MCP |
| Ölçüm betiklerinin testi | 74 geçti, 0 hata |
| Gönderim koruması öz testi | Geçti (19 durum) |
| Yayın derlemesi | Tamamlandı; M20'den önce de var olan bir derleyici uyarısı. Kaynak kodu adayla aynı |

Tam sette atlanan 13 test ayrıca ele alındı:

| Atlanan | Neden | Ayrı çalıştırma |
|---|---|---|
| `PhysicalOptimizationTests` (7) | Onaylı, silinebilir bir simülatör ister | **NOT RUN** |
| `PerformanceTests`, hizmet (4) | İsteğe bağlı ölçüm | Geçti. Biri önce hata verdi: test yeni bağlantı sınırını aşıyordu. Test düzeltildi, sınır değişmedi |
| `StoragePerformanceTests` (1) | İsteğe bağlı ölçüm | Geçti |
| `OlderVersionTests` (1) | Eski 1.2.0-rc2 hizmetini ister | Bu adayda **başarısız**. **Düzeltme:** İlk raporda neden olarak Mac'teki bir süreç yazılmıştı; bu yanlıştı. Hata testin kendi yapay verisindeydi. Düzeltildi ve geçti: `m20-real-world-validation.md` |

uv ve Yarn bu Mac'te kurulu olmadığı için gerçek araçlarıyla çalışan testler onları kapsamadı; son kanıt M19'dandır.

## 10. Gerçek ortam kanıtı

| Kontrol | Sonuç |
|---|---|
| Dört gerçek önbelleğin önizlemesi | Okundu. SwiftPM son on dakikada değiştiği için doğru biçimde reddedildi |
| Onay kodu olmadan çalıştırma | Composer, pip ve npm: reddedildi, hiçbir şey silinmedi |
| Önbellek dışındaki dosyalar | Composer 2.168, pip 332, npm 124.201 kayıt: önce ve sonra aynı; npm günlükleri de |
| Yayın derlemesi | Geliştirme yolları ve kapalı araçlar reddedildi |
| Gerçek önbellek silme | **NOT RUN**, onay bekliyor |

## 11. Açık riskler ve teknik borç

| Kayıt | Konu | Önem |
|---|---|---|
| V-4005, V-4006 | Gerçek önbellek denemeleri | Araç açılmadan önce şart |
| TD-4008, V-2901 | VoiceOver ve klavye kontrolü | Yayından önce |
| TD-4005 | npm'de eş zamanlı kurulum | Orta, npm için |
| TD-4009 (yeni) | uv bazı sürümlerde proje ortamlarını önbellekte tutabilir | uv açılmadan önce şart |
| V-2505 | iOS 27.x ve iPad | Kapalı kalır |
| V-2902 | İmzalı yayın derlemesinin ölçümü | Yayından önce |
| D-411 | Kullanılan çekirdek çağrısı ileride kaldırılabilir | Düşük, eski yola dönüş var |
| TD-4010 | Eski sürüm testindeki hatalı yapay veri | Kapandı, `m20-real-world-validation.md` |
| TD-4001, TD-4002, TD-4004 | M19'dan kalanlar | Düşük |

Bilinen açık Critical veya High bulgu yok. Bu, geliştiren oturumun değerlendirmesidir.

## 12. Bağımsız denetim paketi

`docs/reviews/m20-audit-brief.md`: kapsam, sorular, komutlar, hata senaryoları, yetki matrisi ve bilinen sınırlar. Denetim ayrı bir oturumda, Fable 5.2 ile yapılmalıdır.

## 13. Yayın engelleri

1. Bağımsız denetim yapılmadı.
2. VoiceOver ve klavye kontrolü yapılmadı (TD-4008).
3. İmzalı ve notarize edilmiş aday yok. Geliştirici kimliği bu Mac'te kurulu, yetkiler ve paketleme v1.4.0 ile aynı. Yükseltme yolu değişmedi (şema 6, IPC 8); geri dönüş için `docs/upgrade-and-rollback.md` geçerli.
4. Kaynak sürüm numarası hâlâ 1.4.0; yayın için yeni numara ve Homebrew güncellemesi gerekir.

Kapalı paket araçları yayını engellemez, çünkü reddedilirler.

## 14. Aday

**`7cd4372732ed00293e9c3fa5be6c36ab565e40dc`**, taban `ba067163addfdae4f231971f9b08ad850d423713`. Bu raporu ekleyen commit yalnızca belge içerir.

## 15. Önerilen karar

**Koşullu teknik kabul, geliştirme sürümü olarak; üretim kabulü: NO-GO.** Koşullar: bağımsız denetim, VoiceOver kontrolü, yayından önce imzalı adayın doğrulanması. Bütün paket araçları kapalı kalmalı.
