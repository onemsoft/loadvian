# M21 — Production Readiness planı

Tarih: 2026-12-25 · Kabul edilen geliştirme tabanı: `4d922f92367b3f4c5e062c2775998a39e250186d` (D-435) · Ürün sahibi kararı: D-436 · Hedef sürüm: 1.6.0

Ürün sahibi planı 2026-12-25'te şu değişikliklerle onayladı: Yol A ve Yol B aynı M21 kapsamında tamamlanır, Yol B sonraki sürüme kalmaz; önce kod paketi gelir; tek tam regresyon ve tek fark denetimi nihai adayda yapılır; ara sürüm imzalanmaz ve kurulmaz.

Bu belge bir silme, indirme, imza, kurulum veya yayın izni değildir. Yetkiler 2026-12-25 kararıyla kaynakta açıktır (D-438); bağımsız denetimin kabul etmediği imzadan önce kapatılır. Kontrollerin nesneleri ve geçme koşulları `docs/phases/m21-validation-plans.md` belgesindedir.

## 1. Sıra

| Sıra | İş | Kim | Onay | Durum |
|---|---|---|---|---|
| 1 | Kod paketi: TD-4021, TD-4022, TD-4028 (N-1 ve Git index), V-4009 ve V-4010 için deneme yolu | Claude | verildi (D-436) | geliştirildi, hedefli testler geçti; bağımsız incelemesi 7. adımda |
| 2 | V-4013: iki geçici iOS 27.2 simülatörü (iPhone, iPad) | Claude; kodu ürün sahibi yazar | verildi | **CONDITIONAL PASS** (2026-12-25, ürün sahibi); geç kod ve gerçek kiralama retleri yalnızca otomatik testlerle doğrulandı |
| 3 | V-4010: SwiftPM, sonra Xcode, sonra Next.js | Claude; kodu ürün sahibi yazar | her biri ayrı, verildi | **üçü de geçti** (2026-12-25) |
| 4 | V-4009: ayrı geçici runtime | Claude; kodu ürün sahibi yazar | indirme ve kaldırma ayrı ayrı, verildi | **geçti** (2026-12-25); kaldırma sırasında kesinti fiziksel olarak denenmedi |
| 5 | Yetki kararları: her sağlayıcı kendi kanıtıyla | Ürün sahibi | verildi | **beşi de açıldı** (D-438), denetim şartıyla |
| 6 | Nihai aday SHA | Claude | – | §5 |
| 7 | Tek tam regresyon ve bağımsız fark denetimi (`4d922f9` ile nihai aday arası, D-437 servis düzeltmesi dahil) | Claude ve ayrı oturum | – | regresyon geçti (§5); denetim bekliyor |
| 8 | V-2901 ve V-4012: elle arayüz ve erişilebilirlik, nihai adayda | Ürün sahibi | – | yapıldı, 2026-12-26 (ürün sahibi bildirdi) |
| 9 | İmza, notarization, yerel kurulum | Claude | ayrı ayrı | bekliyor |
| 10 | V-4011: imzalı ve kurulu nihai adayla uzun kullanım | Ürün sahibi kullanır, Claude ölçer | – | bekliyor |

Güvenlik için önemli bir bulgu çıkmadıkça tam denetim tekrarlanmaz. 8. adımda bir hata bulunursa yalnızca o fark incelenir.

## 2. Kod paketi

