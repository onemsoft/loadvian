import IPCKit
import LeaseKit
import PolicyKit
import SRMAppCore
import SRMCore
import SwiftUI

/// M4-B: production activation, the trusted approval surface, managed vs unmanaged simulators and
/// real Loadvian builds. Every decision here is an explicit user action behind a confirmation dialog; the
/// daemon accepts it only because it comes from SRMApp (agents and MCP tools cannot decide).
struct ProductionView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Page(title: L("nav.production"), subtitle: L("production.subtitle")) {
            DaemonGate {
                if !(model.connection.negotiated?.supportsProduction ?? (model.production != nil)) {
                    Card { EmptyStateView(symbol: "clock.badge.exclamationmark", title: L("gate.v4.title"),
                                          message: L("gate.v4.message")) }
                } else {
                    if let m = model.approvalMessage { NoticeView(level: .info, title: m) }
                    // A waiting request leads the page; otherwise the activation state does.
                    if model.approvals.contains(where: { $0.state == .pending }) {
                        ApprovalsCard()
                        ActivationCard()
                    } else {
                        ActivationCard()
                        ApprovalsCard()
                    }
                    ManagedDevicesCard()
                    ExecutionsCard()
                }
            }
        }
    }
}

private struct ActivationCard: View {
    @Environment(AppModel.self) private var model
    @State private var confirmActivate = false
    @State private var confirmDeactivate = false

    var body: some View {
        let p = model.production
        let active = p?.activation.enabled ?? false
        Card {
            CardHeader(title: L("production.activation"), symbol: "checkmark.shield") {
                if model.isDemo || p?.namespaceKind == .test {
                    StatusPill(level: .demo, text: L("production.testNamespace"))
                } else {
                    StatusPill(level: active ? .normal : .neutral, text: active ? L("production.active") : L("production.inactive"))
                }
            }
            if model.isDemo || p?.namespaceKind == .test {
                Text(L("production.testNamespace.message")).font(DS.Font.body).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(active ? L("production.active.message") : L("production.inactive.message"))
                    .font(DS.Font.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let p, p.legacyAuthority != nil {
                    NoticeView(level: .warning, title: L("production.legacy.title"), message: L("production.legacy.message"))
                }
                if let p {
                    KeyValueRow(key: L("production.scopes"),
                                value: p.activation.scopes.isEmpty ? "—" : p.activation.scopes.map { L("production.scope.\($0.rawValue)") }
                                    .joined(separator: ", "))
                    KeyValueRow(key: L("production.managedDevices"), value: Fmt.count(p.managedDevices))
                    KeyValueRow(key: L("production.executions"),
                                value: L("production.executions.value", Fmt.count(p.runningExecutions), Fmt.count(p.orphanedExecutions)))
                    KeyValueRow(key: L("production.bootedIdle"),
                                value: p.bootedDeviceIdleAttribution ? L("production.bootedIdle.on") : L("production.bootedIdle.off"))
                }
                HStack {
                    if active {
                        Button(L("production.deactivate")) { confirmDeactivate = true }.disabled(model.deciding)
                    } else {
                        Button(L("production.activate")) { confirmActivate = true }.buttonStyle(.borderedProminent).disabled(model.deciding)
                    }
                    Spacer()
                }
            }
        }
        .confirmationDialog(L("production.activate.confirm"), isPresented: $confirmActivate) {
            Button(L("production.activate")) {
                model.decide(request: model.userRequest(.activateProduction, target: "production",
                                                        scope: ApprovalScope(scopes: ProductionScope.allCases)), approve: true)
            }
        } message: { Text(L("production.activate.confirm.message")) }
        .confirmationDialog(L("production.deactivate"), isPresented: $confirmDeactivate) {
            Button(L("production.deactivate"), role: .destructive) {
                model.decide(request: model.userRequest(.deactivateProduction, target: "production"), approve: true)
            }
        } message: { Text(L("production.deactivate.confirm.message")) }
    }
}

private struct ApprovalsCard: View {
    @Environment(AppModel.self) private var model
    @State private var pending: (ApprovalRecord, Bool)?

    var body: some View {
        let open = model.approvals.filter { $0.state == .pending }
        let recent = model.approvals.filter { $0.state != .pending }.prefix(10)
        Card {
            CardHeader(title: L("approvals.title"), symbol: "person.badge.shield.checkmark") {
                StatusPill(level: open.isEmpty ? .neutral : .warning, text: L("approvals.pending", Fmt.count(open.count)),
                           showsSymbol: false)
            }
            if open.isEmpty {
                Text(L("approvals.empty")).font(DS.Font.body).foregroundStyle(.secondary)
            }
            ForEach(open, id: \.id) { r in
                HStack(alignment: .center, spacing: DS.Space.s) {
                    ApprovalRow(record: r)
                    Spacer()
                    Button(L("approvals.deny")) { pending = (r, false) }.disabled(model.deciding)
                    Button(L("approvals.approve")) { pending = (r, true) }.buttonStyle(.borderedProminent).disabled(model.deciding)
                }
            }
            if !recent.isEmpty {
                SectionLabel(text: L("approvals.recent"))
                ForEach(Array(recent), id: \.id) { r in ApprovalRow(record: r) }
            }
        }
        .confirmationDialog(pending.map { $0.1 ? L("approvals.approve") : L("approvals.deny") } ?? "",
                            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            if let (r, approve) = pending {
                Button(approve ? L("approvals.approve") : L("approvals.deny"), role: approve ? nil : .destructive) {
                    model.decide(approvalId: r.id, approve: approve)
                    pending = nil
                }
            }
        } message: {
            if let (r, _) = pending { Text(ApprovalRow.describe(r)) }
        }
    }
}

struct ApprovalRow: View {
    let record: ApprovalRecord

