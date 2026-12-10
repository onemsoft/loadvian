// Loadvian brand asset generator (M5-A visual identity, D-118).
//
// Deterministic and dependency-free: every vector asset is written as a self-contained SVG from the
// geometry below; PNG exports are rendered from those SVGs with the system SVG renderer (NSImage /
// CoreSVG). Secondary text in raster marketing images is drawn with Inter (OFL-1.1, bundled
// unmodified in assets/brand/fonts/inter/ with its license) through CoreText (CoreSVG does not
// render <text>); SVG lockups keep that text as live text with an Inter-first font stack.
//
// Usage (from the repository root):  swift scripts/brand/generate-brand-assets.swift
// Output: assets/brand/** and the runtime SVGs in Sources/SRMApp/Resources/.
import AppKit
import CoreText
import Foundation

// MARK: - Canonical palette (PO, M5-A visual identity GO)

enum Palette {
    static let midnight = "#0F172A"
    static let teal = "#14B8A6"
    static let mint = "#5EEAD4"
    static let pearl = "#F8FAFC"
    static let slate = "#94A3B8"
    // Derived shades (gradients and depth only; never status colors).
    static let tealDeep = "#0D8C80"
    static let tealShadow = "#0B5F59"
    static let tealNight = "#0A3D3C"
    static let midnightTeal = "#0E2A36"
    static let mintLight = "#8FF3E3"
    static let pearlTint = "#D3F4EF"
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let brand = root.appendingPathComponent("assets/brand")
let appResources = root.appendingPathComponent("Sources/SRMApp/Resources")

func dir(_ sub: String) -> URL {
    let u = brand.appendingPathComponent(sub)
    try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

func write(_ text: String, _ url: URL) {
    try! text.write(to: url, atomically: true, encoding: .utf8)
}

func f(_ v: Double) -> String {
    let r = (v * 100).rounded() / 100
    return r == r.rounded() ? String(Int(r)) : String(r)
}

// MARK: - Geometry

/// A geometric L: stem from (x0, y0) down to y2, foot from x0 to x2, thickness w; outer radius r,
/// inner fillet ri.
struct LShape {
    var x0: Double, y0: Double, w: Double, x2: Double, y2: Double, r: Double, ri: Double

    func translated(_ dx: Double, _ dy: Double) -> LShape {
        LShape(x0: x0 + dx, y0: y0 + dy, w: w, x2: x2 + dx, y2: y2 + dy, r: r, ri: ri)
    }

    var d: String {
        let x1 = x0 + w, y1 = y2 - w
        return "M\(f(x0 + r)) \(f(y0))H\(f(x1 - r))A\(f(r)) \(f(r)) 0 0 1 \(f(x1)) \(f(y0 + r))"
            + "V\(f(y1 - ri))A\(f(ri)) \(f(ri)) 0 0 0 \(f(x1 + ri)) \(f(y1))"
            + "H\(f(x2 - r))A\(f(r)) \(f(r)) 0 0 1 \(f(x2)) \(f(y1 + r))"
            + "V\(f(y2 - r))A\(f(r)) \(f(r)) 0 0 1 \(f(x2 - r)) \(f(y2))"
            + "H\(f(x0 + r))A\(f(r)) \(f(r)) 0 0 1 \(f(x0)) \(f(y2 - r))"
            + "V\(f(y0 + r))A\(f(r)) \(f(r)) 0 0 1 \(f(x0 + r)) \(f(y0))Z"
    }
}

struct Square {
    var x: Double, y: Double, s: Double, r: Double
    var d: String {
        "M\(f(x + r)) \(f(y))H\(f(x + s - r))A\(f(r)) \(f(r)) 0 0 1 \(f(x + s)) \(f(y + r))V\(f(y + s - r))"
            + "A\(f(r)) \(f(r)) 0 0 1 \(f(x + s - r)) \(f(y + s))H\(f(x + r))A\(f(r)) \(f(r)) 0 0 1 \(f(x)) \(f(y + s - r))"
            + "V\(f(y + r))A\(f(r)) \(f(r)) 0 0 1 \(f(x + r)) \(f(y))Z"
    }
}

/// Layered Core symbol in a 512 × 512 design space: a front L, back layers offset towards the
/// bottom-left (parallel workloads), and the isolated core square.
struct Symbol {
    var front: LShape
    var back: [LShape]       // nearest first
    var core: Square
    var offset: (Double, Double)  // centering translation

    static let full: Symbol = {
        let front = LShape(x0: 160, y0: 82, w: 102, x2: 414, y2: 348, r: 28, ri: 22)
        return Symbol(front: front, back: [front.translated(-27, 27), front.translated(-54, 54)],
                      core: Square(x: 300, y: 88, s: 88, r: 20), offset: (-2, 8))
    }()

    /// Simplified geometry for small sizes (menu bar, favicon): one back layer, heavier strokes.
    static let compact: Symbol = {
        let front = LShape(x0: 176, y0: 86, w: 112, x2: 430, y2: 358, r: 28, ri: 22)
        return Symbol(front: front, back: [front.translated(-44, 44)],
                      core: Square(x: 330, y: 86, s: 100, r: 22), offset: (-25, 9))
    }()
}

enum SymbolStyle {
    case fullColor, fullColorOnLight, flat, mono(String)
    var isOnLight: Bool { if case .fullColorOnLight = self { true } else { false } }
}

/// Returns (defs, body) for the symbol drawn in its 512 space; `id` keeps gradient ids unique.
func symbolParts(_ s: Symbol, _ style: SymbolStyle, id: String) -> (defs: String, body: String) {
    let t = "translate(\(f(s.offset.0)) \(f(s.offset.1)))"
    switch style {
    case .fullColor, .fullColorOnLight:
        // On light backgrounds the pearl core would vanish; it becomes Midnight there.
        let core = style.isOnLight ? (Palette.midnightTeal, Palette.midnight) : ("#FFFFFF", Palette.pearlTint)
        let backFills = ["url(#\(id)-b0)", "url(#\(id)-b1)"]
        var defs = """
        <linearGradient id="\(id)-f" x1="0" y1="0" x2="1" y2="1">\
        <stop offset="0" stop-color="\(Palette.mintLight)"/><stop offset="0.45" stop-color="\(Palette.mint)"/>\
        <stop offset="1" stop-color="\(Palette.teal)"/></linearGradient>
        <linearGradient id="\(id)-h" x1="0" y1="0" x2="0" y2="1">\
        <stop offset="0" stop-color="#FFFFFF" stop-opacity="0.38"/><stop offset="0.35" stop-color="#FFFFFF" stop-opacity="0"/>\
        </linearGradient>
        <linearGradient id="\(id)-b0" x1="0" y1="0" x2="1" y2="1">\
        <stop offset="0" stop-color="\(Palette.teal)"/><stop offset="1" stop-color="\(Palette.tealDeep)"/></linearGradient>
        <linearGradient id="\(id)-b1" x1="0" y1="0" x2="1" y2="1">\
        <stop offset="0" stop-color="\(Palette.tealShadow)"/><stop offset="1" stop-color="\(Palette.tealNight)"/></linearGradient>
        <linearGradient id="\(id)-c" x1="0" y1="0" x2="1" y2="1">\
        <stop offset="0" stop-color="\(core.0)"/><stop offset="1" stop-color="\(core.1)"/></linearGradient>
        """
        defs += "\n"
        var body = "<g transform=\"\(t)\">"
        for (i, b) in s.back.enumerated().reversed() {
            body += "<path d=\"\(b.d)\" fill=\"\(backFills[min(i, 1)])\"/>"
        }
        body += "<path d=\"\(s.front.d)\" fill=\"url(#\(id)-f)\"/>"
        body += "<path d=\"\(s.front.d)\" fill=\"url(#\(id)-h)\"/>"
        body += "<path d=\"\(s.core.d)\" fill=\"url(#\(id)-c)\"/></g>"
        return (defs, body)
    case .flat:
        let fills = [Palette.teal, Palette.tealShadow]
        var body = "<g transform=\"\(t)\">"
        for (i, b) in s.back.enumerated().reversed() { body += "<path d=\"\(b.d)\" fill=\"\(fills[min(i, 1)])\"/>" }
        body += "<path d=\"\(s.front.d)\" fill=\"\(Palette.mint)\"/><path d=\"\(s.core.d)\" fill=\"\(Palette.pearl)\"/></g>"
        return ("", body)
    case .mono(let color):
        // One color. Each back layer is separated from the layer in front of it by a knock-out gap.
        let gap = 14.0
        var defs = ""
        var body = "<g transform=\"\(t)\" fill=\"\(color)\">"
        let layers = [s.front] + s.back
        for i in stride(from: layers.count - 1, through: 1, by: -1) {
            defs += "<mask id=\"\(id)-m\(i)\" maskUnits=\"userSpaceOnUse\" x=\"0\" y=\"0\" width=\"512\" height=\"512\">"
                + "<rect width=\"512\" height=\"512\" fill=\"#FFFFFF\"/>"
                + "<path d=\"\(layers[i - 1].d)\" fill=\"#000000\" stroke=\"#000000\" stroke-width=\"\(f(gap * 2))\" stroke-linejoin=\"round\"/></mask>\n"
            body += "<path d=\"\(layers[i].d)\" mask=\"url(#\(id)-m\(i))\"/>"
        }
        body += "<path d=\"\(s.front.d)\"/><path d=\"\(s.core.d)\"/></g>"
        return (defs, body)
    }
}

func svgDoc(width: Double, height: Double, defs: String, body: String, title: String) -> String {
    """
    <svg xmlns="http://www.w3.org/2000/svg" width="\(f(width))" height="\(f(height))" viewBox="0 0 \(f(width)) \(f(height))" role="img" aria-label="\(title)">
    <title>\(title)</title>
    <defs>
    \(defs)</defs>
    \(body)
    </svg>

    """
}

// MARK: - Wordmark (custom geometric letterforms; no font files)

/// Wordmark "Loadvian" in an 800 × 160 box: baseline 150, x-height 50, cap/ascender 10.
func wordmarkBody(color: String) -> String {
    var x = 0.0
    var out = "<g fill=\"\(color)\">"
    func rect(_ rx: Double, _ ry: Double, _ w: Double, _ h: Double, _ r: Double = 0) {
        out += "<rect x=\"\(f(rx))\" y=\"\(f(ry))\" width=\"\(f(w))\" height=\"\(f(h))\"\(r > 0 ? " rx=\"\(f(r))\"" : "")/>"
    }
    func ring(_ cx: Double) {
        out += "<path fill-rule=\"evenodd\" d=\"M\(f(cx - 50)) 100a50 50 0 1 0 100 0a50 50 0 1 0 -100 0Z"
            + "M\(f(cx - 26)) 100a26 26 0 1 0 52 0a26 26 0 1 0 -52 0Z\"/>"
    }
    // L
    rect(x, 10, 24, 140); rect(x, 126, 80, 24); x += 80 + 6
    // o
    ring(x + 50); x += 100 + 14
    // a
    ring(x + 50); rect(x + 76, 50, 24, 100); x += 100 + 14
    // d
    ring(x + 50); rect(x + 76, 10, 24, 140); x += 100 + 12
    // v
    out += "<path d=\"M\(f(x)) 50H\(f(x + 25))L\(f(x + 48)) 119L\(f(x + 71)) 50H\(f(x + 96))L\(f(x + 61)) 150H\(f(x + 35))Z\"/>"
    x += 96 + 12
    // i (the dot echoes the core square)
    rect(x, 50, 24, 100); rect(x, 12, 24, 24, 5); x += 24 + 14
    // a
    ring(x + 50); rect(x + 76, 50, 24, 100); x += 100 + 14
    // n
    rect(x, 50, 24, 100)
    out += "<path d=\"M\(f(x)) 100A50 50 0 0 1 \(f(x + 100)) 100H\(f(x + 76))A26 26 0 0 0 \(f(x + 24)) 100Z\"/>"
    rect(x + 76, 100, 24, 50)
    x += 100
    out += "</g>"
    precondition(abs(x - wordmarkWidth) < 0.01, "wordmark width \(x)")
    return out
}

let wordmarkWidth = 786.0
let fontStack = "Inter, &apos;Segoe UI&apos;, Roboto, Helvetica, Arial, sans-serif"

/// Registers the bundled Inter faces for this process only (nothing is installed system-wide).
let interFonts: [NSFont.Weight: String] = [.regular: "Inter-Regular", .medium: "Inter-Medium",
                                          .semibold: "Inter-SemiBold", .bold: "Inter-Bold"]
let interRegistered: Bool = {
    let dir = URL(fileURLWithPath: "assets/brand/fonts/inter")
    for name in ["Inter-Regular", "Inter-Medium", "Inter-SemiBold", "Inter-Bold"] {
        let url = dir.appendingPathComponent("\(name).ttf")
        var error: Unmanaged<CFError>?
        if !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
            fatalError("cannot register \(url.path): \(String(describing: error?.takeRetainedValue()))")
        }
    }
    return true
}()

