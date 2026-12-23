import AppKit
import SRMAppCore
import SRMCore
import SwiftUI

/// Design tokens of "Strata" (M13, D-274). Loadvian measures layers under a ceiling: memory below the limit, storage by category,
/// work above the queue. The tokens give those layers one surface system, one type scale and one validated series palette.
/// Every color adapts to Light, Dark and Increased Contrast; status always stays on the system's semantic colors.
enum DS {
    enum Space {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    enum Radius {
        static let hero: CGFloat = 20
        static let card: CGFloat = 14
        static let control: CGFloat = 8
        static let mark: CGFloat = 4
    }

    enum Font {
        /// Page titles and the hero use SF Pro Expanded, the one distinctive voice of the interface.
        static let pageTitle = SwiftUI.Font.system(size: 26, weight: .bold).width(.expanded)
        static let hero = SwiftUI.Font.system(size: 24, weight: .bold).width(.expanded)
        static let sectionHeadline = SwiftUI.Font.system(size: 17, weight: .semibold)
        static let sectionTitle = SwiftUI.Font.system(size: 14, weight: .semibold)
        static let metric = SwiftUI.Font.system(size: 24, weight: .semibold).width(.expanded).monospacedDigit()
        static let metricSmall = SwiftUI.Font.system(size: 17, weight: .semibold).monospacedDigit()
        static let label = SwiftUI.Font.system(size: 11, weight: .medium)
        static let body = SwiftUI.Font.system(size: 13)
        static let bodyStrong = SwiftUI.Font.system(size: 13, weight: .semibold)
        static let caption = SwiftUI.Font.system(size: 11.5)
        static let mono = SwiftUI.Font.system(size: 11.5, design: .monospaced)
    }

    enum Palette {
        /// Window ground: pearl in Light, deep midnight in Dark.
        static let canvas = dynamic("canvas", 0xF3F6F9, 0x0C1220)
        /// Cards. One step above the canvas.
        static let surface = dynamic("surface", 0xFFFFFF, 0x141C2C)
        /// Tracks, wells and hovered rows.
        static let surfaceSunken = dynamic("sunken", 0xE9EEF3, 0x1E283B)
        static let stroke = dynamic("stroke", 0x0F172A, 0xFFFFFF, alpha: 0.09, contrastAlpha: 0.45)
        static let accent = Brand.accent
        // Status
        static let normal = Color(nsColor: .systemGreen)
        static let warning = Color(nsColor: .systemOrange)
        static let critical = Color(nsColor: .systemRed)
        static let info = Color(nsColor: .systemBlue)
        static let unknown = Color(nsColor: .systemGray)
        static let demo = Color(nsColor: .systemPurple)
        // Data series, in their fixed order. Validated for lightness, chroma, contrast and color-vision separation of neighbours
        // on both card surfaces (docs/design-system.md). A series keeps its color wherever it appears.
        static let series1 = dynamic("series1", 0x0D9488, 0x17A398)
        static let series2 = dynamic("series2", 0xC77D0A, 0xC98A1B)
        static let series3 = dynamic("series3", 0x4F6BED, 0x5B7CF0)
        static let series4 = dynamic("series4", 0xD1497A, 0xDB5A8C)
        static let series5 = dynamic("series5", 0x5B7F2B, 0x6E9636)
        static let series6 = dynamic("series6", 0x9A55C9, 0xA56BDB)
        static let series: [Color] = [series1, series2, series3, series4, series5, series6]
        /// Reclaimable or remaining: a neutral, never a seventh hue.
        static let seriesRest = dynamic("rest", 0xA9B6C6, 0x46556E)
        // Memory layers from the ground up.
        static let seriesWired = series3
        static let seriesApp = series1
        static let seriesCompressed = series6
        static let seriesCached = seriesRest
        static let seriesUser = series1
        static let seriesSystem = series3
        static let seriesSwapIn = series3
        static let seriesSwapOut = series4

