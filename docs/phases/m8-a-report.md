# M8-A Raporu — AI Workspace Intelligence: Keşif ve Mühendislik Doğrulaması

Tarih: 2026-12-11 · Sürüm hedefi: v1.2.0 · Mod: salt okuma keşif · Kararlar: D-167–D-170 (önerilen) · Teknik belge: `docs/ai-workspace-intelligence.md`

## Sonuç

**Öneri: CONDITIONAL GO (kısıtlı kapsam).** M8-B yalnızca belgelenmiş sağlayıcı köklerinin salt okunur, yalnızca metadata envanterini yapabilir; tüm öğeler korumalı kalır, temizlik adayı üretilmez, atıf en fazla "probable" olur. Bu karar M8-B'yi başlatmaz; PO onayı gerekir.

## A. Baseline

- Dal `v1.1/m7-d-integration-release`, HEAD `3b035e2`, çalışma ağacı keşif öncesi temiz; tek etiket `v1.0.0` (v1.1.0 etiketi yok, beklenen).
- Kurulu uygulama `/Applications/Loadvian.app` 1.1.0 (1.1.0); dokunulmadı, servis yeniden başlatılmadı.
- `StoreSchema.currentVersion = 5`, `IPCProtocol.version = 5` (min/max 5) doğrulandı.
- D-166 kapanışı, TD-M7B-01/02/03 (açık) ve V-2107 (beklemede) doğrulandı; hiçbiri değiştirilmedi.
- Bu dal için PR #1 (https://github.com/onemsoft/loadvian/pull/1) UI'dan açıldı; M8-A için commit/push yapılmadı.
- Uyuşmazlık: yok.

## B. Sağlayıcı keşfi (2026-12-11, macOS 27.2.1, Mac16,1, 16 GiB, APFS, basınç normal)

| Sağlayıcı | Varyant / sürüm | Doğrulanan kökler | Kanıt | Tamamlanma |
|---|---|---|---|---|
| Claude Code CLI | 2.1.337 | `~/.claude`, `~/.claude.json`, `~/.local/share/claude`, `~/Library/Caches/claude-cli-nodejs` | Resmi doküman + yerel | Tam |
| Claude Desktop | uygulama 19.9903.1, gömülü Claude Code 2.1.341/2.1.345 | `~/Library/Application Support/Claude`, `~/Library/Logs/Claude`, önbellekler | Yerel (masaüstü veri kökü belgelenmemiş) | Tam |
| Cursor IDE | 3.34.8 | `~/Library/Application Support/Cursor`, `~/.cursor`, önbellekler | Yalnızca yerel; resmi doküman erişilemedi (Q-053) | Tam |
| Codex Desktop (ChatGPT uygulaması) | 26.1209.21633 (38623), `com.openai.codex` | `~/Library/Application Support/Codex`, `~/Library/Caches/Codex`, loglar | Yerel | Tam |
| Codex CLI | 0.177.0-alpha.2.1, uygulamaya gömülü, PATH'te yok | `~/.codex` (Desktop ile ortak) | Resmi doküman + kaynak (`main`) + yerel; yayın etiketiyle eşleşmedi (Q-054) | Tam |
| Cursor Agent CLI | kurulu değil | — | — | — |

Erişilemeyen kök yok. `CLAUDE_CONFIG_DIR`/`CODEX_HOME` keşif kabuğunda tanımsız; bu diğer süreçler için kanıt değildir.

## C. Ölçümler (ayrılmış GiB, metadata; tamamı korumalı)

