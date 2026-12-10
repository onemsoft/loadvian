# M5-C Üretime Hazırlık Raporu

Tarih: 2026-12-10. Durum: **TAMAMLANDI — belgelenmiş sınırlamalarla (PO nihai kabulü, 2026-12-10, D-127).** İmzalı ve notarize edilmiş v1.0.0 DMG kabul edildi; yayınlanmadı, push yok.

## 1. Başlangıç noktası

M5-B, yerel commit `bf593d7` ("feat(m5-b): polish native product experience and user-facing language") ile kayda geçti. M5-B yeniden açılmadı.

## 2. Tamamlanan işler

| Alan | Sonuç | Kanıt |
|---|---|---|
| Temiz kurulum (C-1) | `loadviand run`, uygulama olmadan da `~/Library/Application Support/Loadvian` ve `authority/` klasörlerini 0700 ve sahip denetimiyle kendisi oluşturuyor. | Boş bir `HOME` ile çalıştırıldı. Klasörler `drwx------` oluştu, `production status` `enabled:false` döndü ve hizmet `drained=true` ile durdu. |
| Legacy otorite (C-2) | Tek yönlü, koruyucu kapı. Legacy `srmd` algılandığı sürece etkinleştirme ve etkin kapsam değişiklikleri (`enroll`, `lease`, güç, build yetkisi) `legacy_authority_running` ile reddediliyor. Gözlem ve kapatma çalışmaya devam ediyor. Hiçbir süreç sinyallenmiyor, legacy veri okunmuyor ya da silinmiyor. | `ProductionServerTests` 4/4 (yeni test dahil), D-121 |
| Bildirim izni (C-3) | Yeni bundle id altında durum "İzin henüz istenmedi". İzin penceresini onaylamak kullanıcıya ait. | Ayarlar ekran görüntüsü |
| Eski build çıktıları (C-4) | Listelendi, silinmedi: `build/Simulator Resource Manager.app`, `.build/{debug,release}/srm` ve `srmd` | Onay bekliyor |
| Hizmet yaşam döngüsü | Mevcut davranış gözden geçirildi ve yeterli bulundu. Uygulama başlatmadan önce soketi yokluyor, instance lock ikinci bir hizmeti reddediyor. Bayat soket yeniden bağlanırken temizleniyor, yeniden bağlanma 1–30 sn arası sınırlı geri çekilmeyle yapılıyor. Uygulama yalnızca kendi başlattığı hizmeti kapanışta durduruyor. | `docs/app.md` |
| İsteğe bağlı başlangıç (D-122) | Ayarlar → Başlangıç bölümünde iki seçenek var, ikisi de varsayılan olarak kapalı: "Oturum açılışında Loadvian'ı aç" (`SMAppService`, Giriş Öğeleri'nde görünür) ve "Açılışta arka plan hizmetini başlat". LaunchAgent yok, root yok, kopya hizmet yok. | `testPreferencesRoundTrip…` ve ekran görüntüsü |
| Sürüm (D-123) | Genel sürüm `1.0.0` (CLI, hizmet, MCP ve Hakkında sayfası). "Beta" rozeti kaldırıldı. Protokol 4, şema ve kimlikler değişmedi. | `loadvian version` ve `loadviand version` çıktıları |
| Release betiği | CLI pakete eklendi (`Contents/Helpers/loadvian`). `scripts/release/package-release.sh`: Developer ID ile içten dışa imzalama, Hardened Runtime, zaman damgası, DMG, `NOTARIZE=1` ile notarization ve staple. Ad-hoc imza ve sonek içeren sürüm reddediliyor. | Kimlik verilmeden çalıştırıldı ve beklendiği gibi `exit 78` döndü. |
| Metin ve kalite | Aktivasyon metinleri artık terminal yolunu da anıyor (`loadvian production activate`). Depolama terimleri sadeleştirildi. İki metin alanına erişilebilirlik etiketi eklendi. EN arayüz ve dar pencere (920 pt) kontrol edildi. | `LocalizationCatalogTests` 4/4 ve `m5-c-screenshots/` |

## 3. Kaynak yükü ölçümleri (gerçek, tek çalıştırma)

Koşullar: Mac16,1 M4, 16 GiB, macOS 27.2.1, Xcode 27.2, release build. Bellek basıncı WARN, swap 3,0/4,0 GiB, kullanıcının normal yükü açıktı. Pencereler 60 sn sürdü. Ayrıntılar `docs/benchmarks/m5-c-overhead.md` dosyasında.

| Durum | Hizmet | Uygulama | Toplam |
|---|---|---|---|
| Yalnızca hizmet | 5,4 MiB · %0,87 | – | 5,4 MiB |
| Pencere açık | 6,4 MiB · %0,94 | 116,9 MiB · %2,19 | ≈123 MiB · ≈%3,1 |
| Yalnızca menü çubuğu | 6,3 MiB · %0,82–0,84 | 67–120 MiB · %0,48–0,63 | ≈74–126 MiB · ≈%1,3–1,5 |

Notlar:
- Bellek değerleri `phys_footprint`.
- CPU değerleri tek çekirdeğin yüzdesi.
- Ölçüm pencerelerinde disk yazımı 0 B. Hizmetin başlangıçtan beri toplam yazımı 160 KiB.
- Uygulama paketi 20 MiB, durum klasörü 180 KiB.
- Sonuç: Yük düşük ve ölçüldü. RAM, SSD ömrü ya da build hızı kazancı iddia edilmiyor.
- Enerji tüketimi ve uyanma sayısı root gerektirdiği için ölçülmedi (S-1902).
- Hizmetin boşta CPU kullanımı v1.x için iyileştirme adayı (S-1901).

## 4. Politika doğrulaması

Yeni pilot yapılmadı. İlgili mevcut testler hedefli olarak çalıştırıldı ve tümü geçti:

| Test paketi | Sonuç |
|---|---|
| PolicyKit | 11/11 |
| LeaseKit | 15/15 |
| SRMDaemon (Authority, Coordinator, Server, Production…) | 83/83 |
| SRMCLI | 46/46 |
| SRMMCP | 6/6 |
| SRMAppCore | 33/33 |

Bu testler şunları kapsıyor:
- basınç, swap etkinliği ve depolama;
- bilinmeyen ve bayat veriler;
- WAIT/ALLOW/DENY kararları ve kuyruk;
- özel tahsis;
- varsayılan olarak kapalı aktivasyon.

Eşikler hâlâ referans Mac'e göre başlangıç değerleri ve evrensel olarak kalibre edilmiş değiller.

## 5. Ajan uyumluluğu

| İstemci | Sonuç |
|---|---|
| Claude Code 2.1.337 | **Doğrulandı.** Yalıtılmış `--strict-mcp-config` ile `loadvian` sunucusu bulundu ve `get_host_status` yapılandırılmış sonuç döndü. Tek çağrı yapıldı, maliyeti yaklaşık 0,005 USD. |
| MCP protokolü | `initialize` sunucu bilgisini `loadvian` / `Loadvian` / 1.0.0 olarak döndürdü. `tools/list` 13 salt okunur araç listeledi. |
| Cursor 3.33.38 | **Kısmen doğrulandı.** Yalıtılmış klasördeki `.cursor/mcp.json` okundu ve `loadvian` sunucusu kaydedildi. Bağlantı ve araç çağrısı doğrulanamadı: proje sunucusunun Cursor'da kullanıcı tarafından etkinleştirilmesi gerekiyor. |
| Codex | **Doğrulanmadı.** Codex CLI bu Mac'te kurulu değil. |

Hiçbir global yapılandırma değiştirilmedi ve üretim koordinasyonu açılmadı.

## 6. İmzalama ve notarization

- Anahtar zincirinde 2 adet "Apple Development" kimliği var, **Developer ID Application kimliği yok**.
- `notarytool` 1.1.4 ve `stapler` mevcut.
- Mevcut paket ad-hoc imzalı ve `spctl` tarafından reddediliyor. Bu bir yerel geliştirici build'i için beklenen sonuç.

Genel sürüm için ön koşullar (PO):
1. Developer ID Application sertifikası.
2. `xcrun notarytool store-credentials` ile bir anahtar zinciri profili.

Hiçbir şey Apple'a yüklenmedi ve yayınlanmadı.

## 7. Bağımsız inceleme

Codex CLI kurulu olmadığı için inceleme Codex ile yapılamadı. Bunun yerine, değişikliklere bağlamsız bakan ayrı bir Claude incelemesi yapıldı. Bulgular aşağıda.

Sonuç: **P0 ve P1 bulgusu yok.** Kapının tüm aktif mutasyon yollarını kapsadığı, ürün klasörünün güvensiz durumda değişiklik yapmadan reddedildiği ve kopya hizmet başlatılmadığı doğrulandı. Düzeltilen P2'ler:
- Açılışta hizmet başlatılmadan önce hedefin hâlâ "Bu Mac" olduğu yeniden denetleniyor.
- Giriş öğesi durumu uygulama öne geldiğinde yeniden okunuyor.
- Release betiği: katı sürüm kalıbı, geçici klasör için `trap`, `ditto`, notarization hatasında tanı bilgisi; uygulamaya hatalı staple kaldırıldı.
- Ölçüm aracı PID yeniden kullanımına karşı korundu.
- İncelemenin işaret ettiği dağıtım boşluğu kapatıldı: CLI (`loadvian`, ajanların MCP sunucusu) artık `Loadvian.app/Contents/Helpers/loadvian` olarak pakete dahil ve imzalanıyor.

Backlog'a alınanlar: S-1904 (uygulamanın ayrıca notarize edilmesi), S-1905 (legacy probe önbelleği), S-1906 (status içinde legacy bilgisi), S-1907 (kuyrukta gereksiz kapasite rezervi, önceden vardı).

## 8. Sınırlamalar

- C-2 tek yönlü bir kapı. Sonradan başlatılan bir legacy `srmd` engellenmiyor.
- Bildirim izni ve teslimi kullanıcı onayı ve Developer ID imzası gerektiriyor (S-1801, S-1802).
- Giriş öğesi kaydı gerçek sistemde denenmedi, sistem ayarı değiştiği için kullanıcı onayı gerekiyor.
- Ölçümler tek çalıştırma ve WARN basınç altında yapıldı.
- Codex ve Cursor için uçtan uca doğrulama eksik (S-1903).

## 9. M5-D kararı

**Koşullu GO.** Web sitesi işi kod tarafını değiştirmiyor ve sürüm 1.0.0 metinleri hazır. Ancak sitede indirme bağlantısı yayınlanmadan önce iki şey tamamlanmalı:
1. Developer ID imzası ve notarization.
2. Codex ve Cursor uyumluluk iddialarının ya doğrulanması ya da sitede "doğrulanmadı" olarak yazılması.

## 10. Git durumu

- Değişiklikler commit edilmedi, M5-C commit'i PO kabulünü bekliyor.
- Push yapılmadı.
- Değiştirilen ve eklenen dosyaların listesi bölüm 2'deki işlere karşılık geliyor.

## 11. Son release kapısı (koşullu kabul sonrası)

Koşullu kabul sonrası M5-C commit'i: `71e74c0`. Aşağıdaki maddeler bu commit'ten sonra yapıldı.

| Madde | Sonuç | Kanıt |
|---|---|---|
| Genel Bakış durumu (D-125) | "Mac'inizde yeterli kaynak var" mesajı artık yalnızca basınç, swap-out hızı ve boş disk alanı ölçülmüşse ve bağlı hizmetin politikası kısıtlı değilse gösteriliyor. Diğer durumlarda iki yeni başlıktan biri gösteriliyor: "Kaynak politikası temkinli" ya da "Durum henüz tam bilinmiyor". Menü çubuğu da aynı modeli kullanıyor. Kaynak durumu, hizmet bağlantısı ve aktif yönetim ayrı tutuluyor. | `testConditionClaimsHeadroomOnlyWhenCompleteAndPolicyAllows`, `m5-c-screenshots/overview-en-condition.png` |
| Başlangıç metinleri | Önceden "Oturum açılışında asla başlamaz" diyen üç metin, Ayarlar → Başlangıç seçeneklerine uygun hale getirildi. | `LocalizationCatalogTests` 4/4 |
| Legacy güvenliği (D-126) | Legacy hizmet Loadvian'dan sonra başlarsa her istekte anında algılanıyor. Engellenenler: tahsis yenileme, kuyruktan tahsis verme ve kuyruktan iş kabul etme (S-1907 kapandı). Mevcut tahsisler kendi süresi dolunca bitiyor. Bırakma, kapatma ve tamamlama işlemleri çalışmaya devam ediyor. Çalışan build'ler durdurulmuyor. Durum çıktısı CLI, MCP ve uygulamada `legacyAuthority` alanını gösteriyor (S-1906 kapandı). Çift yönlü dışlama iddia edilmiyor. | `testLegacyAuthorityAppearingLaterFailsClosedForExistingLeases` ve `testLegacyAuthorityBlocksActivationAndActivatedMutations` geçti |
| İmzalama | Kalan ön koşullar ve doğrulama adımları `docs/release-signing.md` dosyasında. | Developer ID kimliği hâlâ yok |
| Kullanıcı doğrulaması | Bildirim, oturum açılışında başlatma ve arka plan hizmeti için adımlar `docs/release-signing.md` §4'te. | Sistem ayarlarına dokunulmadı |

Hedefli testler (tam regresyon çalıştırılmadı):

| Test paketi | Sonuç |
|---|---|
| SRMAppCore | 34/34 |
| SRMDaemon (Production, Coordinator, CoordinatorServer, ExecutionCoordinator) | 26/26 |
| SRMCLI | 46/46 |
| SRMMCP | 6/6 |
| IPCKit | 24/24 |

Ölçümler yeniden yapılmadı. Değişiklikler yalnızca durum mantığını etkiliyor ve ölçümleri geçersiz kılmıyor.

**Yayın için kalan ön koşullar:**
- P-1: Apple Developer üyeliği.
- P-2: Developer ID Application sertifikası.
- P-3: `notarytool` anahtar zinciri profili.
- P-4: Apple'a yükleme için açık izin.
- Bu ön koşullar tamamlandıktan sonra imzalı, notarize edilmiş ve staple edilmiş DMG doğrulanacak.
- Bildirim izni, oturum açılışında başlatma ve hizmet doğrulamasını kullanıcının yapması gerekiyor.

### 11a. Developer ID imzası (PO sertifikası kuruldu)

Notarization yapılmadan imzalı DMG üretildi ve doğrulandı. Sonuçlar:
- Uygulama, `loadviand` ve `loadvian` Developer ID (V8UM4MK8DB) ile imzalı. Her birinde Hardened Runtime ve zaman damgası var.
- Gatekeeper uygulamayı kabul ediyor.
- DMG, notarize edilmediği için beklendiği gibi reddediliyor.
- DMG'den kopyalanan uygulama açıldı ve hizmete bağlandı.

Kalan adımlar:
- P-3: `notarytool` profili.
- P-4: Apple'a yükleme izni.
- Ardından notarization, staple ve son Gatekeeper doğrulaması.

### 11b. Notarization ve dağıtım çıktısı (PO yetkisiyle)

| Madde | Sonuç |
|---|---|
| Kaynak revizyonu | `a9f9dd5`; DMG'den sonra kaynak, paket ya da betik dosyası değişmedi |
| Notarization | `32226d73-a2c2-4270-ad79-74e7e382382b`: **Accepted**, log'da 0 sorun |
| Staple | Başarılı; `stapler validate` doğruladı |
| Gatekeeper | DMG ve içindeki uygulama kabul edildi (kaynak: "Notarized Developer ID") |
| İmzalar | Uygulama, hizmet ve CLI: Developer ID (V8UM4MK8DB), Hardened Runtime ve zaman damgası mevcut |
| Açılış | DMG'den kopyalanan uygulama açıldı ve hizmete bağlandı; aktif yönetim kapalı |
| Dosya | `build/release/Loadvian-1.0.0.dmg`, 10.428.677 bayt |
| SHA-256 | `d8fbf6fac9505e00757a8d04b56541ad34d65a770b4cce3468fb5ccdc64cda31` |

İmzalama ön koşullarının tamamı kapandı. Yayın yapılmadı ve push edilmedi. Çalışma, son dağıtım kabul kapısında durdu.
