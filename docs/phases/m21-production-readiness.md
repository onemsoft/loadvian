# M21 — Production Readiness planı

Tarih: 2026-12-25 · Kabul edilen kaynak: `4d922f92367b3f4c5e062c2775998a39e250186d` (D-435) · Durum: **plan; hiçbir adımı başlatılmadı.**

Bu plan bir izin değildir. "Onay" sütunundaki her adım, başlamadan önce ürün sahibinin o nesne için ayrı onayını ister. Üç üretim yetkisi (`simulatorReset`, `runtimeRemoval`, `developerArtifacts`) kapalıdır. Kontrollerin ayrıntılı koşulları `docs/phases/m21-validation-plans.md` belgesindedir; burada sıra ve bağımlılık vardır.

## 1. Özet

Açık işler iki yola ayrılır ve birbirini beklemez:

- **Yol A, 1.6.0 yetkiler kapalı:** V-2901, V-4012, V-4011. Kaynak değişikliği gerekmez. Kontroller hata bulursa değişir.
- **Yol B, üç yetkinin açılması:** önce tek bir kod paketi (TD-4021, TD-4022, N-1 ve Git index bütünlüğü), sonra V-4013, V-4010, V-4009.

**Öneri:** önce Yol A. Depolama haritası, kurtarma planı ve iOS 27.2 desteği hiçbir yetki açılmadan kullanılabilir. Yol B daha sonraki bir sürüme kalabilir.

## 2. Sıra

| Sıra | İş | Yol | Kim | Önce gereken | Onay | Neyi engeller |
|---|---|---|---|---|---|---|
| 1 | V-4012 ve V-2901: elle arayüz ve erişilebilirlik | A | Ürün sahibi | – | – | 1.6.0 yayını |
| 2 | İmzalı 1.6.0 adayı ve yerel kurulum | A | Claude | 1 | imza ve kurulum, ayrı ayrı | 3 |
| 3 | V-4011: uzun kullanım performansı | A | Ürün sahibi kullanır, Claude ölçer | 2 | – | 1.6.0 yayını |
| 4 | Kod paketi: TD-4021, TD-4022, N-1, Git index bütünlüğü | B | Claude | – | geliştirmenin başlaması | 5, 6, 7 ve üç yetki |
| 5 | V-4013: etkileşimli simülatör sıfırlama, kalan iOS 27.2 adımları | B | Claude; kodu ürün sahibi yazar | 4 | iki geçici simülatör | `simulatorReset` |
| 6 | V-4010: proje çıktısı | B | Claude | 4 | her proje ayrı | `developerArtifacts`, her tür ayrı |
| 7 | V-4009: runtime | B | Claude | 4, 5 | indirme ve kaldırma, ayrı ayrı | `runtimeRemoval` |

## 3. Yol A

### Adım 1 — V-4012 ve V-2901, tek oturumda

- **Ne ile:** `4d922f9` kaynağından geliştirme derlemesi, yalıtılmış servis ve sentetik veri. Kurulu 1.5.0'a dokunulmaz. Onay pencereleri gerçek bir önizleme ister; bunun için işaretli deneme klasörü kullanılır.
- **Pencere (V-4012):** ⌘W ve kırmızı düğmeyle kapatma; menü çubuğu paneli, Dock ve Window menüsünden açma. Aynı sayfa gelir, boş veya ikinci pencere açılmaz.
- **Erişilebilirlik (V-2901):** VoiceOver sırası, yalnızca klavye, odak halkası, Reduce Motion, Increase Contrast. Kapsam: depolama haritası, kurtarma planı, runtime kartı, nedenli açık uygulamalar, temizlik onay penceresi. İngilizce ve Türkçe.
- **Ayrıca:** onay kutusu işaretlenmeden kırmızı düğmenin etkin görünmesi (2026-12-25 tarihli günlük kullanım kaydı).
- **Geçer:** her madde görüldü ve sonucu yazıldı. Hata bulunursa kaynak düzeltilir, yalnızca o fark incelenir ve yeni SHA için kabul istenir.

### Adım 2 — İmza ve kurulum

Bu planın parçası değildir, V-4011'in ön koşuludur. Kabul edilen SHA ve kapalı yetkilerle, iki ayrı onayla.

### Adım 3 — V-4011

