import AppKit
import SwiftUI

private struct KeyboardFocusVisible: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var keyboardFocusVisible: Bool {
        get { self[KeyboardFocusVisible.self] }
        set { self[KeyboardFocusVisible.self] = newValue }
    }
}

extension View {
    func keyboardFocusFeedback() -> some View {
        modifier(KeyboardFocusFeedback())
    }

    func keyboardFocusRing<Outline: InsettableShape>(in outline: Outline) -> some View {
        modifier(KeyboardFocusRing(outline: outline))
    }

    func macSigningButton(
        appearance: SigningButtonStyle.Appearance = .secondary,
        destructive: Bool = false
    ) -> some View {
        buttonStyle(SigningButtonStyle(appearance: appearance, destructive: destructive))
            .keyboardFocusRing(in: Capsule())
    }

    func macPointerFeedback<Outline: Shape>(
        in outline: Outline,
        isPressed: Bool = false,
        scalesOnPress: Bool = true,
        tint: Color = SigningTheme.ink
    ) -> some View {
        modifier(MacPointerFeedback(outline: outline, isPressed: isPressed, scalesOnPress: scalesOnPress, tint: tint))
    }

    @ViewBuilder
    func workspaceGlass(tint: Color? = nil, interactive: Bool = false, in shape: some Shape = Capsule()) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular.tint(tint).interactive(interactive), in: shape)
        } else if let tint {
            background(tint, in: shape)
        } else {
            background(.regularMaterial, in: shape)
        }
    }
}

private struct KeyboardFocusRing<Outline: InsettableShape>: ViewModifier {
    let outline: Outline
    @Environment(\.keyboardFocusVisible) private var keyboardFocusVisible
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        focusEffect(content.focused($focused))
            .overlay {
                if focused && keyboardFocusVisible {
                    outline.strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }

    @ViewBuilder
    private func focusEffect(_ content: some View) -> some View {
        if #available(macOS 14.0, *) {
            content.focusEffectDisabled()
        } else {
            content
        }
    }
}

private struct KeyboardFocusFeedback: ViewModifier {
    @State private var keyboardFocusVisible = false

    func body(content: Content) -> some View {
        focusEffect(content)
            .environment(\.keyboardFocusVisible, keyboardFocusVisible)
            .background(KeyboardInputMonitor { visible in
                if keyboardFocusVisible != visible { keyboardFocusVisible = visible }
            })
    }

    @ViewBuilder
    private func focusEffect(_ content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content.focusEffectDisabled(!keyboardFocusVisible)
        } else {
            content
        }
    }
}

private struct KeyboardInputMonitor: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> InputView { InputView() }

    func updateNSView(_ view: InputView, context: Context) { view.onChange = onChange }

    static func dismantleNSView(_ view: InputView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class InputView: NSView {
        private var monitor: Any?
        var onChange: (Bool) -> Void = { _ in }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) {
                [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                if event.type == .keyDown {
                    if event.keyCode == 48 { self.onChange(true) }
                } else {
                    self.onChange(false)
                }
                return event
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

private struct MacPointerFeedback<Outline: Shape>: ViewModifier {
    let outline: Outline
    let isPressed: Bool
    let scalesOnPress: Bool
    let tint: Color

    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func body(content: Content) -> some View {
        let pressed = enabled && isPressed
        let hovering = enabled && hovered
        let highlight = pressed ? 0.18 : (hovering ? 0.10 : 0)

        content
            .overlay {
                outline.fill(tint.opacity(highlight))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .scaleEffect(pressed && scalesOnPress && !reduceMotion ? 0.975 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: pressed)
            .onHover { hovered = $0 }
    }
}

struct MacGlassButtonStyle: ButtonStyle {
    var tint: Color? = nil
    var foreground = SigningTheme.text
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(enabled ? foreground : SigningTheme.muted)
            .contentShape(Capsule())
            .workspaceGlass(tint: enabled ? tint : nil, interactive: enabled)
            .macPointerFeedback(
                in: Capsule(),
                isPressed: configuration.isPressed,
                tint: tint == nil ? SigningTheme.ink : foreground
            )
    }
}
