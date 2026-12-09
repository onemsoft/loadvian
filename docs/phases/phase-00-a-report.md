# Phase 00-A Raporu — Mimari İnceleme ve Çalışma Alanı Kurulumu

Tarih: 9 Aralık 2026 · Durum: **Onay kapısında. Phase 01'e geçilmedi.**
Girdi: Artlim (ChatGPT) Phase 00 incelemesi, karar CONDITIONAL GO.
Etiketler: **[D]** doğrulandı, **[H]** hipotez (doğrulanmadı), **[Ö]** öneri.

## 1. Çalışma alanı kurulumu

- Normal izin mekanizmasıyla `~/Sites/htdocs/onemsoft-labs/simulator-resource-manager/` klasörüne yazma izni istendi ve onaylandı [D].
- Kopyalamadan önce ve hemen öncesinde hedef klasör iki kez listelendi. İkisinde de klasör **boştu**, üzerine yazılan veya etkilenen dosya olmadı [D].
- Klasörün dışındaki hiçbir Onemsoft projesine dokunulmadı. Git deposu oluşturulmadı, hiçbir şey yayınlanmadı, sudo kullanılmadı.
- Benchmark ve test scriptlerine çalıştırma izni (`chmod +x`) verildi. Bu, yalnızca yeni kopyalanan dosyaları etkiledi.

## 2. Aktarılan dosyalar

İlk aktarımda **49 dosya** gönderildi. Her dosya için SHA-256 hesaplandı ve kaynak ile hedefin manifest özetleri birebir aynı çıktı (`f05db29a…f55666`) [D]. Bu rapor eklendikten sonra klasördeki **50 dosyanın** tamamı yeniden karşılaştırıldı ve yine eşleşti [D]. Aktarım sırasında bir kez raporun eski sürümü yazıldı; checksum farkı bunu yakaladı, dosya yeniden yazıldı ve tekrar doğrulandı.

| Grup | Dosyalar |
|---|---|
| Kök | `README.md`, `CLAUDE.md`, `AGENTS.md`, `.gitignore` |
| Zorunlu dokümanlar (17) | `docs/product-vision.md`, `competitive-analysis.md`, `host-environment.md`, `technical-feasibility.md`, `architecture.md`, `resource-policy.md`, `storage-safety.md`, `simulator-leasing.md`, `simslim-integration.md`, `security-model.md`, `benchmark-plan.md`, `roadmap.md`, `product-backlog.md`, `decision-log.md`, `open-questions.md`, `phases/phase-00-report.md`, `phases/phase-00-a-report.md` |
| Yeni inceleme dokümanı | `docs/reviews/phase-00-artlim-review.md` |
| Benchmark | `benchmarks/README.md`, `approved-templates.txt` (boş), 7 script, 2 kütüphane, 4 awk parser |
| Testler | `benchmarks/tests/run_tests.sh`, 7 sahte binary, 5 fixture |

Phase 00'da istenen 19 dokümanın tamamı mevcut [D].

## 3. R-001 – R-014 çözüm matrisi

Ayrıntılar `docs/reviews/phase-00-artlim-review.md` dosyasında. Kısaltmalar: FT = fixture testi, DR = doküman incelemesi.

| ID | Konu | Önem | Çözüm | Doğrulama | Faz |
|---|---|---|---|---|---|
| R-001 | Benchmark güvenliği | Yüksek | Süre sınırlı simctl çağrıları, preflight, sürekli baskı izleme, trap'ler, idempotent temizlik, sahiplik günlüğü, kurtarma scripti | FT | 00-A (canlı doğrulama sonra) |
| R-002 | Bilinmeyen baskı | Yüksek | Okunamayan değer artık "unknown" sayılıyor ve tarama reddediliyor. Force bayrağı kaldırıldı. Tarama sırasında baskı artarsa iptal ediliyor | FT | 00-A |
| R-003 | Policy sırası | Yüksek | İstek türleri ayrıldı. Sert kapılar REUSE'dan önce geliyor. Kritik baskıda yalnızca CONTINUE geçiyor. Starvation-escape boot kaldırıldı | DR | 05 |
| R-004 | State bozulması | Yüksek | Degraded mode (salt gözlem, admission askıda), dosyalar korunuyor, cihazlar karantinaya alınıyor, açık kurtarma prosedürü | DR | 04 |
| R-005 | Yetkilendirme sınırı | Yüksek | Aynı kullanıcı izolasyonunun mümkün olmadığı açıkça yazıldı. Yıkıcı işlemler MCP'den ve etkileşimsiz CLI'dan yapılamıyor. Güvenilir onay yüzeyi olana kadar kapalı | DR | 04/06 |
| R-006 | Süreç eşleme | Orta | Spike S-01 tanımlandı. Güven seviyeleri belirlendi. Eşleme yoksa değer NA, asla 0 değil | FT | 01 |
| R-007 | DerivedData | Orta | Proje/worktree bazlı kalıcı kimlik, kimlik başına build kilidi, ajan izolasyonu opsiyonel | DR | 05 |
| R-008 | Ölçüm semantiği | Orta | `du` çıktısı "allocated" olarak düzeltildi. Beş ayrı alan tanımlandı | FT, DR | 00-A/03 |
| R-009 | Tek IPC | Düşük | Tüm istemciler için tek Unix socket kullanılacak. XPC ertelendi | DR | 04 |
| R-010 | Trash | Orta | Trash'e taşımak geri kazanılmış alan sayılmıyor. Trash asla otomatik boşaltılmıyor. simctl işlemleri geri alınamaz olarak etiketlendi | DR | 03 |
| R-011 | Ölçüm kalitesi | Orta | Monotonik zaman, gerçek aralık, CPU, swap/page hızları, disk I/O, eksik örnek takibi, birimler | FT | 00-A/01 |
| R-012 | Disposable cihaz | Yüksek | Açık device type ve runtime ile sıfırdan cihaz oluşturuluyor. Klonlama yalnızca onaylı şablondan. Sahiplik isim önekine değil, günlük kaydına dayanıyor | FT | 00-A |
| R-013 | Lease ve karantina | Yüksek | Lease süresi ile cihaz uygunluğu ayrıldı. Reconciling ve quarantined durumları eklendi. Kooperatif sınır belgelendi | DR | 04 |
| R-014 | Kaynak tahmini | Orta | Ana sinyal kernel bellek baskısı, ikincil sinyal swap-out hızı. Boş bellek ve swap doluluğu yalnızca bilgi amaçlı | DR | 01–02 |

