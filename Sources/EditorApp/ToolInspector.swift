import AppKit
import EditorCore
import SwiftUI

enum InspectorTool: String {
    case text = "添加文字"
    case signature = "添加签名"
    case watermark = "添加水印"
    case graphic = "添加标注"
    case redaction = "添加遮盖"

    var editingTitle: String {
        switch self {
        case .text: return "修改文字"
        case .signature: return "修改签名"
        case .watermark: return "修改水印"
        case .graphic: return "修改标注"
        case .redaction: return "修改遮盖"
        }
    }
}

struct InspectorOptions {
    struct TextOptions: Equatable {
        var draft = ""
        var fontSize = 16.0
        var fontFamily = ""
        var fontFace = ""
        // Automatic ink stays black on the PDF, even when the editor is dark.
        var colorHex: String?
        var colorInput: String {
            get { colorHex ?? "000000" }
            set { colorHex = newValue }
        }
        var color: NSColor? { Self.parseColor(colorInput) }
        var selectedHex: String? {
            guard let colorHex else { return nil }
            return color == nil ? "" : colorHex.trimmingCharacters(in: .whitespacesAndNewlines).suffix(6).uppercased()
        }

        static func hex(fromSRGB color: NSColor) -> String {
            [color.redComponent, color.greenComponent, color.blueComponent]
                .map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
        }

        static func parseColor(_ input: String) -> NSColor? {
            let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
            let digits = value.first == "#" ? value.dropFirst() : value[...]
            guard digits.utf8.count == 6,
                  digits.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
                  let rgb = UInt32(digits, radix: 16) else { return nil }
            return NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
    }

    var graphics = GraphicOptions()
    var numberInput: String?
    var textOptions = TextOptions()
    var signatureName: String?
    var watermarkText = ""
    var allPages = false
    var tiledWatermark = false
    var watermarkSize: Double = 36
    var watermarkSpacing: Double = 40
    var watermarkOpacity: Double = 24
    var redactionStyle = RedactionStyle.black

    var watermark: Watermark {
        Watermark(watermarkText.trimmingCharacters(in: .whitespacesAndNewlines), tiled: tiledWatermark,
                  size: watermarkSize, spacing: watermarkSpacing, opacity: watermarkOpacity / 100)
    }
}

private struct InspectorFieldStyle: ViewModifier {
    @Environment(\.colorScheme) private var appearance

    func body(content: Content) -> some View {
        let night = appearance == .dark
        let fill = night ? Color.primary.opacity(0.08) : Color(nsColor: .textBackgroundColor)
        let border = night ? Color(nsColor: EditorAppearance.rule) : Color.secondary.opacity(0.22)
        let shape = RoundedRectangle(cornerRadius: 4)
        return content.background(fill, in: shape)
            .overlay { shape.strokeBorder(border).allowsHitTesting(false) }
    }
}

struct ToolInspector: View {
    @Environment(\.colorScheme) private var appearance
    @ObservedObject var editor: Editor
    @FocusState private var invalidField: Editor.InvalidField?
    @State private var draftFocus: UUID?
    @State private var showsPalette = false
    @State private var inspectorBottom: CGFloat = 0
    @State private var colorButtonFrame: CGRect = .zero
    let tool: InspectorTool
    let close: () -> Void

    private var options: InspectorOptions { editor.markEdit?.options ?? editor.inspectorOptions }
    private var markBinding: Binding<InspectorOptions> {
        let target = editor.markEdit?.id
        return Binding(get: { options }, set: { editor.updateMarkOptions($0, target: target) })
    }
    private var textOptions: InspectorOptions.TextOptions {
        tool == .graphic ? options.graphics.ink : options.textOptions
    }