| Sağlayıcı | Ayrılmış (mantıksal) | Dosya | Başlıca kategoriler |
|---|---|---|---|
| Claude Code | 5.55 (5.53) | 8 988 | projects/transcripts 5.0 GiB (P1), file-history 101 MiB (P2), CLI sürümleri 393 MiB (P3) |
| Claude Desktop | 13.39 (13.56) | 8 824 | vm_bundles 11.5 GiB (P3/PX), gömülü Claude Code ~1.6 GiB (P3), Electron önbellekleri ~0.25 GiB (PX), loglar 40 MiB (P5) |
| Cursor | 38.99 (38.63) | 138 297 | snapshots 18.4 GiB (P2; `stores/` 15.2 GiB paylaşımlı), `state.vscdb` 12.5 GB tek SQLite (P1), extensions 2.3 GiB (P3), Partitions 2.2 GiB, workspaceStorage 2.2 GiB (P3), loglar 434 MiB (P5) |
| Codex CLI evi | 1.92 (1.89) | 10 017 | sessions 795 MiB (P1, 90+ gün 194 dosya), SQLite depoları ~0.75 GiB (P1), `.tmp` 214 MiB (P6) |
| Codex Desktop | 1.22 (1.18) | 16 954 | uygulama durumu 629 MiB (P3), önbellek 596 MiB (PX), loglar 13 MiB (P5) |
| **Toplam** | **61.1 (60.8)** | 183 080 | 28 kök, 201 027 girdi, 12.9 sn |

Potansiyel temizlik planlama adayı: **yok**. P4 (doğrulanmış yeniden üretilebilir önbellek) olarak kanıtlanan öğe yok; P5/P6 sürüme özgü kanıt gelene kadar korumalı. Sınırlar: APFS klonları ayrılmış boyutta çift sayılır, benzersiz fiziksel kullanım bilinemez, ayrılmış boyut geri kazanılabilir alan değildir.

## D. Proje atfı

- Doğrulanmış eşleme: **yok**.
- Olası (probable): Loadvian — Claude projects 190 MiB; HayırMatik — Claude projects 187 MiB, Cursor projects 1.4 MiB, Cursor snapshot kökü 4.8 MiB; Chessaro — Cursor'da var, Claude'da yok.
- Paylaşımlı: Cursor `stores/` 15.2 GiB, `state.vscdb`, Codex veritabanları.
- Atfedilmemiş: Codex oturumları, Cursor workspaceStorage ve geri kalan her şey.
- Gizlilik: Claude/Cursor dizin adları yolu kayıplı kodlar; kesin yol yalnızca içerikte. Doğrulanmış atıf için ya açık bir Loadvian proje kaydı ya da PO onaylı tek alan okuması (Cursor `workspace.json` folder, Codex `threads.cwd`) gerekir (Q-055). Transkript asla okunmaz.

## E. Güvenlik bulguları

- **Kritik:** yok.
- **Yüksek:** (1) Cursor `state.vscdb` 12.5 GB tek veritabanı, kullanıcı verisi şüphesi; asla aday değil, dışarıdan sıkıştırılmaz. (2) Cursor `snapshots/stores` paylaşımlı nesne deposu; silme checkpoint'leri bozabilir, projeye bölünemez. (3) Codex oturumlarında saklama süresi yok; büyük, korunmalı kullanıcı verisi. (4) Cursor süreç başlıkları çalışma alanı adlarını içeriyor; Loadvian süreç başlıklarını saklamamalı (TD-M8A-02). (5) Mevcut `StorageRoot` değişmezi `~/Library` dışını yasaklıyor; sağlayıcı kökleri için karar gerekir (D-168).
- **Orta:** kayıplı proje kodlaması; APFS klon çift sayımı; iç içe köklerde symlink çift sayımı (TD-M8A-01); Codex DB adlarında nesil soneki (`state_5`, `logs_2`, `*_1`); Claude CLI ve Desktop aynı `~/.claude` üzerinde farklı Claude Code sürümleri; aktif WAL dosyaları; Cursor resmi kaynak eksikliği.
- **Düşük:** `~/.codex` içinde 11 artık geçici dosya; eski `statsig/todos` dizinleri.
- Korumalı yollar ve bilinmeyen artefaktlar: teknik belge §6 matrisi.

## F. Mühendislik doğrulaması

