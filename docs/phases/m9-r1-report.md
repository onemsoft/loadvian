# M9-R1 — Hedefli Kabul Düzeltmeleri: Rapor

Tarih: 2026-12-23 · Dal: `claude/project-thread-qy6ebx` (yerel, push yok) · Denetlenen: `5d4ac91` · Kararlar: D-220–D-226

**Öneri: CONDITIONAL GO.** Yedi bulgu kapatıldı ve hedefli testlerle doğrulandı. Koşullar: Codex yeniden doğrulaması ve yayından önce V-2501 (gerçek simülatör).

Codex raporunun tam metni çalışma ortamında bulunamadı. Çalışma, görevdeki bulgu tanımlarına ve kaynak incelemesine dayanır. "Dört daemon testi" de bu nedenle benim eşleştirmemdir.

## 1. Bulgular

| Bulgu | Durum | Çözüm | Kanıt |
|---|---|---|---|
| H-01 | CLOSED | Yalnız SHA-256 özeti ve katalog özeti doğrulanmış SimSlim 0.16.0 çalışır; tanımak için bile başka dosya çalıştırılmaz. Loadvian kendi özel kopyasını kullanır ve her başlatmadan hemen önce yeniden doğrular. Aynı kimlik önizleme, onay, ayırma ve kayıtta taşınır | Gerçek dosyalarla: onaydan sonra değiştirilen dosya ve bozulan kopya çalışmadı |
| H-02 | CLOSED | Özgün durumun bütün servis ayarları kaydedilir. Kayıt yoksa, okunamıyorsa veya başka araca aitse işlem reddedilir; Apple standardına dönüş kaldırıldı. Kayıt, doğrulanmış geri yükleme ve ayırmanın bitişi onaylandıktan sonra silinir | Kısmi, dışarıdan bozulan ve onaylanmayan geri yüklemeler |
| H-03 | CLOSED | Kurtarma: devral → oku → diske kalıcı yaz → serbest bırak. Servisin işlem kaydı okunamazsa bütün simülatörler engellenir | Her kayıt adımında hata enjeksiyonu; devralma sonrası çökme ve servis yeniden başlatma |
| H-04 | CLOSED | Okunamayan süreç "boşta" sayılmaz. `booted`, `all`, ad veya seçicisiz komutlar iş sayılır. Son denetim araç başlamadan hemen önce yapılır | 28 komut satırı örneği; bu Mac'te 40/40 gerçek tarama sonuç verdi |
| H-05 | CLOSED | Çözülmemiş işlem varken depo eski sürümlere kapanır (`user_version` 7); işlem çözülünce açılır. `loadvian optimize downgrade-check` eklendi | Kurulu RC2 ikilisi, yalıtılmış depo (aşağıda) |
| M-01 | CLOSED | Eksik okuma, farklı çalışma süresi veya farklı uygulama sayısı varsa fark gösterilmez, nedeni gösterilir | Her engel için iki yönlü test |
| M-02 | CLOSED | Uzak izleme ref'leri hiçbir commit'i kapsam dışı bırakmaz; yeni ref bütün geçmişi tarar; sığ klon reddedilir | Yeni senaryo eski korumada başarısız, yenisinde başarılı |

## 2. Testler

| Kontrol | Sonuç |
|---|---|
| Hedefli tur 1 (değişen modüllerin ilgili testleri) | 314 test: 313 geçti, 1 kaldı. Kalan, yeni testteki yanlış beklentimdi (sistem uygulaması da sayılıyor); düzeltildi ve geçti |
| Hedefli tur 2 (daemon, CLI, MCP, IPC, uygulama ve süreç testleri) | 380 test geçti (tur 1 ile kısmen örtüşür) |
| Dört daemon testi (gerçek Unix soketi, geçici klasör) | Geçti: `testOptimizationHoldsComeOnlyFromLoadvianItself`, `testOptimizationAndCoordinatedWorkExcludeEachOther`, `testInterruptedOptimizationSurvivesARestartUntilReconciled`, `testWholeOperationThroughARunningDaemon` |
| Push korumasının kendi testi | 19 push senaryosu ve sığ klon geçti |

Tam test turu yinelenmedi. İki turda çalışmayan modüller bu pakette değişmedi.

**RC2 denemesi** (`/Applications` içindeki ikili değiştirilmeden, yalnız geçici test deposunda):

| Depo | RC2 davranışı |
|---|---|
| Çözülmemiş işlem var, koruma yok (denetlenen M9) | Normal başladı: bulgu doğrulandı |
| Aynı işlem, yeni koruma | `unsupported_schema`, kurtarma modu; dosya değişmedi |
| İşlem çözüldükten sonra | Normal başladı |

## 3. Kalan sınırlar

- **V-2501 açık:** gerçek simülatörde optimize, ölçüm, geri yükleme ve kesinti denenmedi. SimSlim testlerde taklit edildi; gerçek dosyanın yalnız kimliği doğrulandı.
- Loadvian kullanmayan araçlar atomik olarak koordine edilemez. Son denetimden sonra başlayan iş engellenemez.
- Aynı kullanıcının Loadvian dosyalarını son denetim ile başlatma arasında kasıtlı değiştiren bir süreci kapsam dışıdır.
- Geri yükleme sonrası bazı servislerde SimSlim'in yazdığı açık "etkin" ayarı kalır. Etkisi aynıdır; sayısı raporlanır.
- Kaydı kaybolmuş kesintili işlem yalnız simülatör silinince kapanır.
- Eski bir depo yedeğini geri koymak sürüm korumasını atlar; önce `downgrade-check` gerekir.
- Uzun süredir açık bir simülatörde önce/sonra karşılaştırması artık gösterilmez.
- SimSlim güncellenirse optimizasyon durur, geri yükleme saklanan kopyayla sürer (TD-M9-01).
- Push koruması bu klonda kurulu değildir ve `--no-verify` ile aşılabilir.

## 4. Korunanlar

Kurulu RC2, üretim deposu, yedekler ve geri dönüş dosyaları değiştirilmedi. Hiçbir simülatör açılmadı veya değiştirilmedi. Push, merge, tag, kurulum ve yayın yapılmadı. M10 başlamadı.
