# Phase 00 Raporu — Ürün Keşfi ve Mühendislik Doğrulaması

Tarih: 9 Aralık 2026 · Durum: **Onay kapısında, Phase 01'e geçilmedi.**
Etiketler: **[D]** doğrulandı, **[V]** varsayım, **[Ö]** öneri, **[A]** açık soru.

## 1. Yönetici özeti

- Problem gerçek ve ölçülebilir. Referans Mac (MacBook Pro M4, 16 GB) **hiç simülatör açık değilken** bellek baskısı WARN seviyesinde, swap %95 dolu (14,7 / 15,4 GB) ve boş bellek yaklaşık 92 MB [D]. Simülatör ve build eklendikçe durum ancak kötüleşir.
- Rekabet alanı Phase 00 brief'inin varsaydığından **daha kalabalık**. Ekim–Aralık 2026 arasında en az altı açık kaynak proje AI ajanlarına simülatör "lease" vermeye başladı (manzanas, SimLease, iki ayrı simlease, simvalet, Callstack Simlock) [D]. Yalnızca "lease veren bir araç" yazmak tekrar olur.
- Yine de hiçbir proje şunların hepsini bir arada sunmuyor: native Swift, bağımlılıksız, sadece yerel çalışan bir yapı; kernel bellek baskısı ve swap hızına göre çalışan admission (histerezisli); kalıcı ve fence token'lı lease'ler; build slotları; APFS'e göre doğru depolama analizi; native SwiftUI dashboard; CLI ve MCP'nin aynı otoriteyi paylaşması [D: karşılaştırma matrisi].
- **Öneri: CONDITIONAL GO.** Ürünü geliştirelim, ama farkı "lease" yerine ölçüm kalitesi, güvenlik ve native entegrasyon üzerine kuralım. Phase 02 sonunda "yeni ürün mü, mevcut bir MIT projeye katkı mı" kararını kanıtla yeniden değerlendirelim (D-001).

## 2. Doğrulanmış host ortamı [D]

| Öğe | Değer |
|---|---|
| Mac | MacBook Pro `Mac16,1`, Apple M4, 10 çekirdek (4P + 6E), 16 GB |
| macOS | 27.2.1 (26B131) |
| Xcode / Swift | Xcode 27.2 (27B52), Swift 6.4.2; tek Xcode, aktif dizin `/Applications/Xcode.app/Contents/Developer` |
| Runtime'lar | iOS 26.5 (disk image), iOS 27.2 (**cryptex** mount). Toplam 15,7 GB |
| Cihazlar | 20 cihaz (11 adet iOS 27.2, 9 adet iOS 26.5). Hepsi Shutdown, boot edilmiş cihaz yok |
| Disk | APFS container 494 GB, %83 dolu, ~78–83 GB boş. FileVault açık |
| SimSlim | Kurulu değil. xcbeautify, xcodes, idb ve axe de yok. Homebrew 7.0.15 ve sqlite3 3.54.0 var |
| Proje klasörü | `onemsoft-labs/simulator-resource-manager` mevcuttu, boştu, git deposu değildi |

Ayrıntılar: `docs/host-environment.md`.

## 3. Anlık kaynak tüketimi [D, tek ölçüm]

- Bellek baskısı **WARN** (`kern.memorystatus_vm_pressure_level=2`), swap %95, compressor 6,6 GB, wired 4,1 GB.
- CPU %80 boşta, load average 4,7.
- Belleği en çok kullananlar simülatörler değil, Electron ve Chromium tabanlı uygulamalar: Claude Helper 2,5 GB, Cursor UI servisi 2,3 GB, Chrome ve Brave yardımcı süreçleri toplamda yaklaşık 6 GB, WindowServer 1,7 GB.
- Xcode, xcodebuild ve simülatör süreçleri çalışmıyordu. CoreSimulator altyapısı boşta ve 6 MB'ın altında.
- **Yorum:** Ürün, simülatör dışındaki bellek baskısını da dürüstçe göstermeli. Aksi halde kullanıcıya yanlış neden göstermiş oluruz (Q-014).

