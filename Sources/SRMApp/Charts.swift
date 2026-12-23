import Charts
import SRMAppCore
import SRMCore
import SwiftUI

/// One plotted series value. Charts only plot what was observed: nil values are gaps, never zeros.
struct SeriesPoint: Identifiable {
    let id: String
    let time: Date
    let series: String
    let value: Double
}

/// Bounded time-series chart (history is capped by the model's ring buffer). No animation.
struct TimeSeriesChart: View {
    enum Style { case line, area }

    let points: [SeriesPoint]
    let colors: KeyValuePairs<String, Color>
    var style: Style = .line
    var yLabel: (Double) -> String
    var yDomain: ClosedRange<Double>?
    var height: CGFloat = 140

    var body: some View {
        Group {
            if points.count < 2 {
                Text(L("chart.collecting")).font(DS.Font.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: height)
            } else {
                chart.frame(height: height)
            }
        }
    }

    private var chart: some View {
        Chart(points) { p in
            switch style {
            case .line:
                LineMark(x: .value("t", p.time), y: .value("v", p.value), series: .value("s", p.series))
                    .foregroundStyle(by: .value("s", p.series))
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            case .area:
                AreaMark(x: .value("t", p.time), y: .value("v", p.value), stacking: .standard)
                    .foregroundStyle(by: .value("s", p.series))
                    .interpolationMethod(.monotone)
            }
        }
        .chartForegroundStyleScale(colors)
        .chartLegend(position: .top, alignment: .leading, spacing: DS.Space.xs)
        .chartXAxis {
            AxisMarks(preset: .aligned, values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine().foregroundStyle(DS.Palette.stroke)
                AxisValueLabel(format: Date.FormatStyle(date: .omitted, time: .shortened).locale(Loc.locale))
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                AxisGridLine().foregroundStyle(DS.Palette.stroke)
                AxisValueLabel { if let d = v.as(Double.self) { Text(yLabel(d)).font(DS.Font.caption) } }
            }
        }
        .modifier(OptionalYDomain(domain: yDomain))
        .transaction { $0.animation = nil }
    }
}

private struct OptionalYDomain: ViewModifier {
    let domain: ClosedRange<Double>?
    func body(content: Content) -> some View {
        if let domain { content.chartYScale(domain: domain) } else { content }
    }
}

/// Memory pressure as a step chart (1 normal, 2 warning, 3 critical); unknown samples are gaps.
struct PressureChart: View {
    let history: [HostHistoryPoint]
    var height: CGFloat = 70

