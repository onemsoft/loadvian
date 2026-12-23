# M12 — Ürün Bütünleştirme ve Ajan Entegrasyonu: Kapanış Raporu

Tarih: 2026-12-23 · Dal: `claude/project-thread-qy6ebx` (yerel, push yok) · Başlangıç: `83d185e` · Kararlar: D-268 (M11 kabulü), D-269–D-272

## Sonuç

- **MCP:** üç yeni salt okunur araç. `get_recommendations`, `get_ai_workspace` (araçlar, depolama, büyüme, projeler, temizlik incelemesi) ve `get_optimization_eligibility`. Toplam 17 salt okunur araç; koordinasyon açıkken 24.
- **CLI:** `loadvian optimize eligibility`. `loadvian recommendations` artık uygulamayla aynı ölçüm geçmişini görüyor; önceden servis bu komutu reddediyordu.
- **Servis:** IPC 8, tek yeni salt okunur yöntem (`ai_history.summary`). Depo şeması değişmedi (6).
- **Uygulama:** menü çubuğunda ilk öneri, Simülatörler ve Depolama bağlantıları; çalışmayan, uyumsuz ve ulaşılamayan servis için ayrı açıklamalar; bilinmeyen sayılar "—".
- **Geçmişi silme (S-2220):** silinecek ölçüm sayısı, silinmeyenler ve geri alınamayacağı EN/TR yazılıyor. CLI `--confirm` olmadan aynı bilgiyi verip hiçbir şey silmiyor.

## İstemci uyumluluğu

| İstemci | Gözlenen sürüm | Durum | Doğrulanan | Test |
|---|---|---|---|---|
| Claude Code | 2.1.355 | Verified | Ajan oturumundan yeni araçların çağrılması | 2026-12-23 |
| Codex | 0.180.0-alpha.5 | Partial | Kendi MCP bağlantısıyla araçları bulma ve çağırma; ajan oturumu denenmedi | 2026-12-23 |
| Cursor | 3.36.4 | Unverified | Araç çağrısı görülmedi | – |

Testler yalıtılmış test servisi ve geçici ayar klasörleriyle yapıldı, kullanıcı ayarları değişmedi. Claude Code testi mevcut hesapla kısa bir oturum açtı (yaklaşık 0,003 USD); öneriler, simülatör adları ve araç sürümleri bu oturumda modele gitti.

## Kullanım kapsamı

| Bilgi | Uygulama | CLI | MCP |
|---|---|---|---|
| Öneriler | Öneriler, Genel Bakış, menü çubuğu | `recommendations` | `get_recommendations` |
| AI depolama, büyüme, projeler | AI Çalışma Alanı | `storage ai …` | `get_ai_workspace` |
| Temizlik planı | Depolama | `cleanup plan` | `plan_storage_recovery` |
| Optimizasyon uygunluğu | Simülatörler | `optimize eligibility` | `get_optimization_eligibility` |
| Onay ve yürütme | Var (temizlik yalnız geliştirme derlemesinde) | Etkileşimli terminal | **Yok** |

## Güvenlik sınırları

- Yeni araçlar yalnızca `view` ve `limit` alır; yol, bütçe, profil veya onay almaz. Yol, dosya adı ve içerik döndürmez.
- Taramalar bellek baskısı kapısını ve tek tarama kilidini korur; en çok 40 saniye sürer, sonuç 10 dakika yeniden kullanılır.
- `mcp` ham geçmişi, proje klasörlerini, kaydetmeyi ve silmeyi yine kullanamaz.
- M9/M10 yürütme kapıları değişmedi. Kurulu RC2'ye, production deposuna ve simülatörlere dokunulmadı.

## Testler

| Kapsam | Sonuç |
|---|---|
| Hedefli testler (MCP, IPC, servis, CLI, uygulama mantığı, metinler, depolama) | Geçti |
| Tam tur | 863 test; **1 hata** |
| Release derlemesi | Başarılı |

Hata `testOptimizationAndCoordinatedWorkExcludeEachOther`: kararsız bir test. M12'de 7 çalıştırmanın 3'ünde, değişiklik içermeyen `83d185e` üzerinde 26'nın 4'ünde aynı noktada düştü. Servis bu durumda tahsisi reddediyor, yani güvenli yönde kalıyor. Kök neden bulunmadı (TD-M12-03, M14 öncesi zorunlu).

Tam turdan sonra yalnızca belgeler ve yorumlardaki karar numaraları değişti.

## Yapılmayanlar

- Yeni ekranlar ve silme onayı çalışan uygulamada gözle denenmedi (V-2801).
- Yeni araçların depolama taraması bu Mac'in gerçek verisinde çalıştırılmadı; geçici klasörle test edildi.
- Cursor araç çağrısı (V-2802) ve Codex ajan oturumu (V-2803).
- Bağımsız denetim yapılmadı; kapsamlı Codex denetimi M14'te. Bu rapordaki inceleme uygulayanın kendi incelemesidir.

## Teknik öneri

Geliştirme sürümü olarak **kabul (GO)**; public release kabulü değildir. M9, M10 ve M11'in açık koşulları ile V-2801 ve TD-M12-03, M14 için açık kalır.
