# Faz 01 Raporu — Core Foundation & Simulator Discovery

> **Kabul kaydı:** Faz 01, Product Owner (Onur) tarafından 2026-12-09 tarihinde kabul edildi ("onay veriyorum", 15:27 UTC). Faz 02 GO aynı gün verildi. Faz 01 commit'i: `3c3d242`.

Tarih: 2026-12-09 · Referans host: MacBook Pro M4 (Mac16,1), 16 GB, macOS 27.2.1 (26B131), Xcode 27.2 (27B52), Swift 6.4.2

## 1. Karar

**READY WITH EXPLICIT LIMITATIONS.** Salt okunur Swift temeli, simülatör keşfi, host teşhisi ve
geliştirici CLI'ı Mac üzerinde derlendi ve test edildi (77/77 Swift testi, 73/73 benchmark fixture
testi). Sınırlamalar §17'de: S-01 boot edilmiş cihaz olmadığı için gözlemlenemedi, tüm ölçümler WARN
basıncı altında alındı, macOS 26 test edilmedi.

## 2. Okunan ve uzlaştırılan girdiler

CLAUDE.md, AGENTS.md, architecture, decision-log, roadmap, open-questions, Faz 00 ve 00-A raporları
okundu. Faz 00 araştırması ve 00-A fixture doğrulaması tekrar edilmedi; benchmark testleri yalnızca
script ve fixture'lar değiştiği için yeniden koşuldu.

## 3. Git

- Klasörde repo yoktu. `git init -b main`; `.gitignore` genişletildi (`.build/`, `.swiftpm/`,
  `DerivedData/`, `xcuserdata/`, `benchmarks/results|state/`, `private/`, `tmp/`, `diagnostics/`,
  `spikes/phase-01/out/`).
- Commit öncesi `docs/host-environment.md` içindeki mutlak kullanıcı yolu `~/…` olarak temizlendi;
  staged dosyalarda mutlak kullanıcı yolu taraması (`git grep --cached`) → temiz.
- Baseline commit `51773b9` (Faz 00 + 00-A, 50 dosya). Otomatik izin sınıflandırıcısı commit'i
  bir kez engelledi; Onur'un karar kartındaki onayıyla atıldı.
- Faz 01 değişiklikleri ayrı bir yerel commit olarak kaydedildi. Remote yok, push yok.

## 4. Swift paketi

`Package.swift`: swift-tools 6.0, Swift 6 dil modu (strict concurrency), `platforms: macOS 26`,
**üçüncü parti bağımlılık yok** (D-024).

| Hedef | İçerik |
|---|---|
| `SRMCore` | Modeller, `Measured<T>`, `DiagnosticError`/kodlar, sanitizer, saat (wall + monotonic), subprocess runner |
| `SimulatorKit` | `KnownCommand` izin listesi, `simctl list -j` ayrıştırıcı, `SimulatorDiscovery`, `XcodeLocator` |
| `ResourceKit` | `HostProbe` (sysctl, `host_statistics64`, volume değerleri), `HostCollector` |
| `SRMCLI` + `srm` | Komut ayrıştırma, JSON zarfı, çıkış kodları; ince executable |
| `HostIntelKit` | **Oluşturulmadı**: Faz 01 spike'ları paket hedefi gerektirmedi (S-04 throwaway probe ile yapıldı) |

Force unwrap / `try!` yok; tüm dış bağımlılıklar (`CommandRunner`, `HostProbe`, `SRMClock`,
`CLIDependencies`) enjekte ediliyor; ürün/CLI adı `SRMIdentity` içinde tek yerde.

## 5. Güvenli subprocess altyapısı (D-026)

- Yalnızca argv dizisi, mutlak yol, shell yok; `CommandSpec` init'i `package` erişimli → CLI girdisi
  komuta dönüşemez. Çalıştırılabilen komutlar: `simctl list -j`, `xcode-select -p`,
  `xcodebuild -version`. `simctl bootstatus` bilinçli olarak yok.
- stdout/stderr eşzamanlı boşaltılıyor; akış başına sınır, aşan kısım okunup atılıyor ve
  `truncated` işaretleniyor.
