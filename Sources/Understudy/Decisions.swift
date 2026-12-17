import SwiftUI

struct Decisions: View {
    let onClose: () -> Void
    @EnvironmentObject private var model: Coordinator
    @ViewState private var overClose = false

    var body: some View {
        let pending = model.items.filter { $0.phase == .approval }
        VStack(spacing: 0) {
            header(pending.count)
            if pending.isEmpty {
                VStack(spacing: 13) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.good)
                        .frame(width: 44, height: 44)
                        .background(Color.good.opacity(0.10), in: Circle())
                        .accessibilityHidden(true)
                    Text("All caught up")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.bodyInk)
                }
                .padding(.bottom, 42)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(pending) { work in
                            ApprovalRequest(item: work)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 4)
                    .padding(.bottom, 16)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.rail)
        .overlay(alignment: .leading) { Color.hair.frame(width: 1) }
    }

    private func header(_ count: Int) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Text("Approvals")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.titleInk)
                Text(count.formatted())
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(count > 0 ? Color.violet : Color.subtle)
                    .padding(.horizontal, 6)
                    .frame(minWidth: 19, minHeight: 19)
                    .background(count > 0 ? Color.violet.opacity(0.11) : Color.hair, in: Capsule())
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(overClose ? Color.titleInk : Color.subtle)
                    .frame(width: 26, height: 26)
                    .background(overClose ? Color.hair : .clear, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { overClose = $0 }
            .help("Close approvals")
            .accessibilityLabel("Close approvals")
        }
        .padding(.leading, 19)
        .padding(.trailing, 13)
        .frame(height: 54)
    }
}

private struct ApprovalRequest: View {
    @EnvironmentObject private var model: Coordinator
    let item: Work

    private var request: String {
        item.sources.last?.text ?? item.history.last(where: { $0.author == "Requester" })?.text ?? item.title
    }

    var body: some View {
        let lead = model.preferences.lead
        let name = item.requesterName ?? "Slack teammate"
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.titleInk)
                    .lineLimit(2)
                Spacer(minLength: 0)
                if let link = item.link {
                    Link(destination: link) {
                        HStack(spacing: 3) {
                            Text("Open in Slack")
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.violet)
                    }
                    .fixedSize()
                    .accessibilityLabel("Open \(name)’s request in Slack")
                }
            }
            Text(verbatim: request)
                .font(.system(size: 13))
                .lineSpacing(3)
                .foregroundStyle(Color.titleInk)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Color.hair.frame(height: 1)
            HStack(alignment: .top, spacing: 9) {
                AgentMark(agent: lead, size: 22)
                Text("Let \(lead.title) use this conversation to send one reply in the Slack thread?")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.bodyInk)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button("Decline") { decide(approve: false) }
                    .buttonStyle(DecisionButton(primary: false))
                    .accessibilityHint("Stop \(name)’s request")
                Button("Approve once") { decide(approve: true) }
                    .buttonStyle(DecisionButton(primary: true))
                    .accessibilityHint("Allow one reply to \(name)")
            }
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.paper, in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.hair))
        .accessibilityElement(children: .contain)
    }

    private func decide(approve: Bool) {
        // An owner may already have answered the same question in Slack.
        guard let current = model.items.first(where: { $0.id == item.id }),
              current.phase == .approval, current.sources.last?.ts == item.sources.last?.ts else { return }
        if approve { model.approve(item.id) } else { model.cancel(item.id) }
    }
}

private struct DecisionButton: ButtonStyle {
    let primary: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(primary ? Color.paper : Color.bodyInk)
            .frame(maxWidth: .infinity, minHeight: 30)
            .background(primary ? Color.violet : Color.rail, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
