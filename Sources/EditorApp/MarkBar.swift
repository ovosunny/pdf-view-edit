import SwiftUI
import EditorCore

// Only forward changes to the current selection. The inspector owns validation and undo.
struct MarkBar: View {
    @ObservedObject var editor: Editor
    let id: UUID
    enum Layout { case full, compact, narrow }
    let layout: Layout
    @State private var palette = false

    var body: some View {
        if let edit = editor.markEdit, edit.id == id {
            HStack(spacing: 4) {
                Group {
                    if layout == .narrow {
                        narrowControls(edit)
                    } else {
                        switch edit.anchor.content {
                        case .text: textControls(edit.options.textOptions)
                        case .graphic: graphicControls(edit.options.graphics)
                        case .signature:
                            icon("minus", "缩小签名") { editor.scaleSignature(by: 1 / 1.2) }
                            icon("plus", "放大签名") { editor.scaleSignature(by: 1.2) }
                            icon("arrow.triangle.2.circlepath", "替换签名 PNG…") { _ = editor.chooseSignature() }
                        case .redaction:
                            ForEach(RedactionStyle.allCases, id: \.self) { style in
                                Button { change { $0.redactionStyle = style } } label: {
                                    Text(verbatim: style.title).lineLimit(1).minimumScaleFactor(0.7)
                                        .frame(maxWidth: .infinity, minHeight: 26)
                                        .background(edit.options.redactionStyle == style ? Color.accentColor.opacity(0.18) : .clear,
                                                    in: RoundedRectangle(cornerRadius: 5))
                                        .contentShape(Rectangle())
                                }.buttonHint(style.title)
                                .accessibilityAddTraits(edit.options.redactionStyle == style ? .isSelected : [])
                            }
                        case .watermark: EmptyView()
                        }
                    }
                }.disabled(edit.issue != nil)
                Divider().frame(height: 17)
                Button {
                    if editor.selection == id { editor.removeSelection() }
                } label: {
                    Image(systemName: "trash").frame(width: 25, height: 26).contentShape(Rectangle())
                }.buttonHint(edit.anchor.deleteTitle).accessibilityLabel(edit.anchor.deleteTitle)
            }
            .font(.system(size: 12, weight: .medium))
            .buttonStyle(.plain).environment(\.embeddedHints, true)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.primary.opacity(0.16)))
        }
    }

    @ViewBuilder
    private func narrowControls(_ edit: Editor.MarkEdit) -> some View {
        switch edit.anchor.content {
        case .text: color(edit.options.textOptions, graphic: false)
        case .graphic: color(edit.options.graphics.ink, graphic: true)
        case .signature:
            icon("minus", "缩小签名") { editor.scaleSignature(by: 1 / 1.2) }
            icon("plus", "放大签名") { editor.scaleSignature(by: 1.2) }
        case .redaction:
            Menu {
                ForEach(RedactionStyle.allCases, id: \.self) { style in
                    Button(style.title) { change { $0.redactionStyle = style } }
                }
            } label: { Image(systemName: "rectangle.dashed") }
            .menuStyle(.borderlessButton).frame(width: 38).accessibilityLabel("遮盖样式").buttonHint("遮盖样式")
        case .watermark: EmptyView()
        }
    }

    private func change(_ modify: (inout InspectorOptions) -> Void) {
        guard var options = editor.markEdit?.options, editor.selection == id else { return }
        modify(&options)
        editor.updateMarkOptions(options, target: id)
    }

    private func text(_ modify: (inout InspectorOptions.TextOptions) -> Void) {
        guard var value = editor.markEdit?.options.textOptions, editor.selection == id else { return }
        modify(&value)
        editor.updateTextOptions(value, target: id)
    }

    private func icon(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 26, height: 26).contentShape(Rectangle())
        }.buttonHint(L10n.text(label)).accessibilityLabel(L10n.text(label))
    }

    private func color(_ ink: InspectorOptions.TextOptions, graphic: Bool) -> some View {
        Button { palette.toggle() } label: {
            Circle().fill(Color(nsColor: ink.color ?? .black))
                .overlay(Circle().strokeBorder(.secondary.opacity(0.6)))
                .frame(width: 16, height: 16).frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .buttonHint("颜色").accessibilityLabel("颜色")
        .popover(isPresented: $palette) {
            TextColorPalette(cell: 22, selection: ink.selectedHex) { hex in
                palette = false
                if graphic { change { $0.graphics.ink.colorHex = hex } }
                else { text { $0.colorHex = hex } }
            }
        }
    }

    @ViewBuilder
    private func textControls(_ value: InspectorOptions.TextOptions) -> some View {
        if layout == .full {
            Menu {
                Button("系统字体") { text { $0.fontFamily = "" } }
                ForEach(NSFontManager.shared.availableFontFamilies, id: \.self) { family in
                    Button(family) { text { $0.fontFamily = family } }
                }
            } label: {
                Text(verbatim: value.fontFamily.isEmpty ? L10n.text("系统字体") : value.fontFamily)
                    .lineLimit(1).truncationMode(.tail)
            }
            .menuStyle(.borderlessButton).frame(width: 86).buttonHint("字体")
            Menu {
                ForEach(value.faces) { face in
                    Button(L10n.text(face.label)) { text { $0.fontFace = face.id } }
                }
            } label: { Image(systemName: "bold") }
            .menuStyle(.borderlessButton).frame(width: 35).buttonHint("字重").accessibilityLabel("字重")
        }
        Menu {
            ForEach(8...64, id: \.self) { size in
                Button("\(size) pt") { text { $0.fontSize = Double(size) } }
            }
        } label: { Text(verbatim: "\(Int(value.fontSize)) pt") }
        .menuStyle(.borderlessButton).frame(width: 57).buttonHint("字号").accessibilityLabel("字号")
        color(value, graphic: false)
    }

    @ViewBuilder
    private func graphicControls(_ options: GraphicOptions) -> some View {
        let g = options.current
        let opacity = g.kind == .highlight || g.kind == .spotlight
        let diameter = g.kind == .number
        let title = opacity ? "不透明度" : diameter ? "直径" : "粗细"
        let amount = opacity ? g.opacity : diameter ? g.diameter : g.weight
        let range = opacity ? 5...90 : diameter ? 16...80 : g.kind == .marker ? 2...48 : 1...12
        color(options.ink, graphic: true)
        Menu {
            ForEach(range, id: \.self) { n in
                Button(String(n) + (opacity ? "%" : " pt")) {
                    change {
                        if opacity { $0.graphics.current.opacity = CGFloat(n) }
                        else if diameter { $0.graphics.current.diameter = CGFloat(n) }
                        else { $0.graphics.current.weight = CGFloat(n) }
                    }
                }
            }
        } label: { Text(verbatim: String(Int(amount)) + (opacity ? "%" : " pt")) }
        .menuStyle(.borderlessButton).frame(width: 58).buttonHint(L10n.text(title)).accessibilityLabel(L10n.text(title))
    }
}
