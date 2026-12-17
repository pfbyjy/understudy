import Foundation

struct InboxNotice: Identifiable, Codable, Sendable {
    let id: String
    let date: Date
    let kind: String
    let sender: String
    let preview: String
    let link: URL
}

enum SlackInbox {
    private enum Failure: LocalizedError {
        case account, unavailable, unexpected

        var errorDescription: String? {
            switch self {
            case .account: return "Connect the same Slack account and workspace in Codex."
            case .unavailable: return "Check the Codex command and its Slack connection."
            case .unexpected: return "Slack returned an unexpected reply. No updates were imported."
            }
        }
    }

    // Setup reads the signed-in account only. Access to messages is a separate choice.
    static func identity() async throws -> (owner: String, team: String, name: String) {
        try await withReader { try $0.account() }
    }

    private static func withReader<T: Sendable>(_ body: @escaping @Sendable (Reader) throws -> T) async throws -> T {
        let job = Task.detached(priority: .utility) {
            let reader = Reader()
            defer { reader.close() }
            do {
                try reader.start()
                return try body(reader)
            } catch let failure as Failure { throw failure }
            catch { throw Failure.unavailable }
        }
        return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
    }

    private static func withVerifiedReader<T: Sendable>(
        owner: String, team: String, _ body: @escaping @Sendable (Reader) throws -> T
    ) async throws -> T {
        try await withReader { reader in
            let account = try reader.account()
            guard account.owner == owner, account.team == team else { throw Failure.account }
            return try body(reader)
        }
    }

    // A requester cannot substitute a different address in a Slack message.
    static func memberEmail(_ user: String, owner: String, team: String) async throws -> String {
        try await withVerifiedReader(owner: owner, team: team) { reader in
            try reader.email(user)
        }
    }

    static func invitationEmails(_ user: String, owner: String, team: String) async throws -> (requester: String, owner: String) {
        try await withVerifiedReader(owner: owner, team: team) { reader in
            (try reader.email(user), try reader.email(owner))
        }
    }

