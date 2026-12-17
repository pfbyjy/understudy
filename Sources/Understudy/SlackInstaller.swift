import Foundation
import Security

enum SlackInstaller {
    private typealias Object = [String: Any]

    static func install(token: String, expectedOwner: String?, expectedTeam: String?,
                        existingBot: String?) async throws -> (owner: String, app: String, bot: String) {
        guard existingBot == nil else {
            throw Notice("Slack is already connected.")
        }
        guard token.hasPrefix("xoxp-") || token.hasPrefix("xoxe.xoxp-"),
              !token.contains(where: \.isWhitespace) else {
            throw Notice("Sign in to Slack with your workspace account.")
        }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: RefuseRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        func call(_ method: String, _ body: Object) async throws -> Object {
            try Task.checkCancellation()
            var request = URLRequest(url: URL(string: "https://slack.com/api/\(method)")!, timeoutInterval: 25)
            request.httpMethod = "POST"
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            guard let (data, response) = try? await session.data(for: request),
                  let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let result = try? JSONSerialization.jsonObject(with: data) as? Object else {
                throw Notice("Couldn’t confirm Slack setup. Check your connection and try again.")
            }
            if method == "auth.test", let header = http.value(forHTTPHeaderField: "x-oauth-scopes") {
                let scopes = Set(header.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
                guard scopes.contains("app_configurations:write"), scopes.contains("managed_apps:install") else {
                    throw Notice("Slack hasn’t granted setup permission. Check the installer with your workspace admin.")
                }
            }
            return result
        }

        let auth = try await call("auth.test", [:])
        guard auth["ok"] as? Bool == true, auth["bot_id"] == nil, auth["is_enterprise_install"] as? Bool != true,
              let owner = auth["user_id"] as? String, owner.wholeMatch(of: #/[UW][A-Z0-9]{7,30}/#) != nil,
              let team = auth["team_id"] as? String, team.wholeMatch(of: #/T[A-Z0-9]{7,30}/#) != nil,
              expectedOwner == nil || owner == expectedOwner, expectedTeam == nil || team == expectedTeam else {
            throw Notice("Choose the same Slack account and a single workspace.")
        }
        guard let handle = (auth["user"] as? String)?.lowercased(),
              handle.wholeMatch(of: #/[a-z0-9._-]{1,74}/#) != nil else {
            throw Notice("Couldn’t confirm your Slack name. Check your workspace account.")
        }
        let manifest = try configuration(name: handle + ".agent")
        let receipt = Receipt(account: "\(team).\(owner)")
        let id: String
        var socketToken: String?
        try Task.checkCancellation()
        if let saved = try receipt.reserve() {
            guard saved.name == handle + ".agent", saved.scopes == manifest.scopes else {
                throw Notice("A previous setup used a different app name or permissions. Check the existing app in Slack.")
            }
            id = saved.id
            socketToken = saved.app
            if let bot = saved.bot { return (owner, saved.app, bot) }
        } else {
            // Never repeat a creation with an unknown outcome, even after a crash.
            let created: Object
            do {
                created = try await call("apps.manifest.create", [
                    "manifest": manifest.json, "team_id": team, "generate_app_token": true
                ])
            } catch { throw receipt.uncertain }
            if created["ok"] as? Bool == false,
               let error = created["error"] as? String,
               ["missing_scope", "invalid_auth", "invalid_manifest", "restricted_action",
                "access_denied", "not_allowed_token_type"].contains(error) {
                receipt.release()
                throw Notice("Slack declined setup. Check the installer permissions with your workspace admin.")
            }
            guard created["ok"] as? Bool == true, let appID = created["app_id"] as? String,
                  appID.wholeMatch(of: #/A[A-Z0-9]{7,30}/#) != nil,
                  created["team_id"] == nil || created["team_id"] as? String == team,
                  created["is_enterprise_install"] as? Bool != true else { throw receipt.uncertain }
            id = appID
            guard let app = created["app_token"] as? String, app.hasPrefix("xapp-"),
                  !app.contains(where: \.isWhitespace) else { throw receipt.uncertain }
            socketToken = app
            try receipt.record(Pending(account: receipt.account, name: handle + ".agent", scopes: manifest.scopes,
                                       id: id, app: app, bot: nil))
            // Only set the initial icon on the app just created. Leave existing apps alone.
            await setInitialIcon(appID: appID, token: token, session: session)
        }
        let installed = try await call("apps.managedInstall", [
            "app_id": id, "team_id": team, "bot_scopes": manifest.scopes, "request_approval": false
        ])
        if let reason = installed["error"] as? String {
            if reason.hasPrefix("app_approval_request") || reason == "admin_approval_required" {
                throw Notice("Slack requires admin approval for this app. Try again after approval.")
            }
            throw Notice("Slack couldn’t install the app. Check its permissions and retry with the same account.")
        }
        guard installed["ok"] as? Bool == true, installed["app_id"] as? String == id,
              installed["team_id"] as? String == team, installed["is_enterprise_install"] as? Bool != true,
              installed["team_ids"] == nil || installed["team_ids"] as? [String] == [team],
              let tokens = installed["api_access_tokens"] as? Object,
              let bot = tokens["bot_access_token"] as? String, bot.hasPrefix("xoxb-"),
              let app = (tokens["app_level_token"] as? String) ?? (installed["app_level_token"] as? String) ?? socketToken,
              app.hasPrefix("xapp-"), !app.contains(where: \.isWhitespace), !bot.contains(where: \.isWhitespace) else {
            throw Notice("Couldn’t verify the Slack installation. Check the existing app in Slack.")
        }
        try receipt.record(Pending(account: receipt.account, name: handle + ".agent", scopes: manifest.scopes,
                                   id: id, app: app, bot: bot))
        return (owner, app, bot)
    }

    // Artwork is optional. A failed upload must not strand an otherwise usable installation.
    private static func setInitialIcon(appID: String, token: String, session: URLSession) async {
        guard !Task.isCancelled,
              let file = Bundle.main.url(forResource: "understudy", withExtension: "png"),
              let icon = try? Data(contentsOf: file) else { return }
        let boundary = UUID().uuidString
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"app_id\"\r\n\r\n\(appID)\r\n".utf8)
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"understudy.png\"\r\n".utf8))
        body.append(Data("Content-Type: image/png\r\n\r\n".utf8))
        body.append(icon)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var request = URLRequest(url: URL(string: "https://slack.com/api/apps.icon.set")!, timeoutInterval: 8)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        _ = try? await session.upload(for: request, from: body)
    }

    // Only remove the recovery copy once the connection and its metadata are durable.
    static func finish(owner: String, team: String) {
        Receipt(account: "\(team).\(owner)").release()
    }

    private static func configuration(name: String) throws -> (json: String, scopes: [String]) {
        guard let url = Bundle.main.url(forResource: "slack-manifest", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              var manifest = try? JSONSerialization.jsonObject(with: data) as? Object,
              var display = manifest["display_information"] as? Object,
              var features = manifest["features"] as? Object, var bot = features["bot_user"] as? Object,
              let settings = manifest["settings"] as? Object, settings["socket_mode_enabled"] as? Bool == true,
              settings["org_deploy_enabled"] as? Bool == false,
              let oauth = manifest["oauth_config"] as? Object, let scopes = oauth["scopes"] as? Object,
              scopes["user"] == nil, let botScopes = scopes["bot"] as? [String], !botScopes.isEmpty else {
            throw Notice("Reinstall Understudy to restore the Slack app configuration.")
        }
        display["name"] = name
        bot["display_name"] = name
        features["bot_user"] = bot
        manifest["features"] = features
        manifest["display_information"] = display
        return (String(decoding: try JSONSerialization.data(withJSONObject: manifest), as: UTF8.self), botScopes)
    }

    // The login Keychain retains the new app's tokens across interrupted setup.
    // The manager's user token never enters this record.
    private struct Pending: Codable {
        let account, name: String
        let scopes: [String]
        let id, app: String
        let bot: String?
    }

    private struct Receipt {
        let account: String
        let uncertain = Notice("Slack may already have created your app. Check your Slack apps before trying again.")
        var query: Object {
            [kSecClass as String: kSecClassGenericPassword,
             kSecAttrService as String: "app.understudy.Understudy.ManagedApp",
             kSecAttrAccount as String: account]
        }

        func reserve() throws -> Pending? {
            var item = query
            item[kSecValueData as String] = Data("creating".utf8)
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            switch SecItemAdd(item as CFDictionary, nil) {
            case errSecSuccess: return nil
            case errSecDuplicateItem:
                var lookup = query
                lookup[kSecReturnData as String] = true
                var value: CFTypeRef?
                guard SecItemCopyMatching(lookup as CFDictionary, &value) == errSecSuccess,
                      let data = value as? Data, let saved = try? JSONDecoder().decode(Pending.self, from: data),
                      saved.account == account, saved.id.wholeMatch(of: #/A[A-Z0-9]{7,30}/#) != nil,
                      saved.app.hasPrefix("xapp-"), saved.bot?.hasPrefix("xoxb-") != false else { throw uncertain }
                return saved
            default: throw Notice("Unlock the login keychain before connecting Slack.")
            }
        }

        func release() { SecItemDelete(query as CFDictionary) }

        func record(_ pending: Pending) throws {
            let fields = [kSecValueData as String: try JSONEncoder().encode(pending)]
            guard SecItemUpdate(query as CFDictionary, fields as CFDictionary) == errSecSuccess else { throw uncertain }
        }
    }

    private final class RefuseRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
