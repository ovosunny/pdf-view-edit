import AppKit
import SwiftUI
import EditorCore

struct ContinuousPages: NSViewRepresentable {
    @ObservedObject var editor: Editor
    var thumbnails = false
    var inspectorInset: CGFloat = 0

    func makeNSView(context: Context) -> PageScrollView { PageScrollView(thumbnails: thumbnails) }

    func updateNSView(_ view: PageScrollView, context: Context) {
        view.update(from: editor, inspectorInset: inspectorInset)
    }
}

final class PageScrollView: NSScrollView {
    private final class PageColumn: NSView {
        weak var scroller: PageScrollView?
        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }

        override func mouseDown(with event: NSEvent) {
            if scroller?.editor?.isReading == true { window?.makeFirstResponder(self) }
            else { scroller?.beginMarquee(event) }
        }
        override func mouseDragged(with event: NSEvent) { scroller?.updateMarquee(event) }
        override func mouseUp(with event: NSEvent) { scroller?.finishMarquee(event) }
        override func keyDown(with event: NSEvent) {
            if event.keyCode == 51 || event.keyCode == 117 { scroller?.editor?.deleteSelection() }
            else { super.keyDown(with: event) }
        }
    }

    private final class Marquee: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.controlAccentColor.withAlphaComponent(0.15).setFill()
            bounds.fill()
            NSColor.controlAccentColor.setStroke()
            NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
        }
    }

    // AppKit paints the junction of legacy scrollbars in a separate system color.
    private final class ScrollCorner: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) {
            EditorAppearance.canvas.setFill()
            bounds.fill()
        }
    }

    private var markBar: NSHostingView<MarkBar>?
    private let scrollCorner = ScrollCorner()
    private let column = PageColumn()
    private let marquee = Marquee()
    private let thumbnails: Bool
    private var marqueeStart: CGPoint?
    private var views: [CanvasView] = []
    private var pageIDs: [Int] = []
    private var pageSizes: [CGSize] = []
    private weak var editor: Editor?
    private var lastJump: UUID?
    private var lastThumbnailFocus: Int?
    private var lastViewport: CGSize = .zero
    static func pageWidth(available: CGFloat, widest: CGFloat, zoom: CGFloat) -> CGFloat {
        min(widest, max(60, available - 48)) * zoom
    }

    private var lastZoom: CGFloat = 0
    private var lastInset: CGFloat = 0
    private var layoutInProgress = false
    private var observationQueued = false

    init(thumbnails: Bool) {
        self.thumbnails = thumbnails
        super.init(frame: .zero)
        hasVerticalScroller = true
        hasHorizontalScroller = !thumbnails
        // Keep the PDF viewport stable if AppKit switches from overlay to legacy scroll bars.
        autohidesScrollers = thumbnails
        scrollerStyle = .overlay
        EditorScroller.apply(to: self)
        backgroundColor = thumbnails ? EditorAppearance.sidebar : EditorAppearance.canvas
        documentView = column
        column.scroller = self
        column.addSubview(marquee)
        marquee.isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    private var keyMonitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        guard !thumbnails, window != nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleDocumentKey(event) == true ? nil : event
        }
    }

    deinit { if let keyMonitor { NSEvent.removeMonitor(keyMonitor) } }

    // Keep document shortcuts local to this window and leave text input to AppKit.
    private func handleDocumentKey(_ event: NSEvent) -> Bool {
        guard let editor, !editor.exporting,
              let window, event.window === window, window.attachedSheet == nil,
              !editor.sheets.isEmpty else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = event.charactersIgnoringModifiers ?? ""
        let input = window.firstResponder as? NSTextView
        guard input?.hasMarkedText() != true else { return false }
        // Route document commands to this window even when a field owns focus.
        switch (modifiers, key.lowercased()) {
        case ([.shift,.command], "e"):
            if !event.isARepeat { editor.toggleReading() }
            return true
        case ([.option,.command], "s"):
            if !event.isARepeat { editor.togglePages() }
            return true
        case (.command, "f"): editor.requestSearch(); return true
        case (.command, "g"): editor.nextMatch(1); return true
        case ([.shift,.command], "g"): editor.nextMatch(-1); return true
        case (.command, "s"), ([.command,.shift], "s"):
            if !event.isARepeat { editor.savePDF() }
            return true
        default: break
        }
        if let input {
            if editor.showsSearch, modifiers == .shift, [36,76].contains(event.keyCode) {
                editor.nextMatch(-1)
                return true
            }
            guard !input.isFieldEditor, editor.inspector == .text else { return false }
            if modifiers == .command, [36,76].contains(event.keyCode) {
                if editor.validateEdit() { window.makeFirstResponder(column) }
                return true
            }
            return editor.formatKey(event, modifiers)
        }
        if editor.formatKey(event, modifiers) { return true }
        if modifiers == .command || modifiers == [.command,.shift] {
            if key == "+" || key == "=" { editor.stepZoom(1); return true }
            if modifiers == .command {
                if key == "-" { editor.stepZoom(-1); return true }
                if key == "0" { editor.zoom = 1; return true }
                if event.keyCode == 125 || event.keyCode == 126 {
                    if let page = event.keyCode == 125 ? editor.sheets.last : editor.sheets.first { editor.show(page.id) }
                    return true
                }
            }
        }
        if modifiers.isEmpty, !event.isARepeat, !views.contains(where: { $0.hasGesture }),
           !(window.firstResponder is NSControl), editor.toolKey(key) { return true }
        if event.keyCode == 49, modifiers.isEmpty || modifiers == .shift,
           window.firstResponder === column || window.firstResponder is CanvasView || window.firstResponder === window {
            let bounds = contentView.bounds
            let target = bounds.offsetBy(dx: 0, dy: bounds.height * (modifiers.isEmpty ? 0.9 : -0.9))
            scrollDocument(to: target)
            return true
        }
        if modifiers == .command, event.charactersIgnoringModifiers == "d",
           !editor.isReading, !editor.batchVisible {
            editor.addBookmark(page: editor.pageID)
            return true
        }
        guard modifiers.intersection([.command, .control, .option]).isEmpty
        else { return false }
        if !editor.isReading {
            if event.keyCode == 53 && !editor.showsSearch {
                guard editor.validateEdit() else { return true }
                let drawing = views.contains { $0.hasGesture }
                if drawing { views.forEach { $0.cancelGesture() } }
                if marqueeStart != nil {
                    marqueeStart = nil
                    marquee.isHidden = true
                    editor.selectPages([])
                    return true
                }
                if editor.batchVisible { editor.setToolbarTool(nil); return true }
                if let inspector = editor.inspector {
                    editor.toggleToolbarTool(.inspect(inspector))
                    return true
                }
                if editor.selection != nil || !editor.selectedPages.isEmpty {
                    editor.activate(.select)
                    return true
                }
                return drawing
            }
            let canvasFocused = window.firstResponder === column ||
                (window.firstResponder as? CanvasView)?.pageScroller === self
            if canvasFocused && editKey(event, editor: editor) { return true }
            if window.firstResponder is NSSlider || window.firstResponder is NSStepper { return false }
        }
        // The main keyboard often shares + with =. Keypad +/- work directly.
        switch event.charactersIgnoringModifiers {
        case "+", "=": editor.stepZoom(1); return true
        case "-", "−": editor.stepZoom(-1); return true
        default: break
        }
        guard !event.modifierFlags.contains(.shift) else { return false }
        switch event.keyCode {
        case 123: editor.step(-1)
        case 124: editor.step(1)
        case 125, 126:
            let bounds = contentView.bounds
            let step = min(48, bounds.height / 3)
            let target = bounds.offsetBy(dx: 0, dy: event.keyCode == 125 ? step : -step)
            scrollDocument(to: target)
        default: return false
        }
        return true
    }

    private func scrollDocument(to target: CGRect) {
        contentView.scroll(to: contentView.constrainBoundsRect(target).origin)
        reflectScrolledClipView(contentView)
    }

    private func editKey(_ event: NSEvent, editor: Editor) -> Bool {
        let shift = event.modifierFlags.contains(.shift)
        if event.keyCode == 48 {
            guard editor.validateEdit(), let page = editor.index else { return false }
            let marks = editor.sheets.enumerated().flatMap { offset, sheet in
                sheet.marks.map { (offset, $0) }
            }
            guard !marks.isEmpty else { return false }
            let next: Int
            if let current = marks.firstIndex(where: { $0.1.id == editor.selection }) {
                next = (current + (shift ? -1 : 1) + marks.count) % marks.count
            } else if shift {
                next = marks.lastIndex { $0.0 <= page } ?? marks.count - 1
            } else {
                next = marks.firstIndex { $0.0 >= page } ?? 0
            }
            let (index, mark) = marks[next]
            if editor.toolbarTool != .select { editor.toggleToolbarTool(.select) }
            editor.selectMark(mark, on: editor.sheets[index].id, openInspector: false)
            let canvas = views[index]
            window?.makeFirstResponder(canvas)
            let rect = canvas.canvasRect(mark)
            canvas.scrollToVisible(rect.insetBy(dx: -8, dy: -8))
            announce(L10n.format("第 %lld 页，%@", index + 1, mark.accessibleType))
            return true
        }
        guard editor.selection != nil else { return false }
        let step: CGFloat = shift ? 10 : 1
        switch event.keyCode {
        case 36, 76: editor.editSelectedMark()
        case 123: editor.nudge(dx: -step, dy: 0)
        case 124: editor.nudge(dx: step, dy: 0)
        case 125: editor.nudge(dx: 0, dy: -step)
        case 126: editor.nudge(dx: 0, dy: step)
        default: return false
        }
        return true
    }

    private var inspectorInset: CGFloat = 0
    func update(from editor: Editor, inspectorInset: CGFloat = 0) {
        self.inspectorInset = inspectorInset
        self.editor = editor
        if !thumbnails { editor.documentScrollView = self }
        let ids = editor.sheets.map(\.id)
        let sizes = editor.sheets.map(\.size)
        if pageIDs != ids {
            let existing = Dictionary(uniqueKeysWithValues: zip(pageIDs, views))
            for id in Set(pageIDs).subtracting(ids) { existing[id]?.removeFromSuperview() }
            views = ids.map { id in
                if let view = existing[id] { return view }
                let view = CanvasView()
                column.addSubview(view, positioned: .below, relativeTo: marquee)
                return view
            }
            pageIDs = ids
        }
        if pageSizes != sizes || views.contains(where: { $0.frame.isEmpty }) {
            pageSizes = sizes
            lastViewport = .zero
        }
        for (index, (view, sheet)) in zip(views, editor.sheets).enumerated() {
            view.sheet = sheet
            view.editor = editor
            view.pageScroller = self
            view.crosshairEnabled = !thumbnails && editor.isMasking
            if case .signature = editor.tool { view.trackSignature(!thumbnails && !editor.isReading) }
            else { view.trackSignature(false) }
            if thumbnails { view.configureThumbnail(number: index + 1) }
            else { view.configurePage(number: index + 1) }
            view.needsDisplay = true
        }
        arrangeIfNeeded()
        if !thumbnails {
            editor.inlineText?.reposition()
            positionMarkBar()
        }
    }

    // Work in the flipped document column, outside the page drawing and print paths.
    func positionMarkBar() {
        guard !thumbnails, let editor, !editor.isReading, !editor.exporting,
              let edit = editor.markEdit, let index = editor.index, views.indices.contains(index),
              let mark = views[index].sheet?.marks.first(where: { $0.id == edit.id }),
              mark.watermarkGroup == nil else {
            markBar?.removeFromSuperview()
            markBar = nil
            return
        }
        let canvas = views[index]
        let rect = canvas.convert(canvas.canvasRect(mark), to: column)
        let safe = contentView.bounds.insetBy(dx: 8, dy: 6)
        let layout: MarkBar.Layout = safe.width < 175 ? .narrow : safe.width < 280 ? .compact : .full
        let width: CGFloat
        switch (layout, mark.content) {
        case (.narrow, .signature): width = 104
        case (.narrow, _): width = 86
        case (.full, .text): width = 274
        case (_, .redaction): width = min(228, safe.width)
        default: width = 144
        }
        let height: CGFloat = 36
        let top = rect.minY - 10 - height
        let y = top >= safe.minY ? top : rect.maxY + 10
        guard !canvas.hasGesture, safe.intersects(rect), width <= safe.width,
              y + height <= safe.maxY else {
            markBar?.isHidden = true
            return
        }
        if markBar?.rootView.id != mark.id || markBar?.rootView.layout != layout {
            markBar?.removeFromSuperview()
            let host = NSHostingView(rootView: MarkBar(editor: editor, id: mark.id, layout: layout))
            host.sizingOptions = []
            column.addSubview(host, positioned: .above, relativeTo: nil)
            markBar = host
        }
        let x = min(max(safe.minX, rect.midX - width / 2), safe.maxX - width)
        markBar?.frame = CGRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
        markBar?.isHidden = false
    }

    func beginMarquee(_ event: NSEvent) {
        guard let editor, !editor.isReading, !editor.exporting else { return }
        if !thumbnails {
            guard case .select = editor.tool else { return }
        }
        editor.selectPages([])
        window?.makeFirstResponder(column)
        marqueeStart = column.convert(event.locationInWindow, from: nil)
    }

    func updateMarquee(_ event: NSEvent) {
        guard let start = marqueeStart, let editor else { return }
        column.autoscroll(with: event)
        let end = column.convert(event.locationInWindow, from: nil)
        var box = CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y).standardized
        if max(box.width, box.height) < 3 {
            marquee.isHidden = true
            if !editor.selectedPages.isEmpty { editor.selectPages([]) }
            return
        }
        box = box.insetBy(dx: -max(0, 3 - box.width) / 2, dy: -max(0, 3 - box.height) / 2)
        marquee.frame = box
        marquee.isHidden = false
        marquee.needsDisplay = true
        let intersected = Set(zip(pageIDs, views).filter { $0.1.frame.intersects(box) }.map(\.0))
        if intersected != editor.selectedPages { editor.selectPages(intersected) }
    }

    func finishMarquee(_ event: NSEvent) {
        guard marqueeStart != nil else { return }
        updateMarquee(event)
        marqueeStart = nil
        marquee.isHidden = true
    }

    override func layout() {
        super.layout()
        arrangeIfNeeded()
        if !thumbnails {
            editor?.inlineText?.reposition()
            positionMarkBar()
        }
    }

    override func tile() {
        super.tile()
        if scrollerStyle == .legacy, let vertical = verticalScroller, let horizontal = horizontalScroller,
           !vertical.isHidden, !horizontal.isHidden {
            let v = vertical.convert(vertical.bounds, to: self)
            let h = horizontal.convert(horizontal.bounds, to: self)
            scrollCorner.frame = NSRect(x: v.minX, y: h.minY, width: v.width, height: h.height)
            if scrollCorner.superview == nil { addSubview(scrollCorner, positioned: .above, relativeTo: nil) }
        } else {
            scrollCorner.removeFromSuperview()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        backgroundColor = thumbnails ? EditorAppearance.sidebar : EditorAppearance.canvas
        scrollCorner.needsDisplay = true
        views.forEach { $0.needsDisplay = true }
    }

    override func scrollWheel(with event: NSEvent) {
        guard !thumbnails, event.modifierFlags.contains(.command), let editor else {
            super.scrollWheel(with: event)
            return
        }
        guard !editor.exporting, marqueeStart == nil, event.momentumPhase.isEmpty else { return }
        let delta = max(-30, min(30, event.scrollingDeltaY))
        let range = Editor.zoomRange
        let next = max(range.lowerBound, min(range.upperBound,
            editor.zoom * exp(delta * (event.hasPreciseScrollingDeltas ? 0.012 : 0.055))))
        guard next != editor.zoom else { return }
        let cursor = column.convert(event.locationInWindow, from: nil)
        let clip = contentView.bounds
        let anchor = views.indices.first { views[$0].frame.minY <= cursor.y && cursor.y <= views[$0].frame.maxY }
        let oldFrame = anchor.map { views[$0].frame }
        editor.zoom = next
        if let anchor, let oldFrame, !oldFrame.isEmpty {
            arrangeIfNeeded(zoomTarget: { [self] in
                let frame = views[anchor].frame
                let x = (cursor.x - oldFrame.minX) / oldFrame.width
                let y = (cursor.y - oldFrame.minY) / oldFrame.height
                return CGPoint(x: frame.minX + x * frame.width - (cursor.x - clip.minX),
                               y: frame.minY + y * frame.height - (cursor.y - clip.minY))
            })
        } else {
            arrangeIfNeeded()
        }
    }

    // Capture before AppKit resizes the clip view and clamps its old scroll position.
    private struct ModeAnchor {
        let page: Int
        let fraction: CGPoint
        let windowPoint: CGPoint
    }
    private var modeAnchor: ModeAnchor?
    private var restoredModeOrigin: CGPoint?

    func prepareModeChange() {
        modeAnchor = nil
        guard let editor, let i = editor.index, views.indices.contains(i), window != nil else { return }
        let frame = views[i].frame
        let visible = frame.intersection(contentView.bounds)
        guard !visible.isEmpty else { return }
        let point = CGPoint(x: visible.midX, y: visible.midY)
        let fraction = CGPoint(x: (point.x - frame.minX) / frame.width,
                               y: (point.y - frame.minY) / frame.height)
        modeAnchor = ModeAnchor(page: pageIDs[i], fraction: fraction, windowPoint: column.convert(point, to: nil))
    }

    private func arrangeIfNeeded(zoomTarget: (() -> CGPoint)? = nil) {
        guard let editor, !layoutInProgress, contentSize.width > 0, contentSize.height > 0 else { return }
        let viewport = contentSize
        let mustLayout = lastViewport != viewport || lastInset != inspectorInset || (!thumbnails && lastZoom != editor.zoom)
        let mustJump = thumbnails ? lastThumbnailFocus != editor.pageID : editor.scrollRequest != lastJump
        guard mustLayout || mustJump else { return }

        layoutInProgress = true
        defer { layoutInProgress = false }
        if thumbnails {
            if mustLayout {
                lastViewport = viewport
                let height = min(184, max(94, viewport.width - 2))
                var top: CGFloat = 6
                for view in views {
                    view.frame = CGRect(x: 6, y: top, width: max(1, viewport.width - 12), height: height)
                    top += height + 6
                }
                column.setFrameSize(CGSize(width: viewport.width, height: max(viewport.height, top + 1)))
            }
            if marqueeStart == nil, let id = editor.pageID, let index = pageIDs.firstIndex(of: id) {
                lastThumbnailFocus = id
                column.scrollToVisible(views[index].frame.insetBy(dx: 0, dy: -5))
            }
            return
        }
        let focusedIndex = editor.pageID.flatMap { pageIDs.firstIndex(of: $0) }
        var readingOffset: CGFloat = 0
        if !mustJump, lastViewport.width > 0, lastZoom == editor.zoom, let focusedIndex {
            let oldFrame = views[focusedIndex].frame
            if oldFrame.height > 0 {
                readingOffset = (contentView.bounds.minY - oldFrame.minY + 24) / oldFrame.height
            }
        }
        if mustLayout {
            lastViewport = viewport
            lastZoom = editor.zoom
            lastInset = inspectorInset
            let margin: CGFloat = 24
            let gap: CGFloat = 18
            // Fit the document once so mixed paper sizes share the same display width.
            let widest = pageSizes.map(\.width).max() ?? 0
            let pageWidth = Self.pageWidth(available: viewport.width, widest: widest, zoom: editor.zoom)
            let width = max(viewport.width, pageWidth + 2 * margin)
            // Preserve the center from before the inspector opened, up to the available margin.
            let pageX = (width - pageWidth) / 2
            let originX = pageX + min(inspectorInset / 2, max(0, pageX - margin))
            // Extra scroll range lets a match in the very first line clear the floating search bar.
            var y = margin + 44
            for (view, size) in zip(views, pageSizes) {
                let height = pageWidth * (size.height / size.width)
                view.frame = CGRect(x: originX, y: y, width: pageWidth, height: height)
                y += height + gap
            }
            // Leave room to align even a short last page at the top on a thumbnail click.
            // Keep the last page reachable at the same window coordinate with or without the toolbar.
            let topInset = max(0, (window?.contentLayoutRect.maxY ?? 0) - convert(bounds, to: nil).maxY)
            let bottom = views.last.map { $0.frame.minY + viewport.height - margin + topInset } ?? viewport.height
            column.setFrameSize(CGSize(width: width, height: max(viewport.height, y - gap + margin, bottom)))
        }
        lastJump = editor.scrollRequest
        var target = zoomTarget?()
        let restoringMode = modeAnchor != nil && !mustJump && target == nil
        defer { modeAnchor = nil }
        if let anchor = modeAnchor {
            if !mustJump, target == nil, let i = pageIDs.firstIndex(of: anchor.page) {
                let frame = views[i].frame
                let local = contentView.convert(anchor.windowPoint, from: nil)
                let offset = contentView.bounds.origin
                target = CGPoint(x: frame.minX + anchor.fraction.x * frame.width - (local.x - offset.x),
                                 y: frame.minY + anchor.fraction.y * frame.height - (local.y - offset.y))
            }
        }
        if target == nil, let index = focusedIndex {
            let frame = views[index].frame
            if mustJump, !editor.showsSearch, let point = editor.bookmarkTarget {
                target = CGPoint(x: frame.midX - viewport.width / 2,
                                 y: frame.maxY - point.y * frame.height / pageSizes[index].height - 24)
            } else if mustJump, editor.showsSearch, let hit = editor.currentSearchHit, hit.pageID == pageIDs[index] {
                let scaleX = frame.width / pageSizes[index].width
                let scaleY = frame.height / pageSizes[index].height
                target = CGPoint(x: frame.minX + hit.bounds.midX * scaleX - viewport.width / 2,
                                 y: frame.maxY - hit.bounds.midY * scaleY - (viewport.height + 64) / 2)
            } else {
                target = CGPoint(x: frame.midX - viewport.width / 2,
                                 y: frame.minY - 24 + readingOffset * frame.height)
            }
        }
        if let target {
            contentView.scroll(to: contentView.constrainBoundsRect(CGRect(origin: target, size: contentView.bounds.size)).origin)
            restoredModeOrigin = restoringMode ? contentView.bounds.origin : nil
            reflectScrolledClipView(contentView)
        }
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        guard !thumbnails, !layoutInProgress, !observationQueued, !views.isEmpty else { return }
        observationQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.observationQueued = false
            self.updateCurrentPage()
            self.positionMarkBar()
        }
    }

    private func updateCurrentPage() {
        guard let editor, !editor.exporting, editor.scrollRequest == lastJump, !pageIDs.isEmpty else { return }
        // Revealing the preceding page's tail is not a user navigation event.
        if modeAnchor != nil || restoredModeOrigin == contentView.bounds.origin { return }
        restoredModeOrigin = nil
        // A selected mark can be on the second visible page when the inspector opens.
        if editor.selection != nil, let id = editor.pageID, let i = pageIDs.firstIndex(of: id),
           views[i].frame.intersects(contentView.bounds) { return }
        let marker = contentView.bounds.minY + 30
        // Find the first page whose bottom is below the viewport's reading position.
        var low = 0
        var high = views.count
        while low < high {
            let middle = (low + high) / 2
            if views[middle].frame.maxY > marker { high = middle }
            else { low = middle + 1 }
        }
        editor.focus(pageIDs[min(low, pageIDs.count - 1)])
    }
}