func interFont(_ weight: NSFont.Weight, size: Double) -> NSFont {
    precondition(interRegistered)
    guard let name = interFonts[weight], let font = NSFont(name: name, size: size) else {
        fatalError("Inter face for weight \(weight) is not available")
    }
    return font
}

/// Text that is live in SVG and drawn with CoreText in PNG exports.
struct TextItem {
    var text: String, x: Double, y: Double, size: Double, weight: NSFont.Weight, color: String
    var anchor: String = "start"   // start | middle
    var tracking: Double = 0       // em fraction
    var opacity: Double = 1

    var svg: String {
        let w = weight == .semibold ? 600 : (weight == .medium ? 500 : (weight == .bold ? 700 : 400))
        let ls = tracking != 0 ? " letter-spacing=\"\(f(tracking * size))\"" : ""
        let op = opacity < 1 ? " fill-opacity=\"\(f(opacity))\"" : ""
        return "<text x=\"\(f(x))\" y=\"\(f(y))\" font-family=\"\(fontStack)\" font-size=\"\(f(size))\" font-weight=\"\(w)\""
            + " fill=\"\(color)\"\(op) text-anchor=\"\(anchor)\"\(ls)>\(text)</text>"
    }
}

// MARK: - Rasterization

func nsColor(_ hex: String, _ alpha: Double = 1) -> NSColor {
    let v = Int(hex.dropFirst(), radix: 16)!
    return NSColor(srgbRed: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255,
                   blue: Double(v & 255) / 255, alpha: alpha)
}

