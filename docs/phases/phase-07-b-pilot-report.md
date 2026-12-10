# M4-B Kontrollü Pilot Raporu: Chessaro Generic Simulator Build

Tarih: 2026-12-10 (UTC) · Kapsam: Onur'un onayladığı 1–4. adımlar. Tek build yapıldı; simülatör boot, kayıt ve shutdown yapılmadı.

## Özet
- **Yerel commit:** `353a77d`. Seçici staging kullanıldı; `product-backlog.md` ve `roadmap.md` dahil edilmedi. Push yapılmadı.
- **Kullanıcı yetkilendirmesi:** Onur iki onayı kendi Terminal'inde kod girerek verdi:
  - `activate_production` (yalnızca `workloads` kapsamı);
  - `authorize_project` (Chessaro, Debug, build, 2 saat).
  Ajan hiçbir kararı kendisi veremedi.
- **Kabul kararı:**
  - 11:00:30'da gönderim anında karar **WAIT** oldu (`memory_pressure_warning`).
  - Baskı normale döndükten sonra `constrained_hysteresis` nedeniyle bekleme sürdü.
  - 11:04:48'de karar **ALLOW** oldu.
  - Hiçbir eşik değiştirilmedi. Bekleme, SRM kuyruğu içinde yapıldı (en fazla 15 dk).
- **Build sonucu:**
  - `xcrun xcodebuild` sabit argv ile ve `generic/platform=iOS Simulator` hedefiyle çalıştı.
  - DerivedData yönetilen dizine yazıldı: `…/authority/derived-data/bid-2a0a7aa005494816e048`.
  - Sonuç **BUILD SUCCEEDED**, exit 0, 25 s.
- **İş yaşam döngüsü:** queued → admitted → running → orphaned (`session_ended`, hesapta tutuldu) → 11:06:55'te **ended / `process_exited`**. Rezervasyon serbest bırakıldı (`reserved: none`).

## Kaynak gözlemleri (benchmark değildir)
| Ölçüm | Önce (11:00) | Sonra (11:06) |
|---|---|---|
| Bellek baskısı | warning | normal |
| Swap | 3,3 GB / 5 GB | 3,18 GB / 4 GB |
| Boş disk | ~111 GiB | ~111 GiB (+263 MB yönetilen DerivedData) |

`srm build run` istemcisinin alt süreç ağacı en fazla ~595 MB RSS kullandı (`time -l`). Duvar saati süresi 283 s; bunun ~4 dakikası kabul beklemesiydi.

## Bulgular (gerçek ortamda ortaya çıktı)
1. **Attach reddedildi (`execution_process_mismatch`).**
   - İstemcinin bildirdiği pid, attach anında doğrulanamadı.
   - Olası neden (doğrulanmadı): `xcrun` başlangıcında marker veya başlangıç zamanı okuma yarışı.
   - Güvenlik korundu. Daemon, marker taramasıyla süreci sahiplendi ve tamamlamayı kabul etmedi (`execution_still_running`).
2. **Marker kalıtımı.**
   - xcodebuild'in başlattığı `ibtoold` yardımcı süreçleri `SRM_*` ortam değişkenlerini devraldı.
   - Build bittikten sonra da ~2 dakika yaşadılar.
   - Daemon bunlardan birini (`pid 86894`) build süreci olarak sahiplendi ve iş, ibtoold çıkana kadar hesapta kaldı.
   - Bu davranış muhafazakâr ve güvenli, ancak atıf kesin değil: rezervasyon gerçek build'den ~2 dk uzun tutuldu.