## 4. Depolama bulguları

- Bellek baskısı WARN olduğu için güvenlik kuralı gereği `du` ölçümleri **atlandı**. Elimizde boyut değil, yalnızca girdi sayıları var [D].
  - DerivedData'da 4 proje ve 4 cache klasörü var. Archives klasörü yok. XCTestDevices boş. iOS DeviceSupport'ta 1 girdi, CoreSimulator loglarında 9 girdi var.
- Klasör boyutu, geri kazanılabilir alanla aynı şey değil. Ürün dört değeri ayrı raporlayacak: logical, allocated, APFS private (`ATTR_CMNEXT_PRIVATESIZE`, SimCleaner'da doğrulanmış yöntem) ve doğrulanmış geri kazanım.
- Korunacaklar: Archives, kullanıcı simülatörlerinin uygulama verisi, runtime'lar, dyld shared cache ve aktif build dizinleri.
- iOS 27.2 runtime'ı cryptex olarak mount ediliyor. Bu yüzden path'ler sabit kodlanmamalı.

## 5. Rekabet ortamı

15 proje klonlandı. Lisansları ve son commit tarihleri kontrol edildi (`docs/competitive-analysis.md`).

| Proje | Lisans | Öne çıkan | Bizim için anlamı |
|---|---|---|---|
| SimSlim | MIT | Simülatör RAM'ini yaklaşık 4 kat azaltıyor (README'deki iddia) | Opsiyonel provider olarak kullanılmalı |
| manzanas | Apache-2.0 | Lease, warm pool (SIGSTOP), MCP | Lease'leri bellekte tutuyor, TCP'den yetkisiz dinliyor, admission'da bellek baskısına bakmıyor |
| SimLease (Roshan) | **Lisans yok** | En yakın mimari (daemon, build slot, DerivedData izolasyonu) | Kodu kullanılamaz |
| simlease (Voltline) | MIT, Swift | Statik RAM/CPU bütçesi, flock + JSON | Katkı alternatifi |
| simvalet | MIT, Python | SQLite, fenced lease | Desen referansı |
| Simlock | MIT, TS | Çok makineli simülatör bulutu | Kapsam dışı |
| SimCleaner | MIT, Swift | APFS'e göre doğru depolama temizliği | StorageKit için referans |
| MobileBuildMCP | MIT, Node | Build/test MCP, varsayılan Sentry telemetrisi | Rakip değil, birlikte çalışmalı |
| XcodesApp, SimpleSimulatorManager, ControlRoom, DevCleaner (GPL-3), ios-simulator-mcp | — | Komşu araçlar | — |

## 6. Farklılaşma fırsatları

1. Kernel bellek baskısı ve swap-out hızına dayalı, histerezisli ve cooldown'lu admission. Rakipler load average veya statik bütçe kullanıyor.
2. RAM ve diski tek görünümde birleştirmek: simülatör, klon ve DerivedData kaynaklı tüketim aynı ekranda.
3. Native SwiftUI dashboard ve menü çubuğu. Lease veren projelerin hiçbirinde native GUI yok.
4. Sıkı güvenlik: TCP dinleyici yok, telemetri yok, fence token, önizleme ve onay token'ı.
5. Kontrol dışı (unmanaged) yükü gözlemleyip politikaya dahil etmek.

## 7. Önerilen mimari [Ö]

