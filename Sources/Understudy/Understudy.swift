import ServiceManagement
import SwiftUI

// Use SwiftUI's property wrapper on Macs with command line tools only.
// Some SDKs also expose a State macro whose plugin ships only in Xcode.
typealias ViewState<Value> = SwiftUI.State<Value>

private struct Enrollment: Decodable {
    let owner, bot, app: String
    let claude: String?
}

@main
enum Understudy {
    @MainActor static func main() {
        switch CommandLine.arguments.dropFirst().first {
        case "--connect":
            Task { @MainActor in
                do {
                    let input = try JSONDecoder().decode(Enrollment.self, from: FileHandle.standardInput.readDataToEndOfFile())
                    let model = Coordinator(start: false)
                    try await model.connect(owner: input.owner, botToken: input.bot, appToken: input.app,
                                            claudeKey: input.claude ?? "", start: false)
                    print("Saved Slack connection for @\(model.preferences.name) on this Mac.")
                    exit(0)
                } catch {
                    print((error as? LocalizedError)?.errorDescription ?? "Could not connect. Check the input and Slack permissions.")
                    exit(1)
                }
            }
            dispatchMain()
        case "--status":
            do {
                let (_, archive) = try Storage().load(readOnly: true)
                let prefs = archive.preferences
                print("Coordinator", prefs.lead.title, "·", archive.items.count, "saved requests")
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
                    if work.phase == .failed { print(work.history.last?.text ?? "") }
                }
            } catch { print("Could not read saved requests."); exit(1) }
        default:
            UnderstudyApp.main()
        }
    }
}

private struct UnderstudyApp: App {
    @StateObject private var model = Coordinator()
    @ViewState private var login = SMAppService.mainApp.status == .enabled

    var body: some Scene {
        Window("Understudy", id: "main") {
            WorkspaceView()
                .environmentObject(model)
                .frame(minWidth: 780, minHeight: 540)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 960, height: 690)
        .commands {
            CommandGroup(after: .appSettings) {
                Toggle("Open at Login", isOn: Binding(get: { login }, set: { enabled in
                    do {
                        if enabled { try SMAppService.mainApp.register() }
                        else { try SMAppService.mainApp.unregister() }
                        login = SMAppService.mainApp.status == .enabled
                        if enabled && !login { SMAppService.openSystemSettingsLoginItems() }
                    } catch { model.problem = "Check Login Items in System Settings." }
                }))
            }
        }
        Settings { SetupView().environmentObject(model) }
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
        Text("\(model.items.filter { !$0.phase.closed }.count) open requests")
        Button("Show Understudy") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        SettingsLink { Text("Settings…") }
        Divider()
        Button("Quit Understudy") { NSApp.terminate(nil) }
    }
}