| İş | Ne yapıldı | Kanıt |
|---|---|---|
| **TD-4021, onay** | Uygulamada tek nesne için tek onay penceresi (simülatör, runtime, klasör, kalan bölüm); CLI'da `artifacts --remove`, `--finish`, `--leftovers`. Yetki kapalıyken düğme görünmez, CLI `not_released` ile reddeder | `ArtifactCleanupTests`, `SimulatorMaintenanceTests`, sentetik verili ekran görüntüleri |
| **TD-4021, kurtarma** | Yarıda kalan işlem, mevcut `CleanupReconciler` içinde kendi kaydından sonuçlandırılır; ikinci bir kurtarma motoru yoktur. Tam klasör yerine döner, yarım silinen klasör gösterilir ve yalnızca yeni bir onayla bitirilir. Runtime için sonuç listeden okunur. Sıfırlamanın olup olmadığı dışarıdan bilinemez: kullanıcı bakar ve bırakır | Her aşamada kesinti testi; gerçek yalıtılmış servisle rezervasyon testi |
| **TD-4022** | Kilit yerine atomik taşıma: klasör taşındıktan sonra Next.js'in kendi kilidi, çalışan programlar ve açık dosyalar mühürlü klasörde yeniden denetlenir. Kilidi olmayan Next.js sürümü reddedilir | Sentetik testler; gerçek Next.js 16.4.6 ile 28 zamanlama: hiçbir derleme bozulmadı (§3) |
| **N-1 (a)** | Reddedilen onay sorusu hiçbir komut ve rezervasyon başlatmaz | `testADeclinedQuestionStartsNothing` |
| **N-1 (b)** | Metin olmayan index girdisi "bilinmiyor" ve ret olur | `testANameThatIsNoTextIsNoAnswer` |
| **Git index** | Sondaki SHA-1 zorunlu; bozuk, eksik, kısa, sıfır (`index.skipHash`) veya bilinmeyen uzantılı index reddedilir. Onaya bağlıdır: sonradan değişirse `git_index_changed` | `DeveloperArtifactTests` |
| **V-4009 yolu** | `maintenance remove-runtime <id> --trial-runtime <id>:<build> --socket <yalıtılmış>`: yalnızca geliştirme derlemesi, tek görüntü ve tek build, kurulu servis çalışmıyorken; iOS 26.5 ve 27.2 hiçbir zaman | `testARuntimeTrialIsExactlyOneImage` |
| **V-4010 yolu** | İşaretli deneme klasörünün içindeki projeler (`--test-home`) | `testTheCommandRemovesOnlyInATestHome` |

**Aday:** `f80125b` (V-4013 sırasında bulunan servis hatası D-437 ile düzeltildi; önceki aday `f308b96`). Sonraki commit'ler yalnızca belgedir. Etkilenen modüllerin hedefli testleri (StorageKit, SRMAppCore, SRMCLI, SRMMCP ve servisin temizlik testleri): 637 geçti, 14 atlandı, 0 başarısız. Yayın derlemesi (release) hatasız. Bu bir tam regresyon değildir; o, nihai adayda bir kez yapılacak.

## 3. Next.js: ne korunur, ne korunmaz

Gerçek Next.js 16.4.6 ile, bu iş için oluşturulmuş geçici bir projede ölçüldü. Bu, V-4010'un yerine geçen bir fiziksel doğrulama değildir.

- 28 derleme, silmenin 0 ile 1.490 ms sonrasında başlatıldı: 22 ret, 3 silme, 3 "korundu". Bütün derlemeler başarılı bitti, kaynak dosyalar aynı kaldı.
- Çalışan `next dev` ve `next start`, proje klasöründen veya başka yerden başlatılmış olsa da bulundu.
- **Kalan sınır:** projeyi argümanlarında, çalışma klasöründe ve açık dosyalarında göstermeyen özel bir sunucu görülmez. Zararı: yeniden üretilebilir çıktı gider, sunucu yeniden başlatılır.
- **Geri alma sözü yoktur.** Silme başlamadan önceki her şüphede klasör geri konur; silme başladıktan sonra klasör geri getirilemez. Onay penceresi bunu söyler.

## 4. Yetkilerin açılma koşulları

Bir sağlayıcının başarısı diğerini açmaz. Başarısız olan kapalı kalır ve diğerlerinin yayınını engellemez.

| Yetki | Fiziksel kontrol | Sonra |
|---|---|---|
| `simulatorReset` | V-4013 | kanıt, fark denetimi, ürün sahibinin ayrı kararı |
| `developerArtifacts`: `swiftpm_build` | V-4010, SwiftPM | aynı |
| `developerArtifacts`: `xcode_build` | V-4010, Xcode | aynı |
| `developerArtifacts`: `next_build` | V-4010, Next.js | **kapatıldı (D-439)**: bağımsız denetim NO-GO, bulgu F-1; yalnızca gösterilir (TD-4029) |
| `runtimeRemoval` | V-4009 | aynı |

## 5. Nihai aday

**Kaynak SHA: `30d2f117d7e986f78291dbde5574de850d12ea43`** (yerel, gönderilmedi). Sonraki commit'ler yalnızca belgedir; denetimden önce `git diff 30d2f11 HEAD -- Sources Tests Package.swift scripts benchmarks` boş olmalıdır. Kanıtlar: `build/validation-m21/final-30d2f11/` (yerel).

