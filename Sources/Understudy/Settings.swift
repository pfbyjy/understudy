import ServiceManagement
import SwiftUI

struct SetupView: View {
    @EnvironmentObject private var model: Coordinator
    @ViewState private var editing = false
    @ViewState private var copied = false
    @ViewState private var setupStarted = false
    @ViewState private var login = SMAppService.mainApp.status == .enabled
    @Environment(\.scenePhase) private var phase

    private var configured: Bool { !model.preferences.bot.isEmpty }
    private var lead: LocalAgent { model.preferences.lead }
    private var connected: Bool { model.connection == "Connected" }

    var body: some View {
        VStack(spacing: 0) {
            if configured { settings } else { welcome }
            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Color.attention).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 24).padding(.bottom, 18)
            }
        }
        .frame(width: 460)
        .background(.regularMaterial)
        .tint(Color.violet)
        .onChange(of: phase) { _, next in
            if next == .active { login = SMAppService.mainApp.status == .enabled }
        }
        .sheet(isPresented: $editing) { ConnectionEditor().environmentObject(model) }
    }

    private var welcome: some View {
        let agent = SetupHandoff.agent
        return VStack(spacing: 15) {
            UnderstudyMark(size: 72).shadow(color: Color.violet.opacity(0.24), radius: 20)
            Text("Understudy").font(.system(size: 24, weight: .semibold)).tracking(-0.6)
            Text("Talk to your Mac agents in Slack.").foregroundStyle(.secondary)
            Button {
                if agent != nil && SetupHandoff.open() {
                    setupStarted = true
                } else {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(SetupHandoff.prompt, forType: .string)
                }
            } label: {
                Label(copied ? "Setup request copied" : agent.map { "Set up with \($0.title)" } ?? "Copy setup request",
                      systemImage: copied ? "checkmark" : "sparkles")
                    .frame(minWidth: 178)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .keyboardShortcut(.defaultAction).padding(.top, 10)
            if setupStarted || copied {
                Text(copied ? "Paste into your personal agent." : "Continue in Terminal.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Button("Manual setup") { editing = true }.buttonStyle(.link)
        }.padding(.vertical, 49)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 21) {
            HStack(spacing: 13) {
                UnderstudyMark(size: 46)
                VStack(alignment: .leading, spacing: 5) {
                    Text("@\(model.preferences.name)").font(.system(size: 19, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 5) {
                        Image(systemName: connected ? "checkmark.circle.fill" : "exclamationmark.circle")
                            .foregroundStyle(connected ? Color.good : Color.attention)
                        Text(connected ? "Connected to Slack" : model.connection)
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }.font(.callout)
                }
                Spacer()
                if let link = model.preferences.slackLink {
                    Link("Open Slack", destination: link)
                        .buttonStyle(.borderedProminent).controlSize(.large)
                }
            }.padding(.horizontal, 3)
            group("Personal agents") {
                HStack {
                    Label("Coordinator", systemImage: "person.crop.circle")
                    Spacer()
                    Picker("Coordinator", selection: Binding(get: { lead }, set: { agent in
                        model.setAgents(lead: agent, helpers: model.preferences.helpers.subtracting([agent]))
                    })) {
                        ForEach(LocalAgent.allCases) { agent in
                            Text(agent.title).tag(agent).disabled(availability(agent) != nil)
                        }
                    }.labelsHidden().fixedSize()
                }
                if let hint = availability(lead) {
                    Text(hint).foregroundStyle(Color.attention).font(.callout)
                }
                Divider()
                Text("Helpers").font(.callout.weight(.medium)).foregroundStyle(.secondary)
                ForEach(LocalAgent.allCases.filter { $0 != lead }) { agent in
                    HStack(spacing: 9) {
                        AgentMark(agent: agent, size: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(agent.title)
                            if let hint = availability(agent) { Text(hint).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        Toggle(agent.title, isOn: Binding(get: { model.preferences.helpers.contains(agent) }, set: { enabled in
                            var selected = model.preferences.helpers
                            if enabled { selected.insert(agent) } else { selected.remove(agent) }
                            model.setAgents(lead: lead, helpers: selected)
                        })).labelsHidden()
                        .disabled(availability(agent) != nil && !model.preferences.helpers.contains(agent))
                    }
                }
            }
            group("Connection") {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("My Slack mentions and DMs")
                        Text(model.personalSlack ? model.inboxStatus : "Use the Slack account connected to Codex.")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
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
            }
            HStack {
                Button("Edit connection…") { editing = true }.buttonStyle(.plain).foregroundStyle(Color.violet)
                Spacer()
                if !connected { Button("Reconnect") { model.reconnect() } }
            }.padding(.horizontal, 3)
        }
        .toggleStyle(.switch).controlSize(.small)
        .padding(.horizontal, 25).padding(.top, 6).padding(.bottom, 23)
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 13, weight: .semibold)).padding(.leading, 3)
            VStack(alignment: .leading, spacing: 11, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color.paper.opacity(0.56), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.hair))
        }
    }

    private func availability(_ agent: LocalAgent) -> String? {
        if !agent.installed { return "Not installed on this Mac" }
        if agent == .claude && !model.hasClaudeKey { return "Edit the connection to add an API key." }
        if agent == .codex && !Coordinator.availableAgents(hasClaudeKey: model.hasClaudeKey).contains(agent) {
            return "Sign in to Codex on this Mac."
        }
        return nil
    }
}

private struct ConnectionEditor: View {
    @EnvironmentObject private var model: Coordinator
    @Environment(\.dismiss) private var dismiss
    @ViewState private var owner = ""
    @ViewState private var botToken = ""
    @ViewState private var appToken = ""
    @ViewState private var claudeKey = ""
    @ViewState private var saving = false
    @ViewState private var error: String?

    private var configured: Bool { !model.preferences.bot.isEmpty }
    private var incomplete: Bool {
        clean(owner).isEmpty || (!configured && (clean(botToken).isEmpty || clean(appToken).isEmpty))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(configured ? "Edit connection" : "Connect Slack")
                .font(.system(size: 19, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 12) {
                GridRow {
                    Text("Slack member ID")
                    TextField("Slack member ID", text: $owner)
                }
                GridRow {
                    Text("Bot token")
                    SecureField("Bot token", text: $botToken, prompt: Text(configured ? "Saved" : "xoxb-…"))
                }
                GridRow {
                    Text("App token")
                    SecureField("App token", text: $appToken, prompt: Text(configured ? "Saved" : "xapp-…"))
                }
                GridRow {
                    Text("Claude API key")
                    SecureField("Claude API key", text: $claudeKey, prompt: Text(model.hasClaudeKey ? "Saved" : "Optional"))
                }
            }
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .controlSize(.large)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
            } else if configured {
                Text("Leave saved fields blank to keep them.")
                    .font(.callout)
                    .foregroundStyle(Color.subtle)
            }
            HStack {
                if saving { ProgressView().controlSize(.small).accessibilityLabel("Connecting") }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(configured ? "Save and reconnect" : "Connect") { save() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(incomplete)
            }
        }
        .padding(26)
        .frame(width: 428)
        .background(Color.rail)
        .tint(Color.violet)
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .onAppear { owner = model.preferences.owner }
        .onDisappear {
            botToken = ""
            appToken = ""
            claudeKey = ""
        }
    }

    private func clean(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func save() {
        guard !saving, !incomplete else { return }
        error = nil
        saving = true
        Task {
            defer { saving = false }
            do {
                try await model.connect(owner: clean(owner), botToken: clean(botToken),
                                        appToken: clean(appToken), claudeKey: clean(claudeKey))
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
