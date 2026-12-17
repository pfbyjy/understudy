import Foundation

struct SlackEvent: Sendable, Codable, Equatable {
    let team, channel, root, ts, user, text: String
    let hasFiles: Bool

    // Keep ordinary DMs together. A reply in an explicit thread stays there.
    var replyThread: String? { channel.hasPrefix("D") && root == ts ? nil : root }
}

private typealias Object = [String: Any]

// Keep transport errors, signed socket URLs and API responses out of the UI and logs.
struct SlackError: LocalizedError {
    let message: String
    let retryAfter: Int
    var errorDescription: String? { message }

    init(_ message: String, retryAfter: Int = 0) {
        self.message = message
        self.retryAfter = retryAfter
    }
}

final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

final class SlackClient: @unchecked Sendable {
    private let botToken, appToken: String
    private let session: URLSession

    init(botToken: String, appToken: String) {
        self.botToken = botToken
        self.appToken = appToken
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.urlCredentialStorage = nil
        session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    private func call(_ method: String, query: [String: String] = [:], body: Object? = nil) async throws -> Object {
        let socket = method == "apps.connections.open"
        let token = socket ? appToken : botToken
        guard !token.isEmpty, !token.contains(where: \.isWhitespace) else {
            throw SlackError("Check the Slack tokens.")
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "slack.com"
        components.path = "/api/\(method)"
        if !query.isEmpty { components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let url = components.url else { throw SlackError("Invalid Slack request.") }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        } else if socket || method == "auth.test" {
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw SlackError("Cannot reach Slack.")
        }
        guard let http = response as? HTTPURLResponse else { throw SlackError("Cannot reach Slack.") }
        if http.statusCode == 429 {
            let seconds = Int(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 60
            throw SlackError("Slack asked us to wait.", retryAfter: min(3600, max(1, seconds)))
        }
        guard http.statusCode == 200, let json = try? JSONSerialization.jsonObject(with: data) as? Object else {
            throw SlackError("Slack did not return a valid response.")
        }
        guard json["ok"] as? Bool == true else {
            switch json["error"] as? String {
            case "invalid_auth", "account_inactive", "token_revoked", "token_expired", "not_allowed_token_type":
                throw SlackError(socket ? "Check the Slack app token." : "Check the Slack bot token.")
            case "missing_scope":
                throw SlackError("Slack needs permission for \(method).")
            case "channel_not_found", "not_in_channel":
                throw SlackError("Add the Slack app to this channel.")
            case "thread_not_found", "message_not_found":
                throw SlackError("Slack could not find this thread.")
            default:
                throw SlackError("Slack could not complete \(method).")
            }
        }
        return json
    }

    private func isUser(_ id: String) -> Bool {
        id != "USLACKBOT" && id.wholeMatch(of: #/[UW][A-Z0-9]{7,30}/#) != nil
    }

    private func isTime(_ ts: String) -> Bool {
        ts.wholeMatch(of: #/[0-9]{10}\.[0-9]{6}/#) != nil
    }

    private func userInfo(_ id: String, team: String) async throws -> Object? {
        guard isUser(id) else { return nil }
        let response = try await call("users.info", query: ["user": id])
        guard let user = response["user"] as? Object, user["id"] as? String == id,
              user["team_id"] as? String == team, user["deleted"] as? Bool == false else { return nil }
        return user
    }

    func displayName(_ id: String, team: String) async throws -> String? {
        guard let info = try await userInfo(id, team: team), let profile = info["profile"] as? Object else {
            return nil
        }
        for key in ["display_name", "real_name"] {
            if let name = profile[key] as? String, !name.isEmpty {
                return String(name.filter { !$0.isNewline }.prefix(55))
            }
        }
        return nil
    }

    private func installation() async throws -> (team: String, bot: String, name: String, app: String) {
        let auth = try await call("auth.test")
        guard let team = auth["team_id"] as? String, team.hasPrefix("T"),
              let bot = auth["user_id"] as? String, isUser(bot), let id = auth["bot_id"] as? String else {
            throw SlackError("Use a Slack bot token for this workspace.")
        }
        let result = try await call("bots.info", query: ["bot": id])
        guard let info = result["bot"] as? Object, info["deleted"] as? Bool == false,
              info["id"] as? String == id, info["user_id"] as? String == bot,
              let name = info["name"] as? String, let app = info["app_id"] as? String else {
            throw SlackError("Slack could not confirm the bot identity.")
        }
        return (team, bot, name, app)
    }

    func identity() async throws -> (team: String, bot: String, name: String) {
        let info = try await installation()
        return (info.team, info.bot, info.name)
    }

    func member(_ user: String, team: String) async throws -> Bool {
        guard let info = try await userInfo(user, team: team) else { return false }
        return info["is_bot"] as? Bool == false && info["is_restricted"] as? Bool == false
            && info["is_ultra_restricted"] as? Bool == false && info["is_stranger"] as? Bool != true
            && info["is_app_user"] as? Bool != true
    }

    // A Slack event and a history entry use slightly different team fields.
    private func fromWorkspace(_ message: Object, team: String) -> Bool {
        !["team", "team_id", "user_team", "source_team", "context_team_id"].contains {
            message[$0] != nil && message[$0] as? String != team
        } && message["is_ext_shared_channel"] as? Bool != true
    }

    private func humanMessage(_ message: Object, team: String, channel: String, bot: String) -> SlackEvent? {
        guard fromWorkspace(message, team: team), message["edited"] == nil,
              message["hidden"] as? Bool != true, message["bot_id"] == nil,
              message["bot_profile"] == nil, message["app_id"] == nil,
              let user = message["user"] as? String, isUser(user), user != bot,
              let ts = message["ts"] as? String, isTime(ts) else { return nil }
        let subtype = message["subtype"] as? String
        guard subtype == nil || subtype == "file_share" else { return nil }
        let files = subtype == "file_share" || message["file"] != nil
            || !(message["files"] as? [Any] ?? []).isEmpty
        let root = message["thread_ts"] as? String ?? ts
        let raw = message["text"] as? String ?? ""
        let text = raw.replacingOccurrences(of: "<@\(bot)>", with: "")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard isTime(root), root <= ts, files || !text.isEmpty else { return nil }
        return SlackEvent(team: team, channel: channel, root: root, ts: ts, user: user, text: text, hasFiles: files)
    }

    private func incoming(_ envelope: Object, team: String, bot: String) -> SlackEvent? {
        guard envelope["type"] as? String == "events_api", let payload = envelope["payload"] as? Object,
              payload["type"] as? String == "event_callback", payload["team_id"] as? String == team,
              fromWorkspace(payload, team: team), payload["is_ext_shared_channel"] as? Bool == false,
              let auth = payload["authorizations"] as? [Object],
              auth.contains(where: { $0["user_id"] as? String == bot && $0["team_id"] as? String == team
                  && $0["is_bot"] as? Bool == true }),
              let event = payload["event"] as? Object, let channel = event["channel"] as? String,
              channel.wholeMatch(of: #/[CGD][A-Z0-9]{7,30}/#) != nil else { return nil }
        if channel.hasPrefix("D") {
            guard event["type"] as? String == "message", event["channel_type"] as? String == "im" else { return nil }
        } else {
            guard event["type"] as? String == "app_mention",
                  event["channel_type"] as? String != "mpim",
                  (event["text"] as? String)?.contains("<@\(bot)>") == true else { return nil }
        }
        return humanMessage(event, team: team, channel: channel, bot: bot)
    }

    func listen(team: String, bot: String, onEvent: @escaping @Sendable (SlackEvent) async -> Bool,
                onState: @escaping @Sendable (String) async -> Void) async {
        var delay = 1
        await onState("Connecting")
        while !Task.isCancelled {
            do {
                let info = try await installation()
                guard info.team == team, info.bot == bot else {
                    throw SlackError("Check the bot and workspace in Slack settings.")
                }
                let result = try await call("apps.connections.open")
                guard let raw = result["url"] as? String, let url = URL(string: raw),
                      url.scheme == "wss", url.host?.hasSuffix(".slack.com") == true,
                      url.user == nil, url.password == nil else {
                    throw SlackError("Slack did not return a socket address.")
                }
                let socket = session.webSocketTask(with: url)
                socket.maximumMessageSize = 2_000_000
                socket.resume()
                let heartbeat = Task {
                    while !Task.isCancelled {
                        try await Task.sleep(for: .seconds(25))
                        // A half-open connection after Mac sleep may never return an error.
                        let timeout = Task {
                            try await Task.sleep(for: .seconds(15))
                            socket.cancel()
                        }
                        socket.sendPing { error in
                            timeout.cancel()
                            if error != nil { socket.cancel() }
                        }
                    }
                }
                defer {
                    heartbeat.cancel()
                    socket.cancel(with: .goingAway, reason: nil)
                }
                try await withTaskCancellationHandler {
                    while !Task.isCancelled {
                        let data: Data
                        switch try await socket.receive() {
                        case .data(let bytes): data = bytes
                        case .string(let text): data = Data(text.utf8)
                        @unknown default: continue
                        }
                        guard let frame = try JSONSerialization.jsonObject(with: data) as? Object else { continue }
                        switch frame["type"] as? String {
                        case "hello":
                            guard let connection = frame["connection_info"] as? Object,
                                  connection["app_id"] as? String == info.app else {
                                throw SlackError("The Slack app and bot tokens must belong to the same app.")
                            }
                            delay = 1
                            await onState("Connected")
                            continue
                        case "disconnect": return
                        default: break
                        }
                        guard let envelope = frame["envelope_id"] as? String else { continue }
                        if let event = incoming(frame, team: team, bot: bot), try await member(event.user, team: team) {
                            // A failed durable write must leave this envelope available for redelivery.
                            guard await onEvent(event) else { throw SlackError("Could not save the Slack request.") }
                        }
                        let ack = try JSONSerialization.data(withJSONObject: ["envelope_id": envelope])
                        try await socket.send(.string(String(decoding: ack, as: UTF8.self)))
                    }
                } onCancel: {
                    socket.cancel()
                }
                if !Task.isCancelled { await onState("Reconnecting") }
            } catch {
                guard !Task.isCancelled else { break }
                let failure = error as? SlackError
                await onState(failure?.message ?? "Reconnecting")
                delay = max(delay, failure?.retryAfter ?? 0)
            }
            try? await Task.sleep(for: .seconds(delay))
            delay = min(60, delay * 2)
        }
    }

    // A channel can become shared while a task is running. Never rely on the event alone.
    private func checkChannel(_ id: String) async throws {
        guard id.wholeMatch(of: #/[CDG][A-Z0-9]{7,30}/#) != nil else { throw SlackError("Invalid Slack channel.") }
        if id.hasPrefix("D") { return } // A one-to-one DM is bound to its verified sender.
        let response = try await call("conversations.info", query: ["channel": id])
        guard let info = response["channel"] as? Object, info["id"] as? String == id,
              info["is_ext_shared"] as? Bool == false, info["is_shared"] as? Bool != true,
              info["is_pending_ext_shared"] as? Bool != true, info["is_mpim"] as? Bool != true,
              info["is_archived"] as? Bool != true, info["is_member"] as? Bool != false else {
            throw SlackError("Use an internal channel that this Slack app has joined.")
        }
    }

    private func thread(channel: String, root: String, oldest: String, latest: String? = nil) async throws -> [Object] {
        guard isTime(root), isTime(oldest), oldest >= root else { throw SlackError("Invalid Slack thread.") }
        try await checkChannel(channel)
        var query = ["channel": channel, "ts": root, "oldest": oldest, "inclusive": "true", "limit": "15"]
        query["latest"] = latest
        let page = try await call("conversations.replies", query: query)
        guard let messages = page["messages"] as? [Object], page["has_more"] as? Bool != true,
              ((page["response_metadata"] as? Object)?["next_cursor"] as? String ?? "").isEmpty else {
            throw SlackError("The Slack thread changed. Ask again in a new thread.")
        }
        return messages
    }

    /// Recheck the exact saved request before using a later approval or sending a result.
    private func currentMessage(_ event: SlackEvent, bot: String) async throws -> Object? {
        let messages = try await thread(channel: event.channel, root: event.root, oldest: event.ts, latest: event.ts)
        guard let original = messages.first(where: { $0["ts"] as? String == event.ts }),
              original["type"] as? String == "message",
              humanMessage(original, team: event.team, channel: event.channel, bot: bot) == event,
              try await member(event.user, team: event.team) else { return nil }
        return original
    }

    func current(_ event: SlackEvent, bot: String) async throws -> Bool {
        try await currentMessage(event, bot: bot) != nil
    }

    private func plainReply(_ message: Object, event: SlackEvent, addressedTo bot: String? = nil) -> Bool {
        guard message["thread_ts"] as? String == event.root, message["attachments"] == nil,
              let raw = message["text"] as? String, !event.hasFiles, !event.text.hasPrefix("/"),
              event.text.firstMatch(of: #/(?:^|\s)@[\w.-]+|<[@!]/#) == nil else { return false }
        // Socket Mode can deliver a command addressed to this bot. Do not let
        // removing a mention in the middle of a message turn it into a command.
        var body = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let bot {
            let tag = "<@\(bot)>"
            if body.hasPrefix(tag), body.dropFirst(tag.count).first?.isWhitespace == true {
                body.removeFirst(tag.count)
            } else if body.hasSuffix(tag), body.dropLast(tag.count).last?.isWhitespace == true {
                body.removeLast(tag.count)
            }
        }
        return !body.contains("<@") && !body.contains("<!")
    }

    /// The caller must also match the saved sender, thread and time to the open approval.
    func verifiedReply(_ event: SlackEvent, bot: String) async throws -> Bool {
        guard event.ts > event.root, !event.channel.hasPrefix("D"),
              let message = try await currentMessage(event, bot: bot) else { return false }
        return plainReply(message, event: event, addressedTo: bot)
    }

    // A later correction or withdrawal can arrive without a bot mention.
    // Require the owner to be the last human to set the scope, even on pickup.
    func stillCurrent(_ event: SlackEvent, requester: String, bot: String, direct: Bool) async throws -> Bool {
        guard let message = try await currentMessage(event, bot: bot),
              !direct || (message["text"] as? String)?.contains("<@\(bot)>") == true else { return false }
        let replies = try await thread(channel: event.channel, root: event.root, oldest: event.ts)
        return !replies.contains {
            guard let ts = $0["ts"] as? String, ts > event.ts, let user = $0["user"] as? String else { return false }
            return user == event.user || user == requester
        }
    }

    func verifiedPrompt(_ work: Work, bot: String, owner: String, question: String) async throws -> Bool {
        let messages = try await thread(channel: work.channel, root: work.root, oldest: work.cursor, latest: work.cursor)
        guard let prompt = messages.first(where: { $0["ts"] as? String == work.cursor }),
              prompt["thread_ts"] as? String == work.root, prompt["user"] as? String == bot,
              prompt["edited"] == nil, fromWorkspace(prompt, team: work.team),
              let blocks = prompt["blocks"] as? [Object], blocks.count == 2,
              let tag = blocks.first?["text"] as? Object, let body = blocks.last?["text"] as? Object,
              tag["text"] as? String == "<@\(owner)>", body["type"] as? String == "plain_text",
              body["text"] as? String == question else { return false }
        return true
    }

    func reply(team: String, channel: String, root: String, after notice: String,
               user: String, bot: String, ignoring: Set<String>, forApproval: Bool = false) async throws -> SlackEvent? {
        let messages = try await thread(channel: channel, root: root, oldest: notice)
        guard let question = messages.first(where: { $0["ts"] as? String == notice }),
              question["user"] as? String == bot, question["edited"] == nil,
              question["thread_ts"] as? String == root, fromWorkspace(question, team: team),
              let answer = messages.first(where: {
                  guard let ts = $0["ts"] as? String, ts > notice else { return false }
                  // For approvals only, a coworker or app replying first must not
                  // hide the owner's decision. Validate the first owner reply below.
                  if forApproval, $0["user"] as? String != user {
                      if let other = $0["user"] as? String, isUser(other) || other == "USLACKBOT" { return false }
                      if $0["bot_id"] != nil || $0["app_id"] != nil || $0["bot_profile"] != nil { return false }
                  }
                  return !ignoring.contains("\(team)/\(channel)/\(ts)")
              }),
              answer["type"] as? String == "message", answer["user"] as? String == user,
              let event = humanMessage(answer, team: team, channel: channel, bot: bot),
              event.root == root, plainReply(answer, event: event),
              try await member(user, team: team) else { return nil }
        return event
    }

    // The body and notification fallback are always plain text. The only piece of Slack
    // markup is a separate mention supplied by the caller from the owner's settings.
    private func message(channel: String, text: String, mention: String? = nil) throws -> Object {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacing(#/<@[UW][A-Z0-9]{7,30}(?:\|[^>]+)?>|\*{1,3}[UW][A-Z0-9]{7,30}\*{1,3}/#, with: "a teammate")
        guard !clean.isEmpty, clean.utf16.count <= 36_000 else {
            throw SlackError("Use a shorter, nonempty Slack message.")
        }
        var blocks: [Object] = []
        if let mention {
            guard isUser(mention) else { throw SlackError("Check the Slack owner ID.") }
            let tag: Object = ["type": "mrkdwn", "text": "<@\(mention)>", "verbatim": true]
            blocks.append(["type": "section", "text": tag])
        }
        var remaining = clean[...]
        while !remaining.isEmpty {
            var end = remaining.startIndex
            var length = 0
            while end < remaining.endIndex {
                length += remaining[end].utf16.count
                if length > 2900 { break }
                end = remaining.index(after: end)
            }
            guard end != remaining.startIndex else { throw SlackError("Slack could not display this text.") }
            if end < remaining.endIndex, let split = remaining[..<end].lastIndex(where: \.isWhitespace),
               split > remaining.startIndex {
                end = split
            }
            let section: Object = ["type": "plain_text", "text": String(remaining[..<end]), "emoji": false]
            blocks.append(["type": "section", "text": section])
            remaining = remaining[end...].drop(while: \.isWhitespace)
        }
        let fallback = String(clean.prefix(3000)).replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        return ["channel": channel, "text": fallback, "blocks": blocks,
                "mrkdwn": false, "parse": "none", "link_names": false]
    }

    func post(channel: String, root: String?, text: String, id: UUID, mention: String? = nil) async throws -> String {
        guard root.map(isTime) ?? channel.hasPrefix("D") else { throw SlackError("Invalid Slack thread.") }
        var body = try message(channel: channel, text: text, mention: mention)
        if let root { body["thread_ts"] = root }
        body["client_msg_id"] = id.uuidString.lowercased()
        body["unfurl_links"] = false
        body["unfurl_media"] = false
        try await checkChannel(channel)
        let response = try await call("chat.postMessage", body: body)
        guard let ts = response["ts"] as? String, isTime(ts), response["channel"] as? String == channel else {
            throw SlackError("Slack did not confirm delivery.")
        }
        return ts
    }

    func whisper(channel: String, user: String, text: String) async throws {
        guard isUser(user) else { throw SlackError("Check the Slack recipient.") }
        var body = try message(channel: channel, text: text)
        body["user"] = user
        try await checkChannel(channel)
        _ = try await call("chat.postEphemeral", body: body)
    }
}