        static func dynamic(_ name: String, _ light: Int, _ dark: Int, alpha: CGFloat = 1, contrastAlpha: CGFloat? = nil) -> Color {
            func c(_ hex: Int, _ a: CGFloat) -> NSColor {
                NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
            }
            return Color(nsColor: NSColor(name: "Loadvian." + name) { appearance in
                let match = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
                let isDark = match == .darkAqua || match == .accessibilityHighContrastDarkAqua
                let strong = match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua
                return c(isDark ? dark : light, strong ? contrastAlpha ?? alpha : alpha)
            })
        }
    }

    enum Motion {
        /// Value changes and hover. Off with Reduce Motion (`motion(_:value:)`); nothing animates while idle.
        static let quick = Animation.snappy(duration: 0.22)
        static let settle = Animation.smooth(duration: 0.45)
    }

    /// Loadvian brand tokens (Midnight Teal, D-116/D-118): the symbol, the hero panel and the interactive tint.
    /// Never used for status, which stays on the semantic system colors above.
    enum Brand {
        static let midnight = Color(red: 0x0F / 255, green: 0x17 / 255, blue: 0x2A / 255)
        static let teal = Color(red: 0x14 / 255, green: 0xB8 / 255, blue: 0xA6 / 255)
        static let mint = Color(red: 0x5E / 255, green: 0xEA / 255, blue: 0xD4 / 255)
        static let pearl = Color(red: 0xF8 / 255, green: 0xFA / 255, blue: 0xFC / 255)
        static let slate = Color(red: 0x94 / 255, green: 0xA3 / 255, blue: 0xB8 / 255)
        /// Interactive tint (selection, toggles, links, prominent buttons): teal-600 in Light, teal-400 in Dark.
        static let accent = Palette.dynamic("accent", 0x0D9488, 0x2DD4BF)
    }
}

/// Applies an animation only when the user has not asked for reduced motion.
private struct MotionModifier<V: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduce
    let animation: Animation
    let value: V
    func body(content: Content) -> some View { content.animation(reduce ? nil : animation, value: value) }
}

extension View {
    func motion<V: Equatable>(_ animation: Animation = DS.Motion.quick, value: V) -> some View {
        modifier(MotionModifier(animation: animation, value: value))
    }

    /// Digits roll to their new value.
    func rollingNumber<V: Equatable>(_ value: V) -> some View { contentTransition(.numericText()).motion(DS.Motion.settle, value: value) }
}

/// Brand images bundled with the app (generated by scripts/brand/generate-brand-assets.swift).
@MainActor
enum BrandImage {
    /// Full-color Layered Core symbol (About page, menu bar panel header).
    static let symbol: NSImage? = load("LoadvianSymbol")
    /// Variant with a Midnight core square for light backgrounds (the pearl core would vanish there).
    static let symbolOnLight: NSImage? = load("LoadvianSymbolOnLight")

    /// Status item glyph per level (M5-B): the brand template plus a knocked-out state badge at the
    /// bottom right. Normal = glyph only; Warning = triangle; Critical = filled circle with "!";
    /// Unavailable = dimmed glyph with a hollow ring. Built once per level; template-tinted by AppKit.
    static func menuBarGlyph(_ level: MenuBarLevel) -> NSImage? {
        if let cached = menuBarGlyphs[level] { return cached }
        guard let base = load("LoadvianMenuBarTemplate") else { return nil }
        let image = NSImage(size: NSSize(width: level == .normal ? 16 : 18, height: 16), flipped: false) { _ in
            drawMenuBarGlyph(base: base, level: level)
            return true
        }
        image.isTemplate = true
        menuBarGlyphs[level] = image
        return image
    }

    private static var menuBarGlyphs: [MenuBarLevel: NSImage] = [:]

