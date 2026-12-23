# M10 — Kayıt Saklama Düzeltmesi: Rapor

Tarih: 2026-12-23 · Dal: `claude/project-thread-qy6ebx` (yerel, push yok) · Karar: D-257

**Nihai kaynak SHA:** `8f39b1be7bf54ec715a9f150406556c58184473b`. Bu raporu içeren sonraki commit yalnızca belge değiştirir. Başlangıç: `3c680ee`.

## Değişen

- Kayıt ve manifest budaması koddan tamamen kaldırıldı. Loadvian'da bunları silen bir yol yok; 200 kayıt sınırı da yok.
- Kayıt klasörüne 512 MB bütçe kondu. Bütçe dolarsa veya boyut okunamazsa yeni temizlik, hiçbir şey değişmeden `journal_budget_exceeded` ile reddedilir. Bütçe, manifestin gerçek boyutuyla bir kez daha denetlenir.
- Önceki işlemler için `recover`, `verify` ve `finish` çalışmaya devam eder.
- Güvenli saklama yönetimi TD-M10-02 olarak backlog'a alındı (P1, M14 öncesi).

## Hedefli testler

İlgili test sınıfları: 83 test, 0 hata. Tam test ve fiziksel deneme tekrarlanmadı.

| Durum | Test |
|---|---|
| 220'den fazla kayıtla beş kesinti noktası, servis yeniden başlatma, ikişer kurtarma: hiçbir dosya kaybolmuyor, kurtarma hiçbir şey silmiyor | `testNothingOfALongHistoryIsDroppedByAnInterruptedFinish` |
| Uzun geçmişte aynı anda iki `finish` ve bir `recover`, ardından servis yeniden başlatma: silme bir kez yapılıyor, bütün kayıtlar duruyor | `testConcurrentFinishesKeepEveryRecord` |
| Bütçe dolu: yeni temizlik reddediliyor, kayıtlar aynı kalıyor, eski işlem tamamlanabiliyor | `testAFullBudgetRefusesANewCleanupAndKeepsEverything` |

Release derlemesi temizliği `feature_disabled` ile reddediyor ve taşıma çağrısını içermiyor.

## Kalan sınırlar

- Kayıtlar ve dosya adlarını içeren manifestler birikir (0600, yalnızca yerelde). Bütçe dolarsa yeni temizlik, TD-M10-02 çözülene kadar durur.
- Aynı anda başlayan iki işlem bütçeyi birer manifest kadar aşabilir.
- `finish` bütçeye bağlı değildir ve küçük bir kayıt ekler.

Teknik kabul önerisi: CONDITIONAL GO, koşul Codex doğrulaması. Üretime dokunulmadı; push veya yayın yapılmadı; M11 başlamadı.
