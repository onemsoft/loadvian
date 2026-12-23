# M11 — Akıllı Kaynak Danışmanı: Kapanış Raporu

Tarih: 2026-12-23 · Dal: `claude/project-thread-qy6ebx` (yerel, push yok) · Kararlar: D-258 (M10 kabulü), D-259–D-263

**Nihai kaynak SHA:** `5218034be323f984f4990e4e48025e375e2da2e7`. Bu raporu içeren sonraki commit yalnızca belge ekler. Başlangıç: `0bf0870`.

## Sonuç

- **Motor (`AdvisorKit`):** 25 deterministik kural. Aynı girdi her zaman aynı sonucu verir; ağ, model, yeni servis veya arka plan taraması yok. Eski "Açıklamalar" motorunun yerini aldı, böylece iki motor çelişemez.
- **Öneriler ekranı:** öncelik ve kategori filtreleri; her kartta kanıt, beklenen fayda, sınırlar ve hedef ekrana giden düğme. Genel Bakış ilk üç öneriyi gösterir. EN/TR.
- **CLI:** `loadvian recommendations [--json] [--socket <yol>]`, salt okunur. Yeni MCP aracı yok (M12).
- Ayrıntı: `docs/resource-advisor.md`.

## Güvenlik sınırları

- Öneri yalnızca yönlendirir; onay, ayırma ve yürütme kapıları değişmedi. Release derlemesinde temizlik kapalı.
- Eski, eksik veya gelecek tarihli veri öneri üretmez, "Bilinmeyenler" altında görünür. Ölçüm yoksa "sağlıklı" denmez.
- RAM kazancı veya puan üretilmez. Tek sayısal fayda, taramadan gelen üst sınırdır ve tahmin olarak işaretlenir.
- Yapay zekâ verileri ve diğer korunan veriler temizlik adayı olamaz. Yaş, kullanılmama kanıtı sayılmaz.

## Test kanıtları

| Kapsam | Sonuç |
|---|---|
| `AdvisorKitTests` (kurallar, yineleme, eski/kısmi veri, sağlıklı durum, lease ve kuyruk, bilinmeyen sürüm, kapalı kapılar, korunan veri, ölçüm/tahmin) | 24 test, 0 hata |
| `SRMAppCoreTests` (EN/TR metinler, yönlendirme) | 92 test, 0 hata |
| `SRMCLITests` (servissiz ve taramasız çalışma, dosya yazmama, eski tarama) | 147 test, 0 hata, 5 atlanan |
| Release derlemesi | Başarılı |

Son küçük değişiklikten (en çok bellek kullanan program) sonra `AdvisorKitTests` ile ilgili CLI ve metin testleri yeniden çalıştırıldı, diğerleri tekrarlanmadı. Bütün paketin tam testi çalıştırılmadı; servis, depo ve IPC kodu değişmedi.

Ekran, sentetik verilerle ekran dışında EN ve TR çizdirilip gözle kontrol edildi. Çalışan uygulamada düğmelere elle basılmadı (V-2701, M14).

## Gerçek Mac'ten salt okunur örnek

Kurulu servise bağlanılmadı, disk taraması ve simülatör başlatılmadı. Kayıtlı tarama 11 günlük olduğu için temizlik önerisi üretilmedi. Komut yaklaşık 2 saniye sürdü.

```text
Something needs your attention. Start with the first recommendation.

1. [High] Memory is under pressure  (memory.pressure)
   macOS is reclaiming memory. New builds and simulators make the Mac slower until this passes.
   - Memory pressure: High [Measured]
   - Memory written to disk: 0 bytes/s [Measured]
   - Swap in use: 7,39 GB [Measured]
   - Most memory: Cursor [Measured]
   - Its memory: 5,6 GB [Measured]
   Expected benefit: Less load on memory
   Evidence: Well supported; observed 2026-12-23T15:38:15Z
   Keep in mind: Loadvian cannot predict how much this helps.
   Review running programs (Can be done now): loadvian host top

2. [Low] A simulator system version has no simulator  (simulators.runtime_without_device)
   No simulator on this Mac uses it. A project can still need it.
   - System versions: 1 [Measured]
   - Size: 8,49 GB [Reported by Xcode]
   About: iOS 26.5 (23F73)
   Expected benefit: Free space; the amount is not known
   Evidence: Partly supported; observed 2026-12-23T15:38:15Z
   Keep in mind: A project can still need this system version. Loadvian did not measure the size itself.
   Review simulators (For review only): loadvian storage runtimes
     Loadvian does not do this itself.

3. [Low] Some AI tool versions are not verified  (compatibility.ai_provider)
   Their storage was not checked with these versions. Loadvian treats unknown data as protected.
   - Tools: 5 [Measured]
   About: Claude Code CLI, Claude Desktop 19.56994.1, Codex CLI 0.180.0-alpha.5, Codex Desktop 26.1218.42203, Cursor IDE 3.35.19
   Expected benefit: You see what was verified
   Evidence: Well supported; observed 2026-12-23T15:38:15Z
   Keep in mind: Not verified with the installed version.
   Review compatibility (Can be done now): loadvian storage ai providers

Not known:
- The background service is not connected: reservations, queue and requests are not known. loadvian daemon status
- The storage scan is too old for recommendations. Observed 2026-12-11T22:55:26Z. Not possible now: Only while memory pressure is normal.
- AI tool storage was not measured yet. Not possible now: Only while memory pressure is normal.

Advice only. Nothing was changed.
```

## Sentetik örnek

Yüksek bellek baskısı, iki çalışan simülatör ve demo depolama verisi:

1. **Yüksek · Bellek baskı altında:** simülatörleri inceleme. "Birden fazla simülatör çalışıyor" önerisini de kapsar; ayrı kart çıkmaz.
2. **Düşük · Temizlenebilecek build çıktısı var:** en fazla 5,2 GB (tahmin). Yalnızca inceleme: "Bu sürüm hiçbir şey silemez."

## Kalan sınırlar

- CLI bir saniye arayla iki okuma yapar; CPU ve swap yorumlarının kanıtı bu yüzden "zayıf" olarak işaretlenir. Uygulamada sabitlenen simülatörleri bilmez.
- 10 GB, 1 GB ve 90 gün eşikleri seçilmiş değerlerdir, kalibre edilmedi. Baskı, swap, CPU ve disk eşikleri politika motorundan gelir.
- Performans iyileştirme iddiası yoktur; ölçülmedi.

## Teknik kabul önerisi

**CONDITIONAL GO** (geliştirme sürümü). Koşul: bağımsız Codex doğrulaması. V-2701 M14 kabulüne kalır. M9, M10 ve TD-M10-02 koşulları değişmedi. M12 başlamadı.
