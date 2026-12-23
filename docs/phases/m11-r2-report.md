# M11-R2 — Kalan High Bulgu: Rapor

Tarih: 2026-12-23 · Dal: `claude/project-thread-qy6ebx` (yerel, push yok) · Karar: D-267

**Nihai kaynak SHA:** `b280a9f1fdd1649d1bfde7f213eda7307dcf2d7d`. Bu raporu içeren sonraki commit yalnızca belge ekler. Başlangıç: `7a77236a82877a48bc6912efe92e9210276c5f72`.

## Neden

İş listesi en yeni 200 kaydı döndürür ve biten işleri de içerir. Servis 256 biten işi sakladığı için daha eski ama hâlâ çalışan bir iş listenin dışında kalabiliyor, "sıfır iş" sayılıyordu.

## Düzeltme

- Aktif iş sayısı servisin politika durumundaki yetkili sayıdan gelir. Liste daha fazlasını gösterirse büyük olan kullanılır.
- Bu sayı yoksa ve liste doluysa iş durumu bilinmiyor olur. Optimizasyon önerisi çıkmaz, temizlik adayı engellenir.
- Öneriler, temizlik incelemesi, Genel Bakış, menü çubuğu ve CLI aynı sonucu kullanır. Yeni IPC veya şema yok.

## Diğer sınırlı listeler

| Liste | Sonuç |
|---|---|
| Lease (100) | Dolu sayfa artık bilinmiyor sayılır. Uygulama dolu sayfada yalnızca aktif lease'leri ayrıca ister |
| Onay istekleri (100) | Sayı listeden değil, servisin kendi sayacından alınır |
| Havuz | Servis sınır uygulamıyor, değişiklik gerekmedi |
| Temizlik yürütmesinin iş sorgusu (500) | Yalnızca aktif durumları sorar; aktif iş varsa yine engeller, değişiklik gerekmedi |
| Oturumlar (100), yapay zekâ geçmişi (sayfalı) | Öneri veya temizlik kararında iş ya da lease kanıtı olarak kullanılmıyor |

## Doğrulama

- İlgili testler: 52 test, 0 hata. Yeni regresyon testi `testActiveWorkOutsideAFullPageIsNeverZero`: 200 biten kayıt ve listenin dışında bir aktif iş; yetkili sayı varken 1, yokken bilinmiyor. Lease sayfasını, temizlik incelemesini ve CLI'ın soket üzerinden okumasını da kapsar.
- Uygulama aynı senaryoyla, yalıtılmış serviste bir kez denendi: öneriler, temizlik incelemesi ve menü çubuğu yetkili sayı varken 1, yokken bilinmiyor verdi. Kalıcı test değildir.
- Tam test, release derlemesi ve fiziksel doğrulama çalıştırılmadı.

Teknik kabul önerisi: **CONDITIONAL GO**, koşul Codex doğrulaması. Üretime dokunulmadı, push yapılmadı. V-2701 M14'te açık.
