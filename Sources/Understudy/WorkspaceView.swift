import SwiftUI

private extension String {
    var chatText: String {
        replacingOccurrences(of: #"<@[UW][A-Z0-9]{7,30}(?:\|[^>]*)?>|\b[UW][A-Z0-9]{8,14}\b"#,
                             with: "a teammate", options: .regularExpression)
    }
}

private struct ChatTurn: View {
    let turn: OwnerTurn
    let current: Bool
    @EnvironmentObject private var model: Coordinator
    @ViewState private var copied = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(alignment: .leading, spacing: 23) {
            HStack {
                Spacer(minLength: 48)
                VStack(alignment: .trailing, spacing: 4) {
                    Text(verbatim: turn.question.chatText)
                        .textSelection(.enabled)
                        .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16).padding(.vertical, 11)
                        .background(Color.ink(0xF0EEF9, 0x302E3D), in: RoundedRectangle(cornerRadius: 18))
                    if turn.source != nil { Text("From Slack").font(.caption).foregroundStyle(Color.subtle) }
                }
            }
            HStack(alignment: .top, spacing: 13) {
                UnderstudyMark(size: 28).padding(.top, 1)
                VStack(alignment: .leading, spacing: 10) {
                    if !turn.steps.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) { helpers }
                            VStack(alignment: .leading, spacing: 6) { helpers }
                        }
                    }
                    if let answer = turn.answer {
                        Text(verbatim: answer.chatText)
                            .lineSpacing(5).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .foregroundStyle(turn.failed ? Color.attention : Color.titleInk)
                        HStack(spacing: 11) {
                            Text(turn.lead.title)
                            Text(turn.date, style: .time)
                            if turn.failed {
                                Button("Try again") { model.ask(turn.question) }.foregroundStyle(Color.violet)
                            } else {
                                Button {
                                    NSPasteboard.general.clearContents()
                                    copied = NSPasteboard.general.setString(answer.chatText, forType: .string)
                                } label: {
                                    Image(systemName: copied ? "checkmark" : "doc.on.doc").frame(width: 20, height: 20)
                                }
                                .accessibilityLabel("Copy reply").help("Copy reply")
                                .task(id: copied) {
                                    guard copied else { return }
                                    try? await Task.sleep(for: .seconds(2))
                                    copied = false
                                }
                            }
                        }.buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(Color.subtle)
                    } else {
                        HStack(spacing: 9) {
                            Text(current ? turn.activity : "Queued").foregroundStyle(Color.subtle)
                            if current && !reduced { ProgressView().controlSize(.mini) }
                        }.padding(.top, 2)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.system(size: 15)).foregroundStyle(Color.titleInk)
    }

    @ViewBuilder private var helpers: some View {
        ForEach(turn.steps.indices, id: \.self) { index in
            let step = turn.steps[index]
            HStack(spacing: 6) {
                AgentMark(agent: step.agent, size: 21)
                Text(step.agent.title).font(.system(size: 12, weight: .medium))
                if step.result != nil { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.good) }
            }
            .padding(.leading, 4).padding(.trailing, 9).padding(.vertical, 4)
            .background(Color.rail, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.hair))
            .help(step.task)
        }
    }
}

