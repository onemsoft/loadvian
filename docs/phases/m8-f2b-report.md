# M8-F.2B — Signed Local Release Candidate — Faz Raporu

**Tarih:** 2026-12-12 · **Dal:** `v1.2/m8-b-ai-storage-intelligence` · **Kararlar:** D-208, D-209 · **Öneri:** GO (M8-F.2C'ye geçiş için)

## A. Başlangıç noktası ve M8-F.2A kabulü

- M8-F.2A kabulü **D-208** olarak kaydedildi. PO'nun üç yetkisi (adayda migrasyon kapısı, yerel commit'ler, imzalama ve notarization) **D-209** olarak kaydedildi.
- Entegrasyon odaklı olarak gözden geçirildi:
  - Geçmiş ve proje kaydı yetkili daemon'dadır.
  - İkinci veri deposu ve ikinci daemon yoktur.
  - GUI ve CLI üretim deposunu doğrudan açmaz.
  - Test namespace yolu korunuyor.
  - v6 açıkça müzakere ediliyor.
  - v5 istekleri v6 yöntemlerini çağıramaz; desteklenmeyen sürümler handler çalışmadan reddedilir.
  - Provenance `client_reported_validated` olarak kalıyor.
  - Geçmiş, temizlik veya uyumluluk yetkisi vermiyor.

## B. IPC ve sürüm sağlamlaştırma bulguları

- **Gerçek tutarsızlık bulundu ve düzeltildi.** Liste sayfasının 640 KiB bütçesi ham yük baytlarıyla hesaplanıyordu. Yük, yanıtın içinde JSON metni olarak gömüldüğü için tırnak ve ters bölü işaretleri kaçışla iki katına çıkar. En kötü durumda sayfa 1 MiB yanıt sınırını aşıyor ve sayfalama tamamen başarısız oluyordu (`response_too_large`).
- **Düzeltme:** Bütçe artık gömülü boyut artı satır başına 256 bayt ek pay üzerinden hesaplanıyor.
- **Regresyon testi:** 30 adet en kötü durum yükü 1 MiB altında sayfalanıyor; kayıtlar eksiksiz, tekrar ve atlama yok.
- **Diğer sınırlar:** İstek sınırı 320 KiB; aşan istek reddedilir. İstemci, sınırı aşan bir yanıt çerçevesini bellek ayırmadan reddeder (`FrameIO.readFrame`).

## C. RB-F1-01 / 02 / 03 durumu

| Engel | Durum |
|---|---|
| RB-F1-01 | **Adayda çözüldü.** `defaultNamespaceUpgradeAuthorized = true`. Yalıtılmış v1.1.0 fikstüründe v5→v6 yükseltmesi ve doğrulanmış yedek test edildi. Yetki olmadan yükseltme reddi mekanizması korunuyor. v1.0 fikstür testleri de geçti (StateStoreTests 62/0). Gerçek üretim deposuna dokunulmadı. |
| RB-F1-02 | **Çözüldü.** EN/TR metinler: çalışan uyumlu servis gerekir; kaydetme açık bir eylemdir; ilk anlık görüntü başlangıç noktasıdır; büyüme karşılaştırılabilir tam tarama gerektirir; değerler yapısal olarak doğrulanır, servis tarafından ölçülmez. Atıf "en fazla olası"dır; kaydı kaldırmak dosya silmez; sıfırlama yalnızca Loadvian geçmişini siler. Eski geliştirme ve "depo yükseltilmedi" metinleri kaldırıldı. |
| RB-F1-03 | **Geçti** (imzalı aday üzerinde). Ayrıntılar aşağıda. |

RB-F1-03 kontrol sonuçları:
- Uygulama, CLI ve `loadviand` içinde 0 `DerivedDataStager` sembolü var.
- Geliştirme geçmişi kapısı (`#if DEBUG`) ve `LOADVIAN_CLEANUP_EXECUTION` yalnızca debug yapılandırmasında; release'te etkisizler.
- Repository kural kataloğunda sentetik kural yok.
- EN/TR kaynakları pakette mevcut.

Değişikliklerle ilgili testler (değişiklikten sonra çalıştırıldı):

| Test paketi | Sonuç |
|---|---|
| SRMDaemonTests | 134 test, 0 hata (4 performans testi atlandı; bunlar önceden de atlanıyordu) |
| SRMAppCoreTests | 107 test, 0 hata |
| StateStoreTests | 62 test, 0 hata |
| CLI geçmiş/servis testleri | 0 hata |

## D. Yerel kaynak revizyonu ve çalışma ağacı

- `e162901` feat(ai-workspace): kod, testler ve fikstürler (M8-B…M8-F.2B, kapı açık)
- `c3dbe8c` docs(ai-workspace): dokümanlar, kararlar, raporlar, yayın notu taslağı
- **Aday kaynağı:** `c3dbe8c3aab6cac888c9ca6c5ca4047e3f350b87`, `git archive` ile dışa aktarıldı. Bu rapor ve imza kanıtları ayrı bir docs commit'inde yer alıyor; build girdilerini değiştirmiyor.
- **Hassas veri taraması temiz:** özel yol, kimlik bilgisi, session ID ve büyük ikili dosya yok. `private/` ve `build/` git tarafından yok sayılıyor.
- Push, merge veya tag yapılmadı.

## E. Release build

