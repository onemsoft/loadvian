# M9 — Active Simulator Optimization: Final Rapor

Tarih: 2026-12-23 · Dal: `claude/project-thread-qy6ebx` (yerel, push yok) · Taban: `e53cf5c` · Kararlar: D-215–D-219

**Öneri: CONDITIONAL GO.** Optimizasyon, geri yükleme ve kurtarma uygulandı ve taklit araçlarla test edildi. Gerçek bir simülatörde henüz çalıştırılmadı: bu Mac'teki tek runtime, bu iş için yasak olan iOS 27.2.

## 1. Mühendislik standardı

- `CLAUDE.md` tek kural kaynağı oldu: güncel durum, kesin sınırlar, mimari kurallar, risk tablosu. Eski faz anlatımı çıkarıldı; geçmiş karar kaydı, yol haritası ve faz raporlarında duruyor. `AGENTS.md` kısa denetçi girişi oldu.
- Push koruması: `scripts/guardrails/`. Yalnız PO'nun kabul ettiği commit ve ataları gönderilebilir. Secret, imza dosyası, `private/`, veritabanı ve build çıktısı içeren commit engellenir. **Henüz kurulu değil;** kabulde PO `scripts/guardrails/install.sh <SHA>` ile kurar.
- HayırMatik'in içerik, lisans, PostgreSQL ve iOS kuralları taşınmadı.

## 2. Başlangıç durumu

- Taban `e53cf5c`; rc2 kaynağı `be978f5` onun atası. Schema 6, IPC 6. Kurulu uygulama 1.2.0 bildiriyor; paket özeti yeniden doğrulanmadı.
- Commit edilmemiş D-214 doküman değişiklikleri vardı; korunup ayrı commit yapıldı (`44a1611`).

## 3. SimSlim ve mimari

- MIT lisanslı, etkin geliştirilen bir araç. Simülatör içindeki izin listeli servisleri `launchctl` ile kapatır; root veya Full Disk Access istemez. Kurulu sürüm 0.16.0, güncel sürüm 0.18.1.
- SimSlim'in `off` komutu önceki duruma değil Apple standardına döner. Önceki duruma dönüşü Loadvian sağlar.
- Seçim: isteğe bağlı harici adapter. Loadvian onay, koordinasyon, önceki durum kaydı, geri okuma, kurtarma ve ölçümü üstlenir.

## 4. Uygulanan özellikler

- Simülatör ayrıntılarında durum, kapalı gruplar, anlık bellek, **Optimize Et**, **Geri Yükle** ve **Sonucu Denetle** (EN/TR).
- İki profil (Dengeli, En yüksek), çalışmayacak işlevlerin listesi ve grup bazında açık tutma.
- CLI: `loadvian optimize profiles | status | preview | apply | restore | recover`.
- Önce/sonra RAM: beş okumanın ortancası, ± belirsizlik, "karşılaştırılabilir" veya "yalnızca fikir verir" ayrımı.

## 5. Güvenlik, geri dönüş ve koordinasyon

- Tek motor korunur: servis simülatörü ayırır, işlemi istemci yürütür (IPC 7, schema değişmedi). Aktif lease, test, build veya simülatörü kullanan başka bir süreç varsa işlem başlamaz; işlem sürerken lease verilmez.
- Onay, ekrandaki önizlemeye bağlıdır; durum değiştiyse işlem reddedilir. Yalnız uygulama ve terminalde kod yazılan CLI kabul edilir; MCP ile yapılamaz.
- Önceki durum, araç çalışmadan önce diske yazılır. Sonuç aracın beyanından değil simülatörden okunur.
- Kesinti ve zaman aşımında simülatör ayrılmış kalır; kurtarma gerçek durumu okuyup serbest bırakır.
- iOS 18.5–27 ve SimSlim 0.16.x dışında optimizasyon reddedilir. Geri yükleme 0.18.x'e kadar açıktır.

## 6. Testler

| Kontrol | Sonuç |
|---|---|
| Tam tur (727 test, bir kez) | 725 geçti, 2 kaldı. Kalan ikisi IPC 7'yi "desteklenmeyen sürüm" sayan eski beklentilerdi; 8'e taşındı |
| Düzeltme sonrası hedefli tur | 199 test geçti (düzeltilen ikisi dahil). Tam tur yinelenmedi |
| Uçtan uca | Geçici klasördeki gerçek servis ve soket, taklit simülatör ve araçla: optimize, kesinti, servis yeniden başlatma, kurtarma, geri yükleme |
| Push korumasının kendi testi | 14 senaryo geçti |

Çalıştırılmadı: gerçek simülatör, benchmark, imzalı paket. Testler taklit SimSlim çıktısı kullandı. Bellek düzeyi testler sırasında "uyarı" idi.

**Gerçek ölçüm yok.** SimSlim'in yayımladığı kazançlar Loadvian sonucu olarak sunulmadı.

## 7. Kalan riskler ve borçlar

| Konu | Durum |
|---|---|
| V-2501 Gerçek simülatörde optimize, ölçüm, geri yükleme, kesinti | **Açık; yayın koşulu** |
| V-2502 Mac yeniden başlatılınca ayarların silinmesi | Açık; arayüz durumu "Artık optimize değil" olarak gösterir |
| V-2503 Açık bir işlem varken rc2'ye dönüş | Açık; önce kurtarma yapılmalı |
| TD-M9-01 SimSlim 0.18.x ile optimizasyon | Ertelendi; araç güncellenirse yalnız geri yükleme çalışır |
| TD-M9-02 Başladıktan sonra Loadvian dışında açılan işler engellenemez | Bilinen sınır |
| Push koruması | Yerel güvenlik ağıdır; `--no-verify` ile aşılabilir |

## 8. PO'dan beklenenler

1. Codex denetimi için kaynak SHA: bu raporun teslim mesajındaki commit.
2. V-2501 için test hedefi: iOS 27.2 dışında bir runtime'da tek kullanımlık simülatör ya da 27.2 üzerinde tek kullanımlık simülatör izni.
