import AppKit
import AuthenticationServices
import CryptoKit
import Foundation
import Security

/// Temporary user authorization for the internal setup app. The agent has separate credentials.
@MainActor
enum SlackSignIn {
    private static let redirect = "understudy://oauth/slack"
    private static let scopes = ["app_configurations:write", "managed_apps:install"]
    private static var inProgress = false

    static func authorize(clientID: String, team: String?) async throws -> String {
        guard !inProgress else { throw Notice("Slack sign-in is already open.") }
        guard clientID.wholeMatch(of: #/[0-9]{1,32}\.[0-9]{1,32}/#) != nil else {
            throw Notice("Check the Slack setup app’s client ID.")
        }
        if let team, team.wholeMatch(of: #/T[A-Z0-9]{7,30}/#) == nil {
            throw Notice("Check the Slack workspace.")
        }
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow, window.isVisible else {
            throw Notice("Open the Understudy window to sign in.")
        }
        inProgress = true
        defer { inProgress = false }

        // Slack requires S256 and a user-only grant for a custom callback scheme.
        let state = try nonce()
        let verifier = try nonce()
        let challenge = base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        var request = URLComponents()
        request.scheme = "https"
        request.host = "slack.com"
        request.path = "/oauth/v2/authorize"
        request.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "scope", value: ""),
            URLQueryItem(name: "user_scope", value: scopes.joined(separator: ",")),
            URLQueryItem(name: "redirect_uri", value: redirect),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ]
        if let team { request.queryItems?.append(URLQueryItem(name: "team", value: team)) }
        guard let url = request.url else { throw Notice("Could not start Slack sign-in.") }
        let callback = try await SignInWindow(window: window).open(url)
        guard callback.absoluteString.hasPrefix(redirect + "?"),
              let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              parts.fragment == nil, let parameters = parts.queryItems,
              parameters.filter({ $0.name == "state" }).map(\.value) == [state] else {
            throw Notice("Slack could not confirm this sign-in. Start again.")
        }
        let codes = parameters.filter { $0.name == "code" }
        guard !parameters.contains(where: { $0.name == "error" }),
              codes.count == 1, let code = codes.first?.value,
              code.wholeMatch(of: #/[A-Za-z0-9._~-]{1,4096}/#) != nil else {
            throw Notice("Slack did not authorize setup. Start again when ready.")
        }
        guard !Task.isCancelled else { throw Notice("Slack sign-in was canceled.") }
        return try await exchange(clientID: clientID, team: team, code: code, verifier: verifier)
    }

    private static func nonce() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw Notice("Could not start a secure Slack sign-in.")
        }
        return base64URL(Data(bytes))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func exchange(clientID: String, team: String?, code: String, verifier: String) async throws -> String {
        guard let url = URL(string: "https://slack.com/api/oauth.v2.access"),
              let encodedRedirect = redirect.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
            throw Notice("Could not prepare Slack sign-in.")
        }
        // The code, client ID and verifier have already been restricted to unreserved characters.
        let fields = ["client_id=\(clientID)", "redirect_uri=\(encodedRedirect)",
                      "code=\(code)", "code_verifier=\(verifier)"]
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(fields.joined(separator: "&").utf8)

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: RefuseSignInRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        // Never pass through transport errors, OAuth response bodies or refresh credentials.
        let response = try? await session.data(for: request)
        guard !Task.isCancelled else { throw Notice("Slack sign-in was canceled.") }
        guard let (data, reply) = response, let http = reply as? HTTPURLResponse,
              http.statusCode == 200, http.url == url,
              let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              body["ok"] as? Bool == true else {
            throw Notice("Could not finish Slack sign-in. Check the setup app and try again.")
        }
        guard let workspace = (body["team"] as? [String: Any])?["id"] as? String,
              workspace.wholeMatch(of: #/T[A-Z0-9]{7,30}/#) != nil,
              team == nil || team == workspace else {
            throw Notice("Sign in to the same Slack workspace as Understudy.")
        }
        guard body["access_token"] == nil, body["is_enterprise_install"] as? Bool != true,
              let user = body["authed_user"] as? [String: Any], user["token_type"] as? String == "user",
              let granted = user["scope"] as? String,
              Set(granted.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }) == Set(scopes),
              let token = user["access_token"] as? String, token.hasPrefix("xoxe.xoxp-"),
              !token.contains(where: \.isWhitespace) else {
            throw Notice("Check the setup app’s user permissions and token rotation in Slack.")
        }
        return token
    }
}

@MainActor
private final class SignInWindow: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let window: NSWindow
    private var browser: ASWebAuthenticationSession?
    private var pending: CheckedContinuation<URL, Error>?
    private var timeout: Task<Void, Never>?

    init(window: NSWindow) {
        self.window = window
        super.init()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }

    func open(_ url: URL) async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                guard !Task.isCancelled else { return stop("Slack sign-in was canceled.") }
                let completion: ASWebAuthenticationSession.CompletionHandler = { [weak self] callback, error in
                    let result = error == nil ? callback : nil
                    Task { @MainActor in
                        guard let self, let pending = self.pending else { return }
                        guard let result else { return self.stop("Slack sign-in was canceled.") }
                        self.pending = nil
                        self.timeout?.cancel()
                        self.browser = nil
                        pending.resume(returning: result)
                    }
                }
                let session: ASWebAuthenticationSession
                if #available(macOS 14.4, *) {
                    session = ASWebAuthenticationSession(url: url, callback: .customScheme("understudy"),
                                                         completionHandler: completion)
                } else {
                    session = ASWebAuthenticationSession(url: url, callbackURLScheme: "understudy",
                                                         completionHandler: completion)
                }
                browser = session
                session.presentationContextProvider = self
                guard session.start() else { return stop("Could not open Slack sign-in.") }
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(300)) } catch { return }
                    self?.stop("Slack sign-in timed out. Start again.")
                }
            }
        } onCancel: {
            Task { @MainActor in self.stop("Slack sign-in was canceled.") }
        }
    }

    private func stop(_ message: String) {
        guard let pending else { return }
        self.pending = nil
        timeout?.cancel()
        browser?.cancel()
        browser = nil
        pending.resume(throwing: Notice(message))
    }
}

private final class RefuseSignInRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