- **Ne ile:** kurulu imzalı sürüm, birkaç saatlik olağan kullanım, sonra pencere kapalı.
- **Ölçüm:** uygulama ve servisin CPU'su ve belleği (`phys_footprint`); 1.5.0 ölçümüyle aynı yöntem.
- **Karşılaştırma:** 1.5.0'da pencere kapalıyken yaklaşık %1 CPU ve 102 MiB ölçülmüştü (TD-4020). Yeni başlatılmış uygulama 0,26–0,39 % ve 81 MiB idi.
- **Geçer:** saatler sonra değerler yeni başlatılmış uygulamanınkine yakın kalır ve kapalı pencere için yerleşim işi görülmez.

## 4. Yol B

### Adım 4 — Tek kod paketi

Bir kez geliştirilir, bir tam test koşusu ve yalnızca farkı kapsayan bir inceleme yapılır.

| İş | Bitti sayılması için |
|---|---|
| **TD-4021** | Sıfırlama, runtime kaldırma ve proje çıktısı için onay yüzeyi. Yarıda kalan işlem uygulamada ve CLI'da görünür ve sonuçlandırılır; `recover` işlevlerinin çağıranı vardır. Testler her aşamada kesintiyi kapsar |
| **TD-4022** | Son kontrol ile silme arasında başlayan bir Next.js derlemesi ya fark edilip işlem geri alınır ya da kalan risk ölçülüp yazılır. İkinci durumda karar ürün sahibinindir |
| **N-1 (a)** | Reddedilen onay sorusu hiçbir komut ve rezervasyon başlatmaz: test |
| **N-1 (b)** | Adı UTF-8 olmayan index girdisi "bilinmiyor" sonucu verir ve ret olur: test |
| **Git index bütünlüğü** | Dosya sonundaki SHA-1 doğrulanır; uymayan index "bilinmiyor" olur. Git'in `index.skipHash` ayarı bu alanı sıfır bırakır; böyle bir index de "bilinmiyor" sayılır |
| **V-4009 için deneme yolu** | Geliştirme derlemesi bugün runtime kaldırmayı her durumda reddeder. Yalnızca adı verilen geçici runtime için, yalıtılmış serviste çalışan yol |

### Adım 5 — V-4013

- **Nesne:** iki yeni geçici iOS 27.2 simülatörü (iPhone ve iPad), sonunda silinir. Kişisel simülatörler kullanılmaz.
- **Kalan adımlar:** iPad'de kullanıcı yeniden başlattıktan sonra kurtarma (H); iki cihazda art arda üç tur (I); terminalde kod yazılarak gerçek `maintenance reset`.
- **Ret denemeleri:** yanlış kod, 120 saniyeden geç yazılan kod, yanlış UDID, cihazda aktif kiralama. Kesinti ve kurtarma, TD-4021 ile birlikte.
- H ve I adımlarının silme yetkileriyle ilgisi yoktur. Tek simülatör çifti yetsin diye buraya alındı.

### Adım 6 — V-4010

- **Nesne:** Xcode, SwiftPM ve Next.js için birer gerçek proje, ürün sahibi seçer. Temiz Git durumu ve tekrarlanabilir derleme gerekir.
- **Sıra:** SwiftPM, Xcode, Next.js. Next.js, TD-4022 kapanmadan denenmez.
- **Geçer:** yalnızca o klasör gitti, dışındaki dosyaların özetleri aynı, boş alan ölçüldü, sonraki derleme çalışıyor.
- Her tür kendi yetkisini alır; birinin geçmesi diğerini açmaz.

### Adım 7 — V-4009

- **Nesne:** yalnızca bu deneme için indirilen bir runtime (yaklaşık 8 GB). **iOS 26.5 ve 27.2 asla.**
- **Önce tek başına:** `simctl runtime delete --dry-run` çıktısı. Ayrıştırıcı reddederse durulur ve raporlanır.
- **Neden en sonda:** en büyük indirme ve geri dönüşü en pahalı adım budur.

## 5. Yetkilerin açılma koşulları

| Yetki | Kod | Fiziksel kontrol |
|---|---|---|
| `simulatorReset` | TD-4021, N-1 (a) | V-4013 |
| `runtimeRemoval` | TD-4021, N-1 (a) | V-4009 |
| `developerArtifacts` (her tür) | TD-4021, N-1 (b), Git index bütünlüğü; Next.js için ayrıca TD-4022 | V-4010, o tür |

Ürün sahibinin D-435 kararı gereği N-1'in iki testi ve index bütünlüğü ilgili yetkilerden önce tamamlanır. Her açılış ayrıca fark incelemesi ve ürün sahibinin ayrı kararını ister.
