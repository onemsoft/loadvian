import AppKit
import SRMAppCore
import SwiftUI

/// Design tokens. Every color is semantic and adapts to Light, Dark and Increased Contrast through
/// the system's dynamic colors; nothing hard-codes a theme.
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
        static let card: CGFloat = 10
        static let control: CGFloat = 6
        static let pill: CGFloat = 999
    }

    enum Font {
        static let pageTitle = SwiftUI.Font.system(size: 22, weight: .semibold)
        static let sectionTitle = SwiftUI.Font.system(size: 13, weight: .semibold)
        static let metric = SwiftUI.Font.system(size: 24, weight: .semibold, design: .rounded).monospacedDigit()
        static let metricSmall = SwiftUI.Font.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit()
        static let label = SwiftUI.Font.system(size: 11, weight: .medium)
        static let body = SwiftUI.Font.system(size: 12)
        static let caption = SwiftUI.Font.system(size: 11)
        static let mono = SwiftUI.Font.system(size: 11, design: .monospaced)
    }

    enum Palette {
        static let surface = Color(nsColor: .controlBackgroundColor)
        static let surfaceSunken = Color(nsColor: .underPageBackgroundColor).opacity(0.5)
        static let stroke = Color(nsColor: .separatorColor)
        static let textSecondary = Color.secondary
        static let accent = Color.accentColor
        // Status
        static let normal = Color(nsColor: .systemGreen)
        static let warning = Color(nsColor: .systemOrange)
        static let critical = Color(nsColor: .systemRed)
        static let info = Color(nsColor: .systemBlue)
        static let unknown = Color(nsColor: .systemGray)
        static let demo = Color(nsColor: .systemPurple)
        // Data series (resource charts)
        static let seriesApp = Color(nsColor: .systemBlue)
        static let seriesWired = Color(nsColor: .systemOrange)
        static let seriesCompressed = Color(nsColor: .systemPurple)
        static let seriesCached = Color(nsColor: .systemTeal)
        static let seriesFree = Color(nsColor: .quaternaryLabelColor)
        static let seriesUser = Color(nsColor: .systemBlue)
        static let seriesSystem = Color(nsColor: .systemRed)
        static let seriesSwapIn = Color(nsColor: .systemTeal)
        static let seriesSwapOut = Color(nsColor: .systemPink)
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

    init(_ severity: InsightSeverity) {
        switch severity {
        case .info: self = .info
        case .advisory: self = .warning
        case .warning: self = .warning
        case .critical: self = .critical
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
            .background(DS.Palette.surface, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                .strokeBorder(DS.Palette.stroke, lineWidth: 0.5))
    }
}

struct CardHeader<Trailing: View>: View {
    let title: String
    var symbol: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: DS.Space.s) {
            if let symbol {
                Image(systemName: symbol).foregroundStyle(.secondary).font(.system(size: 12, weight: .medium))
            }
            Text(title).font(DS.Font.sectionTitle)
            Spacer(minLength: DS.Space.s)
            trailing
        }
    }
}

extension CardHeader where Trailing == EmptyView {
    init(_ title: String, symbol: String? = nil) {
        self.init(title: title, symbol: symbol) { EmptyView() }
    }
}

/// Page layout: title, optional subtitle, scrolling content with a readable maximum width.
struct Page<Content: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.l) {
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    Text(title).font(DS.Font.pageTitle)
                    if let subtitle { Text(subtitle).font(DS.Font.body).foregroundStyle(.secondary) }
                }
                content
            }
            .padding(DS.Space.xl)
            .frame(maxWidth: 1200, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Status

struct StatusDot: View {
    let level: StatusLevel
    var size: CGFloat = 8
    var body: some View { Circle().fill(level.color).frame(width: size, height: size).accessibilityHidden(true) }
}

struct StatusPill: View {
    let level: StatusLevel
    let text: String
    var showsSymbol = true

    var body: some View {
        HStack(spacing: DS.Space.xs) {
            if showsSymbol { Image(systemName: level.symbol).font(.system(size: 10, weight: .semibold)) }
            Text(text).font(DS.Font.label).lineLimit(1)
        }
        .foregroundStyle(level.color)
        .padding(.horizontal, DS.Space.s)
        .padding(.vertical, 3)
        .background(level.color.opacity(0.12), in: Capsule())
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
        .help(L("provenance.help"))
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

struct MetricTile: View {
    let title: String
    let value: String
    var detail: String?
    var level: StatusLevel = .neutral
    var symbol: String?

    var body: some View {
        Card(padding: DS.Space.m) {
            HStack(spacing: DS.Space.xs) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(.secondary) }
                Text(title).font(DS.Font.label).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
                if level != .neutral { StatusDot(level: level) }
            }
            Text(value).font(DS.Font.metric).lineLimit(1).minimumScaleFactor(0.6)
                .foregroundStyle(level == .critical ? level.color : .primary)
            if let detail {
                Text(detail).font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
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
    }
}

/// Horizontal stacked capacity bar with a legend.
struct CapacityBar: View {
    struct Segment: Identifiable {
        let id: String
        let label: String
        let value: Double
        let color: Color
    }

    let segments: [Segment]
    let total: Double
    var valueText: (Double) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            GeometryReader { geo in
                HStack(spacing: 1) {
                    ForEach(segments) { s in
                        Rectangle().fill(s.color)
                            .frame(width: total > 0 ? max(0, geo.size.width * s.value / total) : 0)
                    }
                    Spacer(minLength: 0)
                }
                .background(DS.Palette.surfaceSunken)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
            }
            .frame(height: 10)
            FlowLegend(items: segments.map { ($0.color, "\($0.label) \(valueText($0.value))") })
        }
    }
}

struct FlowLegend: View {
    let items: [(Color, String)]
    var body: some View {
        HStack(spacing: DS.Space.m) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(spacing: DS.Space.xs) {
                    RoundedRectangle(cornerRadius: 2).fill(item.0).frame(width: 8, height: 8)
                    Text(item.1).font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }
}

// MARK: - States

struct EmptyStateView: View {
    let symbol: String
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(message)
        } actions: {
            if let actionTitle, let action { Button(actionTitle, action: action).controlSize(.regular) }
        }
        .frame(maxWidth: .infinity, minHeight: 180)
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
    }
}

/// Inline notice for errors, limitations and disabled capabilities.
struct NoticeView: View {
    let level: StatusLevel
    let title: String
    var message: String?
    var symbol: String?

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.s) {
            Image(systemName: symbol ?? level.symbol).foregroundStyle(level.color).font(.system(size: 13))
            VStack(alignment: .leading, spacing: DS.Space.xxs) {
                Text(title).font(DS.Font.body.weight(.semibold))
                if let message {
                    Text(message).font(DS.Font.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(DS.Space.m)
        .background(level.color.opacity(0.08), in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
            .strokeBorder(level.color.opacity(0.25), lineWidth: 0.5))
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
    var body: some View {
        Text(text.uppercased()).font(DS.Font.label).foregroundStyle(.secondary).tracking(0.4)
    }
}
