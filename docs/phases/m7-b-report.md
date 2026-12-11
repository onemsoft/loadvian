# M7-B Raporu: Storage Intelligence & Safe Cleanup

Tarih: 2026-12-11. Dal: `v1.1/m7-b-storage-cleanup` (`49796ed` üzerinden). Durum: **uygulandı, commit edilmedi, PO kabulünü bekliyor.**
Kararlar: D-138–D-141. Teknik doküman: [storage-cleanup.md](../storage-cleanup.md).

## 1. M7-A kapanışı

- `29dfe28`: M7-A yerel commit'i, PO onayıyla atıldı ve push edilmedi.
- `49796ed`: yedi hedefli düzeltme ayrı bir commit olarak atıldı.
  - Son kullanım zamanı yerel saat diliminde ve uygulama dilinde gösteriliyor.
  - Cihaz detayı sadeleştirildi; uzun açıklamalar yardım metnine ve "Teknik ayrıntılar" bölümüne taşındı.
  - simctl'in yaklaşık boyutu, diskte ölçülen (ayrılmış) boyut ve tahmini geri kazanılabilir üst sınır ayrı gösteriliyor.
  - Demo modunda ölçüm yapılmıyor.
  - lastUsedAt değişiminden yeniden başlatma çıkarımı yapılmıyor.
  - Ölçüm her cihaz için ayrı yapılıyor. Durdurulan bir taramada tamamlanmış cihazların sonuçları korunuyor; eksik bir toplam asla tam gibi gösterilmiyor.
  - 6 saatlik eskime eşiği ürün varsayılanı olarak belgelendi.
- **Gerçek Mac ölçümü** (salt okunur, bellek basıncı önce ve sonra normal, açık simülatör yoktu):
  - 20/20 cihaz tam ölçüldü, hata yok, 236.445 girdi tarandı, ayrılmış toplam 38,16 GB.
  - Süre 8,45 sn duvar saati (ılık önbellekle ikinci çalıştırma), CPU 0,33 sn kullanıcı + 4,18 sn sistem, en yüksek RSS 26 MB.
  - Ölçüm yanlışlıkla iki kez çalıştı; bu, M7-A raporunda açıkça yazılı.
  - Hiçbir simülatör açılmadı veya kapatılmadı.

## 2. M7-B'de yapılanlar

| Alan | Uygulama |
|---|---|
| Geliştirici depolama ekranı | "Depolamayı Tara" düğmesiyle başlayan tek, sınırlı (180 sn / 2 milyon girdi), iptal edilebilir ayrıntılı tarama. Sonuç önbelleğe alınır. Gösterilenler: disk kapasitesi ve boş alan, simülatör cihazları, paylaşılan runtime'lar (bir kez sayılır), DerivedData, test sonuçları, önbellekler, arşivler, ölçülen en büyük öğeler, tamlık ve güncellik. Bilinmeyen değer "—" olarak görünür, 0 olarak değil |
| Aday zekâsı | `CleanupPlanner` üzerine kurulu beş sınıf: Korumalı, Aktif iş nedeniyle engelli, Yetersiz kanıt, İnceleme gerekli, Onaylı işlem için potansiyel uygun. Her öğede gerekçe, etki, veri kaybı, yeniden oluşturma maliyeti, geri alınabilirlik, engeller ve ölçüm zamanı gösterilir. Hiçbir öğe varsayılan olarak seçili gelmez |
| Koruma ve sabitleme | Cihaz detayında "Sabitle" düğmesi var; sabitleme kaydı yerelde tutulur. Mevcut koruma kurallarının tamamı geçerli |
| Güvenilir onay (Q-016) | Onay yalnız uygulamanın onay sayfasında ve açık bir "anladım" işaretinden sonra verilir. Onay plan, işlem, tam kimlik (kanonik yol + inode veya UDID), risk ve süre sınırına (5 dk) bağlıdır ve tek kullanımlıktır. Ajanlar ve CLI onay veremez |
| Sınırlı yürütme | Yalnız geliştirme yapısında ve `LOADVIAN_DEV_CLEANUP_EXECUTION=1` ile çalışır. Desteklenen işlemler: DerivedData proje klasörünü Çöp Sepeti'ne taşıma ve kullanılamaz durumdaki, kapalı bir simülatörü `simctl delete` ile silme |
| Servis koordinasyonu | Protokol v5 ile `cleanup.reserve` / `cleanup.release` eklendi. Bunlara yalnız doğrulanmış uygulama erişebilir. Rezervasyon sürerken yeni build ve test başlatılamaz, ilgili cihaza güç işlemi yapılamaz. İkinci bir koordinasyon motoru yok |
| Doğrulama ve geçmiş | Öğe başına sonuç tutulur. İşlem öncesi ve sonrası boş alan ile tahmini boyut ayrı raporlanır. Kısmi hatalar gösterilir. Yerel geçmiş en fazla 200 kayıt tutar ve dosya içeriği saklamaz |
| Arayüz (EN/TR) | Tarama, inceleme, korumalı öğeler, seçim özeti, onay sayfası (geri alınamazlık, Çöp Sepeti ve yarış koşulu uyarıları), ilerleme, iptal ve sonuçlar. Yaklaşık 130 yeni anahtar eklendi |