- Zaman aşımı ve Swift task iptali yalnızca runner'ın başlattığı çocuğa SIGTERM, grace sonrası hâlâ
  aynı çocuksa SIGKILL. Torunlar sinyallenmez; pipe'ı tutan torun için EOF grace ile kilitlenme yok.
- Hata türleri ayrı: spawn hatası, timeout, iptal, sıfırdan farklı çıkış (sonuç), geçersiz/boş/kesik çıktı.
- Çocuk ortamı izin listesiyle (HOME, USER, LOGNAME, TMPDIR, DEVELOPER_DIR + sabit PATH, LC_ALL=C);
  ortam değişkenleri hiçbir yerde loglanmıyor. stderr parçaları sanitize ediliyor (home → `~`,
  `/Users/<ad>` → `/Users/USER`, kontrol/ANSI karakterleri silinir, uzunluk sınırı).
- Bilinen not: `simctl list`, CoreSimulatorService çalışmıyorsa launchd tarafından başlatılmasına
  yol açabilir; cihaz boot etmez (docs/cli.md).

## 6. Domain modelleri

HostEnvironment, XcodeEnvironment, SimulatorRuntime, SimulatorDeviceType, SimulatorDevice,
SimulatorInventory, DeviceState, AvailabilityState, ResourceSnapshot, MemoryPressureState,
MeasurementValidity, AttributionConfidence, DiagnosticError. Hepsi `Codable` + `Sendable`.
Birimler alanda (`unit`), bilinmeyen değer `nil` + `validity` (asla 0), tanınmayan durum/kodlar
`unrecognized(raw)` olarak korunuyor, her ölçüm `raw`/`derived` etiketli, zaman damgaları wall clock +
`CLOCK_MONOTONIC_RAW`. Basınç: 1/2/4 dışı her değer `unknown`.

## 7. Simülatör keşfi

Tek `simctl list -j` çağrısı, polling yok, CoreSimulator dosyalarına erişim yok, private framework
yok. Hata sınıfları: Xcode yok, yanlış developer dir, yalnızca Command Line Tools, servis yok,
boş/bozuk JSON, kesik çıktı, timeout, iptal. Toleranslı ayrıştırma: bilinmeyen alanlar yok sayılır,
eksik opsiyonel alanlar `nil`, okunamayan kayıt atlanıp `issue` olarak raporlanır (partial),
geçersiz UDID ve tekrarlar raporlanır, sıralama deterministik. Canlı host: 2 runtime, 133 cihaz tipi,
20 cihaz (hepsi Shutdown) — kayıtlı fixture ile birebir.

## 8. Host teşhisi

Mimari, model, macOS sürüm/build, fiziksel bellek, CPU (mantıksal/fiziksel/P/E), Rosetta, Xcode
sürümü, kernel basınç seviyesi, swap doluluğu, `host_statistics64` sayaçları (ham), compressor ve
wired bayt (türetilmiş), home volume kapasitesi. Yalnızca native API; recursive tarama yok, polling
yok, politika yok, "available memory" rakamı yok, süreç toplamı sistem kullanımı olarak sunulmuyor.

## 9. Geliştirici CLI

`srm --help | --version | status | devices list | runtimes list | resources snapshot`, hepsi
`--json` destekli. JSON zarfı `schemaVersion: 1`, stdout'ta tek doküman, hatalar ayrıca stderr'de,
ANSI yok. Çıkış kodları 0/1/64/65/69/70/75/130 (docs/cli.md, D-028). Global kurulum yapılmadı.

Canlı çıktı özeti (Mac, salt okunur):

| Komut | Sonuç | Çıkış |
|---|---|---|
| `--version` | `srm 0.1.0-dev+phase01` | 0 |
| `status` | Mac16,1 arm64, macOS 27.2.1, 16 GB; Xcode 27.2 (27B52); 20 cihaz Shutdown, 2 runtime; basınç warning | 0 |
| `runtimes list` | iOS 26.5 (9 cihaz), iOS 27.2 (11 cihaz) | 0 |
| `devices list --json` | schemaVersion 1, ok true, 20 cihaz | 0 |
| `resources snapshot` | basınç warning (raw 2), compressor 6,91 GB, wired 3,51 GB, 4P+6E, ~ volume 83,8 / 494,4 GB boş | 0 |
| `bogus` | `srm: error: usage: unknown command 'bogus'` | 64 |

