import Foundation

// One short-lived app-server per job. The reader never starts a model turn.
// The browser process has a separate thread and no connector tools.
final class CodexSession {
    typealias Object = [String: Any]
    enum Failure: Error { case unavailable }

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var deadline = ContinuousClock.now.advanced(by: .seconds(75))
    private var number = 0
    private var buffer = Data()
    private(set) var thread = ""

    func start(browser: CodexBrowser.Settings? = nil) throws {
        try Task.checkCancellation()
        if browser != nil { deadline = .now.advanced(by: .seconds(240)) }
        let files = FileManager.default
        let home = files.homeDirectoryForCurrentUser.path
        let paths = [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin",
                     "/Applications/Codex.app/Contents/Resources"]
        guard let path = paths.map({ $0 + "/codex" }).first(where: files.isExecutableFile(atPath:)) else {
            throw Failure.unavailable
        }
        try files.createDirectory(at: folder, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        let quoted = String(decoding: try JSONEncoder().encode(folder.path), as: UTF8.self)
        process.executableURL = URL(fileURLWithPath: path)
        process.currentDirectoryURL = folder
        process.environment = ["HOME": home, "LANG": "en_US.UTF-8", "TMPDIR": folder.path, "RUST_LOG": "off",
                               "PATH": (paths + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]).joined(separator: ":")]
        process.arguments = ["--no-daemon", "app-server", "--listen", "stdio://", "-c", "log_dir=" + quoted,
                             "--disable", "hooks", "--disable", "memories", "--disable", "multi_agent"]
            + (browser?.options ?? ["--enable", "apps"])
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw Failure.unavailable }
        try process.run()
        _ = try rpc("initialize", ["clientInfo": ["name": "understudy", "version": "1.0.0"],
                                   "capabilities": ["experimentalApi": true]])
        try send(["method": "initialized", "params": Object()])
        var params: Object = ["cwd": folder.path, "ephemeral": true, "sandbox": "read-only",
                              "approvalPolicy": "never"]
        if let browser {
            params["approvalPolicy"] = "on-request"
            params["approvalsReviewer"] = "user"
            params["developerInstructions"] = browser.instructions
        }
        let reply = try rpc("thread/start", params)
        guard let id = (reply["thread"] as? Object)?["id"] as? String else { throw Failure.unavailable }
        thread = id
    }

    func close() {
        try? input.fileHandleForWriting.close()
        try? output.fileHandleForReading.close()
        if process.isRunning {
            for _ in 0..<20 where process.isRunning { usleep(50_000) }
            if process.isRunning { process.terminate() }
            for _ in 0..<20 where process.isRunning { usleep(50_000) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
        }
        try? FileManager.default.removeItem(at: folder)
    }

    private func send(_ value: Object) throws {
        try Task.checkCancellation()
        var data = try JSONSerialization.data(withJSONObject: value)
        data.append(10)
        try input.fileHandleForWriting.write(contentsOf: data)
    }

    func rpc(_ method: String, _ params: Object) throws -> Object {
        number += 1
        try send(["id": number, "method": method, "params": params])
        while true {
            let object = try next()
            guard object["id"] as? Int == number else { continue }
            guard let response = object["result"] as? Object else { throw Failure.unavailable }
            return response
        }
    }

    // RPCs and streamed turn notifications share one bounded, cancellable input loop.
    fileprivate func next() throws -> Object {
        let file = output.fileHandleForReading
        var fd = pollfd(fd: file.fileDescriptor, events: Int16(POLLIN), revents: 0)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            guard let end = buffer.firstIndex(of: 10) else {
                let ready = poll(&fd, 1, 250)
                if ready == 0 || ready < 0 && errno == EINTR { continue }
                guard ready > 0, buffer.count < 24 * 1024 * 1024 else { throw Failure.unavailable }
                let data = file.availableData
                guard !data.isEmpty else { throw Failure.unavailable }
                buffer.append(data)
                continue
            }
            let value = try JSONSerialization.jsonObject(with: buffer[..<end])
            buffer.removeSubrange(...end)
            guard let object = value as? Object else { throw Failure.unavailable }
            if let id = object["id"], object["method"] != nil {
                try send(["id": id, "error": ["code": -32601, "message": "Interactive access disabled"]])
                throw Failure.unavailable
            }
            return object
        }
        throw Failure.unavailable
    }
}

