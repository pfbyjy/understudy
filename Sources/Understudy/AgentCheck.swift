import Foundation

enum AgentCheck: Equatable, Sendable {
    case checking, ready, notInstalled, needsSignIn, needsKey, timedOut, unavailable, failed

    var label: String {
        switch self {
        case .checking: return "Checking…"
        case .ready: return "Ready"
        case .notInstalled: return "Not installed"
        case .needsSignIn: return "Sign in first"
        case .needsKey: return "API key needed"
        case .timedOut: return "Timed out"
        case .unavailable: return "Check sign-in or connection"
        case .failed: return "Couldn’t verify reply"
        }
    }

    // One restricted turn per check. The caller owns scheduling and cancellation.
    // Never pass user content or expose model output, process errors or credentials.
    static func check(_ agent: LocalAgent, claudeKey: String?) async -> AgentCheck {
        guard agent.installed else { return .notInstalled }
        let files = FileManager.default
        let home = files.homeDirectoryForCurrentUser
        let key = agent == .claude ? claudeKey?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        switch agent {
        case .codex:
            guard files.isReadableFile(atPath: home.appending(path: ".codex/auth.json").path) else {
                return .needsSignIn
            }
        case .agy:
            guard files.isReadableFile(atPath: home.appending(path: "Library/Keychains/login.keychain-db").path) else {
                return .needsSignIn
            }
        case .claude:
            guard key?.isEmpty == false else { return .needsKey }
        }

        do {
            let reply = try await agent.run(
                instructions: "This is a connection check. Answer in plain text. Do not use tools.",
                prompt: "Reply with only the word READY, without punctuation.",
                claudeKey: key
            )
            return reply.lowercased() == "ready" ? .ready : .failed
        } catch LocalAgent.Failure.timeout {
            return .timedOut
        } catch LocalAgent.Failure.missingKey {
            return .needsKey
        } catch LocalAgent.Failure.unavailable {
            return .unavailable
        } catch {
            return .failed
        }
    }
}
