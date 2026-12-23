# M9-R3 — Son Hedefli Düzeltme Raporu

Tarih: 2026-12-23 · Dal: `claude/project-thread-qy6ebx` (yerel, push yok) · Başlangıç: `2a03c69` · Kararlar: D-235–D-237

## 1. Sonuç

Üç bulgu kodda giderildi ve hedefli testlerle doğrulandı. High bulguda bir sınır kalıyor: `simctl` bir komutu belirli bir açılışa bağlayamıyor. Loadvian yanlış açılışa ulaşan komutu engellemeyi garanti etmez (§3).

**Teknik kabul önerisi:** Codex doğrulaması olumluysa geliştirme sürümü olarak kabul. Yayın için V-2505 ve V-2506 gerekli.

## 2. Bulgular ve kanıt

| Bulgu | Düzeltme | Test edilen durumlar |
|---|---|---|
| **High: açılış oturumu** | Onay, hold ve `begin` simülatörün açılış kimliğini taşıyor (süreç numarası ve başlama anı). Servis kimliği kendi okuyor. İstemci her komuttan önce yeniden karşılaştırıyor | Onay ile `begin` arasında, `begin` ile ilk komut arasında, durdurma ve geri yükleme sırasında, bellek ölçümü beklenirken yeniden başlatma |
| **Medium: gerçek sonuç** | "Doğrulandı" yalnızca durum okunmuş, kayıt saklanmış ve servis bitişi onaylamışsa veriliyor. Aksi durumda sonuç "belirsiz"; nedeni ve gereken adım (`recover`) CLI ve uygulamada yazıyor | İlk ve son kaydın yazılamaması, geri alma kaydının yazılamaması, bitişin onaylanmaması |
| **Medium: runtime kapsamı** | Sürüm aralığı yerine kesin tablo: sistem sürümü, derleme ve cihaz ailesi. Tek satır: iOS 26.5 (23F73), iPhone. Tablo uygulamayla gelir ve uygulamayla güncellenir | Başka sürüm, derleme ve iPad reddi; onaydan sonra derleme değişimi; doğrulanmamış runtime'da okuma, kurtarma ve geri yükleme |

Komutlar çalışırken açılış değişirse kayıt kapatılmıyor, hold kalkmıyor ve sürüm düşürme denetimi simülatörü açık işlem olarak gösteriyor. Kurtarma yeni açılışı okur. Orada eksik servis varsa geri yükleme için yeni onay gerekir; eski onay hiçbir şeyi yeniden başlatmaz.

Etkilenen modüllerin son test turu geçti (406 test). Fiziksel testler bu turda çalıştırılmadı.

## 3. Kalan gerçek riskler

1. **Son denetim ile komut arasında kısa bir pencere var.** Başka bir araç tam o anda simülatörü yeniden başlatırsa komut yeni açılışa ulaşabilir.
   - Durdurmada bu sonradan fark edilir ve sonuç "belirsiz" olur.
   - Geri yüklemede `simctl shutdown` onaylanmamış yeni bir açılışı kapatabilir ve bu kesin olarak saptanamaz. Etkisi: o açılıştaki uygulamalar kapanır.
2. **iOS 27.2 simülatörleri artık optimize edilemez**, yalnızca okunabilir. V-2505 geçip tabloya satır eklenene kadar böyle kalır.
3. Uygulama ekranındaki yeni metinler gerçek simülatörle denenmedi; anahtarlar ve çeviriler testle denetlendi.

## 4. Fiziksel doğrulama gereksinimi

V-2504 ve V-2501 kanıtları yöntem için geçerli: simülatöre giden komutlar değişmedi. Servisin açılış kimliğini kendi okuması ve komut öncesi denetimler yeni; gerçek simülatörde denenmedi.

| Denetim | Kapsam | Durum |
|---|---|---|
| **V-2506** | Tek kullanımlık bir iOS 26.5 iPhone'da bir dengeli optimizasyon, bir geri yükleme ve onaydan sonra dışarıdan bir yeniden başlatma | Yayından önce gerekli; cihaz için PO onayı ister |
| **V-2505** | iOS 27.x ve iPad | Yayın koşulu olarak duruyor |
| **V-2507** | Durdurma komutunu tek açılışa gerçekten bağlama denemesi (`simctl spawn -w`) | İsteğe bağlı |

## 5. Sınırlar

Hiçbir simülatör açılmadı veya değiştirilmedi. iOS 26.5 runtime'ı kurulu. Production StateStore'a ve kurulu RC2'ye dokunulmadı. Push, kurulum ve yayın yapılmadı. M10 başlamadı.

Teknik ayrıntılar: `docs/simslim-integration.md` §10.2 ve §10.4, `docs/ipc-protocol.md` §12, `docs/recovery-model.md` §9.
