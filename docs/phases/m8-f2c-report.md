# M8-F.2C — Physical Mac Acceptance — Faz Raporu

**Tarih:** 2026-12-12 · **Kararlar:** D-210 (M8-F.2B kabulü), D-211 (M8-F.2C sonuçları) · **Öneri:** GO (yerel kullanım); public yayın için kalan maddeler L'de

## A. Başlangıç noktası ve kurulum öncesi kontroller

- **Aday DMG:** `build/release/v1.2.0/Loadvian-1.2.0.dmg`, 16.738.645 bayt.
  - SHA-256 `3b9e4346…5488c` beklenen değerle eşleşti.
  - `stapler validate` başarılı. Gatekeeper sonucu: `accepted`, Notarized Developer ID.
- **Kurulu sürüm:** uygulama, CLI ve `loadviand` 1.1.0; protokol 5, şema 5. Uygulama ve servis `/Applications/Loadvian.app` içinde; servis uygulama tarafından başlatılmıştı (üst süreç uygulama).
- **Koordinasyon durumu:** aktif lease, oturum, iş yükü ve kuyruk isteği yok. Açık simülatör yok.
- **Disk:** 86 GiB boş.
- **Temel durum kanıtı (salt okunur CLI):**
  - production aktivasyonu kapalı
  - 0 yönetilen cihaz, 0 onay
  - 62 audit kaydı
  - policy durumu kaydedildi
  - ayarların (`defaults`) kopyası alındı

## B. Yedek konumu ve bütünlük kanıtı

- **Kapatma:** v1.1 menüden "Çık" ile kapatıldı; servis kendi kendine durdu. Zorla sonlandırma yapılmadı.
  - Süreç kalmadı. WAL boşaltıldı (0 bayt), kilit serbest kaldı.
- **Soğuk yedek:** `~/Library/Application Support/Loadvian/authority-v1.1.0-pre-v1.2-20261212/` (dizin `0700`, dosyalar `0600`).
  - `authority.sqlite3` SHA-256 `c001c928…465aa`: kaynakla aynı.
  - `integrity_check` sonucu ok, `user_version` 5.
  - Önceki yedekler korundu: `authority.pre-v5-from-v3.sqlite3` ve `authority-v1.0.0-preupgrade-20261211/`.
- **v1.1.0 uygulaması:** değiştirilmeden `~/Applications/Loadvian-1.1.0.app` konumuna taşındı. `codesign --verify --deep --strict` başarılı. Uygulama, yardımcı servis ve CLI birlikte duruyor.

## C. Kurulum ve production migrasyonu

- **Kurulum:** uygulama, kabul edilen DMG'den `ditto` ile `/Applications/Loadvian.app` konumuna kopyalandı. İmza ve Gatekeeper kontrolleri `accepted`.
- **Başlatma:** uygulama açılınca servisi kendisi başlattı. Migrasyon, servisin normal sahiplik mekanizmasıyla yapıldı.
- **Sonuç:** şema 5'ten 6'ya geçti. Yedek `authority.pre-v6-from-v5.sqlite3` oluştu (`0600`, integrity ok, `user_version` 5).
- **Kayıt kontrolü:** yedeğin tablo satır sayıları soğuk kopyayla birebir aynı (audit 63, daemon_instances 14, production_activation 1, diğer tablolar 0).
- **Durum:** servis `normal` modda. Önceki kapanış temiz olarak kaydedildi. Veri kaybı veya yeniden oluşturma yok.

## D. Sürümler

| Bileşen | Değer |
|---|---|
| Uygulama | 1.2.0 (1.2.0) |
| CLI | `loadvian 1.2.0` |
| Servis | `loadviand 1.2.0`, protokol 6 |
| Production şeması | 6 |
| Kaynak | `c3dbe8c` |

## E. Mevcut veri ve işlevlerin korunması

- **Kayıtlar:** production durumu, onaylar, lease, oturum ve iş yükleri migrasyondan önce ve sonra aynı. Aktivasyon kapalı, 0 cihaz. Ayarlar (`defaults`) değişmedi.
- **Görünümler:** Genel Bakış, Kaynaklar, Simülatörler (20 cihaz, yönetilen 0) ve Depolama gerçek verilerle çalışıyor. CLI ve servis doğru yanıt veriyor.
- **Simülatör:** başlatma, oluşturma veya silme yapılmadı.

