# M5-B — Premium Product Polish Raporu

Tarih: 2026-12-10 · Durum: **uygulandı, Product Owner kabulü bekleniyor** (D-119, D-120) · M5-B commit edilmedi, push yok.

Önce M5-A yerel commit'i atıldı: `cff4382 feat(m5-a): establish final Loadvian visual identity` (D-118 Approved; roadmap, checklist ve CLAUDE.md güncellendi).

## 1. Görsel iyileştirmeler

- **Overview:** En üstte yeni bir "durum" kartı var. Genel host durumunu tek cümleyle veriyor ("Mac'inizde yeterli kaynak var", "Kaynaklar kısıtlı", "Kaynaklar kritik" ya da "Durum bilinmiyor"). Altında daemon bağlantısı, üretim koordinasyonu (varsayılan kapalı), simülatörler (açık/toplam) ve iş yükleri (çalışan/bekleyen) gösteriliyor.
  - Bu kart yalnızca mevcut gözlemleri kullanıyor: menü çubuğu seviyesi, bağlantı, `production.status`, simctl envanteri ve kuyruk. Yeni collector ya da polling eklenmedi.
  - Bilinmeyen değer "—" olarak gösteriliyor, asla 0 olarak değil. Simülatör kartındaki yönetilen/kiralı/karantina sayıları daemon bağlantısı yokken artık "—".
  - Donanım kartı sayfa sonuna taşındı.
- **Marka:**
  - Etkileşim tint'i Teal: Light'ta teal-600, Dark'ta teal-400 (`DS.Brand.accent`). Durum renkleri sistem renkleri olarak kaldı.
  - Kenar çubuğunun üstüne sembol ve ad eklendi.
  - About sayfası yeniden düzenlendi: sembol, Beta etiketi, "Onemsoft Labs tarafından", güvenlik ilkeleri listesi, Dağıtım ve Sınırlamalar yan yana.
- **Grafikler:** X ekseni etiketleri çizim alanı içinde hizalanıyor (`preset: .aligned`, S-1609).
- Navigasyon mimarisi, sayfa yapıları ve çalışan özellikler değişmedi.

## 2. Düzeltilen ürün metinleri (EN/TR)

- Kaldırılanlar: "Geçici ürün adı", "Alpha" ifadeleri (About, Simülatörler, Depolama), "bu sürümde", M5/B5/B6/S-01/S-1506/D-093 gibi iç referanslar.
- Güncellenenler:
  - "Üretim (salt okunur koordinasyon)" etiketi artık "Üretim".
  - "İş yükü koordinasyonu yalnızca gözlemdir" yerine aktivasyona bağlı doğru metin kullanılıyor.
  - "Gerçek cihazlar yönetilmez" yerine "Üretim sayfasında kaydedin" yazıyor.
- About artık şunları anlatıyor:
  - varsayılan salt gözlem;
  - yalnızca bu uygulamada açılan üretim koordinasyonu (ajanlar etkinleştiremez ya da onaylayamaz);
  - yalnızca UDID ile kaydedilen simülatörlerin yönetimi (silme, sıfırlama ya da kopyalama yok);
  - yetkili projeler için denetimli xcodebuild;
  - dosya silme yok, root yok, LaunchAgent yok;
  - yerel öncelikli çalışma, gizli telemetri yok.
