# M20 — Gerçek ortam doğrulaması

Tarih: 2026-12-24 · Dal: `claude/project-thread-wrh08v` (yerel, gönderilmedi) · Ek: `m20-report.md`

> **Düzeltme (M20-R1, 2026-12-24, denetim bulgusu F-3).** Gerçek silmenin önce/sonra kanıtı **dört aracın hepsinde kayboldu**. Deneme betiği sabit dosya adları kullanıyordu; yarım dakika sonraki ikinci çalıştırma her araç için `before.json`, `after.json`, `diff`, `log` ve `watch.log` dosyalarının üzerine yazdı. Bu rapor bunu ilk hâlinde yalnızca npm gözlem kaydı için söylüyordu. `build/pilot-m20/second-run/` silmenin değil, **reddedilen ikinci çalıştırmanın** kaydıdır.
>
> - **§4'teki "Önbellek dışı kayıt" ve "Değişen, silinen, eklenen" satırları ile §7'deki `_logs` ve `_npx` karşılaştırması silme anını kanıtlamaz.** Dosyada kalan sayılar ikinci çalıştırmanındır.
> - Silme anından kalan doğrudan kayıt yalnızca `history.json` ve yalıtılmış günlükteki dört işlem kaydıdır (silinen öğe, boyut, boş alan, süre).
> - Denetçi, silmeden yaklaşık 45 dakika önceki deneme görüntüsünü (`dryrun-1720`) silme sonrasıyla karşılaştırdı. Composer 2.168/2.168, pip 332/332, SwiftPM 19/20 ve npm 124.195/124.201 kayıt aynıydı; farkların Loadvian'dan kaynaklandığına dair bulgu yok. `~/Sites` altındaki 413 kayıt ile `~/Library/Caches` altındaki 170 klasör adı o görüntüde yoktur ve **kanıtsızdır**.
> - Kayıp dosyalar yeniden üretilmedi. Aşağıdaki PASS sonuçları bu sınırla okunmalıdır; üretim uygunluğu için kanıtı korunan yeni bir deneme gerekir (V-4007).
> - SwiftPM'de kalan 27 dosya, aracın bilerek tuttuğu dosyalardır (D-414). Loadvian bunu o sırada söylemedi.

Geliştiren oturum yazdı. **Bağımsız denetim değildir.** Teknik kabul ve üretim kabulü ürün sahibinindir.

## 1. Sonuç

| Sağlayıcı | Sonuç | Gerekçe |
|---|---|---|
| Composer | **PASS** | Önbelleğin tamamı silindi, kapsam dışı değişiklik yok |
| SwiftPM | **PASS** | 59,9 MB'ın 59,4 MB'ı silindi, kapsam dışı değişiklik yok |
| npm (V-4005) | **PASS** | `_cacache` silindi; `_logs` içerik özetiyle, `_npx` ve diğer veriler ad, boyut, tarih ve dosya kimliğiyle aynı. Küçük önbellek, boyut veya hız kanıtı değildir |
| pip | **FAILED** | Güvenlik açısından sorun yok, ancak **17,6 MB'ın yalnızca 1,1 MB'ı silindi** ve Loadvian "Silindi" dedi |
| uv, Yarn 1.x, pnpm | **NOT RUN** | Bu Mac'te kurulu değil |

Bütün paket araçlarının üretim yetkisi **kapalı** kaldı. Bu sonuçlar hiçbirini açmaz.

## 2. Aday

**`4cab058107c3adc56f43652452e189597ec906b3`**. Önceki aday `7cd4372` yerine geçer. Fark: bir testin yapay verisi ve belgeler. `Sources` ve `Package.swift` aynıdır. Bu raporu ekleyen commit yalnızca belge içerir.

Denemeler `83b8fc0` derlemesiyle yapıldı; ürün kodu adayla aynıdır.

## 3. Nasıl yapıldı

- Her önbellek için önce güncel önizleme alındı. Hedef yollar onaydaki dört yolla aynıydı.
- Araçlar sırayla çalıştı. Onay kodlarını ürün sahibi kendi terminalinde yazdı. Bellek baskısı başlangıçta normaldi.
- Yalıtılmış hizmet ve deneme yolu (D-407) kullanıldı. Kurulu Loadvian'a dokunulmadı, hiçbir süreç sonlandırılmadı.
- Her araçtan önce ve sonra önbellek dışı dosyalar karşılaştırıldı: aracın diğer klasörleri, `~/Sites` altındaki paket ve kilit dosyaları, bağımlılık klasörlerinin kendisi ve `~/Library/Caches` içindeki klasör adları. Bağımlılık klasörlerinin içi karşılaştırılmadı.

