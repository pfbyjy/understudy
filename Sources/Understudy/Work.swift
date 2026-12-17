import Foundation

enum Phase: String, Codable, CaseIterable {
    case queued = "Queued", planning = "Planning", working = "Working", combining = "Reviewing"
    case waiting = "Needs a reply", approval = "Needs approval", scheduled = "Scheduled"
    case paused = "Paused", failed = "Stopped", done = "Done", canceled = "Canceled"

    var active: Bool { [.queued, .planning, .working, .combining].contains(self) }
    var closed: Bool { self == .done || self == .canceled }
    var needsInput: Bool { self == .waiting || self == .approval }
}

struct Update: Identifiable, Codable {
    var id = UUID()
    var date = Date()
    var author: String
    var text: String
}

struct Step: Codable {
    let agent: LocalAgent
    let task: String
    var result: String?
}

struct Delivery: Codable {
    var id = UUID()
    let text: String
    var mention: String?
    var attempts = 0
}

struct Work: Identifiable, Codable {
    var id = UUID()
    var code: String { String(id.uuidString.prefix(8)) }
    var updated = Date()
    var phase = Phase.queued
    var previous: Phase?
    var sources: [SlackEvent] = []
    var retryDate: Date?
    var checkAttempts = 0
    let team: String
    let channel: String
    let root: String
    let user: String
    let title: String
    // Older requests stored a clipped title. The complete first message remains in the thread.
    var heading: String {
        let text = (sources.first?.text ?? title).trimmingCharacters(in: .whitespacesAndNewlines)
        if let boundary = text.range(of: #"[.!?](?:\s|$)|\n"#, options: .regularExpression) {
            let first = text[...boundary.lowerBound]
            if (10...85).contains(first.count) { return String(first).trimmingCharacters(in: .newlines) }
        }
        guard text.count > 85 else { return text }
        let prefix = text.prefix(84)
        if let end = prefix.lastIndex(where: \.isWhitespace), prefix[..<end].count >= 35 {
            return String(prefix[..<end]) + "…"
        }
        return String(prefix) + "…"
    }
    var requesterName: String?
    var lead: LocalAgent
    var history: [Update] = []
    var steps: [Step] = []
    var cursor = ""
    var delivery: Delivery?
    var wake: Date?
    var revision = 0
    var approved = false
    // Old approvals covered drafts only. A service operation also needs its
    // exact proposal and the owner's later message from this same thread.
    var invitation: Invitation?
    var decision: SlackEvent?
    var startedAt: Date?
    mutating func note(_ author: String, _ text: String) {
        history.append(Update(author: author, text: text))
        updated = Date()
    }
}

struct Preferences: Codable {
    var owner = ""
    var team = ""
    var bot = ""
    var name = ""
    var slackLink: URL? {
        guard !team.isEmpty, !bot.isEmpty else { return nil }
        return URL(string: "slack://user?team=\(team)&id=\(bot)")
    }
    var lead = LocalAgent.codex
    var helpers: Set<LocalAgent> = []
}

struct Archive: Codable {
    var preferences = Preferences()
    var items: [Work] = []
    var events: [String] = []
    var conversation: [OwnerTurn]?
    var inbox: [InboxNotice]?
    var inboxSince: Date?
    var personalSlack: Bool?
}

struct OwnerTurn: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    let question: String
    var lead: LocalAgent
    var steps: [Step] = []
    var answer: String?
    var failed = false
    var source: SlackEvent?
    var pending = false
    var nextAttempt: Date?
    var attempts = 0
}
