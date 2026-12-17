import SwiftUI

private struct ConnectionLabel: View {
    @EnvironmentObject private var model: Coordinator

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(model.connection == "Connected" ? Color.green : .orange)
                .frame(width: 7, height: 7)
            Text(model.connection)
        }
        .accessibilityElement(children: .combine)
    }
}

private enum Pane: String, CaseIterable, Identifiable {
    case slack = "Slack", coordinator = "Coordinator", helpers = "Helpers"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .slack: return "number"
        case .coordinator: return "person.crop.circle"
        case .helpers: return "person.2"
        }
    }
}

struct SetupView: View {
    var body: some View {
        TabView {
            ForEach(Pane.allCases) { pane in
                SetupPane(pane: pane).tabItem { Label(pane.rawValue, systemImage: pane.symbol) }
            }
        }
        .frame(width: 500, height: 475)
    }
}

private struct SetupPane: View {
    let pane: Pane
    @EnvironmentObject private var model: Coordinator
    @ViewState private var owner = ""
    @ViewState private var botToken = ""
    @ViewState private var appToken = ""
    @ViewState private var claudeKey = ""
    @ViewState private var saving = false
    @ViewState private var error: String?

    private var configured: Bool { !model.preferences.bot.isEmpty }
    private var missingDetails: Bool {
        owner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        (!configured && (botToken.isEmpty || appToken.isEmpty))
    }

    var body: some View {
        Form {
            switch pane {
            case .slack: accounts
            case .coordinator: coordinator
            case .helpers: helpers
            }
        }
        .formStyle(.grouped)
        .disabled(saving)
        .onAppear { owner = model.preferences.owner }
        .onDisappear { clearSecrets() }
    }