func newBitmap(_ w: Int, _ h: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    return rep.retagging(with: .sRGB)!
}

/// Renders `svg` (and optional text drawn on top) to a PNG of `w × h` pixels.
func renderPNG(_ svg: String, w: Int, h: Int, viewWidth: Double, viewHeight: Double, texts: [TextItem] = [],
               images: [(NSImage, NSRect)] = [], to url: URL) {
    let rep = newBitmap(w, h)
    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ctx
    ctx.imageInterpolation = .high
    ctx.cgContext.clear(CGRect(x: 0, y: 0, width: w, height: h))
    let image = NSImage(data: Data(svg.utf8))!
    image.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
    let sx = Double(w) / viewWidth, sy = Double(h) / viewHeight
    for (img, r) in images {
        img.draw(in: NSRect(x: r.minX * sx, y: Double(h) - r.maxY * sy, width: r.width * sx, height: r.height * sy))
    }
    for t in texts { drawText(t, ctx.cgContext, scale: sx, height: Double(h)) }
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
}

func drawText(_ t: TextItem, _ cg: CGContext, scale: Double, height: Double) {
    let font = interFont(t.weight, size: t.size * scale)
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: nsColor(t.color, t.opacity),
                                                .kern: t.tracking * t.size * scale]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: t.text, attributes: attrs))
    let width = CTLineGetTypographicBounds(line, nil, nil, nil)
    var x = t.x * scale
    if t.anchor == "middle" { x -= width / 2 }
    cg.saveGState()
    cg.textMatrix = .identity
    cg.textPosition = CGPoint(x: x, y: height - t.y * scale)
    CTLineDraw(line, cg)
    cg.restoreGState()
}