- Commit'ten dışa aktarılan kaynak, mevcut `package-release.sh` ile `-j 2` kullanılarak derlendi (SRMApp yaklaşık 57 sn).
- **Sürümler ve kimlikler:** `loadvian 1.2.0`, `loadviand 1.2.0 protocol 6`, şema 6. Info.plist 1.2.0/1.2.0, `com.onemsoft.labs.loadvian`.
- **Platform:** arm64, macOS 26.0.
- **Duman testi:** imzalı `loadviand`, yalıtılmış test namespace'inde (geçici dizin) imzalı CLI ile çalıştırıldı. Proje kaydı, geçmiş listesi ve onaylı sıfırlama başarılı oldu; servis temiz durdu.

## F. Developer ID imzalama

- **Kimlik:** Developer ID Application: Onur KIRICI (V8UM4MK8DB). Hardened Runtime, secure timestamp, entitlement yok.
- **İmza sırası:** içten dışa (`loadviand`, `loadvian`, uygulama, DMG).
- **Doğrulama:** `codesign --verify --deep --strict` başarılı.
- **İlk deneme başarısız oldu:** anahtar zinciri onay penceresi `codesign`'ı yaklaşık 52 dakika beklettiği için "timestamps differ by 3106 seconds" hatası alındı. Sistem saati doğruydu (`sntp`, +0,0002 sn). Aynı kaynakla yeniden çalıştırıldı ve başarılı oldu. Başarısız denemeden hiçbir şey yüklenmedi.

## G. Notarization ve staple

- **Gönderim:** `b1538589-4978-4c1a-ac83-0af17304eba2` → **Accepted**, "Ready for distribution", 0 sorun.
- **Staple:** `stapler staple` ve `stapler validate` başarılı.
- **Gatekeeper:** DMG ve DMG içindeki uygulama `accepted`, `source=Notarized Developer ID`.

## H. Artifact'ler (gerçek yollar)

| Dosya | Boyut | SHA-256 |
|---|---|---|
| `build/release/v1.2.0/Loadvian-1.2.0.dmg` (stapled, son hali) | 16.738.645 B | `3b9e43466328d2a18cbd819f104e644d6b7186e20dcbdf8514c8c82bb085488c` |
| `build/release/v1.2.0/Loadvian-1.2.0.pre-notarization.dmg` (dağıtım için değil) | 16.736.871 B | `df1df20ba01d71357222c8095cfb6f69f0f5be2e8756528e9cd9d9a0497db90b` |

Kanıt ve kayıt dosyaları:
- Notarization kanıtı: `build/release/v1.2.0/notary.json`, `notary-log.json`
- Checksum dosyası: `release/v1.2.0/Loadvian-1.2.0.dmg.sha256`
- Aday manifesti: `release/v1.2.0/RC_MANIFEST.md`
- İmza özeti: `docs/release-signing.md` §7

## I. Mevcut üretim kurulumunun korunması

- `/Applications/Loadvian.app` (v1.1.0) ve servisi (PID 97405) değiştirilmedi ve kesintiye uğramadı.
- Üretim StateStore'u (v5) açılmadı ve migrate edilmedi.
- Aday daemon yalnızca geçici test namespace'lerinde çalıştırıldı.
- Kurulum yapılmadı.
- **Not:** Kapı artık kaynakta `true` olduğu için bu kaynaktan derlenen bir daemon varsayılan dizinde başlatılırsa gerçek depoyu migrate eder. Bu uyarı CLAUDE.md'ye ve proje hafızasına eklendi.

## J. M8-F.2C kurulum ve rollback prosedürü

Prosedür `docs/upgrade-and-rollback.md` §7 (A–E) ve §8'de yer alıyor:
- DMG doğrulaması; aktif iş veya lease olmadığının kontrolü
- v1.1'in uygulama üzerinden kapatılması ve servisin durduğunun doğrulanması
- Soğuk yedek alınması; SHA ve `integrity_check` ile bütünlük kaydı
- v1.1 bundle'ının kenara alınması
- Adayın kurulması ve migrasyon logu ile yedeğin doğrulanması (protokol 6, şema 6)
- Mevcut durumun karşılaştırılması
- Doğrulamalar:
  - V-2107
  - Tek bir tam AI envanteri (V-2201 + V-2301, D-203)
  - Açık kayıt ve başlangıç noktası (baseline) kontrolü
  - Onaylı test projesi: kalıcılık, olası atıf, dosyaların değişmemesi
  - V-2401
  - Yeniden başlatma sonrası kalıcılık
  - Temizliğin kapalı olması
- Rollback koşulları

Bu adımların hiçbiri çalıştırılmadı.

## K. Kalan kabul kapıları

- **M8-F.2C fiziksel kurulum ve gerçek migrasyon:** PO onayı gerekli.
- **Doğrulamalar:** V-2107, V-2201, V-2301, V-2401 açık; geçti olarak gösterilmedi.
- **Yayın notu:** ifade onayı bekliyor; yayımlanmadı.
- **M8-F.3:** public yayın, push, tag, GitHub Release, Homebrew ve web sitesi yetkilendirilmedi.

## L. Öneri

**GO.** §17'deki aday kriterlerinin tamamı karşılandı:
- kaynak izlenebilir durumda
- RB-F1-01/02/03 çözüldü
- release build alındı; sürümler, IPC 6 ve şema 6 tutarlı
- imza, notarization, staple, Gatekeeper ve SHA-256 tamam
- temizlik yürütmesi kapalı
- v1.1 dokunulmadan korunuyor
- yetkisiz dağıtım yapılmadı

Gerçek üretim davranışı M8-F.2C'de doğrulanacak.