## 10. Testler

Bellek basıncı her adımdan önce kontrol edildi (WARN); build ve testler `-j 2`, 2 worker ile koşuldu.

| Hedef | Test | Sonuç |
|---|---|---|
| SRMCoreTests | 26 | geçti |
| SimulatorKitTests | 28 | geçti |
| SRMCLITests | 14 | geçti |
| ResourceKitTests | 9 | geçti |
| **Toplam** | **77** | **0 hata** |
| benchmarks/tests/run_tests.sh (bash 3.2, BSD awk) | 73 | 0 hata |

Kapsam: normal envanter, çoklu runtime, karışık/bilinmeyen durumlar, eksik opsiyonel alanlar,
bilinmeyen alanlar, bozuk/boş JSON, geçersiz UDID, tekrarlar, unavailable runtime/cihaz, Xcode yok,
yalnızca CLT, servis yok, komut hataları, timeout (TERM'i yok sayan çocuk dahil), iptal (başlamadan
önce dahil), sınırlı çıktı, eşzamanlı stdout/stderr (20 000 satır), ortam izin listesi, bilinmeyen
basınç, eksik ölçümler, Codable round-trip, deterministik sıralama, JSON CLI çıktısı, çıkış kodları,
salt okunur canlı host smoke testi. Mac'te iki test-kodu düzeltmesi gerekti: `NSLock.lock()` async
bağlamda kullanılamıyor (macOS 27.2 SDK) → `withLock`; `reversed()` sonucu JSONSerialization'a
verilemiyor → `Array(...)`. Üretim kodu ilk denemede derlendi ve değişmedi.

## 11. Spike sonuçları (ayrıntı: docs/spikes/phase-01-engineering-spikes.md)

| Spike | Sonuç |
|---|---|
| S-01 UDID → launchd_sim | **Blocked/deferred** (boot edilmiş cihaz yok; boot yasak) |
| S-02 simctl gecikmesi | Partially verified: 186–236 ms, n=3 (WARN nedeniyle azaltıldı); FSEvents deferred |
| S-03 proc_pid_rusage | Verified: aynı kullanıcı 538/538 okunur; diğer kullanıcı 196 denied; tarama 5,65 ms |
| S-04 host-wide gruplama | Partially verified: uygulama paketleri yolla gruplanıyor; `node` altındaki CLI ajanları (27 süreç, ~2,15 GB) yolla atfedilemiyor (Q-021) |
| S-05 basınç sinyalleri | Partially verified: sysctl 27 µs; DispatchSource başlangıç olayı vermiyor (D-027) |
| S-06 socket activation | Partially verified (yalnızca masa başı): `Sockets` + `launch_activate_socket` SDK'da mevcut |
| S-07 kayıtlı fixture'lar | Verified: temizlenmiş gerçek çıktılar eklendi, parser'lar geçiyor |
| S-08 DerivedData kimliği | Partially verified: 4/4 proje dizininde geçerli `WorkspacePath` |

## 12. Benchmark recovery düzeltmesi (R-001 kenar durumu, D-029)

`recover_benchmarks.sh` artık `intent` satırı + isim eşleşmesini (tekil olsa bile) sahiplik saymıyor:
cihaz `UNCERTAIN` raporlanıyor, `--i-approve` ile journal'a `uncertain` (sahiplik kaydı değil)
yazılıyor, asla kapatılmıyor/silinmiyor; çözüm gelecekte UDID bazlı açık yetkilendirme gerektiriyor.
3 yeni test eklendi. Canlı benchmark, simülatör oluşturma veya silme yapılmadı. Nötr örnek uygulama
planı değişmedi (Q-011); Chessaro/HayırMatik kaynakları hiçbir artefakta girmedi.

## 13. S-07 kayıtlı fixture'lar

