import AppKit
import EditorCore

// The draft lives on its page until committed. It never enters history as an empty mark.
final class PageTextInput: NSTextView {
    private weak var owner: Editor?
    private(set) var pageID = 0
    private(set) var anchor = CGPoint.zero
    private var closing = false

    static func begin(in canvas: CanvasView, editor: Editor, sheet: Sheet, point: CGPoint) {
        let input = PageTextInput(frame: CGRect(x: 0, y: 0, width: 120, height: 30))
        input.owner = editor
        input.pageID = sheet.id
        input.anchor = point
        input.isRichText = false
        input.importsGraphics = false
        input.allowsUndo = true
        input.isVerticallyResizable = false
        input.isHorizontallyResizable = false
        input.textContainerInset = NSSize(width: 2, height: 2)
        input.textContainer?.lineFragmentPadding = 0
        input.backgroundColor = .white
        input.insertionPointColor = .controlAccentColor
        input.wantsLayer = true
        input.layer?.borderWidth = 1
        input.layer?.borderColor = NSColor.controlAccentColor.cgColor
        input.setAccessibilityLabel(L10n.text("文字内容"))
        editor.inlineText = input
        canvas.addSubview(input)
        input.reposition()
        canvas.window?.makeFirstResponder(input)
    }

    func reposition() {
        guard let canvas = superview as? CanvasView, let page = canvas.sheet,
              let options = owner?.inspectorOptions.textOptions else { return }
        let scale = canvas.bounds.width / page.size.width
        let base = options.font
        let scaled = NSFontManager.shared.convert(base, toSize: base.pointSize * scale)
        if font != scaled && !hasMarkedText() { font = scaled }
        if let ink = options.color, textColor != ink { textColor = ink }
        let size = PDFDrawing.textSize(string.isEmpty ? " " : string, style: TextStyle(font: scaled))
        // Match the PDF text renderer's 4 pt left and 3 pt top insets at every zoom.
        let width = min(canvas.bounds.width, max(min(100, canvas.bounds.width - anchor.x * scale), ceil(size.width) + 4))
        let height = min(canvas.bounds.height, max(28, ceil(size.height) + 10))
        frame = CGRect(x: min(max(0, (anchor.x + 4) * scale - 2), canvas.bounds.width - width),
                       y: min(max(0, (anchor.y - 3) * scale - height + 2), canvas.bounds.height - height),
                       width: width, height: height)
    }

    override func didChangeText() {
        super.didChangeText()
        owner?.scheduleDraft()
        reposition()
    }

    @discardableResult
    func finish(cancel: Bool = false) -> Bool {
        guard !closing, let owner else { return true }
        closing = true
        if !cancel && !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !owner.insertText(string, on: pageID, at: anchor) {
            closing = false
            return false
        }
        owner.inlineText = nil
        if cancel || string.isEmpty { owner.flushDraft() }
        if window?.firstResponder === self { window?.makeFirstResponder(superview) }
        removeFromSuperview()
        return true
    }

    override func cancelOperation(_ sender: Any?) { finish(cancel: true) }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        if !closing {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window?.firstResponder !== self else { return }
                self.finish()
            }
        }
        return true
    }
}
