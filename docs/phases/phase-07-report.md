# Faz 07 Raporu — M4-A: CLI ve MCP Entegrasyonu

Tarih: 2026-12-10 · Baz commit: `99980d3` (M3 kabulü, yerel) · Durum: **COMPLETED** (2026-12-10, D-093; Claude Code gerçek istemci doğrulaması geçti). Push yok.

## 1. Kapsam

M4 GO (D-090); yalnız M4-A uygulandı. M4-B (gerçek iş yükü ve simülatör aktivasyonu) ve M4-C (menü çubuğu) başlatılmadı. Daemon tek otorite olarak kaldı; CLI, MCP ve uygulama koordinasyon durumu tutmuyor.

## 2. Teslim edilenler

- **`srm mcp`** (yeni `SRMMCP` hedefi, `srm` binary'si içinde): native Swift, bağımlılık yok, stdio dışında dinleyici yok, telemetri yok, root yok (D-091).
  - MCP **2026-07-28** (istek başına `_meta`, `server/discover`, `resultType`, `ttlMs`/`cacheScope`) ve eski istemciler için **2025-11-25 / 2025-06-18 / 2025-03-26** `initialize` el sıkışması. Yalnız `tools` yeteneği.
  - **11 salt okunur araç**: `get_host_status` (bellek baskısı, swap doluluğu ve aktivitesi, CPU, disk, hacim tek araçta), `get_storage_summary` (yalnız kategori toplamları), `get_provider_status`, `list_simulators`, `get_daemon_status`, `list_managed_devices`, `list_leases`, `get_policy_status`, `evaluate_workload` (dry run), `list_workloads`, `get_queue_status`. Hepsi mevcut CLI komutlarını süreç içinde yeniden kullanıyor; yeni ölçüm yok.
  - **4 koordinasyon aracı** (`--enable-coordination` ile listelenir, M4-A'da yalnız test namespace): `manage_session`, `submit_workload`, `update_workload`, `manage_lease`. Oturum **bağlantıya bağlı**; token anında atılıyor, hiçbir çıktıda, logda veya konfigürasyonda yok; heartbeat ≤ 10 s.
  - Kısa çıktı varsayılan (`{value, unit, validity}`, sınırlı listeler, süreç/dosya listesi yok, 256 KiB üst sınır); hatalar kod + mesaj + `retryable` + uygulanabilir `hint` ile.
- **CLI**: `srm queue status` (salt okunur kuyruk görünümü), `srm mcp`, `srm mcp --print-config claude-code|codex|cursor` (yalnız metin basar, istemci dosyası düzenlemez), `--list-tools`. Mevcut komut anlamları değişmedi. Diğer istenen alanlar (host, baskı, swap, CPU, depolama, simülatör, havuz, oturum, lease, policy, iş yükü, provider, daemon/recovery) zaten mevcut komutlarla `--json` olarak karşılanıyor (docs/cli.md).
- **Dokümanlar (EN)**: `docs/mcp.md`, `docs/agent-integration.md` (kurulum, Claude Code/Codex/Cursor konfigürasyonu, araçlar, policy yorumu, 6 adımlı örnek iş akışı, güvenlik sınırları, kullanılamayan eylemler), `docs/cli.md`; D-091, D-092; roadmap ve backlog (S-1701…S-1706).
- **Uygulama**: değişiklik yok. Sessions sayfası MCP oturumlarını daemon kanıtıyla `mcp` istemci türüyle zaten gösteriyor; kanıtsız "bağlı" gösterimi yok. Ayrı entegrasyon paneli backlog'da (S-1704, M4-C).

## 3. Spesifikasyon doğrulaması

Resmi kaynak: modelcontextprotocol.io (2026-07-28 changelog, versioning, stdio transport, tools, `server/discover`; 2025-11-25 lifecycle/tools). Claude Code (code.claude.com/docs/en/mcp) ve Codex MCP dokümanları doğrulandı. **Cursor doğrulanamadı**: resmi doküman URL'leri cursor.com dışına yönlendiriyor; dokümanda "doğrulanmamış" olarak işaretlendi.

## 4. Doğrulama (hedefli; tam suite, benchmark, fuzz, stres yok)

| Kontrol | Sonuç | Düzey |
|---|---|---|
| `SRMMCPTests` (5 test): el sıkışma + 2026-07-28 müzakere (`-32022`, eksik `_meta`), geçersiz/bilinmeyen istekler (parse, batch, bilinmeyen metot/araç, geçersiz argüman, gizli koordinasyon aracı, 1 MiB satır), salt okunur araçlar (daemon yok/var), test-namespace koordinasyon akışı (oturum → değerlendirme → admitted → start → complete; lease acquire/renew/validate/release), daemon kopması → `session_lost`, her çıktıda `token` anahtarı yok, gerçek stdio süreci (yalnız MCP satırları, EOF'ta çıkış 0) | **5/5 geçti** | Protokol |
| `SRMCLITests` (dokunulan CLI: help, reason text, queue) | **43/43 geçti** | CLI |
| Canlı stdio: test-namespace `srmd` + `srm mcp --enable-coordination`, 40 s boşta (daemon 30 s idle limiti) sonra oturum açık, `submit_workload` → admitted/allow, temiz kapanış | **Geçti** | Protokol, gerçek süreçler |
| Gerçek MCP istemcisi: Claude Code 2.1.337, tek `claude -p` oturumu (geçici `--mcp-config`, `--strict-mcp-config`, `--tools ""`, yalnız 3 salt okunur araca izin, `--no-session-persistence`, haiku), izole test-namespace daemon | **Geçti**: sunucu `connected`, 11 salt okunur araç keşfedildi; `get_host_status`, `list_simulators`, `evaluate_workload` hatasız çağrıldı ve `structuredContent` döndü (decision `allow`, fixture sinyalleriyle). 4 tur, ~$0.003 | İstemci entegrasyonu |
| Codex, Cursor | **Doğrulanmadı** (test edilene kadar) | İstemci entegrasyonu |

Not: ilk canlı denemede havuz fixture'ında `schemaVersion` eksikti (benim hatam, daemon doğru şekilde reddetti); düzeltilip tekrarlandı.

## 5. Güvenlik sınırları

Korunan değişmezler: üretim simülatör mutasyonu yok, gerçek build yok, yıkıcı temizlik yok, süreç sonlandırma yok, MCP üzerinden dosya sistemi erişimi/yol argümanı yok, shell/komut çalıştırma yok, kimlik bilgisi ifşası yok, admission atlatma yok (sunucu yalnız `srmd`'ye iletir), ek otorite yok. Üretim namespace'inde koordinasyon hem sunucuda (`production_mutations_disabled`) hem daemon'da (`not_test_namespace`, `namespace_mismatch`) reddediliyor. Yönetilmeyen ajanlar kontrol edilmiyor; yalnız araçları çağıranlar koordinasyona katılıyor.

## 6. Kalan blocker'lar

Yok. Gerçek istemci doğrulaması (Claude Code) 2026-12-10'da geçti.

## 7. Engellemeyen teknik borç

S-1701 (Cursor formatı ve diğer istemciler), S-1702 (üretim aktivasyonu, M4-B), S-1703 (`outputSchema`, iptal bildirimi), S-1704 (uygulama entegrasyon paneli), S-1705 (CLI EN/TR insan çıktısı), S-1706 (stdin okuma döngüsü).

## 8. Host değişiklikleri ve temizlik

- Testler, canlı kontrol ve istemci doğrulaması yalnız `/tmp/srmmcp.*`, `/tmp/srmlive.*` ve `/tmp/srmcc.*` altında kendi test-namespace `srmd` süreçlerini başlattı; hepsi SIGTERM ile durduruldu ve dizinler silindi. Çalışan `srmd` yok.
- Simülatör boot edilmedi; yalnız `simctl list -j` okundu. Build çalıştırılmadı (yalnız bu paketin `swift build/test -j 2`'si; bellek baskısı boyunca WARN). Kalıcı Claude Code, Codex veya Cursor konfigürasyonu düzenlenmedi; Claude Code oturumu kaydedilmedi.

## 9. Git durumu

- M3 yerel commit: `99980d3` (seçici staging; başka oturumdan gelen "Future milestone candidates" değişiklikleri `docs/roadmap.md` ve `docs/product-backlog.md` içinde çalışma ağacında korunuyor, commit'e dahil edilmedi). Push yok.
- M4-A yerel commit'i onaylandı (seçici staging, ilgisiz roadmap/backlog değişiklikleri hariç). Push yok.

## 10. Karar bekleyen

M4-B uygulama kapısı: M4-B başlatılmadı; açık onay gerekiyor.