**Yeniden kullanılan bileşenler.** Mevcut bileşenler genişletildi; ikinci bir paralel yapı kurulmadı:

- StorageKit: `StorageScanner`, `collectStorage`, `CleanupPlanner`, koruma ve risk sınıflandırması, `RuntimeDependencyResolver`, `StorageRootResolver`.
- Mevcut daemon ve `TrustedSurfacePolicy`.
- `LeaseAuthority` ve `WorkloadCoordinator` verileri.
- `KnownCommand` / `CommandRunner` deseni.
- `ActivitySampler` ve `DarwinVolumeCapacityProbe`.

## 3. Desteklenen temizlik kategorileri

| Kategori | İşlem | Geri alınabilir mi |
|---|---|---|
| DerivedData proje klasörü (`<Ad>-<28 harf>`) | Çöp Sepeti'ne taşıma | Evet, Çöp Sepeti boşaltılana kadar. Yer ancak kullanıcı Çöp Sepeti'ni boşaltınca açılır; Loadvian boşaltmaz |
| Kullanılamaz durumdaki, kapalı simülatör | `xcrun simctl delete <UDID>` | **Hayır.** Uygulamalar ve veriler kalıcı olarak silinir. Runtime'ın eksik olması verinin gereksiz olduğu anlamına gelmez |

Kapsam dışında kalanlar okuma amaçlı plan olarak kalır:

- runtime'lar
- arşivler
- önbellekler, ModuleCache, test sonuçları, loglar
- yapay zekâ çalışma alanları
- tam (kalıcı) silme
- toplu `delete unavailable`

## 4. Koruma mimarisi

1. **İnceleme aşaması.** Koruma kuralları, sabitleme, aktif kiralama, yönetilen cihaz, olası aktif build ve çalışan iş yükü kontrol edilir. Bilinmeyen koordinasyon bilgisi "yetersiz kanıt" olarak değerlendirilir. Demo modunda koordinasyon bilgisi bilinmiyor kabul edilir, çünkü sentetik cihazları anlatır.
2. **Onay.** Onay uygulama içinde verilir, tek kullanımlıktır ve kimliğe bağlıdır.
3. **Rezervasyon.** Daemon şu durumlarda rezervasyonu reddeder: yönetilen cihaz, kiralanmış veya meşgul cihaz, DerivedData için kabul edilmiş ya da çalışan bir iş yükü, aynı hedefe çakışan rezervasyon.
4. **İşlem öncesi yeniden doğrulama.** Her öğe için şunlar tekrar kontrol edilir:
   - Ad kalıbı ve kök klasörün kanonik olması.
   - `lstat`: klasörün sembolik bağlantı olmaması ve aynı aygıtta bulunması.
   - `realpath` ile inode kimliği; simülatör için durum ve kullanılabilirlik.
   - Kiralama, yönetim ve iş yükü durumu; Xcode, xcodebuild, XCTest ve Simulator.app etkinliği; bellek basıncı; sabitleme.

   Herhangi bir belirsizlik işlemi engeller.
5. **İşlem ve sonrası.** Onay tüketilir, işlem yapılır ve sonuç doğrulanır: klasör artık yok mu, cihaz artık listede yok mu. Rezervasyon her durumda bırakılır.

Kök yetki, shell, `rm`, özyinelemeli silme, otomatik veya zamanlanmış temizlik yok. Aktif kiralamalar sonlandırılmaz. Hiçbir MCP aracı ve CLI komutu temizlik yapamaz.

## 5. Bilinen yarış koşulu sınırları

