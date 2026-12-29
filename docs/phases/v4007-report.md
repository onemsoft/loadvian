# V-4007: Gerçek önbellek doğrulaması ve M20 teknik kabulü — rapor

Tarih: 2026-12-25 · Kaynak: `735a406c1951333048627e919ab30e499fd2daf4` · Geliştiren oturum yazdı; bağımsız değerlendirme değildir.

## 1. Özet

| Sağlayıcı | Sonuç | Neden |
|---|---|---|
| Composer 2.11.3 | **PASS** | Onaylanan her şey silindi, dışarıda değişiklik yok, kanıt tam |
| SwiftPM, Xcode 27.3 (27C47) | **PASS** | Onaylanan her şey silindi, 27 beklenen dosya kaldı ve ayrı gösterildi |
| npm 11.21.3 | **BLOCKED** | Onay beklenirken başka npm komutları önbelleği değiştirdi. Loadvian reddetti, hiçbir şey silmedi |

Bütün paket araçlarının üretim yetkisi kapalı kaldı. Kaynak kodu değişmedi, simülatör çalıştırılmadı, kurulu Loadvian'a dokunulmadı, hiçbir şey gönderilmedi.

## 2. M20 teknik kabul kaydı

Ürün sahibi 2026-12-25'te `735a406` için **GO** verdi; belge kaydı `fc76b22` (D-416). F-1, F-2 ve F-3 kapandı. Denetim kaydı, sınırları ve N-1 ile N-4: `docs/reviews/m20-r1-independent-review.md`.

**Test kanıtı.** 967 test: 955 geçti, 12 atlandı, 0 hata. Ham çıktı temiz çalışma ağacında `735a406` SHA'sını gösteriyor; sonrasında kaynak, test veya betik değişmedi. Bu yüzden tur tekrarlanmadı. Paralel çıktı atlananları göstermediği için sayı, atlanabilen testlerin ayrı ve sıralı çalıştırılmasından geliyor (7 fiziksel simülatör, 5 isteğe bağlı hız testi).

**Yayın derlemesi.** npm, Composer, SwiftPM, pip, uv ve Yarn için `--pilot-cache`, ayrıca `--pilot-folder`: önizleme ve çalıştırma reddedildi (`feature_disabled`).

## 3. Yöntem ve koşullar

- İkililer sabitlendi, her çalıştırmada SHA-256 ile kontrol edildi. Son kaynak değişikliğinden sonra derlendiler: `loadvian` `ddac7dcc…06b73fc`, `loadviand` `3fbcf780…cff673e8`.
- Her araç için yeni önizleme alındı, kodları Onur terminalde yazdı. Araçlar sırayla çalıştı.
- İlk kontrolde bellek baskısı uyarı düzeyindeydi ve Cursor'ın üç `npm exec` süreci açıktı. Deneme, Onur Cursor'ı kapatana ve baskı normale dönene kadar başlatılmadı. Hiçbir kullanıcı süreci sonlandırılmadı.

## 4. Sonuçlar

| | Composer | SwiftPM | npm |
|---|---|---|---|
| Hedef | `~/Library/Caches/composer` | `~/Library/Caches/org.swift.swiftpm` | `~/.npm/_cacache` |
| Onaylanan içerik | 6 dosya, 0,34 MB | 50 dosya, 7,7 MB | 265 dosya, 6,7 MB |
| Loadvian'ın sonucu | `deleted` | `deleted` | Reddedildi: `changed_since_review` |
| Silinen (diskte) | 335.872 bayt | 7.192.576 bayt | 0 |
| Kalan uygun dosya | 0 | 0 | Hepsi |
| Beklenen kalıntı | 0 | 27 dosya, 507.904 bayt | — |
| Gözlenen boş alan farkı | +561.152 bayt | +20.480 bayt | — |
| Önbellek dışı kayıt | 2.574, değişiklik yok | 428, değişiklik yok | 124.608; 7 npm günlüğü eklendi, 7'si silindi |
| `verify` ve `recover` | Tutarlı, açık işlem yok | Tutarlı, açık işlem yok | Doğrulanacak işlem yok, açık işlem yok |
| Yeniden oluşma ve kullanım | Geçti: ağ kapalıyken önbellekten kuruldu | Geçti: ikinci proje önbellekten aldı | Yapılmadı |

**SwiftPM kalıntıları:** `manifests/ManifestLoading/` altında 22 dosya, `manifest.db-shm`, `manifest.db-wal` ve paket koleksiyonunun 3 dosyası. SwiftPM'in bilerek tuttukları; onaylanıp da silinmeyen dosya yok.

**SwiftPM boş alanı:** 7,2 MB silindi ama diskte yalnızca 20 KB fark görüldü. Fark bütün diski kapsar ve başka yazmalar da etkiler. APFS'in paylaşılan blokları olası bir nedendir; doğrulanmadı. Silinen boyut, kazanılan boş alan olarak sunulmamalı.