## F. V-2107: Gerçek veriyle Temizlik Planlama — **GEÇTİ**

- Bellek baskısı normaldi. Depolama taraması tamamlandı ve tüm kategoriler ölçüldü ("Tüm klasörler tam ölçüldü").
- Planlama görünümü gerçek verilerle görüldü:

| Grup | Öğe |
|---|---|
| Olası uygun | 0 |
| İnceleme gerekli | 86 |
| Yetersiz kanıt | 1 |
| Etkin iş nedeniyle engelli | 6 |
| Korunan | 26 |

- "Yalnızca plan" etiketi görünüyor; hiçbir öğe seçilemiyor ve yürütme yok. Dosya taşınmadı veya silinmedi.

## G. V-2201 + V-2301: Tek AI envanteri — **İKİSİ DE GEÇTİ**

- **Tarama:** uygulamadan, normal bellek baskısında, tüm sağlayıcılar için tek tarama başlatıldı. Durum: Tam.
  - 187.320 öğe, 8 saniye, paylaşılan 3 konum (her biri bir kez sayıldı).
- **Gözlenen sürümler (5 varyant):**
  - Claude Code CLI 2.1.337
  - Claude Desktop 19.9903.1 (gömülü 2.1.341 ve 2.1.345)
  - Cursor IDE 3.34.8
  - Codex CLI 0.177.0-alpha.2.1
  - Codex Desktop 26.1209.21633
- **Toplamlar:**
  - mantıksal 64,16 GB
  - ayrılmış 64,41 GB
  - korunan 64,41 GB
  - bilinmeyen 1,48 GB
  - paylaşılmayan alan: kullanılamaz (dosya sistemi bildirmiyor)
- **Sağlayıcı bazında (ayrılmış alan / dosya):**

| Aile | Ayrılmış | Dosya | Tamlık |
|---|---|---|---|
| Claude | 20,46 GB | 18.199 | tam |
| Cursor | 40,81 GB | 124.803 | tam, 6 bilinen kök |
| Codex | 3,14 GB | 26.642 | tam, paylaşılan `~/.codex` |

- **Yaş dağılımı (dosya sayısı):**

| 0–7 g | 8–30 g | 31–90 g | 91–180 g | 181–365 g | >365 g | Bilinmiyor |
|---|---|---|---|---|---|---|
| 52.881 | 39.272 | 34.051 | 15.530 | 26.742 | 1.165 | 3 |

  Gelecek tarihli 3 dosya ayrıca gösterildi.
- **Ölçüm belirsizliği:** yaş, son kullanım değil, değiştirilme zamanıdır.
- **Temizlik İncelemesi:** 0 doğrulanmış aday, 14 inceleme gerekli, 44 korunan, 25 bilinmeyen.
- **Uyumluluk:** gözlenen tüm sürümler, uyumluluk kaydındaki doğrulanmış sürümlerle eşleşiyor.
- **Bulgu (TD-M8F2C-01):** statik kayıt, Cursor ve Codex dosya envanteri için hâlâ "bu Mac'te gerçek çalışma eksik" diyor. İmzalı aday ve kayıt değiştirilmedi; bu düzeltme ayrı onaylı bir aday güncellemesi gerektiriyor.

## H. V-2401: Production geçmişi ve proje kaydı — **GEÇTİ (production kapsamı)**

- **Kaydetme:** açık "Anlık Görüntüyü Kaydet" eylemiyle 3 aile anlık görüntüsü servise kaydedildi. Kayıt zamanı 2026-12-11T22:56:41Z.
- **Doğrulama:** CLI'den liste okundu; sürümler, `complete` ve `valid` durumları doğrulandı.
- **Provenance:** IPC sözleşmesinde `client_reported_validated`. Uygulama "hizmet tarafından yapısal olarak doğrulanır" metnini gösteriyor. CLI JSON çıktısı bu alanı yazdırmıyor (TD-M8F2C-04).
- **Büyüme görünümü:** başlangıç noktası ve tüm pencerelerde "Yetersiz geçmiş" görünüyor. Büyüme sayısı üretilmedi.
- **Proje kaydı:** "Loadvian" projesi servis üzerinden kaydedildi (CLI, `storage` komut grubu).
  - Uygulamada ve CLI'de görünüyor.
  - Taramadan sonra atıf "Olası" (Claude, 238,7 MB). Kesin sahiplik iddiası yok.
  - Proje dizini taranmadı ve değişmedi (dizin listesinin özeti öncesi ve sonrası aynı, `git status` temiz).
