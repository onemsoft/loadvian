import AdvisorKit
import PolicyKit
import SRMAppCore
import SwiftUI

// M11: explains the advisor's report. Buttons only open existing pages; approval and execution stay there.

@MainActor
enum AdviceText {
    static func title(_ r: AdvisorRule) -> String { L("advice.rule.\(r.rawValue).title") }
    static func body(_ r: AdvisorRule) -> String { L("advice.rule.\(r.rawValue).body") }

    static func value(_ e: RecommendationEvidence) -> String {
        switch e.value {
        case .bytes(let v):
            // Memory uses binary sizes, storage decimal ones, like the rest of the app.
            return [.swapUsed, .largestMemoryBytes].contains(e.key) ? Fmt.bytes(v) : Fmt.diskBytes(v)
        case .bytesPerSecond(let v): return Fmt.rate(v)
        case .percent(let v): return Fmt.percent(v)
        case .count(let v): return Fmt.count(v)
        case .date(let v): return Fmt.dateTime(v)
        case .text(let v): return v
        case .unavailable: return L("advice.kind.unknown")
        case .code(let c):
            return switch e.key {
            case .waitReason: L("policy.reason.\(c)")
            case .largestCategory: L("storage.category.\(c)")
            default: L("advice.value.\(c)")
            }
        }
    }

    static func benefit(_ b: ExpectedBenefit) -> String {
        guard let bytes = b.upperBoundBytes else { return L("advice.benefit.\(b.code.rawValue)") }
        return L("advice.benefit.\(b.code.rawValue)", Fmt.diskBytes(bytes))
    }

    static func level(_ p: RecommendationPriority) -> StatusLevel {
        switch p {
        case .critical: .critical
        case .high: .warning
        case .medium: .info
        case .low: .neutral
        }
    }

    static func level(_ s: AdvisorState) -> StatusLevel {
        switch s {
        case .attention: .warning
        case .insufficient: .unknown
        case .suggestions: .info
        case .healthy: .normal
        }
    }
}

/// The advisor's report as a list: what to do, why, and what it rests on. Evidence, limits and confidence open in place.
struct RecommendationsView: View {
    @Environment(AppModel.self) private var model
    @State private var priority: RecommendationPriority?
    @State private var category: RecommendationCategory?
    @State private var open: Set<String> = []

    var body: some View {
        Page(title: L("nav.recommendations"), subtitle: L("advice.subtitle")) {
            if let report = model.advice, !report.recommendations.isEmpty { filters }
        } content: {
            if let report = model.advice {
                if report.recommendations.isEmpty {
                    EmptyStateView(symbol: AdviceText.level(report.state).symbol, title: L("advice.state.\(report.state.rawValue).title"),
                                   message: L("advice.state.\(report.state.rawValue).body")).surface()
                } else {
                    stateLine(report)
                    let shown = report.recommendations.filter { (priority == nil || $0.priority == priority) && (category == nil || $0.category == category) }
                    if shown.isEmpty {
                        EmptyStateView(symbol: "line.3.horizontal.decrease.circle", title: L("advice.filter.none"), message: "",
                                       actionTitle: L("advice.filter.reset")) { priority = nil; category = nil }.surface()
                    }
                    ForEach(shown) { item in
                        RecommendationCard(item: item, open: Binding(get: { open.contains(item.id) || item.id == report.recommendations.first?.id && !open.contains("-") },
                                                                     set: { toggle(item, $0, report) }))
                    }
                }
                if report.omitted > 0 {
                    Text(L("advice.omitted", Fmt.count(report.omitted))).font(DS.Font.caption).foregroundStyle(.secondary)
                }
                if !report.gaps.isEmpty { GapsCard(gaps: report.gaps) }
                Label(L("advice.adviceOnly"), systemImage: "hand.raised").font(DS.Font.caption).foregroundStyle(.secondary)
            } else {
                Card { LoadingStateView(text: L("advice.state.insufficient.title")) }
            }
        }
        .onAppear { model.openRecommendations() }
    }

    /// The first recommendation starts open; "-" records that the person closed it.
    private func toggle(_ item: Recommendation, _ on: Bool, _ report: AdvisorReport) {
        if on { open.insert(item.id) } else { open.remove(item.id) }
        if item.id == report.recommendations.first?.id { if on { open.remove("-") } else { open.insert("-") } }
    }