- Kullanıcı başına bir LaunchAgent daemon (`srmd`) tek yazıcı olacak. Durum SQLite WAL'da tutulacak. CLI ve MCP Unix socket üzerinden, uygulama XPC ile bağlanacak. TCP kullanılmayacak.
- Modüller: SimulatorKit, ResourceKit, StorageKit, PolicyKit, SchedulerKit, SafetyKit, StateStore.
- Katmanlar ayrı tutulacak: gözlem, öneri ve yürütme. Yürütme yalnızca SafetyKit üzerinden yapılacak.
- Ölçüm: `proc_pid_rusage` ile `phys_footprint`, Mach `host_statistics64`, `vm.swapusage`, `DispatchSource` ile bellek baskısı, `simctl -j` ve FSEvents.
- Bağımlılık hedefi: yalnızca `swift-argument-parser`. MCP SDK kararı açık (D-006).

## 8. Teknik riskler

| Risk | Etki | Azaltma |
|---|---|---|
| UDID ile `launchd_sim` süreç ağacının eşlenmesi doğrulanmadı | Simülatör başına RAM yanlış olabilir | Phase 01 spike (Q-007) |
| `kern.memorystatus_vm_pressure_level` resmi olarak dokümante değil | Admission sinyali kaybolabilir | DispatchSource yedeği |
| Lease'ler gönüllü uyuma dayanıyor; ajan `simctl`/`xcodebuild`'i doğrudan çağırabilir | Çakışma | Argv taraması ile tespit, ajan talimatları, opsiyonel audit shim |
| Eşik değerleri varsayım | Yanlış WAIT/ALLOW kararları | Benchmark'larla kalibrasyon |
| Host baseline'ı zaten gürültülü (swap %95) | Benchmark sonuçları güvenilmez olabilir | D-008: reboot ve minimal uygulama seti |
| Rakiplerin hızlı ilerlemesi | Farkımız kapanabilir | Phase 02 sonunda yeniden karar (D-001) |
| Xcode/CoreSimulator değişiklikleri (cryptex, Xcode 27 Device Hub) | Keşif kırılabilir | Sabit path yok, sürüm kapıları |

## 9. Bağımlılık ve lisans riskleri

- SimSlim (MIT): harici CLI olarak kullanılacak. Hızlı sürüm döngüsü var (v0.16.0), bu yüzden sürüm aralığı kapısı ve JSON sözleşme testleri gerekli. README'si MobAI'yi tanıtıyor, lisansa etkisi yok.
- SimLease (Roshan): lisans yok, **kod alınamaz**. Fikirleri bağımsız tasarlanmalı.
- DevCleaner GPL-3.0: kod kopyalanamaz.
- manzanas Apache-2.0: kod alınırsa NOTICE yükümlülüğü doğar. Şu an kod alma planı yok.
- MobileBuildMCP: telemetri varsayılan olarak açık. Biz entegre edersek kullanıcıyı bilgilendirmeliyiz.
- Önerilen lisans MIT. Yukarıdaki projelerle uyumlu.

## 10. Güvenlik tasarımı

Root yok, bulut yok, telemetri yok, TCP yok. Yıkıcı işlemler şu akıştan geçecek: plan, onay token'ı (plan hash'ine bağlı ve 10 dakika geçerli), yeniden doğrulama, Trash'e taşıma, audit. MCP yıkıcı işlem çalıştıramayacak. Symlink takip edilmeyecek ve tarama tek volume'da kalacak. Kabuk enjeksiyonu riski olmaması için komutlar yalnızca argv dizisiyle çalıştırılacak. Lease'ler pid ve başlangıç zamanıyla kimliklendirilecek, fence token kullanılacak. Ayrıntılar: `docs/security-model.md`, `docs/storage-safety.md`.

## 11. Benchmark hazırlığı

