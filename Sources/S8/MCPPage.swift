import SwiftUI
import AppKit
import CSubCore

/// The MCP tab (Pen boards G08, G09): every server, and per account whether it still needs a
/// sign-in. Sign-ins stay where Claude Code keeps them, per account; Sign In runs the official
/// `claude mcp login` once for that account, and switching never asks again.
struct MCPPage: View {
    @ObservedObject var model: AppModel
    @State private var connectorsOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let mcp = model.mcp {
                if let pending = pendingAccount(mcp) {
                    signInCard(profileId: pending.id, count: pending.count)
                }

                if !mcp.servers.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionLabel("Servers · \(mcp.servers.count)")
                        LayerGroup {
                            ForEach(Array(mcp.servers.enumerated()), id: \.element.id) { index, server in
                                if index > 0 { RowSeparator().padding(.leading, 40) }
                                serverRow(server, order: mcp.profileIds)
                            }
                        }
                    }
                }

                LayerGroup { connectorRows(mcp) }

                Footnote("Sign In runs the official claude mcp login for that account. Add copies a server to an account without its sign-in. Project servers come with each project.")
            } else {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            }
        }
        .animation(.snappy(duration: 0.25), value: connectorsOpen)
    }

    /// The account with the most sign-ins still to do (the first in account order on a tie).
    /// Sign-ins on other accounts stay reachable from each server's row.
    private func pendingAccount(_ mcp: MCPCatalog) -> (id: String, count: Int)? {
        mcp.profileIds
            .map { (id: $0, count: mcp.needingSignIn(profileId: $0).count + (mcp.connectors.needsSignIn[$0]?.count ?? 0)) }
            .filter { $0.count > 0 }
            .max { $0.count < $1.count }
    }

    private func signInCard(profileId: String, count: Int) -> some View {
        let name = model.profileName(profileId)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "key.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(Tint.accentText)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(name) needs \(count) sign-in\(count == 1 ? "" : "s")")
                        .font(.system(size: 14, weight: .semibold))
                    Text("Each account keeps its own MCP sign-ins. Sign in once here and switching never asks again.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineSpacing(1.5)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            CapsuleButton(title: "Sign In on \(name)") { model.signInMCP(profileId: profileId) }
        }
        .padding(14)
        .background(Tint.accent.opacity(0.15), in: RoundedRectangle(cornerRadius: Metric.groupRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Metric.groupRadius, style: .continuous)
                .strokeBorder(Tint.accent.opacity(0.4), lineWidth: 1)
        )
    }

    private func serverRow(_ server: MCPServerInfo, order: [String]) -> some View {
        let needs = server.profilesNeedingSignIn(order: order)
        let missing = server.profilesWithout(order: order)
        let kind = server.plugin != nil ? "Plugin" : server.isLocal ? "Local" : server.transport.uppercased()
        return HStack(spacing: 12) {
            GlyphTile(systemImage: server.isLocal ? "terminal" : server.plugin != nil ? "puzzlepiece.extension" : "globe")
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(server.name)
                        .font(.system(size: 14, weight: .medium))
                        .lineLimit(1)
                    Text(kind)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
                if server.isLocal && missing.isEmpty {
                    Text("Runs on this Mac, no sign-in")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                } else {
                    // Long account names: the chips go under each other instead of being cut.
                    let chips = ForEach(order, id: \.self) { id in
                        AccountChip(name: model.profileName(id), state: server.states[id] == .local ? .signedIn : (server.states[id] ?? .notAdded))
                            .fixedSize()
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 5) { chips }
                        VStack(alignment: .leading, spacing: 4) { chips }
                    }
                }
            }
            Spacer(minLength: 6)
            if let id = needs.first {
                actionButton("Sign In", help: "Sign \(model.profileName(id)) in to \(server.name)") {
                    model.signInMCP(profileId: id, servers: [server.loginName])
                }
            } else if let id = missing.first, server.plugin == nil {
                actionButton("Add", help: "Copy \(server.name) to \(model.profileName(id)), without its sign-in") {
                    model.addMCP(server: server.name, to: id)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func actionButton(_ title: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Tint.accentText)
                .padding(.horizontal, 6)
                .frame(height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    @ViewBuilder
    private func connectorRows(_ mcp: MCPCatalog) -> some View {
        let counts = mcp.profileIds.map { "\(mcp.connectors.byProfile[$0]?.count ?? 0) on \(model.profileName($0))" }
        Button {
            connectorsOpen.toggle()
        } label: {
            HStack(spacing: 12) {
                GlyphTile(systemImage: "cloud")
                VStack(alignment: .leading, spacing: 2) {
                    Text("claude.ai connectors")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.primary)
                    Text(counts.joined(separator: ", ") + ". Set up on claude.ai for each account.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(connectorsOpen ? 90 : 0))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .buttonStyle(RowButtonStyle(cornerRadius: 0))

        if connectorsOpen {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(mcp.profileIds, id: \.self) { id in
                    let used = mcp.connectors.byProfile[id] ?? []
                    let needs = Set(mcp.connectors.needsSignIn[id] ?? [])
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.profileName(id))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                        if used.isEmpty && needs.isEmpty {
                            Text("None yet")
                                .font(.system(size: 12))
                                .foregroundStyle(.tertiary)
                        } else {
                            Text(connectorList(used: used, needs: needs))
                                .font(.system(size: 12))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if !needs.isEmpty {
                            actionButton("Sign In to \(needs.sorted().joined(separator: ", "))", help: "Sign \(model.profileName(id)) in") {
                                model.signInMCP(profileId: id, servers: needs.sorted().map { "claude.ai \($0)" })
                            }
                        }
                    }
                }
            }
            .padding(.leading, 54)
            .padding(.trailing, 14)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func connectorList(used: [String], needs: Set<String>) -> AttributedString {
        var out = AttributedString()
        for (index, name) in (used + needs.subtracting(used).sorted()).enumerated() {
            if index > 0 { out += AttributedString(", ") }
            var part = AttributedString(name)
            if needs.contains(name) { part.foregroundColor = Tint.orange }
            out += part
        }
        return out
    }
}
