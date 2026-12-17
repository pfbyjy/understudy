import SwiftUI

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

private enum RequestGroup: String, CaseIterable {
    case attention = "Needs you", active = "Working", paused = "Paused", completed = "Done"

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


private struct RequestRow: View {
    let work: Work
    let selected: Bool
    @ViewState private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: work.phase.symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(work.phase.tint)
                Text(work.requesterName ?? "Slack").fontWeight(.medium).lineLimit(1)
                Spacer()
                Text(work.updated, style: .time).foregroundStyle(Color.subtle).font(.system(size: 11))
            }
            .font(.system(size: 12))
            .foregroundStyle(Color.bodyInk)
            Text(work.heading.displayText)
                .font(.system(size: 13.5, weight: .semibold))
                .lineSpacing(1.5)
                .foregroundStyle(Color.titleInk)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            if !work.phase.closed {
                Text(work.currentState).font(.system(size: 11.5)).foregroundStyle(Color.subtle).lineLimit(1)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(selected ? Color.violet.opacity(0.12) : (hover ? Color.hair : Color.clear),
                    in: RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .leading) {
            if selected { Capsule().fill(Color.violet).frame(width: 3).padding(.vertical, 14) }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

private struct AgentLine: View {
    let agent: LocalAgent
    let state: String
    var body: some View {
        HStack(spacing: 9) {
            AgentMark(agent: agent, size: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(agent.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    .foregroundStyle(Color.titleInk)
                Text(state).font(.system(size: 11.5)).foregroundStyle(Color.subtle)
            }
        }
    }
}

private struct TaskDetail: View {
    @EnvironmentObject private var model: Coordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var expanded = false
    @ViewState private var copied = false
    let item: Work

    private var accent: Color {
        switch item.phase {
        case .done: return .good
        case .approval, .waiting, .failed: return .attention
        default: return .violet
        }
    }
    private var person: String { item.requesterName ?? "Slack teammate" }
    private var latest: String { item.sources.last?.text.displayText ?? item.title.displayText }
    private var status: String {
        if item.phase == .done && item.delivery == nil { return "Sent in Slack" }
        if item.phase == .waiting { return "Waiting for \(person)" }
        if item.phase == .approval { return "Your approval is needed" }
        if item.phase == .working, let step = item.steps.first(where: { $0.result == nil }) {
            return "\(step.agent.title) is working"
        }
        return item.currentState
    }
    private var bodyText: String {
        switch item.phase {
        case .done: return item.lastReply?.text.displayText ?? "The reply is ready."
        case .approval: return "Let \(item.lead.title) use the text in this thread to draft a reply here? This grants no access to other accounts."
        default: return item.explanation
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "tray").font(.system(size: 13))
                Text("Requests").fontWeight(.medium)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).opacity(0.65)
                Text(RequestGroup(item).rawValue)
                Spacer()
                if let link = item.link {
                    Link(destination: link) {
                        HStack(spacing: 6) {
                            Text("Open in Slack")
                            Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .semibold))
                        }
                    }.foregroundStyle(Color.bodyInk)
                }
                Menu {
                    Button("Copy task code") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(item.code, forType: .string)
                    }
                    if !item.phase.closed && item.phase != .approval {
                        Button("Cancel request", role: .destructive) { model.cancel(item.id) }
                    }
                } label: { Image(systemName: "ellipsis").frame(width: 24, height: 24).contentShape(Rectangle()) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Request actions")
            }
            .font(.system(size: 12.5)).foregroundStyle(Color.subtle)
            .padding(.horizontal, 28).frame(height: 54)
            Rectangle().fill(Color.hair).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 15) {
                        HStack(spacing: 9) {
                            Text(String(person.prefix(1)).uppercased())
                                .font(.system(size: 12, weight: .bold)).foregroundStyle(Color.violet)
                                .frame(width: 27, height: 27).background(Color.violet.opacity(0.15), in: Circle())
                            Text(person.displayText).foregroundStyle(Color.titleInk).fontWeight(.semibold)
                            Text("·").foregroundStyle(Color.subtle)
                            Text(item.history.first?.date ?? item.updated, format: .dateTime.month(.abbreviated).day().hour().minute())
                                .foregroundStyle(Color.subtle)
                        }.font(.system(size: 13))
                        Text(item.heading.displayText)
                            .font(.system(size: 25, weight: .semibold)).tracking(-0.55)
                            .foregroundStyle(Color.titleInk).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        if latest != item.heading.displayText {
                            let first = item.heading.displayText
                            let description = latest.hasPrefix(first) && item.sources.count == 1
                                ? String(latest.dropFirst(first.count)).trimmingCharacters(in: .whitespacesAndNewlines) : latest
                            Text(description).font(.system(size: 14)).foregroundStyle(Color.bodyInk)
                                .lineSpacing(4).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    focus
                    if !item.steps.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("Handoff").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.bodyInk)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 14) {
                                    AgentLine(agent: item.lead, state: "Coordinator")
                                    ForEach(item.steps.indices, id: \.self) { i in
                                        let step = item.steps[i]
                                        Image(systemName: "arrow.right").foregroundStyle(Color.subtle.opacity(0.7))
                                        AgentLine(agent: step.agent, state: step.result != nil ? "Done" :
                                            (item.phase == .working && i == item.steps.firstIndex(where: { $0.result == nil }) ? "Working" : "Waiting"))
                                            .help(step.task)
                                    }
                                }
                            }
                        }
                    }
                    Rectangle().fill(Color.hair).frame(height: 1)
                    VStack(alignment: .leading, spacing: 16) {
                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { expanded.toggle() }
                        } label: {
                            HStack(spacing: 9) {
                                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                                    .rotationEffect(.degrees(expanded ? 90 : 0))
                                Text("Activity").fontWeight(.semibold)
                                Text("\(item.history.count)").font(.system(size: 11, weight: .medium))
                                    .padding(.horizontal, 6).padding(.vertical, 2).background(Color.hair, in: Capsule())
                                Spacer()
                                Text(item.updated, style: .relative).font(.system(size: 11.5))
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).foregroundStyle(Color.subtle)
                        if expanded {
                            ForEach(item.history.reversed()) { update in
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(update.author == "Requester" ? person.displayText : update.author).fontWeight(.medium)
                                        Spacer()
                                        Text(update.date, style: .time).font(.caption).foregroundStyle(Color.subtle)
                                    }
                                    Text(update.text.displayText).foregroundStyle(Color.bodyInk)
                                        .lineSpacing(3).textSelection(.enabled)
                                }
                                .padding(.leading, 18)
                            }
                        }
                    }
                }
                .font(.system(size: 13)).padding(.horizontal, 36).padding(.vertical, 30)
                .frame(maxWidth: 790, alignment: .leading).frame(maxWidth: .infinity)
            }
        }
    }

    private var focus: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 8) {
                if item.phase.active && !reduceMotion {
                    ProgressView().controlSize(.small).accessibilityLabel("Working")
                } else {
                    Image(systemName: item.phase.symbol).font(.system(size: 15, weight: .medium))
                }
                Text(status).font(.system(size: 13, weight: .semibold))
                Spacer()
                if item.phase == .done {
                    Button {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(bodyText, forType: .string)
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    }.buttonStyle(.plain).foregroundStyle(Color.subtle).help("Copy the reply")
                        .accessibilityLabel(copied ? "Copied" : "Copy the reply")
                        .task(id: copied) {
                            if copied {
                                try? await Task.sleep(for: .seconds(2))
                                copied = false
                            }
                        }
                }
            }.foregroundStyle(accent)
            Text(bodyText).font(.system(size: 15, weight: .regular)).lineSpacing(4)
                .foregroundStyle(Color.titleInk).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if !item.phase.closed {
                HStack(spacing: 8) {
                    if item.phase == .approval {
                        Button("Approve once") { model.approve(item.id) }.buttonStyle(.borderedProminent)
                        Button("Decline") { model.cancel(item.id) }
                    } else if item.phase == .paused || item.phase == .failed {
                        Button("Resume") { model.resume(item.id) }.buttonStyle(.borderedProminent)
                    } else if item.phase.active || item.phase == .scheduled {
                        Button("Pause", systemImage: "pause") { model.pause(item.id) }
                    } else if item.phase == .waiting, let link = item.link {
                        Link("Reply in Slack", destination: link).fontWeight(.medium).foregroundStyle(accent)
                    }
                }.controlSize(.regular).padding(.top, 2)
            }
        }
        .padding(19).frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(0.069), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(accent.opacity(0.19)))
        .onChange(of: status) { _, state in AccessibilityNotification.Announcement(state).post() }
    }
}

