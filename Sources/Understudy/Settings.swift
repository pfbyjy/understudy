import ServiceManagement
import SwiftUI

struct SetupView: View {
    @EnvironmentObject private var model: Coordinator
    @ViewState private var editing = false
    @ViewState private var login = SMAppService.mainApp.status == .enabled
    @Environment(\.scenePhase) private var phase
    private var configured: Bool { !model.preferences.bot.isEmpty }
    private var connected: Bool { model.connection == "Connected" }
    private var busy: Bool { model.setupStatus != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 19) {
            HStack(spacing: 13) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 50, height: 50).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(configured ? "@\(model.preferences.name)" : "Understudy")
                        .font(.system(size: 19, weight: .semibold)).tracking(-0.35).lineLimit(1)
                    HStack(spacing: 5) {
                        if configured {
                            Image(systemName: connected ? "checkmark.circle.fill" : "exclamationmark.circle")
                                .foregroundStyle(connected ? Color.good : Color.attention)
                            Text(connected ? "Slack connected\(model.ownerName.map { " · " + $0 } ?? "")" : model.connection)
                        } else {
                            Text("Talk to your Mac agents in Slack.")
                        }
                    }.font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if connected, let link = model.preferences.slackLink {
                    Link("Open Slack", destination: link).buttonStyle(.borderedProminent)
                } else if configured {
                    Button("Reconnect") { model.reconnect() }.disabled(model.connection == "Connecting")
                }
            }.padding(.horizontal, 3)
            VStack(alignment: .leading, spacing: 8) {
                coordinatorPicker
                    .padding(.horizontal, 3).padding(.bottom, 6)
                HStack {
                    Text("Subagents").font(.system(size: 13, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button { Task { await model.refreshSetup() } } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 23, height: 21)
                    }
                    .disabled(model.checking || busy).help("Check agents again")
                    .accessibilityLabel("Check agents again").buttonStyle(.plain)
                }.padding(.horizontal, 3)
                group {
                    ForEach(LocalAgent.allCases) { agent in
                        agentRow(agent)
                    }
                }
            }
            if configured { preferences } else { WorkspaceSetup() }
            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Color.attention)
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 25).padding(.top, 9).padding(.bottom, 25)
        .frame(width: 460).background(.regularMaterial).tint(Color.violet)
        .onAppear {
            if model.agentChecks.isEmpty { Task { await model.refreshSetup() } }
        }
        .onChange(of: phase) { _, next in
            if next == .active { login = SMAppService.mainApp.status == .enabled }
        }
        .sheet(isPresented: $editing) { ClaudeKeyView().environmentObject(model) }
    }

    private var coordinatorPicker: some View {
        HStack {
            Text("Coordinator").font(.system(size: 13, weight: .semibold))
            Spacer()
            if !configured && (model.checking || model.readyAgents.isEmpty) {
                Text(model.checking ? "Checking agents…" : "No agents ready")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Picker("Coordinator", selection: Binding(
                    get: { model.preferences.lead },
                    set: { model.chooseCoordinator($0) }
                )) {
                    // Keep a connected workspace’s saved lead visible if it goes offline.
                    ForEach(LocalAgent.allCases.filter {
                        model.agentChecks[$0] == .ready || $0 == model.preferences.lead
                    }) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                .labelsHidden().frame(width: 175)
                .disabled(model.checking || busy)
                .help("Choose the agent that coordinates Slack requests")
            }
        }.frame(minHeight: 24)
    }

    private func readiness(_ agent: LocalAgent) -> some View {
        let check = model.agentChecks[agent] ?? .checking
        return HStack(spacing: 5) {
            if check == .checking {
                ProgressView().controlSize(.mini)
            } else if check == .ready {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.good)
            }
            Text(check.label)
        }.font(.caption).foregroundStyle(Color.subtle)
    }

    @ViewBuilder private func keyButton(_ agent: LocalAgent) -> some View {
        let check = model.agentChecks[agent]
        if agent == .claude, check == .needsKey || check == .unavailable {
            Button(model.hasClaudeKey ? "Update key…" : "Add key…") { editing = true }
                .disabled(model.checking || busy)
        }
    }

    private func agentRow(_ agent: LocalAgent) -> some View {
        HStack(spacing: 11) {
            AgentMark(agent: agent, size: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(agent.title).font(.system(size: 13, weight: .medium))
                readiness(agent)
            }
            Spacer()
            keyButton(agent)
            Toggle("Use \(agent.title) as a subagent", isOn: Binding(
                get: { model.preferences.helpers.contains(agent) },
                set: { model.setHelper(agent, enabled: $0) }
            ))
            .labelsHidden().toggleStyle(.switch).controlSize(.small)
            .disabled(busy || model.checking ||
                      (model.agentChecks[agent] != .ready && !model.preferences.helpers.contains(agent)))
        }
    }

    private var preferences: some View {
        group {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("My Slack mentions and DMs")
                    Text(model.personalSlack ? model.inboxStatus : "Use the Slack account connected to Codex.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Toggle("My Slack mentions and DMs", isOn: Binding(
                    get: { model.personalSlack }, set: { model.setPersonalSlack($0) }
                )).labelsHidden()
            }
            Divider()
            HStack {
                Text("Open at login")
                Spacer()
                Toggle("Open at login", isOn: Binding(get: { login }, set: { enabled in
                    do {
                        if enabled { try SMAppService.mainApp.register() }
                        else { try SMAppService.mainApp.unregister() }
                        login = SMAppService.mainApp.status == .enabled
                        if enabled && !login { SMAppService.openSystemSettingsLoginItems() }
                    } catch { model.problem = "Check Login Items in System Settings." }
                })).labelsHidden()
            }
        }.toggleStyle(.switch).controlSize(.small)
    }

    private func group<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 11, content: content)
            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            .background(Color.paper.opacity(0.56), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.hair))
    }
}

private struct ClaudeKeyView: View {
    @EnvironmentObject private var model: Coordinator
    @Environment(\.dismiss) private var dismiss
    @ViewState private var key = ""
    @ViewState private var saving = false
    @ViewState private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Connect Claude Code").font(.headline)
            SecureField("Anthropic API key", text: $key)
            if let failure { Text(failure).foregroundStyle(Color.attention) }
            HStack {
                if saving { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Check and save") {
                    saving = true
                    Task {
                        defer { saving = false; key = "" }
                        do { try await model.saveClaude(key.trimmingCharacters(in: .whitespacesAndNewlines)); dismiss() }
                        catch { failure = "Check your key and connection, then try again." }
                    }
                }.disabled(key.isEmpty).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 398).disabled(saving).interactiveDismissDisabled(saving)
    }
}