    var body: some View {
        let pts = history.compactMap { p in p.pressureLevel.map { (p.time, $0) } }
        if pts.count < 2 {
            Text(L("chart.collecting")).font(DS.Font.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: height)
        } else {
            Chart(Array(pts.enumerated()), id: \.offset) { _, p in
                LineMark(x: .value("t", p.0), y: .value("level", p.1))
                    .interpolationMethod(.stepEnd)
                    .foregroundStyle(DS.Palette.accent)
                PointMark(x: .value("t", p.0), y: .value("level", p.1))
                    .symbolSize(8)
                    .foregroundStyle(p.1 >= 3 ? DS.Palette.critical : (p.1 == 2 ? DS.Palette.warning : DS.Palette.normal))
            }
            .chartYScale(domain: 0.5...3.5)
            .chartYAxis {
                AxisMarks(position: .trailing, values: [1, 2, 3]) { v in
                    AxisGridLine().foregroundStyle(DS.Palette.stroke)
                    AxisValueLabel {
                        if let i = v.as(Int.self) {
                            Text(i == 1 ? L("pressure.normal") : (i == 2 ? L("pressure.warning") : L("pressure.critical")))
                                .font(DS.Font.caption)
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(preset: .aligned, values: .automatic(desiredCount: 4)) { _ in
                    AxisValueLabel(format: Date.FormatStyle(date: .omitted, time: .shortened).locale(Loc.locale))
                }
            }
            .frame(height: height)
            .transaction { $0.animation = nil }
        }
    }
}

extension Array where Element == HostHistoryPoint {
    /// Flattens selected optional fields into chart points; missing values are skipped (gaps).
    func series(_ fields: [(String, (HostHistoryPoint) -> Double?)]) -> [SeriesPoint] {
        var out: [SeriesPoint] = []
        out.reserveCapacity(count * fields.count)
        for p in self {
            for (name, get) in fields {
                if let v = get(p), v.isFinite {
                    out.append(SeriesPoint(id: "\(name)-\(p.time.timeIntervalSinceReferenceDate)", time: p.time,
                                           series: name, value: v))
                }
            }
        }
        return out
    }
}

// MARK: - Strata (M13)

/// Memory as layers under the ceiling of physical memory, with the kernel's pressure level as a ribbon below. The space above the
/// layers is what is left. Drawn on one canvas: 300 points cost one path per layer. Missing readings leave a gap.
struct StrataChart: View {
    let history: [HostHistoryPoint]
    let ceiling: Double
    var height: CGFloat = 170
    @Environment(\.colorScheme) private var scheme
    @State private var hover: Int?

    private static let ribbon: CGFloat = 5
    private static let ribbonGap: CGFloat = 7

    private struct Layer {
        let name: String
        let color: Color
        let value: (HostHistoryPoint) -> UInt64?
    }

    private var layers: [Layer] {
        [Layer(name: L("mem.wired"), color: DS.Palette.seriesWired, value: \.wiredBytes),
         Layer(name: L("mem.app"), color: DS.Palette.seriesApp, value: \.appBytes),
         Layer(name: L("mem.compressed"), color: DS.Palette.seriesCompressed, value: \.compressedBytes)]
    }

    var body: some View {
        if history.count < 2 || ceiling <= 0 {
            Text(L("chart.collecting")).font(DS.Font.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: height)
        } else {
            GeometryReader { geo in
                Canvas { g, size in draw(g, size) }
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        if case .active(let p) = phase {
                            hover = min(history.count - 1, max(0, Int((p.x / max(1, geo.size.width) * CGFloat(history.count - 1)).rounded())))
                        } else { hover = nil }
                    }
                    .overlay(alignment: .topLeading) { if let hover, hover < history.count { readout(hover, geo.size) } }
            }
            .frame(height: height)
            .accessibilityElement()
            .accessibilityLabel(summary)
        }
    }

    private var summary: String {
        guard let p = history.last else { return "" }
        return layers.map { "\($0.name) \(Fmt.bytes($0.value(p)))" }.joined(separator: ", ")
    }

    private func draw(_ g: GraphicsContext, _ size: CGSize) {
        let plot = size.height - Self.ribbon - Self.ribbonGap
        let step = size.width / CGFloat(history.count - 1)
        func y(_ v: Double) -> CGFloat { plot * (1 - CGFloat(min(1, v / ceiling))) }
        for q in [0.0, 0.25, 0.5, 0.75] {
            var line = Path()
            line.move(to: CGPoint(x: 0, y: y(ceiling * q == 0 ? 0 : ceiling * q)))
            line.addLine(to: CGPoint(x: size.width, y: y(ceiling * q)))
            g.stroke(line, with: .color(DS.Palette.stroke), lineWidth: 1)
        }
        var ceilingLine = Path()
        ceilingLine.move(to: CGPoint(x: 0, y: 0.5))
        ceilingLine.addLine(to: CGPoint(x: size.width, y: 0.5))
        g.stroke(ceilingLine, with: .color(.secondary.opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        let layers = layers
        for run in runs(layers) {
            var base = [Double](repeating: 0, count: run.count)
            for layer in layers {
                let top = zip(run, base).map { $1 + Double(layer.value(history[$0]) ?? 0) }
                var area = Path(), edge = Path()
                for (k, i) in run.enumerated() {
                    let p = CGPoint(x: CGFloat(i) * step, y: y(top[k]))
                    if k == 0 { area.move(to: p); edge.move(to: p) } else { area.addLine(to: p); edge.addLine(to: p) }
                }
                for (k, i) in run.enumerated().reversed() { area.addLine(to: CGPoint(x: CGFloat(i) * step, y: y(base[k]))) }
                area.closeSubpath()
                g.fill(area, with: .color(layer.color.opacity(0.88)))
                // A thin seam of the panel color keeps neighbouring layers apart.
                g.stroke(edge, with: .color(DS.Palette.surface), lineWidth: 2)
                base = top
            }
        }
        let bottom = size.height - Self.ribbon
        for (i, p) in history.enumerated() {
            let color: Color? = switch p.pressureLevel {
            case 1?: DS.Palette.normal
            case 2?: DS.Palette.warning
            case 3?: DS.Palette.critical
            default: nil
            }
            if let color { g.fill(Path(CGRect(x: CGFloat(i) * step - step / 2, y: bottom, width: step + 0.6, height: Self.ribbon)), with: .color(color)) }
        }
        if let hover {
            var line = Path()
            line.move(to: CGPoint(x: CGFloat(hover) * step, y: 0))
            line.addLine(to: CGPoint(x: CGFloat(hover) * step, y: size.height))
            g.stroke(line, with: .color(scheme == .dark ? .white.opacity(0.7) : .black.opacity(0.6)), lineWidth: 1)
        }
    }

    /// Consecutive points with a complete reading.
    private func runs(_ layers: [Layer]) -> [[Int]] {
        var out: [[Int]] = [], run: [Int] = []
        for i in history.indices {
            if layers.allSatisfy({ $0.value(history[i]) != nil }) { run.append(i) } else { if run.count > 1 { out.append(run) }; run = [] }
        }
        if run.count > 1 { out.append(run) }
        return out
    }

    private func readout(_ i: Int, _ size: CGSize) -> some View {
        let p = history[i]
        let level: MemoryPressureState? = p.pressureLevel.map { $0 == 1 ? .normal : $0 == 2 ? .warning : .critical }
        let pressure = ReasonText.pressure(level)
        let x = size.width * CGFloat(i) / CGFloat(history.count - 1)
        return VStack(alignment: .leading, spacing: 3) {
            Text(Fmt.time(p.time)).font(DS.Font.caption).foregroundStyle(.secondary)
            ForEach(Array(layers.reversed().enumerated()), id: \.offset) { _, l in
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).fill(l.color).frame(width: 8, height: 8)
                    Text(l.name).foregroundStyle(.secondary)
                    Spacer(minLength: DS.Space.s)
                    Text(Fmt.bytes(l.value(p))).monospacedDigit()
                }
            }
            HStack(spacing: 5) {
                StatusDot(level: pressure.0)
                Text(L("metric.pressure")).foregroundStyle(.secondary)
                Spacer(minLength: DS.Space.s)
                Text(pressure.1)
            }
        }
        .font(DS.Font.caption)
        .padding(DS.Space.s)
        .frame(width: 180)
        .background(DS.Palette.surface, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous).strokeBorder(DS.Palette.stroke))
        .offset(x: x + 192 > size.width ? x - 190 : x + 10, y: 6)
        .allowsHitTesting(false)
    }
}

/// The recent course of one value, without axes. Always next to the number it belongs to.
struct Sparkline: View {
    let values: [Double?]
    let domain: ClosedRange<Double>
    var color: Color = DS.Palette.series1

    var body: some View {
        Canvas { g, size in
            guard values.count > 1 else { return }
            let step = size.width / CGFloat(values.count - 1), span = max(domain.upperBound - domain.lowerBound, .ulpOfOne)
            var line = Path(), open = false
            for (i, v) in values.enumerated() {
                guard let v else { open = false; continue }
                let p = CGPoint(x: CGFloat(i) * step, y: 1 + (size.height - 2) * (1 - CGFloat(min(1, max(0, (v - domain.lowerBound) / span)))))
                if open { line.addLine(to: p) } else { line.move(to: p); open = true }
            }
            g.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        }
        .frame(height: 22)
        .accessibilityHidden(true)
    }
}