- Sınırlamalar `capability-inventory` ile uyumlu: kalibre edilmemiş eşikler, yalnızca bellekte tutulan geçmiş, temizlik ve sağlayıcı mutasyonu yok, Codex/Cursor doğrulanmadı.
- Sürüm `0.7.0-beta.dev+phase07` olarak bırakıldı (v1.0'a geçilmedi).

## 2a. Ek: Ürün dili ve UX metinleri

Amaç: arayüzün bir iç mühendislik paneli değil, ticari kalitede bir geliştirici ürünü gibi okunması. 12 sayfa, kenar çubuğu, menü çubuğu paneli, bağlantı göstergeleri, ayarlar, bildirimler, boş durumlar, hata nedenleri ve About tarandı. Yaklaşık 210 EN/TR metin güncellendi.

**Sözlük** (tam tablo: `docs/app.md` §Product terminology):

| İç kavram | English | Türkçe |
|---|---|---|
| daemon | Background service · Service connected | Arka plan hizmeti · Hizmet bağlı |
| production / activation | Active Management (sayfa) · Active management (durum) | Aktif Yönetim · Aktif yönetim |
| test namespace | Demo environment | Demo ortamı |
| host | this Mac | bu Mac |
| lease | device lease | cihaz tahsisi |
| authority store | Loadvian’s state store | Loadvian durum deposu |
| reservation | reserved slot | ayrılan yer |
| Alpha safety boundaries | Security & Privacy | Güvenlik ve Gizlilik |

**Önerilerden sapmalar:**
- "Connected · protocol v4 → System active" yerine "Service connected / Hizmet bağlı" kullanıldı. "Sistem aktif" ifadesi hizmet bağlantısını Mac'in sağlığı ya da aktif yönetimle karıştırırdı. Bu üç bilgi Overview'da ayrı ayrı gösteriliyor.
- "Production" için önerilen iki terim (Resource Coordination ve Active Management) tek terimde birleştirildi: sayfa ve durum "Aktif Yönetim". Kenar çubuğunda "Koordinasyon > Kaynak Koordinasyonu" tekrarını ve iki ayrı terimin aynı şeyi anlatmasını önlemek için.

**Teknik ayrıntılar kaldırılmadı, taşındı:**
- Overview → Arka plan hizmeti kartı: sürüm, protokol, hizmet belleği ve PID artık açılır "Teknik ayrıntılar" bölümünde.
- Ayarlar: yeni "Gelişmiş" bölümü (desteklenen protokol sürümleri, hizmet soketi, hizmet dosyası).
- Uyumsuz sürüm hatasının ayrıntısında protokol numaraları duruyor.
- About'tan protokol aralığı kaldırıldı.

**Diğer düzeltmeler:**
- Simülatör durumları ("Shutdown" gibi) artık yerelleştiriliyor.
- Havuz alanına etiket eklendi.
- Etkinleştirme düğmesi "Aç" yerine "Aktif Yönetimi Aç" oldu.
- CLI komut adları Türkçede de İngilizce bırakıldı; önceki çeviri yanlıştı.
- Neden kodu metinleri (fence, epoch, authority, schema) sade dile çevrildi. Kodların kendisi değişmedi.
- TR metinlerde düz kesme işareti (') yerine tipografik kesme işareti (’) kullanıldı.

**Kapsam dışı kalanlar:** Hiçbir tip, modül, IPC metodu, MCP aracı, JSON anahtarı, hata kodu ya da veritabanı alanı yeniden adlandırılmadı. Yetkilendirme ve güvenlik semantiği değişmedi. Güvenlik uyarıları ve sınırlamalar korunuyor.

**Kabul kriterleri:** Overview'un üstünde dört bilgi ayrı ayrı görülüyor:
- hizmetin bağlı olup olmadığı;
- Mac'in kaynak baskısı;
- aktif yönetimin açık olup olmadığı;
- iş yükleri ve simülatörlerde şu anda ne olduğu.

Yetki isteyen eylemler Aktif Yönetim sayfasında ve About'ta açıkça yazıyor.

## 3. Menü çubuğu kararı (D-119)

- Marka glifi artık her durumda görünüyor. Durum, sağ altta oyulmuş bir şekil rozetiyle gösteriliyor:
  - Normal: rozet yok.
  - Uyarı: üçgen.
  - Kritik: "!" içeren dolu daire.
  - Kullanılamaz: soluk glif ve boş halka.
- Glif template image olduğu için Light/Dark uyumlu. Her seviye için bir kez oluşturuluyor; ek polling yok. Erişilebilirlik etiketi ve metrik gösterimi değişmedi.
- Gerçek menü çubuğunda Uyarı durumu doğrulandı (`menubar-warning.png`).
- Sınırlama: Uyarı ile Kritik rozetleri gerçek boyutta küçük (yaklaşık 7 pt). Ayırt ediliyor ama SF Symbol kadar belirgin değil. Kritik durum gerçek ekranda oluşturulmadı; yalnızca render ile kontrol edildi.

## 4. WidgetKit kararı (D-120)

v1.1'e ertelendi. Nedenleri:
- Widget bir app-extension hedefi gerektiriyor; mevcut SwiftPM ve `build-app.sh` akışında bu yok.
- Gerçek imza ve App Group gerekiyor.
- Sandbox'lı uzantı daemon soketine erişemiyor; bu yüzden uygulamanın paylaşılan bir snapshot yazması gerekiyor, bu da yeni bir kalıcı yazıcı demek.
- S-1804 güncellendi.

## 5. Doğrulama (gerçek sonuçlar)

- `build-app.sh debug` beş kez çalıştırıldı. Bir build, `@MainActor` eksikliği nedeniyle derleme hatası verdi; düzeltildi (her biri artımlı, `-j 2`). Derleme hatası yok. Bellek baskısı build sırasında WARN seviyesindeydi.
- `LocalizationCatalogTests` (4 test):
  - İlk çalıştırmada 1 hata çıktı: TR `overview.fact.simulators.value` yer tutucu sırası farklıydı.
  - Metin düzeltildi ve yeniden çalıştırıldı: 4/4 geçti.
  - Dil eki sonrasında da üç kez çalıştırıldı: her seferinde 4/4.
- Başka test çalıştırılmadı. SRMAppCore mantığı, IPC, MCP ve SQLite değişmedi. Tam regresyon ve benchmark yok.
- Uygulama açıldı ve kendi başlattığım `loadviand` ile bağlandı (protokol v4). `production status` → `enabled: false`.
- Kapanış durumu:
  - Uygulama kapatıldı.
  - Hizmet (`loadviand`) SIGTERM ile durdu (`drained=true`).
  - Açık simülatör yok; simülatör boot edilmedi.
  - Görünüm tercihi ekran görüntüleri için geçici olarak Açık yapıldı, sonra Sistem'e geri alındı.

## 6. Ekran görüntüleri (`docs/phases/m5-b-screenshots/`)

- Sayfalar, Dark ve Light olarak: `dark-01…08`, `light-01…08` (Overview, Resources, Simulators, Storage, Production, Integrations, Settings, About).
- Menü çubuğu: `menubar-warning.png`.
- Gizlilik:
  - Ayarlar görüntüleri yol içermiyor; yollar artık sayfa sonundaki Gelişmiş bölümünde.
  - Simülatör ve Üretim sayfalarında simülatör UDID'leri görünüyor (kişisel veri değil).
  - Bu görüntüler pazarlama için değil, kabul incelemesi içindir.

## 7. Kalan sınırlamalar

- Ekran görüntüleri dil ekinden sonra yeniden alındı. Son tipografik kesme işareti düzeltmesi (6 metin) görüntülerden sonra yapıldı; derleme başarılı.
- Menü çubuğu paneli, Kuyruk, Politikalar ve Oturumlar sayfaları için ekran görüntüsü alınmadı; metinleri katalogda gözden geçirildi.
- Yalnızca TR arayüzü görüntülendi. EN metinler katalog testleriyle doğrulandı ama ekran görüntüsü alınmadı.
- Queue, Policies, Sessions ve Workloads sayfaları yalnızca metin düzeltmeleri aldı; görsel yeniden düzenleme yapılmadı.
- Pencere yeniden boyutlandırma yalnızca durum kartında ele alındı (dar genişlikte 2×2 ızgara); tüm sayfalar dar genişlikte sistematik olarak test edilmedi.
- VoiceOver ile manuel tur yapılmadı (S-1607 açık).
- Sürüm dizesinde "phase07" ifadesi duruyor; sürüm değişikliği release paketine bırakıldı.

## 8. Kaynak etkisi

Yeni collector, timer ya da polling yok. Durum kartı mevcut model alanlarından hesaplanıyor. Menü çubuğu glifi seviye başına bir kez oluşturulup önbellekte tutuluyor. Ek bellek ihmal edilebilir düzeyde (iki küçük SVG kaynağı).

## 9. Git durumu

- M5-A: `cff4382` (yerel).
- M5-B: commit edilmedi.
  - Değişen kaynaklar: `Sources/SRMApp/{Charts,DesignSystem,IntegrationsView,MenuBar,OverviewView,Presentation,ProductionViews,SimulatorsView,SRMApp,SettingsAboutViews}.swift`, `Localizable.xcstrings`.
  - Değişen dokümanlar: `docs/{app,brand-identity,decision-log,product-backlog,roadmap}.md`.
  - Yeni: bu rapor ve `docs/phases/m5-b-screenshots/`.
- Push yapılmadı. M5-B kabul kapısında durdum.
