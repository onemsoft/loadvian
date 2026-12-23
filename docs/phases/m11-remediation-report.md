# M11 — Son Hedefli Düzeltme: Rapor

Tarih: 2026-12-23 · Dal: `claude/project-thread-qy6ebx` (yerel, push yok) · Kararlar: D-264–D-266

**Nihai kaynak SHA:** `7a77236a82877a48bc6912efe92e9210276c5f72`. Bu raporu içeren sonraki commit yalnızca belge ekler. Başlangıç: `5218034be323f984f4990e4e48025e375e2da2e7`.

## Düzeltilen bulgular

| Bulgu | Neden | Düzeltme |
|---|---|---|
| HIGH: eksik servis verisi | Uygulama, sorgu başarısız olunca eski veya boş listeyi güncel gözlem sayıyordu. Başarısız iş sorgusu "sıfır iş" oluyordu. CLI ise tek hatada bütün servisi bağlı değil gösteriyordu | Her yanıt ayrı izlenir; gelmeyen yanıt bilinmiyor kalır. Optimizasyon uygunluğu "bilinmiyor" görünür, hazır temizlik eylemi engellenir. Uygulama ve CLI aynı dönüşümü kullanır |
| MEDIUM: runtime tutarlılığı | Saatler öncesine ait runtime özeti güncel simülatör listesiyle karşılaştırılmıyordu | Runtime güncel ve tam listede hâlâ yüklü olmalı, hiçbir simülatör onu kullanmamalı. Eksik, eski veya çelişkili veride öneri çıkmaz |
| MEDIUM: kısmi bellek ölçümü | Yalnızca en büyük grubun okunup okunmadığına bakılıyordu | Tek bir süreç bile okunamazsa "Ölçülebilen süreçler arasında en çok bellek" ifadesi kullanılır |

Uygulamadaki temizlik inceleme ekranı da aynı eski listeleri kullanıyordu; başarısız sorgu artık orada da bilinmiyor sayılır ve adayı engeller. Yürütme kapıları değişmedi.

## Doğrulama

- Hedefli testler: 45 test, 0 hata. Beş yeni regresyon testi var; CLI testi gerçek ama yalıtılmış bir servisin tek tek sorgularını başarısız kılar.
- Uygulamanın servis okuması aynı yöntemle bir kez denendi: lease, iş ve havuz sorguları ayrı ayrı başarısız kılındığında ilgili değer bilinmiyor kaldı. Bu geçici denemeydi, kalıcı test değildir.
- Release derlemesi başarılı. Tam test ve fiziksel doğrulama çalıştırılmadı.

## Kalan sınırlar

- "En çok işlemci" satırı da kısmi ölçüme dayanabilir; bu düzeltmenin kapsamında olmadığı için değiştirilmedi.
- Arka plan hizmeti bağlı değilken eski veya kullanılamayan simülatörler için inceleme önerisi artık çıkmaz.
- V-2701 M14'te açık.

Teknik kabul önerisi: **CONDITIONAL GO**, koşul Codex doğrulaması. Üretime dokunulmadı; push veya yayın yapılmadı.
