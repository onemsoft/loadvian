# M13 — Premium Ürün Deneyimi: Kapanış Raporu

Tarih: 2026-12-23 · Dal: `claude/project-thread-q3y2ce` (yerel, push yok) · Başlangıç: `942b32f7b3d8aa5e511573c59145e0951acc9f9e` (M12, geliştirme sürümü olarak koşullu kabul, D-273) · Kararlar: D-274–D-277

Kaynak: `e1a286b195ded80f8a2db07512176552e5245eca` (uygulama kodu); belgeler sonraki commit'te.

## Sonuç

Uygulamanın tamamı tek bir tasarım diliyle yeniden yapıldı. Fikir "pay": Mac'in bir tavanı var, işler onu katman katman dolduruyor. Kurallar `docs/design-system.md` içinde.

- **Genel Bakış** tek cümleyle durumu söylüyor, belleği tavan altında katmanlar olarak gösteriyor, ardından sırada ne olduğunu ve şu anda ne çalıştığını veriyor.
- **Gezinme:** kenar çubuğunda canlı sayılar, ⌘K ile her sayfaya ve simülatöre geçiş, araç çubuğunda hizmet paneli. İş Yükleri ve Kuyruk tek sayfa oldu.
- **Simülatörler:** liste ve yanında ayrıntı bölmesi (optimizasyon, depolama, uygulamalar, tahsis); dar pencerede listenin üstünde açılıyor.
- **Depolama ve Temizlik İncelemesi:** tıklanabilir depolama çubuğu; inceleme ayrı bir ekran.
- **AI Çalışma Alanı:** sağlayıcı başına sabit renk; uyumluluk tek tabloda, kanıtlar altında.
- **Menü çubuğu, ilk açılış, boş durumlar, onay pencereleri, Ayarlar ve Hakkında** aynı dile geçti.
- Ölçüm açıklamaları ⓘ altına alındı. Belirsizlik, güvenlik ve kapalı kapı metinleri görünür kaldı.

## Güvenlik sınırları

Değişiklik sunum katmanında. Motorlar, IPC (8), depo şeması (6), onay koşulları, temizlik ve optimizasyon kapıları değişmedi; `SRMAppCore` içinde yalnızca grafik için üç salt okunur geçmiş alanı eklendi. ⌘K ve menü çubuğu hiçbir şeyi değiştirmiyor. RC2'ye, production deposuna, simülatörlere ve runtime'lara dokunulmadı; temizlik ya da optimizasyon yürütülmedi.

## Doğrulama

- 32 gerçek pencere görüntüsü (`m13-screenshots/`, EN/TR, açık/koyu). Hepsi sentetik veri ve üzerinde yazıyor. En küçük pencere (920×600) ayrıca kontrol edildi.
- Yalıtılmış test hizmeti ve test klasörüyle canlı çalıştırma: bağlantı, canlı ölçüm ve Genel Bakış görüldü.
- `SRMAppCoreTests` ve `AdvisorKitTests`: 123 test geçti (çeviri kapsamı dahil). Tam regresyon koşulmadı.
- Yayın derlemesi tamamlandı; inceleme modu içinde yok.

## Performans gözlemi

Aynı Mac, hata ayıklama derlemeleri, Genel Bakış açık, 20–24 saniyelik üç kısa ölçüm:

| | Önce (M12) | Sonra (M13) |
|---|---|---|
| CPU süresi, ölçüm başına | 0,35–0,40 sn (çekirdeğin yaklaşık %1,7–2,0'ı) | 0,22–0,24 sn (yaklaşık %1,0–1,2) |
| Bellek (footprint) | 120 MB | 60–113 MB, değişken |

İlk M13 sürümünde yuvarlanan sayı animasyonu yaklaşık %7 CPU kullanıyordu; ölçümle bulundu ve kaldırıldı (D-276). Bunlar gözlemdir, benchmark değildir; imzalı yayın sürümü ölçülmedi (V-2902).

## Bilinen sınırlamalar

- VoiceOver, tam klavye kullanımı, Hareketi Azalt ve Kontrastı Artır elle denenmedi (V-2901, M14).
- Onay pencereleri sentetik veriyle görüldü; gerçek önizlemeyle V-2508 ve V-2602 kapsamında M14'te denenecek.
- Kenar çubuğu seçimi sistem vurgu rengini kullanıyor (S-2901). Politikalar, Oturumlar ve Aktif Yönetim yeni bileşenleri kullanıyor, yapıları büyük ölçüde aynı (S-2903).
- M9–M12 yayın koşulları açık; TD-M12-03 M14 için zorunlu.