struct WorkspaceView: View {
    @EnvironmentObject private var model: Coordinator
    @ViewState private var selection: UUID?
    @ViewState private var search = ""
    @ViewState private var promptCopied = false
    @FocusState private var searching: Bool

    private var filtered: [Work] {
        model.items.filter { work in
            search.isEmpty || [work.heading, work.requesterName ?? "", work.code]
                .contains(where: { $0.localizedCaseInsensitiveContains(search) }) ||
                work.sources.contains(where: { $0.text.localizedCaseInsensitiveContains(search) })
        }
    }

    var body: some View {
        let groups = Dictionary(grouping: filtered, by: RequestGroup.init)
        let ordered = RequestGroup.allCases.flatMap { groups[$0] ?? [] }
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    UnderstudyMark(size: 31)
                    Text("Understudy").font(.system(size: 17, weight: .semibold)).tracking(-0.4)
                    Spacer()
                    SettingsLink {
                        Image(systemName: "gearshape").font(.system(size: 15))
                            .foregroundStyle(Color.subtle).frame(width: 25, height: 25)
                    }.buttonStyle(.plain).help("Slack and agents").accessibilityLabel("Settings")
                }
                .padding(.top, 40).padding(.horizontal, 20).padding(.bottom, 19)
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Color.subtle)
                    TextField("Search requests", text: $search).textFieldStyle(.plain).focused($searching)
                    if !search.isEmpty {
                        Button { search = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Color.subtle)
                        }.help("Clear search").buttonStyle(.plain)
                    } else {
                        Text("⌘F").font(.system(size: 11)).foregroundStyle(Color.subtle)
                    }
                }
                .font(.system(size: 12.5)).padding(.horizontal, 11).frame(height: 32)
                .background(Color.paper.opacity(0.68), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(searching ? Color.violet : Color.hair))
                .padding(.horizontal, 18)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(RequestGroup.allCases, id: \.self) { group in
                            if let list = groups[group] {
                                HStack(spacing: 7) {
                                    Text(group.rawValue).fontWeight(.semibold)
                                    Text("\(list.count)").monospacedDigit().opacity(0.82)
                                }.font(.system(size: 12)).foregroundStyle(Color.subtle)
                                    .padding(.leading, 10).padding(.top, 19).padding(.bottom, 5)
                                ForEach(list) { work in
                                    Button { selection = work.id } label: {
                                        RequestRow(work: work, selected: work.id == selection)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }.padding(.horizontal, 12).padding(.bottom, 14)
                }
                Rectangle().fill(Color.hair).frame(height: 1)
                HStack(spacing: 11) {
                    Image(systemName: "macmini").font(.system(size: 18))
                        .foregroundStyle(Color.subtle).frame(width: 30, height: 30)
                        .overlay(alignment: .bottomTrailing) {
                            Circle().fill(model.connection == "Connected" ? Color.good : Color.attention)
                                .frame(width: 9, height: 9).overlay(Circle().stroke(Color.rail, lineWidth: 1.5))
                        }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.preferences.name.isEmpty ? "This Mac" : "@\(model.preferences.name)")
                            .font(.system(size: 13, weight: .medium)).lineLimit(1)
                        Text(model.connection).foregroundStyle(Color.subtle).font(.system(size: 11.5))
                    }
                    Spacer()
                    if model.connection != "Connected" && !model.preferences.bot.isEmpty {
                        Button { model.reconnect() } label: { Image(systemName: "arrow.clockwise") }
                            .help("Reconnect Slack").buttonStyle(.plain)
                    }
                }.padding(.horizontal, 19).padding(.vertical, 16)
            }
            .frame(width: 282)
            .background(Color.rail)
            Rectangle().fill(Color.hair).frame(width: 1)
            Group {
                if let selected = ordered.first(where: { $0.id == selection }) ?? ordered.first {
                    TaskDetail(item: selected).id(selected.id)
                } else if search.isEmpty {
                    empty
                } else {
                    ContentUnavailableView.search(text: search)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.paper)
        }
        .foregroundStyle(Color.titleInk).tint(Color.violet)
        .ignoresSafeArea(.container, edges: .top)
        .onChange(of: ordered.map(\.id), initial: true) { _, ids in
            if let selection, ids.contains(selection) { return }
            selection = ids.first
        }
        .onMoveCommand { direction in
            guard !searching, let selection, let i = ordered.firstIndex(where: { $0.id == selection }) else { return }
            let next = i + (direction == .up ? -1 : direction == .down ? 1 : 0)
            if ordered.indices.contains(next) { self.selection = ordered[next].id }
        }
        .background {
            Button("Find a request") { searching = true }.keyboardShortcut("f", modifiers: .command).hidden()
        }
    }

    private var empty: some View {
        VStack(spacing: 15) {
            UnderstudyMark(size: 98)
                .padding(.bottom, 12)
                .background(RadialGradient(colors: [Color.violet.opacity(0.14), .clear],
                                           center: .center, startRadius: 0, endRadius: 128)
                    .frame(width: 260, height: 260))
            if model.preferences.bot.isEmpty {
                Text("Let your agent set this up").font(.system(size: 25, weight: .semibold))
                Text(model.problem ?? "Paste this request into your personal agent on this Mac.")
                    .foregroundStyle(Color.subtle)
                Button(promptCopied ? "Copied" : "Copy setup request") {
                    NSPasteboard.general.clearContents()
                    promptCopied = NSPasteboard.general.setString(
                        "Set up https://github.com/pfbyjy/understudy on this Mac, connect it to my Slack and check that it works.",
                        forType: .string)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                SettingsLink { Text("Connect manually") }.buttonStyle(.plain).foregroundStyle(Color.subtle)
            } else {
                Text(model.connection == "Connected" ? "Ready for requests" : "Waiting for Slack")
                    .font(.system(size: 25, weight: .semibold))
                Text(model.problem ?? "Mention @\(model.preferences.name) in a Slack channel to get started.")
                    .foregroundStyle(Color.subtle)
            }
        }.multilineTextAlignment(.center).padding(32)
    }
}
