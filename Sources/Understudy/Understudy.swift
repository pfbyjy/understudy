import SwiftUI

// Use SwiftUI's property wrapper on Macs with command line tools only.
// Some SDKs also expose a State macro whose plugin ships only in Xcode.
typealias ViewState<Value> = SwiftUI.State<Value>

private struct Enrollment: Decodable {
    let owner: String?
    let bot, app: String
    let claude: String?
    let coordinator: LocalAgent?
    let helpers: Set<LocalAgent>?
    let personalSlack: Bool?
}

@main
enum Understudy {
    @MainActor static func main() {
        switch CommandLine.arguments.dropFirst().first {
        case "--desktop":
            let parts = CommandLine.arguments.dropFirst(2)
            var command = parts.joined(separator: " ")
            do {
                if parts.first == "answer" {
                    guard parts.count == 3, isatty(STDIN_FILENO) == 0,
                          let body = try FileHandle.standardInput.read(upToCount: 3001), body.count <= 3000,
                          let reply = String(data: body, encoding: .utf8) else { exit(1) }
                    command += "\n" + reply
                }
                let result = try DesktopLink.request(command)
                print(result)
                if parts.first == "check" { exit(result == "Approved" ? 0 : 1) }
                exit(["Invalid request", "Unavailable", "Stop"].contains(result) ? 1 : 0)
            } catch {
                print("Open the installed Understudy app on this Mac to use the desktop connection.")
                exit(1)
            }
        case "--connect":
            Task { @MainActor in
                do {
                    guard isatty(STDIN_FILENO) == 0 else {
                        throw Notice("Pipe setup data directly from your credential source.")
                    }
                    let input = try JSONDecoder().decode(Enrollment.self, from: FileHandle.standardInput.readDataToEndOfFile())
                    let model = Coordinator(start: false)
                    if let problem = model.problem { throw Notice(problem) }
                    if !model.preferences.bot.isEmpty {
                        guard input.owner == nil || model.preferences.owner == input.owner else {
                            throw Notice("This installation belongs to a different Slack user.")
                        }
                        print("Kept the existing Slack connection and settings. Use Settings to make changes.")
                        exit(0)
                    }
                    try await model.connect(owner: input.owner ?? "", botToken: input.bot, appToken: input.app,
                                            claudeKey: input.claude ?? "", start: false,
                                            coordinator: input.coordinator, helpers: input.helpers,
                                            personalSlack: input.personalSlack == true)
                    print("Saved Slack connection for @\(model.preferences.name) on this Mac.")
                    exit(0)
                } catch is DecodingError {
                    print("Check the setup fields. Agent names are codex, claude and agy.")
                    exit(1)
                } catch {
                    print((error as? LocalizedError)?.errorDescription ?? "Could not connect. Check the input and Slack permissions.")
                    exit(1)
                }
            }
            dispatchMain()
        case "--status":
            do {
                let (keys, archive) = try Storage().load(readOnly: true)
                let prefs = archive.preferences
                let available = Coordinator.installedAgents(hasClaudeKey: keys.claude != nil)
                print(prefs.bot.isEmpty ? "Slack setup needed" : "Saved Slack connection for @\(prefs.name)")
                print("Local agents with required files:", available.isEmpty ? "none" : available.map(\.rawValue).joined(separator: ", "))
                let lead = prefs.bot.isEmpty && !available.contains(prefs.lead) ? "pending agent checks" : prefs.lead.title
                print("Coordinator", lead, "·", archive.items.count, "saved requests")
                print("Helpers:", prefs.helpers.isEmpty ? "none" : prefs.helpers.map(\.rawValue).sorted().joined(separator: ", "))
                let turns = archive.conversation ?? []
                print(turns.count, "owner messages ·", turns.filter { $0.answer != nil && !$0.failed }.count, "completed")
                if archive.personalSlack == true {
                    let inbox = archive.inbox ?? []
                    print(inbox.filter { $0.kind == "Mention" }.count, "mentions ·",
                          inbox.filter { $0.kind == "DM" }.count, "direct messages ·",
                          archive.inboxSince?.ISO8601Format() ?? "sync pending")
                }
                for work in archive.items.suffix(20) {
                    print(work.code, work.phase.rawValue, work.delivery == nil ? "" : "Pending delivery",
                          work.steps.map { $0.agent.rawValue + ($0.result == nil ? " pending" : " done") }.joined(separator: ", "))
                }
            } catch { print("Could not read saved requests."); exit(1) }
        default:
            UnderstudyApp.main()
        }
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    var openWindow: OpenWindowAction?

    // Closing Settings must leave the menu bar and Slack connection running.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // A menu bar app has no Dock tile to restore a closed window. Handle Finder reopens too.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let openWindow else { return true }
        showSettings(using: openWindow)
        return false
    }
}

@MainActor
private func showSettings(using openWindow: OpenWindowAction) {
    openWindow(id: "settings")
    NSApp.activate()
}

private struct UnderstudyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.openWindow) private var openWindow
    @StateObject private var model = Coordinator()

    var body: some Scene {
        Window("Understudy", id: "settings") {
            SetupView().environmentObject(model)
                .onAppear { delegate.openWindow = openWindow }
        }
        .windowResizability(.contentSize)
        .windowToolbarStyle(.unified(showsTitle: false))
        MenuBarExtra {
            MenuItems().environmentObject(model)
        } label: {
            Image(systemName: model.connection == "Connected" ? "theatermasks.fill" : "theatermasks")
                .accessibilityLabel("Understudy")
        }
    }
}

private struct MenuItems: View {
    @EnvironmentObject var model: Coordinator
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(model.connection)
        if let link = model.preferences.slackLink {
            Link("Open Slack", destination: link)
        }
        Button("Settings…") {
            showSettings(using: openWindow)
        }.keyboardShortcut(",")
        Divider()
        Button("Quit Understudy") { NSApp.terminate(nil) }
    }
}