extension CodexSession {
    // Read names only. No credential or other configuration value is carried to the worker.
    func browserExclusions() throws -> [String] {
        guard let config = try rpc("config/read", [:])["config"] as? Object,
              let plugins = config["plugins"] as? Object,
              let servers = config["mcp_servers"] as? Object else { throw Failure.unavailable }
        var flags: [String] = []
        for (section, entries) in [("mcp_servers", servers), ("plugins", plugins)] {
            for key in entries.keys {
                if section == "plugins", key == "unified-computer-use@openai-bundled" { continue }
                guard key.wholeMatch(of: #/[a-zA-Z0-9_@-]{1,160}/#) != nil else { throw Failure.unavailable }
                flags += ["-c", "\(section).\(key).enabled=false"]
            }
        }
        return flags
    }
}

enum CodexBrowser {
    private typealias Object = CodexSession.Object
    private typealias Failure = CodexSession.Failure

    struct Settings {
        let instructions: String
        let exclusions: [String]

        var options: [String] {
            let disabled = """
            apps shell_tool unified_exec shell_snapshot browser_use_external computer_use in_app_local_automation
            multi_agent_v2 code_mode code_mode_host view_image image_generation goals skill_mcp_dependency_install
            mcp_connection_sharing
            """
            var flags = exclusions
            for feature in disabled.split(whereSeparator: { $0.isWhitespace }) {
                flags += ["--disable", String(feature)]
            }
            return flags + ["--enable", "skip_host_skill_discovery", "-c", #"web_search="disabled""#,
                            "-c", "project_doc_max_bytes=0"]
        }
    }

    // Only pass a fixed policy and validated fields from the approved action.
    // Never forward a transcript, raw request, or tool result into this turn.
    static func run(instructions: String, input: String, owner: String, team: String) async throws -> String {
        guard !instructions.isEmpty, !input.isEmpty, instructions.utf8.count <= 8000, input.utf8.count <= 4000,
              !LocalAgent.containsSecret(instructions), !LocalAgent.containsSecret(input) else {
            throw Failure.unavailable
        }
        let exclusions = try await SlackInbox.browserExclusions(owner: owner, team: team)
        try Task.checkCancellation()
        let job = Task.detached(priority: .utility) {
            let session = CodexSession()
            defer { session.close() }
            do {
                try session.start(browser: Settings(instructions: instructions, exclusions: exclusions))
                try checkTools(session)
                return try turn(session, input: input)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Raw server errors can include account data or tool arguments.
                throw Failure.unavailable
            }
        }
        return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
    }

    private static func checkTools(_ session: CodexSession) throws {
        let inventory = try session.rpc("mcpServerStatus/list", [
            "threadId": session.thread, "detail": "toolsAndAuthOnly", "limit": 100
        ])
        guard let servers = inventory["data"] as? [Object],
              inventory["nextCursor"] == nil || inventory["nextCursor"] is NSNull else {
            throw Failure.unavailable
        }
        var found = false
        for server in servers {
            guard let tools = server["tools"] as? Object else { throw Failure.unavailable }
            if tools.isEmpty { continue }
            guard server["name"] as? String == "cua_repl", tools["js"] != nil, !found else {
                throw Failure.unavailable
            }
            found = true
        }
        guard found else { throw Failure.unavailable }
    }

    private static func turn(_ session: CodexSession, input: String) throws -> String {
        let response = try session.rpc("turn/start", [
            "threadId": session.thread, "input": [["type": "text", "text": input]]
        ])
        guard let turn = response["turn"] as? Object, let id = turn["id"] as? String else {
            throw Failure.unavailable
        }
        var usedBrowser = false
        var answer: String?
        while true {
            let event = try session.next()
            guard let params = event["params"] as? Object, params["threadId"] as? String == session.thread else {
                continue
            }
            switch event["method"] as? String {
            case "item/completed":
                guard params["turnId"] as? String == id, let item = params["item"] as? Object else {
                    throw Failure.unavailable
                }
                switch item["type"] as? String {
                case "mcpToolCall":
                    guard item["server"] as? String == "cua_repl", item["tool"] as? String == "js",
                          item["status"] as? String == "completed", item["result"] is Object else {
                        throw Failure.unavailable
                    }
                    usedBrowser = true
                    answer = nil
                case "agentMessage" where usedBrowser && item["phase"] as? String != "commentary":
                    answer = item["text"] as? String
                case "commandExecution", "fileChange", "webSearch", "dynamicToolCall":
                    throw Failure.unavailable
                default: break
                }
            case "turn/completed":
                guard let result = params["turn"] as? Object, result["id"] as? String == id,
                      result["status"] as? String == "completed", usedBrowser, let answer,
                      !answer.isEmpty, answer.utf8.count <= 2048, !LocalAgent.containsSecret(answer) else {
                    throw Failure.unavailable
                }
                return answer.trimmingCharacters(in: .whitespacesAndNewlines)
            default: break
            }
        }
    }
}