**npm:** 09:18:16'da başka bir proje için `npm run dev`, 09:18:31'de MCP sunucuları için `npm exec` komutları başladı. Bunlar önbelleğe yazdı ve npm'in kendi 10 günlük sınırı yüzünden eski günlükleri sildi; başlık satırları bu komutları gösteriyor. Loadvian'ın temizlik komutu başlamadı. Bu yüzden `_logs` koruması ve geçici günlük klasörü bu çalıştırmayla **kanıtlanmadı**. TD-4005'in anlattığı durum gerçek ortamda görüldü: son kontrolden önceki kullanım yakalanıyor, sonrasında başlayan kullanım yakalanamaz.

## 5. Kanıt

Klasör: `build/validation/runs/` (yalnızca bu Mac'te). `check` bütün klasörleri tam ve değişmemiş buldu; sonraki çalıştırmalar öncekileri değiştirmedi.

| Çalıştırma | Tür | `MANIFEST.json` SHA-256 |
|---|---|---|
| `20261224T161058Z-composer-781d39f4` | Önizleme | `98a8fa930d021251373fabbc1671c1037cad10d9465921f5492874f5e39558a4` |
| `20261224T161103Z-swiftpm-d93830ab` | Önizleme | `e32dcd6930aa1c536637d55c55a132a05a3a5cc45908a64b1873e129b145bbaf` |
| `20261224T161104Z-npm-c400bc16` | Önizleme | `9e06158fb88dce23e13a7e8f43eb0c7ffb326ff6e517ee4a1614984bc59db42c` |
| `20261224T162304Z-swiftpm-ecc3cd30` | Önizleme | `9169a0479fcf93ee4b9249751ec4a806feaa87880d5f514ccbec5ebde367b4d1` |
| `20261225T061401Z-composer-bbd0f91d` | Önizleme | `23333bd05eeb4163a8df4c83ec2f94e53717aa9ad2456aae4769a8b599c6d440` |
| `20261225T061405Z-swiftpm-3342d274` | Önizleme | `6f42aeda14e17080f987adfba670e74f6643c4883ba210498a2aece151bb8317` |
| `20261225T061415Z-composer-c284bd51` | Temizlik | `cb1018478810fcb8487e568802fc901ec46353db9212c96c14d5acd3687a0aba` |
| `20261225T061613Z-swiftpm-4112673e` | Temizlik | `b2a58d79ac69481cbf9075738d6c104860e8bfd2f5a344368a5bf093276c6b59` |
| `20261225T061701Z-npm-bf52def2` | Önizleme | `fd20a30762248011b0cd1ebf364569bae7c39978020e7d5302e8aa4099737133` |
| `20261225T061738Z-npm-96fa61ff` | Temizlik | `edef8ffb1457575a2f574d3a5149d9425f11c7d5f5df7b685dadf0ea8a26a059` |

Yeniden oluşma: `build/validation/regeneration-composer-20261225/` ve `regeneration-swiftpm-20261225/`. Tam test: `full-test-735a406/`. Yayın reddi: `release-refusal-735a406.txt`.

## 6. Üretim uygunluğu önerisi

| Sağlayıcı | Öneri |
|---|---|
| Composer | Açılmaya aday. Ayrı karar gerekir |
| SwiftPM | Açılmaya aday. Ayrı karar gerekir; boş alan kazancı garanti edilmemeli |
| npm | Kapalı kalsın: V-4007 tamamlanmadı, TD-4005 açık |
| pip, uv, Yarn 1 | Kapalı kalsın |

Bu öneri hiçbir yetkiyi açmaz.

**Karar (Ürün sahibi, 2026-12-25, D-417):** Composer ve SwiftPM 1.5.0 için üretimde yetkilendirildi. npm yetkilendirilmedi; sonucu BLOCKED olarak kalır. Bu raporun sonuçları ve kanıt klasörleri değişmedi.

## 7. Açık riskler

- npm kilidi (TD-4005) ve npm denemesinin sonucu Ürün sahibi npm için ayrıca karar verecek; o zamana kadar sonuç BLOCKED.
- **Gerçek kullanım (TD-4017):** npm tabanlı MCP sunucuları saatlerce açık kalıyor. Loadvian boştaki bu süreçleri önizlemede engel saymadı; "çalışan npm işlemi yok" koşulu bu denemenin kuralıydı. Yeni başlayan sunucular ise önbelleğe yazdı ve silme reddedildi. Şimdilik kaynak değişikliği yok.
- Önbellekler küçüktü; deneme büyük önbelleklerdeki süreyi ve kazancı kanıtlamaz.
- `node_modules` ve `vendor` klasörlerinin içi karşılaştırılmadı (N-4). Deneme, geliştirme derlemesiyle yapıldı.
- Sistem programı istisnasının varsayımları (D-413, N-1) yalnızca bu macOS sürümünde ölçüldü. Sayaç: TD-4016.
- TD-4011, TD-4012, TD-4013 ve TD-4015 açık.

## 8. İmzalı yerel aday için kalan koşullar

1. Ürün sahibinin imzalı aday hazırlama talimatı ve sürüm numarası kararı.
2. Hangi paket araçlarının açılacağı kararı, ya da hepsinin kapalı kalması. Bir aracı açmak kaynak değişikliğidir: yeni SHA, tam test turu ve fark denetimi gerekir.
3. Elle kontroller: VoiceOver ve klavye (V-2901), yayın derlemesinin performansı (V-2902).
4. İmzalama, noter onayı ve kurulum için ayrı onaylar.
