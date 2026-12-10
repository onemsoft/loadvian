// Composes the visual QA comparison sheet from generated brand assets (M5-A, D-118).
// Usage (repository root, after generate-brand-assets.swift): swift scripts/brand/compose-qa-sheet.swift
// Output: assets/brand/qa/loadvian-identity-comparison-sheet.png (2400 × 3000 px).
import AppKit
import CoreText

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
func asset(_ p: String) -> NSImage { NSImage(contentsOf: root.appendingPathComponent("assets/brand/" + p))! }
func hex(_ h: String) -> NSColor {
    let v = Int(h.dropFirst(), radix: 16)!
    return NSColor(srgbRed: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255, alpha: 1)
}

let W = 2400.0, H = 3000.0
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W), pixelsHigh: Int(H), bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!.retagging(with: .sRGB)!
NSGraphicsContext.saveGraphicsState()
let ctx = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = ctx
ctx.imageInterpolation = .high

// Top-left based helpers.
func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> NSRect { NSRect(x: x, y: H - y - h, width: w, height: h) }
func fill(_ c: NSColor, _ r: NSRect, radius: Double = 0) { c.setFill(); NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill() }
// Labels use the bundled Inter (OFL-1.1, assets/brand/fonts/inter), registered for this process only.
for name in ["Inter-Regular", "Inter-Medium", "Inter-SemiBold", "Inter-Bold"] {
    let url = root.appendingPathComponent("assets/brand/fonts/inter/\(name).ttf") as CFURL
    precondition(CTFontManagerRegisterFontsForURL(url, .process, nil), "cannot register \(name)")
}
func inter(_ size: Double, _ weight: NSFont.Weight) -> NSFont {
    let name = weight == .bold ? "Inter-Bold" : weight == .semibold ? "Inter-SemiBold" : weight == .medium ? "Inter-Medium" : "Inter-Regular"
    return NSFont(name: name, size: size)!
}
func text(_ s: String, _ x: Double, _ y: Double, size: Double, weight: NSFont.Weight = .regular, color: NSColor) {
    let a: [NSAttributedString.Key: Any] = [.font: inter(size, weight), .foregroundColor: color]
    NSAttributedString(string: s, attributes: a).draw(at: NSPoint(x: x, y: H - y - size * 1.2))
}
func draw(_ img: NSImage, _ x: Double, _ y: Double, _ w: Double, _ h: Double? = nil) {
    let px = img.representations.first.map { (Double($0.pixelsWide), Double($0.pixelsHigh)) } ?? (Double(img.size.width), Double(img.size.height))
    let hh = h ?? w * px.1 / px.0
    img.draw(in: rect(x, y, w, hh))
}

let pearl = hex("#F8FAFC"), midnight = hex("#0F172A"), slate = hex("#94A3B8"), ink = hex("#334155")
fill(pearl, NSRect(x: 0, y: 0, width: W, height: H))
text("Loadvian — Visual identity comparison sheet (M5-A)", 80, 60, size: 44, weight: .semibold, color: midnight)
text("Generated deterministically from scripts/brand/generate-brand-assets.swift · pending Product Owner review", 80, 124, size: 24, color: ink)

func label(_ s: String, _ x: Double, _ y: Double) { text(s, x, y, size: 22, weight: .medium, color: ink) }

// Row 1: master symbol variants.
label("Master symbol: full color (dark bg) · full color (light bg) · flat · monochrome · white · black", 80, 200)
let variants = ["loadvian-symbol", "loadvian-symbol-on-light", "loadvian-symbol-flat", "loadvian-symbol-mono", "loadvian-symbol-white", "loadvian-symbol-black"]
for (i, v) in variants.enumerated() {
    let x = 80 + Double(i) * 375
    fill(v.hasSuffix("white") || v == "loadvian-symbol" ? midnight : NSColor.white, rect(x, 250, 340, 340), radius: 28)
    draw(asset("master/png/\(v)-512.png"), x + 15, 265, 310, 310)
}

// Row 2: app icon (system rendering) light/dark/tinted + small sizes.
label("App icon (Icon Composer document rendered by Xcode ictool): default · dark · clear dark · tinted light · 128/64/32/16 px", 80, 710)
let icons = ["app-icon/loadvian-app-icon-macos-1024.png", "app-icon/renditions/loadvian-app-icon-dark-512.png",
             "app-icon/renditions/loadvian-app-icon-cleardark-512.png", "app-icon/renditions/loadvian-app-icon-tintedlight-512.png"]