- Kontroller ile işlem atomik değildir. Son kontrolden sonra Loadvian dışında (ör. Xcode'da) başlatılan bir build engellenmez. Süreç kontrolleri bu pencereyi daraltır ama tamamen kapatmaz.
- Rezervasyon yalnızca Loadvian'a katılan istemcileri bekletir.
- `simctl delete` cihaz durumunu karşılaştırıp aynı anda değiştiren (compare-and-swap) bir işlem sunmaz.
- APFS'te klonlar, anlık görüntüler ve boşaltılabilir alan nedeniyle gözlenen boş alan değişimi tahminden farklı olabilir. Bu değişim Loadvian'a kesin olarak atfedilmez.

## 6. Kaynak verimliliği

- Sürekli tarama ve yoklama yok.
- Tarama tek seferlik, utility önceliğinde, sınırlı ve iptal edilebilir. Bellek basıncı normal değilse veya sistem kısıtlıysa reddedilir.
- Sonuçlar önbelleğe alınır.
- İnceleme saf bir hesaplamadır ve gerektiğinde yapılır.
- Yürütme öğeleri sırayla işler.
- Daemon rezervasyonları bellekte tutulur: en fazla 8 adet, her biri en fazla 120 sn.

## 7. Odaklı test sonuçları

Testler `swift test -j 2` ile çalıştırıldı; bellek basıncı normaldi.

- Etkilenen 6 test hedefi (StorageKit, SRMAppCore, SRMDaemon, IPCKit, SRMMCP, SRMCLI): **322 geçti, 0 hata.**
- 5 test atlandı. Bunlar yalnız açıkça istendiğinde çalışan performans ölçümleri; geçmiş sayılmadı.
- Yeni testler:
  - `CleanupReviewTests` (12): sınıflandırma; eski, büyük veya kullanılamaz olmanın tek başına uygunluk sağlamaması; sabitleme; kiralama; bilinmeyen durum; onay kapsamı, tekrar kullanım ve süre dolumu; yol aşma ve sembolik bağlantı; paylaşılan önbellek; değiştirilmiş klasör kimliği; geçmiş.
  - `CleanupExecutorTests` (8): özellik kapalıyken hiçbir şeye dokunulmaması; rezervasyon reddi; plan ile işlem arasındaki değişiklikler; cihazın açılması veya kiralanması; kısmi hata; iptal; `simctl delete` argümanlarının tam olarak doğrulanması.
  - `CleanupReservationTests` (2), `StorageDashboardTests` (4), `CleanupExposureTests` (1).
- Güncellenen testler: protokol v5 yöntem yüzeyi ve sürüm uzlaşması.
- Tam v1.0 benchmark paketi tekrarlanmadı. Gerçek bir temizlik yapılmadı.

## 8. Ekran görüntüleri

Tüm görüntüler **yalnızca sentetik demo envanteriyle** alındı (`DemoStorageFixture`, D-142). Bu Mac'in dosyaları taranmadı ve gerçek kullanıcı verisine erişim istenmedi. Demo modunda birim kartı da sentetiktir ve "Demo verisi" rozeti taşır. Demo hizmeti çalışmadığı için üst çubukta "Hizmet çalışmıyor / Demo ortamı" görünür. Gerçek hizmet ve kapasite bilgisi ekranda yer almaz.

| # | Görüntü | İçerik |
|---|---------|--------|
| 01 | [EN pano](m7-b-screenshots/01-demo-dashboard-en-dark.jpg) | Demo bandı, sentetik birim, dağılım çubuğu, kategori kartları, inceleme girişi |
| 02 | [EN kategori ayrıntısı](m7-b-screenshots/02-demo-category-details-en-dark.jpg) | DerivedData ayrıntısı: ölçüm türleri ve en büyük öğeler |
| 03 | [EN inceleme ve seçim](m7-b-screenshots/03-demo-review-selection-en-dark.jpg) | İki öğe seçili; Çöp Sepeti ve kalıcı silme ayrı özetleniyor |
| 04 | [EN onay sayfası](m7-b-screenshots/04-demo-approval-sheet-en-dark.jpg) | Onay kutusu işaretli olsa da onay düğmesi demo'da kapalı |
| 05 | [TR pano](m7-b-screenshots/05-demo-dashboard-tr-dark.jpg) | "Ana depolama birimi", açılmış "Bu ölçümler hakkında" bölümü |
| 06 | [TR inceleme ve seçim](m7-b-screenshots/06-demo-review-selection-tr-dark.jpg) | Seçim özeti |
| 07 | [TR onay sayfası](m7-b-screenshots/07-demo-approval-sheet-tr-dark.jpg) | Uyarılar ve demo notu |

Önceki iki görüntü kaldırıldı, çünkü kurgusal envanteri gerçek birim ve gerçek hizmet bilgisiyle karıştırıyordu.

## 9. Kalan engeller ve riskler

- **Üretimde yürütme kapalı.** Bağımsız Codex güvenlik incelemesi ve PO kabulü olmadan açılmayacak (D-140).
- **Gerçek veride hiç çalışmadı.** Yürütme yolu yalnız sahte (mock) adaptörlerle test edildi. Gerçek `trashItem` ve `simctl delete` bu Mac'te hiç çağrılmadı (talimat gereği).
- **Demo modu.** Simülatörler sayfası hafif depolama özetini demo modunda da yüklüyor. Bu özet yalnız disk kapasitesi ve simctl listesinden oluşur; özyinelemeli tarama değildir. Ayrıntılı tarama ve cihaz ölçümü demo modunda kapalı.
- **Yerel durum.** Yerel commit yapıldı (bkz. §10); push yapılmadı.
- **Önizleme artıkları.** Bu oturumun önizleme bundle'ı, `…m7bpreview` ayarları ve önbelleği ile geçici tarama/görüntü dosyaları silindi. Başka bir şeye dokunulmadı.

## 10. Koşullu kabul sonrası hedefli kapanış (2026-12-11)

- **Demo yalıtımı (D-142).**
  - Demo modunda Depolama sayfası yalnızca `DemoStorageFixture`'ı gösterir: sentetik envanter, birim ve koordinasyon bilgileri. Gerçek tarama önbelleği ve gerçek birim bu modda gösterilmez.
  - `CleanupFeatureGate.isEnabled(environment:demo:)` demo modunda her zaman `false` döner; `LOADVIAN_DEV_CLEANUP_EXECUTION=1` bunu değiştirmez.
  - `CleanupExecutor`, `DE000000-` UDID'li ve `Demo*` DerivedData hedeflerini kapı açık olsa bile `demo_target` koduyla reddeder.
  - Bu davranışlar testlerle doğrulandı.
- **Terimler.**
  - "Ev birimi" yerine "Ana depolama birimi" (EN: "Main storage volume").
  - Tamlık etiketleri artık açık: "Tüm öğeler ölçüldü", "%@/%@ öğe ölçüldü", "Tüm klasörler tam ölçüldü", "Tam ölçülemeyen klasör: %@". Bunlara açıklayıcı ipuçları eklendi.
- **Çöp Sepeti ile yer açma ayrımı.**
  - Taşıma için: "Çöp Sepeti'ne taşınır. En fazla X yer, ancak Çöp Sepeti'ni boşalttığınızda açılır."
  - Silme için: "Silinince en fazla X yer açılır (tahmin)."
  - Seçim özeti iki işlemi ayrı satırlarda verir. Sonuç etiketi: "Çöp Sepeti'nde, yer henüz açılmadı".
- **Depolama ekranı.**
  - Ölçülen gruplar için dağılım çubuğu. Runtime'lar bildirilen boyut olduğu için çubuğa girmez.
  - Tıklanabilir kategori kartları. Ayrıntıda ayrılmış, mantıksal ve özel boyut ile tam ölçülen en büyük beş öğe gösterilir; eksik ölçülenler sıralanmaz.
  - Görünür bir "Temizlik Fırsatlarını İncele" girişi.
  - Teknik açıklamalar "Bu ölçümler hakkında" altında katlanır.
  - Uygulama genelinde yeniden tasarım yapılmadı.
- **Odaklı testler** (`swift build -j 2`, `-j 2` ile filtreli; bellek baskısı normal):
  - `StorageDashboardTests` 5/5: yeni demo envanteri testi.
  - `CleanupExecutorTests` 9/9: demo kapısı ve demo hedefi reddi.
  - `LocalizationCatalogTests` 4/4.
  - Tam regresyon ve benchmark çalıştırılmadı. iOS 27.2 runtime testi yapılmadı. Hiç simülatör açılmadı.
- **Commit'ler (yerel, push yok):**
  - `be96da3`: M7-B kodu, testler ve belgeler.
  - `d86c8ad`: `docs/v1.4-premium-ux-backlog` (`75745ab`) birleştirmesi. Karar günlüğünde D-135…D-142 sayısal sırada, tüm backlog girdileri korundu, public `ROADMAP.md` değişmedi.
  - Bu belgeleri içeren commit: kapanış mesajında.
- **Codex güvenlik incelemesi:** kapsam ve açık sorular `docs/reviews/m7-b-security-review-scope.md` dosyasında. Kod tabanı `be96da3`.