- Yöntem ve performans bütçesi hazır (`docs/benchmark-plan.md`). Hedefler: daemon boşta 15 MB'ın altında ve CPU %0,1'in altında; policy kararı 1 ms'nin altında; lease (REUSE) 50 ms'nin altında. Bunlar hedef, ölçüm değil.
- Scriptler hazır ve sözdizimleri kontrol edildi (`bash -n`). **Hiçbiri çalıştırılmadı.**
  - Salt-okunur olanlar: `env_snapshot.sh`, `sample_host.sh`, `sim_footprint.sh`, `storage_sizes.sh` (baskı WARN ise kendiliğinden durur), `summarize.py`.
  - Değişiklik yapan tek script `scenario_single_sim.sh`. `--i-approve` bayrağı olmadan çalışmaz ve yalnızca kendi oluşturduğu `SRM-Bench-*` klonunu siler.
- Senaryolar B0–B8 tanımlı. B1 ve sonrası simülatör boot ettiği için ayrı onay gerektiriyor.

## 12. Önerilen yol haritası

00 Keşif → 01 Çekirdek ve keşif → 02 Kaynak zekâsı ve SimSlim → 03 Depolama ve güvenli temizlik → 04 Havuz ve lease → 05 Policy ve build koordinatörü → 06 Dashboard → 07 CLI/MCP → 08 Menü çubuğu → 09 Benchmark ve sağlamlaştırma → 10 Yayın ve Homebrew → 11 Onemsoft HQ. Android ve bulut kapsam dışı.
Öneri (D-009): Yalnızca lease ve status araçlarını içeren minimal bir MCP'yi Phase 05'e çekmek.

## 13. Onay gerektiren kararlar

1. **CONDITIONAL GO** ve Phase 02 sonunda "yeni ürün mü, katkı mı" değerlendirmesi (D-001).
2. Mimari: daemon, SQLite, Unix socket ve XPC; Swift ve minimal bağımlılık (D-002, D-003).
3. Admission yaklaşımı: bellek baskısı ve swap hızı (D-005).
4. SimSlim'in opsiyonel provider olarak kullanılması; `watch` modunun kullanılmaması (D-007).
5. Benchmark koşulları (D-008) ve ayrı bir ölçüm penceresi: B0 depolama boyutları, ardından B1–B3 disposable klonlarla (Q-006).
6. Phase 02 için SimSlim kurulumuna izin (Q-005).
7. Desteklenecek minimum macOS/Xcode sürümü ve Intel desteği (Q-003, Q-004).
8. Kalıcı marka adı (Q-001).
9. Varsayılan DerivedData politikası: paylaşımlı, izolasyon opsiyonel (D-010).

## 14. Oluşturulan dokümantasyon

`README.md`, `CLAUDE.md`, `AGENTS.md`, `docs/product-vision.md`, `docs/competitive-analysis.md`, `docs/host-environment.md`, `docs/technical-feasibility.md`, `docs/architecture.md`, `docs/resource-policy.md` (build koordinasyonu dahil), `docs/storage-safety.md`, `docs/simulator-leasing.md`, `docs/simslim-integration.md`, `docs/security-model.md`, `docs/benchmark-plan.md` (performans bütçesi dahil), `docs/roadmap.md`, `docs/product-backlog.md`, `docs/decision-log.md`, `docs/open-questions.md`, `docs/phases/phase-00-report.md` ve `benchmarks/` altındaki 6 script.

Bu fazda yapılmayanlar: repo oluşturma, yayınlama, kurulum, sudo, silme, süreç sonlandırma, simülatör boot etme.

## 15. Tavsiye: **CONDITIONAL GO**

Koşullar:
1. Ürün, "lease aracı" olarak değil, kaynak farkındalığı, güvenlik ve native entegrasyon üzerinden konumlanacak.
2. Phase 01'de UDID ile süreç ağacının eşlenmesi ve `simctl` gecikmesi spike'ları başarıyla doğrulanacak.
3. Phase 02 sonunda ölçülen kazanımlar mevcut araçlara (özellikle Voltline simlease ve manzanas) göre anlamlı bir fark göstermezse katkı yoluna geçilecek.
4. Benchmark'lar ancak onaylı bir ölçüm penceresinde ve disposable cihazlarla çalıştırılacak.