func loadPNG(_ url: URL) -> NSImage { NSImage(contentsOf: url)! }

// MARK: - App icon background (legacy/marketing rendering)

/// macOS icon tile on a 1024 canvas: 824 × 824 at 100, continuous-corner approximation.
func iconTile(id: String) -> (defs: String, body: String) {
    let defs = """
    <linearGradient id="\(id)-bg" x1="0" y1="0" x2="1" y2="1">\
    <stop offset="0" stop-color="\(Palette.midnightTeal)"/><stop offset="0.55" stop-color="\(Palette.midnight)"/>\
    <stop offset="1" stop-color="#0B1222"/></linearGradient>
    <radialGradient id="\(id)-glow" cx="0.3" cy="0.22" r="0.75">\
    <stop offset="0" stop-color="\(Palette.teal)" stop-opacity="0.30"/><stop offset="1" stop-color="\(Palette.teal)" stop-opacity="0"/></radialGradient>
    <linearGradient id="\(id)-rim" x1="0" y1="0" x2="0" y2="1">\
    <stop offset="0" stop-color="\(Palette.mint)" stop-opacity="0.55"/><stop offset="1" stop-color="\(Palette.mint)" stop-opacity="0.10"/></linearGradient>

    """
    let tile = "M285 100H739C841 100 924 183 924 285V739C924 841 841 924 739 924H285C183 924 100 841 100 739V285C100 183 183 100 285 100Z"
    let body = "<path d=\"\(tile)\" fill=\"url(#\(id)-bg)\"/><path d=\"\(tile)\" fill=\"url(#\(id)-glow)\"/>"
        + "<path d=\"\(tile)\" fill=\"none\" stroke=\"url(#\(id)-rim)\" stroke-width=\"3\"/>"
    return (defs, body)
}

func appIconSVG(symbol: Symbol = .full, id: String = "ai") -> String {
    let tile = iconTile(id: id)
    let sym = symbolParts(symbol, .fullColor, id: id + "s")
    // Symbol centered on the tile.
    let scale = 1.46
    let body = tile.body + "<g transform=\"translate(\(f(512 - 256 * scale)) \(f(512 - 256 * scale))) scale(\(f(scale)))\">\(sym.body)</g>"
    return svgDoc(width: 1024, height: 1024, defs: tile.defs + sym.defs, body: body, title: "Loadvian app icon")
}

// MARK: - Build everything

var produced: [String] = []
func record(_ url: URL) { produced.append(url.path.replacingOccurrences(of: root.path + "/", with: "")) }

// Master symbol
let master = dir("master"), masterPNG = dir("master/png")
let symbolVariants: [(String, SymbolStyle)] = [
    ("loadvian-symbol", .fullColor), ("loadvian-symbol-on-light", .fullColorOnLight), ("loadvian-symbol-flat", .flat), ("loadvian-symbol-mono", .mono(Palette.midnight)),
    ("loadvian-symbol-white", .mono("#FFFFFF")), ("loadvian-symbol-black", .mono("#000000")),
]
for (name, style) in symbolVariants {
    let p = symbolParts(.full, style, id: "s")
    let svg = svgDoc(width: 512, height: 512, defs: p.defs, body: p.body, title: "Loadvian symbol")
    let u = master.appendingPathComponent(name + ".svg"); write(svg, u); record(u)
    for px in [1024, 512, 256] {
        let pu = masterPNG.appendingPathComponent("\(name)-\(px).png")
        renderPNG(svg, w: px, h: px, viewWidth: 512, viewHeight: 512, to: pu); record(pu)
    }
}
// Compact geometry (small sizes)
for (name, style) in [("loadvian-symbol-compact", SymbolStyle.fullColor), ("loadvian-symbol-compact-mono", .mono(Palette.midnight))] {
    let p = symbolParts(.compact, style, id: "c")
    let u = master.appendingPathComponent(name + ".svg")
    write(svgDoc(width: 512, height: 512, defs: p.defs, body: p.body, title: "Loadvian symbol (compact)"), u); record(u)
}

