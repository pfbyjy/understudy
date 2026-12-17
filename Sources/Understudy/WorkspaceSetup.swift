import SwiftUI
import WebKit

/// Used only when the workspace has not provided the public setup app ID.
struct WorkspaceSetup: View {
    let onReady: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var pageError: String?
    @ViewState private var pasteError = false
    @ViewState private var finished = false

    private var size: CGSize {
        let screen = (NSApp.mainWindow?.screen ?? NSScreen.main)?.visibleFrame.size
            ?? CGSize(width: 960, height: 690)
        return CGSize(width: min(880, screen.width - 60), height: min(660, screen.height - 100))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                UnderstudyMark(size: 36)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Set up this Slack workspace")
                        .font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Text("Understudy Setup can create and install its own agent apps. Your Slack admin’s rules still apply.")
                        .foregroundStyle(Color.bodyInk).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(20)
            Divider()
            if let url = Self.creationURL, pageError == nil {
                SlackRegistrationPage(url: url, error: $pageError)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 13) {
                    Text(pageError ?? "The Slack setup file is missing or unreadable. Reinstall Understudy.")
                        .multilineTextAlignment(.center)
                    if pageError != nil {
                        Button("Try again") { pageError = nil }
                    }
                }
                .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack(spacing: 12) {
                Text(pasteError
                     ? "Copy the public Client ID from Basic Information. It has two numbers separated by a dot."
                     : "Review the app in Slack. Copy its public Client ID from Basic Information or use the ID your admin gave you.")
                    .foregroundStyle(pasteError ? Color.attention : Color.bodyInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Paste Client ID", action: pasteID)
                    .buttonStyle(.borderedProminent)
                    .disabled(finished)
            }
            .padding(18)
        }
        .frame(width: size.width, height: size.height)
        .font(.system(size: 13)).foregroundStyle(Color.titleInk)
        .background(Color.paper).tint(Color.violet)
    }

    private func pasteID() {
        guard !finished else { return }
        guard let value = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              value.wholeMatch(of: #/[0-9]{1,32}\.[0-9]{1,32}/#) != nil else {
            pasteError = true
            return
        }
        finished = true
        onReady(value)
    }

    private static let creationURL: URL? = {
        guard let file = Bundle.main.url(forResource: "manager-manifest", withExtension: "json"),
              let data = try? Data(contentsOf: file),
              let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let compact = try? JSONSerialization.data(withJSONObject: manifest, options: [.withoutEscapingSlashes]),
              let encoded = String(decoding: compact, as: UTF8.self).addingPercentEncoding(withAllowedCharacters: .alphanumerics)
        else { return nil }
        return URL(string: "https://api.slack.com/apps?new_app=1&manifest_json=" + encoded)
    }()
}

/// Slack handles sign-in and review. There is no script bridge or access to the page contents.
private struct SlackRegistrationPage: NSViewRepresentable {
    let url: URL
    @Binding var error: String?

    func makeCoordinator() -> Navigation { Navigation(error: $error) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let page = WKWebView(frame: .zero, configuration: config)
        page.navigationDelegate = context.coordinator
        page.load(URLRequest(url: url))
        return page
    }

    func updateNSView(_ page: WKWebView, context: Context) {}

    static func dismantleNSView(_ page: WKWebView, coordinator: Navigation) {
        page.navigationDelegate = nil
        page.stopLoading()
    }

    @MainActor
    final class Navigation: NSObject, WKNavigationDelegate {
        @Binding var error: String?
        init(error: Binding<String?>) { _error = error }

        private func permitted(_ url: URL?) -> Bool {
            guard let url, url.scheme == "https", let host = url.host?.lowercased(),
                  url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return false }
            return host == "slack.com" || host.hasSuffix(".slack.com")
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let frame = action.targetFrame, !action.shouldPerformDownload else { return .cancel }
            guard permitted(action.request.url) else {
                if frame.isMainFrame { error = "This sign-in leaves Slack. Ask your admin for the public Client ID." }
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            guard permitted(response.response.url), response.canShowMIMEType else {
                if response.isForMainFrame { error = "Slack could not show the setup page." }
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError failure: Error) {
            failed(failure)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError failure: Error) {
            failed(failure)
        }

        private func failed(_ failure: Error) {
            if (failure as? URLError)?.code != .cancelled && error == nil {
                error = "Couldn’t load Slack. Check your connection or use your admin’s public Client ID."
            }
        }
    }
}