    private func stateLine(_ report: AdvisorReport) -> some View {
        let level = AdviceText.level(report.state)
        return HStack(spacing: DS.Space.s) {
            Image(systemName: level.symbol).foregroundStyle(level.color)
            Text(L("advice.state.\(report.state.rawValue).title")).font(DS.Font.bodyStrong)
            Text(L("advice.state.\(report.state.rawValue).body")).font(DS.Font.body).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var filters: some View {
        HStack(spacing: DS.Space.s) {
            Picker(L("advice.filter.priority"), selection: $priority) {
                Text(L("advice.filter.allPriorities")).tag(RecommendationPriority?.none)
                ForEach(RecommendationPriority.allCases, id: \.self) { Text(L("advice.priority.\($0.rawValue)")).tag(Optional($0)) }
            }
            Picker(L("advice.filter.category"), selection: $category) {
                Text(L("advice.filter.allCategories")).tag(RecommendationCategory?.none)
                ForEach(RecommendationCategory.allCases, id: \.self) { Text(L("advice.category.\($0.rawValue)")).tag(Optional($0)) }
            }
        }
        .labelsHidden()
        .fixedSize()
    }
}

private struct RecommendationCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: Recommendation
    @Binding var open: Bool

    var body: some View {
        let level = AdviceText.level(item.priority)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: DS.Space.m) {
                Image(systemName: AdviceText.symbol(item.category)).font(.system(size: 16, weight: .medium))
                    .foregroundStyle(level == .neutral ? .secondary : level.color)
                    .frame(width: 36, height: 36)
                    .background((level == .neutral ? DS.Palette.surfaceSunken : level.color.opacity(0.14)), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    HStack(spacing: DS.Space.s) {
                        Text(AdviceText.title(item.rule)).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                        StatusPill(level: level, text: L("advice.priority.\(item.priority.rawValue)"), showsSymbol: false)
                    }
                    Text(AdviceText.body(item.rule)).font(DS.Font.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Label(AdviceText.benefit(item.benefit), systemImage: "arrow.up.right").font(DS.Font.body.weight(.medium)).padding(.top, 2)
                }
                Spacer(minLength: DS.Space.m)
                VStack(alignment: .trailing, spacing: DS.Space.s) {
                    AdviceActionButton(action: item.action, subjects: item.subjects)
                    Button { withAnimation(reduceMotion ? nil : DS.Motion.quick) { open.toggle() } } label: {
                        HStack(spacing: 4) {
                            Text(open ? L("advice.less") : L("advice.why"))
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).rotationEffect(.degrees(open ? 180 : 0))
                        }
                        .font(DS.Font.caption)
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            if open { details.padding(.leading, 48).padding(.top, DS.Space.l) }
        }
        .padding(DS.Space.l)
        .surface()
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            if !item.subjects.isEmpty {
                let names = item.subjects.map(\.name).joined(separator: ", ")
                let more = item.subjectCount - item.subjects.count
                part(L("advice.section.subjects"), names + (more > 0 ? " " + L("advice.subjects.more", Fmt.count(more)) : ""))
            }
            if !item.evidence.isEmpty {
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    SectionLabel(text: L("advice.section.evidence"))
                    Grid(alignment: .leading, horizontalSpacing: DS.Space.l, verticalSpacing: DS.Space.xs) {
                        ForEach(item.evidence, id: \.key) { e in
                            GridRow {
                                Text(L("advice.evidence.\(e.key.rawValue)")).foregroundStyle(.secondary)
                                Text(AdviceText.value(e)).fontWeight(.medium).monospacedDigit().textSelection(.enabled)
                                Text(L("advice.kind.\(e.kind.rawValue)")).font(DS.Font.caption).foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .font(DS.Font.body)
                }
            }
            if !item.limitations.isEmpty {
                part(L("advice.section.limits"), item.limitations.map { L("advice.limit.\($0.rawValue)") }.joined(separator: "\n"))
            }
            if !item.includes.isEmpty { part(L("advice.section.includes"), item.includes.map(AdviceText.title).joined(separator: "; ")) }
            Text((["\(L("advice.confidence.\(item.confidence.rawValue)")) · \(L("advice.observed", Fmt.relative(item.observedAt))).",
                   L("advice.availability.\(item.action.availability.rawValue)") + "."]
                  + item.action.reasons.map { L("advice.reason.\($0.rawValue)") }).joined(separator: " "))
                .font(DS.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func part(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            SectionLabel(text: title)
            Text(body).font(DS.Font.body).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct GapsCard: View {
    let gaps: [AdvisorGap]

    var body: some View {
        Card {
            CardHeader(L("advice.section.gaps"))
            Text(L("advice.gaps.note")).font(DS.Font.body).foregroundStyle(.secondary)
            ForEach(gaps) { g in
                Divider()
                HStack(alignment: .center, spacing: DS.Space.m) {
                    VStack(alignment: .leading, spacing: DS.Space.xxs) {
                        Text(L("advice.gap.\(g.code.rawValue)")).font(DS.Font.body)
                        if let at = g.observedAt {
                            Text(L("advice.observed", Fmt.dateTime(at))).font(DS.Font.caption).foregroundStyle(.secondary)
                        }
                        if let a = g.action, a.availability == .blocked {
                            Text(a.reasons.map { L("advice.reason.\($0.rawValue)") }.joined(separator: " "))
                                .font(DS.Font.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if let a = g.action { AdviceActionButton(action: a) }
                }
            }
        }
    }
}