## 4. Ölçümler

| | Composer 2.11.3 | pip 21.2.4 | SwiftPM (Xcode 27.3) | npm 11.21.3 |
|---|---|---|---|---|
| Başlangıç (UTC) | 15:04:50 | 15:05:05 | 15:05:20 | 15:05:34 |
| Süre, saniye çözünürlüğünde | 2 sn | 3 sn | 2 sn | 2 sn |
| Önce, diskte | 344.309.760 bayt | 17.612.800 | 59.920.384 | 6.696.960 |
| Silinen öğe | 1.313 | **5** | 779 | 735 |
| Silinen, diskte | 344.309.760 | **1.085.440** | 59.412.480 | 6.696.960 |
| Boş alan artışı | 328.474.624 | 331.776 | 17.006.592 | 6.451.200 |
| Kalan | yok | 29 dosya, 16,5 MB | 27 dosya, 0,5 MB | yok |
| Önbellek dışı kayıt, önce / sonra | 2.751 / 2.751 | 915 / 915 | 603 / 603 | 124.785 / 124.785 |
| Değişen, silinen, eklenen | 0 | 0 | 0 | 0 |

Boş alan bütün diskin ölçümüdür; o sırada başka programlar da yazıyordu. SwiftPM'de silinenden belirgin biçimde azdır; nedeni araştırılmadı.

## 5. Kayıt ve kurtarma

- `cleanup verify`: dört kayıt da diskle uyumlu.
- `cleanup recover`: açık kalan işlem yok. Geçici çalışma klasörü kalmadı.
- Kesinti olmadığı için gerçek bir kurtarma denenmedi; kesinti senaryoları otomatik testlerdedir.
- **İkinci çalıştırma:** Betik yaklaşık yarım dakika sonra bir kez daha çalıştırıldı. Loadvian Composer, pip ve SwiftPM'i yakın zamanda değiştikleri için reddetti; npm için klasör bulunamadı. Hiçbir şey silinmedi.

## 6. pip bulgusu

Kurulu pip 21.2.4 yalnızca `http` klasörünü ve wheel dosyalarını siler. Kalan dosyaların çoğu `http-v2` klasöründedir. Bu biçimi daha yeni pip sürümleri yazar ve eski sürüm tanımaz.

- **Veri kaybı yok.** Araç beklenenden azını sildi, fazlasını değil.
- **Sorun, ifadenin yanıltıcı olmasıdır.** Önizleme "en fazla 17,6 MB" dedi, sonuç "Silindi" oldu. Silinen 1,1 MB doğru gösterildi, ancak kalan bölüm söylenmedi.
- **Kayıt:** TD-4011. pip açılmadan önce düzeltilmeli ve gerçek önbellekte yeniden denenmeli. Kod bu aşamada değiştirilmedi, çünkü pip kapalıdır ve ikinci deneme için onay yoktur.

## 7. npm (V-4005, D-408)

| Kontrol | Sonuç |
|---|---|
| `_logs` | 50 dosya, SHA-256 ile önce ve sonra aynı |
| `_npx` ve `~/.npm` içindeki diğer klasörler | Aynı |
| Günlüğün geçici klasöre yazılması, gerçek önbellek | **Doğrudan görülmedi.** Gözlem kaydı ikinci çalıştırmada üzerine yazıldı; bu, benim deneme betiğimin kusurudur. `_logs` değişmediği için dolaylı kanıt vardır |
| Aynı kontrol, gerçek npm ve yapay önbellek | **PASS.** Tam test sırasında npm günlüğü iki kez Loadvian'ın geçici klasöründe görüldü |
| Eş zamanlı kurulum (TOCTOU, TD-4005) | **Açık.** npm önbelleğini kilitlemez; Loadvian uyarır, engelleyemez |

## 8. Yeniden oluşma

Her araçla yeni bir test projesi kuruldu; önbellek gerçek yerinde yeniden oluştu.

