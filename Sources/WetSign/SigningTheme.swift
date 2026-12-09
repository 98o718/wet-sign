import SwiftUI
#if os(iOS)
import UIKit
typealias PlatformColor = UIColor
typealias PlatformImage = UIImage
#else
import AppKit
typealias PlatformColor = NSColor
typealias PlatformImage = NSImage
#endif

enum SigningTheme {
    // Light: cool paper with blue ink. Dark: the signing desk at night, ink luminous.
    static let canvas = adaptive(light: 0xF3F5F9, dark: 0x0E1420)
    static let surface = adaptive(light: 0xFFFFFF, dark: 0x171E2D)
    static let text = adaptive(light: 0x182338, dark: 0xE9EEF7)
    static let muted = adaptive(light: 0x526078, dark: 0x9FADC4)
    static let line = adaptive(light: 0xDCE3EF, dark: 0x2B3549)
    static let ink = adaptive(light: 0x1F408F, dark: 0x82A9F2)
    static let tint = adaptive(light: 0xE9EFFB, dark: 0x1D2942)
    static let input = adaptive(light: 0xF5F7FB, dark: 0x101725)
    static let success = adaptive(light: 0x236343, dark: 0x63C295)
    static let successFill = adaptive(light: 0xECF6F0, dark: 0x14271F)
    static let error = adaptive(light: 0xA02F30, dark: 0xE28080)
    static let errorFill = adaptive(light: 0xFBEEEE, dark: 0x2B1819)

    static let panelRadius: CGFloat = 18
    static let controlRadius: CGFloat = 10

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        #if os(iOS)
        return Color(uiColor: UIColor { trait in
            platformColor(trait.userInterfaceStyle == .dark ? dark : light)
        })
        #else
        return Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return platformColor(isDark ? dark : light)
        })
        #endif
    }

    private static func platformColor(_ hex: UInt32) -> PlatformColor {
        let red = CGFloat((hex >> 16) & 0xFF) / 255
        let green = CGFloat((hex >> 8) & 0xFF) / 255
        let blue = CGFloat(hex & 0xFF) / 255
        #if os(iOS)
        return UIColor(red: red, green: green, blue: blue, alpha: 1)
        #else
        return NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
        #endif
    }
}

extension View {
    func signingSurface(radius: CGFloat = SigningTheme.panelRadius, fill: Color = SigningTheme.surface) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        return background(fill, in: shape)
            .overlay { shape.strokeBorder(SigningTheme.line).allowsHitTesting(false) }
    }
}

extension Text {
    /// Uniform placeholder style for every input field: regular face, muted color.
    func signingPlaceholder() -> Text {
        font(.body).foregroundColor(SigningTheme.muted)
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

/// The selected app's icon with iOS-style rounded corners; falls back to a document glyph.
struct AppIcon: View {
    let data: Data?
    var size: CGFloat = 42
    var fallbackSymbol = "doc.zipper"

    var body: some View {
        if let image = data.flatMap(PlatformImage.init(data:)) {
            #if os(iOS)
            icon(Image(uiImage: image))
            #else
            icon(Image(nsImage: image))
            #endif
        } else {
            SigningGlyph(symbol: fallbackSymbol, size: size, fill: SigningTheme.surface)
        }
    }

    private func icon(_ image: Image) -> some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
        return image
            .resizable()
            .interpolation(.high)
            .scaledToFill()
            .frame(width: size, height: size)
            .clipShape(shape)
            .overlay { shape.strokeBorder(SigningTheme.line).allowsHitTesting(false) }
            .accessibilityHidden(true)
    }
}

/// The Wet Sign ink stamp, rendered as a tintable mark so it adapts to the appearance.
struct SigningStamp: View {
    let width: CGFloat
    private static let image: PlatformImage? = {
        #if os(iOS)
        if let named = UIImage(named: "WetSignStamp") { return named }
        return Bundle.main.url(forResource: "WetSignStamp", withExtension: "png")
            .flatMap { UIImage(contentsOfFile: $0.path) }
        #else
        return Bundle.main.url(forResource: "WetSignStamp", withExtension: "png")
            .flatMap { NSImage(contentsOf: $0) }
        #endif
    }()

    var body: some View {
        if let image = Self.image {
            #if os(iOS)
            mark(Image(uiImage: image))
            #else
            mark(Image(nsImage: image))
            #endif
        }
    }

    private func mark(_ image: Image) -> some View {
        image
            .resizable()
            .interpolation(.high)
            .renderingMode(.template)
            .scaledToFit()
            .frame(width: width)
            .foregroundStyle(SigningTheme.ink)
            .accessibilityLabel("Wet Sign")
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
