import AppKit
import SwiftUI

struct SlimScrollView<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            content().background(ScrollAnchor().frame(width: 0, height: 0))
        }
        .scrollIndicators(.never)
    }
}

// Install a trackless scroller above the clip view, without reserving a gutter.
private struct ScrollAnchor: NSViewRepresentable {
    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) { view.attach() }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.scroller.detach() }

    final class Anchor: NSView {
        let scroller = SlimScroller()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attach()
        }

        func attach() {
            guard window != nil, let scroll = enclosingScrollView else { return }
            scroller.attach(to: scroll)
        }
    }
}

private final class SlimScroller: NSScroller {
    private weak var scroll: NSScrollView?
    private var tracking: NSTrackingArea?
    private var dragging = false
    private var hovered = false
    private var pointerInside = false

    override init(frame: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: 12, height: 100))
        scrollerStyle = .legacy
        controlSize = .small
        target = self
        action = #selector(scrollContent)
        setAccessibilityLabel("垂直滚动条")
    }

    required init?(coder: NSCoder) { nil }

    func attach(to scroll: NSScrollView) {
        guard self.scroll !== scroll else { return }
        detach()
        self.scroll = scroll
        let clip = scroll.contentView
        scroll.addSubview(self, positioned: .above, relativeTo: clip)
        scroll.scrollerStyle = .overlay
        clip.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                                               name: NSView.frameDidChangeNotification, object: clip)
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                                               name: NSView.boundsDidChangeNotification, object: clip)
        if let document = scroll.documentView {
            document.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                                                   name: NSView.frameDidChangeNotification, object: document)
        }
        refresh()
    }

    func detach() {
        NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: scroll?.contentView)
        NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: nil)
        removeFromSuperview()
        scroll = nil
    }

    @objc private func refresh() {
        guard let clip = scroll?.contentView, let document = scroll?.documentView else { return }
        let edge = NSRect(x: clip.frame.maxX - 12, y: clip.frame.minY, width: 12, height: clip.frame.height)
        if frame != edge { frame = edge }
        let visible = clip.documentVisibleRect
        let height = document.bounds.height
        let travel = height - visible.height
        let hidden = travel <= 0.5 || visible.height <= 0
        if isHidden != hidden { isHidden = hidden }
        if isEnabled == hidden { isEnabled = !hidden }
        guard !hidden else { return }
        let oldKnob = capsule
        let proportion = min(1, visible.height / height)
        if knobProportion != proportion { knobProportion = proportion }
        let top = document.isFlipped ? visible.minY - document.bounds.minY : document.bounds.maxY - visible.maxY
        let offset = min(1, max(0, top / travel))
        if doubleValue != offset { doubleValue = offset }
        let newKnob = capsule
        guard newKnob != oldKnob else { return }
        setNeedsDisplay(oldKnob.union(newKnob))
        if pointerInside {
            updateHover()
            window?.invalidateCursorRects(for: self)
        }
    }

    @objc private func scrollContent() {
        guard let scroll, let document = scroll.documentView else { return }
        let clip = scroll.contentView
        var visible = clip.documentVisibleRect
        let travel = document.bounds.height - visible.height
        guard travel > 0 else { return }
        let fraction: CGFloat
        switch hitPart {
        case .decrementPage: fraction = doubleValue - visible.height / travel
        case .incrementPage: fraction = doubleValue + visible.height / travel
        default: fraction = doubleValue
        }
        let distance = min(1, max(0, fraction)) * travel
        visible.origin.y = document.isFlipped ? document.bounds.minY + distance : document.bounds.maxY - visible.height - distance
        clip.scroll(to: clip.convert(visible, from: document).origin)
        scroll.reflectScrolledClipView(clip)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeInActiveApp, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    private var capsule: NSRect {
        let knob = rect(for: .knob)
        return NSRect(x: bounds.maxX - 7, y: knob.minY, width: 5, height: knob.height)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard isEnabled, !isHidden, !visibleRect.isEmpty else { return }
        let knob = rect(for: .knob)
        let grip = NSRect(x: bounds.minX, y: knob.minY, width: bounds.width, height: knob.height)
        for (start, end) in [(bounds.minY, grip.minY), (grip.maxY, bounds.maxY)] where end > start {
            addCursorRect(NSRect(x: bounds.minX, y: start, width: bounds.width, height: end - start), cursor: .pointingHand)
        }
        addCursorRect(grip, cursor: dragging ? .closedHand : .openHand)
    }

    private func updateHover(at location: NSPoint? = nil) {
        let point = location ?? window?.mouseLocationOutsideOfEventStream
        let inside = point.map { capsule.contains(convert($0, from: nil)) } ?? false
        if hovered != inside {
            hovered = inside
            needsDisplay = true
        }
    }

    override func mouseEntered(with event: NSEvent) {
        pointerInside = true
        window?.invalidateCursorRects(for: self)
        updateHover(at: event.locationInWindow)
    }
    override func mouseMoved(with event: NSEvent) { updateHover(at: event.locationInWindow) }
    override func mouseExited(with event: NSEvent) {
        pointerInside = false
        hovered = false
        needsDisplay = true
    }
    override func mouseDown(with event: NSEvent) {
        dragging = testPart(event.locationInWindow) == .knob
        if dragging { NSCursor.closedHand.push() }
        needsDisplay = true
        super.mouseDown(with: event)
        if dragging { NSCursor.pop() }
        dragging = false
        window?.invalidateCursorRects(for: self)
        updateHover()
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) { scroll?.scrollWheel(with: event) }

    override func draw(_ dirtyRect: NSRect) {
        guard capsule.height > 0 else { return }
        let active = hovered || dragging
        NSColor.adaptive(light: NSColor(white: active ? 0.36 : 0.78, alpha: 1),
                         dark: NSColor(white: active ? 0.75 : 0.26, alpha: 1)).setFill()
        NSBezierPath(roundedRect: capsule, xRadius: 2.5, yRadius: 2.5).fill()
    }
}