    @ViewBuilder
    private var accounts: some View {
        Section {
            LabeledContent(configured ? "@\(model.preferences.name)" : "Slack") {
                ConnectionLabel()
            }
            TextField("Your member ID", text: $owner)
            SecureField("Bot token", text: $botToken, prompt: Text(configured ? "Saved" : "xoxb-…"))
            SecureField("App token", text: $appToken, prompt: Text(configured ? "Saved" : "xapp-…"))
        } header: {
            Text("Slack")
        } footer: {
            Text("On your Slack profile, open More and select Copy member ID.")
        }
        Section("Claude Code") {
            SecureField("API key", text: $claudeKey, prompt: Text(model.hasClaudeKey ? "Saved" : "Optional"))
        }
        HStack {
            if saving {
                ProgressView().controlSize(.small)
                Text("Connecting…")
            } else {
                Text("Leave saved fields blank to keep them.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(configured ? "Save and reconnect" : "Connect to Slack") {
                save()
            }
            .keyboardShortcut(.defaultAction)
            .disabled(missingDetails)
        }
        if let message = error ?? model.problem {
            Label(message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func clearSecrets() {
        botToken = ""
        appToken = ""
        claudeKey = ""
    }

    private func save() {
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                try await model.connect(
                    owner: owner.trimmingCharacters(in: .whitespacesAndNewlines),
                    botToken: botToken.trimmingCharacters(in: .whitespacesAndNewlines),
                    appToken: appToken.trimmingCharacters(in: .whitespacesAndNewlines),
                    claudeKey: claudeKey.trimmingCharacters(in: .whitespacesAndNewlines)
                )
                clearSecrets()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private var coordinator: some View {
        Section {
            Picker("Coordinator", selection: Binding(
                get: { model.preferences.lead },
                set: { lead in
                    model.setAgents(lead: lead, helpers: model.preferences.helpers.subtracting([lead]))
                }
            )) {
                ForEach(LocalAgent.allCases) { agent in
                    Text(agent.title).tag(agent)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            if let hint = requirement(model.preferences.lead) {
                Label(hint, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Who leads new requests?")
        } footer: {
            Text("The coordinator plans the work and replies in Slack. Changing it pauses open requests. Resume them when you’re ready.")
        }
    }

    private var helpers: some View {
        Section {
            ForEach(LocalAgent.allCases.filter { $0 != model.preferences.lead }) { agent in
                Toggle(isOn: helperSelection(agent)) {
                    Text(agent.title)
                    if let hint = requirement(agent) { Text(hint) }
                }
                .toggleStyle(.switch)
            }
        } header: {
            Text("Who can help \(model.preferences.lead.title)?")
        } footer: {
            Text("Turning off a helper pauses requests that use it. Turn both off to let the coordinator work alone.")
        }
    }

    private func requirement(_ agent: LocalAgent) -> String? {
        if !agent.installed { return "Install \(agent.title) on this Mac." }
        if agent == .claude && !model.hasClaudeKey { return "Add a Claude API key in Slack settings." }
        return nil
    }

    private func helperSelection(_ agent: LocalAgent) -> Binding<Bool> {
        Binding(get: { model.preferences.helpers.contains(agent) }, set: { enabled in
            var helpers = model.preferences.helpers
            if enabled { helpers.insert(agent) } else { helpers.remove(agent) }
            model.setAgents(lead: model.preferences.lead, helpers: helpers)
        })
    }
}

private extension Phase {
    var symbol: String {
        switch self {
        case .queued: return "clock"
        case .planning: return "list.bullet"
        case .working: return "circle.dotted"
        case .combining: return "text.magnifyingglass"
        case .waiting: return "bubble.left"
        case .approval: return "exclamationmark.circle.fill"
        case .scheduled: return "calendar"
        case .paused: return "pause.circle.fill"
        case .failed: return "exclamationmark.triangle"
        case .done: return "checkmark.circle.fill"
        case .canceled: return "xmark.circle"
        }
    }

    var tint: Color {
        switch self {
        case .approval, .waiting: return .orange
        case .failed: return .orange
        case .done: return .green
        case .paused, .canceled, .queued: return .secondary
        case .scheduled: return .blue
        default: return .accentColor
        }
    }
}

private extension String {
    /// Slack labels can be missing in archived messages. Don't show a raw ID as a name.
    var displayText: String {
        replacingOccurrences(of: #"<@(?:U|W)[A-Z0-9]{7,30}(?:\|[^>]*)?>"#, with: "a teammate", options: .regularExpression)
            .replacingOccurrences(of: #"<#[CG][A-Z0-9]{7,30}(?:\|[^>]*)?>"#, with: "a channel", options: .regularExpression)
            .replacingOccurrences(of: #"\b[UW][A-Z0-9]{8,14}\b"#, with: "Teammate", options: .regularExpression)
    }
}

private extension Work {
    // A pause or delivery retry can add a log entry after the coordinator's answer.
    var lastReply: Update? { history.last { $0.author == lead.title } }

    var currentState: String {
        if phase == .done && delivery != nil { return "Waiting to send" }
        switch phase {
        case .planning: return "\(lead.title) is planning"
        case .working:
            if let step = steps.first(where: { $0.result == nil }) {
                return "Waiting for \(step.agent.title)"
            }
            return "\(lead.title) is working"
        case .combining: return "\(lead.title) is reviewing"
        case .scheduled:
            if let wake { return "Resumes \(wake.formatted(date: .abbreviated, time: .shortened))" }
        default: break
        }
        return phase.rawValue
    }

    var explanation: String {
        switch phase {
        case .queued: return "The coordinator will pick up this request next."
        case .planning: return "The coordinator is deciding which steps to take."
        case .working:
            return steps.first { $0.result == nil }?.task.displayText ?? "Preparing a reply for Slack."
        case .combining: return "Checking the answers before sending a reply."
        case .waiting: return lastReply?.text.displayText ?? "Reply in the original Slack thread."
        case .approval:
            let request = history.last { $0.author == "Requester" }?.text ?? title
            return "Allow the agent to work on this request and reply in the same thread?\n\n“\(request.displayText)”"
        case .scheduled: return "The coordinator will continue at the scheduled time."
        case .paused: return "Resume to continue from the last saved step."
        case .failed: return history.last?.text.displayText ?? "Check the last step before resuming."
        case .done: return delivery == nil ? "The reply was sent to Slack." : "The result is ready. Slack delivery is pending."
        case .canceled: return "Work on this request has stopped."
        }
    }
}

private struct TaskStatus: View {
    @EnvironmentObject private var model: Coordinator
    let item: Work

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: item.phase.symbol)
                .font(.system(size: 18))
                .foregroundStyle(item.phase.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(item.currentState).fontWeight(.semibold)
                Text(item.explanation)
                    .foregroundStyle(item.phase == .approval ? .primary : .secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if !item.phase.closed {
                    HStack(spacing: 8) {
                        if item.phase == .approval {
                            Button("Decline") { model.cancel(item.id) }
                            Button("Approve once") { model.approve(item.id) }
                                .buttonStyle(.borderedProminent)
                        } else if item.phase == .paused || item.phase == .failed {
                            Button("Cancel task", role: .destructive) { model.cancel(item.id) }
                            Button("Resume") { model.resume(item.id) }
                                .buttonStyle(.borderedProminent)
                        } else if item.phase.active || item.phase == .scheduled {
                            Button("Pause", systemImage: "pause") { model.pause(item.id) }
                        } else if item.phase == .waiting, let link = item.link {
                            Link("Reply in Slack", destination: link)
                        }
                    }
                    .padding(.top, 4)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
        .accessibilityElement(children: .contain)
        .onChange(of: item.currentState) { _, state in
            AccessibilityNotification.Announcement(state).post()
        }
    }
}

private struct TaskDetail: View {
    let item: Work
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var copied = false

    private var result: Update? { item.phase == .done ? item.lastReply : nil }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(item.heading.displayText)
                        .font(.system(size: 22, weight: .semibold))
                        .textSelection(.enabled)
                    HStack {
                        if let link = item.link, result == nil && item.phase != .waiting {
                            Link("Open in Slack", destination: link)
                        } else {
                            Text("Slack")
                        }
                        Text("·")
                        if let name = item.requesterName {
                            Text(name.displayText).lineLimit(1)
                            Text("·")
                        }
                        Text(item.lead.title)
                        Text("·")
                        Text(item.code).monospaced().textSelection(.enabled)
                    }
                    .foregroundStyle(.secondary)
                }
                TaskStatus(item: item)
                if let result {
                    resultSection(result.text.displayText)
                }
                VStack(alignment: .leading, spacing: 14) {
                    Text("History").font(.headline)
                    ForEach(item.history) { update in
                        historyRow(update)
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private func resultSection(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Result").font(.headline)
                Spacer()
                Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(text, forType: .string)
                }
                .task(id: copied) {
                    guard copied else { return }
                    try? await Task.sleep(for: .seconds(2))
                    copied = false
                }
                if let link = item.link {
                    Link("Open in Slack", destination: link)
                }
            }
            Text(text)
                .textSelection(.enabled)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func historyRow(_ update: Update) -> some View {
        let latest = item.history.last?.id == update.id
        let live = latest && item.phase.active
        return HStack(alignment: .top, spacing: 9) {
            Group {
                if live && !reduceMotion {
                    ProgressView().controlSize(.small).accessibilityLabel("Working")
                } else {
                    Image(systemName: latest ? item.phase.symbol : "circle.fill")
                        .font(.system(size: latest ? 13 : 6))
                        .foregroundStyle(latest ? item.phase.tint : .secondary)
                }
            }
            .frame(width: 16, height: 17)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(update.author.displayText).fontWeight(.medium)
                    Spacer()
                    Text(update.date, format: .dateTime.month(.abbreviated).day().hour().minute())
                        .foregroundStyle(.secondary)
                        .font(.system(size: 11))
                }
                Text(update.id == result?.id ? "Prepared the reply." : update.text.displayText)
                    .textSelection(.enabled)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private enum RequestGroup: String, CaseIterable {
    case attention = "Needs You", active = "Active", paused = "Paused", completed = "Completed"

    init(_ item: Work) {
        switch item.phase {
        case .approval, .waiting, .failed: self = .attention
        case .paused: self = .paused
        case .done where item.delivery != nil: self = .active
        case .done, .canceled: self = .completed
        default: self = .active
        }
    }
}

struct WorkspaceView: View {
    @EnvironmentObject private var model: Coordinator
    private enum Selection: Hashable {
        case request(UUID), setup(Pane)
    }
    @ViewState private var selection: Selection?
    @ViewState private var search = ""
    @ViewState private var promptCopied = false

    private var matches: [Work] {
        model.items.filter { item in
            search.isEmpty || (item.sources.first?.text ?? item.title).displayText.localizedCaseInsensitiveContains(search) ||
                item.code.localizedCaseInsensitiveContains(search)
        }.sorted { $0.updated > $1.updated }
    }

    var body: some View {
        let tasks = matches
        let groups = Dictionary(grouping: tasks, by: RequestGroup.init)
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(RequestGroup.allCases, id: \.self) { group in
                    if let rows = groups[group] {
                        Section {
                            ForEach(rows) { item in
                                row(item).tag(Selection.request(item.id))
                            }
                        } header: {
                            Text(group.rawValue).font(.system(size: 11, weight: .semibold))
                        }
                    }
                }
                Section {
                    ForEach(Pane.allCases) { pane in
                        HStack {
                            Label(pane.rawValue, systemImage: pane.symbol)
                            Spacer()
                            switch pane {
                            case .coordinator: Text(model.preferences.lead.title).foregroundStyle(.secondary)
                            case .helpers: Text("\(model.preferences.helpers.count) of \(LocalAgent.allCases.count - 1)")
                                    .foregroundStyle(.secondary)
                            case .slack: EmptyView()
                            }
                        }
                        .tag(Selection.setup(pane))
                    }
                } header: {
                    Text("Setup").font(.system(size: 11, weight: .semibold))
                }
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .top, spacing: 0) { connection }
            .navigationSplitViewColumnWidth(min: 235, ideal: 280, max: 380)
        } detail: {
            if case let .setup(pane) = selection {
                SetupPane(pane: pane).id(pane).navigationTitle(pane.rawValue)
            } else if model.items.isEmpty {
                empty
            } else if tasks.isEmpty {
                ContentUnavailableView.search(text: search)
            } else if case let .request(id) = selection, let selected = tasks.first(where: { $0.id == id }) {
                TaskDetail(item: selected).id(id)
            } else {
                ContentUnavailableView("Select a request", systemImage: "sidebar.left")
            }
        }
        .searchable(text: $search, placement: .toolbar, prompt: "Search requests")
        .onChange(of: tasks.map(\.id), initial: true) { _, ids in
            if case .setup = selection { return }
            if case let .request(id) = selection, ids.contains(id) { return }
            selection = RequestGroup.allCases.lazy.compactMap { groups[$0]?.first?.id }.first.map(Selection.request)
        }
        .onChange(of: search) { _, query in
            if case .setup = selection, !query.isEmpty {
                selection = tasks.first.map { .request($0.id) }
            }
        }
        .font(.system(size: 13))
        .tint(.blue)
        .frame(minWidth: 780, minHeight: 490)
    }

    private var connection: some View {
        Button {
            selection = .setup(.slack)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "macmini").font(.system(size: 22))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Slack on this Mac").fontWeight(.semibold)
                    ConnectionLabel().font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open Slack settings")
    }

    private func row(_ item: Work) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: item.phase.symbol)
                .foregroundStyle(selection == .request(item.id) ? Color.primary : item.phase.tint)
                .frame(width: 16, height: 17)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.heading.displayText).fontWeight(.medium).lineLimit(1)
                Text(item.currentState).foregroundStyle(.secondary).font(.system(size: 11)).lineLimit(1)
            }
        }
        .padding(.vertical, 5)
    }

    private var empty: some View {
        ContentUnavailableView {
            if model.preferences.bot.isEmpty {
                Label("Ask your agent to finish setup", systemImage: "bubble.left.and.bubble.right")
            } else if model.connection == "Connected" {
                Label("Ready for the first request", systemImage: "tray")
            } else {
                Label("Waiting for Slack", systemImage: "network")
            }
        } description: {
            if model.preferences.bot.isEmpty {
                Text(model.problem ?? "Your personal agent can set up Slack on this Mac.")
            } else if model.connection == "Connected" {
                Text("Invite @\(model.preferences.name) to an internal Slack channel. Mention it there to start a task.")
            } else {
                Text(model.problem ?? "Connect to Slack to receive new requests.")
            }
        } actions: {
            if model.preferences.bot.isEmpty {
                Button(promptCopied ? "Copied" : "Copy setup request") {
                    NSPasteboard.general.clearContents()
                    promptCopied = NSPasteboard.general.setString(
                        "Set up https://github.com/pfbyjy/understudy on this Mac, connect it to my Slack and check that it works.",
                        forType: .string)
                }
                .buttonStyle(.borderedProminent)
                Button("Connect manually") { selection = .setup(.slack) }
            } else if model.connection != "Connected" {
                Button("Reconnect") { model.reconnect() }
            }
        }
    }
}
