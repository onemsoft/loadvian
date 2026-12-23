# M10 — Güvenli Temizlik ve Alan Kazanımı: Kapanış Raporu

Tarih: 2026-12-23 · Dal: `claude/project-thread-qy6ebx` (yerel, push yok) · Kararlar: D-240–D-247

**Nihai kaynak SHA:** `e523c77ce31e18857c4fb6f74e1c36905a80f421`. Bu raporu içeren sonraki commit yalnızca belge değiştirir.

## 1. Sonuç

Loadvian artık bir Xcode projesinin derleme çıktısını onaydan sonra gerçekten siliyor, sonucu ölçüyor ve kaydediyor. **Öneri: CONDITIONAL GO**, yani geliştirme sürümü olarak kabul. Koşullar: bağımsız Codex doğrulaması ve §7'deki açık maddelerin M14'e kadar kapanması. Yayın kapısı kapalı: release derlemesinde silme kodu yok.

## 2. Kategoriler

| Durum | Kategori |
|---|---|
| **Silinebilir** | Tek projenin derleme çıktısı (`DerivedData/<proje>/Build`), yalnızca Xcode 27.3 (27C47) |
| Yalnızca öneri | DerivedData proje klasörünün tamamı |
| Salt okunur, ertelendi | İndeks, modül ve derleme önbellekleri; önizleme ve XCTest klon cihazları; Xcode ve CoreSimulator günlükleri; cihaz desteği; paket önbellekleri; test sonuçları |
| Korunan | Simülatör önbellekleri; Claude Code, Cursor ve Codex verileri (hiçbir sağlayıcı sürümü için kanıtlı kural yok) |
| Kapsam dışı | Simülatörler, runtime'lar, arşivler, depolar, SDK ve bağımlılıklar |

Gerekçeler: `docs/storage-cleanup.md` §10.6.

## 3. Güvenlik

- Onay; plana, klasör kimliklerine, içeriğin özetine ve Xcode sürümüne bağlı, tek kullanımlık ve 5 dakika geçerli. Hiçbir aday seçili gelmez.
- Silme boyunca Xcode'un derleme veritabanı kilitli tutulur. Klasör önce taşınır, açık dosyalar ve içerik yeniden denetlenir; fark veya şüphe varsa geri konur.
- Kayıt silmeden önce diske yazılır. Silme başladıktan sonra geri alma yoktur ve iddia edilmez.
- Kalıcı silme seçildi, çünkü Çöp Sepeti yer açmaz.
- TD-M7B-01, 02 ve 03 kapatıldı.

| Yüzey | Yetki |
|---|---|
| Uygulama | İnceleme, onay, silme, sonuç ve geçmiş (yalnız işaretli test klasöründe) |
| CLI | Envanter, plan, önizleme, geçmiş, doğrulama; silme için terminalde yazılan kod gerekir |
| MCP | Salt okunur plan (`plan_storage_recovery`); onay veya silme yok |

## 4. Fiziksel kanıt

Sentetik Xcode projesi, işaretli test klasörü, izole servis, geliştirme derlemesi.

| Ölçüm | Değer |
|---|---|
| Silinen | 57 öğe, başarısız 0, atlanan 0 |
| Mantıksal / diskte ayrılan | 168,9 MB / 169 MB |
| Diskte gözlenen boş alan artışı (`df`) | 168.939.520 bayt |
| Klasördeki diğer dosyalar | Sağlama toplamları aynı |
| Yeniden derleme | Başarılı (165.068 KiB → 165.012 KiB), ürün çalışıyor |

Silme sırasında önce CLI, sonra servis zorla kapatıldı. Koruma sürdü; kurtarma sonucu "kısmen silindi" olarak kaydetti ve hiçbir şey silmedi. Kalan 53.267 dosya yeni onayla silindi: 303,1 MB ayrılmış, 320,8 MB gözlenen. Aradaki fark diskteki diğer etkinliktir; bu yüzden gözlenen değer kesin kazanım sayılmaz.

Terminal olmadan ve yanlış kodla yapılan denemeler reddedildi.

Bu denemede bir hata bulundu ve düzeltildi: `launchd` gibi başka kullanıcılara ait süreçler okunamadığı için gerçek bir Mac'te hiçbir aday uygun görünmüyordu (D-247).

## 5. Testler

- Bütün test paketleri bir kez çalıştırıldı: 790 test, 0 hata, 11 atlanan. Atlananlar: 5 simülatör testi (onaylı cihaz ister), 5 isteğe bağlı performans testi, 1 rc2 karşılaştırması (rc2 ikilisi verilmedi).
- Bundan sonra uygulamada bir sıralama düzeltmesi yapıldı: temizlik, süren kurtarmayı bekliyor. Derleme ile CLI temizlik ve çeviri testleri yeniden geçti; bu düzeltmenin kendi testi yok ve tam test tekrarlanmadı.
- §4'teki deneme, servisin yazamadığı raporların saklanması (TD-M7B-02) düzeltmesinden önceki derlemeyle yapıldı. Bu düzeltme birim testiyle doğrulandı.

## 6. Dış araştırma

poo (MIT, Rust) ve SimCleaner (MIT, Swift) incelendi. Kod, arayüz veya bağımlılık alınmadı. poo'nun "önce taşı, sonra sil" yaklaşımı benzer. İncelenen SimCleaner kaynağında etkin kullanım kilidi yok ve tahminler kazanılmış alan olarak gösteriliyor.

## 7. Açık riskler ve sonraki adımlar

| Madde | Durum |
|---|---|
| Derlemenin, veritabanını açmadan önceki ilk anları kilitle korunmuyor. En kötü durumda o derleme başarısız olur ve yeniden başlatılır | Bilinen sınır |
| Başka kullanıcıların süreçleri görülemiyor | Bilinen sınır |
| V-2601: yayın kapısı ve gerçek bir proje klasöründe ilk deneme | M14 |
| V-2602: uygulama ekranları elle denenmedi, yalnızca derleme ve birim testleri | M14 |
| V-2603: her yeni Xcode sürümünde kilit ve yeniden derleme denetimi. Yapılmazsa temizlik reddedilir | Her Xcode sürümü |

M9'dan M14'e taşınanlar: V-2505, V-2507 ve optimizasyon ekranlarının fiziksel denetimi (V-2508).

Kullanıcı dosyalarına, kurulu rc2'ye, üretim verisine, simülatörlere ve runtime'lara dokunulmadı. Push, merge, tag veya yayın yapılmadı. M11 başlamadı.
