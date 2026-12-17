import Foundation

/// Fixed inputs for one account change. The worker never sees the thread,
/// the planner's free text, the owner's inbox or an arbitrary destination.
struct Invitation: Codable, Sendable {
    enum Access: String, Codable, Sendable {
        case read, write, admin

        var label: String {
            switch self {
            case .read: "read only"
            case .write: "read and write"
            case .admin: "read, write and admin"
            }
        }

        var effect: String {
            switch self {
            case .read: "This lets them see the team’s documents."
            case .write: "This lets them see and start documents."
            case .admin: "This also lets them manage settings and invite other people."
            }
        }
    }

    let teamName: String
    let access: Access
    let recipient: String

    static let question = "Which Clerky team do you need access to, and what level do you need (read only, read and write, or admin)?"
    static let unknown = "I couldn’t verify the invite. Please check Clerky before trying again."

    static func validEmail(_ value: String) -> Bool {
        value.utf8.count <= 254 && !value.contains("..") && !LocalAgent.containsSecret(value) &&
        value.wholeMatch(of: #/[A-Za-z0-9][A-Za-z0-9._+-]{0,63}@[A-Za-z0-9][A-Za-z0-9.-]*\.[A-Za-z]{2,24}/#) != nil
    }

    static func matches(_ name: String, access: Access, sources: [SlackEvent]) -> Bool {
        guard name.wholeMatch(of: #/[a-zA-Z0-9][a-zA-Z0-9 .,&'()-]{0,63}/#) != nil,
              !LocalAgent.containsSecret(name), !name.contains("  "), !name.hasSuffix(" "),
              sources.contains(where: { $0.text.localizedCaseInsensitiveContains(name) }) else { return false }
        let request = sources.map { $0.text.lowercased() }.joined(separator: " ")
        guard request.contains(#/\bclerky\b/#), request.contains(#/\b(?:invite|add|join|access|grant)\b/#) else { return false }
        switch access {
        case .read: return request.contains(#/\b(?:read|view|viewer)\b/#)
        case .write: return request.contains(#/\b(?:write|edit|editor)\b/#)
        case .admin: return request.contains(#/\b(?:admin|administrator)\b/#)
        }
    }

    var question: String {
        "Invite the requester to the “\(teamName)” team in Clerky with \(access.label) access using their Slack work email? \(access.effect)\nReply “go ahead” or “skip” here within one hour."
    }

    enum Result: String {
        case pending, existing, signIn, blocked, uncertain

        func reply(for invitation: Invitation) -> String {
            switch self {
            case .pending:
                return "I confirmed your Clerky invite is pending with \(invitation.access.label) access. Check your work email to accept it."
            case .existing:
                return "Clerky already lists you as a member or has an invite pending. I didn’t send another."
            case .signIn:
                return "The account owner needs to sign in to Clerky on the Mac. I didn’t send an invite."
            case .blocked:
                return "I couldn’t confirm the account, team or permissions in Clerky. I didn’t send an invite."
            case .uncertain:
                return Invitation.unknown
            }
        }
    }
}

extension Invitation {
    // Public help needs no access to anyone’s account. No Slack text, cookies
    // or sign-in data goes to the documentation site.
    static func help() async -> String {
        let link = "https://help.clerky.com/article/2612-how-do-i-add-a-collaborator"
        let fallback = "Here’s Clerky’s guide to inviting a collaborator.\n\(link)"
        guard let url = URL(string: link) else { return fallback }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        guard let (data, response) = try? await session.data(for: URLRequest(url: url, timeoutInterval: 12)),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count < 1_000_000,
              let article = String(data: data, encoding: .utf8) else { return fallback }
        let words = article.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        guard words.contains("Read and Write are already selected"), words.contains("admin access, select Admin") else {
            return fallback
        }
        return "Clerky selects read and write by default. Admin is optional. To invite someone, open Teams, select your team and choose Add Collaborator.\n\(link)"
    }
}
