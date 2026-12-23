# M10-R2 — Son Güvenlik Kapanışı: Rapor

Tarih: 2026-12-23 · Dal: `claude/project-thread-qy6ebx` (yerel, push yok) · Kararlar: D-255, D-256

**Nihai kaynak SHA:** `3c680eec84595175e4903c4a0abc2c815ea272c9`. Bu raporu içeren sonraki commit yalnızca belge değiştirir. Başlangıç: `16560eb`.

## 1. Sonuç

İki bulgu da geçerliydi ve düzeltildi. `finish` özelliği açık kaldı, çünkü manifest yaklaşımı makul maliyetle tamamlandı (30.035 dosya için 3,2 MB). **Teknik kabul önerisi: CONDITIONAL GO**, koşul Codex doğrulaması. Yayın kapısı M14'e kadar kapalı.

## 2. Bulguların kapanışı

| Bulgu | Düzeltme | Kanıt (test) |
|---|---|---|
| High, TD-M10-01 | Onaylanan liste ilk değişiklikten önce kalıcı yazılır ve onayın SHA-256 özetiyle doğrulanır. `finish` yalnızca bu listede olan, yeri ve içeriği değişmemiş girdileri siler. Diğer her şey yerinde kalır. Oluşturulma tarihi artık kullanılmaz. Liste yoksa, bozuksa veya kayıt eskiyse `finish` reddedilir, hiçbir varsayım yapılmaz | `testAContinuationDeletesOnlyWhatIsLeftOfTheFirstApproval` (altı durum), `testAnEntryThatWasOnItsWayOutIsFinishedOnlyWhenItIsUnchanged`, `testTheListIsStoredBeforeAnythingChangesAndMustBeTheApprovedOne`, `testFinishNeedsTheListOfTheFirstApproval`, `testFinishKeepsWhatWasMovedInAndTheRecord` |
| Medium, kayıt budama | İlk işlem ve devamları tek grup sayılır. Biri çözülmemişse veya servis onu hâlâ tutuyorsa grubun hiçbir kaydı budanmaz. Servis kaydı veya bir işlem kaydı okunamıyorsa budama yapılmaz. Tamamlananlar 200 sınırında normal budanır | `testAnOpenFinishSurvivesALongHistory` (beş kesinti noktası, servis yeniden başlatma, ikişer kurtarma), `testRecordsThatAreStillNeededAreNotDropped` |

## 3. Testler

- Tam test bir kez çalıştırıldı: 812 test, 0 hata, 11 atlanan (5'i onaylı simülatör ister).
- Düzeltmeler geçici olarak geri alındığında yedi yeni test başarısız oldu. Sonra kaynak geri yüklendi.
- Release derlemesi `run` ve `finish` için `feature_disabled` döndürüyor ve taşıma çağrısını içermiyor.

## 4. Fiziksel doğrulama

İşaretli sentetik Xcode projesi, izole servis. Sonrasında yalnızca iki CLI mesajının metni değişti.

| Adım | Sonuç |
|---|---|
| Silme sırasında CLI ve servis zorla kapatıldı | Kayıtlı liste onayla eşleşti; iki kurtarma da 25.518 dosyaya dokunmadı |
| Liste kaldırıldı | `finish` reddetti, dosyalar yerinde |
| 2020 tarihli dosya taşındı, 200 yeni kayıt eklendi, `finish` ve servis zorla kapatıldı | İlk kayıt ve liste korundu; iki kurtarma da 21.378 dosyaya dokunmadı |
| Yeni onayla `finish` | 21.416 onaylı öğe silindi, yalnızca yabancı dosya değişmeden kaldı |
| Yabancı dosya çıkarıldı, `finish` | Kalan silindi; çözülen eski kayıtlar ve liste budandı, 200 kayıt kaldı |
| Yeniden derleme | Başarılı, ürün çalışıyor |

## 5. Kalan sınırlar

- Son karşılaştırma ile silme macOS'ta iki ayrı adımdır (M10-R1'den değişmedi, `storage-cleanup.md` §10.2).
- Liste, aynı kullanıcının hem kaydı hem listeyi bilerek yeniden yazan bir sürecine karşı koruma sağlamaz.
- Kesinti anında Loadvian'ın özel klasöründe bulunan tek girdi, değişim zamanı o klasörün zamanıyla karşılaştırılarak tanınır. Bu zamanı bilerek ayarlayan bir süreç farkı gizleyebilir.
- Kural bilerek katıdır: onaylı bir dosyanın kilidi veya izni sonradan değişirse dosya silinmez, kullanıcı elle inceler.
- M10-R2 öncesindeki yarım işlemlerin kalanı `finish` ile silinemez; yerinde kalır.
- Liste dosya adlarını içerir. Yalnızca kullanıcı okuyabilir (0600) ve işlem çözülünce silinir.
- Uygulama ekranları elle denenmedi (V-2602, M14).

Kullanıcı dosyalarına, kurulu rc2'ye, üretim verisine ve simülatörlere dokunulmadı. Push, kurulum veya yayın yapılmadı. M11 başlamadı.