struct WorkspaceView: View {
    @EnvironmentObject private var model: Coordinator
    @Environment(\.accessibilityReduceMotion) private var reduced
    @ViewState private var draft = ""
    @ViewState private var reviewing = false
    @ViewState private var error: String?
    @ViewState private var promptCopied = false
    @FocusState private var writing: Bool
    private var connected: Bool { model.connection == "Connected" }
    private var configured: Bool { !model.preferences.bot.isEmpty }
    private var count: Int { model.openReviews.count }
    private var empty: Bool { model.conversation.isEmpty }
    private var active: Int { model.items.filter { !$0.phase.closed && $0.phase != .approval }.count }
    private var animation: Animation? { reduced ? nil : .easeInOut(duration: 0.2) }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                topbar
                if empty { welcome } else { conversation }
                signals
                composer
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                ZStack {
                    Color.paper
                    if empty {
                        RadialGradient(colors: [Color.violet.opacity(0.115), .clear], center: UnitPoint(x: 0.48, y: 0.382),
                                       startRadius: 1, endRadius: 340)
                    }
                }
            }
            if reviewing {
                Decisions { withAnimation(animation) { reviewing = false } }
                    .frame(width: 310).transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .tint(Color.violet).foregroundStyle(Color.titleInk)
        .ignoresSafeArea(.container, edges: .top)
        .onAppear { writing = true }
        .onChange(of: count) { previous, next in
            if previous > next && next == 0 { withAnimation(animation) { reviewing = false } }
        }
        .onExitCommand { if reviewing { reviewing = false } }
    }

    private var topbar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                UnderstudyMark(size: 26)
                Text("Understudy").font(.system(size: 15, weight: .semibold)).tracking(-0.3)
                Circle().fill(connected ? Color.good : Color.attention).frame(width: 6, height: 6)
                    .help(model.connection)
            }
            Spacer(minLength: 3)
            Button {
                withAnimation(animation) { reviewing.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: reviewing ? "sidebar.right" : "checkmark.circle")
                    Text("Approvals")
                    if count > 0 {
                        Text("\(count)").font(.system(size: 11, weight: .bold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.attention.opacity(0.18), in: Capsule()).foregroundStyle(Color.attention)
                    }
                }.padding(.horizontal, 11).frame(height: 30)
                    .background(reviewing ? Color.violet.opacity(0.12) : Color.clear, in: Capsule())
                    .overlay(Capsule().strokeBorder(reviewing ? Color.violet.opacity(0.4) : Color.hair))
            }
            .keyboardShortcut("a", modifiers: [.command, .shift])
            .help("Review approvals")
            SettingsLink {
                Image(systemName: "gearshape").font(.system(size: 15)).frame(width: 25, height: 30)
            }.help("Slack and agents").accessibilityLabel("Settings")
        }
        .foregroundStyle(Color.bodyInk).buttonStyle(.plain).font(.system(size: 12.5, weight: .medium))
        .padding(.leading, 92).padding(.trailing, 18).frame(height: 54)
    }

    private var welcome: some View {
        VStack(spacing: 0) {
            Spacer()
            UnderstudyMark(size: 92)
                .shadow(color: Color.violet.opacity(0.35), radius: 30, y: 6)
            Text("What’s on your mind?")
                .font(.system(size: 31, weight: .semibold)).tracking(-0.9)
                .padding(.top, 22)
            Text("Talk to \(model.preferences.lead.title), your coordinator.")
                .font(.system(size: 14)).foregroundStyle(Color.subtle).padding(.top, 8)
            if configured {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 9) { suggestions }
                    VStack(spacing: 9) { suggestions }
                }.padding(.top, 26)
            } else {
                Button(promptCopied ? "Copied" : "Copy setup request") {
                    NSPasteboard.general.clearContents()
                    promptCopied = NSPasteboard.general.setString(
                        "Set up https://github.com/pfbyjy/understudy on this Mac, connect it to my Slack and check that it works.",
                        forType: .string)
                }.controlSize(.large).buttonStyle(.borderedProminent).padding(.top, 22)
                Text("Paste it into your personal agent to connect Slack.").font(.callout).foregroundStyle(Color.subtle).padding(.top, 10)
            }
            Spacer()
        }
        .multilineTextAlignment(.center).padding(.horizontal, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var suggestions: some View {
        suggestion("Catch me up", icon: "sun.horizon", message: "Catch me up on my Slack mentions, DMs and recent work. What needs me first?")
        suggestion("Check progress", icon: "circle.dotted", message: "What’s active, waiting or done? Give me a quick update.")
        suggestion("Delegate", icon: "person.2", message: "Ask my helpers to ", edit: true)
    }

    private func suggestion(_ title: String, icon: String, message: String, edit: Bool = false) -> some View {
        Button {
            draft = message
            writing = true
            if !edit { send() }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: icon).foregroundStyle(Color.violet)
                Text(title)
            }
            .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.bodyInk)
            .padding(.horizontal, 13).padding(.vertical, 9).background(Color.paper.opacity(0.65), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.hair))
        }.buttonStyle(.plain)
    }

    private var conversation: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 30) {
                    ForEach(model.conversation) { turn in
                        ChatTurn(turn: turn, current: turn.id == model.conversation.first(where: { $0.answer == nil })?.id)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .frame(maxWidth: 680).padding(.horizontal, 35).padding(.top, 28).frame(maxWidth: .infinity)
            }
            .onAppear { reader.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: model.conversation.count) { _, _ in reader.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: model.conversation.last?.answer) { _, _ in
                withAnimation(animation) { reader.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }

    @ViewBuilder private var signals: some View {
        if let error = error ?? model.problem {
            Text(error).font(.callout).foregroundStyle(Color.attention).padding(.bottom, 10)
        }
        if count > 0 && !reviewing {
            Button {
                withAnimation(animation) { reviewing = true }
            } label: {
                Label(count == 1 ? "I have one request for you to review" : "I have \(count) requests for you to review",
                      systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(Color.attention).font(.system(size: 13, weight: .medium))
            }.buttonStyle(.plain).padding(.bottom, 12)
        } else if model.newMessages > 0 || active > 0 {
            Button {
                draft = model.newMessages > 0 ? "Catch me up on my new Slack messages. What needs me?" : "What are you working on?"
                send()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "waveform.path")
                    if model.newMessages > 0 {
                        Text(model.newMessages == 1 ? "1 Slack update" : "\(model.newMessages) Slack updates")
                    }
                    if active > 0 { Text("\(active) open \(active == 1 ? "request" : "requests")") }
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                }.font(.system(size: 12, weight: .medium)).foregroundStyle(Color.subtle)
            }.buttonStyle(.plain).padding(.bottom, 12)
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField("Message your coordinator…", text: $draft, axis: .vertical)
                .lineLimit(1...6).textFieldStyle(.plain)
                .font(.system(size: 15)).focused($writing)
                .onKeyPress(keys: [.return], phases: .down) { key in
                    if key.modifiers.contains(.shift) { return .ignored }
                    send()
                    return .handled
                }
                .onSubmit { send() }
            HStack(spacing: 8) {
                AgentMark(agent: model.preferences.lead, size: 22)
                Text(model.preferences.lead.title).font(.system(size: 12, weight: .medium))
                Text("·").foregroundStyle(Color.subtle)
                Text(connected ? "Slack connected" : model.connection).font(.system(size: 12))
                    .foregroundStyle(Color.subtle).lineLimit(1)
                Spacer()
                if model.ownerBusy && draft.isEmpty {
                    Button { model.stopTurn() } label: {
                        Image(systemName: "stop.fill").font(.system(size: 12))
                            .frame(width: 32, height: 32).background(Color.hair, in: Circle())
                    }.help("Stop").accessibilityLabel("Stop")
                } else {
                    Button { send() } label: {
                        Image(systemName: "arrow.up").font(.system(size: 15, weight: .bold))
                            .foregroundStyle(Color.white).frame(width: 32, height: 32)
                            .background(Color.ink(0x7753D4, 0x8767E7), in: Circle())
                    }
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .opacity(draft.isEmpty ? 0.55 : 1).help("Send").accessibilityLabel("Send")
                }
            }.buttonStyle(.plain)
        }
        .padding(.leading, 17).padding(.trailing, 12).padding(.top, 17).padding(.bottom, 11)
        .background(Color.ink(0xFFFFFF, 0x232329), in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(writing ? Color.violet.opacity(0.55) : Color.hair))
        .shadow(color: Color.violet.opacity(writing ? 0.10 : 0.02), radius: 16, y: 2)
        .frame(maxWidth: 704).padding(.horizontal, 29).padding(.bottom, 24)
    }

    private func send() {
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if model.ask(draft) { draft = ""; error = nil; writing = true }
        else { error = "Send a shorter message without credentials." }
    }
}