    // Check the team's visibility before fetching any issue data. A moved issue or
    // a fuzzy team match must never produce a status for a different identifier.
    static func issueStatus(_ reference: String, owner: String, team: String) async throws -> String {
        guard let match = reference.wholeMatch(of: #/([A-Za-z][A-Za-z0-9]{0,15})-[1-9][0-9]{0,11}/#) else {
            throw Failure.unavailable
        }
        let key = match.1.uppercased()
        let id = reference.uppercased()
        return try await withVerifiedReader(owner: owner, team: team) { reader in
            guard let linearTeam = try reader.read(.linearTeam, ["query": key]) as? Object,
                  linearTeam["key"] as? String == key, linearTeam["visibility"] as? String == "public",
                  let teamID = linearTeam["id"] as? String, UUID(uuidString: teamID) != nil,
                  let issue = try reader.read(.linearIssue, ["id": id, "fields": ["id", "teamId", "status"]]) as? Object,
                  issue["id"] as? String == id, issue["teamId"] as? String == teamID,
                  let status = issue["status"] as? String,
                  status.wholeMatch(of: #/[\p{L}\p{N}][\p{L}\p{N} ()'’&.-]{0,59}/#) != nil,
                  !LocalAgent.containsSecret(status) else { throw Failure.unavailable }
            return "\(id) is \(status)."
        }
    }

    static func fetch(owner: String, team: String, since: Date) async throws -> [InboxNotice] {
        try await withVerifiedReader(owner: owner, team: team) { reader in
            var notices = [String: InboxNotice]()
            for dm in [true, false] {
                var args: Object = ["channel_types": dm ? "im,mpim" : "public_channel,private_channel",
                                    "after": String(Int(since.timeIntervalSince1970)),
                                    "content_types": "messages", "include_bots": false, "include_context": false,
                                    "sort": "timestamp", "sort_dir": "desc", "response_format": "detailed",
                                    "limit": 20]
                if dm { args["filters"] = "is:dm" }
                else { args["keywords"] = ["<@\(owner)>"] }
                for _ in 0..<4 {
                    guard let page = try reader.read(.search, args) as? Object,
                          let text = page["results"] as? String else { throw Failure.unexpected }
                    let rows = text.components(separatedBy: "\n### Result ").dropFirst()
                    guard !rows.isEmpty || text.localizedCaseInsensitiveContains("no results") else {
                        throw Failure.unexpected
                    }
                    for row in rows {
                        if let notice = parse(row, owner: owner, since: since, dm: dm) {
                            notices[notice.id] = notice
                        }
                    }
                    guard let paging = page["pagination_info"] as? String,
                          let cursor = paging.firstMatch(of: #/\x60([a-zA-Z0-9+_=/.-]{1,512})\x60/#),
                          args["cursor"] as? String != String(cursor.1) else { break }
                    args["cursor"] = String(cursor.1)
                }
            }
            return notices.values.sorted { $0.date > $1.date }
        }
    }

    private static func parse(_ row: String, owner: String, since: Date, dm: Bool) -> InboxNotice? {
        let lines = row.components(separatedBy: "\n")
        guard let split = lines.firstIndex(where: { $0.hasPrefix("Text:") }),
              (5...14).contains(split) else { return nil }
        let header = lines.prefix(split)
        guard let channel = header.first(where: { $0.hasPrefix("Channel: ") })?
            .firstMatch(of: #/^Channel: (.+) \(ID: ([CDG][A-Z0-9]{7,30})\)\s*$/#),
              let from = header.first(where: { $0.hasPrefix("From: ") })?
            .firstMatch(of: #/^From: (.*) \(ID: ([UW][A-Z0-9]{7,30})\)\s*$/#),
              from.2 != owner, from.2 != "USLACKBOT",
              let stamp = header.first(where: { $0.hasPrefix("Message_ts: ") })?
            .firstMatch(of: #/^Message_ts: ([0-9]{10})\.([0-9]{6})\s*$/#),
              let seconds = Double("\(stamp.1).\(stamp.2)"),
              let url = header.first(where: { $0.hasPrefix("Permalink: ") })?
            .firstMatch(of: #/^Permalink: \[link\]\(https:\/\/([a-zA-Z0-9-]+\.slack\.com)\/archives\/([CDG][A-Z0-9]+)\/p([0-9]{16})(?:\?[^)]*)?\)\s*$/#),
              channel.2 == url.2, url.3 == stamp.1 + stamp.2,
              let link = URL(string: "https://\(url.1)/archives/\(channel.2)/p\(url.3)") else { return nil }
        let date = Date(timeIntervalSince1970: seconds)
        guard date >= since && date <= Date().addingTimeInterval(60) else { return nil }
        let text = lines.dropFirst(split + 1).prefix(while: { $0.hasPrefix(">") })
            .map { $0.dropFirst().trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
        guard !text.isEmpty else { return nil }
        if dm {
            guard ["DM", "Group DM"].contains(String(channel.1)),
                  header.contains(where: { $0.hasPrefix("Participants: ") && $0.contains("(ID: \(owner))")
                      && $0.contains("(ID: \(from.2))") }) else { return nil }
        } else {
            guard channel.1.hasPrefix("#"), !channel.2.hasPrefix("D"),
                  text.contains("<@\(owner)>") || text.contains("<@\(owner)|") else { return nil }
        }
        let sender = String(from.1.prefix(while: { $0 != "<" })).trimmingCharacters(in: .whitespaces)
        guard !LocalAgent.containsSecret(sender) else { return nil }
        let preview: String
        if LocalAgent.containsSecret(text) || text.range(of: #"(?i)\b(?:otp|passcode|verification code|password|secret|api key|access token)\b|\b[A-Za-z0-9_-]{36,}\b"#, options: .regularExpression) != nil {
            preview = "Open Slack to read this message."
        } else {
            preview = text.replacing(#/<@[UW][A-Z0-9]+\|([^>]+)>/#) { "@\($0.1)" }
                .replacing(#/<@[UW][A-Z0-9]+>/#, with: "a teammate")
                .replacing(#/<?https?:\/\/[^\s>]+>?/#, with: "[link]")
        }
        return InboxNotice(id: "\(channel.2)/\(url.3)", date: date, kind: dm ? "DM" : "Mention",
                           sender: sender.isEmpty ? "Teammate" : String(sender.prefix(60)),
                           preview: String(preview.prefix(240)), link: link)
    }
}

private extension SlackInbox {
    typealias Object = [String: Any]

    // Only these reads are exposed. No prompts, turns, arbitrary tools, or interactive requests.
    enum Read: String {
        case profile = "slack.slack_read_user_profile"
        case workspace = "slack.slack_list_workspaces"
        case search = "slack.slack_search_public_and_private"
        case linearTeam = "linear.get_team"
        case linearIssue = "linear.get_issue"
    }

    final class Reader {
        private let process = Process()
        private let input = Pipe()
        private let output = Pipe()
        private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        private let deadline = ContinuousClock.now.advanced(by: .seconds(75))
        private var number = 0
        private var buffer = Data()
        private var thread = ""

        func email(_ user: String) throws -> String {
            guard let profile = try read(.profile, ["user_id": user, "response_format": "detailed"]) as? String,
                  profile.hasPrefix("User ID: \(user)\n") else { throw Failure.account }
            let addresses = profile.split(separator: "\n").filter { $0.hasPrefix("Email: ") }
            guard addresses.count == 1 else { throw Failure.account }
            let address = String(addresses[0].dropFirst(7)).trimmingCharacters(in: .whitespaces)
            guard Invitation.validEmail(address) else { throw Failure.account }
            return address
        }

        func account() throws -> (owner: String, team: String, name: String) {
            // Omitting user_id asks Slack for the connected user, never a searched profile.
            guard let profile = try read(.profile, ["response_format": "detailed"]) as? String,
                  let owner = profile.components(separatedBy: "\n").first?
                    .wholeMatch(of: #/User ID: ([UW][A-Z0-9]{7,30})/#)?.1,
                  owner != "USLACKBOT",
                  let spaces = try read(.workspace, ["include_icon": false]) as? Object,
                  spaces["ok"] as? Bool == true, let teams = spaces["teams"] as? [Object], teams.count == 1,
                  let team = teams[0]["id"] as? String, team.wholeMatch(of: #/T[A-Z0-9]{7,30}/#) != nil,
                  (spaces["response_metadata"] as? Object)?["next_cursor"] as? String == "" else {
                throw Failure.account
            }
            let lines = profile.components(separatedBy: "\n")
            for label in ["display name:", "real name:", "full name:", "name:"] {
                guard let line = lines.first(where: { $0.lowercased().hasPrefix(label) }) else { continue }
                let name = line.dropFirst(label.count).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, name.count <= 60, name != owner, !LocalAgent.containsSecret(name),
                      !["n/a", "none", "not set", "-"].contains(name.lowercased()),
                      name.rangeOfCharacter(from: .controlCharacters) == nil,
                      name.rangeOfCharacter(from: CharacterSet(charactersIn: "<>@")) == nil else { continue }
                return (String(owner), team, name)
            }
            return (String(owner), team, "Slack account")
        }

        func start() throws {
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
            process.arguments = ["app-server", "--listen", "stdio://", "-c", "log_dir=" + quoted,
                                 "--enable", "apps", "--disable", "hooks", "--disable", "memories",
                                 "--disable", "multi_agent"]
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            try process.run()
            _ = try rpc("initialize", ["clientInfo": ["name": "understudy_inbox", "version": "1.0.0"],
                                       "capabilities": ["experimentalApi": true]])
            try send(["method": "initialized", "params": Object()])
            let reply = try rpc("thread/start", ["cwd": folder.path, "ephemeral": true,
                                                "sandbox": "read-only", "approvalPolicy": "never"])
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

        private func rpc(_ method: String, _ params: Object) throws -> Object {
            number += 1
            try send(["id": number, "method": method, "params": params])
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
                guard let object = value as? Object, let id = object["id"] else { continue }
                if object["method"] != nil {
                    try send(["id": id, "error": ["code": -32601, "message": "Interactive access disabled"]])
                    continue
                }
                guard id as? Int == number else { continue }
                guard let response = object["result"] as? Object else { throw Failure.unavailable }
                return response
            }
            throw Failure.unavailable
        }

        func read(_ tool: Read, _ arguments: Object) throws -> Any {
            let response = try rpc("mcpServer/tool/call", ["threadId": thread, "server": "codex_apps",
                                                        "tool": tool.rawValue, "arguments": arguments])
            guard response["isError"] as? Bool != true else { throw Failure.unavailable }
            let value: Any
            if let result = response["structuredContent"] as? Object {
                value = result
            } else if let content = response["content"] as? [Object], content.count == 1,
                      let text = content[0]["text"] as? String {
                value = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) ?? text
            } else { throw Failure.unexpected }
            let body = (value as? Object)?["result"] ?? value
            if let raw = body as? String, let data = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) {
                return data
            }
            return body
        }
    }
}
