import AppKit
import EditorCore
import SwiftUI

private struct EmptyEditorBackground: NSViewRepresentable {
    let choosePDF: () -> Void

    final class BackgroundView: NSView {
        var choosePDF: (() -> Void)?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { choosePDF?() }
        }
    }

    func makeNSView(context: Context) -> BackgroundView { BackgroundView() }
    func updateNSView(_ view: BackgroundView, context: Context) {
        view.choosePDF = choosePDF
    }
}

struct EditorView: View {
    @ObservedObject var editor: Editor
    let choosePDF: () -> Void
    @State private var compact = false
    @FocusState private var searchFocused: Bool
    @Binding var preferredLeftWidth: CGFloat?
    @Binding var preferredRightWidth: CGFloat

    private var inspector: InspectorTool? { editor.inspector }

    var body: some View {
        VStack(spacing: 0) {
            if !editor.sheets.isEmpty {
                if !editor.isReading {
                    toolbar
                    EditorAppearance.horizontalRule
                }
                workspace
                    .overlay(alignment: .bottom) {
                        if !editor.status.isEmpty {
                            HStack(spacing: 7) {
                                if editor.exporting { ProgressView().controlSize(.small) }
                                else { Image(systemName: "checkmark.circle").accessibilityHidden(true) }
                                Text(editor.status).lineLimit(1).truncationMode(.middle).monospacedDigit()
                            }
                            .font(.callout)
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(.regularMaterial, in: Capsule())
                            .padding(.horizontal, 70).padding(.bottom, 10)
                            .allowsHitTesting(false)
                        }
                    }
                EditorAppearance.horizontalRule
                footer
                    .onGeometryChange(for: Bool.self) { $0.size.width < 600 } action: { compact = $0 }
            } else {
                VStack(spacing: 14) {
                    ZStack {
                        Image(systemName: "doc")
                            .font(.system(size: 53, weight: .light))
                        Text(verbatim: "PDF")
                            .font(.system(size: 12, weight: .bold))
                            .offset(y: 7)
                    }
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                    Button("选择文件…", action: choosePDF)
                        .buttonStyle(.borderedProminent).buttonHint("打开 PDF（⌘O）")
                    Text("也可双击空白处选择文件")
                        .font(.callout).foregroundStyle(.secondary)
                        .allowsHitTesting(false)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(EmptyEditorBackground(choosePDF: choosePDF))
                .background(Color(nsColor: EditorAppearance.sidebar))
            }
        }
        .overlayPreferenceValue(SearchButtonAnchor.self) { anchor in
            if editor.isReading && editor.showsSearch {
                searchBar.frame(maxWidth: 492).padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            } else if editor.showsSearch, let anchor {
                GeometryReader { geometry in
                    let button = geometry[anchor]
                    // Shift left only when the search controls would be clipped.
                    let x = max(12, min(button.minX, geometry.size.width - 364))
                    searchBar
                        .frame(width: min(440, geometry.size.width - x - 12))
                        .offset(x: x, y: button.maxY + 6)
                }
            }
        }
        .onChange(of: editor.status) { message in
            if !message.isEmpty && !message.contains(" / ") { announce(message) }
        }
        .disabled(editor.exporting)
        .onChange(of: editor.searchRequest) { _ in searchFocused = true }
        .onChange(of: editor.showsSearch) { if !$0 { searchFocused = false } }
        .alert("操作未完成", isPresented: Binding(get: { editor.notice != nil }, set: { if !$0 { editor.notice = nil } })) {
            Button("确定") { editor.notice = nil }
        } message: {
            Text(editor.notice ?? "")
        }
    }

    private var workspace: some View {
        GeometryReader { geometry in
            let hasRight = inspector != nil || editor.batchVisible || editor.infoVisible
            let columns = SidebarWidths(total: geometry.size.width, preferredLeft: preferredLeftWidth,
                                        preferredRight: preferredRightWidth, showsLeft: editor.showsPreviewSidebar,
                                        showsRight: hasRight, outline: editor.previewPane == .outline)
            HStack(spacing: 0) {
                if editor.showsPreviewSidebar {
                    PreviewSidebar(editor: editor).frame(width: columns.left)
                    sidebarDivider("调整预览栏宽度", width: columns.left, growsRightward: true) {
                        preferredLeftWidth = SidebarWidths.clamp($0, to: SidebarWidths.leftRange, maximum: columns.maxLeft)
                    }
                }
                ContinuousPages(editor: editor, inspectorInset: editor.showsPreviewSidebar && hasRight
                    ? columns.right + SidebarWidths.divider : 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if hasRight {
                    sidebarDivider("调整工具选项栏宽度", width: columns.right, growsRightward: false) {
                        preferredRightWidth = SidebarWidths.clamp($0, to: SidebarWidths.rightRange, maximum: columns.maxRight)
                    }
                    Group {
                        if editor.infoVisible { FileInspector(editor: editor) }
                        else if editor.batchVisible { BatchInspector(editor: editor) }
                        else if let inspector {
                            ToolInspector(editor: editor, tool: inspector) { editor.toggleToolbarTool(.inspect(inspector)) }
                        }
                    }.frame(width: columns.right)
                }
            }
        }
    }

    private func sidebarDivider(_ title: String, width: CGFloat, growsRightward: Bool,
                                onResize: @escaping (CGFloat) -> Void) -> some View {
        SidebarDivider(width: width, growsRightward: growsRightward, onResize: onResize)
            .frame(width: SidebarWidths.divider)
            .frame(maxHeight: .infinity)
            .buttonHint(L10n.text(title))
            .accessibilityLabel(L10n.text(title))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: onResize(width + 16)
                case .decrement: onResize(width - 16)
                @unknown default: break
                }
            }
    }

