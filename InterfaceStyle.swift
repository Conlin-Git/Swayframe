import SwiftUI

extension NSColor {
    static func adaptive(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        }
    }

    static let libraryBackground = NSColor.adaptive(
        light: NSColor(srgbRed: 0.974, green: 0.977, blue: 0.986, alpha: 1),
        dark: NSColor(srgbRed: 0.073, green: 0.082, blue: 0.106, alpha: 1))
}

let panelBackground = Color(nsColor: .libraryBackground)
let panelAccent = Color(nsColor: .adaptive(
    light: NSColor(srgbRed: 0.25, green: 0.33, blue: 0.70, alpha: 1),
    dark: NSColor(srgbRed: 0.61, green: 0.69, blue: 1, alpha: 1)))
let panelSeparator = Color.primary.opacity(0.1)

struct LibraryBrandMark: View {
    private static let artwork = Bundle.main.image(forResource: "LibraryBrandMark.png")

    var body: some View {
        if let artwork = Self.artwork {
            Image(nsImage: artwork)
                .resizable().interpolation(.high).scaledToFit().accessibilityHidden(true)
        }
    }
}

extension View {
    func actionPointer() -> some View { modifier(ActionPointer()) }
}

private struct ActionPointer: ViewModifier {
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        content.overlay {
            if enabled {
                HandCursorRegion().allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}

private struct HandCursorRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> ControlCursorView { ControlCursorView() }
    func updateNSView(_ view: ControlCursorView, context: Context) {}
}

final class ControlCursorView: NSView {
    private var enabledObservation: NSKeyValueObservation?

    override func resetCursorRects() {
        super.resetCursorRects()
        let area = bounds.intersection(visibleRect)
        guard !area.isEmpty, !isHiddenOrHasHiddenAncestor else { return }
        let control = superview as? NSControl
        if control?.isEnabled == false { return }
        addCursorRect(area, cursor: control is NSSlider ? .openHand : .pointingHand)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // AppKit supplies the buttons inside alert sheets and the inline video player.
    static func install(in view: NSView) {
        if let control = view as? NSControl, control is NSButton || control is NSSegmentedControl || control is NSSlider {
            guard !control.subviews.contains(where: { $0 is ControlCursorView }) else { return }
            let region = ControlCursorView(frame: control.bounds)
            region.autoresizingMask = [.width, .height]
            region.setAccessibilityElement(false)
            control.addSubview(region)
            region.enabledObservation = control.observe(\.isEnabled) { [weak region] _, _ in
                Task { @MainActor in
                    if let region { region.window?.invalidateCursorRects(for: region) }
                }
            }
        } else {
            for child in view.subviews { install(in: child) }
        }
    }
}

/// Keeps symbols of different widths on the same centerline and text column.
struct CenteredIconLabelStyle: LabelStyle {
    var iconWidth: CGFloat = 16

    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .center, spacing: 6) {
            configuration.icon.frame(width: iconWidth, height: iconWidth)
            configuration.title.lineLimit(1)
        }
    }
}

struct SurfaceButtonStyle: ButtonStyle {
    var radius: CGFloat = 8

    func makeBody(configuration: Configuration) -> some View {
        Feedback(configuration: configuration, radius: radius)
    }

    private struct Feedback: View {
        let configuration: ButtonStyle.Configuration
        let radius: CGFloat
        @State private var hovered = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let pressed = enabled && configuration.isPressed
            let highlighted = enabled && hovered
            configuration.label
                .overlay {
                    RoundedRectangle(cornerRadius: radius)
                        .fill(Color.primary.opacity(pressed ? 0.12 : highlighted ? 0.06 : 0))
                        .allowsHitTesting(false)
                }
                .contentShape(.rect(cornerRadius: radius))
                .opacity(enabled ? 1 : 0.55)
                .scaleEffect(pressed && !reduceMotion ? 0.985 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: pressed)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: highlighted)
                .onHover { hovered = $0 }
                .actionPointer()
        }
    }
}

struct LibrarySearchField: View {
    let prompt: String
    @Binding var text: String
    var compact = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 7) {
            Image(systemName: "magnifyingglass")
                .frame(width: 16, height: 16).foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(prompt, text: $text).textFieldStyle(.plain).focused($focused)
            Button {
                text = ""
                focused = true
            } label: {
                Image(systemName: "xmark.circle.fill").frame(width: 18, height: 20)
            }
            .buttonStyle(SurfaceButtonStyle(radius: 5)).foregroundStyle(.secondary)
            .opacity(text.isEmpty ? 0 : 1).disabled(text.isEmpty)
            .accessibilityHidden(text.isEmpty).accessibilityLabel("清空搜索")
        }
        .font(.system(size: compact ? 12 : 13))
        .padding(.horizontal, compact ? 8 : 9)
        .frame(height: compact ? 32 : 36)
        .background(Color.primary.opacity(0.07), in: .rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(focused ? panelAccent.opacity(0.65) : .clear)
                .allowsHitTesting(false)
        }
    }
}

struct LibraryToolButton: View {
    let title: String
    let icon: String
    var highlighted = false
    var enabled = true
    var hint: String?
    var showsHoverHint = true
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button {
            hovered = false
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(highlighted ? panelAccent : .primary)
                .frame(width: 32, height: 32)
                .contentShape(.rect)
        }
        .buttonStyle(SurfaceButtonStyle())
        .disabled(!enabled)
        .accessibilityLabel(title)
        .accessibilityHint(hint ?? title)
        .background {
            if showsHoverHint {
                ToolHoverRegion { hovered = $0 }
            }
        }
        .anchorPreference(key: ToolHintKey.self, value: .bounds) { hovered ? ToolHint(text: hint ?? title, anchor: $0) : nil }
    }
}

private struct ToolHoverRegion: NSViewRepresentable {
    let update: (Bool) -> Void
    func makeNSView(context: Context) -> ToolHoverView { ToolHoverView() }
    func updateNSView(_ view: ToolHoverView, context: Context) { view.update = update }
}

final class ToolHoverView: NSView {
    var update: ((Bool) -> Void)?
    private var region: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let region { removeTrackingArea(region) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        region = area
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func mouseEntered(with event: NSEvent) { update?(true) }
    override func mouseExited(with event: NSEvent) { update?(false) }
}

private struct ToolHint {
    let text: String
    let anchor: Anchor<CGRect>
}

private struct ToolHintKey: PreferenceKey {
    static var defaultValue: ToolHint? { nil }
    static func reduce(value: inout ToolHint?, nextValue: () -> ToolHint?) {
        if let next = nextValue() { value = next }
    }
}

extension View {
    func libraryToolHints() -> some View {
        overlayPreferenceValue(ToolHintKey.self) { hint in
            if let hint {
                GeometryReader { geometry in
                    let rect = geometry[hint.anchor]
                    Text(hint.text)
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(panelBackground, in: .rect(cornerRadius: 7))
                        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(panelSeparator) }
                        .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
                        .frame(maxWidth: min(300, max(1, rect.maxX - 8)), alignment: .trailing)
                        .padding(.trailing, max(8, geometry.size.width - rect.maxX))
                        .padding(.top, rect.maxY + 5)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}
