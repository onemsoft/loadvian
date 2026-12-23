import AppKit
import LeaseKit
import SRMAppCore
import SRMMCP
import SwiftUI

/// M4-C / S-1704: minimal integration status. Shows what the CLI and MCP server offer, which
/// sessions the daemon can actually see, the recorded client compatibility, production activation
/// and how to configure a client. It never reads or writes any agent configuration file.
struct IntegrationsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Page(title: L("nav.integrations"), subtitle: L("integrations.subtitle")) {
            ClientsCard()
            SessionsEvidenceCard()
            CapabilitiesCard()
            ActivationStatusCard()
            ConfigurationCard()
        }
    }
}

private struct ClientsCard: View {
    var body: some View {
        Card {
            CardHeader(L("integrations.clients"), symbol: "person.crop.rectangle.stack")
            ForEach(IntegrationCatalog.clients) { c in
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.m) {
                    Text(c.displayName).font(DS.Font.body.weight(.semibold)).frame(width: 110, alignment: .leading)
                    StatusPill(level: c.verification == .verified ? .normal : c.verification == .partial ? .info : .neutral,
                               text: L("integrations.verification.\(c.verification.rawValue)"))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.testedOn.map { L("integrations.client.tested", c.observedVersion, $0) }
                             ?? L("integrations.client.untested", c.observedVersion))
                        if !c.capabilities.isEmpty {
                            Text(c.capabilities.map { L("integrations.capability.\($0.rawValue)") }.joined(separator: " · "))
                        }
                    }
                    .font(DS.Font.caption).foregroundStyle(.secondary)
                    Spacer()
                }
                .accessibilityElement(children: .combine)
            }
            Text(L("integrations.clients.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct SessionsEvidenceCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let evidence = SessionEvidence.from(model.sessions)
        Card {
            CardHeader(title: L("integrations.sessions"), symbol: "point.3.connected.trianglepath.dotted") {
                ProvenanceBadge(freshness: model.daemonFreshness)
            }
            if model.daemonObservedAt == nil {
                Text(L("integrations.sessions.noDaemon")).font(DS.Font.body).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: DS.Space.l) {
                    KeyValueRow(key: L("integrations.sessions.mcp"), value: Fmt.count(evidence.mcp.count))
                    KeyValueRow(key: L("integrations.sessions.cli"), value: Fmt.count(evidence.cli.count))
                    KeyValueRow(key: L("integrations.sessions.other"), value: Fmt.count(evidence.other.count))
                }
                ForEach(evidence.mcp + evidence.cli + evidence.other, id: \.id) { s in
                    HStack(spacing: DS.Space.s) {
                        StatusDot(level: .normal, size: 6)
                        Text(s.clientKind).font(DS.Font.mono).frame(width: 90, alignment: .leading)
                        Text(s.label ?? "—").font(DS.Font.body).lineLimit(1)
                        Spacer()
                        Text(L("integrations.sessions.lastSeen", Fmt.relative(s.lastSeenAt)))
                            .font(DS.Font.caption).foregroundStyle(.secondary)
                    }
                }
                if evidence.total == 0 {
                    Text(L("integrations.sessions.none")).font(DS.Font.body).foregroundStyle(.secondary)
                }
            }
            Text(L("integrations.sessions.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct CapabilitiesCard: View {
    private let tools = MCPCapabilities.tools

    var body: some View {
        let readOnly = tools.filter { !$0.coordination }
        let coordination = tools.filter(\.coordination)
        Card {
            CardHeader(L("integrations.capabilities"), symbol: "wrench.and.screwdriver")
            KeyValueRow(key: L("integrations.cli"), value: L("integrations.cli.value"))
            KeyValueRow(key: L("integrations.mcp"), value: L("integrations.mcp.value"))
            SectionLabel(text: L("integrations.tools.readOnly", Fmt.count(readOnly.count)))
            ToolChips(names: readOnly.map(\.name))
            SectionLabel(text: L("integrations.tools.coordination", Fmt.count(coordination.count)))
            ToolChips(names: coordination.map(\.name))
            Text(L("integrations.tools.coordination.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ToolChips: View {
    let names: [String]

    var body: some View {
        // A simple wrapping layout without a custom Layout: fixed columns are enough for ~20 names.
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), alignment: .leading)], alignment: .leading, spacing: DS.Space.xs) {
            ForEach(names, id: \.self) { n in
                Text(n).font(DS.Font.mono).padding(.horizontal, DS.Space.s).padding(.vertical, 2)
                    .background(DS.Palette.surfaceSunken, in: RoundedRectangle(cornerRadius: DS.Radius.control))
            }
        }
    }
}

private struct ActivationStatusCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card {
            CardHeader(title: L("integrations.activation"), symbol: "checkmark.shield") {
                if let p = model.production {
                    if p.namespaceKind == .test {
                        StatusPill(level: .demo, text: L("production.testNamespace"))
                    } else {
                        StatusPill(level: p.activation.enabled ? .normal : .neutral,
                                   text: p.activation.enabled ? L("production.active") : L("production.inactive"))
                    }
                } else {
                    StatusPill(level: .unknown, text: L("provenance.unavailable"))
                }
            }
            Text(L("integrations.activation.note")).font(DS.Font.body).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(L("integrations.activation.open")) { model.show(.production) }.controlSize(.small)
        }
    }
}

private struct ConfigurationCard: View {
    var body: some View {
        Card {
            CardHeader(L("integrations.configure"), symbol: "doc.text")
            Text(L("integrations.configure.body")).font(DS.Font.body).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(MCPCapabilities.configClients, id: \.self) { client in
                CommandRow(command: "loadvian mcp --print-config \(client)")
            }
            CommandRow(command: "loadvian mcp --print-config claude-code --enable-coordination")
            Text(L("integrations.configure.note")).font(DS.Font.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct CommandRow: View {
    let command: String

    var body: some View {
        HStack {
            Text(command).font(DS.Font.mono).textSelection(.enabled)
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            } label: { Label(L("integrations.copy"), systemImage: "doc.on.doc") }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help(L("integrations.copy"))
        }
        .padding(DS.Space.s)
        .background(DS.Palette.surfaceSunken, in: RoundedRectangle(cornerRadius: DS.Radius.control))
    }
}
