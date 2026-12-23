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

struct RecommendationsView: View {
    @Environment(AppModel.self) private var model
    @State private var priority: RecommendationPriority?
    @State private var category: RecommendationCategory?

    var body: some View {
        Page(title: L("nav.recommendations"), subtitle: L("advice.subtitle")) {
            if let report = model.advice {
                NoticeView(level: AdviceText.level(report.state), title: L("advice.state.\(report.state.rawValue).title"),
                           message: L("advice.state.\(report.state.rawValue).body"))
                if !report.recommendations.isEmpty { filters(report) }
                let shown = report.recommendations.filter { (priority == nil || $0.priority == priority) && (category == nil || $0.category == category) }
                if shown.isEmpty, !report.recommendations.isEmpty {
                    EmptyStateView(symbol: "line.3.horizontal.decrease.circle", title: L("advice.filter.none"), message: "",
                                   actionTitle: L("advice.filter.reset")) { priority = nil; category = nil }
                }
                ForEach(shown) { RecommendationCard(item: $0) }
                if report.omitted > 0 {
                    Text(L("advice.omitted", Fmt.count(report.omitted))).font(DS.Font.caption).foregroundStyle(.secondary)
                }
                if !report.gaps.isEmpty { GapsCard(gaps: report.gaps) }
                Text(L("advice.adviceOnly")).font(DS.Font.caption).foregroundStyle(.secondary)
            } else {
                Card { LoadingStateView(text: L("advice.state.insufficient.title")) }
            }
        }
        .onAppear { model.openRecommendations() }
    }

    private func filters(_ report: AdvisorReport) -> some View {
        HStack(spacing: DS.Space.l) {
            Picker(L("advice.filter.priority"), selection: $priority) {
                Text(L("advice.filter.all")).tag(RecommendationPriority?.none)
                ForEach(RecommendationPriority.allCases, id: \.self) { Text(L("advice.priority.\($0.rawValue)")).tag(Optional($0)) }
            }
            Picker(L("advice.filter.category"), selection: $category) {
                Text(L("advice.filter.all")).tag(RecommendationCategory?.none)
                ForEach(RecommendationCategory.allCases, id: \.self) { Text(L("advice.category.\($0.rawValue)")).tag(Optional($0)) }
            }
            Spacer()
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct RecommendationCard: View {
    @Environment(AppModel.self) private var model
    let item: Recommendation

    var body: some View {
        Card {
            CardHeader(title: AdviceText.title(item.rule), symbol: "lightbulb") {
                Text(L("advice.category.\(item.category.rawValue)")).font(DS.Font.caption).foregroundStyle(.secondary)
                StatusPill(level: AdviceText.level(item.priority), text: L("advice.priority.\(item.priority.rawValue)"))
            }
            text(AdviceText.body(item.rule))
            if !item.subjects.isEmpty {
                let names = item.subjects.map(\.name).joined(separator: ", ")
                let more = item.subjectCount - item.subjects.count
                text(L("advice.section.subjects") + ": " + names + (more > 0 ? " " + L("advice.subjects.more", Fmt.count(more)) : ""))
            }
            if !item.evidence.isEmpty {
                SectionLabel(text: L("advice.section.evidence"))
                ForEach(item.evidence, id: \.key) { e in
                    HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                        KeyValueRow(key: L("advice.evidence.\(e.key.rawValue)"), value: AdviceText.value(e))
                        Text(L("advice.kind.\(e.kind.rawValue)")).font(DS.Font.caption).foregroundStyle(.secondary)
                            .frame(width: 130, alignment: .leading)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            SectionLabel(text: L("advice.section.benefit"))
            text(AdviceText.benefit(item.benefit))
            if !item.limitations.isEmpty {
                SectionLabel(text: L("advice.section.limits"))
                ForEach(item.limitations, id: \.self) { text(L("advice.limit.\($0.rawValue)")) }
            }
            if !item.includes.isEmpty {
                text(L("advice.section.includes") + ": " + item.includes.map(AdviceText.title).joined(separator: "; "))
            }
            Divider()
            HStack(alignment: .center, spacing: DS.Space.m) {
                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                    Text(L("advice.confidence.\(item.confidence.rawValue)") + " · " + L("advice.observed", Fmt.relative(item.observedAt)))
                    Text(([L("advice.availability.\(item.action.availability.rawValue)") + "."]
                          + item.action.reasons.map { L("advice.reason.\($0.rawValue)") }).joined(separator: " "))
                }
                .font(DS.Font.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                ActionButton(action: item.action, subjects: item.subjects)
            }
        }
    }

    private func text(_ s: String) -> some View {
        Text(s).font(DS.Font.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

private struct ActionButton: View {
    @Environment(AppModel.self) private var model
    let action: RecommendedAction
    var subjects: [RecommendationSubject] = []

    var body: some View {
        Button(L("advice.action.\(action.kind.rawValue)")) { model.open(action, subjects: subjects) }
            .controlSize(.small)
            .disabled(action.availability == .blocked)
            .help(L("advice.command", action.command))
    }
}

private struct GapsCard: View {
    let gaps: [AdvisorGap]

    var body: some View {
        Card {
            CardHeader(L("advice.section.gaps"), symbol: "questionmark.circle")
            Text(L("advice.gaps.note")).font(DS.Font.caption).foregroundStyle(.secondary)
            ForEach(gaps) { g in
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.m) {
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
                    if let a = g.action { ActionButton(action: a) }
                }
            }
        }
    }
}

/// The first recommendations on the Overview page.
struct AdviceSummaryCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card {
            CardHeader(title: L("overview.insights"), symbol: "lightbulb") {
                if let r = model.advice {
                    Button(r.recommendations.isEmpty ? L("nav.recommendations") : L("advice.showAll", Fmt.count(r.recommendations.count))) {
                        model.show(.recommendations)
                    }
                    .controlSize(.small)
                }
            }
            if let r = model.advice {
                if r.recommendations.isEmpty || r.state == .insufficient {
                    row(AdviceText.level(r.state), L("advice.state.\(r.state.rawValue).title"), L("advice.state.\(r.state.rawValue).body"))
                }
                ForEach(r.recommendations.prefix(3)) { i in
                    row(AdviceText.level(i.priority), AdviceText.title(i.rule), AdviceText.body(i.rule))
                }
            } else {
                Text(L("advice.state.insufficient.title")).font(DS.Font.body).foregroundStyle(.secondary)
            }
        }
        .onAppear { model.refreshAdvice(force: true) }
    }

    private func row(_ level: StatusLevel, _ title: String, _ body: String) -> some View {
        HStack(alignment: .top, spacing: DS.Space.s) {
            Image(systemName: level.symbol).foregroundStyle(level.color)
            VStack(alignment: .leading, spacing: DS.Space.xxs) {
                Text(title).font(DS.Font.body.weight(.semibold))
                Text(body).font(DS.Font.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
