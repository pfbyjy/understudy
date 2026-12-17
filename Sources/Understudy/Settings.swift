import ServiceManagement
import SwiftUI

struct SetupView: View {
    @EnvironmentObject private var model: Coordinator
    @ViewState private var registering = false
    @ViewState private var editing = false
    @ViewState private var installerID: String?
    @ViewState private var login = SMAppService.mainApp.status == .enabled
    @Environment(\.scenePhase) private var phase
    private var configured: Bool { !model.preferences.bot.isEmpty }
    private var connected: Bool { model.connection == "Connected" }
    private var busy: Bool { model.setupStatus != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 19) {
            HStack(spacing: 13) {
                UnderstudyMark(size: 46)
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
                HStack {
                    Text(configured ? "Coordinator" : "Personal agents").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Button { Task { await model.refreshSetup() } } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 23, height: 21)
                    }
                    .disabled(model.checking || busy).help("Check agents again")
                    .accessibilityLabel("Check agents again").buttonStyle(.plain)
                }.padding(.horizontal, 3)
                group {
                    if configured {
                        coordinatorPicker
                        Divider()
                        Text("Helpers").font(.system(size: 13, weight: .semibold))
                            .accessibilityAddTraits(.isHeader)
                    }
                    ForEach(LocalAgent.allCases.filter { !configured || $0 != model.preferences.lead }) { agent in
                        agentRow(agent)
                    }
                }
            }
            if configured { preferences } else { connect }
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
        .sheet(isPresented: $registering, onDismiss: {
            if let id = installerID { Task { await model.setUpSlack(clientID: id) } }
        }) {
            WorkspaceSetup { id in
                installerID = id
                registering = false
            }
        }
    }

    private var coordinatorPicker: some View {
        let agent = model.preferences.lead
        return HStack(spacing: 11) {
            AgentMark(agent: agent, size: 30)
            Picker("Coordinator", selection: Binding(
                get: { model.preferences.lead },
                set: { model.chooseCoordinator($0) }
            )) {
                ForEach(LocalAgent.allCases) { choice in
                    Text(choice.title).tag(choice).disabled(model.agentChecks[choice] != .ready)
                }
            }
            .labelsHidden().frame(width: 153)
            .disabled(model.checking)
            .help("Choose the one agent that coordinates Slack requests")
            Spacer()
            readiness(agent)
            keyButton(agent)
        }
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
            if configured {
                Toggle("Use \(agent.title) as a helper", isOn: Binding(
                    get: { model.preferences.helpers.contains(agent) },
                    set: { model.setHelper(agent, enabled: $0) }
                ))
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                .disabled(model.checking || (model.agentChecks[agent] != .ready && !model.preferences.helpers.contains(agent)))
            }
        }
    }

    private var connect: some View {
        VStack(spacing: 9) {
            Button {
                if let id = installerID ?? Bundle.main.object(forInfoDictionaryKey: "UnderstudySlackClientID") as? String {
                    Task { await model.setUpSlack(clientID: id) }
                } else {
                    registering = true
                }
            } label: {
                HStack {
                    if busy { ProgressView().controlSize(.small) }
                    Text(model.setupStatus ?? "Connect Slack").fontWeight(.medium)
                }.frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
            .disabled(model.checking || model.readyAgents.isEmpty || busy)
            if !model.checking && model.readyAgents.isEmpty {
                Text("Sign in to one agent, then check again.").font(.callout).foregroundStyle(.secondary)
            } else if !busy, let agent = model.readyAgents.first, !model.checking {
                Text("\(agent.title) will coordinate. You can change this later.")
                    .font(.callout).foregroundStyle(.secondary)
            }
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