| Araç | Proje | Önbellek, önce → sonra | Yeniden kullanım |
|---|---|---|---|
| Composer | `psr/log`, `monolog` | 0 → 6 dosya | Ağ kapalıyken yeniden kuruldu |
| pip | `six`, `idna` | 29 → 33 dosya | İkisi de "Using cached" |
| SwiftPM | `swift-argument-parser` 1.5.0 | 27 → 50 dosya | "Fetched … from cache" |
| npm | `express`, `lodash` | 0 → 264 dosya | `npm ci --offline` ile 66 paket; `npm cache verify` 132 öğe |

## 9. TD-4010: eski sürüm testi

**İlk raporda yazdığım neden yanlıştı.** Hata Mac'teki bir süreçten değil, testin kendi yapay verisinden geliyordu. M9-R3'te yapay simülatör sürecine gerçekçi olmayan bir yol verilmişti; hizmet bunu haklı olarak "başka bir iş" saydı. Test yalnızca istendiğinde çalıştığı için bu fark edilmedi.

Yalnızca testin verisi düzeltildi, koruma değişmedi. Test, değiştirilmemiş 1.2.0-rc2 hizmetiyle **geçti**: çözülmemiş bir optimizasyon varken eski sürüm oturum, kira, güç ve iş isteklerini reddediyor ve veriyi değiştirmiyor. Aynı testin kontrol bölümü, koruma olmadan eski sürümün kira verdiğini gösteriyor. **TD-4010 kapandı.**

## 10. Erişilebilirlik

| Kontrol | Sonuç |
|---|---|
| Adlar, başlıklar, kapalı düğmeler (17 ekran) | **PASS**, `m20-report.md` §8 |
| Hareketi Azalt | Kodda: bütün animasyonlar bu ayara uyuyor. Ekranda denenmedi |
| Tab sırası, uygulama öndeyken | **NOT RUN.** Tab, uygulama arka plandayken çalışmıyor. Mac kullanımdaydı, uygulamayı zorla öne getirmedim |

**Bir insanın yapması gerekenler (V-2901):**
1. VoiceOver ile ana ekranları, Akıllı Optimizasyon'u ve temizlik onayını dinlemek.
2. Klavye gezintisi açıkken Tab sırasını, odak halkasını ve onay penceresinde Escape'i denemek.
3. Hareketi Azalt ve Kontrastı Artır açıkken ekranlara bakmak.

## 11. Test sonuçları

| Kontrol | Sonuç |
|---|---|
| Tam test seti, **aday `4cab058`** | 955 test: 943 geçti, 12 atlandı, 0 hata |
| Eski sürüm testi | Bu kez sete dahildi, geçti |
| Atlanan 12 | 7 fiziksel simülatör testi (**NOT RUN**, onaylı cihaz yok); 5 isteğe bağlı hız ölçümü (`7cd4372` için ayrı çalıştırıldı, geçti; ürün kodu aynı) |

Simülatör kullanılmadı.

## 12. Denetim ve açık konular

Denetim paketi hazır: `docs/reviews/m20-audit-brief.md`. **D-411 çekirdek çağrısı** için ayrı bölüm var: genel API durumu, ABI, notarization, eksik dosya, ilk denetim ve hata durumunda davranış. İki yöntem bu Mac'te 456 süreçte karşılaştırıldı, eksik dosya çıkmadı. Denetçiye açıkça sorulan nokta: çağrı beklenmeyen bir hatayla biterse kod bunu "bulunamadı" sayıyor.

| Kayıt | Konu | Durum |
|---|---|---|
| V-4005 | npm, gerçek önbellek | Tamam; §7'deki sınırla |
| V-4006 | Composer ve SwiftPM tamam; pip başarısız; uv ve Yarn 1 denenmedi | Kısmen açık |
| TD-4011 (yeni) | pip'in önbelleğin bir bölümünü bırakması | pip açılmadan önce şart |
| TD-4005 | npm'de eş zamanlı kurulum | Açık |
| V-2901, TD-4008 | İnsan eliyle erişilebilirlik | Açık |

Pano işlemcisi için yeni bir optimizasyon yapılmadı.

## 13. Önerilen karar

**Koşullu teknik kabul; üretim kabulü: NO-GO.** Sıradaki adım, Fable 5.2 ile ayrı oturumda bağımsız denetimdir. Bütün paket araçları kapalı kalmalı.
