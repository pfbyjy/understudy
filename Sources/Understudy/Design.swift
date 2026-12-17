import SwiftUI

extension Color {
    static func ink(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        })
    }
    static let paper = ink(0xFFFFFF, 0x19191D)
    static let rail = ink(0xF6F6F9, 0x202025)
    static let titleInk = ink(0x201F2B, 0xF5F4F9)
    static let bodyInk = ink(0x484753, 0xCECDD8)
    static let subtle = ink(0x706E7E, 0xA6A4B1)
    static let violet = ink(0x6749BD, 0xB6A0FF)
    static let good = ink(0x157855, 0x6ED4A6)
    static let attention = ink(0x995411, 0xFFC37B)
    static let hair = ink(0x15132B, 0xF8F5FF).opacity(0.095)
}

extension LocalAgent {
    var hue: Color {
        switch self {
        case .codex: return .ink(0x574BC3, 0xB6ACFF)
        case .claude: return .ink(0xB85427, 0xF6A27C)
        case .agy: return .ink(0x166D9C, 0x7FC5FF)
        }
    }

    var symbol: String {
        switch self {
        case .codex: return "terminal"
        case .claude: return "sun.max.fill"
        case .agy: return "triangle"
        }
    }
}

struct AgentMark: View {
    let agent: LocalAgent
    let size: CGFloat
    var body: some View {
        Image(systemName: agent.symbol)
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(agent.hue)
            .frame(width: size, height: size)
            .background(agent.hue.opacity(0.13), in: RoundedRectangle(cornerRadius: size * 0.31))
            .overlay(RoundedRectangle(cornerRadius: size * 0.31).strokeBorder(agent.hue.opacity(0.08)))
            .accessibilityHidden(true)
    }
}
