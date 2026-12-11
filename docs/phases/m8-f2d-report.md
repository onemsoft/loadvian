# M8-F.2D — Final Release Candidate Update — Faz Raporu

**Tarih:** 2026-12-12 · **Kararlar:** D-212, D-213 · **Öneri:** M8-F.3 için GO (koşul: bölüm J'deki geçmiş bulgusunun PO tarafından değerlendirilmesi)

## A. M8-F.2C kabul kaydı

M8-F.2C kabulü ve v1.2.0'ın yerel production kullanımı için onaylanması **D-212** olarak kaydedildi.

| Doğrulama | Durum |
|---|---|
| V-2107 | Geçti |
| V-2201 | Geçti |
| V-2301 | Geçti |
| V-2401 | Geçti (production kapsamı) |
| V-2402 | Zamana bağlı izleme maddesi; yayın engeli değil |

## B. TD-M8F2C-01…04

| Madde | Durum |
|---|---|
| 01 Uyumluluk kaydı | **Çözüldü.** Ayrıntılar C bölümünde. |
| 02 "Loadvian 1.1" metni | **Çözüldü.** EN/TR metinler sürüm adı içermiyor ("bu sürümde yalnızca planlar"). Metin kataloğunda başka eski sürüm adı yok; test eklendi. |
| 03 Proje listesinin yenilenmemesi | **Çözüldü.** Projeler sekmesi her açıldığında kaydı servisten bir kez yeniden yüklüyor. Sürekli sorgulama yok; IPC, şema ve dosya taraması değişmedi. |
| 04 CLI provenance | **Çözüldü.** `storage ai history`, `growth` ve `age` JSON çıktısına eklemeli `measurementOrigin` alanı geldi: `provenance: client_reported_validated`, `measuredBy: client`, `serviceStructuralValidation: true`, `serviceMeasured: false`. Çevrimdışı izole depoda `provenance` alanı yok ve doğrulama `false`. |

## C. Güncellenen uyumluluk kanıtı

- **Kapsanan sürümler:**
  - Claude Code CLI 2.1.337
  - Claude Desktop 19.9903.1 (gömülü 2.1.341 ve 2.1.345)
  - Cursor IDE 3.34.8
  - Codex CLI 0.177.0-alpha.2.1
  - Codex Desktop 26.1209.21633
- **Yükseltilen yetenek:** yalnızca bu tam sürümler için metadata envanteri "doğrulandı" oldu.
  - Kanıt: "kurulu imzalı v1.2.0 uygulaması, bilinen yetkili köklerin tam meta veri envanteri, 2026-12-12 (V-2201, V-2301)"
  - Her varyanta "yalnızca bilinen kökleri kapsar" sınırlaması eklendi.
- **Değişmeyen yetenekler:**
  - kök keşfi ve sınıflandırma: kısmen doğrulandı
  - proje eşleştirme ve temizlik planlama: desteklenmiyor
  - yürütme: devre dışı
- **Gerçek doğrulama:** Codex CLI bu Mac'te arada 0.177.1 sürümüne güncellenmiş. Uygulama bunu doğru biçimde "Sürüm doğrulanmadı / Test edilmemiş sürüm" olarak gösteriyor; kanıt yeni sürüme miras kalmadı.

## D. Odaklı test sonuçları

Bellek baskısı normaldi; `-j 2` kullanıldı.

| Test paketi | Test | Hata |
|---|---|---|
| AIStorageTests | 19 | 0 |
| LocalizationCatalogTests | 7 | 0 |
| AIHistoryServicePathTests | 5 | 0 |
| AIHistoryCLITests | 5 | 0 |
| AIWorkspacePresentationTests | 8 | 0 |
| AICleanupReviewTests | 16 | 0 |
| AIHistoryServiceTests | 10 | 0 |

Yeni testlerin kapsamı:
- tam sürüm terfisi; diğer yeteneklerin değişmemesi
- kanıt metni anahtarları
- eski sürüm metni yok
- dış kayıttan sonraki yüklemede projenin görünmesi
- servis provenance değeri
- izole JSON'daki ölçüm kaynağı alanı

Mevcut testlerle de kapsananlar: bilinmeyen veya farklı sürümün test edilmemiş sayılması ve temizlik izolasyonu.

## E. Yerel kaynak commit'leri

| Commit | İçerik |
|---|---|
| `e2412b6` | Kod ve test düzeltmeleri |
| `be978f5` | M8-F.2C raporu, D-210…D-212, nihai yayın notu taslağı |

- **Nihai kaynak:** `be978f57e62bbf3737bc2377dca6e9facfeef6b4`
- **Hassas veri taraması:** temiz. Özel ekran görüntüleri git tarafından yok sayılan `private/` içinde.
- Push yapılmadı.

## F. Release build

- `be978f5`, `git archive` ile dışa aktarıldı ve mevcut `package-release.sh` ile derlendi.
- **Sürümler:** uygulama, CLI ve servis 1.2.0; protokol 6; şema 6.
- **Platform:** arm64, macOS 26.0.
- **Kaynaklar:** EN/TR mevcut.
- **Derleme dışı bırakılanlar:** 0 `DerivedDataStager` ve yürütücü sembolü; geliştirme özellikleri derleme dışı.

## G. İmza ve notarization

- **İmza:** Developer ID (V8UM4MK8DB), Hardened Runtime, zaman damgası; `codesign --deep --strict` başarılı.
- **Notarization:** `e5b720b6-9048-470a-aab2-e1ebf2b972c0` → **Accepted**, 0 sorun.
- **Staple ve Gatekeeper:** staple doğrulandı; Gatekeeper DMG'yi ve uygulamayı "Notarized Developer ID" olarak kabul etti.

## H. Nihai artifact

| Alan | Değer |
|---|---|
| Yol | `build/release/v1.2.0/rc2-be978f5/Loadvian-1.2.0.dmg` |
| Boyut | 16.747.176 bayt |
| SHA-256 | `c35f0183439025cfb0e42d83a203e4c96a8b8e2e60efd51c4d94e5b53fbb96a1` |

- **rc1:** değiştirilmeden `build/release/v1.2.0/rc1-c3dbe8c/` içinde korunuyor (SHA-256 `3b9e4346…5488c`).
- **Kayıtlar:** manifest `release/v1.2.0/RC_MANIFEST.md`; imza kanıtı `docs/release-signing.md` §8.

## I. Yerel kurulum ve smoke test

**Kurulum öncesi:**
- Aktif lease, oturum, iş yükü ve kuyruk yoktu.
- Uygulama menüden kapatıldı; servis temiz durdu.
- v6 soğuk yedeği alındı: `authority-v1.2.0-rc1-pre-rc2-20261212/`. SHA eşleşti, integrity ok, şema 6.
- rc1 uygulaması `~/Applications/Loadvian-1.2.0-rc1.app` konumuna taşındı.

**Kurulum:** rc2 kuruldu ve açıldı.

**Smoke test sonuçları:**
- Servis bağlantısı: 1.2.0, protokol 6, şema 6, mod normal. Aktivasyon kapalı.
- Loadvian proje kaydı duruyor.
- Uyumluluk görünümü yeni kanıtı gösteriyor.
- Eski sürüm metni yok.
- CLI JSON çıktısında `client_reported_validated` görünüyor.
- Proje yenilemesi fiziksel olarak doğrulandı: uygulama açıkken CLI ile geçici bir test kaydı yapıldı ve sekme yeniden açılınca listede göründü. Kayıt ardından kaldırıldı; dosyalara dokunulmadı.
- Temizlik yürütmesi yok.

## J. Mevcut geçmiş ve proje kaydı — **önemli bulgu**

- **Ne oldu:** production servis günlüğünde `2026-12-11T23:07:26Z ai history reset deleted=3` kaydı var. Bu, M8-F.2C'de kaydedilen 3 anlık görüntünün silindiğini gösteriyor.
- **Zamanlama:** sıfırlama, M8-F.2D işleri servise dokunmadan önce oldu.
- **Benim tarafımdan yapılmadı:**
  - O saatte hiçbir komutum `loadvian` çalıştırmadı.
  - Testler 23:08:51Z'den sonra çalıştı ve yalnızca izole daemon'ları veya var olmayan bir soketi kullanıyor.
- **Sıfırlamayı kim yapabilir:** servis sıfırlamayı yalnızca iki kaynaktan kabul ediyor: uygulamadaki onay iletişim kutusu veya `loadvian storage ai history reset --confirm`. Bu nedenle sıfırlamayı Mac'teki güvenilir bir istemci (uygulama veya CLI) yaptı.
- **Kurtarma mümkün değil:** bu anlık görüntüler hiçbir yedekte yok; v6 öncesi yedek kayıttan önce alınmıştı. Geri yüklenmediler ve yeni bir başlangıç noktası oluşturulmadı; ikisi de yetkili değildi.
- **Korunan:** Loadvian proje kaydı yerinde. Diğer kayıtlar (aktivasyon, cihazlar, audit) korundu.
- **Öneri:** sıfırlamayı siz yaptıysanız sorun yok. Bir sonraki tam envanteri açıkça kaydetmek yeni başlangıç noktası olur (V-2402 ile birlikte). Siz yapmadıysanız, sıfırlamanın başka bir oturum veya araç tarafından yapılmış olabileceği ayrıca incelenmeli.

## K. Nihai yayın notu özeti

`release/v1.2.0/RELEASE_NOTES.md` güncellendi:
- "Doğrulandı" ifadesi gerçek production kanıtına dayanıyor ve "yalnızca bilinen kökler" sınırı açıkça yazılı.
- Tam gözlenen sürümler listelendi.
- Geçmiş kaydı, temel çizgi ve yeniden başlatma kalıcılığı doğrulandı olarak yazıldı; ölçülmüş büyüme iddia edilmiyor.
- `measurementOrigin` açıklandı.
- Gerçek v1.1→v1.2 migrasyonu doğrulandı; v1.0→v1.2 yalnızca fikstürle test edildi.
- Referans Mac rakamlarının bir benchmark olmadığı belirtildi.
- Bekleyen işaretler kaldırıldı.
- MCP değişmedi; AI temizliği yok.
- Not yayımlanmadı.

## L. Public yayın öncesi kalan engeller

1. Yayın notu ifadesi için PO onayı.
2. J'deki geçmiş sıfırlamasının PO tarafından değerlendirilmesi. Ürün açısından engel değil; davranış tasarıma uygun.
3. M8-F.3 yetkisi: push, merge (PR #1'in durumu), tag, GitHub Release, Homebrew ve web sitesi.

Önerilen M8-F.3 sırası (hiçbiri yapılmadı):
1. Yerel dalın gözden geçirilmesi
2. Dalın push edilmesi
3. PR #1'in kapatılması veya bu dalla değiştirilmesi (D-202)
4. `main`'e merge
5. `v1.2.0` tag'i
6. rc2 DMG ve SHA-256 ile GitHub Release
7. Homebrew cask güncellemesi (sürüm ve SHA)
8. Web sitesi güncellemesi

## M. Öneri

**M8-F.3 için GO.** Bu, nihai aday rc2 ve kanıtları için geçerli. Koşullar: yayın notunun onaylanması ve J'deki bulgunun değerlendirilmesi. Bunlar dışında yayın için bilinen teknik bir engel yok.
