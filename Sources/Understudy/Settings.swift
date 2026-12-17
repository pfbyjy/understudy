import SwiftUI

private struct SlackGlyph: View {
    let color: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12).fill(color.opacity(0.11))
            ForEach(0..<4, id: \.self) { index in
                ZStack {
                    Capsule().frame(width: 11, height: 5).offset(x: -6, y: -3)
                    Circle().frame(width: 5, height: 5).offset(x: -3, y: -9)
                }
                .rotationEffect(.degrees(Double(index) * 90))
            }
            .foregroundStyle(color)
        }
        .frame(width: 44, height: 44)
        .accessibilityHidden(true)
    }
}

struct SetupView: View {
    @EnvironmentObject private var model: Coordinator
    @ViewState private var editing = false

    private var configured: Bool { !model.preferences.bot.isEmpty }
    private var lead: LocalAgent { model.preferences.lead }
    private var connected: Bool { model.connection == "Connected" }
    private var helpers: [LocalAgent] { LocalAgent.allCases.filter { $0 != lead } }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            account
            if configured {
                Toggle(isOn: Binding(get: { model.personalSlack }, set: { model.setPersonalSlack($0) })) {
                    Text("My Slack mentions and DMs").font(.system(size: 13, weight: .medium))
                    Text(model.personalSlack ? model.inboxStatus : "Use the Slack account connected to Codex.")
                        .font(.system(size: 12)).foregroundStyle(Color.subtle)
                }.toggleStyle(.switch)
            }
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                heading("Coordinator")
                coordinator
                if let hint = availability(lead) {
                    Label(hint, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(Color.subtle)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                heading("Helpers")
                ForEach(helpers) { agent in helper(agent) }
            }
            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
                    .font(.callout)
            } else if model.items.contains(where: { !$0.phase.closed && $0.phase != .paused }) {
                Text("Changing the coordinator or turning off a helper pauses affected requests.")
                    .font(.callout)
                    .foregroundStyle(Color.subtle)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 30)
        .padding(.vertical, 26)
        .frame(width: 460, alignment: .leading)
        .foregroundStyle(Color.titleInk)
        .background(Color.rail)
        .tint(Color.violet)
        .sheet(isPresented: $editing) {
            ConnectionEditor()
                .environmentObject(model)
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 14, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
    }

    private var account: some View {
        HStack(spacing: 13) {
            SlackGlyph(color: Color.violet)
            VStack(alignment: .leading, spacing: 4) {
                Text(configured ? "@\(model.preferences.name)" : "Slack")
                    .font(.system(size: 19, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 6) {
                    Circle()
                        .fill(connected ? Color.good : configured ? Color.attention : .subtle)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    Text(configured ? "Slack · \(model.connection)" : "Not connected")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.subtle)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer()
            if configured {
                Button("Edit") { editing = true }
                    .help("Edit the Slack connection and Claude API key")
            } else {
                Button("Connect") { editing = true }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private var coordinator: some View {
        Menu {
            Picker("Coordinator", selection: Binding(
                get: { lead },
                set: { next in
                    model.setAgents(lead: next, helpers: model.preferences.helpers.subtracting([next]))
                }
            )) {
                ForEach(LocalAgent.allCases) { agent in Text(agent.title).tag(agent) }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 11) {
                AgentMark(agent: lead, size: 26).accessibilityHidden(true)
                Text(lead.title).font(.system(size: 14, weight: .medium))
                Spacer()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.subtle)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background(Color.paper, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.hair))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .accessibilityLabel("Coordinator")
        .accessibilityValue(lead.title)
        .help("Choose the agent that plans work and replies in Slack")
    }

    private func helper(_ agent: LocalAgent) -> some View {
        HStack(spacing: 11) {
            AgentMark(agent: agent, size: 26).accessibilityHidden(true)
            Toggle(isOn: Binding(
                get: { model.preferences.helpers.contains(agent) },
                set: { enabled in
                    var selected = model.preferences.helpers
                    if enabled { selected.insert(agent) } else { selected.remove(agent) }
                    model.setAgents(lead: lead, helpers: selected)
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(agent.title).font(.system(size: 13, weight: .medium))
                    if let hint = availability(agent) {
                        Text(hint).font(.caption).foregroundStyle(Color.subtle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .help("Allow \(lead.title) to assign work to \(agent.title)")
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 42)
    }

    private func availability(_ agent: LocalAgent) -> String? {
        if !agent.installed { return "Not installed on this Mac" }
        if agent == .claude && !model.hasClaudeKey { return "Edit the connection to add an API key." }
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
