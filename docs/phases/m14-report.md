# M14 — Bağımsız Kabul ve Yayın Hazırlığı: Ara Rapor

Tarih: 2026-12-23 · Dal: `claude/project-thread-ytrfog` (yerel, push yok) · Başlangıç: `943a74e` (M13 belgeleri; uygulama kodu `e1a286b`) · Kararlar: D-278 – D-286

Durum: **kapandı. PO kararı: yerel production kabulü GO, kabul edilen kaynak `0510304` (D-287).** Genel yayın M15.

## Yapılanlar

- **Bağımsız inceleme** (`docs/reviews/m14-independent-review.md`): `e1a286b` için KOŞULLU GO. PO tarafından nihai teknik inceleme olarak kabul edildi (D-279).
- **F-01 giderildi (D-278):** varsayılan ad alanında optimizasyon kodla zorlanan bir yayın kapısının arkasında. Kapı, oturum bağlama doğrulandıktan sonra PO talimatıyla açıldı (D-285); kapalıyken Hizmet tutmayı reddediyor (`optimization_not_released`), CLI ve uygulama önizlemeyi reddediyor (`not_released`). Geri yükleme, kurtarma ve okuma açık kalıyor. Test ad alanı etkilenmiyor.
- **TD-M12-03 kapandı (D-281):** hata testteydi; hizmet 10 saniyelik doğrulama aralığında güvenli yönde reddediyor, test artık aralıktan uzun bekliyor. Ürün davranışı değişmedi.
- **Sürüm 1.3.0:** kimlikler, README, CHANGELOG, sürüm notu taslağı (`release/v1.3.0/RELEASE_NOTES.md`), MCP araç sonuçlarının ne içerdiği (`docs/mcp.md` §5).
- **Paketleme (D-280):** her commit için ayrı klasör (`build/release/v1.3.0/rc-<sha7>/`), kirli çalışma ağacını ve var olan klasörü reddediyor, kaynak commit'i ve SHA-256'yı yazıyor. Kabul edilmiş bir aday bir daha üzerine yazılamıyor.
- **Geliştirme yolu (D-282):** uygulamanın optimizasyon ekranları kullanıcının deposuna dokunmadan denenebiliyor. Yayın derlemesi `--observe-simulators` seçeneğini reddediyor (denendi, çıkış kodu 64).
- **Kapsam dışı bırakılanlar** backlog'da: V-2505 (iOS 27.x ve iPad) sonraki sürüm, temizlik yürütmesi ayrı bir kilometre taşı, S-3001 – S-3007.

## V-2508: uygulamanın optimizasyon ekranları

Tek kullanımlık iPhone 17, iOS 26.5 (23F73). Kurulu uygulama, hizmeti ve deposu çalışmıyordu ve dokunulmadı. Ayrıntı: `docs/simslim-integration.md` §11.4.

| Adım | Sonuç |
|---|---|
| Optimizasyon (Dengeli) | 106 servis durduruldu, iki kez geri okundu; bellek 2,80 GB → 1,45 GB |
| Başka araç simülatörü kullanırken onay | Reddedildi, hiçbir şey durdurulmadı (iki kez) |
| Geri yükleme | Loadvian yeniden başlatmayı istedi ve bekledi; elle yeniden başlatmadan sonra "Geri yüklendi" |
| İşlem sırasında uygulamanın zorla kapatılması | Yeniden açılışta "Denetim gerekli"; denetim "Kısmen uygulandı" dedi; geri yükleme ile çözüldü |
| Önizlemeden sonra yeniden başlatılan simülatörde onay | Reddedildi, ancak ekranda başka aracın reddi görüldü. Bu kural uygulamada ayrı olarak **görülemedi**; V-2506 ve birim testlerine dayanıyor |

Temizlik: test simülatörü silindi. iOS 27.2 cihazları kapalı ve değişmemiş, iOS 26.5 runtime yerinde, uygulama tercihleri öncesiyle aynı, benim başlattığım süreçler kapatıldı.

