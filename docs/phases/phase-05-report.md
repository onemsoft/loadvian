# Faz 05 Raporu — Resource Policy Engine & Build Coordinator (M2)

Tarih: 2026-12-10 · Baz commit: `d5829ce` · Durum: **uygulandı, M2 kabul kapısında bekliyor** (commit edilmedi, push yok).

## 1. Uygulanan özellikler

- **PolicyKit** (yeni, saf hedef): deterministik `PolicyEngine`; kararlar `allow`, `reuse`, `wait`, `defer`, `deny`, `request_user_approval`; kararlı reason code + argümanlar; tüm eşikler yapılandırılabilir hipotez (`PolicyConfiguration`).
- **WorkloadCoordinator** (`srmd`): tek kilit altında atomik değerlendirme + rezervasyon; heavy/toplam/proje/oturum limitleri; aynı build identity çakışma önleme; sınırlı (32) katı FIFO kuyruk; iptal; kuyruk, admission-start (60 s) ve run (4 h) deadline'ları; oturum sonu, lease kaybı, recovery ve shutdown'da serbest bırakma; her serbest bırakmada kuyruk yeniden değerlendirme.
- **Lease entegrasyonu**: submit/start sınırlarında lease, oturum, fence ve deadline doğrulaması (`LeaseAuthority.validate`); grace rezervasyonu korur ama yeni iş yetkilendirmez; shutdown ve recovery sırasında hiçbir grant yok.
- **Host sinyalleri**: `SnapshotCache.hostSignals` (pressure, swap-out ve CPU oranları, home volume kapasitesi), arka planda ≤ 5 s; test namespace'te `--policy-fixture`.
- **IPC protokol v3** (additive; v2 istemciler çalışmaya devam eder): `policy.status`, `policy.evaluate`, `workloads.list`, `workload.inspect`, `workload.submit/start/complete/cancel`; yeni hata kodları.
- **CLI**: `srm policy status|evaluate`, `srm workloads list|inspect|submit|start|complete|cancel|run`. Yürütme istemci tarafında, `WorkloadExecutionAdapter` arayüzü ile; yalnızca sabit fixture komutları (`/usr/bin/true`, `/usr/bin/false`, `/bin/sleep 1`). IPC üzerinden komut, yol veya argv taşınmaz.
- **Lokalizasyon (D-045)**: yapısal çıktı dil bağımsız (kod + argüman); CLI İngilizce fallback metinleri (`PolicyReasonText`) exhaustive.
- **Dokümantasyon**: `build-coordinator.md` (yeni, M3 handoff §8 dahil), `resource-policy.md` §12, `ipc-protocol.md` §8, `daemon-architecture.md` §8, `cli.md`, `roadmap.md`, D-078…D-083, Q-035…Q-037, backlog S-1501…S-1507, CLAUDE.md/AGENTS.md.

## 2. Policy ve koordinasyon kararları

| Karar | Özet |
|---|---|
| D-079 | Protokol v3 additive; yeni metotlar v ≥ 3 ister |
| D-080 | Koordinatör durumu bellekte; daemon yeniden başlarsa tüm workload yetkisi biter (D-051 ile tutarlı), şema v2 değişmedi |
| D-081 | Yürütme istemci tarafında; daemon hiçbir süreci çalıştırmaz, sinyallemez, sonlandırmaz |
| D-082 | Fail-safe: stale/unavailable/disabled gözlem veya bilinmeyen oran ağır işi kabul etmez; free RAM ve swap doluluğu kabul girdisi değil; eşikler doğrulanmış değil, hipotez; baskı mevcut işi asla sonlandırmaz |
| D-083 | Onay yüzeyi yok: `request_user_approval` bekleme gibi davranır; mutasyonlar yalnız test namespace'te |

## 3. Gerçek hedefli test sonuçları

Tam suite D-074 gereği çalıştırılmadı. Etkilenen suite'ler `swift test -j 2` ile çalıştırıldı:

| Suite | Geçti | Başarısız | Atlandı |
|---|---|---|---|
| PolicyEngineTests | 11 | 0 | 0 |
| CoordinatorTests | 11 | 0 | 0 |
| CoordinatorServerTests | 2 | 0 | 0 |
| ServerTests | 27 | 0 | 0 |
| SnapshotCacheBoundsTests | 2 | 0 | 0 |
| FramingTests / SocketIOTests | 6 / 5 | 0 | 0 |
| RuntimePathTests | 11 | 0 | 0 |
| IPCKitSmokeTests | 1 | 0 | 0 |
| Phase05CLITests | 3 | 0 | 0 |
| **Toplam** | **79** | **0** | **0** |