## 4. Mimari revizyonları

- **Host-wide Resource Intelligence** artık açık bir ürün yeteneği. Claude, Codex, Cursor, Chrome, Brave ve diğer yüksek bellek kullanan uygulamalar, yönetilen ve yönetilmeyen simülatörler, build'ler, XCTest klonları, sıkıştırma ve swap gözlemleniyor. Uygulama bazında bellek dağılımı güven seviyesiyle birlikte gösteriliyor. Süreç toplamları host kullanımıyla eşit sayılmıyor. Hiçbir ilgisiz süreç sonlandırılmıyor (D-022).
- Tek kullanıcı başına daemon, SQLite WAL ve tüm istemciler için tek bir versiyonlu Unix socket. XPC ertelendi. TCP yok, root yok, telemetri yok (D-013).
- Yeni modüller: `HostIntelKit` (uygulama atfı) ve `RecoveryKit` (normal, degraded ve recovery modları).
- Platform: Apple Silicon, deployment target macOS 26+. Xcode 26/27 bir **hedef**, destek iddiası değil. Test edilen kombinasyonlar tablosu ayrı tutuluyor. Şu an test edilen tek ortam macOS 27.2.1 + Xcode 27.2 ve orada da yalnızca ortam keşfi yapıldı (D-014).
- Policy: istek türlerine göre çalışan yeni değerlendirme sırası (D-015). DerivedData kimliği (D-016). Lease ile cihaz durumu ayrıldı (D-020).
- SimSlim opsiyonel harici provider olarak kalıyor. `watch` modu kullanılmayacak.

## 5. Güvenlik modeli revizyonları

- Aynı kullanıcıyla çalışan kötü niyetli bir süreç, Unix socket izinleriyle izole **edilemez**. Bu sınır dokümanda açıkça yazıldı.
- Değerlendirilen mekanizmalar: peer UID/PID/audit token, kod imzası kontrolü, oturuma bağlı yetki, mesaj boyutu/hız/süre limitleri, replay koruması, plan hash'ine bağlı tek kullanımlık onay token'ı, güvenilir onay yüzeyi.
- Kural: yıkıcı işlemler MCP'den veya etkileşimsiz CLI'dan yapılamaz. Yeniden bağlanmak hiçbir yetki devralmaz. **Güvenilir onay yüzeyi doğrulanana kadar yıkıcı özellikler kapalı kalacak** (D-017).
- Bozulma durumunda state otomatik silinmez. Dosyalar korunur ve sistem degraded moda geçer (D-019).
- Depolama: Trash ile kalıcı silme ayrıldı. Path traversal ve TOCTOU korumaları gözden geçirildi (D-018).

## 6. Benchmark script düzeltmeleri

- `scenario_single_sim.sh` baştan yazıldı:
  - `--i-approve` zorunlu, ayrıca `--dry-run` seçeneği var.
  - Sayısal parametreler aralık kontrolünden geçiyor, UDID katı biçimde doğrulanıyor.
  - Preflight: runtime ve device type mevcut olmalı, başka boot edilmiş cihaz olmamalı, disk eşiği karşılanmalı, 5 ardışık okumada baskı "normal" olmalı.
  - Sahiplik günlüğüne önce intent, sonra created kaydı yazılıyor.
  - Tüm simctl çağrıları süre sınırlı.
  - Watchdog, kritik baskıda veya 3 ardışık "unknown" okumada işlemi iptal ediyor.
  - Trap'ler var. Temizlik idempotent ve yalnızca sahiplik doğrulandıktan sonra yapılıyor.