3. **Çıkış kodu.** "completion not accepted" durumunda da `srm build run` exit 0 döndü (xcodebuild'in sonucunu yansıtıyor). Bu durum için ayrı bir çıkış kodu daha açıklayıcı olur.

Bu üç bulgu dışında öngörüldüğü gibi çalışan davranışlar:
- kullanıcı yetkisi, kaynak duyarlı kabul, kontrollü yürütme, tek seferlik başlatma;
- pozitif kanıtla kapanma, rezervasyonun bırakılması ve iş durumunun doğru raporlanması.

## Temizlik
- Üretim aktivasyonu Onur'un onayıyla kapatıldı. Kontrol: `enabled=0`, kapsam yok, yönetilen cihaz 0.
- Pilot `srmd` (pid 61324) SIGTERM ile durduruldu (`drained=true`). Bu pilot için başlatılan ve hâlâ çalışan süreç kalmadı. Booted simülatör yok.
- Chessaro kaynaklarında değişiklik yok; `Package.resolved` yeniden yazılmadı. Ajan yapılandırmalarına dokunulmadı.
- Oluşturulan veya değişen dosyalar:
  - authority deposu v2→v3'e geçirildi;
  - `…/SimulatorResourceManager/authority/derived-data/bid-2a0a7aa005494816e048/` (~263 MB);
  - `…/derived-data/logs/wkl_2bc2aeaa8c52a80298def1e054126b9d.log`;
  - pilot öncesi depo yedeği ve günlükler oturum geçici dizininde.
  Hiçbiri silinmedi.

## Kalan blocker'lar
Kabulü engelleyen bir blocker yok. Hedefli düzeltme adayları:
- **(a)** Attach yarışının teşhisi ve düzeltilmesi.
- **(b)** Sahiplenmeyi `xcrun` veya `xcodebuild` yürütülebilir dosyasıyla sınırlamak. Marker taşıyan yardımcı süreçler hesapta kalabilir ama build süreci yerine geçmemeli.
- **(c)** Tamamlanmamış durum için ayrı bir CLI çıkış kodu.

S-01 (booted cihaz atfı) kapalı ve bu pilotun kapsamı dışında kaldı.

## Üretim aktivasyon durumu
**Kapalı.** Pilot öncesi durum geri yüklendi.

## Öneri
**M4-B'nin açık sınırlamalarla kabul edilmesini öneriyorum.** Bulgu (a)–(c) için küçük ve hedefli bir düzeltme yapılmalı. Simülatör boot pilotu ve M4-C, ayrı onay gerektiriyor.

## Kabul ve hedefli düzeltmeler (2026-12-10)

Onur'un kararı: **pilot başarılı; M4-B açık sınırlamalarla onaylandı** (D-100). Yalnızca pilotta doğrulanan üç bulgu düzeltildi; yeni faz açılmadı.

| Bulgu | Kök neden (doğrulandı) | Düzeltme |
|---|---|---|
| 1. Attach reddi | macOS, `xcrun`/`xcodebuild` için `KERN_PROCARGS2` içinde ortam değişkeni vermiyor (yalnızca yol ve argümanlar); `exec` sırasında okunamıyor. Bunu bir prob ile doğruladım: `xcrun xcodebuild -help` → 52/136 bayt, ortam yok, `exec` anında nil. | Daemon kimliği kendisi doğruluyor: pid, başlangıç zamanı, uid, yürütülebilir (`/usr/bin/xcrun` veya Xcode `xcodebuild`), yönetilen `-derivedDataPath` ve çağıranın alt süreci olması. Okunamazsa `execution_identity_pending` döner ve istemci yeniden dener. Başarısız attach açıkça raporlanır (D-101). |
| 2. Yanlış atıf | `ibtoold`, `SRM_*` ortamını devralıp gösteriyordu; marker taraması onu birincil süreç sandı. | Birincil süreç yalnızca doğrulanmış kimlikle belirlenir. Ağaçtaki veya marker taşıyan süreçler "ilişkili alt süreç" olarak izlenir. Birincil çıktıktan sonra en fazla 30 s rezervasyonu tutarlar, sonra `detachedHelperCount` olarak raporlanırlar. Asla sinyal gönderilmez (D-102). |
| 3. Çıkış kodu | Tamamlama kabul edilmese de xcodebuild 0 ise 0 dönüyordu. | `buildExitStatus`, `completion` ve `attach` ayrı alanlar. 0 = başarı ve onay; 3 = build hatası; 75 = bekleyen; 4 = koordinasyon hatası (D-103). |

Hedefli testler (yalnızca yeni ve etkilenenler; 252'lik set tekrarlanmadı):
- `ExecutionCoordinatorTests` (8)
- `ProductionRulesTests` (3)
- `ProductionServerTests` (3)
- `ProductionCLITests` (3)
- `CLITests` (17)
- `LocalizationCatalogTests`

Sonuç: hata 0, atlanan 0.

Kalan sınırlamalar:
- 30 s'lik bekleme süresi bir hipotez.
- Gerçek bir build ile yeniden doğrulanmadı; Chessaro pilotu ayrı onay gerektirir.
- Booted cihaz atfı kapalı (S-01).

