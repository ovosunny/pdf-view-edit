import AppKit
import EditorCore

func announce(_ message: String) {
    guard let window = NSApp.keyWindow else { return }
    NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
        .announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue
    ])
}

extension Mark {
    var accessibleType: String {
        switch content {
        case .text: return L10n.text("文字")
        case .watermark: return L10n.text("水印")
        case .signature: return L10n.text("签名")
        case .redaction: return L10n.text("遮盖")
        case .graphic(let g): return L10n.text(g.kind.rawValue)
        }
    }
}

// Never put PDF strings, signature filenames or covered text in the accessibility tree.
private final class MarkElement: NSAccessibilityElement {
    weak var canvas: CanvasView?
    var id: UUID?

    override func accessibilityPerformPress() -> Bool {
        guard let canvas, let editor = canvas.editor, !editor.isReading, !editor.exporting,
              let sheet = canvas.sheet, let mark = sheet.marks.first(where: { $0.id == id }),
              editor.validateEdit() else { return false }
        editor.selectMark(mark, on: sheet.id)
        canvas.window?.makeFirstResponder(canvas)
        return true
    }
}

extension CanvasView {
    func configurePage(number: Int) {
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.format("第 %lld 页", number))
        setAccessibilitySelected(sheet?.id == editor?.pageID)
    }

    func accessibleMarks() -> [Any] {
        guard let sheet, let editor else { return [] }
        return sheet.marks.enumerated().map { index, mark in
            let child = MarkElement()
            child.canvas = self
            child.id = mark.id
            child.setAccessibilityParent(self)
            child.setAccessibilityRole(editor.isReading ? .staticText : .button)
            child.setAccessibilityLabel(L10n.format("标记 %lld，%@", index + 1, mark.accessibleType))
            child.setAccessibilitySelected(editor.selection == mark.id)
            child.setAccessibilityFrameInParentSpace(canvasRect(mark).insetBy(dx: -2, dy: -2))
            return child
        }
    }

    func canvasRect(_ mark: Mark) -> CGRect {
        guard let sheet else { return .zero }
        return mark.rect.applying(CGAffineTransform(scaleX: bounds.width / sheet.size.width,
                                                   y: bounds.height / sheet.size.height))
    }
}
