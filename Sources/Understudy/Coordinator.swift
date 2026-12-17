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
    var conversation: [OwnerTurn] { archive.conversation ?? [] }
    var notices: [InboxNotice] { archive.inbox ?? [] }
    var personalSlack: Bool { archive.personalSlack == true }
    @Published private(set) var agentChecks: [LocalAgent: AgentCheck] = [:]
    @Published private(set) var setupStatus: String?
    @Published private(set) var ownerName: String?
    private var ownerJob: Task<Void, Never>?
    private var inboxJob: Task<Void, Never>?
    private var nextFetch = Date.distantPast
    private let store = Storage()
    private let desktop = DesktopLink()
    private var keys = Keys()
    private var ready = false
    private var client: SlackClient?
    private var listener: Task<Void, Never>?
    private var clock: Task<Void, Never>?
    private var jobs: [UUID: Task<Void, Never>] = [:]
    private var polls: [UUID: Date] = [:]

    // Offline CLI inventory. Setup checks each agent with a real turn.
    static func installedAgents(hasClaudeKey: Bool) -> [LocalAgent] {
        LocalAgent.allCases.filter { agent in
            guard agent.installed else { return false }
            switch agent {
            case .codex:
                let files = FileManager.default
                return files.isReadableFile(atPath: files.homeDirectoryForCurrentUser.appending(path: ".codex/auth.json").path)
            case .claude: return hasClaudeKey
            case .agy: return true
            }
        }
    }

    init(start: Bool = true) {
        do {
            (keys, archive) = try store.load()
            ready = true
            hasClaudeKey = keys.claude != nil
            if start {
                reconnect()
                do {
                    try desktop.start { [weak self] command in
                        guard let self else { return "Unavailable" }
                        return await self.desktopRequest(command)
                    }
                } catch { problem = "Codex desktop cannot reach Understudy. Check the app folder and restart." }
            }
        } catch {
            problem = (error as? Notice)?.errorDescription ?? "Could not open the saved requests. Reopen Understudy."
        }
    }

    func connect(owner: String, botToken: String, appToken: String, claudeKey: String,
                 start: Bool = true, coordinator: LocalAgent? = nil, helpers: Set<LocalAgent>? = nil,
                 personalSlack: Bool = false) async throws {
        guard ready else { throw Notice(problem ?? "Reopen Understudy.") }
        var user = owner.trimmingCharacters(in: .whitespacesAndNewlines)
        var next = keys
        if !botToken.isEmpty { next.bot = botToken.trimmingCharacters(in: .whitespacesAndNewlines) }
        if !appToken.isEmpty { next.app = appToken.trimmingCharacters(in: .whitespacesAndNewlines) }
        if !claudeKey.isEmpty { next.claude = claudeKey.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard next.bot.hasPrefix("xoxb-"), next.app.hasPrefix("xapp-") else {
            throw Notice("Enter the Slack bot and app tokens.")
        }
        let slack = SlackClient(botToken: next.bot, appToken: next.app)
        let account = try await slack.identity()
        if user.isEmpty {
            let signedIn = try await SlackInbox.identity()
            guard signedIn.team == account.team else { throw Notice("Sign in to the same Slack workspace in Codex.") }
            user = signedIn.owner
        }
        guard try await slack.member(user, team: account.team) else {
            throw Notice("Choose a full member account in this Slack workspace.")
        }
        // Never rebind saved work to a different account.
        let firstConnection = preferences.bot.isEmpty && preferences.team.isEmpty && preferences.owner.isEmpty
            && archive.items.isEmpty && notices.isEmpty && conversation.allSatisfy { $0.source == nil }
        guard firstConnection || (preferences.team == account.team && preferences.owner == user &&
                                  preferences.bot == account.bot) else {
            throw Notice("Saved requests belong to a different owner or Slack app. Use the original account.")
        }
        var settings = preferences
        if firstConnection {
            if agentChecks.isEmpty || next.claude != keys.claude {
                await checkAgents(claudeKey: next.claude)
            }
            let available = readyAgents
            if let coordinator { settings.lead = coordinator }
            else if !available.contains(settings.lead), let first = available.first { settings.lead = first }
            guard available.contains(settings.lead) else {
                throw Notice("Install and sign in to the coordinator on this Mac. Claude Code needs an API key.")
            }
            if let helpers { settings.helpers = helpers }
            guard settings.helpers.isSubset(of: available) else {
                throw Notice("Check that each enabled subagent is ready.")
            }
            if personalSlack && !available.contains(.codex) {
                throw Notice("Sign in to Codex and connect Slack there before enabling personal Slack updates.")
            }
        }
        settings.owner = user
        settings.team = account.team
        settings.bot = account.bot
        settings.name = account.name
        try next.save()
        keys = next
        hasClaudeKey = next.claude != nil
        guard commit({
            $0.preferences = settings
            if firstConnection && personalSlack { $0.personalSlack = true }
        }) else { throw Notice("Could not save the connection.") }
        if start { reconnect() }
    }

    func chooseCoordinator(_ agent: LocalAgent) {
        guard agent != preferences.lead else { return }
        setAgents(lead: agent, helpers: preferences.helpers)
    }

    func setHelper(_ agent: LocalAgent, enabled: Bool) {
        guard enabled != preferences.helpers.contains(agent) else { return }
        var helpers = preferences.helpers
        if enabled { helpers.insert(agent) } else { helpers.remove(agent) }
        setAgents(lead: preferences.lead, helpers: helpers)
    }

    private func setAgents(lead: LocalAgent, helpers: Set<LocalAgent>) {
        guard setupStatus == nil, !checking,
              lead == preferences.lead || agentChecks[lead] == .ready,
              helpers.subtracting(preferences.helpers).isSubset(of: readyAgents) else { return }
        if preferences.lead != lead || !preferences.helpers.isSubset(of: helpers) {
            ownerJob?.cancel()
        }
        for work in items where !work.phase.closed && work.phase != .paused {
            if lead != work.lead || work.steps.contains(where: { !helpers.contains($0.agent) }) {
                pause(work.id)
            }
        }
        commit {
            $0.preferences.lead = lead
            $0.preferences.helpers = helpers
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
        if personalSlack { inboxStatus = "Waiting for Slack" }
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
        if state == "Connected" {
            if personalSlack { nextFetch = .distantPast }
            tick()
        }
    }

    // Save the task and its Slack receipt together before acknowledging a socket event.
    @discardableResult
    private func commit(_ change: (inout Archive) -> Void) -> Bool {
        guard ready else { return false }
        var next = archive
        change(&next)
        do {
            try store.save(next)
            archive = next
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
        if !work.phase.closed && !work.phase.needsInput && work.phase != .desktop &&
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
        work.delivery = Delivery(text: work.startedAt == nil ? "I stopped this request." : work.unknownResult)
        replace(work)
    }

    private func notify(_ event: SlackEvent, _ message: String) {
        guard let client else { return }
        Task {
            do {
                if event.channel.hasPrefix("D") {
                    _ = try await client.post(channel: event.channel, root: event.replyThread, text: message, id: UUID())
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
        let pendingReview = thread.contains { $0.phase == .approval }
        let decision = text.lowercased().replacing(#/[.!]+$/#, with: "")
        if pendingReview && ["approve", "go ahead", "skip", "decline"].contains(decision) {
            let open = thread.filter { $0.phase == .approval && !$0.cursor.isEmpty && event.ts > $0.cursor }
            if event.user == preferences.owner, open.count == 1, var work = open.first, work.delivery == nil {
                if ["skip", "decline"].contains(decision) { cancel(work.id) }
                else if work.approvalQuestion != nil {
                    work.decision = event
                    work.phase = .queued
                    replace(work, event: receipt)
                    return ready
                } else { notify(event, "This older prompt can’t authorize an action. Please start a new request.") }
            } else { notify(event, "Only the owner can answer an open approval in this thread.") }
            return commit { $0.events = Array(($0.events + [receipt]).suffix(4096)) }
        }
        if pendingReview && event.user == preferences.owner {
            notify(event, "Reply “go ahead” for this request, or “skip” to stop.")
            return true
        }
        if let open = thread.first(where: { $0.phase == .desktop }),
           event.user == preferences.owner || event.user == open.user {
            if ["skip", "decline", "stop"].contains(decision) { cancel(open.id) }
            else {
                pause(open.id)
                notify(event, "I paused the earlier task because the request changed. Cancel \(open.code) and mention me with the new request.")
            }
            return commit { $0.events = Array(($0.events + [receipt]).suffix(4096)) }
        }
        var prior = thread.first { $0.user == event.user && $0.phase != .canceled }
        // Top-level Slack DMs have different timestamps for every message.
        // Continue only a conversation with the same verified coworker, never a channel or owner turn.
        if prior == nil, event.replyThread == nil,
           let recent = items.first(where: { $0.channel == event.channel && $0.user == event.user &&
               $0.team == event.team && $0.sources.last?.replyThread == nil && !$0.sources.isEmpty }),
           recent.delivery == nil, recent.phase == .waiting || recent.phase == .done,
           !recent.approved && !recent.history.contains(where: { $0.author == "Understudy" && $0.text.contains("approve") }) {
            prior = recent
        }
        if let current = thread.first(where: { !$0.phase.closed }), current.user != event.user {
            notify(event, "Start a new thread for your own request.")
            return true
        }
        if let prior, prior.phase == .approval || prior.phase == .paused || prior.delivery != nil ||
            (prior.decision != nil && !prior.phase.closed) {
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
        work.invitation = nil
        work.desktopTask = nil
        work.decision = nil
        work.startedAt = nil
        work.claim = nil
        work.wake = nil
        if event.replyThread == nil, work.sources.count >= 6 {
            work.sources = Array(work.sources.suffix(5))
            if let oldest = work.history.indices.filter({ work.history[$0].author == "Requester" }).suffix(5).first {
                work.history = Array(work.history[oldest...])
            }
        }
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
            if work.phase == .desktop { return (Double(work.cursor) ?? 0) + 3600 <= now.timeIntervalSince1970 }
            if work.phase == .scheduled { return (work.wake ?? .distantPast) <= now }
            // Direct replies arrive over Socket Mode. Only channels require polling.
            return work.phase.needsInput && !work.channel.hasPrefix("D") && (polls[work.id] ?? .distantPast) <= now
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

    private var canUseCodex: Bool {
        preferences.lead == .codex || usableHelpers.contains(.codex)
    }

    // A saved draft approval, a coworker's message and text produced by a
    // model can never authorize an account change. Check Slack again here.
    private func verifiedAction(_ work: Work, client: SlackClient) async throws -> Bool {
        let owner = preferences.owner, bot = preferences.bot
        guard canUseCodex, work.team == preferences.team, !work.channel.hasPrefix("D"),
              let source = work.sources.last, let question = work.approvalQuestion,
              work.sources.allSatisfy({ $0.user == work.user && $0.root == work.root && $0.channel == work.channel &&
                  $0.team == work.team && $0.ts <= work.cursor }),
              let stamp = Double(work.cursor), stamp + 3600 > Date().timeIntervalSince1970 else { return false }
        if let proposal = work.invitation {
            guard work.desktopTask == nil, work.user != owner,
                  Invitation.matches(proposal.teamName, access: proposal.access, sources: work.sources) else { return false }
        } else {
            guard let task = work.desktopTask, DesktopTask.validScope(task.scope) else { return false }
            if work.user == owner && work.decision == nil {
                guard work.cursor == source.ts, try await client.stillCurrent(source, requester: owner, bot: bot, direct: true)
                else { return false }
                return valid(work)
            }
        }
        guard let decision = work.decision, source.ts < work.cursor,
              decision.user == owner, decision.channel == work.channel, decision.root == work.root,
              decision.team == work.team, decision.ts > work.cursor,
              ["approve", "go ahead"].contains(decision.text.lowercased().replacing(#/[.!]+$/#, with: "")),
              try await client.verifiedPrompt(work, bot: bot, owner: owner, question: question),
              try await client.verifiedReply(decision, bot: bot),
              try await client.stillCurrent(decision, requester: work.user, bot: bot, direct: false)
        else { return false }
        return valid(work)
    }

    private func advance(_ original: Work, client: SlackClient) async {
        var work = original
        let id = work.id
        let owner = preferences.owner
        let bot = preferences.bot
        do {
            if work.phase == .desktop, work.delivery == nil {
                work.phase = .canceled
                let reply = work.startedAt == nil ? "The request expired before Codex desktop picked it up." : work.unknownResult
                work.delivery = Delivery(text: reply)
                work.note("Understudy", reply)
                replace(work)
                return
            }
            if work.phase.needsInput && work.delivery == nil {
                if work.phase == .approval {
                    guard work.approvalQuestion != nil else {
                        work.phase = .paused
                        work.previous = .queued
                        work.note("Understudy", "The older draft prompt cannot authorize a service action.")
                        record(work)
                        return
                    }
                    if (Double(work.cursor) ?? 0) + 3600 <= Date().timeIntervalSince1970 {
                        work.phase = .canceled
                        work.delivery = Delivery(text: "The request expired. I didn’t make any changes.")
                        record(work)
                        return
                    }
                }
                let waiting = archive.items.filter { $0.phase.needsInput }.count
                polls[id] = Date().addingTimeInterval(max(12, Double(waiting) * 4))
                let respondent = work.phase == .approval ? owner : work.user
                let answer = try await client.reply(team: work.team, channel: work.channel, root: work.root,
                                                    after: work.cursor, user: respondent, bot: bot,
                                                    ignoring: Set(archive.events), forApproval: work.phase == .approval)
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
                guard work.phase != .approval || work.approvalQuestion != nil else {
                    throw Notice("This draft prompt expired. Please start a new request.")
                }
                let ts = try await client.post(channel: work.channel, root: work.sources.last?.replyThread, text: delivery.text,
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
                if work.decision != nil {
                    if work.startedAt != nil {
                        text = work.unknownResult
                    } else if try await verifiedAction(work, client: client) {
                        work.approved = true
                        work.phase = .desktop
                        work.note("Understudy", "The owner approved one task for Codex desktop.")
                        break
                    } else {
                        text = "I couldn’t verify the approval. I didn’t make any changes."
                    }
                    work.phase = .done
                    break
                }
                let helpers = usableHelpers
                var plan = try await Plan.make(work, helpers: helpers, claudeKey: key)
                if case .invite(let name, let access) = plan, work.user == owner {
                    plan = .desktop("Check the requested Clerky invitation for \(name) with \(access.label) access")
                }
                guard valid(work) else { return }
                switch plan {
                case .answer(let reply):
                    text = reply
                    work.phase = .done
                case .clarify(let question):
                    text = question
                    work.phase = .waiting
                case .status(let issue):
                    work.phase = .done
                    if canUseCodex, let result = try? await SlackInbox.issueStatus(issue, owner: owner, team: work.team) {
                        text = result
                    } else {
                        text = "I couldn’t verify a shareable status for that ticket."
                    }
                case .clerkyHelp:
                    work.phase = .done
                    text = await Invitation.help()
                case .desktop(let scope):
                    work.phase = .done
                    if work.channel.hasPrefix("D") {
                        text = "Mention me in an internal channel so I can check this with the account owner."
                    } else if !canUseCodex {
                        text = "The Mac owner needs to enable Codex for this task."
                    } else {
                        let task = DesktopTask(scope: scope)
                        work.desktopTask = task
                        if work.user == owner, try await verifiedAction(work, client: client) {
                            work.phase = .desktop
                            work.approved = true
                            work.note("Understudy", "The owner requested a desktop task.")
                        } else {
                            work.phase = .approval
                            text = task.question
                        }
                    }
                case .invite(let name, let access):
                    work.phase = .done
                    if work.channel.hasPrefix("D") {
                        text = "Ask in an internal channel so the account owner can approve the invite there."
                    } else if !canUseCodex {
                        text = "The Mac owner needs to enable Codex for this task."
                    } else if let recipient = try? await SlackInbox.memberEmail(work.user, owner: owner, team: work.team) {
                        let proposal = Invitation(teamName: name, access: access, recipient: recipient)
                        work.invitation = proposal
                        work.phase = .approval
                        text = proposal.question
                    } else {
                        text = "I couldn’t verify your work email from Slack. I didn’t send an invite."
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
            if ready, work.phase == .desktop, let source = work.decision ?? work.sources.last {
                notify(source, "Ready on your Mac. Ask Codex desktop to pick up Understudy task \(work.code).")
            }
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
                    notify(source, "I couldn’t finish this. Mention me again with “resume” to retry.")
                }
            }
            record(work)
        }
    }
}

// The owner's inbox and conversation are separate from every coworker execution path.
// Only an explicit message from the verified owner's bot DM can start a turn.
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
                if !Task.isCancelled { inboxStatus = (error as? LocalizedError)?.errorDescription ?? "Check your Codex connection." }
            }
        }
    }

    @discardableResult
    private func ask(_ raw: String, source: SlackEvent, receipt: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ready, !text.isEmpty, text.count <= 12000, !LocalAgent.containsSecret(text) else { return false }
        var turn = OwnerTurn(question: text, lead: preferences.lead)
        turn.source = source
        guard commit({ state in
            state.events = Array((state.events + [receipt]).suffix(4096))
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

    private func runNextTurn() {
        guard ready, ownerJob == nil, connection == "Connected", let client,
              let turn = conversation.first(where: { $0.source != nil && ($0.pending || $0.answer == nil) }),
              (turn.nextAttempt ?? .distantPast) <= Date() else { return }
        ownerJob = Task {
            defer { ownerJob = nil; runNextTurn() }
            if turn.pending {
                var update = turn
                guard let source = turn.source, let answer = turn.answer, source.user == preferences.owner,
                      source.team == preferences.team, source.channel.hasPrefix("D") else {
                    update.pending = false
                    update.failed = true
                    if update.answer == nil { update.answer = "Could not verify this message." }
                    saveTurn(update)
                    return
                }
                do {
                    if try await client.current(source, bot: preferences.bot) {
                        _ = try await client.post(channel: source.channel, root: source.replyThread, text: answer, id: turn.id)
                    }
                    update.pending = false
                } catch {
                    update.attempts += 1
                    update.pending = update.attempts < 4
                    update.nextAttempt = Date().addingTimeInterval(30)
                    if !update.pending { problem = "I couldn’t send the last reply to your Slack DM." }
                }
                saveTurn(update)
            } else {
                await processTurn(turn)
            }
        }
    }

    private func processTurn(_ original: OwnerTurn) async {
        var turn = original
        let lead = preferences.lead
        let enabled = usableHelpers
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
            if let slack = error as? SlackError, turn.attempts < 3 {
                turn.attempts += 1
                turn.nextAttempt = Date().addingTimeInterval(Double(max(slack.retryAfter, 10)))
                saveTurn(turn)
                return
            }
            turn.answer = (error as? LocalAgent.Failure)?.errorDescription ?? "I couldn’t finish that request. Try again."
            turn.failed = true
        }
        guard !Task.isCancelled else { return }
        turn.attempts = 0
        turn.nextAttempt = nil
        turn.pending = turn.source != nil
        saveTurn(turn)
    }
}

extension Coordinator {
    var checking: Bool { agentChecks.isEmpty || agentChecks.values.contains(.checking) }
    var readyAgents: [LocalAgent] { LocalAgent.allCases.filter { agentChecks[$0] == .ready } }
    // Before the first Slack connection, use a ready default only when the current
    // choice cannot run. A connected workspace never changes coordinators on its own.
    private func selectInitialCoordinator() {
        guard preferences.bot.isEmpty, agentChecks[preferences.lead] != .ready,
              let first = readyAgents.first else { return }
        chooseCoordinator(first)
    }

    var setupIssue: String? {
        guard !checking else { return nil }
        if readyAgents.isEmpty { return "Sign in to one agent, then check again." }
        if agentChecks[preferences.lead] != .ready { return "Choose a ready coordinator." }
        if !preferences.helpers.isSubset(of: readyAgents) {
            return "Turn off unavailable subagents or check them again."
        }
        return nil
    }

    private var usableHelpers: Set<LocalAgent> {
        preferences.helpers.filter { agent in
            if let result = agentChecks[agent], result != .checking { return result == .ready }
            return agent.installed && (agent != .claude || keys.claude != nil)
        }
    }

    func checkAgents(claudeKey: String? = nil) async {
        guard ready, !agentChecks.values.contains(.checking) else { return }
        let key = claudeKey ?? keys.claude
        agentChecks = Dictionary(uniqueKeysWithValues: LocalAgent.allCases.map { ($0, .checking) })
        await withTaskGroup(of: (LocalAgent, AgentCheck).self) { group in
            for agent in LocalAgent.allCases {
                let ownKey = agent == .claude ? key : nil
                group.addTask {
                    return (agent, await AgentCheck.check(agent, claudeKey: ownKey))
                }
            }
            for await (agent, result) in group { agentChecks[agent] = result }
        }
    }

    func refreshSetup() async {
        guard ready, !agentChecks.values.contains(.checking), setupStatus == nil else { return }
        async let checks: Void = checkAgents()
        if let client, !preferences.owner.isEmpty {
            ownerName = try? await client.displayName(preferences.owner, team: preferences.team)
        }
        await checks
        selectInitialCoordinator()
    }

    func saveClaude(_ key: String) async throws {
        guard ready, !checking, !key.isEmpty else { throw Notice("Wait for the agent checks to finish.") }
        agentChecks[.claude] = .checking
        let check = await AgentCheck.check(.claude, claudeKey: key)
        agentChecks[.claude] = check
        guard check == .ready else {
            if keys.claude != nil { agentChecks[.claude] = await AgentCheck.check(.claude, claudeKey: keys.claude) }
            throw Notice("Claude did not respond. Check the key and your connection.")
        }
        var next = keys
        next.claude = key
        try next.save()
        keys = next
        hasClaudeKey = true
        selectInitialCoordinator()
    }

    func setUpSlack(clientID: String) async {
        guard ready, preferences.bot.isEmpty, setupStatus == nil, !checking, setupIssue == nil else { return }
        let roles = preferences
        setupStatus = "Checking Slack"
        problem = nil
        defer { setupStatus = nil }
        do {
            // Optional account hint. The native Slack grant is authoritative even
            // without Codex. No search, inbox permission or admin request here.
            let account = readyAgents.contains(.codex) ? try? await SlackInbox.identity() : nil
            setupStatus = "Waiting for Slack"
            let grant = try await SlackSignIn.authorize(clientID: clientID, team: account?.team)
            guard preferences.bot.isEmpty else { return }
            setupStatus = "Connecting your agent"
            let result = try await SlackInstaller.install(token: grant, expectedOwner: account?.owner,
                                                         expectedTeam: account?.team, existingBot: nil)
            try await connect(owner: result.owner, botToken: result.bot, appToken: result.app,
                              claudeKey: "", coordinator: roles.lead, helpers: roles.helpers)
            SlackInstaller.finish(owner: preferences.owner, team: preferences.team)
            ownerName = try? await client?.displayName(preferences.owner, team: preferences.team)
        } catch {
            problem = (error as? LocalizedError)?.errorDescription ?? "Couldn’t connect Slack. Try again."
        }
    }
}

// This interface trusts the local Mac user. It never runs a command from Slack.
// The signed CLI can return a result only for a task that was claimed on this Mac.
private extension Coordinator {
    func desktopRequest(_ command: String) async -> String {
        guard ready else { return "Unavailable" }
        let parts = command.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        let words = parts[0].split(separator: " ").map(String.init)
        if words == ["status"] {
            let states = items.prefix(20).map {
                let state = $0.phase == .desktop && $0.startedAt != nil ? "Picked up" : $0.phase.rawValue
                return "\($0.code)  \(state)" + ($0.delivery == nil ? "" : "  Sending reply")
            }
            return (["\(connection) · \(preferences.lead.title)"] + states).joined(separator: "\n")
        }
        guard let client, connection == "Connected" else { return "Unavailable" }
        if words.first == "next", words.count <= 2 {
            let pending = items.filter {
                $0.phase == .desktop && $0.startedAt == nil &&
                (words.count == 1 || $0.code == words[1].uppercased())
            }
            guard !pending.isEmpty else { return "No approved tasks" }
            for work in pending.reversed() {
                guard !Task.isCancelled else { break }
                if items.filter({ $0.code == work.code }).count == 1,
                   let response = await claim(work, client: client) { return response }
            }
            return "Unavailable"
        }
        guard words.count >= 3, let task = items.first(where: { $0.code == words[1].uppercased() }),
              items.filter({ $0.code == task.code }).count == 1,
              task.phase == .desktop, task.claim?.uuidString == words[2], task.startedAt != nil,
              task.approved, task.delivery == nil else { return "Invalid request" }
        guard await validatedFields(task, client: client) != nil else { return "Stop" }
        if words.count == 3, words[0] == "check" { return "Approved" }
        let text: String
        if words.count == 4, words[0] == "result", let invitation = task.invitation,
           let outcome = Invitation.Result(rawValue: words[3]) {
            text = outcome.reply(for: invitation)
        } else if words.count == 3, words[0] == "answer", task.desktopTask != nil, parts.count == 2 {
            let reply = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !reply.isEmpty, reply.utf8.count <= 3000, !LocalAgent.containsSecret(reply),
                  !reply.contains(#/<[@!#]|\b[UW][A-Z0-9]{8,15}\b|[\p{Cf}]/#) else { return "Invalid request" }
            text = reply
        } else { return "Invalid request" }
        var work = task
        work.phase = .done
        work.claim = nil
        work.delivery = Delivery(text: text)
        work.note("Understudy", text)
        replace(work)
        return ready ? "Result saved for the original thread" : "Unavailable"
    }

    // Re-read source messages, owner decision and account bindings on pickup,
    // just before a change and before accepting a result for delivery.
    func validatedFields(_ task: Work, client: SlackClient) async -> [String: String]? {
        do {
            guard valid(task), task.approved, task.phase == .desktop, task.delivery == nil,
                  let last = task.sources.last, let timestamp = Double(task.cursor) else { return nil }
            let owner = preferences.owner
            var fields = ["code": task.code, "workspace": task.team, "channel": task.channel, "thread": task.root,
                          "request": last.ts, "requester": task.user, "owner": owner,
                          "expiresAt": Date(timeIntervalSince1970: timestamp + 3600).ISO8601Format()]
            if let proposal = task.invitation {
                let pair = try await SlackInbox.invitationEmails(task.user, owner: owner, team: task.team)
                guard pair.requester == proposal.recipient, pair.owner != pair.requester else { return nil }
                fields["operation"] = "Clerky invitation"
                fields["account"] = pair.owner
                fields["recipient"] = pair.requester
                fields["team"] = proposal.teamName
                fields["permissions"] = proposal.access.label
            } else if let request = task.desktopTask {
                fields["operation"] = "Review the original Slack request in Codex desktop"
                fields["proposedScope"] = request.scope
            } else { return nil }
            fields["decision"] = task.decision?.ts
            for source in task.sources {
                guard try await client.current(source, bot: preferences.bot) else { return nil }
            }
            guard try await verifiedAction(task, client: client),
                  valid(task), item(task.id)?.phase == .desktop, connection == "Connected",
                  timestamp + 3600 > Date().timeIntervalSince1970 else { return nil }
            return fields
        } catch { return nil }
    }

    func claim(_ task: Work, client: SlackClient) async -> String? {
        guard task.startedAt == nil, task.claim == nil,
              var fields = await validatedFields(task, client: client) else { return nil }
        let key = UUID()
        fields["claim"] = key.uuidString
        guard let response = try? JSONEncoder().encode(fields), response.count <= 4096 else { return nil }
        var work = task
        work.startedAt = Date()
        work.claim = key
        work.note("Understudy", "Codex desktop picked up the task.")
        replace(work)
        return ready ? String(decoding: response, as: UTF8.self) : nil
    }
}