`benchmarks/tests/fixtures/recorded/` (vm_stat, swapusage, 3 diskli iostat, top, pid/ppid/rss) ve
`Tests/SimulatorKitTests/Fixtures/recorded-simctl-list.json` (20 UDID sahte UDID ile, `/Users/<ad>` →
`/Users/USER`). Kaynak ve temizleme `PROVENANCE.md`'de. Ham çıktılar `spikes/phase-01/out/`
altında, git dışında (istersen silebilirsin; ben silmedim).

## 14. Karar uzlaştırması (D-013 … D-023)

- **D-013** (tek Unix socket, XPC ertelendi) ve **D-014** (Apple silicon, macOS 26+, Xcode 26/27
  hedef, yalnızca test edilen kombinasyonlar) brief'teki onaylı yönlerle birebir → **Approved**.
- **D-025** (yeni): gelecekte tek per-user daemon, SQLite WAL, TCP/telemetri/root/dış API yok →
  Approved (yön), Faz 01'de uygulanmadı.
- **D-015 … D-023** içerik olarak brief'te birebir onaylanmadı → **Proposed** kaldı. D-017 ile
  brief uyumlu: TTY onayı tek başına güvenilir değil, yıkıcı özellikler kapalı, token uygulanmadı.
- **D-002**'nin `swift-argument-parser` kısmı D-024 ile revize (bağımlılık yok; ekleme onay ister, Q-022).
- Yeni öneriler: D-024, D-026, D-027, D-028, D-029. Yeni açık sorular: Q-021, Q-022, Q-023.

## 15. Yapılmayanlar (yasak kapsam)

Daemon, LaunchAgent, SQLite, IPC sunucusu, MCP, SwiftUI, menü çubuğu, leasing, build zamanlama,
admission yürütme, simülatör boot/shutdown/create/erase/clone/delete, runtime kurma/kaldırma, SimSlim,
cache temizliği, süreç sonlandırma, diğer Onemsoft projelerinde değişiklik, remote repo, push,
lisans/ödeme. Hiçbir simülatör başlatılmadı; oturum sonunda boot edilmiş cihaz 0. Klasör dışında
yalnızca `/tmp/srm-phase01-probe` (throwaway binary) ve SwiftPM'in kendi önbellekleri oluştu.

## 16. Performans (ölçülen, tahmin değil)

- `srm devices list --json`: 0,09 s gerçek süre, en yüksek RSS 14,7 MB (tek ölçüm, WARN basıncında).
- `simctl list -j`: 186–236 ms (n=3). sysctl basınç okuması 27 µs. Tüm süreç footprint taraması 5,65 ms.
- Bunlar tek örnek; dağılım veya overhead iddiası değildir (normal basınçta tekrar: Q-023).

## 17. Sınırlamalar ve riskler

1. S-01 gözlemlenmedi → simülatör bellek atfı Faz 02'de hâlâ `not_found` (Q-007).
2. Tüm ölçümler WARN basıncı ve ~%92 swap doluluğu altında; baseline değil.
3. Yalnızca macOS 27.2.1 + Xcode 27.2 test edildi; macOS 26 ve Xcode 26 desteği iddia edilmiyor (Q-015).
4. CLI ajanları (`node`) atfı için argüman okuma politikası gerekli (Q-021).
5. Runner torun süreçleri sinyallemiyor (yalnızca kendi çocuğu); timeout sonrası torun kendi kendine bitene kadar yaşayabilir.
6. `mach_host_self()` port referansı tek seferlik CLI için kabul edilebilir; daemon'da önbelleğe alınmalı.

## 18. Onay gerekenler ve sonraki adım

1. Faz 01 kapısının onayı.
2. S-01 için: simülatör zaten açıkken probe'u çalıştırma fırsatı ya da tek bir onaylı disposable boot.
3. Q-021 (node argümanları), Q-022 (argument-parser), Q-023 (normal basınçta ölçüm penceresi).
4. Faz 02 (Resource Intelligence & SimSlim, farklılaşma kontrol noktası) için başlama onayı;
   SimSlim kurulumu ayrıca Q-005 onayı ister.