- Yöntem: atılabilir Python probu (yalnızca `lstat`, symlink izlemez, `st_dev` sınırını geçmez, giriş/süre/basınç bütçeli, arka plan QoS); sürümler `--version` ve `Info.plist` ile. Dosya içeriği, veritabanı, kimlik bilgisi, süreç ortamı veya komut satırı okunmadı.
- Çapraz kontrol (`~/.codex` ↔ `du`/`find`): ayrılmış birebir eşit (2 012 576 KiB), dosya sayısı eşit (10 017), mantıksal %0.24 fark (`du -A` 1 KiB yuvarlama + dizin boyutları).
- Sentetik fikstürler (geçici dizin, sonra silindi): symlink dışlama ve döngü ✓, hard link tek sayım ✓, APFS klon çift sayımı (beklenen sınırlama) ✓, sparse dosya ✓, izin reddi → kısmi ✓, örtüşen kökler → symlink çift sayımı **bulgu** (TD-M8A-01).
- Atlanan: sınıflandırma, atıf belirsizliği ve sürüm uyuşmazlığı yalnızca tasarım düzeyinde tanımlandı (M8-A'da üretim kodu yok); özel boyut (`ATTR_CMNEXT_PRIVATESIZE`) tekrar ölçülmedi (mevcut testlerle doğrulanmış); simülatör testi, tam test paketi ve Swift derlemesi çalıştırılmadı; Apple dokümanları yeniden çekilmedi.
- Kısıt: Cursor dokümanları ve forumu ilgisiz içeriğe yönlendiriyor; Claude Desktop sayfası kısmen okundu.

## G. Mimari öneri

- Yeniden kullanım: `StorageKit` (`FileTreeScanner`, `ScanBudget`, basınç kapısı, beş alanlı ölçüm, özel boyut), `StorageRoots` deseni, `ProtectionRules`/`StorageRiskClassifier`, `CleanupPlanner` (yürütülemez planlar), `VolumeCapacityProbe`, CLI/MCP okuma araçları, SwiftUI depolama görünümleri.
- Yeni: `AIProviderDescriptor` + statik uyumluluk tablosu, sağlayıcı kök çözücü, sağlayıcı kategorileri (korumalı), kök örtüşme normalizasyonu. Yeni daemon veya ikinci temizlik motoru yok.
- Şema/IPC: M8-B CLI/uygulama içi kalırsa protokol 5 yeterli; daemon/MCP üzerinden sunum protokol 6, büyüme geçmişi (M8-C) şema v6 gerektirir. Uygulanmadı.
- Performans: tek tarama, arka plan QoS, normal basınç, varsayılan 60 sn / 500 000 giriş bütçesi; bu host ~201 000 giriş gerektirdi.

## H. Kilometre taşı önerisi: CONDITIONAL GO

Koşullar / açık engeller: Q-053 (Cursor resmi kaynak), Q-054 (Codex sürüm eşleşmesi), Q-055 (atıf yöntemi PO kararı), Q-056 (Claude Desktop vm_bundles), D-168 (allow-list genişletme) PO onayı. Temizlik yürütme devre dışı kalır; TD-M7B-01/02/03 ve V-2107 değişmedi.

## I. Değişiklik özeti

- Oluşturulan: `docs/ai-workspace-intelligence.md`, `docs/phases/m8-a-report.md`.
- Güncellenen: `docs/decision-log.md` (D-167–D-170), `docs/open-questions.md` (Q-053–Q-056), `docs/product-backlog.md` (TD-M8A-01/02, S-2201/S-2202), `docs/roadmap.md` (M7/M8 satırları, M8 kabul kriterleri), `CLAUDE.md` (durum satırı).
- Geçici artefaktlar: prob, fikstür betiği ve ham envanter JSON'u yalnızca oturum scratchpad'inde; repoya eklenmedi; fikstür dizini silindi.
- Üretim kaynak değişikliği: YOK. Kurulu uygulama: YOK. Üretim StateStore: YOK. Temizlik yürütme: YOK. Commit/tag/push: YOK.
