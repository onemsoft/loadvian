# M5-A Uygulama Raporu — Kontrollü Yeniden Adlandırma (R1 + R2)

Tarih: 2026-12-10 · Durum: **M5-A uygulama kabul kapısında** · Doküman commit'i: `99db8ab` · Kararlar: D-115, D-116

## 1. Uygulanan değişiklikler

| Alan | Önce | Sonra |
|---|---|---|
| Ürün adı / görünen ad | Simulator Resource Manager | **Loadvian** |
| Uygulama paketi | `build/Simulator Resource Manager.app` | `build/Loadvian.app` (iç yürütülebilir dosya `SRMApp` olarak kaldı) |
| Bundle id | `com.onemsoft.labs.simulator-resource-manager` | `com.onemsoft.labs.loadvian` |
| CLI | `srm` | `loadvian` |
| Daemon / helper | `srmd`, `Contents/Helpers/srmd` | `loadviand`, `Contents/Helpers/loadviand` |
| MCP sunucusu | `srm` / "Simulator Resource Manager" | `loadvian` / "Loadvian" (araç adları ve şemalar aynı) |
| State | `~/Library/Application Support/SimulatorResourceManager/authority` | `~/Library/Application Support/Loadvian/authority` |
| Socket / lock | `$TMPDIR/srm/srmd.sock`, `srmd.lock` | `$TMPDIR/loadvian/loadviand.sock`, `loadviand.lock` |
| Demo / log | `$TMPDIR/srm-demo`, `$TMPDIR/srm-app` | `$TMPDIR/loadvian-demo`, `$TMPDIR/loadvian-app` |
| Tercihler / bildirim id'leri | `srm.*` | `loadvian.*` |
| Kullanıcı metinleri | CLI, MCP açıklamaları, uygulama EN/TR katalogu | "Loadvian" / `loadvian` |
| Dokümanlar | README ve 19 güncel teknik doküman | yeni adlar; `agent-integration.md` içinde "Upgrading from srm" bölümü |

Korunanlar: `SRM*` modül ve tip adları, Swift paket adı, IPC v4, SQLite v3, JSON anahtarları, MCP araç adları ve şemaları, güvenlik ve yetkilendirme semantiği, tarihsel raporlar ve kararlar.

Neden `SRMApp` kaldı: büyük/küçük harf duyarsız APFS'te `Loadvian` ve `loadvian` aynı build dizininde aynı dosya olur.

## 2. Geçiş güvenliği

- Eski `SimulatorResourceManager` dizini okunmuyor, taşınmıyor, değiştirilmiyor, silinmiyor. `loadviand run` yalnızca varlığını logluyor.
- Eski state, runtime ve ürün klasörleri test namespace izolasyonunda üretim bölgesi sayılıyor.
- `loadviand run` (default namespace), eski `srmd` lock'u tutuyorsa veya eski socket dinliyorsa başlamayı reddediyor (exit 75). Probe salt-okunur ve hata durumunda kapalı tarafta kalıyor.
- Yeni authority boş başlıyor; production activation kapalı.
- Claude Code, Codex ve Cursor yapılandırmalarına dokunulmadı. Güncelleme adımları `docs/agent-integration.md#upgrading-from-srm` içinde.

## 3. Yapılan hedefli doğrulama

| Kontrol | Sonuç |
|---|---|
| `swift build -j 2` | Başarılı |
| Etkilenen testler: CLITests, Phase02CLITests, MCPServerTests, MultiProcessTests, NamespaceIsolationTests (+1 yeni), SRMAppCore testleri (bağlantı, demo/transport, lokalizasyon, menü çubuğu, bildirim, gözlem), RuntimePathTests (+1 yeni) | Tümü geçti, atlanan yok |
| `loadvian --version`, `--help`, `status --json` | `loadvian 0.7.0-beta.dev+phase07`; JSON `"tool": "loadvian"` |
| `loadviand version` | `loadviand … protocol 4` |
| MCP `initialize` (stdio) | `serverInfo: {name: loadvian, title: Loadvian}` |
| `scripts/build-app.sh debug` | `Loadvian.app`, bundle id `com.onemsoft.labs.loadvian`, ad-hoc imza |
| Daemon (default namespace, yalnızca gözlem) | Başladı; `loadvian daemon status`: protocol 4, schema v3, 0 cihaz, 0 lease |
| `Loadvian.app` açılışı ve daemon bağlantısı | Uygulama açıldı; `lsof` ile uygulamanın Unix socket'inin `loadviand.sock` bağlantısına bağlı olduğu doğrulandı |
| Production activation | `enabled: false`, kapsam yok, yönetilen cihaz yok |
| Eski state | Önce/sonra parmak izi aynı (4897 dosya, boyut, en son mtime, sqlite/lock SHA-1) |
| Temizlik | Uygulama kapatıldı, kendi başlattığım daemon SIGTERM ile durdu (`drained=true`); simülatör boot edilmedi (0 booted) |

Not: Daemon'u CLI'dan ilk kez başlatırken `~/Library/Application Support/Loadvian` klasörü yoktu ve daemon (mevcut tasarım gereği) yalnızca son klasörü oluşturduğu için reddetti. Uygulamanın launcher'ının yaptığı gibi bu klasörü 0700 ile elle oluşturdum.

Çalıştırılmayanlar: tam regresyon, benchmark, gerçek build, simülatör boot.

## 4. Kalan sınırlamalar

- Eski bir `srmd` binary'si `loadviand`'dan **sonra** başlatılırsa yeni kod bunu engelleyemez. Her iki authority'de de activation kapalı olduğu için üretim değişikliği yapılamaz.
- Eski build çıktıları (`build/Simulator Resource Manager.app`, `.build/*/srm`, `srmd`) silinmedi.
- CLI'dan temiz bir makinede `loadviand run`, `Loadvian` üst klasörü yoksa reddediyor (mevcut davranış; uygulama klasörü oluşturuyor).
- Yeni bundle id nedeniyle uygulama tercihleri ve bildirim izni sıfırlanır.
- Uygulama içi menü çubuğunun ve ana pencerenin görsel kontrolü yapılmadı (ekran görüntüsü alınmadı).
- Midnight Teal (D-116) yalnızca dokümante edildi, UI'a uygulanmadı. İkon yok. Q-041 açık; Q-038 D-117 ile hafif bir yayın öncesi kontrol maddesine indirildi (engel değil).
- Uzak depo adı, görünürlük, Homebrew, DMG, notarization ve web sitesi bu kapsamda değil.

## 5. Git durumu

`99db8ab` doküman commit'i yerel. Uygulama değişiklikleri **commit edilmedi**: 89 dosya (2 yeniden adlandırma `Sources/srm` → `Sources/loadvian`, `Sources/srmd` → `Sources/loadviand`) ve bu rapor. Push yok.