// Wordmark and lockups
let wm = dir("wordmark"), wmPNG = dir("wordmark/png")
struct Lockup { var name: String; var w: Double; var h: Double; var bg: String?; var body: (String, String) -> (String, String); var texts: [TextItem] }

func lockups(dark: Bool) -> [Lockup] {
    let ink = dark ? Palette.pearl : Palette.midnight
    let sub = dark ? Palette.slate : "#475569"
    let bg = dark ? Palette.midnight : Palette.pearl
    let sym = { (id: String) in symbolParts(.full, dark ? .fullColor : .fullColorOnLight, id: id) }
    var list: [Lockup] = []
    // Wordmark only: 800 × 160 box with 40 padding.
    list.append(Lockup(name: "loadvian-wordmark", w: 880, h: 240, bg: nil, body: { _, _ in
        ("", "<g transform=\"translate(41 40)\">\(wordmarkBody(color: ink))</g>") }, texts: []))
    // Horizontal: symbol box 300 at left, wordmark scaled 0.9.
    list.append(Lockup(name: "loadvian-lockup-horizontal", w: 1160, h: 340, bg: nil, body: { id, _ in
        let s = sym(id)
        return (s.defs, "<g transform=\"translate(20 20) scale(0.5859)\">\(s.body)</g>"
            + "<g transform=\"translate(338 107) scale(0.98)\">\(wordmarkBody(color: ink))</g>")
    }, texts: []))
    // Vertical: symbol on top, wordmark below.
    list.append(Lockup(name: "loadvian-lockup-vertical", w: 880, h: 760, bg: nil, body: { id, _ in
        let s = sym(id)
        return (s.defs, "<g transform=\"translate(200 20) scale(0.9375)\">\(s.body)</g>"
            + "<g transform=\"translate(41 545)\">\(wordmarkBody(color: ink))</g>")
    }, texts: []))
    // Horizontal with tagline.
    list.append(Lockup(name: "loadvian-lockup-tagline", w: 1160, h: 400, bg: nil, body: { id, _ in
        let s = sym(id)
        return (s.defs, "<g transform=\"translate(20 30) scale(0.5859)\">\(s.body)</g>"
            + "<g transform=\"translate(338 92) scale(0.98)\">\(wordmarkBody(color: ink))</g>")
    }, texts: [TextItem(text: "Build smarter. Run lighter.", x: 342, y: 330, size: 46, weight: .medium, color: sub, tracking: 0.02)]))
    // Attribution.
    list.append(Lockup(name: "loadvian-lockup-onemsoft-labs", w: 1160, h: 400, bg: nil, body: { id, _ in
        let s = sym(id)
        return (s.defs, "<g transform=\"translate(20 30) scale(0.5859)\">\(s.body)</g>"
            + "<g transform=\"translate(338 92) scale(0.98)\">\(wordmarkBody(color: ink))</g>")
    }, texts: [TextItem(text: "by Onemsoft Labs", x: 342, y: 330, size: 44, weight: .regular, color: sub, tracking: 0.04)]))
    _ = bg
    return list
}

for dark in [true, false] {
    let suffix = dark ? "dark" : "light"
    let bg = dark ? Palette.midnight : Palette.pearl
    for l in lockups(dark: dark) {
        let (defs, body) = l.body("l", suffix)
        let textSVG = l.texts.map(\.svg).joined()
        // Transparent SVG (for the named background); preview PNG on the matching background.
        let svg = svgDoc(width: l.w, height: l.h, defs: defs, body: body + textSVG, title: "Loadvian")
        let u = wm.appendingPathComponent("\(l.name)-\(suffix).svg"); write(svg, u); record(u)
        let pngSVG = svgDoc(width: l.w, height: l.h, defs: defs, body: body, title: "Loadvian")
        let pu = wmPNG.appendingPathComponent("\(l.name)-\(suffix).png")
        renderPNG(pngSVG, w: Int(l.w * 2), h: Int(l.h * 2), viewWidth: l.w, viewHeight: l.h, texts: l.texts, to: pu); record(pu)
        let bgSVG = svgDoc(width: l.w, height: l.h, defs: defs, body: "<rect width=\"\(f(l.w))\" height=\"\(f(l.h))\" fill=\"\(bg)\"/>" + body, title: "Loadvian")
        let bu = wmPNG.appendingPathComponent("\(l.name)-\(suffix)-on-background.png")
        renderPNG(bgSVG, w: Int(l.w * 2), h: Int(l.h * 2), viewWidth: l.w, viewHeight: l.h, texts: l.texts, to: bu); record(bu)
    }
}

// App icon: master rendering (legacy .icns, marketing) and Icon Composer layers.
let ai = dir("app-icon")
let iconSVG = appIconSVG()
let iconSVGURL = ai.appendingPathComponent("loadvian-app-icon.svg"); write(iconSVG, iconSVGURL); record(iconSVGURL)
let icon1024 = ai.appendingPathComponent("loadvian-app-icon-legacy-1024.png")
renderPNG(iconSVG, w: 1024, h: 1024, viewWidth: 1024, viewHeight: 1024, to: icon1024); record(icon1024)

