import Charts
import SRMAppCore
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
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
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
                AxisGridLine().foregroundStyle(DS.Palette.stroke.opacity(0.5))
                AxisValueLabel(format: Date.FormatStyle(date: .omitted, time: .shortened).locale(Loc.locale))
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                AxisGridLine().foregroundStyle(DS.Palette.stroke.opacity(0.5))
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
                    AxisGridLine().foregroundStyle(DS.Palette.stroke.opacity(0.5))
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