    // Ignore late writes from a field that belonged to a different selection.
    private var textBinding: Binding<InspectorOptions.TextOptions> {
        let target = editor.markEdit?.id
        if tool == .graphic { return markBinding.graphics.ink }
        return Binding(get: { textOptions }, set: { editor.updateTextOptions($0, target: target) })
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L10n.text(editor.markEdit == nil ? tool.rawValue : tool.editingTitle))
                    .font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .buttonHint(L10n.text("关闭工具选项"))
                .accessibilityLabel(L10n.text("关闭工具选项"))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            EditorAppearance.horizontalRule
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        switch tool {
                        case .graphic:
                            GraphicGrid(selected: options.graphics.kind, choose: editor.beginGraphic)
                            EditorAppearance.horizontalRule
                            graphicFields
                        case .text: textFields
                        case .signature: signatureFields
                        case .watermark: watermarkFields
                        case .redaction: redactionFields
                        }
                    }
                    .id(editor.markEdit?.id)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(InspectorScrollStyle())
                }
                .onChange(of: editor.validationRequest) { request in
                    guard let edit = editor.markEdit, edit.issue != nil else { return }
                    proxy.scrollTo(edit.issueField, anchor: .center)
                    if edit.issueField == .text { draftFocus = request }
                    else { invalidField = edit.issueField }
                }
            }
            if tool == .redaction && editor.isMasking {
                EditorAppearance.horizontalRule
                let added = editor.lastMaskID != nil && editor.lastMaskID == editor.selection
                Label(L10n.text(added ? "遮盖已添加" : "请在页面拖动框选"),
                      systemImage: added ? "checkmark.circle.fill" : "viewfinder")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, minHeight: 22, alignment: .trailing)
                    .padding(12)
                    .onChange(of: editor.lastMaskID) { id in
                        if id != nil { announce(L10n.text("遮盖已添加")) }
                    }
            } else if let action = footerAction {
                EditorAppearance.horizontalRule
                HStack {
                    if editor.markEdit?.issue != nil {
                        Button("取消", action: editor.discardInvalidInput).buttonHint("取消本次修改")
                    } else if let edit = editor.markEdit {
                        Button(edit.anchor.deleteTitle, role: .destructive, action: editor.removeSelection).buttonHint(edit.anchor.deleteTitle)
                            .buttonStyle(.plain)
                            .foregroundStyle(.red)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                    }
                    Spacer(minLength: 4)
                    Button(L10n.text(action.title), action: action.run).buttonHint(L10n.text(action.title))
                        .buttonStyle(.borderedProminent)
                        .disabled(!action.enabled)
                }
                .padding(12)
            }
        }
        .background(Color(nsColor: EditorAppearance.sidebar))
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { inspectorBottom = $0 }
        .onChange(of: options.redactionStyle) { style in
            if case .mask = editor.tool { editor.tool = .mask(style) }
        }
    }

    @ViewBuilder
    private var textFields: some View {
        if editor.markEdit != nil {
            let font = NSFont.systemFont(ofSize: textOptions.fontSize)
            DraftEditor(text: textBinding.draft, font: font,
                        request: editor.markEdit?.issue == nil ? nil : draftFocus)
                .id(Editor.InvalidField.text)
                .frame(height: max(84, ceil(font.ascender - font.descender + font.leading) + 18))
                .modifier(InspectorFieldStyle())
                .overlay(alignment: .topLeading) {
                    if textOptions.draft.isEmpty {
                        Text("输入文字…").foregroundStyle(.tertiary)
                            .padding(.horizontal, 9).padding(.top, 8)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .accessibilityLabel("文字内容")
        }
        if let edit = editor.markEdit, edit.issueField == .text, let issue = edit.issue {
            Text(L10n.text(issue)).font(.caption).foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 12) {
            formatRow("字体", value: textOptions.fontFamily.isEmpty ? L10n.text("系统字体") : textOptions.fontFamily,
                      selection: textBinding.fontFamily) {
                Text("系统字体").tag("")
                ForEach(NSFontManager.shared.availableFontFamilies, id: \.self) { family in
                    Text(family).tag(family)
                }
            }
            let face = textOptions.faces.first { $0.id == textOptions.fontFace }
            formatRow("字重", value: L10n.text(face?.label ?? "常规"),
                      selection: textBinding.fontFace) {
                ForEach(textOptions.faces) { face in Text(L10n.text(face.label)).tag(face.id) }
            }
            formatRow("字号", value: "\(Int(textOptions.fontSize)) pt",
                      selection: textBinding.fontSize) {
                ForEach(8...64, id: \.self) { size in
                    Text(verbatim: "\(size) pt").tag(Double(size))
                }
            }
            GridRow {
                Text("颜色")
                colorControls
            }
        }
        .lineLimit(1)
        .font(.subheadline)
        Text("请输入六位十六进制颜色，例如 B82033。")
            .font(.caption).foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
            .opacity(chosenColor == nil ? 1 : 0)
            .accessibilityHidden(chosenColor != nil)
    }

    private func formatRow<Value: Hashable, Choices: View>(
        _ title: LocalizedStringKey, value: String, selection: Binding<Value>,
        @ViewBuilder choices: () -> Choices
    ) -> some View {
        GridRow {
            Text(title)
            Menu {
                Picker(title, selection: selection, content: choices)
                    .pickerStyle(.inline)
                    .labelsHidden()
            } label: {
                HStack(spacing: 6) {
                    Text(verbatim: value)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                }
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .buttonHint(Text(title)).accessibilityLabel(Text(title))
            .accessibilityValue(value)
        }
    }

    private var colorSample: some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(Color(nsColor: chosenColor ?? .clear))
            .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(.secondary.opacity(0.5)) }
            .frame(height: 14)
    }

    private var colorControls: some View {
        let text = textOptions
        let isAutomatic = text.colorHex == nil
        let colorBinding = textBinding.colorHex
        let layout = TextColorPalette.layout(above: colorButtonFrame.minY,
                                             below: inspectorBottom - colorButtonFrame.maxY)
        return HStack(spacing: 6) {
            Button {
                showsPalette.toggle()
            } label: {
                HStack(spacing: 5) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 5) {
                            colorSample.frame(width: 20)
                            Text("自动").fixedSize()
                        }
                        .opacity(isAutomatic ? 1 : 0)
                        .overlay { if !isAutomatic { colorSample } }
                        colorSample.frame(width: 20)
                    }
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                }
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .buttonHint("颜色").accessibilityLabel("颜色")
            .accessibilityValue(isAutomatic ? L10n.text("自动") : (chosenColor == nil ? L10n.text("无效") : text.colorInput))
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { colorButtonFrame = $0 }
            .popover(isPresented: $showsPalette, arrowEdge: layout.edge) {
                TextColorPalette(cell: layout.cell, selection: text.selectedHex) { code in
                    colorBinding.wrappedValue = code
                    showsPalette = false
                }
            }
            TextField("#RRGGBB", text: textBinding.colorInput)
                .focused($invalidField, equals: .color).id(Editor.InvalidField.color)
                .monospaced()
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 74)
                .accessibilityLabel("十六进制颜色")
        }
    }

    private var signaturePreview: CGImage? {
        if let edit = editor.markEdit, case let .signature(image) = edit.anchor.content { return image }
        if case let .signature(image) = editor.tool { return image }
        return nil
    }

    @ViewBuilder
    private var signatureFields: some View {
        if let image = signaturePreview {
            Image(decorative: image, scale: 1)
                .resizable().scaledToFit()
                // Give dark strokes a light edge on the preview only.
                .shadow(color: appearance == .dark ? .white.opacity(0.9) : .clear, radius: 1)
                .padding(8)
                .frame(maxWidth: .infinity)
                .frame(height: 96)
                .modifier(InspectorFieldStyle())
        }
        if editor.markEdit != nil {
            HStack {
                Button("缩小签名") { editor.scaleSignature(by: 1 / 1.2) }.buttonHint("缩小签名")
                Button("放大签名") { editor.scaleSignature(by: 1.2) }.buttonHint("放大签名")
            }
            Button("替换签名 PNG…") { _ = editor.chooseSignature() }.buttonHint("替换签名 PNG…")
        } else {
            Button(L10n.text(editor.signatureImage == nil ? "导入签名 PNG…" : "替换签名 PNG…")) {
                _ = editor.chooseSignature()
            }
            .buttonStyle(.borderedProminent)
            .buttonHint(L10n.text(editor.signatureImage == nil ? "导入签名 PNG…" : "替换签名 PNG…"))
        }
        if let signatureName = options.signatureName {
            Label(signatureName, systemImage: "photo")
                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
    }

    @ViewBuilder
    private var watermarkFields: some View {
        TextField("水印文字", text: markBinding.watermarkText).textFieldStyle(.roundedBorder)
            .focused($invalidField, equals: .watermark).id(Editor.InvalidField.watermark)
        if let issue = editor.markEdit?.issue {
            Text(L10n.text(issue)).font(.caption).foregroundStyle(.red)
        }
        VStack(alignment: .leading, spacing: 6) {
            Text("展示").font(.subheadline)
            Picker("展示", selection: markBinding.tiledWatermark) {
                Text("居中").tag(false)
                Text("平铺").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented).buttonHint("选择居中或平铺展示")
        }
        propertySlider("文字字号", value: markBinding.watermarkSize, range: 8...100, unit: " pt")
        if options.tiledWatermark {
            propertySlider("平铺间距", value: markBinding.watermarkSpacing, range: 8...220, unit: " pt")
        }
        propertySlider("不透明度", value: markBinding.watermarkOpacity, range: 5...100, unit: "%")
        VStack(alignment: .leading, spacing: 6) {
            Text("应用范围").font(.subheadline)
            Picker("应用范围", selection: markBinding.allPages) {
                Text("当前页").tag(false)
                Text("全部页").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented).buttonHint("选择水印应用范围")
        }
    }

    private func propertySlider(_ label: String, value: Binding<Double>, range: ClosedRange<Double>, unit: String) -> some View {
        let rounded = Binding(get: { value.wrappedValue }, set: { value.wrappedValue = $0.rounded() })
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(L10n.text(label))
                Spacer(minLength: 4)
                Text("\(Int(value.wrappedValue))\(unit)").monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: rounded, in: range).accessibilityLabel(L10n.text(label)).buttonHint(L10n.text(label))
        }
    }

    @ViewBuilder
    private var redactionFields: some View {
        Text("遮盖样式").font(.subheadline)
        Picker("遮盖样式", selection: markBinding.redactionStyle) {
            ForEach(RedactionStyle.allCases, id: \.self) { style in
                Text(style.title).tag(style)
            }
        }
        .labelsHidden()
        .pickerStyle(.segmented).buttonHint("选择遮盖样式")
        Text(L10n.text(options.redactionStyle == .mosaic
             ? "马赛克用不透明方格替换框内像素。另存为 PDF 时，所有页面都将转为图像。"
             : "另存为 PDF 时会替换框内像素，所有页面都将转为图像。"))
            .font(.callout).foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var graphicFields: some View {
        let graphic = options.graphics.current
        let binding = markBinding.graphics.current
        HStack(spacing: 8) {
            Text("颜色").fixedSize()
            colorControls
        }
        if chosenColor == nil {
            Text("请输入六位十六进制颜色，例如 B82033。").font(.caption).foregroundStyle(.red)
        }
        switch graphic.kind {
        case .arrow, .line, .ellipse, .rectangle:
            propertySlider("粗细", value: binding.weight.asDouble, range: 1...12, unit: " pt")
            if !graphic.kind.linear { Toggle("填充", isOn: binding.filled).buttonHint("填充") }
        case .number:
            HStack {
                Text("序号")
                Spacer()
                if editor.markEdit != nil {
                    let number = Binding<String>(get: { options.numberInput ?? String(graphic.number) }, set: { raw in
                        var value = options
                        value.numberInput = raw
                        if let n = Int(raw), (1...9999).contains(n) { value.graphics.current.number = n }
                        markBinding.wrappedValue = value
                    })
                    TextField("序号", text: number)
                        .focused($invalidField, equals: .number).id(Editor.InvalidField.number)
                        .labelsHidden().frame(width: 60).textFieldStyle(.roundedBorder)
                    Stepper("序号", value: Binding(get: { graphic.number }, set: { number.wrappedValue = String($0) }),
                            in: 1...9999).labelsHidden().buttonHint("调整序号")
                } else {
                    TextField("序号", value: binding.number, format: .number.grouping(.never))
                        .labelsHidden().frame(width: 60).textFieldStyle(.roundedBorder)
                    Stepper("序号", value: binding.number, in: 1...9999).labelsHidden().buttonHint("调整序号")
                }
            }
            if let edit = editor.markEdit, edit.issueField == .number, let issue = edit.issue {
                Text(L10n.text(issue)).font(.caption).foregroundStyle(.red)
            }
            propertySlider("直径", value: binding.diameter.asDouble, range: 16...80, unit: " pt")
        case .highlight, .spotlight, .marker:
            if graphic.kind == .marker {
                propertySlider("粗细", value: binding.weight.asDouble, range: 2...48, unit: " pt")
            }
            if graphic.kind == .spotlight {
                Picker("形状", selection: binding.oval) {
                    Text("矩形").tag(false)
                    Text("椭圆").tag(true)
                }.pickerStyle(.segmented).buttonHint("选择聚光灯形状")
            }
            propertySlider("不透明度", value: binding.opacity.asDouble, range: 5...90, unit: "%")
            if graphic.kind == .spotlight {
                Text("同页聚光灯共用背景颜色和不透明度。聚光灯不能用于遮盖敏感信息。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var footerAction: (title: String, enabled: Bool, run: () -> Void)? {
        if let edit = editor.markEdit {
            return ("完成", edit.issue == nil && (tool != .text || chosenColor != nil), { close() })
        }
        switch tool {
        case .watermark:
            let value = options.watermarkText.trimmingCharacters(in: .whitespacesAndNewlines)
            return ("应用水印", !value.isEmpty, {
                editor.addWatermark(options.watermark, all: options.allPages)
            })
        case .redaction, .text, .graphic, .signature:
            return nil
        }
    }

    private var chosenColor: NSColor? { textOptions.color }
}

extension InspectorOptions.TextOptions {
    private static let weights: [String: NSFont.Weight] = [
        "": .regular, "medium": .medium, "semibold": .semibold, "bold": .bold
    ]

    init(text: String, style: TextStyle) {
        draft = text
        fontSize = style.font.pointSize
        if let system = Self.weights.first(where: {
            NSFont.systemFont(ofSize: style.font.pointSize, weight: $0.value) == style.font
        }) {
            fontFace = system.key
        } else {
            fontFamily = style.font.familyName ?? ""
            fontFace = style.font.fontName
        }
        colorHex = Self.hex(fromSRGB: style.color)
    }

    struct Face: Identifiable {
        let id: String
        let label: String
    }

    var faces: [Face] {
        if fontFamily.isEmpty {
            return [Face(id: "", label: "常规"), Face(id: "medium", label: "中等"),
                    Face(id: "semibold", label: "半粗"), Face(id: "bold", label: "粗体")]
        }
        // AppKit reports installed members as PostScript name, style name, weight, and traits.
        let members = NSFontManager.shared.availableMembers(ofFontFamily: fontFamily) ?? []
        let available = members.compactMap { member -> Face? in
            guard member.count >= 2, let id = member[0] as? String,
                  let label = member[1] as? String else { return nil }
            return Face(id: id, label: label)
        }
        return available.isEmpty ? [Face(id: "", label: "常规")] : available
    }

    var font: NSFont {
        if !fontFamily.isEmpty {
            return NSFont(name: fontFace, size: fontSize) ?? .systemFont(ofSize: fontSize)
        }
        return .systemFont(ofSize: fontSize, weight: Self.weights[fontFace] ?? .regular)
    }
}

// Only size follows the PDF style. AppKit supplies the theme's text and caret colors.
private struct DraftEditor: NSViewRepresentable {
    @Binding var text: String
    let font: NSFont
    let request: UUID?

    final class Coordinator: NSObject, NSTextViewDelegate {
        var binding: Binding<String>
        var lastRequest: UUID?
        init(_ binding: Binding<String>) { self.binding = binding }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            binding.wrappedValue = view.string
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        EditorScroller.apply(to: scroll)
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.textColor = .textColor
        view.insertionPointColor = .textColor
        view.textContainerInset = NSSize(width: 4, height: 7)
        view.delegate = context.coordinator
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.binding = $text
        guard let view = scroll.documentView as? NSTextView, !view.hasMarkedText() else { return }
        if let request, request != context.coordinator.lastRequest {
            context.coordinator.lastRequest = request
            DispatchQueue.main.async { [weak view] in view?.window?.makeFirstResponder(view) }
        }
        if view.string != text { view.string = text }
        if view.font != font { view.font = font }
    }
}