// Icon Composer document (layered macOS 26+ icon): full-canvas SVG layers, system-drawn shape.
let iconDoc = ai.appendingPathComponent("AppIcon.icon")
let iconAssets = iconDoc.appendingPathComponent("Assets")
try? FileManager.default.removeItem(at: iconDoc)
try! FileManager.default.createDirectory(at: iconAssets, withIntermediateDirectories: true)
do {
    let s = Symbol.full
    let scale = 1.52
    let place = "translate(\(f(512 - 256 * scale)) \(f(512 - 256 * scale))) scale(\(f(scale))) translate(\(f(s.offset.0)) \(f(s.offset.1)))"
    let full = symbolParts(s, .fullColor, id: "ic")
    _ = full
    func layer(_ name: String, _ defs: String, _ body: String) {
        let svg = svgDoc(width: 1024, height: 1024, defs: defs, body: "<g transform=\"\(place)\">\(body)</g>", title: name)
        write(svg, iconAssets.appendingPathComponent(name + ".svg"))
    }
    let g = { (id: String, a: String, b: String) in
        "<linearGradient id=\"\(id)\" x1=\"0\" y1=\"0\" x2=\"1\" y2=\"1\"><stop offset=\"0\" stop-color=\"\(a)\"/><stop offset=\"1\" stop-color=\"\(b)\"/></linearGradient>"
    }
    layer("back-far", g("g", Palette.tealShadow, Palette.tealNight), "<path d=\"\(s.back[1].d)\" fill=\"url(#g)\"/>")
    layer("back-near", g("g", Palette.teal, Palette.tealDeep), "<path d=\"\(s.back[0].d)\" fill=\"url(#g)\"/>")
    layer("front", "<linearGradient id=\"g\" x1=\"0\" y1=\"0\" x2=\"1\" y2=\"1\"><stop offset=\"0\" stop-color=\"\(Palette.mintLight)\"/><stop offset=\"0.45\" stop-color=\"\(Palette.mint)\"/><stop offset=\"1\" stop-color=\"\(Palette.teal)\"/></linearGradient>",
          "<path d=\"\(s.front.d)\" fill=\"url(#g)\"/>")
    layer("core", g("g", "#FFFFFF", Palette.pearlTint), "<path d=\"\(s.core.d)\" fill=\"url(#g)\"/>")
    let json = """
    {
      "fill" : {
        "linear-gradient" : [
          "srgb:0.05490,0.16471,0.21176,1.00000",
          "srgb:0.05882,0.09020,0.16471,1.00000"
        ]
      },
      "groups" : [
        {
          "layers" : [ { "glass" : false, "image-name" : "core.svg", "name" : "core" } ],
          "name" : "Core",
          "shadow" : { "kind" : "neutral", "opacity" : 0.35 },
          "translucency" : { "enabled" : false, "value" : 0.5 }
        },
        {
          "layers" : [ { "glass" : false, "image-name" : "front.svg", "name" : "front" } ],
          "name" : "Front",
          "shadow" : { "kind" : "neutral", "opacity" : 0.45 },
          "translucency" : { "enabled" : false, "value" : 0.5 }
        },
        {
          "layers" : [
            { "glass" : false, "image-name" : "back-near.svg", "name" : "back-near" },
            { "glass" : false, "image-name" : "back-far.svg", "name" : "back-far" }
          ],
          "name" : "Back",
          "shadow" : { "kind" : "neutral", "opacity" : 0.3 },
          "translucency" : { "enabled" : false, "value" : 0.5 }
        }
      ],
      "supported-platforms" : { "squares" : "shared" }
    }

    """
    write(json, iconDoc.appendingPathComponent("icon.json"))
    record(iconDoc)
}

// System renderings of the Icon Composer document (how macOS draws it). Xcode's ictool.
let ictool: URL = {
    let p = Process(); let pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select"); p.arguments = ["-p"]; p.standardOutput = pipe
    try! p.run(); p.waitUntilExit()
    let dev = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    return URL(fileURLWithPath: dev).deletingLastPathComponent()
        .appendingPathComponent("Applications/Icon Composer.app/Contents/Executables/ictool")
}()
let renditions = dir("app-icon/renditions")
func exportIcon(_ rendition: String, points: Int, scale: Int, to url: URL) {
    let p = Process()
    p.executableURL = ictool
    p.arguments = [iconDoc.path, "--export-image", "--output-file", url.path, "--platform", "macOS",
                   "--rendition", rendition, "--width", "\(points)", "--height", "\(points)", "--scale", "\(scale)"]
    p.standardOutput = FileHandle.nullDevice
    try! p.run(); p.waitUntilExit()
    precondition(p.terminationStatus == 0, "ictool failed for \(rendition)")
    record(url)
}
let macIcon1024 = ai.appendingPathComponent("loadvian-app-icon-macos-1024.png")
exportIcon("Default", points: 1024, scale: 1, to: macIcon1024)
for r in ["Dark", "ClearLight", "ClearDark", "TintedLight", "TintedDark"] {
    exportIcon(r, points: 256, scale: 2, to: renditions.appendingPathComponent("loadvian-app-icon-\(r.lowercased())-512.png"))
}
for px in [16, 32, 64, 128] {
    exportIcon("Default", points: px, scale: 1, to: renditions.appendingPathComponent("loadvian-app-icon-default-\(px).png"))
}

