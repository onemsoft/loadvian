# Faz 02 Raporu — Resource Intelligence & SimSlim Integration

Tarih: 2026-12-09 · Referans host: MacBook Pro M4 (Mac16,1), 16 GB, macOS 27.2.1, Xcode 27.2, Swift 6.4.2 · Bellek basıncı tüm faz boyunca **WARN** (seviye 2), swap ~16,3/17 GB.

## 1. Yönetici özeti

**Karar: READY WITH EXPLICIT LIMITATIONS.**

Salt okunur, native ve düşük maliyetli kaynak zekâsı temeli tamamlandı: host metrikleri (bellek, swap, VM, CPU, load, disk I/O, hacim), geçerlilik/güven bilgisi taşıyan metrik sözleşmesi, deterministik oran hesapları (uyku/uyanma, reboot, sayaç sıfırlanması dahil), sınırlı ve çakışmasız adaptif örnekleyici, host genelinde uygulama atfı (Xcode, xcodebuild, XCTest, Claude Code, Claude Desktop, Codex, Cursor, Chrome, Brave, CoreSimulator, diğer uygulamalar), simülatör atfı ve salt okunur SimSlim provider'ı. Yeni CLI komutları: `resources watch`, `host top`, `devices resources`, `providers list`, `providers simslim status`. Mac'te 133 Swift testi geçti (son koşu §14).

Açık sınırlamalar: S-01 (simülatör UDID → `launchd_sim` eşlemesi) canlı doğrulanamadı (boot edilmiş cihaz yok); SimSlim kurulu değil (Q-005 onayı bekliyor); canlı benchmark yetkilendirilmedi; tüm ölçümler WARN basıncında. Rekabet kontrol noktası: **CONTINUE WITH REVISED POSITIONING** (Ramback host atfını zaten sunuyor).

## 2. Faz 01 temel uzlaştırması

- Git: `main`, Faz 01 commit'i `3c3d242`, kabul kaydı `docs/phases/phase-01-report.md` başında. Çalışma ağacı Faz 02 başında temizdi.
- S-01…S-08 tek tek gözden geçirildi: S-01 bloklu (cihaz yok) → Faz 02'de fixture + `partial` güvenle uygulandı; S-02 yalnızca n=3, WARN altında (Q-023 açık); S-03 (aynı kullanıcı rusage okunur, diğer kullanıcılar EPERM) atıf tasarımına girdi; S-04 (node süreçleri yol ile atanamaz) → Q-021 açık, ata zinciri kullanıldı; S-05 → D-027 korundu (sysctl her örnekte); S-06/S-08 bu fazın kapsamı dışında; S-07 fixture'ları korunuyor.
- "awaiting approval" geçen eski referanslar (README, roadmap, CLAUDE.md, AGENTS.md, Faz 01 raporu) güncellendi ve **ilk yerel commit** olarak ayrıldı (§18).
- Çelişki: yok. Tek düzeltme: `ProbeFailure` ResourceKit'ten SRMCore'a taşındı (HostIntelKit/ProviderKit de kullanabilsin diye); public API aynı.

## 3. Uygulanan modüller

| Modül | İçerik |
|---|---|
| SRMCore | Yeni validity değerleri (`insufficient_data`, `discontinuity`, `stale`, `skipped`), `confidence`, `CLOCK_UPTIME_RAW`, `ManualClock`, `RingBuffer`, `ProbeFailure`, `HostSample`/`HostRates`/`CPUTicks`/`LoadAverages`/`DiskIOCounters`, tazelik kontrolü |
| ResourceKit | CPU tick, load average, boot time, IOKit disk sayaçları; `HostCollector.sample`; saf `RateCalculator`; `SamplingSession` (actor) |
| HostIntelKit (yeni) | `DarwinProcessProbe` (libproc), `ApplicationRules`, saf `Attributor`, `AttributionScanner` (gruplama, CPU deltası, simülatör cihazları) |
| ProviderKit (yeni) | `OptimizationProvider`, `SimSlimProvider` (salt okunur), uyumluluk profilleri |
| SRMCLI | 5 yeni komut, sınırlı sayısal seçenekler, NDJSON akışı; Faz 01 sözleşmeleri (envelope, exit kodları, `CLIDependencies` init) korundu |

Mimari: `docs/resource-intelligence.md`, `docs/architecture.md` §11.2.

## 4. Native metrik toplama matrisi