    private let groupGap: CGFloat = 21

    private var toolbar: some View {
        let edits = editingActions
        let history = historyActions
        return HStack(spacing: groupGap) {
            navigationTools.fixedSize()
            // Measure actual localized controls, keeping whole groups in their original order.
            ViewThatFits(in: .horizontal) {
                toolbarTail(edits, history)
                if !history.isEmpty {
                    toolbarTail(edits, [], overflow: [history])
                }
                toolbarTail([], [], overflow: [edits, history])
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Color(nsColor: EditorAppearance.chrome))
    }

    private func toolbarTail(_ edits: [ToolAction], _ history: [ToolAction],
                             overflow: [[ToolAction]] = []) -> some View {
        HStack(spacing: groupGap) {
            if !edits.isEmpty {
                toolbarGroup { buttons(edits) }
                    .padding(.horizontal, 4)
                    .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
            }
            if !history.isEmpty { toolbarGroup { buttons(history) } }
            DraftBadge(editor: editor)
            saveButton(overflow.filter { !$0.isEmpty })
                .fixedSize()
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func toolbarGroup<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 4, content: content)
            .overlay(alignment: .leading) {
                Rectangle().fill(Color(nsColor: EditorAppearance.rule))
                    .frame(width: 1, height: 18)
                    .offset(x: -(groupGap + 1) / 2)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
    }

    private var navigationTools: some View {
        HStack(spacing: 4) {
            toolButton("选择", active: editor.toolbarTool == .select,
                       action: { editor.toggleToolbarTool(.select) }) {
                selectionIcon
            }
            modeButton("搜索", "magnifyingglass", mode: .search)
                .anchorPreference(key: SearchButtonAnchor.self, value: .bounds) { $0 }
        }
    }

    private struct ToolAction: Identifiable {
        let id: String
        let symbol: String
        var mode: InspectorTool?
        let run: () -> Void
    }

    private var editingActions: [ToolAction] {
        func edit(_ title: String, _ symbol: String, _ tool: InspectorTool) -> ToolAction {
            ToolAction(id: title, symbol: symbol, mode: tool) {
                editor.runInspector(tool)
            }
        }
        return [
            edit("文字", "square.and.pencil", .text),
            edit("标注", "pencil.tip.crop.circle", .graphic),
            edit("签名", "signature", .signature),
            edit("水印", "drop", .watermark),
            edit("遮盖", "rectangle.dashed", .redaction)
        ]
    }

    private var historyActions: [ToolAction] {
        var actions: [ToolAction] = []
        if !editor.history.isEmpty {
            actions.append(ToolAction(id: "撤销", symbol: "arrow.uturn.backward", run: editor.undo))
        }
        if !editor.future.isEmpty {
            actions.append(ToolAction(id: "重做", symbol: "arrow.uturn.forward", run: editor.redo))
        }
        return actions
    }

    private var imageExportTitle: String {
        switch editor.selectedPages.count {
        case 0: return L10n.text("另存为图片…")
        case 1: return L10n.text("将当前页另存为图片…")
        default: return L10n.format("将选中的 %lld 页另存为图片…", editor.selectedPages.count)
        }
    }

    @ViewBuilder private var exportMenuItems: some View {
        Button {
            let ids = editor.selectedPages
            editor.exportImages(pageIDs: ids.isEmpty ? Set(editor.sheets.map(\.id)) : ids)
        } label: {
            Label(imageExportTitle, systemImage: "photo")
        }
        Divider()
        Button(action: editor.printPDF) { Label("打印…", systemImage: "printer") }
            .keyboardShortcut("p", modifiers: .command)
    }

    @State private var saveMenuHovered = false

    private func saveButton(_ groups: [[ToolAction]]) -> some View {
        let hint = groups.isEmpty ? Text("另存为图片或打印") : Text("收起的工具、另存为图片或打印")
        let active = groups.joined().contains { $0.mode != nil && $0.mode == inspector }
        return HStack(spacing: 4) {
            Button(action: editor.savePDF) {
                Text("保存").font(.system(size: 12, weight: .medium))
                    .frame(minWidth: 62, minHeight: 30).contentShape(Rectangle())
            }
            .buttonHint("另存 PDF 副本（⌘S）")
            .overlay { controlBorder }
            Menu {
                ForEach(groups.indices, id: \.self) { i in
                    ForEach(groups[i]) { item in
                        Button(action: item.run) {
                            Label(L10n.text(item.id), systemImage: item.mode != nil && item.mode == inspector
                                  ? "checkmark" : item.symbol)
                        }
                    }
                    Divider()
                }
                exportMenuItems
            } label: {
                Color.clear.frame(width: 30, height: 30).contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .frame(width: 30, height: 30)
            // Center against the border independently of the native menu label insets.
            .overlay {
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .medium))
                    .foregroundStyle(active ? Color.accentColor : Color.primary)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .background(.primary.opacity(saveMenuHovered ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 7))
            .onHover { saveMenuHovered = $0 }
            .accessibilityLabel(hint).buttonHint(hint)
            .overlay { controlBorder }
        }
        .buttonStyle(EditorToolButtonStyle(active: false))
    }

    private var controlBorder: some View {
        RoundedRectangle(cornerRadius: 7).strokeBorder(.primary.opacity(0.18)).allowsHitTesting(false)
    }

    private func buttons(_ actions: [ToolAction]) -> some View {
        ForEach(actions) { item in
            toolButton(item.id, item.symbol,
                       active: item.mode != nil && inspector == item.mode,
                       action: item.run)
        }
    }

    private func modeButton(_ title: String, _ symbol: String, mode: Editor.ToolbarTool) -> some View {
        toolButton(title, symbol, active: editor.toolbarTool == mode) { editor.toggleToolbarTool(mode) }
    }

    @AppStorage("editorAppearance") private var appearance = ""
    @Environment(\.colorScheme) private var scheme

    private var modeButtons: some View {
        let dark = appearance.isEmpty ? scheme == .dark : appearance == "dark"
        let title = L10n.text(dark ? "切换到日间模式" : "切换到夜间模式")
        return HStack(spacing: 4) {
            readingButton
            Button { appearance = dark ? "light" : "dark" } label: {
                Image(systemName: dark ? "sun.max" : "moon")
                    .font(.system(size: dark ? 14 : 15, weight: .regular))
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(EditorToolButtonStyle(active: false))
            .overlay { controlBorder }
            .buttonHint(title).accessibilityLabel(title)
        }.fixedSize()
    }

    private var readingButton: some View {
        let title = L10n.text(editor.isReading ? "开始编辑" : "进入阅读")
        return Button { editor.toggleReading() } label: {
            Text(title).font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 10).frame(height: 28).contentShape(Rectangle())
        }
        .buttonStyle(EditorToolButtonStyle(active: false))
        .fixedSize()
        .overlay { controlBorder }
        .buttonHint(title + "  ⇧⌘E").accessibilityLabel(title)
    }

    private func searchStep(_ direction: Int, symbol: String, label: LocalizedStringKey) -> some View {
        Button { editor.moveSearch(direction) } label: {
            Image(systemName: symbol).frame(width: 24, height: 22)
        }
        .buttonStyle(.borderless)
        .buttonHint(Text(label) + Text(verbatim: direction > 0 ? "  ⌘G" : "  ⇧⌘G")).accessibilityLabel(Text(label))
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            TextField("搜索 PDF 内容", text: $editor.searchQuery)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 48)
                .focused($searchFocused)
                .onAppear { searchFocused = true }
                .onSubmit {
                    if (editor.searchCount ?? 0) > 0 { editor.moveSearch(1) }
                    else { editor.find(editor.searchQuery) }
                }
            if editor.searching {
                ProgressView().controlSize(.small).accessibilityLabel("正在搜索…")
            } else if let count = editor.searchCount {
                Text(count == 0 ? L10n.text("无匹配") : "\(editor.searchPosition ?? 1) / \(count)")
                    .monospacedDigit().foregroundStyle(.secondary).fixedSize()
                if count > 1 {
                    searchStep(-1, symbol: "chevron.up", label: "上一个结果")
                    searchStep(1, symbol: "chevron.down", label: "下一个结果")
                }
            } else {
                Button("查找") { editor.find(editor.searchQuery) }.buttonHint("查找文档中的文字")
                    .fixedSize()
                    .disabled(editor.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Button(action: closeSearch) { Image(systemName: "xmark").frame(width: 24, height: 22) }
                .buttonStyle(.borderless)
                .fixedSize()
                .buttonHint("关闭搜索").accessibilityLabel("关闭搜索")
        }
        .font(.callout)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(Color(nsColor: EditorAppearance.sidebar), in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.14)) }
        .shadow(color: .black.opacity(0.16), radius: 8, x: 0, y: 3)
        .onExitCommand(perform: closeSearch)
    }

