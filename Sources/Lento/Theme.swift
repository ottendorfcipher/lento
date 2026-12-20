import SwiftUI

/// Warm practice-room neutrals with one rosin-amber accent. Amber marks the primary action
/// (play) and anything moved away from normal: speed off 100%, pitch shifted, loop on.
enum Theme {
    static let background = Color(red: 0.086, green: 0.078, blue: 0.071)
    static let panel = Color(red: 0.125, green: 0.114, blue: 0.102)
    static let hairline = Color(red: 0.204, green: 0.188, blue: 0.169)
    static let text = Color(red: 0.925, green: 0.902, blue: 0.863)
    static let secondary = Color(red: 0.584, green: 0.553, blue: 0.510)
    static let faint = Color(red: 0.369, green: 0.345, blue: 0.314)
    static let accent = Color(red: 0.851, green: 0.643, blue: 0.255)
    static let warning = Color(red: 0.86, green: 0.42, blue: 0.33)

    static func font(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
        .custom(weight == .bold || weight == .semibold ? "Avenir Next Demi Bold" : "Avenir Next Medium", size: size)
            .weight(weight)
    }

    /// Small spaced capitals used for panel labels.
    static func label(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.custom("Avenir Next Demi Bold", size: 10))
            .tracking(1.6)
            .foregroundStyle(secondary)
    }

    static func readout(_ size: CGFloat) -> Font {
        .custom("Avenir Next Demi Bold", size: size).monospacedDigit()
    }
}

/// A flat panel with a hairline border.
struct Panel<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Theme.label(title)
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline))
    }
}

/// Quiet text button: hairline outline, fills when `active`.
struct ChipStyle: ButtonStyle {
    var active = false
    var accent = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.font(12, .semibold))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(active ? (accent ? Theme.background : Theme.text) : Theme.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(active ? (accent ? Theme.accent : Theme.hairline) : Color.clear)
            )
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(active ? Color.clear : Theme.hairline))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
    }
}

extension ButtonStyle where Self == ChipStyle {
    static var chip: ChipStyle { ChipStyle() }
    static func chip(active: Bool, accent: Bool = false) -> ChipStyle { ChipStyle(active: active, accent: accent) }
}