| Metrik | Durum | Kaynak |
|---|---|---|
| Fiziksel bellek, wired, active/inactive, speculative, free, purgeable, compressor | ✔ | `hw.memsize`, `host_statistics64` |
| Swap doluluğu | ✔ (bilgi amaçlı) | `vm.swapusage` |
| Swap-in/out, page-in/out, (de)compression oranları | ✔ türetilmiş | VM sayaç deltaları |
| Kernel basınç seviyesi | ✔ | `kern.memorystatus_vm_pressure_level` |
| CPU user/system/idle % | ✔ türetilmiş | `HOST_CPU_LOAD_INFO` (32-bit wrap güvenli) |
| Load average 1/5/15 | ✔ | `getloadavg` |
| CPU yapılandırması | ✔ | `hw.logicalcpu`, `hw.perflevel*` |
| Hacim kapasitesi | ✔ | URL resource values |
| Disk okuma/yazma B/s | ✔ türetilmiş, **orta güven** | IOKit `IOBlockStorageDriver` Statistics |
| GPU, enerji, termal, ağ | ✗ (kapsam dışı) | — |

Ayrıntı: `docs/resource-intelligence.md` §2.

## 5. Metrik kaynakları, birimleri ve geçerlilik

Her değer `value`, `unit`, `source`, `derivation`, `validity`, `confidence`, `detail` ve örnek zaman damgası (wall + monotonic + uptime) taşır. Eksik değer asla 0 değildir; gerçek sıfır `valid 0` olarak ayrışır. Oranlar yalnızca monotonic zamanla; ilk örnek `insufficient_data`, Δt ≤ 0 `invalid_output`, < 0,5 s `insufficient_data`, uyku/uyanma ve reboot `discontinuity`, azalan sayaç yalnız o metrik için `discontinuity`, > 60 s `medium` güven. Footprint, RSS ve sanal boyut ayrı ölçülür; RSS footprint yerine asla kullanılmaz. Ayrıntı: `docs/resource-measurement-methodology.md`.

## 6. Host uygulama atfı bulguları