| Kontrol | Sonuç |
|---|---|
| Tam regresyon, tek koşu, bellek baskısı normal | 1.063 test, 0 başarısız. Fiziksel simülatör ve ölçüm testleri bu koşuda bilerek atlanır; paralel koşu atlananları saymaz |
| Benchmark betikleri, push koruması, deneme betiği testleri | 75, 19 ve 6 kontrol geçti |
| Yayın derlemesi (app, CLI, servis) | hatasız |
| Yayın programları, sentetik klasörler | 39 kontrolün 39'u geçti: retler (terminal yok, yanlış metin, başka kurulumun CLI'ı, açık dosya), deneme seçenekleri kapalı, üç tür silindi, kapsam dışı aynı, runtime'lar korunuyor, yalıtılmış servisle sıfırlama ve kaldırma yok, MCP'de silen araç yok |
| İmzalı 1.5.0 ile karışık sürümler | yarım işlem varken 1.5.0 servisi temizliği `store_unavailable` ile reddeder, 1.6.0'a dönünce `recover` sonuçlandırır; 1.6.0 CLI + 1.5.0 servisi: proje çıktısı silme reddedilir, klasör aynı kalır; DerivedData temizliği iki yönde çalışır |
| Performans | hedeflerin hepsi karşılandı; açık pencerede işlemci %1,00 ile **tam sınırda** (`docs/benchmarks/m21-performance.md`) |

**Bu kontrollerin düzelttiği:** açılan sıfırlama ve runtime yetkileri, başka bir servisle (`--socket`) de geçerli olacaktı; o servis bu Mac'in kiralamalarını bilmez. Artık yalnızca üretim servisinin yanında geçerlidir (D-438). Bir test gerçek kullanıcı klasörüne iki kayıt dosyası yazmıştı; dosyalar silindi, test kendi klasörünü kullanıyor.

### Bağımsız denetim ve yanıtlar (D-439)

`docs/reviews/v1.6.0-final-independent-review.md` (`30d2f11`): kritik ve yüksek bulgu yok, 2 orta, 4 düşük. SwiftPM ve Xcode GO; sıfırlama, runtime kaldırma, teknik kabul ve imza hazırlığı CONDITIONAL GO; Next.js NO-GO.

| Koşul | Durum |
|---|---|
| `next_build` kapalı, metinler ve testler uyarlandı | yapıldı, `0fae368` |
| Onay penceresi gerçek servisle: sentetik derleme çıktısı ve kalan bölüm | **geçti** (2026-12-26, geliştirme derlemesi, işaretli test klasörü). İki hata bulundu ve düzeltildi: derleme çıktıları kartı hiç görünmüyordu; pencere sonucu göstermeden kapanıyordu. Düzeltmeden sonra: kalan bölüm silindi, okuma sırasında değişen klasör reddedildi, yeniden denetimden sonra silindi, sonuç göründü, kapsam dışındaki dosyalar aynı |
| Onay penceresiyle bir geçici simülatörün sıfırlanması | **geçti** (2026-12-26, ürün sahibinin onayıyla, `Loadvian-M21-Pencere`, iPhone 17 Pro, iOS 27.2): içine yazılan işaret kayboldu, veri klasörü 600 MB'tan 18 MB'a indi, sonuç göründü, boş alan 140,7 MB arttı; üç kişisel simülatör değişmedi; geçici simülatör silindi. Geliştirme derlemesi ve yalıtılmış servis |
| Sürüm notlarında sıfırlama ve runtime kaldırmanın nasıl denendiği | yapıldı, `0fae368` |
| F-3, F-4, F-6 kayıtlı | TD-4030, TD-4031, TD-4032 |

`0fae368` ile yapılanlar: değişen parçaların 97 testi geçti; yayın derlemesinin 36 uçtan uca kontrolü geçti (Next.js reddedilir ve klasörü durur; 1.5.0 ile karışık sürümler dahil; `build/validation-m21/final-0fae368/`). Tam regresyon yinelenmedi.

**Yeni aday: `456f6c50505f69a770d6eed023c0842f8f95d53e`.** Sonraki commit'ler yalnızca belgedir; yalnızca `30d2f11..456f6c5` farkı incelenir. `0fae368` sonrasında yalnızca uygulama (`Sources/SRMApp`) değişti.

**Açık:** V-4011 (imzalı ve kurulu adayla), TD-4018 ve TD-4020 (uzun kullanım).

**İkinci bakış (`30d2f11..456f6c5`, 2026-12-26):** teknik kabul GO (açık nokta S-1), sıfırlama, SwiftPM ve Xcode GO, runtime kaldırma CONDITIONAL GO (penceresi gerçek bir runtime ile denenmedi; koşulu olan sürüm notu yerine getirildi), Next.js kapalı, imza hazırlığı tek paketleme için GO. S-1 = V-4014, yayından önce. Pencere denemesinin ekran görüntüleri denetimden sonra `build/validation-m21/window-r3/screens/` altına kopyalandı (yerel).
