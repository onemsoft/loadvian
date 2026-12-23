# M10-R1 — Hedefli Güvenlik Düzeltmeleri: Rapor

Tarih: 2026-12-23 · Dal: `claude/project-thread-qy6ebx` (yerel, push yok) · Kararlar: D-248–D-254

**Nihai kaynak SHA:** `16560eb4e3cc0ca01be6ec67193415451a584b38`. Bu raporu içeren sonraki commit yalnızca belge değiştirir. Başlangıç: `e523c77`.

## 1. Sonuç

Codex'in 2 High ve 3 Medium bulgusu geçerliydi ve beşi de düzeltildi. **Teknik kabul önerisi: CONDITIONAL GO.** Codex düzeltmeleri doğrularsa M10 geliştirme sürümü olarak kabul edilebilir. Yayın kapısı M14'e kadar kapalı.

## 2. Bulguların kapanışı

| Bulgu | Düzeltme | Kanıt (test) |
|---|---|---|
| High 1: silme kapsamı | Yalnızca onaylanan listedeki girdiler silinir, klasörler yeniden listelenmez. Her dosya önce atomik olarak özel bir klasöre alınır, alınan nesne karşılaştırılır, sonra silinir. Fark varsa silme durur ve girdi korunur. Bekletme klasörü iş boyunca mühürlü ve kilitlidir | `testWhatIsAddedOrChangedDuringTheDeletionStays`, `testAFolderSwappedDuringTheDeletionStays`, `testNothingInTheStagedFolderCanBeOpenedByPathWhileLoadvianWorks` |
| High 2: `finish` kimliği | Yalnızca ilk kaydın yazdığı klasör kabul edilir. İşlem başladıktan sonra oluşturulmuş girdi varsa da reddedilir | `testAnotherFolderWithTheSameNameIsNotFinished`, `testFinishRefusesAnotherFolderWithTheName` |
| Medium 3: geri taşıma hedefi | Proje klasörünün kimliği taşımada kullanılan tanıtıcı üzerinden doğrulanır. Uyuşmazsa hiçbir şey taşınmaz, koruma sürer | `testAnotherProjectFolderWithTheSameNameGetsNothingBack`, `testRecoveryKeepsTheHoldWhenTheProjectFolderIsAnotherOne` |
| Medium 4: `finish` kesintisi | Önce ilk işlemin kaydı, en son `finish` kaydı yazılır. Her adım tekrarlanabilir | `testFinishEndsInTheRightStateWhereverItsRecordsStop` (beş kesinti noktası, ikişer kurtarma) |
| Medium 5: alan ölçümü | DerivedData kökünün diskinde, klasör ve disk kimliğiyle birlikte ölçülür. Kimlik değişirse kazanım "bilinmiyor" olur | `testFreeSpaceIsOnlyComparedOnTheSameVolume`, `testNoGainIsReportedWhenTheVolumeIsNotTheSame` |

Arayüz sıralaması ayrı bir nesneye alındı ve doğrudan test edildi (`CleanupSequenceTests`). Uygulama aynı nesneyi kullanıyor.

## 3. Testler

- İlgili dört paket çalıştırıldı: 424 test, 0 hata, 6 atlanan (5'i onaylı simülatör ister, 1'i isteğe bağlı performans testi). Tam test tekrarlanmadı.
- Düzeltmelerin temel denetimleri ve arayüz sıralaması geçici olarak geri alındığında 10 test başarısız oldu. Sonra kaynak aynen geri yüklendi.
- Release derlemesi temizliği reddediyor ve taşıma çağrısını içermiyor.

## 4. Fiziksel doğrulama

Nihai kaynak, işaretli sentetik Xcode projesi, izole servis.

| Adım | Sonuç |
|---|---|
| Silme | 57 öğe, 169 MB; diskte gözlenen artış 169.177.088 bayt; diğer dosyalar aynı |
| Silme sırasında CLI ve servis zorla kapatıldı | Kurtarma sonucu kaydetti; ikinci kurtarma hiçbir şey değiştirmedi (55.438 dosya yerinde) |
| Aynı adla başka klasör | `finish` reddetti, yabancı dosya korundu |
| `finish` sırasında CLI ve servis zorla kapatıldı | Kurtarma tutarlı duruma getirdi; ikinci kurtarma hiçbir şey değiştirmedi (50.692 dosya yerinde) |
| Yeni onayla `finish` | 50.761 öğe, 292,5 MB; kalan yok, açık koruma yok |
| Yeniden derleme (iki kez) | Başarılı, ürün çalışıyor |

## 5. Kalan gerçek riskler

- macOS bir dosyayı kimliğiyle silme olanağı vermiyor; son karşılaştırma ile silme iki ayrı adımdır. Aynı kullanıcının, mührü bilerek kaldıran veya taramanın göremediği açık bir tanıtıcı tutan süreci bu aralıkta içerik değiştirebilir.
- Aynı durumda, bir dosyanın içeriği tam yakalama anında değiştirilip boyutu ve değişiklik zamanı eski hâline getirilirse fark görülmez.
- İlk onayın dosya listesi diske yazılmıyor. Bekletme klasörüne sonradan taşınan eski tarihli bir dosyayı `finish` yalnızca toplam sayılarda gösterir (TD-M10-01).
- Ayrı bağlanmış bir diskteki DerivedData fiziksel olarak denenmedi; ölçüm testte Mac'in iki gerçek diski arasında karşılaştırıldı.
- M10'dan kalanlar sürüyor: derlemenin veritabanını açmadan önceki ilk anları, başka kullanıcıların süreçleri, uygulama ekranlarının elle denenmesi (V-2602) ve yayın kapısı (V-2601).

Kullanıcı dosyalarına, kurulu rc2'ye, üretim verisine ve simülatörlere dokunulmadı. Push, merge, tag, kurulum veya yayın yapılmadı. M11 başlamadı.