Canlı koşu (release, WARN, 528 süreç okundu, 2'si tarama sırasında çıktı, tarama 35 ms, CPU aralığı 1,1 s):

| Grup | Süreç | Footprint | CPU (% tek çekirdek) | Güven |
|---|---|---|---|---|
| Google Chrome | 35 | 8,86 GB | 1,7–4,9 | partial |
| Cursor | 66 | 8,05 GB | 20–33 | partial |
| Atanamayan (aynı kullanıcı) | 260 | 7,26 GB | 5–13 | unknown |
| Brave | 36 | 5,41 GB | 2–3 | partial |
| Claude Desktop | 23 | 3,46 GB | 7–20 | partial |
| Claude Code CLI | 11–12 | 0,87 GB | 3–5 | partial |
| Yorumlayıcı (sahibi belirsiz `node`) | 14 | 0,78 GB | <1 | ambiguous |

Bulgular:
- Atanamayan grubun başında `CursorUIViewService` (2,3 GB; Cursor değil, Apple metin imleci servisi), `com.apple.WebKit.WebContent` (0,74 GB) ve `com.apple.Virtualization.VirtualMachine` (0,57 GB) vardı. Bu yüzden **`macos_services`** grubu eklendi (`/System`, `/usr/libexec`, `/usr/sbin`, `/sbin`, `/Library/Apple` altındaki aynı kullanıcı süreçleri). Bu servislerin hangi uygulama adına çalıştığı public API ile çözülemiyor (S-209).
- Değişiklik sonrası release `host top` (549 süreç, tarama 32 ms, 1,44 s real, 15,7 MB max RSS): **macOS services (aynı kullanıcı) 238 süreç / 5,97 GB / high**; atanamayan grup **39 süreç / 1,39 GB**'a indi (önce 260 / 7,26 GB). Diğer gruplar: Chrome 9,18 GB, Cursor 8,49 GB, Brave 5,6 GB, Claude Desktop 3,45 GB, Claude Code CLI 849 MB, yorumlayıcı (sahibi belirsiz) 780 MB. `resources watch --interval 1 --count 4`: 3,06 s real, 9,8 MB max RSS, 0 atlanan/düşen örnek, örnek başına 0,3–0,9 ms.
- 14 `node` sürecinin sahibi argüman okunmadan belirlenemiyor (Q-021).
- Atanan footprint toplamı host bellek kullanımı değildir; host değerleri ayrı nesnede gösterilir.

## 7. Simülatör atfı bulguları

- Boot edilmiş cihaz: **0**. S-01 canlı doğrulanamadı; simülatör oluşturma/boot yetkisi yoktu, yapılmadı.
- Uygulama: `launchd_sim` argümanlarından (yalnızca bu süreç, yalnızca UUID biçimli parçalar, ortam bloğu okunmadan) UDID çıkarılır; tam bir booted cihaza eşleşirse `matched/partial`, eşleşmezse `not_found`, birden fazla ise `ambiguous`. Hipotez SimSlim `measure` ve Ramback kaynaklarıyla destekleniyor.
- Paylaşılan CoreSimulator servisleri ayrı grup (canlı: 62 MB, güven high), cihazlara bölünmüyor; Simulator.app ayrı gösteriliyor.

## 8. Örnekleme stratejisi ve gerçek overhead

Strateji: tek döngü, sabit hızlı takvim, taşan slotlar atlanır ve raporlanır (çakışma yok), host 5 s, atıf 10 s (WARN'da ×2, CRITICAL/unknown'da ×4), geçmiş 120 örnek, çıkış tamponu 8 (taşma sayılır), iptal destekli; sınırsız oturum reddedilir.

Release build ölçümleri (`/usr/bin/time -l`, WARN altında):

| Komut | Gerçek süre | CPU (user+sys) | Max RSS |
|---|---|---|---|
| `resources snapshot --json` | 0,43 s | 0,03 s | 11,2 MB |
| `host top --json` (iki tarama, 1 s ara) | 1,16 s | 0,06 s | 15,4 MB |
| `resources watch --count 3 --interval 2 --json` | 4,02 s | ~0 s | 8,3 MB |
| `devices resources --json` | 1,42 s | 0,17 s | 14,7 MB |
| `providers simslim status --json` | <0,01 s | ~0 s | 7,8 MB |

Örnek başına host toplama süresi: 0,19–0,65 ms (bütçe 10 ms). Tam süreç taraması 35 ms (528 süreç) → bütçenin üzerinde olduğu için her host örneğinde değil, 10 s'de bir çalışıyor.

## 9. SimSlim provider uygulaması

Sabit mutlak konumlardan çözümleme (`$PATH` aranmaz), yalnızca `--version`, `profiles --json`, `doctor --list --json`; 10 s zaman aşımı, 2 MiB çıktı sınırı; sürüm kapısı `0.16.x`; tüm değiştirici işlemler `mutation_disabled_phase_02`, cihaz okuma işlemleri `device_read_pending_validation` ile kapalı; runtime kalıcılık kapısı (iOS/tvOS 18.5, watchOS 11.5, visionOS 2.5); optimizasyon/geri alma planları yalnızca veri (`executable: false`); hatalar `DiagnosticError` olarak normalize. CLI'da değiştirici komut yok. Ayrıntı: `docs/simslim-integration.md` §6.

## 10. Q-005 kurulum durumu

- Referans Mac'te SimSlim **kurulu değil** (`command -v` boş; `/opt/homebrew/bin`, `/usr/local/bin`, `~/go/bin` yok; Homebrew'da yok; tap ekli değil). `srm providers simslim status` → `not_installed`.
- Kurulum yapılmadı. Onay talebi hazır: `docs/simslim-integration.md` §8 (komut: `HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 brew install mobai-app/tap/simslim`; tap sahibi MobAI-App; v0.16.0, MIT; bottle yalnız `arm64_sequoia` — macOS 27'de dökülmesi varsayım, aksi halde `go` build bağımlılığı kurulur; arka plan servisi yok; kaldırma `brew uninstall simslim && brew untap mobai-app/tap`).

## 11. Uyumluluk matrisi

İki profil: **Standard / Full-fidelity QA** (stok) ve **Lightweight Development** (SimSlim varsayılan). 21 satır: 10 `verified_affected` (kaynakta daemon'u kapatılan: StoreKit, push, CloudKit, widget, Live Activities, erişilebilirlik varlık indirme, Photos, Web Push/Safe Browsing, universal links), 9 `likely_compatible` (allowlist dışı: SwiftUI, UIKit, SpriteKit, yerel bildirim, konum, MapKit görüntüleme, erişilebilirlik API, medya, WebKit render, ağ — cihazda test edilmedi), 1 `unknown` (BGTaskScheduler), 1 `runtime_dependent` (kalıcılık). `verified_compatible` satır yok. Ayrıntı: `docs/compatibility-profiles.md`.

## 12. Gerçek standart-vs-optimize ölçümleri

**Yapılmadı** — yetkilendirilmedi (SimSlim kurulumu ve canlı benchmark ayrı onay gerektiriyor).

## 13. Benchmark hazırlığı ve sınırlamalar

- Yöntem iyileştirmesi: provider faydası, bizim overhead'imiz ve host etkisi ayrı ölçülür, tek sayıda karıştırılmaz (`docs/benchmark-plan.md` §7).
- Onay paketi hazır: B4-lite (tek disposable cihaz, ABAB ×5, durdurma kuralları, beklenen değişiklikler, ~75 dk) — `benchmark-plan.md` §8 (Q-025).
- Engeller: Q-005, normal basınç penceresi (host gün boyu WARN), S-01.

## 14. Gerçek test sonuçları

Mac, `swift test -j 2 --parallel --num-workers 2`:
- İlk tur: derleme hatası (`ProbeFailure` HostIntelKit'ten görünmüyordu) → tipi SRMCore'a taşındı.
- İkinci tur: 133 test, 1 hata (`testWatchDefaultIsBoundedAndHumanOutput`: anında dönen test uyuyucusu nedeniyle sınırlı akış tamponu bir tick düşürdü; kod davranışı doğru). Test, teslim + düşürülen = 10 olarak düzeltildi; ardından **133/133 geçti** (SRMCoreTests 26, SimulatorKitTests 28, ResourceKitTests 35, HostIntelKitTests 10, ProviderKitTests 11, SRMCLITests 23).
- Canlı koşudan sonraki iyileştirmeler (`macos_services` grubu, metin biçimi) için son koşu: `swift build -j 2` uyarısız; `swift test -j 2 --parallel --num-workers 2` **133/133 geçti** (SRMCoreTests 26, SimulatorKitTests 28, ResourceKitTests 35, HostIntelKitTests 10, ProviderKitTests 11, SRMCLITests 23). Koşu sırasında bellek baskısı seviye 2 (WARN), swap 17048/18432 MB.
- Benchmark script'leri değişmediği için 73 fixture testi yeniden koşulmadı.

## 15. Güvenlik incelemesi

- Hiçbir API başka bir süreci sinyal/sonlandırma/askıya alma yapamaz; yalnızca subprocess runner kendi çocuğunu sonlandırır (D-026).
- Argüman okuma yalnızca `launchd_sim` için, yalnızca UUID parçaları; ortam bloğu çözümlenmez. Diğer süreçlerin argümanı, ortamı, açık dosyaları okunmaz.
- Çıktılarda tam yol yok (yalnızca çalıştırılabilir adı; bundle id; home `~` ile maskelenir); test ile doğrulandı.
- Ağ dinleyici, telemetri, root, kurulum yok. SimSlim yalnızca sabit argv ile ve mutlak konumdan çalışır; kullanıcı girdisi argümana dönüşmez; CLI seçenekleri sınırlı sayılardır.
- Okunan tek dosyalar: `.app` bundle'larının `Info.plist`'i (bundle başına bir kez). Özyinelemeli tarama yok.
- Kalan risk: IOKit disk istatistikleri disk imajlarıyla çift sayabilir (yalnızca ölçüm doğruluğu).

## 16. Rekabet kararı

**CONTINUE WITH REVISED POSITIONING** (D-035, `docs/reviews/phase-02-differentiation-gate.md`). Ramback (MIT, Swift, CLI + MCP + kapalı kaynak menü çubuğu) host genelinde geliştirici yığını atfını, ajan tespitini (argv ile) ve durdur/boşalt işlemlerini zaten sunuyor; dolayısıyla "host-wide resource intelligence" tek başına ayırt edici değil. Boşluk hâlâ: basınç **dinamiklerine** dayalı, geçerlilik bilinçli kabul (admission) ve paralel ajanlar için simülatör/build koordinasyonu, kullanıcının süreçlerini asla öldürmeden. Önerilen konumlama: "ürün = kabul/koordinasyon katmanı; host atfı destekleyici kanıt". Yalnızca uygulanmış özellikler karşılaştırıldı.

## 17. Bekleyen kararlar ve engeller

| ID | Konu |
|---|---|
| Q-005 | SimSlim kurulum onayı (§10) |
| Q-007 / S-01 | Boot edilmiş bir cihaz anı veya onaylı tek disposable boot |
| Q-021 | `node` argümanlarını ajan atfı için okuma izni (Ramback karşısında daha önemli) |
| Q-023 | Normal basınç ölçüm penceresi |
| Q-024 | Revize konumlamanın onayı |
| Q-025 | B4-lite canlı benchmark ve uyumluluk doğrulaması |

## 18. Yerel commit hash'leri

Faz 01 son commit'i: `3c3d242`. Faz 02 için iki yerel commit planlandı: (1) `docs: record Phase 01 acceptance and start Phase 02` (yalnız kabul kaydı belgeleri), (2) `feat: Phase 02 resource intelligence, host attribution and read-only SimSlim provider`. Claude Code izin sınıflandırıcısı CLAUDE.md'deki açık onay kuralı gereği ilk denemeyi durdurdu; commit'ler Ürün Sahibinin açık onayıyla (2026-12-09) atıldı. Bu rapor ikinci commit'in içinde olduğu için kendi hash'ini içeremez; hash'ler için `git log --oneline -3`.

Push, Ürün Sahibinin ayrı onayıyla yapıldı (§22).

## 19. Çalışma ağacı durumu

Commit öncesi durum: Faz 01 kabul kaydı 5 belge staged; Faz 02 kaynak, test ve belge değişiklikleri (26 izlenen dosyada +648/−98 satır ve yeni dosyalar) unstaged/untracked. `git grep '/Users/'` yalnızca sentetik test fixture'larını ve Sanitizer kodunu buldu; gerçek kullanıcı yolu yok.

`tmp/phase-02/` (canlı ölçüm çıktıları, git-ignored) yerelde duruyor; silinmedi.

## 20. Yetkisiz sistem değişikliği olmadığının teyidi

Kurulum (SimSlim, Homebrew tap, Go) yok; `brew update/tap` yok; sudo yok; simülatör oluşturma/boot/kapatma/silme yok; süreç sonlandırma veya sinyal yok; LaunchAgent/daemon yok; ağ dinleyici yok; push yok; dosya silme yok. Değişiklikler yalnızca proje klasöründe (kaynak, test, doküman, git-ignored `tmp/`).

## 21. Faz 03 hazırlık önerisi

Faz 03'e geçilebilir, ancak brief şu kararları içermeli: Q-024 (konumlama), Q-021 (argv), Q-005 (+ istenirse Q-025). Öneri: Faz 03 depolama zekâsı (planlandığı gibi) ile birlikte, kabul kararlarının **dry-run** modunu (karar verir ama hiçbir şey yapmaz) erken prototiplemek; böylece D-035'teki ayırt edici değer, yetkilendirilmiş benchmark (B6) ile ölçülebilir hale gelir. Faz 03 otomatik başlatılmadı.

## 22. Kabul kaydı ve kabul sonrası SimSlim kurulumu (2026-12-09)

**Kabul:** Ürün Sahibi Faz 02'yi **APPROVED WITH EXPLICIT LIMITATIONS** olarak kabul etti. Rekabet kararı **CONTINUE WITH REVISED POSITIONING** ve D-035/Q-024 kapsamındaki revize konumlama onaylandı. Faz 03 otomatik başlatılmadı; ayrı geliştirme brief'i bekleniyor.

**Q-005 onaylandı (D-036).** SimSlim v0.16.0 kuruldu:
- Tap `mobai-app/tap` commit `58eb530`; formül 0.16.0, MIT, çalışma zamanı bağımlılığı yok.
- Homebrew 7 güvenilmeyen tap'ten formül yüklemiyor; Ürün Sahibi yalnızca **formül düzeyinde** güveni onayladı (tap'in tamamına güven verilmedi).
- Onaylı komut aynen çalıştırıldı; macOS 27 üzerinde `arm64_sequoia` **bottle** döküldü, bottle sha256'sı formülle eşleşti; kaynaktan derleme yok, Go kurulmadı.
- `simslim --version` → `simslim 0.16.0`. `srm providers list` → `available / tested / read-only`; `srm providers simslim status --json --catalog` → 16 kategori, 27 özellik, 0 hata.
- Simülatörlere dokunulmadı (boot edilmiş simülatör yoktu); watch modu ve canlı benchmark yok. Bellek baskısı süreç boyunca WARN (swap ~17,2/18,4 GB).
- Geri alma: `brew uninstall simslim && brew untap mobai-app/tap`.

Ayrıntılar: `docs/simslim-integration.md` §7. Faz 01 kabul commit'i `345972a`, Faz 02 commit'i `617e276` (origin/main'e Ürün Sahibi onayıyla push edildi).