- Yeni `recover_benchmarks.sh`: varsayılan olarak yalnızca rapor üretir, sadece sahipliği doğrulanan cihazları temizler.
- `storage_sizes.sh`: bilinmeyen baskıda çalışmayı reddediyor, force bayrağı yok, tarama sırasında baskıyı izliyor. Alanlar logical/allocated/private olarak ayrıldı.
- `sample_host.sh`: monotonik zaman, gerçek aralık, durum ve başarısız alt ölçümler, CPU, disk, tüm vm_stat sayaçları. Eksik değerler NA.
- `sim_footprint.sh`: atıf durumu ve güven seviyesi raporluyor, eşleşme yoksa NA döndürüyor.
- `summarize.py`: hızlar monotonik delta ile hesaplanıyor, eksik değerler sayılıyor.
- Parser'lar ayrı awk dosyalarına taşındı ve fixture'larla test ediliyor.
- Test kancaları (sahte binary'ler) yalnızca `SRM_BENCH_TEST_MODE=1` ile etkin.

## 7. Gerçek doğrulama sonuçları

| Kontrol | Ortam | Sonuç |
|---|---|---|
| `bash -n` (9 script) + `py_compile` | Linux, bash 5.2, mawk | Geçti [D] |
| Fixture testleri | Linux, bash 5.2, mawk | **66/66 geçti** [D] |
| Fixture testleri | macOS 27.2.1, bash 3.2.57, BSD awk 20200816, Python 3.9.6 | **66/66 geçti**, uyumsuzluk yok [D] |
| `bash -n` (9 script) | macOS, bash 3.2.57 | Geçti [D] |
| Test sonrası temizlik | macOS | Geride `results`/`state` dizini yok; boot edilmiş simülatör sayısı 0 [D] |
| Dosya bütünlüğü | Kaynak ve Mac | 49/49 SHA-256 eşleşti [D] |
| Simülatör oluşturma/boot/silme | — | **Hiç yapılmadı** |
| Canlı benchmark | — | **Hiç çalıştırılmadı** |
| Bağımlılık kurulumu, sudo, uzak repo | — | Yok |

Parser fixture'ları sentetik; macOS çıktı biçimi örnek alınarak hazırlandı. Gerçek host çıktısıyla doğrulama spike S-07'de yapılacak.

## 8. Kalan mühendislik riskleri

1. UDID ile `launchd_sim` eşlemesi hâlâ hipotez (S-01). Doğrulanması için zaten açık bir cihaz ya da onaylı bir disposable boot gerekiyor.
2. Benchmark scriptleri gerçek `simctl` ile hiç çalışmadı. Zamanlama, çıkış kodları ve çıktı biçimi doğrulanmadı.
3. Tüm eşikler hipotez: swap hızları, cooldown, snapshot yaşı, bekleme süresi.
4. Aynı kullanıcıyla çalışan süreçler state ve günlük dosyalarını değiştirebilir. Bu tespit edilebilir ama önlenemez.
5. Güvenilir onay yüzeyi yok. Bu yüzden yıkıcı özellikler ve warn baskıdaki kullanıcı onaylı kararlar şimdilik devre dışı.
6. macOS 26'yı test edecek bir ortam yok (Q-015).
7. launchd socket aktivasyonu ve Homebrew kurulumu doğrulanmadı (S-06).
8. Rekabet hızlı ilerliyor. Phase 02 kontrol noktası bu yüzden kritik.

## 9. Product Owner onayı bekleyen kararlar

1. Phase 00-A çıktılarının kabulü ve Phase 01'e geçiş.
2. Phase 01 kapsamı: yalnızca salt-okunur çekirdek, `SimulatorKit` ve S-01…S-08 spike'ları. Daemon, DB, IPC, MCP ve GUI kapsam dışı.
3. S-01 için yöntem: kullanıcının zaten açtığı bir cihazı gözlemlemek mi, yoksa onaylı tek bir disposable boot mu?
4. Güvenilir onay yüzeyi: Phase 06 GUI'si mi beklenecek, yoksa daha önce bir TTY akışı kabul edilecek mi (Q-016)?
5. Benchmark modları A ve B için zaman ve koşullar (Q-020). Public benchmark için nötr örnek uygulama seçimi (Q-011).
6. Kalıcı marka adı (Q-001). Hâlâ beklemede.
7. Önerilen kararlar D-013 … D-023.

## 10. Phase 01 hazırlık tavsiyesi

**Phase 01'e hazır, koşullu.** Kapsam yalnızca salt-okunur çekirdek ve spike'larla sınırlı kalmalı. S-01 ve S-07 sonuçları Phase 02'deki kaynak zekâsı tasarımını doğrudan etkileyeceği için önceliklendirilmeli. Simülatör boot gerektiren her adım ayrıca onaylanmalı.