    private func closeSearch() {
        if editor.isReading {
            editor.readingSearch = false
        } else if editor.showsSearch { editor.toggleToolbarTool(.search) }
    }

    private var selectionIcon: some View {
        Path { outline in
            outline.move(to: CGPoint(x: 3, y: 1.5))
            outline.addLine(to: CGPoint(x: 13, y: 10.5))
            outline.addLine(to: CGPoint(x: 8.5, y: 11))
            outline.addLine(to: CGPoint(x: 6, y: 15))
            outline.closeSubpath()
        }
        .stroke(style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
        .frame(width: 16, height: 17)
    }

    private func toolButton(_ title: String, _ symbol: String, active: Bool = false,

                            action: @escaping () -> Void) -> some View {
        toolButton(title, active: active, action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium))
        }
    }

    private func toolHint(_ title: String) -> String {
        switch title {
        case "选择": return L10n.text("选择或移动标记") + "  V"
        case "搜索": return L10n.text("搜索文档（⌘F）")
        case "文字": return L10n.text("在页面上添加文字") + "  T"
        case "标注": return L10n.text("绘制图形或使用荧光笔") + "  M"
        case "签名": return L10n.text("添加 PNG 签名") + "  S"
        case "水印": return L10n.text("添加文字水印") + "  W"
        case "遮盖": return L10n.text("框选要遮盖的内容") + "  R"
        case "撤销": return L10n.text("撤销上一步（⌘Z）")
        case "重做": return L10n.text("重做上一步（⇧⌘Z）")
        default: return L10n.text(title)
        }
    }

    private func toolButton<Icon: View>(_ title: String, active: Bool = false,

                                        action: @escaping () -> Void,
                                        @ViewBuilder icon: () -> Icon) -> some View {
        let label = L10n.text(title)
        return Button(action: action) {
            HStack(spacing: 5) {
                icon().frame(minWidth: 16, minHeight: 17)
                Text(label).font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 6)
            .frame(minWidth: 56, minHeight: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(EditorToolButtonStyle(active: active))
        .buttonHint(toolHint(title))
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var footer: some View {
        VStack(spacing: 6) {
            if compact && !editor.isReading && (editor.operationHint != nil || !editor.selectedPages.isEmpty ||
                (editor.selection != nil && editor.markEdit == nil)) {
                HStack(spacing: 8) {
                    selectionControls
                    editingStatus
                }
            }
            footerRow
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .background(Color(nsColor: EditorAppearance.chrome))
    }

    @ViewBuilder
    private var footerRow: some View {
        if editor.isReading {
            // Equal side columns keep the page controls centered across label widths.
            HStack(spacing: compact ? 4 : 8) {
                zoomControls.frame(maxWidth: .infinity, alignment: .leading)
                pageNavigation.fixedSize()
                modeButtons.frame(maxWidth: .infinity, alignment: .trailing)
            }
        } else {
            HStack(spacing: compact ? 6 : 12) {
                if compact || (editor.operationHint == nil && editor.selectedPages.isEmpty && editor.selection == nil) {
                    pageNavigation.fixedSize()
                    zoomControls
                    Spacer(minLength: 0)
                } else {
                    editingFooter
                }
                modeButtons
            }
        }
    }

    private var needsSignatureControls: Bool {
        editor.markEdit == nil && editor.selectedSignature
    }

    private var editingFooter: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                pageNavigation
                zoomControls
                selectionControls
                editingStatus.frame(minWidth: 178, maxWidth: .infinity)
            }
            VStack(spacing: 6) {
                HStack(spacing: 10) {
                    pageNavigation
                    zoomControls
                    Spacer(minLength: 0)
                    if !needsSignatureControls && editor.selectedPages.isEmpty { selectionControls }
                }
                HStack(spacing: 10) {
                    if needsSignatureControls || !editor.selectedPages.isEmpty { selectionControls }
                    editingStatus.frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
    }

    private var pageNavigation: some View {
        HStack(spacing: 8) {
            Button { editor.step(-1) } label: { Image(systemName: "chevron.left") }
                .accessibilityLabel("上一页").buttonHint("上一页").disabled((editor.index ?? 0) == 0)
            Text("\((editor.index ?? 0) + 1) / \(editor.sheets.count)").monospacedDigit().fixedSize()
            Button { editor.step(1) } label: { Image(systemName: "chevron.right") }
                .accessibilityLabel("下一页").buttonHint("下一页").disabled((editor.index ?? 0) >= editor.sheets.count - 1)
        }
    }

    private var zoomControls: some View {
        HStack(spacing: 6) {
            zoomButton("缩小页面", symbol: "minus", direction: -1, limit: Editor.zoomRange.lowerBound)
            Button { editor.zoom = 1 } label: {
                zoomPercentage.frame(width: 44, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .buttonHint(L10n.text("恢复到 100%") + "  ⌘0")
            zoomButton("放大页面", symbol: "plus", direction: 1, limit: Editor.zoomRange.upperBound)
        }
    }

    private var zoomPercentage: some View {
        Text("\(Int((editor.zoom * 100).rounded()))%").monospacedDigit().fixedSize()
    }

    private func zoomButton(_ title: String, symbol: String, direction: Int, limit: CGFloat) -> some View {
        Button { editor.stepZoom(direction) } label: {
            Image(systemName: symbol).frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(editor.zoom == limit)
        .buttonHint(L10n.text(title) + (direction > 0 ? "  ⌘+" : "  ⌘−"))
        .accessibilityLabel(L10n.text(title))
    }

    // The hint cannot influence the footer's layout choice or move the page.
    private var editingStatus: some View {
        Color.clear.frame(height: 28)
            .overlay(alignment: .trailing) {
                if let hint = editor.operationHint {
                    ViewThatFits(in: .horizontal) {
                        Text(hint.full).fixedSize()
                        Text(hint.compact).fixedSize()
                        Text(hint.compact).lineLimit(2).minimumScaleFactor(0.9)
                    }
                    .multilineTextAlignment(.trailing)
                    .font(.callout.weight(.regular))
                    .foregroundStyle(.secondary)
                    .help(hint.full)
                    .accessibilityLabel(hint.full)
                }
            }
    }

    @ViewBuilder
    private var selectionControls: some View {
        HStack(spacing: 8) {
            if !editor.selectedPages.isEmpty {
                Text(L10n.format("已选 %lld 页", editor.selectedPages.count))
                    .monospacedDigit().fixedSize()
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                Button("旋转", action: editor.rotateSelectedPages)
                    .buttonHint("逆时针旋转 90°")
            }
            if needsSignatureControls {
                Button("缩小签名") { editor.scaleSignature(by: 1 / 1.2) }.buttonHint("缩小签名")
                Button("放大签名") { editor.scaleSignature(by: 1.2) }.buttonHint("放大签名")
            }
            if (editor.selection != nil && editor.markEdit == nil) || !editor.selectedPages.isEmpty {
                Button("删除", action: editor.deleteSelection).buttonHint(L10n.text(editor.selectedPages.isEmpty ? "删除所选标记" : "删除所选页面"))
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

}

private struct SearchButtonAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct EditorToolButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isFocused) private var focused
    @State private var hovered = false
    let active: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(active && enabled ? Color.accentColor : Color.primary)
            .background(background(pressed: configuration.isPressed), in: RoundedRectangle(cornerRadius: 7))
            .onHover { hovered = $0 }
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
    }

    private func background(pressed: Bool) -> Color {
        if active && enabled { return .accentColor.opacity(0.13) }
        guard enabled else { return .clear }
        return .primary.opacity(pressed ? 0.10 : hovered ? 0.06 : 0)
    }
}

final class CanvasView: NSView {
    var sheet: Sheet?
    weak var editor: Editor?
    weak var pageScroller: PageScrollView?
    private var start: CGPoint?
    private var cursor: CGPoint?
    private var dragged: Mark?
    private var draftGraphic: Graphic?
    private var markerStroke: CGMutablePath?
    private var resizeHandle: Int?
    private var constrained = false
    private var drawingMarquee = false
    private var thumbnailNumber: Int?
    private var thumbnailMouseDown: NSEvent?

    private var signatureTracking: NSTrackingArea?
    private var signaturePoint: CGPoint?

    func trackSignature(_ active: Bool) {
        guard active != (signatureTracking != nil) else { return }
        if let area = signatureTracking {
            removeTrackingArea(area)
            signatureTracking = nil
            signaturePoint = nil
        } else {
            let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect,
                .mouseMoved, .mouseEnteredAndExited], owner: self)
            addTrackingArea(area)
            signatureTracking = area
        }
    }

    override func mouseMoved(with event: NSEvent) {
        guard signatureTracking != nil, let sheet else { super.mouseMoved(with: event); return }
        signaturePoint = pagePoint(event, sheet: sheet)
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        signaturePoint = nil
        needsDisplay = true
    }

    var crosshairEnabled = false {
        didSet {
            if oldValue != crosshairEnabled { window?.invalidateCursorRects(for: self) }
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if crosshairEnabled && !visibleRect.isEmpty { addCursorRect(visibleRect, cursor: .crosshair) }
    }

    var hasGesture: Bool { start != nil || drawingMarquee }

    func cancelGesture() {
        start = nil
        cursor = nil
        dragged = nil
        draftGraphic = nil
        markerStroke = nil
        resizeHandle = nil
        drawingMarquee = false
        thumbnailMouseDown = nil
        pageScroller?.positionMarkBar()
        needsDisplay = true
    }

    override func accessibilityChildren() -> [Any]? {
        thumbnailNumber == nil ? accessibleMarks() : super.accessibilityChildren()
    }

    override func becomeFirstResponder() -> Bool {
        needsDisplay = true
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        needsDisplay = true
        return super.resignFirstResponder()
    }

    override var isOpaque: Bool { thumbnailNumber == nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { thumbnailNumber != nil }
    override var acceptsFirstResponder: Bool { true }

    func configureThumbnail(number: Int) {
        thumbnailNumber = number
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(L10n.format("第 %lld 页", number))
        let selected = sheet.map { editor?.pageID == $0.id || editor?.selectedPages.contains($0.id) == true } ?? false
        setAccessibilitySelected(selected)
    }

    override func accessibilityPerformPress() -> Bool {
        guard thumbnailNumber != nil, let sheet, let editor, !editor.exporting else { return false }
        editor.show(sheet.id)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard var sheet, let context = NSGraphicsContext.current?.cgContext else { return }
        defer {
            if window?.firstResponder === self, window?.isKeyWindow == true,
               (NSApp.isFullKeyboardAccessEnabled || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast) {
                NSColor.keyboardFocusIndicatorColor.setStroke()
                NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1)).stroke()
            }
        }
        if let thumbnailNumber {
            drawThumbnail(sheet, number: thumbnailNumber, into: context)
            return
        }
        context.saveGState()
        defer { context.restoreGState() }
        context.scaleBy(x: bounds.width / sheet.size.width, y: bounds.height / sheet.size.height)
        if let start, let cursor, let editor {
            if let candidate = graphicCandidate(from: start, to: cursor, in: sheet) {
                if let i = sheet.marks.firstIndex(where: { $0.id == candidate.id }) {
                    sheet.marks[i] = candidate
                } else {
                    sheet.marks.append(candidate)
                }
                if let g = candidate.graphic { sheet.syncSpotlight(g) }
            } else if resizeHandle == nil && draftGraphic == nil {
                switch editor.tool {
                case let .mask(style):
                    sheet.marks.append(Mark(rect: rectangle(start, cursor), content: .redaction(style)))
                case .select:
                    if let dragged, let index = sheet.marks.firstIndex(where: { $0.id == dragged.id }) {
                        sheet.marks[index].rect = dragged.rect.offsetBy(dx: cursor.x - start.x, dy: cursor.y - start.y)
                    }
                default: break
                }
            }
        }
        if let watermark = editor?.previewWatermark(on: sheet.id) {
            sheet.marks.append(Mark(rect: sheet.bounds, content: .watermark(watermark)))
        }
        PDFDrawing.draw(sheet, into: context, mode: .preview)
        if let editor, let signaturePoint, case let .signature(image) = editor.tool {
            context.saveGState()
            context.setAlpha(0.52)
            context.draw(image, in: editor.signatureRect(image, at: signaturePoint, in: sheet))
            context.restoreGState()
        }
        if editor?.showsSearch == true, let hit = editor?.currentSearchHit, hit.pageID == sheet.id,
           !sheet.marks.contains(where: { $0.isRedaction && $0.rect.intersects(hit.bounds) }) {
            context.setFillColor(NSColor.systemYellow.withAlphaComponent(0.35).cgColor)
            context.fill(hit.bounds)
            context.setStrokeColor(NSColor.systemOrange.cgColor)
            context.setLineWidth(1)
            context.stroke(hit.bounds)
        }
        if editor?.isReading == true { return }
        if editor?.selectedPages.contains(sheet.id) == true {
            context.setStrokeColor(NSColor.controlAccentColor.cgColor)
            context.setLineWidth(2)
            context.stroke(sheet.bounds.insetBy(dx: 1, dy: 1))
        }
        if let selected = sheet.marks.first(where: { $0.id == editor?.selection }) {
            context.clip(to: sheet.bounds)
            context.setStrokeColor(NSColor.controlAccentColor.cgColor)
            context.setLineWidth(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 2.5 : 1.3)
            context.setLineDash(phase: 0, lengths: [4, 2])
            context.addPath(PDFDrawing.outline(for: selected, in: sheet))
            context.strokePath()
            let unit = sheet.size.width / bounds.width
            context.setLineDash(phase: 0, lengths: [])
            context.setLineWidth(1.4 * unit)
            context.setFillColor(NSColor.white.cgColor)
            for handle in selected.handles {
                let box = CGRect(x: handle.x - 4*unit, y: handle.y - 4*unit, width: 8*unit, height: 8*unit)
                context.fillEllipse(in: box)
                context.strokeEllipse(in: box)
            }
        }
    }

    private func drawThumbnail(_ sheet: Sheet, number: Int, into context: CGContext) {
        let grouped = editor?.selectedPages.contains(sheet.id) == true
        let current = editor?.pageID == sheet.id
        if grouped || current {
            let highlight = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
            NSColor.controlAccentColor.withAlphaComponent(current ? 0.15 : 0.10).setFill()
            highlight.fill()
            NSColor.controlAccentColor.withAlphaComponent(current ? 0.85 : 0.55).setStroke()
            highlight.stroke()
        }
        let scale = min(max(1, bounds.width - 20) / sheet.size.width,
                        max(1, bounds.height - 26) / sheet.size.height)
        let size = CGSize(width: sheet.size.width * scale, height: sheet.size.height * scale)
        let preview = CGRect(x: (bounds.width - size.width) / 2,
                             y: 20 + (bounds.height - 20 - size.height) / 2,
                             width: size.width, height: size.height)
        context.saveGState()
        context.clip(to: preview)
        context.translateBy(x: preview.minX, y: preview.minY)
        context.scaleBy(x: scale, y: scale)
        PDFDrawing.draw(sheet, into: context, mode: .preview)
        context.restoreGState()
        NSColor.separatorColor.setStroke()
        NSBezierPath(rect: preview).stroke()
        let label = NSAttributedString(string: String(number), attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: current ? .semibold : .regular),
            .foregroundColor: grouped || current ? NSColor.controlAccentColor : NSColor.labelColor
        ])
        label.draw(at: CGPoint(x: (bounds.width - label.size().width) / 2, y: 4))
    }

    override func mouseDown(with event: NSEvent) {
        guard let sheet, let editor, !editor.exporting else { return }
        let finishingText = editor.inlineText != nil
        guard editor.validateEdit() else { return }
        window?.makeFirstResponder(self)
        if finishingText { return }
        if editor.isReading {
            if thumbnailNumber != nil { thumbnailMouseDown = event }
            return
        }
        if case .select = editor.tool, event.modifierFlags.contains(.option) {
            drawingMarquee = true
            pageScroller?.beginMarquee(event)
            return
        }
        if thumbnailNumber != nil {
            thumbnailMouseDown = event
            return
        }
        // The first click on a mark can open the inspector and move the page.
        // Do not reinterpret the second click at the new location.
        if event.clickCount == 2, editor.markEdit != nil { return }
        editor.focus(sheet.id)
        let point = pagePoint(event, sheet: sheet)
        if event.clickCount == 1, editor.inspector == .text, editor.markEdit == nil, case .select = editor.tool {
            guard editor.inspectorOptions.textOptions.color != nil else { NSSound.beep(); return }
            PageTextInput.begin(in: self, editor: editor, sheet: sheet, point: point)
            return
        }
        if event.clickCount == 2, !editor.batchVisible, case .select = editor.tool, editor.inspector == nil || editor.inspector == .text,
           !editor.showsSearch, event.modifierFlags.intersection([.shift, .control, .command]).isEmpty,
           PDFDrawing.mark(at: point, in: sheet) == nil, editor.isBlank(point, in: sheet) {
            guard editor.inspectorOptions.textOptions.color != nil else {
                if editor.inspector == nil { editor.toggleToolbarTool(.inspect(.text)) }
                return
            }
            editor.activate(.select)
            PageTextInput.begin(in: self, editor: editor, sheet: sheet, point: point)
            return
        }
        start = point
        cursor = nil
        dragged = nil
        resizeHandle = nil
        draftGraphic = editor.drawingGraphic
        if draftGraphic?.kind == .marker {
            markerStroke = CGMutablePath()
            markerStroke?.move(to: point)
        }
        constrained = event.modifierFlags.contains(.shift)
        if draftGraphic != nil { return }
        if case .select = editor.tool {
            if let selected = sheet.marks.first(where: { $0.id == editor.selection }),
               let handle = selected.handles.firstIndex(where: {
                   hypot(point.x - $0.x, point.y - $0.y) <= 8 * sheet.size.width / bounds.width
               }) {
                resizeHandle = handle
                dragged = selected
                return
            }
            let mark = PDFDrawing.mark(at: point, in: sheet)
            // Wait for mouse-up before opening the sidebar so layout never moves during a drag.
            editor.selectMark(mark, on: sheet.id, openInspector: false)
            // Watermarks follow their centered layout; clicking one still selects it.
            if let mark, case .watermark = mark.content {} else { dragged = mark }
        }
        needsDisplay = true
    }

    override func flagsChanged(with event: NSEvent) {
        guard markerStroke != nil else { return super.flagsChanged(with: event) }
        constrained = event.modifierFlags.contains(.shift)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        if let thumbnailMouseDown {
            let origin = thumbnailMouseDown.locationInWindow
            let point = event.locationInWindow
            guard max(abs(point.x - origin.x), abs(point.y - origin.y)) >= 3 else { return }
            self.thumbnailMouseDown = nil
            guard editor?.isReading != true else { return }
            pageScroller?.beginMarquee(thumbnailMouseDown)
            drawingMarquee = true
        }
        if drawingMarquee { pageScroller?.updateMarquee(event); return }
        guard let sheet, start != nil else { return }
        pageScroller?.positionMarkBar()
        constrained = event.modifierFlags.contains(.shift)
        let point = pagePoint(event, sheet: sheet)
        if let stroke = markerStroke {
            let previous = stroke.currentPoint
            guard hypot(previous.x - point.x, previous.y - point.y) * bounds.width / sheet.size.width >= 0.5 else { return }
            stroke.addLine(to: point)
        }
        cursor = point
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if drawingMarquee {
            drawingMarquee = false
            pageScroller?.finishMarquee(event)
            return
        }
        if thumbnailMouseDown != nil {
            thumbnailMouseDown = nil
            if bounds.contains(convert(event.locationInWindow, from: nil)) {
                _ = accessibilityPerformPress()
            }
            return
        }
        defer { cancelGesture() }
        guard let sheet, let start, let editor else { return }
        guard !editor.isReading else { return }
        if draftGraphic != nil || resizeHandle != nil {
            guard editor.inspector == .graphic else { return }
        }
        let end = pagePoint(event, sheet: sheet)
        constrained = event.modifierFlags.contains(.shift)
        if draftGraphic != nil || resizeHandle != nil {
            if let stroke = markerStroke, stroke.currentPoint != end { stroke.addLine(to: end) }
            let isTap = markerStroke == nil ? hypot(end.x - start.x, end.y - start.y) < 3 : cursor == nil && start == end
            if draftGraphic != nil, isTap,
               let hit = PDFDrawing.mark(at: start, in: sheet),
               draftGraphic?.kind != .number || hit.graphic?.kind == .number {
                editor.selectMark(hit, on: sheet.id)
            } else if let mark = graphicCandidate(from: start, to: end, in: sheet) {
                editor.commitGraphic(mark, on: sheet.id, replacing: resizeHandle != nil)
            }
            return
        }
        editor.place(in: sheet, from: start, to: end, dragged: dragged)
        if case .select = editor.tool { editor.editSelectedMark() }
    }

    private func graphicCandidate(from start: CGPoint, to end: CGPoint, in sheet: Sheet) -> Mark? {
        if let g = draftGraphic {
            if let stroke = markerStroke {
                // Project the whole stroke for preview and commit, keeping the freehand
                // samples intact if Shift is released before mouse-up.
                guard constrained else { return Mark.marker(g, path: stroke) }
                let horizontal = abs(end.x - start.x) >= abs(end.y - start.y)
                let line = CGMutablePath()
                line.move(to: start)
                line.addLine(to: horizontal ? CGPoint(x: end.x, y: start.y) : CGPoint(x: start.x, y: end.y))
                return Mark.marker(g, path: line)
            }
            var mark = Mark(rect: .zero, content: .graphic(g))
            return mark.reshape(from: start, to: end, constrained: constrained, in: sheet.bounds) ? mark : nil
        }
        guard let handle = resizeHandle, var mark = dragged else { return nil }
        let handles = mark.handles
        let opposite = handles[(handle + handles.count / 2) % handles.count]
        let moveStart = handles.count == 2 && handle == 0
        return mark.reshape(from: moveStart ? end : opposite, to: moveStart ? opposite : end,
                            constrained: constrained, in: sheet.bounds) ? mark : nil
    }

    override func scrollWheel(with event: NSEvent) {
        if start == nil { enclosingScrollView?.scrollWheel(with: event) }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 || event.keyCode == 117 { editor?.deleteSelection() }
        else if thumbnailNumber != nil, [36, 49, 76].contains(event.keyCode) { _ = accessibilityPerformPress() }
        else { super.keyDown(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let editor, let sheet, !editor.isReading, !editor.exporting, editor.validateEdit() else { return nil }
        window?.makeFirstResponder(self)
        let menu = NSMenu()
        let inSelection = editor.selectedPages.contains(sheet.id)
        let ids = inSelection ? editor.selectedPages : [sheet.id]
        if !inSelection, thumbnailNumber == nil {
            let mark = PDFDrawing.mark(at: pagePoint(event, sheet: sheet), in: sheet)
            editor.selectMark(mark, on: sheet.id)
            if let mark {
                menu.addItem(menuItem(mark.deleteTitle, action: #selector(deleteMark)))
                return menu
            }
        }
        menu.addItem(menuItem(L10n.text("保存为图片"), action: #selector(saveImages), pageIDs: ids))
        if !editor.batchVisible {
            menu.addItem(menuItem(L10n.text("添加到目录"), action: #selector(addBookmark), pageIDs: [sheet.id]))
        }
        let deleteTitle = ids.count == 1 ? L10n.text("删除当前页") : L10n.format("删除选中的%lld页", ids.count)
        menu.addItem(menuItem(deleteTitle, action: #selector(deletePages), pageIDs: ids))
        return menu
    }

    private func menuItem(_ title: String, action: Selector, pageIDs: Set<Int>? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = pageIDs
        return item
    }

    @objc private func addBookmark(_ sender: NSMenuItem) {
        if let id = (sender.representedObject as? Set<Int>)?.first { editor?.addBookmark(page:id) }
    }

    @objc private func saveImages(_ sender: NSMenuItem) {
        if let ids = sender.representedObject as? Set<Int> { editor?.exportImages(pageIDs: ids) }
    }

    @objc private func deleteMark() { editor?.removeSelection() }
    @objc private func deletePages(_ sender: NSMenuItem) {
        if let ids = sender.representedObject as? Set<Int> { editor?.requestPageDeletion(ids) }
    }

    private func pagePoint(_ event: NSEvent, sheet: Sheet) -> CGPoint {
        let location = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(sheet.size.width, max(0, location.x * sheet.size.width / bounds.width)),
                       y: min(sheet.size.height, max(0, location.y * sheet.size.height / bounds.height)))
    }

    private func rectangle(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).standardized
    }
}

extension Mark {
    var deleteTitle: String {
        switch content {
        case .text: return L10n.text("删除文字")
        case .signature: return L10n.text("删除签名")
        case .watermark: return L10n.text("删除水印")
        case let .graphic(g): return L10n.text("删除" + g.kind.rawValue)
        case .redaction: return L10n.text("删除遮盖")
        }
    }
}
