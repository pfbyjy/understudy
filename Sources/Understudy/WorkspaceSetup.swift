import AppKit
import SwiftUI

/// Registration is a public Slack link. Only the subsequent system sign-in handles OAuth.
struct WorkspaceSetup: View {
    @EnvironmentObject private var model: Coordinator
    @ViewState private var step = Step.connect
    @ViewState private var installerID: String?
    @ViewState private var error: String?

    private enum Step { case connect, browser, copied, existing }

    private let bundledID = Bundle.main.object(forInfoDictionaryKey: "UnderstudySlackClientID") as? String
    private var busy: Bool { model.setupStatus != nil }
    private var ready: Bool { !model.checking && !model.readyAgents.isEmpty && !busy }
    private var registering: Bool { step != .connect }

    var body: some View {
        VStack(spacing: 9) {
            if registering {
                Text(instructions)
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 8) {
                if registering {
                    Button("Back") { move(to: .connect) }
                        .keyboardShortcut(.cancelAction)
                }
                Button(action: continueSetup) {
                    HStack(spacing: 6) {
                        if busy { ProgressView().controlSize(.small) }
                        Text(model.setupStatus ?? (registering ? "Paste Client ID" : "Connect Slack"))
                            .fontWeight(.medium)
                        if !busy && !registering && installerID == nil && bundledID == nil {
                            Image(systemName: "arrow.up.right").font(.callout)
                        }
                    }.frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(!ready)
                if bundledID == nil && !busy {
                    Menu {
                        if step != .existing {
                            Button(installerID == nil ? "Use Existing Setup…" : "Change Client ID…") {
                                move(to: .existing)
                            }
                        }
                        if registering || installerID != nil {
                            Button("Open Slack Setup in Browser", action: openRegistration)
                        }
                        Button("Copy Setup Link", action: copyRegistration)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuIndicator(.hidden).fixedSize().disabled(!ready)
                    .accessibilityLabel("Slack setup options").help("Slack setup options")
                }
            }
            .controlSize(.large)
            if let error {
                Text(error).font(.callout).foregroundStyle(Color.attention)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !model.checking && model.readyAgents.isEmpty {
                Text("Sign in to one agent, then check again.").font(.callout).foregroundStyle(.secondary)
            } else if !registering, !busy, let agent = model.readyAgents.first, !model.checking {
                Text("\(agent.title) will coordinate. You can change this later.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var instructions: String {
        switch step {
        case .browser: return "Create Understudy Setup in Slack. Copy the Client ID from Basic Information, then return here."
        case .copied: return "Link copied. Open it in the browser you use for Slack. Create Understudy Setup and copy the Client ID from Basic Information."
        case .existing: return "Copy the public Client ID for your workspace’s Understudy Setup app."
        case .connect: return ""
        }
    }

    private func move(to next: Step) {
        step = next
        error = nil
        model.problem = nil
    }

    private func continueSetup() {
        guard ready else { return }
        if registering {
            // A user action is required to read the clipboard. Never display its contents.
            guard let value = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  value.wholeMatch(of: #/[0-9]{1,32}\.[0-9]{1,32}/#) != nil else {
                error = "Copy the Client ID in Slack. It has two numbers separated by a dot."
                return
            }
            installerID = value
        }
        guard let id = installerID ?? bundledID else { return openRegistration() }
        move(to: .connect)
        Task { await model.setUpSlack(clientID: id) }
    }

    private func openRegistration() {
        guard let url = Self.creationURL else { return missingManifest() }
        guard NSWorkspace.shared.open(url) else {
            error = "Couldn’t open your browser. Choose Copy Setup Link in Slack setup options."
            return
        }
        move(to: .browser)
    }

    private func copyRegistration() {
        guard let url = Self.creationURL else { return missingManifest() }
        let board = NSPasteboard.general
        board.clearContents()
        guard board.setString(url.absoluteString, forType: .string) else {
            error = "Couldn’t copy the Slack setup link. Try again."
            return
        }
        move(to: .copied)
    }

    private func missingManifest() {
        error = "The Slack setup file is missing or unreadable. Reinstall Understudy."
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