// Menu bar template: compact mono geometry, black on transparent (macOS tints template images).
let mb = dir("menu-bar")
do {
    let p = symbolParts(.compact, .mono("#000000"), id: "mb")
    // Tight square viewBox around the compact glyph so the template fills its menu bar slot.
    let svg = svgDoc(width: 512, height: 512, defs: p.defs, body: p.body, title: "Loadvian menu bar template")
        .replacingOccurrences(of: "width=\"512\" height=\"512\" viewBox=\"0 0 512 512\"",
                              with: "width=\"320\" height=\"320\" viewBox=\"96 93 320 320\"")
    let u = mb.appendingPathComponent("loadvian-menubar-template.svg"); write(svg, u); record(u)
    write(svg, appResources.appendingPathComponent("LoadvianMenuBarTemplate.svg"))
    for (px, suffix) in [(18, ""), (36, "@2x"), (54, "@3x")] {
        let pu = mb.appendingPathComponent("loadvian-menubar-template-18pt\(suffix).png")
        renderPNG(svg, w: px, h: px, viewWidth: 512, viewHeight: 512, to: pu); record(pu)
    }
}
// Runtime full-color symbol for About / menu panel.
do {
    let p = symbolParts(.full, .fullColor, id: "rt")
    write(svgDoc(width: 512, height: 512, defs: p.defs, body: p.body, title: "Loadvian"),
          appResources.appendingPathComponent("LoadvianSymbol.svg"))
    let l = symbolParts(.full, .fullColorOnLight, id: "rl")
    write(svgDoc(width: 512, height: 512, defs: l.defs, body: l.body, title: "Loadvian"),
          appResources.appendingPathComponent("LoadvianSymbolOnLight.svg"))
}

// Favicon: compact symbol on the dark tile.
let fav = dir("favicon")
do {
    let p = symbolParts(.compact, .fullColor, id: "fv")
    let body = "<rect x=\"16\" y=\"16\" width=\"480\" height=\"480\" rx=\"112\" fill=\"\(Palette.midnight)\"/>"
        + "<g transform=\"translate(66 66) scale(0.742)\">\(p.body)</g>"
    let svg = svgDoc(width: 512, height: 512, defs: p.defs, body: body, title: "Loadvian")
    let u = fav.appendingPathComponent("favicon.svg"); write(svg, u); record(u)
    for px in [16, 32, 48, 64, 180, 192, 512] {
        let name = px == 180 ? "apple-touch-icon-180.png" : "favicon-\(px).png"
        let pu = fav.appendingPathComponent(name)
        renderPNG(svg, w: px, h: px, viewWidth: 512, viewHeight: 512, to: pu); record(pu)
    }
}

// Social and marketing artwork.
let social = dir("social")
func marketingBackground(_ w: Double, _ h: Double, id: String) -> (String, String) {
    let defs = """
    <linearGradient id="\(id)-bg" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#0C1A2C"/><stop offset="1" stop-color="\(Palette.midnight)"/></linearGradient>
    <radialGradient id="\(id)-glow" cx="0.18" cy="0.35" r="0.6"><stop offset="0" stop-color="\(Palette.teal)" stop-opacity="0.22"/><stop offset="1" stop-color="\(Palette.teal)" stop-opacity="0"/></radialGradient>
    <linearGradient id="\(id)-wave" x1="0" y1="0" x2="1" y2="0"><stop offset="0" stop-color="\(Palette.teal)" stop-opacity="0"/><stop offset="0.6" stop-color="\(Palette.teal)" stop-opacity="0.18"/><stop offset="1" stop-color="\(Palette.mint)" stop-opacity="0.32"/></linearGradient>

    """
    let wave = "M0 \(f(h * 0.80))C\(f(w * 0.35)) \(f(h * 0.62)) \(f(w * 0.62)) \(f(h * 1.02)) \(f(w)) \(f(h * 0.58))V\(f(h))H0Z"
    let body = "<rect width=\"\(f(w))\" height=\"\(f(h))\" fill=\"url(#\(id)-bg)\"/><rect width=\"\(f(w))\" height=\"\(f(h))\" fill=\"url(#\(id)-glow)\"/>"
        + "<path d=\"\(wave)\" fill=\"url(#\(id)-wave)\"/>"
    return (defs, body)
}