    @MainActor static func describe(_ r: ApprovalRecord) -> String {
        var parts = [L("approval.op.\(r.operation.rawValue)"), r.target]
        if let pool = r.scope.pool { parts.append(L("approval.pool", pool)) }
        if let s = r.scope.schemes { parts.append(L("approval.schemes", s.joined(separator: ", "))) }
        if let c = r.scope.configurations { parts.append(L("approval.configurations", c.joined(separator: ", "))) }
        if let a = r.scope.actions { parts.append(L("approval.actions", a.map(\.rawValue).joined(separator: ", "))) }
        parts.append(L("approval.validity", Fmt.milliseconds(r.validityMilliseconds)))
        if let k = r.requesterKind { parts.append(L("approval.requestedBy", k)) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DS.Space.s) {
                Text(L("approval.op.\(record.operation.rawValue)")).font(DS.Font.body.weight(.semibold))
                StatusPill(level: record.state == .pending ? .warning : (record.state == .denied ? .neutral : .info),
                           text: L("approval.state.\(record.state.rawValue)"), showsSymbol: false)
            }
            Text(Self.describe(record)).font(DS.Font.mono).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled)
        }
    }
}

private struct ManagedDevicesCard: View {
    @Environment(AppModel.self) private var model
    @State private var action: (ApprovalOperation, String)?
    @State private var pool = "default"

    var body: some View {
        let managed = model.pool?.devices ?? []
        let unmanaged = model.pool?.observedUnmanaged.devices ?? []
        let canAct = !model.isDemo && model.production?.namespaceKind == .default
        Card {
            CardHeader(title: L("production.devices.managed"), symbol: "iphone.badge.checkmark") {
                ProvenanceBadge(freshness: model.daemonFreshness)
            }
            if managed.isEmpty {
                Text(L("production.devices.managed.empty")).font(DS.Font.body).foregroundStyle(.secondary)
            }
            ForEach(managed, id: \.device.id) { d in
                HStack {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(d.device.name).font(DS.Font.bodyStrong)
                        Text(d.device.id).font(DS.Font.mono).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Spacer()
                    Text(L("device.ownership.\(d.device.ownership.rawValue)")).font(DS.Font.caption).foregroundStyle(.secondary)
                    StatusPill(level: ReasonText.availabilityLevel(d.effectiveAvailability),
                               text: ReasonText.availability(d.effectiveAvailability), showsSymbol: false)
                    if canAct, d.device.ownership == .userEnrolled {
                        if d.device.availability == .quarantined {
                            Button(L("production.devices.resolve")) { action = (.resolveQuarantine, d.device.id) }
                        }
                        if d.activeLeaseId == nil, d.device.availability != .unavailable {
                            Button(L("production.devices.unenroll")) { action = (.unenrollDevice, d.device.id) }
                        }
                    }
                }
            }
        }
        Card {
            CardHeader(title: L("production.devices.unmanaged"), symbol: "iphone") {
                if canAct {
                    Text(L("production.devices.pool")).font(DS.Font.caption).foregroundStyle(.secondary)
                    TextField(L("production.devices.pool"), text: $pool).frame(width: 140)
                        .accessibilityLabel(L("production.devices.pool"))
                }
            }
            Text(L("production.devices.unmanaged.message")).font(DS.Font.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(unmanaged, id: \.udid) { d in
                HStack {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(d.name).font(DS.Font.bodyStrong)
                        Text(d.udid).font(DS.Font.mono).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Spacer()
                    Text(DeviceStateText.text(d.bootState)).font(DS.Font.caption).foregroundStyle(.secondary)
                    if canAct, model.production?.activation.allows(.simulators) == true {
                        Button(L("production.devices.enroll")) { action = (.enrollDevice, d.udid) }
                            .disabled(!LeaseIdentifiers.isSafeToken(pool))
                    }
                }
            }
        }
        .confirmationDialog(action.map { L("approval.op.\($0.0.rawValue)") } ?? "",
                            isPresented: Binding(get: { action != nil }, set: { if !$0 { action = nil } })) {
            if let (op, udid) = action {
                Button(L("approvals.approve")) {
                    model.decide(request: model.userRequest(op, target: udid,
                                                            scope: op == .enrollDevice ? ApprovalScope(pool: pool) : ApprovalScope()),
                                 approve: true)
                    action = nil
                }
            }
        } message: {
            if let (op, udid) = action { Text(L("production.devices.confirm.\(op.rawValue)", udid)) }
        }
    }
}

private struct ExecutionsCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let builds = (model.workloads?.workloads ?? []).filter { $0.execution != nil }
        Card {
            CardHeader(L("production.builds"), symbol: "hammer.circle")
            if builds.isEmpty {
                Text(L("production.builds.empty")).font(DS.Font.body).foregroundStyle(.secondary)
            }
            ForEach(builds, id: \.id) { w in
                let e = w.execution!
                HStack {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("\(e.request.scheme) · \(e.request.configuration) · \(e.request.action.rawValue)")
                        Text(w.id).font(DS.Font.mono).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let pid = e.pid { Text("pid \(pid)").font(DS.Font.mono).foregroundStyle(.secondary) }
                    if let r = e.orphanReason { Text(ReasonText.policy(r)).font(DS.Font.caption).foregroundStyle(.secondary) }
                    StatusPill(level: e.phase == .orphaned ? .warning : (e.phase == .exited ? .neutral : .info),
                               text: L("execution.phase.\(e.phase.rawValue)"), showsSymbol: false)
                    StatusPill(level: ReasonText.stateLevel(w.state), text: ReasonText.workloadState(w.state), showsSymbol: false)
                }
            }
        }
    }
}
