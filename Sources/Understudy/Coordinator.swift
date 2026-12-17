import SwiftUI

@MainActor
final class Coordinator: ObservableObject {
    @Published private(set) var archive = Archive()
    @Published private(set) var connection = "Offline"
    @Published var problem: String?
    @Published private(set) var hasClaudeKey = false
    var preferences: Preferences { archive.preferences }
    var items: [Work] { archive.items.sorted { $0.updated > $1.updated } }

    @Published private(set) var inboxStatus = "Off"
    @Published private(set) var ownerBusy = false
    var conversation: [OwnerTurn] { archive.conversation ?? [] }
    var notices: [InboxNotice] { archive.inbox ?? [] }
    var personalSlack: Bool { archive.personalSlack == true }
    var openReviews: [Work] { items.filter { $0.phase == .approval } }
    var newMessages: Int { notices.filter { $0.date > (archive.caughtUp ?? .distantPast) }.count }
    private var ownerJob: Task<Void, Never>?
    private var inboxJob: Task<Void, Never>?
    private var nextFetch = Date.distantPast
    private let store = Storage()
    private var keys = Keys()
    private var ready = false
    private var client: SlackClient?
    private var listener: Task<Void, Never>?
    private var clock: Task<Void, Never>?
    private var jobs: [UUID: Task<Void, Never>] = [:]
    private var polls: [UUID: Date] = [:]

    init(start: Bool = true) {
        do {
            (keys, archive) = try store.load()
            ready = true
            hasClaudeKey = keys.claude != nil
            if start { reconnect(); runNextTurn() }
        } catch {
            problem = (error as? Notice)?.errorDescription ?? "Could not open the saved requests. Reopen Understudy."
        }
    }

