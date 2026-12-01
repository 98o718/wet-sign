import SwiftUI

enum SigningTheme {
    static let canvas = color(0xF3F5F9)
    static let surface = color(0xFFFFFF)
    static let text = color(0x182338)
    static let muted = color(0x526078)
    static let line = color(0xDCE3EF)
    static let ink = color(0x1F408F)
    static let tint = color(0xE9EFFB)
    static let input = color(0xF5F7FB)
    static let success = color(0x236343)
    static let successFill = color(0xECF6F0)
    static let error = color(0xA02F30)
    static let errorFill = color(0xFBEEEE)

    static let panelRadius: CGFloat = 18
    static let controlRadius: CGFloat = 10

    private static func color(_ hex: UInt32) -> Color {
        Color(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

extension View {
    func signingSurface(radius: CGFloat = SigningTheme.panelRadius, fill: Color = SigningTheme.surface) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        return background(fill, in: shape)
            .overlay { shape.strokeBorder(SigningTheme.line).allowsHitTesting(false) }
    }
}

struct SigningGlyph: View {
    let symbol: String
    var size: CGFloat = 38
    var foreground = SigningTheme.ink
    var fill = SigningTheme.tint

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.47, weight: .medium))
            .foregroundStyle(foreground)
            .frame(width: size, height: size)
            .background(fill, in: RoundedRectangle(cornerRadius: size * 0.26))
            .accessibilityHidden(true)
    }
}

struct SigningButtonStyle: ButtonStyle {
    enum Appearance { case secondary, quiet }

    var appearance: Appearance = .secondary
    var destructive = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let color = destructive ? SigningTheme.error : SigningTheme.ink
        let shape = Capsule()

        let label = configuration.label
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, appearance == .quiet ? 8 : 14)
            .frame(minHeight: minimumHeight)
            .foregroundStyle(enabled ? color : SigningTheme.muted)

        #if os(macOS)
        return label
            .contentShape(shape)
            .workspaceGlass(tint: destructive && enabled ? color.opacity(0.14) : nil, interactive: enabled, in: shape)
            .macPointerFeedback(in: shape, isPressed: configuration.isPressed, tint: color)
        #else
        return label.mobileButtonGlass(
            tint: destructive ? color.opacity(0.14) : nil,
            enabled: enabled,
            pressed: configuration.isPressed,
            in: shape
        )
        #endif
    }

    private var minimumHeight: CGFloat {
        #if os(iOS)
        44
        #else
        32
        #endif
    }
}

#if os(iOS)
extension View {
    @ViewBuilder
    func mobileButtonGlass(
        tint: Color? = nil,
        enabled: Bool,
        pressed: Bool,
        in shape: some InsettableShape
    ) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular.tint(enabled ? tint : nil).interactive(enabled), in: shape)
                .contentShape(shape)
        } else {
            let fill = pressed ? SigningTheme.ink.opacity(0.18) : tint ?? .clear
            self.background {
                shape.fill(.regularMaterial)
                    .overlay { shape.fill(enabled ? fill : .clear) }
                    .overlay { shape.strokeBorder(SigningTheme.line) }
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
        }
    }
}
#endif

struct SigningNotice: View {
    let message: String
    var isError = false

    var body: some View {
        let color = isError ? SigningTheme.error : SigningTheme.ink
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: isError ? "exclamationmark.circle.fill" : "info.circle")
                .accessibilityHidden(true)
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.footnote)
        .foregroundStyle(color)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isError ? SigningTheme.errorFill : SigningTheme.tint,
                    in: RoundedRectangle(cornerRadius: SigningTheme.controlRadius))
    }
}