Bulgular: ayrıntı bölmesi açıkken altındaki liste denetimleri erişilebilirlik üzerinden ulaşılabilir kalıyor (S-3006, P1, V-2901 ile VoiceOver'da denenmeli). Yarım kalmış işlemi olan simülatör için Genel Bakış'ta "optimize edilebilir" önerisi görünüyor (S-3007, P2).

## V-2507: oturum bağlama (D-284)

Durdurma komutları artık onaylanan simülatör başlangıcına bağlı. Her komut `simctl spawn -w` ile askıda oluşturuluyor. Loadvian komutu yalnız şu koşullarda sürdürüyor: onaylanan `launchd_sim` sürecinin doğrudan çocuğu, durdurulmuş durumda, beklenen argümanlarla, tek ve yeni; ve o `launchd_sim` hâlâ simülatörün başlangıcı. Başka her durumda komut sürdürülmüyor ve sonlandırılıyor. Loadvian yalnız kendi oluşturduğu süreçlere sinyal gönderiyor; hizmet (daemon) hâlâ hiçbir sürece dokunmuyor.

Tek kullanımlık iPhone 17, iOS 26.5 (23F73), sonra silindi. Ayrıntı: `docs/simslim-integration.md` §11.5.

| Adım | Sonuç |
|---|---|
| 40. durdurma komutundan hemen önce simülatör yeniden başlatıldı | Yeni başlangıçta planın **106 servisinden 106'sı yüklü**, askıda komut kalmadı, kurtarma "Standart" dedi. Bağlama olmadan aynı adım yeni başlangıçta bir servisi durduruyordu (V-2506) |
| Kesintisiz Dengeli profil, bağlı komutlarla | Doğrulandı, iki kez geri okundu, ölçümlerle birlikte yaklaşık 80 saniye |
| Dışarıdan yeniden başlatmayla geri yükleme | Doğrulandı; kayıtlı ayarlar değişmedi |

Sınırlar: tek sistem sürümü ve iPhone. İstemci, komutlar askıdayken kapanırsa o komutlar askıda kalır, hiçbir şey yapmaz ve simülatörün o başlangıcıyla birlikte biter.

## Hedefli denetim (D-286)

PO kararıyla v1.3.0 için Codex denetiminin yerini, değişikliği yazmayan ayrı bir oturumdaki Fable 5.2 denetimi aldı. Yalnız son değişiklik (`40325aa..cbb7baa`) denetlendi. Karar: kapı açık olarak **koşullu** yayımlanabilir; kapıyı kapatmayı gerektiren kusur yok.

| Denetim bulgusu | Yapılan |
|---|---|
| Küçük kusur: sürdürülmeden başarıyla biten komut, başlangıç değişmişse ilk komut için "hiçbir şey başlamadı" sayılıyordu | Düzeltildi: artık "başlangıç değişti" (belirsiz) ya da aynı başlangıçta "başarısız"; birim testi eklendi |
| Fiziksel test, komutun yeni başlangıç altında gerçekten oluştuğunu kanıtlamıyordu | Yeni fiziksel test eklendi ve geçti: ikinci komut yeni başlangıç altında **askıda görüldü**, sürdürülmedi, sonra yok oldu; iki servis de yeni başlangıçta yüklü |
| `-w` Xcode'un `simctl` davranışı; tablo Xcode sürümünü sabitlemiyor; koşular tek seferlik | Bilinen sınır olarak sürüm notlarına ve §11.5'e yazıldı (Xcode 27.3 ile denendi) |

## S-3007

Son işlemi bitmemiş (kaydı `applying`, `restoring` ya da okunamayan) simülatör artık optimize edilebilir gösterilmiyor. Öneri motoru, `loadvian optimize eligibility` ve MCP aracı bunu yalnız kayıttan biliyor (`recovery_needed`); kimsenin önce durumu sorması gerekmiyor.

## Doğrulama

- Tam regresyon `8dffb21` üzerinde: **865 test, 0 hata**. PO talimatıyla tekrarlanmadı.
- Son değişiklik için hedefli koşu (ProviderKit, SRMCLI, hizmetin production testleri, AdvisorKit, MCP, IPC, çeviri): **266 test, 0 hata**.
- Fiziksel: `testFStopCommandsAreBoundToOneStart` (153 saniye) ve `testGACommandCreatedUnderAnotherStartIsEndedNotResumed` (57 saniye) geçti. İki tek kullanımlık simülatör de silindi.
- Yayın derlemesi: temizlik yürütme ve inceleme modu simgeleri yok; `cleanup run/finish` → `feature_disabled` (inceleme sırasında doğrulandı). Temizlik kapısına dokunulmadı.

## Kurulum ve kabul (2026-12-23)

- İmzalı ve notarize edilmiş aday `rc-0510304` PO onayıyla referans Mac'e kuruldu; ayrıntı `release/v1.3.0/RC_MANIFEST.md`. Depo yedeği ve RC2 uygulaması saklanıyor.
- Servis 1.3.0, IPC 8, schema 6; kayıtlar korundu.
- Kabulden sonra: menü çubuğu paneli açıldı, canlı değerleri gösterdi, "Simülatörler" düğmesi sayfayı açtı. Onay penceresi başlık, açıklama ve adlandırılmış iki düğme sunuyor; vazgeçme düğmesi tanımlı, varsayılan düğme yok. Kenar çubuğunda ok tuşlarıyla gezinme çalışıyor. Hiçbir işlem onaylanmadı.
- Engelleyici olmayan bulgular: S-3008 (bir kez görülen anlık "hizmete ulaşılamıyor" uyarısı), S-3009 (Tab sırası ve Escape arka planda denetlenemedi).

## Sonraki sürüme kalanlar

V-2505 (iOS 27.x ve iPad), V-2602, V-2701, V-2801 (kalan kısım), V-2802, V-2803, V-2901, V-2902, V-2402.

Push, merge, tag, GitHub Release, Homebrew ve web sitesi yapılmadı.