    private nonisolated static func drawMenuBarGlyph(base: NSImage, level: MenuBarLevel) {
        guard let g = NSGraphicsContext.current?.cgContext else { return }
        base.draw(in: NSRect(x: 0, y: 0, width: 16, height: 16), from: .zero, operation: .sourceOver,
                  fraction: level == .unavailable ? 0.4 : 1)
        guard level != .normal else { return }
        let c = CGPoint(x: 13.5, y: 4)
        g.setBlendMode(.clear)
        g.fillEllipse(in: CGRect(x: c.x - 4.6, y: c.y - 4.6, width: 9.2, height: 9.2))
        g.setBlendMode(.normal)
        g.setFillColor(NSColor.black.cgColor)
        g.setStrokeColor(NSColor.black.cgColor)
        switch level {
        case .warning:
            g.beginPath()
            g.move(to: CGPoint(x: c.x, y: c.y + 3.9))
            g.addLine(to: CGPoint(x: c.x + 3.9, y: c.y - 3.1))
            g.addLine(to: CGPoint(x: c.x - 3.9, y: c.y - 3.1))
            g.closePath()
            g.setLineJoin(.round)
            g.setLineWidth(0.8)
            g.drawPath(using: .fillStroke)
            g.setBlendMode(.clear)
            g.fill(CGRect(x: c.x - 0.6, y: c.y - 0.6, width: 1.2, height: 2.6))
            g.fill(CGRect(x: c.x - 0.6, y: c.y - 2.3, width: 1.2, height: 1.1))
        case .critical:
            g.fillEllipse(in: CGRect(x: c.x - 3.7, y: c.y - 3.7, width: 7.4, height: 7.4))
            g.setBlendMode(.clear)
            g.fill(CGRect(x: c.x - 0.65, y: c.y - 0.4, width: 1.3, height: 2.9))
            g.fill(CGRect(x: c.x - 0.65, y: c.y - 2.5, width: 1.3, height: 1.2))
        case .unavailable:
            g.setLineWidth(1.3)
            g.strokeEllipse(in: CGRect(x: c.x - 3.1, y: c.y - 3.1, width: 6.2, height: 6.2))
        case .normal:
            break
        }
        g.setBlendMode(.normal)
    }

    private static func load(_ name: String) -> NSImage? {
        Bundle.module.url(forResource: name, withExtension: "svg").flatMap(NSImage.init(contentsOf:))
    }
}

/// The brand symbol at `size` points; falls back to an SF Symbol if the resource is missing.
struct BrandSymbol: View {
    var size: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let image = colorScheme == .dark ? BrandImage.symbol : BrandImage.symbolOnLight {
            Image(nsImage: image).resizable().interpolation(.high).frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "square.stack.3d.down.right.fill").font(.system(size: size * 0.8))
                .foregroundStyle(DS.Brand.teal).accessibilityHidden(true)
        }
    }
}

/// Semantic status used by badges, dots and tiles.
enum StatusLevel: Hashable {
    case normal, warning, critical, unknown, info, neutral, demo

    var color: Color {
        switch self {
        case .normal: DS.Palette.normal
        case .warning: DS.Palette.warning
        case .critical: DS.Palette.critical
        case .unknown, .neutral: DS.Palette.unknown
        case .info: DS.Palette.info
        case .demo: DS.Palette.demo
        }
    }

    var symbol: String {
        switch self {
        case .normal: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .critical: "xmark.octagon.fill"
        case .unknown: "questionmark.circle.fill"
        case .info: "info.circle.fill"
        case .neutral: "circle.fill"
        case .demo: "flask.fill"
        }
    }
}

// MARK: - Surfaces

struct Card<Content: View>: View {
    var padding: CGFloat = DS.Space.l
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .surface()
    }
}

extension View {
    /// The one card surface: a quiet step above the canvas with a hairline.
    func surface(_ radius: CGFloat = DS.Radius.card) -> some View {
        background(DS.Palette.surface, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(DS.Palette.stroke, lineWidth: 1))
    }

    /// The Midnight panel: dark in both appearances, one per page at most.
    func midnight(_ radius: CGFloat = DS.Radius.hero) -> some View {
        background {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.086, green: 0.137, blue: 0.231), DS.Brand.midnight],
                                     startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.white.opacity(0.10), lineWidth: 1))
        }
        .environment(\.colorScheme, .dark)
    }
}

extension View {
    /// Tables sit on the card surface instead of their own background.
    func quietTable() -> some View { scrollContentBackground(.hidden).alternatingRowBackgrounds(.disabled) }
}

