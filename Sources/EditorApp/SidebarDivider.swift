import AppKit
import SwiftUI

struct SidebarWidths {
    static let divider: CGFloat = 8
    static let leftRange: ClosedRange<CGFloat> = 82...320
    static let rightRange: ClosedRange<CGFloat> = 210...400
    private static let minimumCanvas: CGFloat = 132

    let left: CGFloat
    let right: CGFloat
    let maxLeft: CGFloat
    let maxRight: CGFloat

    init(total: CGFloat, preferredLeft: CGFloat?, preferredRight: CGFloat, showsLeft: Bool, showsRight: Bool, outline: Bool) {
        let dividerSpace = (showsLeft ? Self.divider : 0) + (showsRight ? Self.divider : 0)
        let sidebarSpace = total - Self.minimumCanvas - dividerSpace
        let rightLimit = sidebarSpace - (showsLeft ? Self.leftRange.lowerBound : 0)
        right = showsRight ? Self.clamp(preferredRight, to: Self.rightRange, maximum: rightLimit) : 0
        maxLeft = sidebarSpace - right
        // Keep the canvas usable in narrow windows until the user picks a width.
        let defaultLeft = outline
            ? min(216, max(132, (total * 0.24).rounded()))
            : min(132, max(112, (total * 0.14).rounded()))
        let fittedLeft = showsLeft ? Self.clamp(preferredLeft ?? defaultLeft, to: Self.leftRange, maximum: maxLeft) : 0
        left = fittedLeft
        maxRight = sidebarSpace - fittedLeft
    }

    static func clamp(_ width: CGFloat, to range: ClosedRange<CGFloat>, maximum: CGFloat) -> CGFloat {
        max(range.lowerBound, min(width, range.upperBound, maximum))
    }
}

struct SidebarDivider: NSViewRepresentable {
    let width: CGFloat
    let growsRightward: Bool
    let onResize: (CGFloat) -> Void

    func makeNSView(context: Context) -> Grip { Grip() }

    func updateNSView(_ view: Grip, context: Context) {
        view.sidebarWidth = width
        view.growsRightward = growsRightward
        view.onResize = onResize
    }

    final class Grip: NSView {
        var sidebarWidth: CGFloat = 0
        var growsRightward = true
        var onResize: ((CGFloat) -> Void)?
        private var dragOrigin: CGFloat?
        private var originalWidth: CGFloat = 0

        override var mouseDownCanMoveWindow: Bool { false }

        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

        override func draw(_ dirtyRect: NSRect) {
            let dragging = dragOrigin != nil
            EditorAppearance.sidebar.setFill()
            bounds.fill()
            (dragging ? NSColor.controlAccentColor : EditorAppearance.rule).setFill()
            NSRect(x: bounds.midX - (dragging ? 1 : 0.5), y: 0,
                   width: dragging ? 2 : 1, height: bounds.height).fill()
        }

        override func mouseDown(with event: NSEvent) {
            dragOrigin = event.locationInWindow.x
            originalWidth = sidebarWidth
            needsDisplay = true
        }

        override func mouseDragged(with event: NSEvent) {
            guard let dragOrigin else { return }
            let offset = event.locationInWindow.x - dragOrigin
            onResize?(originalWidth + (growsRightward ? offset : -offset))
        }

        override func mouseUp(with event: NSEvent) {
            mouseDragged(with: event)
            dragOrigin = nil
            needsDisplay = true
        }
    }
}