let iconImage = loadPNG(macIcon1024)
func banner(_ w: Double, _ h: Double, name: String) {
    let (defs, body) = marketingBackground(w, h, id: "m")
    let iconSize = h * 0.56
    let iconRect = NSRect(x: w * 0.07, y: (h - iconSize) / 2 - h * 0.02, width: iconSize, height: iconSize)
    let textX = iconRect.maxX + w * 0.04
    let wmScale = (w - textX - w * 0.06) / wordmarkWidth * 0.82
    let wmY = h * 0.24
    let svgBody = body + "<g transform=\"translate(\(f(textX)) \(f(wmY))) scale(\(f(wmScale)))\">\(wordmarkBody(color: Palette.pearl))</g>"
    let texts = [
        TextItem(text: "Build smarter. Run lighter.", x: textX + 4, y: wmY + 160 * wmScale + h * 0.115, size: h * 0.058, weight: .medium, color: Palette.mint, tracking: 0.02),
        TextItem(text: "The resource manager for AI-powered development.", x: textX + 4, y: wmY + 160 * wmScale + h * 0.20, size: h * 0.036, weight: .regular, color: Palette.slate),
        TextItem(text: "Native macOS  ·  Local-first  ·  Open source", x: textX + 4, y: wmY + 160 * wmScale + h * 0.33, size: h * 0.032, weight: .medium, color: Palette.slate, tracking: 0.04, opacity: 0.85),
    ]
    let svg = svgDoc(width: w, height: h, defs: defs, body: svgBody, title: "Loadvian")
    let pu = social.appendingPathComponent(name)
    renderPNG(svg, w: Int(w), h: Int(h), viewWidth: w, viewHeight: h, texts: texts, images: [(iconImage, iconRect)], to: pu)
    record(pu)
}
banner(1280, 640, name: "github-social-preview-1280x640.png")
banner(1200, 630, name: "open-graph-1200x630.png")
banner(1920, 1080, name: "launch-artwork-1920x1080.png")
do {
    // Square avatar: symbol on a dark circle-safe square.
    let (defs, body) = marketingBackground(1024, 1024, id: "av")
    let p = symbolParts(.full, .fullColor, id: "avs")
    let svg = svgDoc(width: 1024, height: 1024, defs: defs + p.defs,
                     body: body + "<g transform=\"translate(192 192) scale(1.25)\">\(p.body)</g>", title: "Loadvian")
    let pu = social.appendingPathComponent("social-avatar-1024.png")
    renderPNG(svg, w: 1024, h: 1024, viewWidth: 1024, viewHeight: 1024, to: pu); record(pu)
}

// Widget identity reference (not WidgetKit; visual reference only, sample values labelled).
let widget = dir("widget")
do {
    let w = 1000.0, h = 460.0
    let p = symbolParts(.compact, .fullColor, id: "wg")
    var body = "<rect width=\"\(f(w))\" height=\"\(f(h))\" fill=\"#E2E8F0\"/>"
    // Small (dark) and medium (light) widget frames.
    body += "<rect x=\"40\" y=\"60\" width=\"340\" height=\"340\" rx=\"44\" fill=\"\(Palette.midnight)\"/>"
    body += "<g transform=\"translate(68 88) scale(0.11)\">\(p.body)</g>"
    for (i, v) in [0.30, 0.42, 0.38, 0.55, 0.48, 0.62, 0.58].enumerated() {
        let bh = 150 * v
        body += "<rect x=\"\(f(72 + Double(i) * 40))\" y=\"\(f(360 - bh))\" width=\"26\" height=\"\(f(bh))\" rx=\"6\" fill=\"\(i == 6 ? Palette.mint : Palette.teal)\" fill-opacity=\"\(i == 6 ? 1 : 0.55)\"/>"
    }
    body += "<rect x=\"420\" y=\"60\" width=\"540\" height=\"340\" rx=\"44\" fill=\"#FFFFFF\"/>"
    body += "<g transform=\"translate(448 88) scale(0.11)\">\(p.body)</g>"
    body += "<rect x=\"452\" y=\"312\" width=\"476\" height=\"14\" rx=\"7\" fill=\"#E2E8F0\"/><rect x=\"452\" y=\"312\" width=\"290\" height=\"14\" rx=\"7\" fill=\"\(Palette.teal)\"/>"
    let texts = [
        TextItem(text: "Loadvian", x: 140, y: 122, size: 26, weight: .semibold, color: Palette.pearl),
        TextItem(text: "CPU", x: 72, y: 186, size: 22, weight: .medium, color: Palette.slate),
        TextItem(text: "Loadvian", x: 520, y: 122, size: 26, weight: .semibold, color: Palette.midnight),
        TextItem(text: "Memory pressure", x: 452, y: 196, size: 24, weight: .medium, color: "#475569"),
        TextItem(text: "Normal", x: 452, y: 262, size: 48, weight: .semibold, color: Palette.midnight),
        TextItem(text: "Sample data · visual reference only (WidgetKit not implemented)", x: 500, y: 440, size: 18, weight: .regular, color: "#475569", anchor: "middle"),
    ]
    let svg = svgDoc(width: w, height: h, defs: p.defs, body: body, title: "Loadvian widget identity")
    let pu = widget.appendingPathComponent("widget-identity-reference.png")
    renderPNG(svg, w: Int(w * 2), h: Int(h * 2), viewWidth: w, viewHeight: h, texts: texts, to: pu); record(pu)
}

let manifest = produced.sorted().joined(separator: "\n") + "\n"
write(manifest, brand.appendingPathComponent("MANIFEST.txt"))
print("Generated \(produced.count) assets")