fill(hex("#E2E8F0"), rect(80, 760, 2240, 420), radius: 28)
for (i, p) in icons.enumerated() { draw(asset(p), 110 + Double(i) * 400, 790, 360, 360) }
var sx = 1720.0
for px in [128, 64, 32, 16] {
    draw(asset("app-icon/renditions/loadvian-app-icon-default-\(px).png"), sx, 970 - Double(px) / 2, Double(px), Double(px))
    sx += Double(px) + 40
}

// Row 3: menu bar template on light and dark bars at real size (18 pt @2x) and enlarged.
label("Menu bar template (compact geometry): real size @2x on light/dark bars, and enlarged", 80, 1230)
let mb = asset("menu-bar/loadvian-menubar-template-18pt@2x.png")
func tinted(_ img: NSImage, _ c: NSColor) -> NSImage {
    let out = NSImage(size: img.size)
    out.lockFocus()
    img.draw(in: NSRect(origin: .zero, size: img.size))
    c.set(); NSRect(origin: .zero, size: img.size).fill(using: .sourceAtop)
    out.unlockFocus()
    return out
}
for (i, (bg, fg)) in [(hex("#ECECEC"), NSColor.black), (hex("#1E1E1E"), NSColor.white)].enumerated() {
    let y = 1280 + Double(i) * 70
    fill(bg, rect(80, y, 900, 56))
    draw(tinted(mb, fg), 120, y + 10, 36, 36)
    text("19:45", 860, y + 10, size: 26, weight: .medium, color: fg)
}
draw(asset("menu-bar/loadvian-menubar-template-18pt@3x.png"), 1060, 1280, 126, 126)
text("Shown only in the Normal state; Warning, Critical and Unavailable keep their state symbols.", 1240, 1320, size: 22, color: ink)

// Row 4: wordmark lockups light / dark.
label("Wordmark and lockups: horizontal · tagline · Onemsoft Labs attribution · vertical (light and dark)", 80, 1480)
draw(asset("wordmark/png/loadvian-lockup-horizontal-light-on-background.png"), 80, 1530, 760)
draw(asset("wordmark/png/loadvian-lockup-tagline-dark-on-background.png"), 880, 1530, 760)
draw(asset("wordmark/png/loadvian-lockup-onemsoft-labs-light-on-background.png"), 80, 1820, 760)
draw(asset("wordmark/png/loadvian-wordmark-dark-on-background.png"), 880, 1820, 760)
draw(asset("wordmark/png/loadvian-lockup-vertical-dark-on-background.png"), 1700, 1530, 620)

// Row 5: palette.
label("Canonical palette (brand only; status colors stay semantic system colors)", 80, 2130)
for (i, (n, h)) in [("Midnight", "#0F172A"), ("Teal", "#14B8A6"), ("Mint", "#5EEAD4"), ("Pearl", "#F8FAFC"), ("Slate", "#94A3B8")].enumerated() {
    let x = 80 + Double(i) * 300
    fill(hex(h), rect(x, 2180, 260, 150), radius: 20)
    hex("#CBD5E1").setStroke(); NSBezierPath(roundedRect: rect(x, 2180, 260, 150), xRadius: 20, yRadius: 20).stroke()
    text("\(n)  \(h)", x, 2345, size: 22, weight: .medium, color: midnight)
}
// Favicon samples.
label("Favicon 16 / 32 / 48 / 64 px", 1640, 2130)
var fx = 1640.0
for px in [16, 32, 48, 64] {
    draw(asset("favicon/favicon-\(px).png"), fx, 2260 - Double(px) / 2, Double(px), Double(px))
    fx += Double(px) + 50
}

// Row 6: social preview.
label("GitHub social preview 1280×640 · social avatar 1024", 80, 2430)
draw(asset("social/github-social-preview-1280x640.png"), 80, 2480, 960)
draw(asset("social/social-avatar-1024.png"), 1080, 2480, 480, 480)
draw(asset("social/open-graph-1200x630.png"), 1600, 2480, 720)

NSGraphicsContext.restoreGraphicsState()
let out = root.appendingPathComponent("assets/brand/qa/loadvian-identity-comparison-sheet.png")
try! FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
try! rep.representation(using: .png, properties: [:])!.write(to: out)
print("Wrote \(out.path)")
