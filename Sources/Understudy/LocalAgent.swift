import Darwin
import Foundation
import MachO

/// One request per process. Only the caller supplies conversation history.
enum LocalAgent: String, Codable, CaseIterable, Sendable, Identifiable {
    case codex, claude, agy

    var id: String { rawValue }
    var title: String {
        switch self {
        case .codex: return "Codex"
        case .claude: return "Claude Code"
        case .agy: return "Antigravity"
        }
    }

    private var executable: URL? {
        let files = FileManager.default
        let folders = [
            files.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin"),
            URL(fileURLWithPath: "/opt/homebrew/bin"),
            URL(fileURLWithPath: "/usr/local/bin")
        ]
        // Skip shell and Node launchers, even if they precede the native installation.
        return folders.lazy.map { $0.appendingPathComponent(rawValue).resolvingSymlinksInPath() }
            .first { binary in
                guard files.isExecutableFile(atPath: binary.path),
                      (try? binary.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                      let file = try? FileHandle(forReadingFrom: binary) else { return false }
                defer { try? file.close() }
                guard let header = try? file.read(upToCount: 4), header.count == 4 else { return false }
                let magic = header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
                return [MH_MAGIC_64, FAT_CIGAM, FAT_CIGAM_64].contains(magic)
            }
    }

    var installed: Bool { executable != nil }

    enum Failure: Error, LocalizedError {
        case unavailable, missingKey, invalidInput, invalidReply, timeout

        var errorDescription: String? {
            switch self {
            case .unavailable: return "Check that the selected agent is installed and signed in."
            case .missingKey: return "Add a Claude API key to use Claude Code in restricted mode."
            case .invalidInput: return "The request is too long or may contain a secret."
            case .invalidReply: return "The agent did not return a safe text reply."
            case .timeout: return "The agent took too long to reply."
            }
        }
    }

    /// Only fixed policy text belongs in instructions. All user data belongs in prompt.
    func run(instructions: String, prompt: String, claudeKey: String?) async throws -> String {
        try Task.checkCancellation()
        guard let binary = executable else { throw Failure.unavailable }
        guard prompt.utf8.count <= 720_000, instructions.utf8.count <= 32_768,
              !Self.containsSecret(prompt), !Self.containsSecret(instructions)
        else { throw Failure.invalidInput }

        let files = FileManager.default
        let home = files.homeDirectoryForCurrentUser
        // sandbox-exec matches the canonical path, including /private on macOS.
        guard let path = realpath(files.temporaryDirectory.path, nil) else { throw Failure.unavailable }
        let root = URL(fileURLWithPath: String(cString: path), isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        free(path)
        let work = root.appendingPathComponent("work", isDirectory: true)
        defer { try? files.removeItem(at: root) }
        do {
            try files.createDirectory(at: work, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
            var environment = [
                "HOME": root.path, "TMPDIR": root.path, "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"
            ]
            var reads = [binary.path]
            var input = Data(prompt.utf8)
            var arguments: [String]
            switch self {
            case .codex:
                let config = root.appendingPathComponent(".codex")
                try files.createDirectory(at: config, withIntermediateDirectories: false)
                // Only the sign-in is shared. Logs, locks and settings stay in the disposable home.
                let auth = home.appendingPathComponent(".codex/auth.json")
                guard files.isReadableFile(atPath: auth.path) else { throw Failure.unavailable }
                try files.createSymbolicLink(at: config.appendingPathComponent("auth.json"), withDestinationURL: auth)
                reads.append(auth.path)
                environment["CODEX_HOME"] = config.path
                arguments = try Self.codexArguments(instructions)
                input = Data(prompt.replacingOccurrences(of: "@", with: #"\u0040"#).utf8)
            case .claude:
                guard let key = claudeKey, !key.isEmpty else { throw Failure.missingKey }
                environment["ANTHROPIC_API_KEY"] = key
                environment["CLAUDE_CONFIG_DIR"] = root.appendingPathComponent(".claude").path
                environment["CLAUDE_CODE_TMPDIR"] = root.path
                arguments = [
                    "--print", "--bare", "--tools", "", "--disable-slash-commands", "--strict-mcp-config",
                    "--setting-sources", "", "--permission-mode", "dontAsk", "--no-session-persistence",
                    "--no-chrome", "--output-format", "json", "--model", "sonnet", "--effort", "low",
                    "--system-prompt", instructions
                ]
            case .agy:
                // The native CLI uses the system security utility for its sign-in.
                let login = home.appendingPathComponent("Library/Keychains/login.keychain-db")
                let keychains = root.appendingPathComponent("Library/Keychains")
                try files.createDirectory(at: keychains, withIntermediateDirectories: true)
                try files.createSymbolicLink(at: keychains.appendingPathComponent(login.lastPathComponent),
                                             withDestinationURL: login)
                reads.append(login.path)
                reads.append("/usr/bin/security")
                let deny = ["read_file", "write_file", "command", "read_url", "execute_url", "mcp"]
                    .map { "\($0)(*)" }
                let options = try JSONSerialization.data(withJSONObject: [
                    "toolPermission": "strict", "allowNonWorkspaceAccess": false, "permissions": ["deny": deny]
                ])
                arguments = [
                    "--disable-slash-commands", "--output-format", "stream-json", "--settings",
                    String(decoding: options, as: UTF8.self), "--print-timeout", "85s", "--input-format", "stream-json"
                ]
                input = try JSONSerialization.data(withJSONObject: [
                    "event": "user", "message": ["content": instructions + "\n\n" + prompt]
                ])
                input.append(10)
            }

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
            process.currentDirectoryURL = work
            process.environment = environment
            let rules = try profile(root: root, binary: binary, reads: reads)
            process.arguments = ["-p", rules, binary.path] + arguments
            let data = try await Self.exchange(process, input: input)
            let answer = try parse(data).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !answer.isEmpty, !answer.contains("/Users/"), !answer.contains(root.path),
                  !Self.containsSecret(answer), !(claudeKey.map { !$0.isEmpty && answer.contains($0) } ?? false)
            else { throw Failure.invalidReply }
            return answer
        } catch let failure as Failure {
            throw failure
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Never relay process arguments, output, credential paths or system errors to Slack.
            throw Failure.unavailable
        }
    }

    static func containsSecret(_ text: String) -> Bool {
        let pattern = #"(?i)\bxox[abepors]-|\bxapp-|\bsk-[\w-]{16,}|\bgh[pousr]_\w{18,}|\bgithub_pat_|\b(?:AKIA|ASIA)[A-Z0-9]{16}\b|\bAIza[\w-]{24,}|-----BEGIN [^-]*PRIVATE KEY-----|\bBearer\s+\S{10,}|\b(?:password|access[_ -]?token|api[_ -]?key|client[_ -]?secret)\s*[:=]\s*\S+|https?://hooks\.slack\.com/|[?&](?:token|signature|x-amz-signature)=|://[^/\s]+:[^/\s]+@"#
        return text.contains("\0") || text.range(of: pattern, options: .regularExpression) != nil
    }

    private static func quote(_ text: String) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return String(decoding: try encoder.encode(text), as: UTF8.self)
    }

    private static func codexArguments(_ instructions: String) throws -> [String] {
        let disabled = """
        shell_tool unified_exec view_image apps shell_snapshot image_generation code_mode code_mode_host
        remote_plugin browser_use browser_use_external in_app_browser in_app_local_automation computer_use
        hooks plugins memories multi_agent multi_agent_v2 goals skill_mcp_dependency_install tool_suggest
        mcp_connection_sharing command_sessions_world_state
        """
        let settings = [
            #"default_permissions="message""#, #"permissions.message.filesystem={":root"="deny"}"#,
            "project_doc_max_bytes=0", #"web_search="disabled""#, #"model_reasoning_effort="low""#,
            #"approval_policy="never""#, "developer_instructions=" + (try quote(instructions))
        ]
        var args = ["--no-daemon", "exec", "--ephemeral", "--skip-git-repo-check", "--ignore-user-config",
                    "--ignore-rules", "--strict-config", "--json", "--enable", "skip_host_skill_discovery"]
        for flag in disabled.split(whereSeparator: { $0.isWhitespace }) { args += ["--disable", String(flag)] }
        for setting in settings { args += ["-c", setting] }
        return args + ["-"]
    }

    private func profile(root: URL, binary: URL, reads: [String]) throws -> String {
        var metadata = Set<String>()
        for path in reads + [root.path] {
            var folder = URL(fileURLWithPath: path).deletingLastPathComponent()
            while metadata.insert(folder.path).inserted && folder.path != "/" {
                folder.deleteLastPathComponent()
            }
        }
        func literals(_ paths: [String]) throws -> String {
            try paths.map { "(literal \(try Self.quote($0)))" }.joined(separator: " ")
        }
        return """
        (version 1)
        (allow default)
        (deny file-write* (with no-report) (with errno ENOENT))
        (deny file-read* (with no-report) (with errno ENOENT)
          (subpath "/Users") (subpath "/Volumes") (subpath "/private/tmp")
          (subpath "/private/var/folders") (subpath "/private/var/root")
          (subpath "/Applications") (subpath "/opt") (subpath "/usr/local")
          (subpath "/Library/Keychains") (subpath "/private/var/log")
          (subpath "/Library/Application Support") (subpath "/private/var/tmp")
          (subpath \(try Self.quote(FileManager.default.homeDirectoryForCurrentUser.path))))
        (allow file-read* \(try literals(reads)))
        (allow file-read-metadata \(try literals(metadata.sorted())))
        (allow file-read* file-write* (subpath \(try Self.quote(root.path))) (literal "/dev/null"))
        (deny process-exec)
        (allow process-exec (literal \(try Self.quote(binary.path))))
        (deny network-inbound network-outbound (remote tcp))
        (allow network-outbound (remote tcp "*:443"))
        """ + "\n" + (self == .agy ? """
        (allow process-exec (literal "/usr/bin/security"))
        (allow network-inbound (local tcp "localhost:*"))
        (allow network-outbound (remote tcp "localhost:*"))
        """ : "(deny process-fork)")
    }

    // Both pipes are nonblocking. A child that stops reading or floods output cannot
    // hang the app. No request text goes into argv or a temporary input file.
    private static func exchange(_ process: Process, input: Data) async throws -> Data {
        let source = Pipe(), sink = Pipe()
        let writer = source.fileHandleForWriting
        let reader = sink.fileHandleForReading
        let writeFD = writer.fileDescriptor, readFD = reader.fileDescriptor
        guard fcntl(writeFD, F_SETNOSIGPIPE, 1) == 0,
              fcntl(writeFD, F_SETFL, O_NONBLOCK) == 0,
              fcntl(readFD, F_SETFL, O_NONBLOCK) == 0 else { throw Failure.unavailable }
        process.standardInput = source
        process.standardOutput = sink
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer {
            if process.isRunning {
                let pid = process.processIdentifier
                // Include the login helper only when the process owns its group.
                _ = kill(getpgid(pid) == pid ? -pid : pid, SIGKILL)
            }
            try? writer.close()
            try? reader.close()
        }

        let deadline = ContinuousClock.now + .seconds(100)
        var buffer = [UInt8](repeating: 0, count: 65536)
        var sent = 0, output = Data()
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw Failure.timeout }
            if sent < input.count {
                let n = input.withUnsafeBytes { bytes in
                    write(writeFD, bytes.baseAddress!.advanced(by: sent), bytes.count - sent)
                }
                if n > 0 { sent += n }
                else if errno != EAGAIN && errno != EINTR { throw Failure.unavailable }
            }
            if sent == input.count { try writer.close(); sent += 1 }
            let n = read(readFD, &buffer, buffer.count)
            if n > 0 {
                guard output.count + n <= 2_097_152 else { throw Failure.invalidReply }
                output.append(buffer, count: n)
                continue
            }
            if n < 0 && errno != EAGAIN && errno != EINTR { throw Failure.unavailable }
            if n == 0 && !process.isRunning { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard process.terminationReason == .exit, process.terminationStatus == 0 else { throw Failure.unavailable }
        return output
    }

    private func parse(_ data: Data) throws -> String {
        typealias Object = [String: Any]
        if self == .claude {
            guard let reply = try JSONSerialization.jsonObject(with: data) as? Object,
                  reply["type"] as? String == "result", reply["subtype"] as? String == "success",
                  reply["is_error"] as? Bool == false, reply["num_turns"] as? Int == 1,
                  (reply["permission_denials"] as? [Any])?.isEmpty == true,
                  let text = reply["result"] as? String else { throw Failure.invalidReply }
            return text
        }
        var started = false, complete = false
        var answer: String?
        for line in data.split(separator: 10) {
            guard !complete, let event = try JSONSerialization.jsonObject(with: line) as? Object
            else { throw Failure.invalidReply }
            if self == .codex {
                switch event["type"] as? String {
                case "thread.started" where !started: continue
                case "turn.started" where !started: started = true
                case "turn.completed" where started: complete = true
                case "item.started", "item.completed":
                    guard let item = event["item"] as? Object, let kind = item["type"] as? String
                    else { throw Failure.invalidReply }
                    if kind == "error" && !started { continue }
                    guard started, ["reasoning", "agent_message"].contains(kind) else { throw Failure.invalidReply }
                    if kind == "agent_message", event["type"] as? String == "item.completed" {
                        answer = item["text"] as? String
                    }
                default: throw Failure.invalidReply
                }
            } else {
                switch event["event"] as? String {
                case "init" where !started:
                    guard (event["init"] as? Object)?["permission_mode"] as? String == "strict"
                    else { throw Failure.invalidReply }
                    started = true
                case "step_update" where started:
                    guard let kind = (event["step_update"] as? Object)?["step_type"] as? String,
                          ["user_input", "agent_response"].contains(kind) else { throw Failure.invalidReply }
                case "result" where started:
                    guard let result = event["result"] as? Object, result["status"] as? String == "SUCCESS"
                    else { throw Failure.invalidReply }
                    answer = result["response"] as? String
                    complete = true
                default: throw Failure.invalidReply
                }
            }
        }
        guard complete, let answer else { throw Failure.invalidReply }
        return answer
    }
}