**Canlı doğrulama (yalnız test namespace, sentetik cihazlar, fixture komutlar):**
- Gerçek host sinyalleriyle dry-run: pressure WARN; `build` için WAIT (`swap_rate_unknown`, `memory_pressure_warning`), `simulator_independent` için ALLOW, lease'siz `simulator_dependent` için DEFER `lease_required`.
- Fixture sinyalleriyle uçtan uca senaryo, yaklaşık 83 s:
  - Açılıştaki warm-up süresince WAIT döndü.
  - İki eşzamanlı istemciden biri kabul edildi; diğeri kuyruğa alındı, sonra kabul edildi ve tamamlandı.
  - Fixture fail `failed` olarak raporlandı.
  - Sentetik lease ile REUSE, start ve complete akışı çalıştı.
  - Stale fence DENY aldı.
  - Critical pressure WAIT verdi.
  - `srmd` 0 koduyla çıktı.
- Canlı demo **1 gerçek hata** yakaladı. Stale ya da eksik gözlem 120 s'lik hysteresis süresini uzatıyordu, bu yüzden kuyruktaki build hiç kabul edilmeyebiliyordu. Düzeltildi: hysteresis artık yalnızca taze ve gözlenmiş non-normal sinyallerle besleniyor. Regresyon testi: `testStaleObservationDoesNotExtendHysteresis`.
- Demo için kendi başlattığım `srmd` SIGTERM ile kapatıldı. Geride süreç kalmadı. Gerçek simülatöre dokunulmadı.

Gerçek dünya orkestrasyonu veya kaynak tasarrufu **doğrulanmadı**: gerçek build çalıştırılmadı, sonuçlar fixture ve test namespace'ten.

## 4. Blocker'lar ve backlog

**Blocker: yok.**

Backlog (D-074):

| Kod | Konu |
|---|---|
| S-1501 | Terminal workload geçmişinin kalıcı tutulması (yalnız audit) |
| S-1502 | FIFO kuyruğa öncelik sınıfları ve aging |
| S-1503 | xcodebuild adaptörü, yönetilen DerivedData, leased destination |
| S-1504 | SimSlim durumunun `optimization_opportunity` notlarına bağlanması |
| S-1505 | Yönetilmeyen build/XCTest klonlarının sabit yük olarak sayılması |
| S-1506 | Policy varsayılanlarının B5/B6 ile kalibrasyonu |
| S-1507 | İsteğe bağlı workload heartbeat |

Açık sorular:

| Kod | Konu |
|---|---|
| Q-035 | Default namespace aktivasyonu |
| Q-036 | Onay yüzeyi |
| Q-037 | xcodebuild adaptör onayı |

S-01 (simülatör attribution) açık kalıyor.

## 5. Git durumu

Branch `main`, HEAD `d5829ce`. Tüm Faz 05 değişiklikleri commit edilmemiş durumda (değişen dosyalar ve yeni dosyalar). Daha önceki commit edilmemiş `product-backlog.md` / `roadmap.md` düzenlemeleri korundu; Faz 05 eklemeleri bu dosyalara ek olarak yapıldı. Push yapılmadı.

## 6. M2 tamamlanma önerisi

M2'nin **"APPROVED WITH EXPLICIT LIMITATIONS"** olarak kapatılmasını öneriyorum. Sınırlamalar:
- Production (default namespace) aktivasyonu yok.
- Gerçek build yok.
- Onay yüzeyi yok.
- Eşikler kalibre edilmemiş hipotez.
- Koordinatör durumu kalıcı değil.
- Bu rapor öz değerlendirmedir; bağımsız inceleme değildir.

## 7. M3 hazırlığı

M3 (native dashboard) için okuma arayüzleri hazır ve kararlı:
- `daemon.status`, `resources.snapshot`, `pool.list`, `sessions.list`, `leases.*`, `queue.status`
- `policy.status` / `policy.evaluate`, `workloads.list` / `workload.inspect`

Eşleme tablosu `build-coordinator.md` §8'de. Eksikler:
- Provider durumu yalnız CLI'da; daemon provider sorgulamıyor (S-1504).
- Onay aksiyonları yok (Q-036).
- TR metin kataloğu M3'te eklenmeli.

M3 başlatılmadı.

## 8. Kabul (2026-12-10)

Product Owner kararı: Faz 05 **APPROVED WITH EXPLICIT LIMITATIONS**, M2 **COMPLETED** (D-084). §6'daki sınırlamalar kabul edildi; S-01 açık kalıyor. Tamamlanmış denetimler ve test paketleri yeniden açılmayacak. M3 / Faz 06 için GO verildi.