struct CardHeader<Trailing: View>: View {
    let title: String
    var symbol: String?
    var help: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Text(title).font(DS.Font.sectionTitle).accessibilityAddTraits(.isHeader)
            if let help { HelpTip(title: title, text: help) }
            Spacer(minLength: DS.Space.s)
            trailing
        }
        .frame(minHeight: 20)
    }
}

extension CardHeader where Trailing == EmptyView {
    init(_ title: String, symbol: String? = nil, help: String? = nil) {
        self.init(title: title, symbol: symbol, help: help) { EmptyView() }
    }
}

/// Explanations one click away (M13): what a measurement means and where it comes from. Never used for safety, consent or
/// uncertainty of a shown value; those stay visible.
struct HelpTip: View {
    let title: String
    let text: String
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            Image(systemName: "info.circle").font(.system(size: 12)).foregroundStyle(.tertiary)
                .frame(width: 20, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L("help.tip"))
        .accessibilityLabel(L("help.tip.about", title))
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                Text(title).font(DS.Font.sectionTitle)
                Text(text).font(DS.Font.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(DS.Space.l)
            .frame(width: 320, alignment: .leading)
        }
    }
}

/// Page layout: title, one supporting line, an accessory (freshness or the page's main action) and scrolling content.
struct Page<Accessory: View, Content: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.l) {
                HStack(alignment: .bottom, spacing: DS.Space.l) {
                    VStack(alignment: .leading, spacing: DS.Space.xs) {
                        Text(title).font(DS.Font.pageTitle).accessibilityAddTraits(.isHeader)
                        if let subtitle {
                            Text(subtitle).font(DS.Font.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                    accessory
                }
                .padding(.bottom, DS.Space.xs)
                content
            }
            .padding(.horizontal, DS.Space.xl)
            .padding(.top, DS.Space.l)
            .padding(.bottom, DS.Space.xxl)
            .frame(maxWidth: 1180, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(DS.Palette.canvas)
    }
}

extension Page where Accessory == EmptyView {
    init(title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, subtitle: subtitle, accessory: { EmptyView() }, content: content)
    }
}

// MARK: - Status

struct StatusDot: View {
    let level: StatusLevel
    var size: CGFloat = 8
    var body: some View { Circle().fill(level.color).frame(width: size, height: size).accessibilityHidden(true) }
}

/// State in words with its color and shape, so it never depends on color alone.
struct StatusPill: View {
    let level: StatusLevel
    let text: String
    var showsSymbol = true

