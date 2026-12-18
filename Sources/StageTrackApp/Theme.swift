import SwiftUI

/// The chrome stays neutral so the camera image sets the ambient color.
/// Orange denotes an action or adjustment, mint a measured/locked state.
enum Desk {
    static let canvas = Color(sRGB: 0x101214)
    static let surface = Color(sRGB: 0x191B1F)
    static let panel = Color(sRGB: 0x202328)
    static let key = Color(sRGB: 0x30343B)
    static let hover = Color(sRGB: 0x414750)
    static let rule = Color(sRGB: 0x393E45)
    static let text = Color(sRGB: 0xF2F4F7)
    static let secondary = Color(sRGB: 0xB6BFC9)
    static let muted = Color(sRGB: 0xADB6C0)
    static let action = Color(sRGB: 0xFFAC62)
    static let lock = Color(sRGB: 0x65E5CA)
    static let warning = Color(sRGB: 0xFF9E90)
    static let hud = Color.black.opacity(0.78)

    static let title = Font.system(size: 19, weight: .semibold)
    static let heading = Font.headline
    static let label = Font.body
    static let detail = Font.callout
    static let meter = Font.system(.callout, design: .monospaced).weight(.medium)
    static let icon = Font.system(size: 15, weight: .medium)
    static let radius: CGFloat = 7
    static let inset: CGFloat = 16
    static let sidebarWidth: CGFloat = 312
    static let minWidth: CGFloat = 390
    static let sidebarThreshold: CGFloat = 980
    static let minHeight: CGFloat = 640
}

private extension Color {
    init(sRGB hex: Int) {
        self.init(.sRGB, red: Double((hex >> 16) & 255) / 255,
                  green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

struct ViewfinderMark: View {
    var body: some View {
        Image(systemName: "viewfinder")
            .font(.system(size: 26, weight: .semibold))
            .overlay { Circle().fill(Desk.action).frame(width: 9, height: 9) }
            .foregroundStyle(Desk.text)
            .accessibilityHidden(true)
    }
}

struct KeyStyle: ButtonStyle {
    var selected = false
    var prominent = false
    var quiet = false

    func makeBody(configuration: Configuration) -> some View {
        Cap(configuration: configuration, selected: selected, prominent: prominent, quiet: quiet)
    }

    private struct Cap: View {
        let configuration: ButtonStyle.Configuration
        let selected: Bool
        let prominent: Bool
        let quiet: Bool
        @State private var hovered = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.colorSchemeContrast) private var contrast

        var body: some View {
            let active = configuration.isPressed || selected
            let background = !enabled ? (quiet ? Color.clear : Desk.key) :
                prominent ? Desk.action : (active ? Desk.action.opacity(0.18) :
                (hovered && enabled ? Desk.hover : (quiet ? Color.clear : Desk.key)))
            configuration.label
                .contentShape(Rectangle())
                .foregroundStyle(!enabled ? Desk.muted : prominent ? Desk.canvas : (active ? Desk.action : Desk.text))
                .background(background, in: RoundedRectangle(cornerRadius: Desk.radius))
                .overlay {
                    RoundedRectangle(cornerRadius: Desk.radius)
                        .strokeBorder(active ? Desk.action : Desk.secondary.opacity(
                            contrast == .increased ? 0.65 : (quiet || prominent ? 0 : 0.12)))
                }
                .brightness(prominent && hovered && enabled ? 0.07 : 0)
                .opacity(enabled ? (configuration.isPressed ? 0.82 : 1) : 0.82)
                .onHover { hovered = $0 }
        }
    }
}

struct SectionLine: View {
    var body: some View {
        Rectangle().fill(Desk.rule).frame(height: 1).accessibilityHidden(true)
    }
}
