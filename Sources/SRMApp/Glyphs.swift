import AdvisorKit
import IPCKit
import PolicyKit
import SRMAppCore
import SRMCore
import StorageKit
import SwiftUI

// M13: small drawings and wordings several pages share.

/// The outline of a simulator's device; its screen is lit while it runs.
struct DeviceGlyph: View {
    let row: SimulatorRow
    var size: CGFloat = 34

    private enum Family { case phone, pad, watch, tv, vision }

    private var family: Family {
        let t = (row.deviceTypeIdentifier ?? row.deviceTypeName ?? row.name).lowercased()
        return t.contains("ipad") ? .pad : t.contains("watch") ? .watch : t.contains("tv") ? .tv : t.contains("vision") ? .vision : .phone
    }

    var body: some View {
        let on = row.isRunning
        Group {
            switch family {
            case .phone: slab(width: size * 0.5, corner: size * 0.15, island: true, on: on)
            case .pad: slab(width: size * 0.74, corner: size * 0.11, island: false, on: on)
            case .watch: symbol("applewatch", on)
            case .tv: symbol("appletv", on)
            case .vision: symbol("visionpro", on)
            }
        }
        .frame(width: size * 0.8, height: size)
        .opacity(row.isUnavailable ? 0.45 : 1)
        .accessibilityHidden(true)
    }

    private func symbol(_ name: String, _ on: Bool) -> some View {
        Image(systemName: name).font(.system(size: size * 0.6)).foregroundStyle(on ? DS.Palette.accent : .secondary)
    }

    private func slab(width: CGFloat, corner: CGFloat, island: Bool, on: Bool) -> some View {
        RoundedRectangle(cornerRadius: corner, style: .continuous)
            .fill(on ? AnyShapeStyle(LinearGradient(colors: [DS.Brand.mint, DS.Brand.teal], startPoint: .top, endPoint: .bottom))
                  : AnyShapeStyle(DS.Palette.surfaceSunken))
            .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(on ? DS.Brand.midnight.opacity(0.65) : Color.secondary.opacity(0.65), lineWidth: max(1.2, size * 0.045)))
            .overlay(alignment: .top) {
                if island { Capsule().fill(on ? DS.Brand.midnight : Color.secondary.opacity(0.65)).frame(width: width * 0.3, height: max(1.5, size * 0.045))
                    .padding(.top, size * 0.1) }
            }
            .frame(width: width, height: size)
    }
}

@MainActor
enum WorkText {
    static func symbol(_ c: WorkloadCategory) -> String {
        switch c {
        case .build: "hammer"
        case .test: "checkmark.diamond"
        case .simulatorDependent: "iphone"
        case .simulatorIndependent: "terminal"
        }
    }

    static func line(_ w: WorkloadRecord) -> String {
        let state = ReasonText.workloadState(w.state)
        guard w.state == .queued, let reason = w.lastEvaluation.reasons.first else { return ReasonText.category(w.category) + " · " + state }
        return state + " · " + ReasonText.policy(reason.code)
    }
}

@MainActor
enum StorageText {
    static func group(_ g: StorageGroup) -> String { L("storage.group.\(g.rawValue)") }

    static func color(_ g: StorageGroup) -> Color {
        switch g {
        case .simulatorDevices: DS.Palette.series1
        case .derivedData: DS.Palette.series2
        case .testResults: DS.Palette.series3
        case .caches: DS.Palette.series4
        case .archives: DS.Palette.series5
        case .runtimes: DS.Palette.series6
        case .other: DS.Palette.seriesRest
        }
    }
}

extension StorageDashboard {
    /// Groups with a measured (allocated) size. Runtimes have a reported size only and are never part of this sum.
    var measuredGroups: [StorageGroupSummary] { groups.filter { $0.group != .runtimes && ($0.allocatedBytes ?? 0) > 0 } }
    /// Sum of what was measured completely; not a total while `distributionScope` is partial. Nil when nothing was measured.
    var measuredBytes: UInt64? {
        let g = measuredGroups
        return g.isEmpty ? nil : StorageInventoryBuilder.saturatingSum(g.compactMap(\.allocatedBytes))
    }
}

extension AdviceText {
    static func symbol(_ c: RecommendationCategory) -> String {
        switch c {
        case .memory: "memorychip"
        case .cpu: "cpu"
        case .workloads: "hammer"
        case .simulators: "iphone"
        case .storage: "internaldrive"
        case .cleanup: "trash"
        case .compatibility: "checkmark.seal"
        case .aiStorage: "sparkles.rectangle.stack"
        }
    }
}

/// Opens the page where a recommendation continues. Approval and execution stay there.
struct AdviceActionButton: View {
    @Environment(AppModel.self) private var model
    let action: RecommendedAction
    var subjects: [RecommendationSubject] = []

    var body: some View {
        Button(L("advice.action.\(action.kind.rawValue)")) { model.open(action, subjects: subjects) }
            .disabled(action.availability == .blocked)
            .help(L("advice.command", action.command))
            .fixedSize()
    }
}
