import AppKit
import SwiftUI

// Draw only the thumb. AppKit keeps its full hit area, tracking and overlay fade.
final class EditorScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }

    private weak var host: NSScrollView?
    private var edge: NSTrackingArea?
    private var hovering = false
    private var dragging = false
    private var hideTimer: Timer?
    private var lastPosition: CGFloat = 0
    private var vertical: Bool { frame.height > frame.width }

    override var scrollerStyle: NSScroller.Style {
        didSet {
            guard oldValue != scrollerStyle else { return }
            hideTimer?.invalidate()
            alphaValue = scrollerStyle == .overlay || hovering ? 1 : 0
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hideTimer?.invalidate()
        hovering = false
        NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: self)
        if let edge { host?.removeTrackingArea(edge) }
        edge = nil
        guard window != nil, let scroll = host else { return }
        let clip = scroll.contentView
        lastPosition = vertical ? clip.bounds.minY : clip.bounds.minX
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(didScroll),
                                               name: NSView.boundsDidChangeNotification, object: clip)
        alphaValue = scrollerStyle == .overlay ? 1 : 0
        postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(updateEdge),
                                               name: NSView.frameDidChangeNotification, object: self)
        updateEdge()
    }

    @objc private func updateEdge() {
        guard let host, window != nil else { return }
        // Track the edge on the parent so the hidden thumb needn't intercept clicks.
        var strip = convert(bounds, to: host)
        if vertical {
            strip.origin.x = strip.midX - 9
            strip.size.width = 18
        } else {
            strip.origin.y = strip.midY - 9
            strip.size.height = 18
        }
        if edge?.rect == strip { return }
        if let edge { host.removeTrackingArea(edge) }
        let area = NSTrackingArea(rect: strip, options: [.activeInKeyWindow, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        host.addTrackingArea(area)
        edge = area
    }

    @objc private func didScroll() {
        guard let clip = host?.contentView else { return }
        let position = vertical ? clip.bounds.minY : clip.bounds.minX
        guard position != lastPosition else { return }
        lastPosition = position
        if scrollerStyle == .legacy { reveal() }
    }

    override func mouseEntered(with event: NSEvent) {
        guard event.trackingArea === edge else { super.mouseEntered(with: event); return }
        hovering = true
        reveal()
    }

    override func mouseExited(with event: NSEvent) {
        guard event.trackingArea === edge else { super.mouseExited(with: event); return }
        hovering = false
        scheduleHide()
    }

    override func mouseDown(with event: NSEvent) {
        dragging = true
        reveal()
        super.mouseDown(with: event)
        dragging = false
        scheduleHide()
    }

    private func reveal() {
        hideTimer?.invalidate()
        if scrollerStyle == .overlay {
            if hovering { host?.flashScrollers() }
            return
        }
        alphaValue = 1
        scheduleHide()
    }

    private func scheduleHide() {
        hideTimer?.invalidate()
        guard !hovering, !dragging, scrollerStyle == .legacy else { return }
        hideTimer = Timer.scheduledTimer(withTimeInterval: 0.75, repeats: false) { [weak self] _ in
            guard let self, self.scrollerStyle == .legacy else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                self.animator().alphaValue = 0
            }
        }
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    override func drawKnob() {
        let slot = rect(for: .knobSlot)
        var thumb = rect(for: .knob)
        guard !thumb.isEmpty, isEnabled else { return }
        let vertical = slot.height > slot.width
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let active = hitPart == .knob || contrast
        let width = min(active ? 7 : 5, vertical ? thumb.width : thumb.height)
        if vertical {
            thumb.origin.x = thumb.midX - width / 2
            thumb.size.width = width
        } else {
            thumb.origin.y = thumb.midY - width / 2
            thumb.size.height = width
        }
        NSColor.labelColor.withAlphaComponent(contrast ? 0.65 : active ? 0.38 : 0.20).setFill()
        NSBezierPath(roundedRect: thumb, xRadius: width / 2, yRadius: width / 2).fill()
    }

    static func apply(to scroll: NSScrollView) {
        if scroll.hasVerticalScroller, !(scroll.verticalScroller is EditorScroller) {
            let bar = EditorScroller(frame: NSRect(x: 0, y: 0, width: 15, height: 100))
            bar.host = scroll
            scroll.verticalScroller = bar
        }
        if scroll.hasHorizontalScroller, !(scroll.horizontalScroller is EditorScroller) {
            let bar = EditorScroller(frame: NSRect(x: 0, y: 0, width: 100, height: 15))
            bar.host = scroll
            scroll.horizontalScroller = bar
        }
    }
}

// Scope the SwiftUI bridge to the inspector, leaving system file panels untouched.
struct InspectorScrollStyle: NSViewRepresentable {
    final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let scroll = enclosingScrollView { EditorScroller.apply(to: scroll) }
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {}
}