    var body: some View {
        HStack(spacing: DS.Space.xs) {
            if showsSymbol, level != .neutral {
                Image(systemName: level.symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(level.color)
            }
            Text(text).font(DS.Font.label).lineLimit(1)
        }
        .foregroundStyle(level == .neutral ? .secondary : .primary)
        .padding(.horizontal, DS.Space.s)
        .padding(.vertical, 3)
        .background(level == .neutral ? AnyShapeStyle(DS.Palette.surfaceSunken) : AnyShapeStyle(level.color.opacity(0.16)), in: Capsule())
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// Where a value comes from and how old it is. Never omitted on live metrics.
struct ProvenanceBadge: View {
    let freshness: DataFreshness
    var source: String?

    var body: some View {
        HStack(spacing: DS.Space.xs) {
            StatusDot(level: level, size: 6)
            Text(text).font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .fixedSize()
        .help(L("provenance.help"))
        .accessibilityElement(children: .combine)
    }

    @MainActor private var text: String {
        let base: String = switch freshness {
        case .live: L("provenance.live")
        case .stale(let age): L("provenance.stale", Fmt.duration(seconds: age))
        case .unavailable: L("provenance.unavailable")
        case .demo: L("provenance.demo")
        }
        guard let source else { return base }
        return base + " · " + source
    }

    private var level: StatusLevel {
        switch freshness {
        case .live: .normal
        case .stale: .warning
        case .unavailable: .unknown
        case .demo: .demo
        }
    }
}

// MARK: - Metrics

/// A measured value with its name and one line of context.
struct Stat: View {
    let title: String
    let value: String
    var detail: String?
    var level: StatusLevel = .neutral
    var large = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: DS.Space.xs) {
                Text(title).font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(1)
                if level != .neutral, level != .normal {
                    Image(systemName: level.symbol).font(.system(size: 9)).foregroundStyle(level.color)
                }
            }
            Text(value).font(large ? DS.Font.metric : DS.Font.metricSmall).lineLimit(1).minimumScaleFactor(0.6)
                .fixedSize(horizontal: false, vertical: true).rollingNumber(value)
            if let detail { Text(detail).font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
        }
        .accessibilityElement(children: .combine)
    }
}

struct MetricTile: View {
    let title: String
    let value: String
    var detail: String?
    var level: StatusLevel = .neutral
    var symbol: String?
    /// Optional uniform content height for tiles in one grid (M8-F.1); nil keeps the natural height.
    var minContentHeight: CGFloat?
    var detailLineLimit = 2

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            HStack(spacing: DS.Space.xs) {
                Text(title).font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
                if level != .neutral { StatusDot(level: level, size: 7) }
            }
            Text(value).font(DS.Font.metric).lineLimit(1).minimumScaleFactor(0.55).rollingNumber(value)
            if let detail {
                Text(detail).font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(detailLineLimit)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: minContentHeight, alignment: .topLeading)
        .padding(DS.Space.m + 2)
        .surface()
        .accessibilityElement(children: .combine)
    }
}

struct KeyValueRow: View {
    let key: String
    let value: String
    var mono = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.m) {
            Text(key).font(DS.Font.body).foregroundStyle(.secondary)
            Spacer(minLength: DS.Space.s)
            Text(value).font(mono ? DS.Font.mono : DS.Font.body).multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .padding(.vertical, 1)
        .accessibilityElement(children: .combine)
    }
}

/// Horizontal strata: parts of a whole with a gap between layers, a legend and a readout on hover. Pass `select` to make the
/// layers clickable.
struct CapacityBar: View {
    struct Segment: Identifiable {
        let id: String
        let label: String
        let value: Double
        let color: Color
    }

    let segments: [Segment]
    let total: Double
    var height: CGFloat = 14
    var showsLegend = true
    var valueText: (Double) -> String
    var selected: String?
    var select: ((String) -> Void)?
    @State private var hovered: String?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            GeometryReader { geo in
                let shown = segments.filter { $0.value > 0 }
                let room = max(0, geo.size.width - 2 * CGFloat(max(0, shown.count - 1)))
                HStack(spacing: 2) {
                    ForEach(shown) { s in
                        Rectangle().fill(s.color)
                            .opacity(emphasis(s.id))
                            .frame(width: total > 0 ? max(3, room * s.value / total) : 0)
                            .onHover { hovered = $0 ? s.id : (hovered == s.id ? nil : hovered) }
                            .onTapGesture { select?(s.id) }
                            .help("\(s.label) \(valueText(s.value))")
                    }
                    Spacer(minLength: 0)
                }
                .background(DS.Palette.surfaceSunken)
                .clipShape(RoundedRectangle(cornerRadius: min(height / 2, DS.Radius.control), style: .continuous))
            }
            .frame(height: height)
            .motion(value: hovered)
            .accessibilityElement()
            .accessibilityLabel(segments.map { "\($0.label) \(valueText($0.value))" }.joined(separator: ", "))
            if showsLegend { FlowLegend(items: segments.map { ($0.color, "\($0.label) \(valueText($0.value))") }) }
        }
    }

    private func emphasis(_ id: String) -> Double {
        guard let focus = hovered ?? selected else { return 1 }
        return focus == id ? 1 : 0.35
    }
}