- **Kalanlar:**
  - Gerçek büyüme için ileri tarihte ikinci bir karşılaştırılabilir tarama gerekiyor (V-2402).
  - "Servis çalışmıyor" ve "uyumsuz servis" durumları yalnızca testlerle kapsandı.
  - Kaydı silme testi yapılmadı; kayıt korunuyor.

## I. Kalıcılık ve gizlilik

- **Yeniden başlatma:** uygulama "Çık" ile kapatıldı (servis temiz durdu) ve yeniden açıldı.
  - Sürüm 1.2.0, protokol 6, şema 6, mod normal.
  - Geçmiş (3 kayıt) ve proje kaydı korundu.
  - Aktivasyon kapalı; ayarlar aynı.
- **AI temizliği:** yürütme yok; kurulu binary'ler M8-F.2B'de denetlenen imzalı binary'lerle aynı. Otomatik temizlik ve seçilebilir öğe yok. Çalıştırılabilir AI planı yok.
- **Sağlayıcı verisi:** okunmadı, taşınmadı ve değiştirilmedi.
- **Simülatör ve süreçler:** simülatör kullanılmadı. HayırMatik ve diğer süreçlere dokunulmadı.

## J. Ekran görüntüleri ve gözlenen sınırlamalar

- **Ekran görüntüleri:** 23 adet, git tarafından yok sayılan `private/m8-f2c/` klasöründe. Kişisel proje adları ve yollar içerdiği için repoya eklenmedi.
  - Kapsam: Genel Bakış, Kaynaklar, Simülatörler, Depolama, Temizlik Planlama, AI Genel Bakış, Sağlayıcılar, Yaş dağılımı, Büyüme, Projeler, İnceleme, Uyumluluk, yeniden başlatma sonrası Büyüme.
- **Kusurlar (kritik değil):**
  - TD-M8F2C-02: temizlik inceleme metni "Loadvian 1.1" diyor.
  - TD-M8F2C-03: CLI ile yapılan kayıt, geçmiş yeniden yüklenene kadar Projeler listesinde görünmüyor.
  - TD-M8F2C-04: CLI JSON çıktısında provenance alanı yok.

## K. Rollback durumu

Rollback gerekmedi. Geri dönüş için hazır olanlar:
- v1.1.0 uygulaması `~/Applications/Loadvian-1.1.0.app`
- `authority.pre-v6-from-v5.sqlite3`
- soğuk kopya
- prosedür: `docs/upgrade-and-rollback.md` §8

## L. Public yayın öncesi kalan engeller

1. TD-M8F2C-01: uyumluluk kaydı ifadesi; ayrı onaylı aday güncellemesi ve yeni imza/notarization gerekiyor.
2. TD-M8F2C-02: sürüm adı geçen metin; aynı güncellemede düzeltilmeli.
3. Yayın notlarının son hali ve PO ifade onayı.
4. M8-F.3: push, merge, tag, GitHub Release, Homebrew ve web sitesi; hiçbiri yetkili değil.

V-2402 (gerçek büyüme) zamana bağlı bir izleme maddesi; yayın engeli olarak önerilmiyor.

## M. Öneri

**GO (yerel production kullanımı):** §22 kriterleri karşılandı. V-2401 production kapsamında geçti.

**Public yayın için NO-GO:** L1 ve L2 düzeltilip yeni bir imzalı aday hazırlanana kadar.

## N. Yerel kurulum durumu

- Loadvian 1.2.0 `/Applications/Loadvian.app` konumunda kurulu ve çalışıyor; production deposu şema 6'da.
- v1.1.0 yedek uygulaması ve tüm yedekler korunuyor.
- M8-F.2C için commit atılmadı; dokümantasyon değişiklikleri çalışma ağacında bekliyor.
- Push, tag veya yayın yapılmadı.
