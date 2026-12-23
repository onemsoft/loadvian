# M9-R2 — Son Düzeltmeler: Rapor

Tarih: 2026-12-23 · Dal: `claude/project-thread-qy6ebx` (yerel, push yok) · Denetlenen: `776238a` · Kararlar: D-227–D-230

**Durum:** Beş bulgu kapatıldı ve hedefli testlerle doğrulandı. Bağımsız Codex doğrulaması ve PO kabulü bekleniyor. V-2501 (gerçek simülatör) açık.

Codex'in yeniden doğrulama raporu projede ve bu Mac'te bulunamadı. Çalışma, görevdeki bulgu tanımlarına ve kaynak incelemesine dayanır.

## 1. Önemli ürün sonucu (H-02)

SimSlim bir servisi yeniden açarken "etkin" ayarı yazar; ayarı tamamen kaldıramaz. Bu nedenle kapatılacak servislerden birinin bile kayıtlı ayarı yoksa özgün duruma birebir dönülemez ve optimizasyon reddedilir. **Hiç açılmamış bir simülatör artık optimize edilemez; diğerlerinin çoğunda da aynı sonucu bekliyorum (varsayım, ölçülmedi).** M9 güvenli, fakat bu hâliyle pratik faydası çok sınırlı.

Çıkış yolu Q-057'de: Loadvian, simülatör kapalıyken kaydettiği ayar dosyasını kendisi geri yazabilir. Bu, yeni bir değiştirme yöntemidir, PO kararı ve gerçek simülatörde deneme ister. Bu pakette yapılmadı.

## 2. Bulgular

| Bulgu | Durum | Çözüm | Kanıt |
|---|---|---|---|
| H-02 | CLOSED | Kapalı, açıkça etkin ve ayar yok üç ayrı durumdur. Geri yükleme yalnız bütün ayarlar (yabancı servisler dahil) özgün kayıtla aynıysa doğrulanmış sayılır; aksi hâlde kayıt açık kalır. Birebir dönüş yoksa optimizasyon engellenir. Yabancı değişiklik varsa yeni optimizasyon reddedilir | Sekiz farklı tek ayar sapması, hepsi `partial`; engelleme ve kurtarma testleri |
| H-03 | CLOSED | Kayıt, onu yazan ayırmanın kimliğini ve artan bir nesil numarasını taşır. Yazma, dosya kilidi altında "karşılaştır ve değiştir" adımıdır. Son kayıt ayırma bitmeden diske yazılır; sonrasında hiçbir şey yazılmaz veya silinmez | Gerçek serviste iki istemcili yarış (geri yükleme ve kurtarma sonu); optimize ve geri yüklemenin her adımında kesinti; 20 turda 8 eşzamanlı yazıcı |
| H-04 | CLOSED | Seçici, `simctl`, `simslim`, `idb` ve `maestro` için komutun onu gerçekten okuduğu yerde aranır. Bilinmeyen komut, seçenek, ad, `booted`, `all` veya eksik seçici iş sayılır | Uygulama argümanı, ad, dosya, eşleşme ve seçenek değerindeki ilgisiz UUID örnekleri |
| H-05 | CLOSED | Mevcut sürüm koruması yeterli çıktı; kod değişmedi. Eksik olan kanıt, tekrarlanabilir bir testle eklendi | Aşağıdaki tablo |
| M-01 | CLOSED | Okunamayan süreç yalnız bittiği veya başka kullanıcıya ait olduğu kesinse yok sayılır. Sahibi de bilinmiyorsa ölçüm eksiktir ve RAM farkı üretilmez | Altı okuma/sahip birleşimi |

**Gerçek RC2 (H-05).** İkili kopyalandı, SHA-256 özeti doğrulandı ve yalnız geçici test deposunda, sentetik cihazla çalıştırıldı. İstekler gerçek soketten gönderildi.

| Depo | Oturum | Lease | Cihaz gücü | Workload |
|---|---|---|---|---|
| Çözümlenmemiş optimizasyon | `store_unavailable` | `session_required` | `session_required` | `session_required` |
| Aynı depo, koruma kaldırılmış (kontrol) | açıldı | **verildi** | `approval_not_granted` | `cleanup_reserved` |
| Optimizasyon çözüldükten sonra | açıldı | verildi | `approval_not_granted` | kuyruğa alındı |

RC2 kurtarma modunda oturum açmaz, üç işlem de oturum ister. Cihaz gücü, kontrol depolarında yalnız kullanıcı onayı adımına kadar denendi; onay üretilmedi.

## 3. Testler

| Kontrol | Sonuç |
|---|---|
| Etkilenen beş modül (`HostIntelKit`, `ProviderKit`, `SRMCLI`, `SRMDaemon`, `SRMAppCore`; performans testleri hariç, RC2 testi dahil) | 373 test geçti |
| Eski davranış geçici olarak geri konduğunda (H-02, H-03, M-01) | İlgili yeni testler beklendiği gibi başarısız oldu |

Ara koşularda kalan testler vardı: H-04 örneklerinde test yardımcısı alt çizgiyi boşluğa çeviriyordu; RC2 testinde durum sorgusu, ölçüm ayarı ve servis ısınma süresi yanlış kurulmuştu. Hepsi test hatasıydı ve düzeltildi. Tam test turu ve benchmark çalıştırılmadı; `StateStore` ve diğer modüller bu pakette değişmedi.

RC2 testini yinelemek için:

```bash
LOADVIAN_RC2_DAEMON=/Applications/Loadvian.app/Contents/Helpers/loadviand swift test -j 2 --filter OlderVersionTests
```

Değişken verilmezse bu test atlanır.

## 4. Kalan sınırlar

- **V-2501 açık:** SimSlim testlerde taklit edildi. Simülatörün açılışta kendi eklediği ayarlar geri yüklemeyi `partial` bırakabilir; bu ancak gerçek cihazda görülür.
- Loadvian'ın değiştiremediği bir sapma kalırsa kayıt açık kalır. Sapma ortadan kalkınca veya simülatör silinince kapanır.
- Seçici kuralları daha katıdır: `simctl diagnose` veya `appium` gibi komutlar çalışırken optimizasyon bekler.
- Loadvian kullanmayan ve son denetimden sonra başlayan iş engellenemez (değişmedi).

## 5. Korunanlar

Kurulu RC2, üretim deposu ve gerçek simülatörler değiştirilmedi. iOS 27.2 kullanılmadı. Push, kurulum ve yayın yapılmadı. M10 başlamadı.