/// Legend that wraps instead of truncating.
struct FlowLegend: View {
    let items: [(Color, String)]
    var body: some View {
        Flow(spacing: DS.Space.m) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous).fill(item.0).frame(width: 9, height: 9)
                    Text(item.1).font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Places children in rows and starts a new row when one is full.
struct Flow: Layout {
    var spacing: CGFloat = DS.Space.s
    var lineSpacing: CGFloat = DS.Space.xs + 2

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let r = place(proposal.width ?? .infinity, subviews)
        return CGSize(width: r.width, height: r.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, p) in zip(subviews, place(bounds.width, subviews).points) {
            v.place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified)
        }
    }

    private func place(_ width: CGFloat, _ subviews: Subviews) -> (points: [CGPoint], width: CGFloat, height: CGFloat) {
        var points: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += row + lineSpacing; row = 0 }
            points.append(CGPoint(x: x, y: y))
            x += s.width + spacing
            row = max(row, s.height)
            widest = max(widest, x - spacing)
        }
        return (points, widest, y + row)
    }
}

// MARK: - Rows

/// A clickable row with a leading mark: opens a page or an item.
struct LinkRow<Leading: View, Trailing: View>: View {
    let title: String
    var detail: String?
    var detailLines: Int? = 1
    let action: () -> Void
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Space.m) {
                leading
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(DS.Font.bodyStrong).lineLimit(1)
                    if let detail {
                        Text(detail).font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(detailLines).multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: DS.Space.s)
                trailing
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                    .offset(x: hovered ? 2 : 0)
            }
            .padding(.horizontal, DS.Space.s)
            .padding(.vertical, DS.Space.s)
            .background(hovered ? DS.Palette.surfaceSunken : .clear, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -DS.Space.s)
        .onHover { hovered = $0 }
        .motion(value: hovered)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - States

/// Nothing to show yet: the empty layers of the Loadvian symbol, what belongs here and the one next step.
struct EmptyStateView: View {
    let symbol: String
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: DS.Space.s) {
            EmptyStrata(symbol: symbol).padding(.bottom, DS.Space.xs)
            Text(title).font(DS.Font.sectionHeadline).multilineTextAlignment(.center)
            if !message.isEmpty {
                Text(message).font(DS.Font.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 420)
            }
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(.borderedProminent).padding(.top, DS.Space.xs)
            }
        }
        .padding(.vertical, DS.Space.xl)
        .frame(maxWidth: .infinity, minHeight: 180)
    }
}

private struct EmptyStrata: View {
    let symbol: String

    var body: some View {
        ZStack {
            VStack(spacing: 5) {
                ForEach(0..<3) { i in
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(DS.Palette.stroke, style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                        .frame(width: 92 - CGFloat(abs(i - 1)) * 18, height: 15)
                }
            }
            Image(systemName: symbol).font(.system(size: 17, weight: .medium)).foregroundStyle(DS.Palette.accent)
                .frame(width: 38, height: 38)
                .background(DS.Palette.surface, in: Circle())
                .overlay(Circle().strokeBorder(DS.Palette.stroke, lineWidth: 1))
        }
        .accessibilityHidden(true)
    }
}

struct LoadingStateView: View {
    let text: String
    var body: some View {
        HStack(spacing: DS.Space.s) {
            ProgressView().controlSize(.small)
            Text(text).font(DS.Font.body).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 60)
        .accessibilityElement(children: .combine)
    }
}

/// Inline notice for errors, limitations and disabled capabilities.
struct NoticeView: View {
    let level: StatusLevel
    let title: String
    var message: String?
    var symbol: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s + 2) {
            Image(systemName: symbol ?? level.symbol).foregroundStyle(level.color).font(.system(size: 13, weight: .medium))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(DS.Font.bodyStrong).fixedSize(horizontal: false, vertical: true)
                if let message {
                    Text(message).font(DS.Font.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Space.m + 2)
        .padding(.vertical, DS.Space.m)
        .background(level.color.opacity(0.10), in: RoundedRectangle(cornerRadius: DS.Radius.card - 2, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// A disabled capability, stated plainly (Alpha safety boundary).
struct LockedFeatureView: View {
    let title: String
    let message: String
    var body: some View { NoticeView(level: .neutral, title: title, message: message, symbol: "lock.fill") }
}

struct SectionLabel: View {
    let text: String
    init(text: String) { self.text = text }
    var body: some View { Text(text).font(DS.Font.label).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader) }
}