    func connect(owner: String, botToken: String, appToken: String, claudeKey: String,
                 start: Bool = true) async throws {
        guard ready else { throw Notice(problem ?? "Reopen Understudy.") }
        let user = owner.trimmingCharacters(in: .whitespacesAndNewlines)
        var next = keys
        if !botToken.isEmpty { next.bot = botToken.trimmingCharacters(in: .whitespacesAndNewlines) }
        if !appToken.isEmpty { next.app = appToken.trimmingCharacters(in: .whitespacesAndNewlines) }
        if !claudeKey.isEmpty { next.claude = claudeKey.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard next.bot.hasPrefix("xoxb-"), next.app.hasPrefix("xapp-") else {
            throw Notice("Enter the Slack bot and app tokens.")
        }
        let slack = SlackClient(botToken: next.bot, appToken: next.app)
        let account = try await slack.identity()
        guard try await slack.member(user, team: account.team) else {
            throw Notice("Enter the owner’s Slack member ID for this workspace.")
        }
        if (!archive.items.isEmpty || !conversation.isEmpty || !notices.isEmpty) && (preferences.team != account.team || preferences.owner != user ||
                                     preferences.bot != account.bot) {
            throw Notice("Saved requests belong to a different owner or Slack app. Use the original account.")
        }
        var settings = preferences
        if preferences.bot.isEmpty {
            let available = LocalAgent.allCases.filter { $0.installed && ($0 != .claude || next.claude != nil) }
            if !available.contains(settings.lead), let first = available.first { settings.lead = first }
            settings.helpers = settings.helpers.intersection(available).subtracting([settings.lead])
        }
        settings.owner = user
        settings.team = account.team
        settings.bot = account.bot
        settings.name = account.name
        try next.save()
        keys = next
        hasClaudeKey = next.claude != nil
        guard commit({ $0.preferences = settings }) else { throw Notice("Could not save the connection.") }
        if start { reconnect(); runNextTurn() }
    }

    func setAgents(lead: LocalAgent, helpers: Set<LocalAgent>) {
        let allowed = helpers.subtracting([lead])
        if preferences.lead != lead || !preferences.helpers.isSubset(of: allowed) {
            ownerJob?.cancel()
        }
        for work in items where !work.phase.closed && work.phase != .paused {
            if lead != work.lead || work.steps.contains(where: { !allowed.contains($0.agent) }) {
                pause(work.id)
            }
        }
        commit {
            $0.preferences.lead = lead
            $0.preferences.helpers = allowed
        }
    }

    func reconnect() {
        guard ready, !preferences.bot.isEmpty else { return }
        listener?.cancel()
        clock?.cancel()
        let slack = SlackClient(botToken: keys.bot, appToken: keys.app)
        client = slack
        problem = nil
        connection = "Connecting"
        let config = preferences
        listener = Task {
            await slack.listen(team: config.team, bot: config.bot, onEvent: { event in
                await self.receive(event)
            }, onState: { state in
                await self.changed(state, from: slack)
            })
        }
        clock = Task {
            while !Task.isCancelled {
                tick()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func changed(_ state: String, from slack: SlackClient) {
        guard client === slack else { return }
        connection = state
        if state == "Connected" { tick() }
    }

    // Save the task and its Slack receipt together before acknowledging a socket event.
    @discardableResult
    private func commit(_ change: (inout Archive) -> Void) -> Bool {
        guard ready else { return false }
        var next = archive
        change(&next)
        do {
            try store.save(next)
            let prior = Set(openReviews.map(\.id))
            archive = next
            let active = Set(openReviews.map(\.id))
            if prior != active {
                NSApp?.dockTile.badgeLabel = active.isEmpty ? nil : String(active.count)
                if !active.subtracting(prior).isEmpty, let app = NSApp, !app.isActive {
                    app.requestUserAttention(.informationalRequest)
                }
            }
            return true
        } catch {
            ready = false
            problem = "Could not save your work. Check free space and reopen Understudy."
            listener?.cancel()
            clock?.cancel()
            ownerJob?.cancel()
            inboxJob?.cancel()
            for job in jobs.values { job.cancel() }
            connection = "Stopped"
            return false
        }
    }

    private func item(_ id: UUID) -> Work? { archive.items.first { $0.id == id } }

    private func record(_ work: Work, event: String? = nil) {
        commit { state in
            if let event { state.events = Array((state.events + [event]).suffix(4096)) }
            if let i = state.items.firstIndex(where: { $0.id == work.id }) { state.items[i] = work }
            else { state.items.append(work) }
        }
    }

    private func replace(_ work: Work, event: String? = nil) {
        jobs[work.id]?.cancel()
        var changed = work
        changed.revision += 1
        changed.updated = Date()
        changed.retryDate = nil
        record(changed, event: event)
    }

    func pause(_ id: UUID) {
        guard var work = item(id), !work.phase.closed, work.phase != .paused && work.phase != .failed else { return }
        work.previous = work.phase
        work.phase = .paused
        work.note("Understudy", "Paused")
        replace(work)
    }

    func resume(_ id: UUID) {
        guard var work = item(id), [.paused, .failed].contains(work.phase) else { return }
        work.phase = work.previous ?? .queued
        work.previous = nil
        work.delivery?.attempts = 0
        work.checkAttempts = 0
        if !work.phase.closed && !work.phase.needsInput &&
            (work.lead != preferences.lead || work.steps.contains(where: { !preferences.helpers.contains($0.agent) })) {
            work.steps = []
            work.lead = preferences.lead
            work.phase = .queued
            work.approved = false
        }
        work.note("Understudy", "Resumed")
        replace(work)
    }

    func cancel(_ id: UUID) {
        guard var work = item(id), !work.phase.closed else { return }
        work.phase = .canceled
        work.note("Understudy", "Canceled")
        work.delivery = Delivery(text: "I stopped this request.")
        replace(work)
    }

    func approve(_ id: UUID) {
        guard var work = item(id), work.phase == .approval else { return }
        work.approved = true
        work.lead = preferences.lead
        work.phase = .queued
        work.delivery = nil
        work.note("Understudy", "The owner approved this draft.")
        replace(work)
    }

    private func notify(_ event: SlackEvent, _ message: String) {
        guard let client else { return }
        Task {
            do {
                if event.channel.hasPrefix("D") {
                    _ = try await client.post(channel: event.channel, root: event.root, text: message, id: UUID())
                } else {
                    try await client.whisper(channel: event.channel, user: event.user, text: message)
                }
            } catch { problem = "Could not send a private status update." }
        }
    }

    private func control(_ event: SlackEvent, text: String) -> Bool {
        let words = text.lowercased().trimmingCharacters(in: .punctuationCharacters).split(separator: " ")
        let cmd = words.first ?? ""
        let status = ["status", "what are you working on", "what's running", "what’s running", "list tasks",
                      "what is running", "any updates", "what's the status", "what’s the status", "show my tasks"]
            .contains(words.joined(separator: " "))
        guard status || (["status", "pause", "resume", "cancel"].contains(cmd) && words.count <= 2) else {
            return false
        }
        var matches = items.filter { $0.team == event.team && ($0.user == event.user || event.user == preferences.owner) }
        if !status, words.count == 2 {
            matches = matches.filter { $0.code.lowercased() == words[1] }
        } else if event.ts != event.root {
            matches = matches.filter { $0.channel == event.channel && $0.root == event.root }
        } else if status {
            matches = matches.filter { !$0.phase.closed } + matches.filter { $0.phase.closed }
        } else { matches = [] }
        if status || cmd == "status" {
            let summary = matches.prefix(12).map { work -> String in
                let state = work.delivery == nil || work.phase == .failed ? work.phase.rawValue : "Sending reply"
                let next = work.steps.first(where: { $0.result == nil })?.agent.title
                let agent = work.phase == .working ? next ?? work.lead.title : work.lead.title
                let label = work.user == event.user ? work.heading : "Team request"
                return "\(label)\n\(state)  ·  \(agent)  ·  \(work.code)"
            }.joined(separator: "\n\n")
            notify(event, summary.isEmpty ? "No matching requests." : summary)
        } else if matches.count == 1, let work = matches.first {
            switch cmd {
            case "pause": pause(work.id)
            case "resume": resume(work.id)
            default: cancel(work.id)
            }
            notify(event, "\(work.code)  ·  \(item(work.id)?.phase.rawValue ?? work.phase.rawValue)")
        } else { notify(event, "Use the task code from status or reply in the original thread.") }
        return true
    }

    @discardableResult
    private func receive(_ event: SlackEvent) -> Bool {
        guard ready, event.team == preferences.team else { return false }
        let receipt = "\(event.team)/\(event.channel)/\(event.ts)"
        if archive.events.contains(receipt) { return true }
        let text = event.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if event.hasFiles || text.isEmpty || text.count > 12000 || LocalAgent.containsSecret(text) {
            notify(event, "Send a short text request without files or credentials.")
            return true
        }
        if event.channel.hasPrefix("D"), event.user == preferences.owner {
            return ask(text, source: event, receipt: receipt)
        }
        if control(event, text: text) {
            return commit { $0.events = Array(($0.events + [receipt]).suffix(4096)) }
        }
        let thread = items.filter { $0.channel == event.channel && $0.root == event.root && $0.team == event.team }
        let decision = text.lowercased()
        if ["approve", "go ahead", "skip", "decline"].contains(decision) {
            let open = thread.filter { $0.phase == .approval && !$0.cursor.isEmpty && event.ts > $0.cursor }
            if event.user == preferences.owner, open.count == 1, let work = open.first, work.delivery == nil {
                if ["approve", "go ahead"].contains(decision) { approve(work.id) } else { cancel(work.id) }
            } else { notify(event, "Only the owner can answer an open approval in this thread.") }
            return commit { $0.events = Array(($0.events + [receipt]).suffix(4096)) }
        }
        let prior = thread.first { $0.user == event.user && $0.phase != .canceled }
        if let current = thread.first(where: { !$0.phase.closed }), current.user != event.user {
            notify(event, "Start a new thread for your own request.")
            return true
        }
        if let prior, prior.phase == .approval || prior.phase == .paused || prior.delivery != nil {
            notify(event, "Finish the pending step first, or start a new thread.")
            return true
        }
        if prior == nil && archive.items.filter({ !$0.phase.closed && $0.user == event.user }).count >= 10 {
            notify(event, "You already have ten open requests. Finish one or cancel it first.")
            return true
        }

        var work = prior ?? Work(team: event.team, channel: event.channel, root: event.root, user: event.user,
                                 title: String(text.prefix(90)), lead: preferences.lead)
        if event.ts <= work.cursor { return true }
        work.phase = .queued
        work.previous = nil
        work.steps = []
        work.lead = preferences.lead
        work.cursor = event.ts
        work.approved = false
        work.wake = nil
        work.sources.append(event)
        work.note("Requester", text)
        if let delay = text.lowercased().firstMatch(of: #/^in ([1-9][0-9]{0,3}) minutes?[, ]+/#),
           let minutes = Int(delay.1) {
            work.wake = Date().addingTimeInterval(Double(minutes * 60))
            work.phase = .scheduled
            work.delivery = Delivery(text: "I’ll start in \(minutes) min. Mention the app with “status” to check on it.")
        }
        replace(work, event: receipt)
        return ready
    }

    // Requests can progress independently. Each one has a single writer. A new reply,
    // a pause or a cancellation invalidates pending model output by revision number.
    private func tick() {
        guard ready, connection == "Connected", let client else { return }
        runNextTurn()
        syncInboxIfDue()
        let now = Date()
        var candidates = archive.items.filter { work in
            guard jobs[work.id] == nil && (work.retryDate ?? .distantPast) <= now &&
                  work.team == preferences.team && work.phase != .paused && work.phase != .failed else { return false }
            if work.delivery != nil || work.phase.active { return true }
            if work.phase == .scheduled { return (work.wake ?? .distantPast) <= now }
            return work.phase.needsInput && (polls[work.id] ?? .distantPast) <= now
        }
        candidates.sort { a, b in
            let aq = a.phase.needsInput && a.delivery == nil
            let bq = b.phase.needsInput && b.delivery == nil
            if aq != bq { return !aq }
            return (polls[a.id] ?? a.updated) < (polls[b.id] ?? b.updated)
        }
        for work in candidates.prefix(max(0, 3 - jobs.count)) {
            jobs[work.id] = Task {
                await advance(work, client: client)
                jobs[work.id] = nil
            }
        }
    }

    private func valid(_ work: Work) -> Bool {
        ready && !Task.isCancelled && item(work.id)?.revision == work.revision
    }

    private func advance(_ original: Work, client: SlackClient) async {
        var work = original
        let id = work.id
        let owner = preferences.owner
        let bot = preferences.bot
        do {
            if work.phase.needsInput && work.delivery == nil {
                let waiting = archive.items.filter { $0.phase.needsInput }.count
                polls[id] = Date().addingTimeInterval(max(12, Double(waiting) * 4))
                let respondent = work.phase == .approval ? owner : work.user
                let answer = try await client.reply(team: work.team, channel: work.channel, root: work.root,
                                                    after: work.cursor, user: respondent, bot: bot,
                                                    ignoring: Set(archive.events))
                if let answer, valid(work) {
                    let received = "\(answer.team)/\(answer.channel)/\(answer.ts)"
                    receive(answer)
                    if ready && !archive.events.contains(received) {
                        commit { $0.events = Array(($0.events + [received]).suffix(4096)) }
                    }
                }
                return
            }
            if work.requesterName == nil {
                work.requesterName = try? await client.displayName(work.user, team: work.team)
                guard valid(work) else { return }
            }
            if work.phase == .queued || work.phase == .scheduled && work.delivery == nil {
                work.wake = nil
                work.phase = .planning
                record(work)
            }
            guard !work.sources.isEmpty else { throw Notice("Missing request.") }
            for source in work.sources {
                guard valid(work) else { return }
                guard try await client.current(source, bot: bot) else {
                    throw Notice("An earlier request changed. Start a new thread.")
                }
            }
            work.checkAttempts = 0
            work.retryDate = nil
            guard valid(work) else { return }
            if let delivery = work.delivery {
                let ts = try await client.post(channel: work.channel, root: work.root, text: delivery.text,
                                               id: delivery.id, mention: delivery.mention)
                guard valid(work) else { return }
                work.cursor = ts
                work.delivery = nil
                work.retryDate = nil
                work.updated = Date()
                polls[id] = nil
                record(work)
                return
            }

            let key = keys.claude
            var text: String?
            switch work.phase {
            case .planning:
                let helpers = preferences.helpers.filter { $0.installed && ($0 != .claude || key != nil) }
                let plan = try await Plan.make(work, helpers: helpers, claudeKey: key)
                guard valid(work) else { return }
                switch plan {
                case .answer(let reply):
                    text = reply
                    work.phase = .done
                case .clarify(let question):
                    text = question
                    work.phase = .waiting
                case .review:
                    guard !work.approved else { throw Notice("The coordinator cannot safely draft this reply.") }
                    if work.channel.hasPrefix("D") && work.user != owner {
                        text = "Please ask in an internal channel where the owner can review the request."
                        work.phase = .done
                    } else {
                        work.phase = .approval
                        text = "May I use the text in this request to draft a reply here? Reply “approve” or “skip”."
                    }
                case .delegate(let steps):
                    guard steps.allSatisfy({ preferences.helpers.contains($0.agent) }) else {
                        throw Notice("Your helper settings changed. Resume to plan again.")
                    }
                    work.steps = steps
                    work.phase = .working
                    work.note("Understudy", "Assigned to " + steps.map { $0.agent.title }.joined(separator: " → "))
                }
            case .working:
                guard let index = work.steps.firstIndex(where: { $0.result == nil }),
                      preferences.helpers.contains(work.steps[index].agent) else {
                    throw Notice("Check the enabled helpers, then resume.")
                }
                let step = work.steps[index]
                let result = try await Plan.run(step, work: work, claudeKey: key)
                guard valid(work) else { return }
                work.steps[index].result = result
                work.note("Understudy", "\(step.agent.title) finished a step.")
                if work.steps.allSatisfy({ $0.result != nil }) { work.phase = .combining }
            case .combining:
                text = try await Plan.finish(work, claudeKey: key)
                work.phase = .done
            default: return
            }
            guard valid(work) else { return }
            if let text {
                let mention = work.phase == .approval && !work.channel.hasPrefix("D") ? owner : nil
                work.delivery = Delivery(text: text, mention: mention)
                work.note(work.phase == .approval ? "Understudy" : work.lead.title, text)
            }
            record(work)
        } catch {
            guard valid(work) else { return }
            if work.phase.needsInput && work.delivery == nil {
                polls[id] = Date().addingTimeInterval(60)
                problem = "Could not check a reply. Mention the app in that thread to continue."
                return
            }
            if let slackError = error as? SlackError, work.delivery == nil, work.checkAttempts < 3 {
                work.checkAttempts += 1
                work.retryDate = Date().addingTimeInterval(Double(max(slackError.retryAfter, 10 * work.checkAttempts)))
            } else if let delivery = work.delivery, delivery.attempts < 3 && !(error is Notice) {
                work.delivery?.attempts += 1
                work.retryDate = Date().addingTimeInterval([10.0, 30, 90][delivery.attempts])
            } else {
                work.previous = work.phase
                work.phase = .failed
                work.retryDate = nil
                work.note("Understudy", error.localizedDescription)
                if let source = work.sources.last {
                    notify(source, "I stopped before I could finish. Ask the Mac owner to check Understudy, then mention the app with “resume”.")
                }
            }
            record(work)
        }
    }
}

// The owner's inbox and conversation are separate from every coworker execution path.
// Only an explicit message from the Mac or the verified owner's bot DM can start a turn.
extension Coordinator {
    func setPersonalSlack(_ on: Bool) {
        inboxJob?.cancel()
        nextFetch = .distantPast
        commit {
            $0.personalSlack = on
            if !on {
                $0.inbox = nil
                $0.inboxSince = nil
            }
        }
        inboxStatus = on ? "Checking Slack" : "Off"
        syncInboxIfDue()
    }

    private func syncInboxIfDue() {
        guard personalSlack, !preferences.owner.isEmpty, ready, inboxJob == nil, Date() >= nextFetch else { return }
        let config = preferences
        let now = Date()
        let cutoff = now.addingTimeInterval(-86400)
        let since = max(cutoff, (archive.inboxSince ?? cutoff).addingTimeInterval(-300))
        nextFetch = now.addingTimeInterval(180)
        inboxStatus = "Checking Slack"
        inboxJob = Task {
            defer { inboxJob = nil }
            do {
                let found = try await SlackInbox.fetch(owner: config.owner, team: config.team, since: since)
                guard personalSlack, !Task.isCancelled, preferences.owner == config.owner,
                      preferences.team == config.team else { return }
                let known = Set(notices.map(\.id))
                let fresh = found.filter { !known.contains($0.id) && $0.date >= since }
                let kept = notices.filter { $0.date > now.addingTimeInterval(-7 * 86400) }
                let latest = Dictionary((kept + fresh).map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
                commit {
                    $0.inbox = Array(latest.values.sorted { $0.date > $1.date }.prefix(150))
                    $0.inboxSince = now
                }
                inboxStatus = "Updated \(now.formatted(date: .omitted, time: .shortened))"
            } catch {
                if !Task.isCancelled { inboxStatus = "Couldn’t check Slack. Check your Codex connection." }
            }
        }
    }

    @discardableResult
    func ask(_ raw: String, source: SlackEvent? = nil, receipt: String? = nil) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ready, !text.isEmpty, text.count <= 12000, !LocalAgent.containsSecret(text) else { return false }
        var turn = OwnerTurn(question: text, lead: preferences.lead)
        turn.source = source
        guard commit({ state in
            if let receipt { state.events = Array((state.events + [receipt]).suffix(4096)) }
            state.conversation = (state.conversation ?? []) + [turn]
        }) else { return false }
        runNextTurn()
        return true
    }

    private func saveTurn(_ turn: OwnerTurn) {
        commit { state in
            if let i = state.conversation?.firstIndex(where: { $0.id == turn.id }) {
                state.conversation?[i] = turn
            }
        }
    }

    func stopTurn() {
        guard var current = conversation.first(where: { $0.answer == nil }) else { return }
        ownerJob?.cancel()
        current.answer = "Stopped."
        current.failed = true
        saveTurn(current)
    }

    private func runNextTurn() {
        guard ready, ownerJob == nil else { return }
        if let turn = conversation.first(where: { $0.answer == nil }) {
            ownerBusy = true
            ownerJob = Task {
                await processTurn(turn)
                ownerJob = nil
                ownerBusy = false
                runNextTurn()
            }
        } else if connection == "Connected", let client,
                  let turn = conversation.first(where: { $0.pending && ($0.nextAttempt ?? .distantPast) <= Date() }) {
            ownerJob = Task {
                defer { ownerJob = nil }
                guard let source = turn.source, let answer = turn.answer, source.user == preferences.owner,
                      source.team == preferences.team, source.channel.hasPrefix("D") else { return }
                var update = turn
                do {
                    if try await client.current(source, bot: preferences.bot) {
                        _ = try await client.post(channel: source.channel, root: source.root, text: answer, id: turn.id)
                    }
                    update.pending = false
                } catch {
                    update.attempts += 1
                    update.pending = update.attempts < 4
                    update.nextAttempt = Date().addingTimeInterval(30)
                    if !update.pending { problem = "I couldn’t send the last reply to your Slack DM." }
                }
                saveTurn(update)
            }
        }
    }

    private func processTurn(_ original: OwnerTurn) async {
        var turn = original
        let lead = preferences.lead
        let enabled = preferences.helpers.filter { $0.installed && ($0 != .claude || keys.claude != nil) }
        let claude = keys.claude
        if turn.lead != lead || turn.steps.contains(where: { !enabled.contains($0.agent) }) {
            turn.lead = lead
            turn.steps = []
            saveTurn(turn)
        }
        var history = [Update]()
        for prior in conversation.prefix(while: { $0.id != turn.id }).suffix(40) where !prior.failed {
            history.append(Update(date: prior.date, author: "You", text: prior.question))
            if let answer = prior.answer {
                history.append(Update(date: prior.date, author: prior.lead.title, text: answer))
            }
        }
        history.append(Update(date: turn.date, author: "You", text: turn.question))
        do {
            if let source = turn.source {
                guard let client, source.team == preferences.team, source.user == preferences.owner,
                      source.channel.hasPrefix("D"), try await client.current(source, bot: preferences.bot) else {
                    throw Notice("I couldn’t confirm that message in Slack.")
                }
            }
            if turn.steps.isEmpty {
                let result = try await OwnerPlan.make(history: history, work: items,
                                                      notices: personalSlack ? notices : [],
                                                      lead: lead, helpers: enabled, claudeKey: claude)
                try Task.checkCancellation()
                switch result {
                case .talk(let text): turn.answer = text
                case .delegate(let steps):
                    turn.steps = steps
                    saveTurn(turn)
                case .command(let verb, let target):
                    guard let work = item(target) else { throw Notice("I can’t find that request.") }
                    switch verb {
                    case "resume": resume(target)
                    case "pause": pause(target)
                    case "cancel": cancel(target)
                    default: throw Notice("I couldn’t apply that action.")
                    }
                    turn.answer = "\(work.heading)\n\(item(target)?.phase.rawValue ?? work.phase.rawValue)"
                }
            }
            while let i = turn.steps.firstIndex(where: { $0.result == nil }) {
                try Task.checkCancellation()
                let result = try await OwnerPlan.run(step: turn.steps[i], history: history,
                                                     completed: Array(turn.steps.prefix(i)), claudeKey: claude)
                try Task.checkCancellation()
                turn.steps[i].result = result
                saveTurn(turn)
            }
            if turn.answer == nil {
                turn.answer = try await OwnerPlan.finish(history: history, completed: turn.steps,
                                                         lead: lead, claudeKey: claude)
            }
        } catch {
            guard !Task.isCancelled else { return }
            turn.answer = (error as? LocalAgent.Failure)?.errorDescription ?? "I couldn’t finish that request. Try again."
            turn.failed = true
        }
        guard !Task.isCancelled else { return }
        turn.pending = turn.source != nil
        saveTurn(turn)
        if !turn.failed && turn.question.lowercased().contains(#/slack|mentions?|dm[s]?|missed|catch me up|needs? me/#) {
            commit { $0.caughtUp = turn.date }
        }
    }
}
