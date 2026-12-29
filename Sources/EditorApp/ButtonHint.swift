import SwiftUI
import AppKit

extension View {
    func buttonHint(_ key: LocalizedStringKey) -> some View { buttonHint(Text(key)) }
    @_disfavoredOverload func buttonHint(_ value: String) -> some View { buttonHint(Text(verbatim: value)) }
    func buttonHint(_ text: Text) -> some View {
        modifier(ButtonHint(text: text)).accessibilityHint(text)
    }
}

private struct ButtonHint: ViewModifier {
    let text: Text
    @Environment(\.colorScheme) private var scheme
    @Environment(\.embeddedHints) private var embedded
    @State private var height: CGFloat = 28
    @State private var token = UUID()

    func body(content: Content) -> some View {
        let update: (Bool) -> Void = { inside in
            if inside { HintPanel.shared.schedule(token, text, scheme, height) }
            else { HintPanel.shared.dismiss(token) }
        }
        content.onHover(perform: update)
        .background {
            if embedded { HintTarget(update: update) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .onDisappear { HintPanel.shared.dismiss(token) }
    }
}

// One mouse-transparent panel keeps hints outside clipped sidebars and scroll views.
@MainActor final class HintPanel {
    static let shared = HintPanel()
    private var owner: UUID?
    private var pending: DispatchWorkItem?
    private var monitor: Any?
    private let panel: NSPanel = {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.ignoresMouseEvents = true
        p.hasShadow = true
        p.hidesOnDeactivate = true
        p.isReleasedWhenClosed = false
        p.isExcludedFromWindowsMenu = true
        return p
    }()

    func schedule(_ id: UUID, _ text: Text, _ scheme: ColorScheme, _ height: CGFloat) {
        guard owner != id else { return }
        dismiss()
        guard NSEvent.pressedMouseButtons == 0, let window = NSApp.keyWindow else { return }
        owner = id
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown,.rightMouseDown,.otherMouseDown,.keyDown,.scrollWheel]) { event in
            self.dismiss()
            return event
        }
        NotificationCenter.default.addObserver(self, selector: #selector(windowLostFocus),
            name: NSWindow.didResignKeyNotification, object: window)
        let task = DispatchWorkItem { [weak window] in
            guard self.owner == id, let window, window.isKeyWindow else { return }
            let point = NSEvent.mouseLocation
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) else { return }
            let area = screen.visibleFrame.insetBy(dx: 6, dy: 6)
            let view = NSHostingView(rootView: text.font(.system(size: 12))
                .foregroundStyle(.primary).frame(maxWidth: 320, alignment: .leading)
                .fixedSize(horizontal: true, vertical: true)
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.15)) }
                .environment(\.colorScheme, scheme))
            let size = view.fittingSize
            let x = min(max(point.x - 8, area.minX), area.maxX - size.width)
            // Clear the entire control even when the pointer enters at its top edge.
            let clearance = max(20, min(height, 60) + 4)
            let below = point.y - clearance - size.height
            let y = below < area.minY ? point.y + clearance : below
            self.panel.contentView = view
            self.panel.setFrame(NSRect(origin: CGPoint(x: x, y: y), size: size), display: false)
            window.addChildWindow(self.panel, ordered: .above)
            self.panel.orderFront(nil)
        }
        pending = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: task)
    }

    @objc private func windowLostFocus() { dismiss() }

    func dismiss(_ id: UUID? = nil) {
        guard let owner, id == nil || id == owner else { return }
        self.owner = nil
        pending?.cancel()
        pending = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        NotificationCenter.default.removeObserver(self)
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        panel.contentView = nil
    }
}

// A nested hosting view can miss SwiftUI hover transitions inside the PDF scroll view.
// Track only the visible floating controls, without taking mouse clicks from them.
private struct EmbeddedHintKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var embeddedHints: Bool {
        get { self[EmbeddedHintKey.self] }
        set { self[EmbeddedHintKey.self] = newValue }
    }
}

private struct HintTarget: NSViewRepresentable {
    let update: (Bool) -> Void
    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ view: Target, context: Context) { view.update = update }

    final class Target: NSView {
        var update: ((Bool) -> Void)?
        private static let targets = NSHashTable<Target>.weakObjects()
        private static var monitor: Any?
        private static weak var current: Target?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                Self.targets.remove(self)
                if Self.current === self { Self.current = nil; update?(false) }
                if Self.targets.allObjects.isEmpty, let monitor = Self.monitor {
                    NSEvent.removeMonitor(monitor)
                    Self.monitor = nil
                }
                return
            }
            Self.targets.add(self)
            guard Self.monitor == nil else { return }
            Self.monitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { event in
                let next = Self.targets.allObjects.first { target in
                    target.window === event.window && !target.isHiddenOrHasHiddenAncestor &&
                    target.bounds.contains(target.convert(event.locationInWindow, from: nil)) &&
                    target.visibleRect.contains(target.convert(event.locationInWindow, from: nil))
                }
                if next !== Self.current {
                    Self.current?.update?(false)
                    Self.current = next
                    next?.update?(true)
                }
                return event
            }
        }
    }
}
