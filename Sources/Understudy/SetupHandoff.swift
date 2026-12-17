import AppKit
import Darwin

@MainActor
enum SetupHandoff {
    static let prompt = """
    Set up https://github.com/pfbyjy/understudy/tree/meji/mac-app on this Mac and connect it to my Slack. \
    Follow that branch’s AGENTS.md. Reuse my existing installation, settings and work. \
    Only quit Understudy at the connection step if there are no unsaved changes or active jobs. \
    Keep credentials out of chat, files, logs and command arguments. Ask before enabling personal Slack updates \
    or sending test messages. Check the connection and tell me who to message in Slack.
    """

    static var agent: LocalAgent? {
        LocalAgent.allCases.first(where: \.installed)
    }

    static func open() -> Bool {
        guard agent != nil, let script = Bundle.main.url(forResource: "Setup", withExtension: "command"),
              FileManager.default.isExecutableFile(atPath: script.path) else { return false }
        return NSWorkspace.shared.open(script)
    }

    // Run only from the interactive terminal. No shell parses the prompt, and
    // the agent keeps its usual approval prompts and terminal controls.
    static func startInTerminal() -> Never {
        guard isatty(STDIN_FILENO) != 0, isatty(STDOUT_FILENO) != 0,
              let agent, let binary = agent.executable else {
            print("Open your personal agent and paste this setup request.\n\n\(prompt)")
            exit(1)
        }
        let args = agent == .agy ? [binary.path, "--prompt-interactive", prompt] : [binary.path, prompt]
        var argv = args.map { strdup($0) }
        guard argv.allSatisfy({ $0 != nil }) else { exit(1) }
        argv.append(nil)
        _ = execv(binary.path, &argv)
        print("Could not open \(agent.title). Paste this request into your agent.\n\n\(prompt)")
        exit(1)
    }
}
