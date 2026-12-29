import CryptoKit
import AppKit
import EditorCore
import ImageIO
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct LocalPDFEditorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    var body: some Scene {
        Window(L10n.text("本地 PDF 编辑器"), id: "editor") {
            EditorWorkspace(session: delegate.session)
                .frame(minWidth: 445, minHeight: 340)
                .background(WindowTiling(delegate: delegate))
        }
        .defaultSize(width: 1100, height: 760)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .commands { WorkspaceCommands(session: delegate.session) }
        Window("本地 PDF 编辑器使用手册", id: "manual") {
            ManualWindow()
        }
        .defaultSize(width: 1080, height: 760)
        .windowResizability(.contentMinSize)
        Settings { DraftSettings(session: delegate.session) }
    }
}

private struct WindowTiling: NSViewRepresentable {
    let delegate: AppDelegate

    func makeNSView(context: Context) -> TilingView { TilingView(delegate: delegate) }
    func updateNSView(_ nsView: TilingView, context: Context) {}

    final class TilingView: NSView, NSWindowDelegate {
        private let appDelegate: AppDelegate
        private weak var windowDelegate: NSWindowDelegate?

        init(delegate: AppDelegate) {
            self.appDelegate = delegate
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        private var tabMonitor: Any?
        deinit { if let tabMonitor { NSEvent.removeMonitor(tabMonitor) } }

        override func viewDidMoveToWindow() {
            if let tabMonitor { NSEvent.removeMonitor(tabMonitor); self.tabMonitor = nil }
            super.viewDidMoveToWindow()
            guard let window else { return }
            tabMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak window] event in
                guard let self, let window, window.isKeyWindow, event.window === window,
                      window.attachedSheet == nil else { return event }
                return self.appDelegate.session.handleTabKey(event) ? nil : event
            }
            appDelegate.editorWindow = window
            guard window.delegate !== self else { return }
            window.collectionBehavior.insert([.fullScreenPrimary, .fullScreenAllowsTiling])
            windowDelegate = window.delegate
            window.delegate = self
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            guard windowDelegate?.windowShouldClose?(sender) ?? true else { return false }
            return appDelegate.session.closeAll()
        }

        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || windowDelegate?.responds(to: selector) == true
        }

        override func forwardingTarget(for selector: Selector!) -> Any? {
            windowDelegate?.responds(to: selector) == true ? windowDelegate : super.forwardingTarget(for: selector)
        }
    }
}

private struct WorkspaceCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var session: EditorSession

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button("本地 PDF 编辑器使用手册") { openWindow(id: "manual") }
                .keyboardShortcut("/", modifiers: [.command, .shift])
        }
        EditorCommands(editor: session.activeEditor, choosePDF: session.choosePDF) { session.closeActive() }
    }
}

private struct EditorCommands: Commands {
    @ObservedObject var editor: Editor
    let choosePDF: () -> Void
    let closeDocument: () -> Void

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("打开 PDF…", action: choosePDF).keyboardShortcut("o")
            Button("保存副本…", action: editor.savePDF).keyboardShortcut("s")
                .disabled(editor.sheets.isEmpty || editor.exporting)
            Button("另存为…", action: editor.savePDF).keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(editor.sheets.isEmpty || editor.exporting)
            Button("打印…", action: editor.printPDF).keyboardShortcut("p")
                .disabled(editor.sheets.isEmpty || editor.exporting)
            Button("关闭文档", action: closeDocument)
                .disabled(editor.sheets.isEmpty || editor.exporting)
        }
        CommandGroup(after: .pasteboard) {
            Group {
                Button("页面栏", action: editor.togglePages).keyboardShortcut("s", modifiers: [.option,.command])
                Button(editor.isReading ? "开始编辑" : "进入阅读", action: editor.toggleReading)
                    .keyboardShortcut("e", modifiers: [.shift,.command])
                Button("查找下一个") { editor.nextMatch(1) }.keyboardShortcut("g")
                Button("查找上一个") { editor.nextMatch(-1) }.keyboardShortcut("g", modifiers: [.shift,.command])
            }.disabled(editor.sheets.isEmpty || editor.exporting)
            Button("检查器") { editor.toggleInfo() }.keyboardShortcut("i")
                .disabled(editor.source == nil || editor.exporting)
            Button("添加到目录") { editor.addBookmark(page: editor.pageID) }
                .keyboardShortcut("d").disabled(editor.isReading || editor.exporting || editor.pageID == nil || editor.batchVisible)
            Button("搜索", action: editor.requestSearch).keyboardShortcut("f")
                .disabled(editor.sheets.isEmpty || editor.exporting)
        }
        CommandGroup(replacing: .undoRedo) {
            Button("撤销", action: editor.undo).keyboardShortcut("z")
                .disabled(editor.isReading || editor.history.isEmpty || editor.exporting)
            Button("重做", action: editor.redo).keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(editor.isReading || editor.future.isEmpty || editor.exporting)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let session = EditorSession()

    // Finder can deliver URLs before SwiftUI attaches the editor window.
    weak var editorWindow: NSWindow? {
        didSet { presentPendingDocument() }
    }
    private var pendingDocument = false
    private var launched = false

    private func presentPendingDocument() {
        guard launched, pendingDocument, editorWindow != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pendingDocument, let window = self.editorWindow else { return }
            self.pendingDocument = false
            if NSApp.isHidden { NSApp.unhide(nil) }
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let open = Set(session.tabs.compactMap { $0.source.map(DraftStore.file) })
            for url in try DraftStore.files() where !open.contains(url) {
                if try DraftStore.expired(url) { try DraftStore.remove(url) }
            }
        } catch { session.openError = error.localizedDescription }
        launched = true
        NSApp.setActivationPolicy(.regular)
        presentPendingDocument()
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        session.closeAll() ? .terminateNow : .terminateCancel
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        session.open(urls)
        pendingDocument = true
        presentPendingDocument()
    }
}

final class Editor: ObservableObject, Identifiable {
    var trackingDraft = false
    var resumeOnEdit = false
    var draftBlocked = false
    var ownsDraft = false
    var draftTimer: DispatchWorkItem?
    var draftFingerprint: Data?
    @Published var draftFailure: String?
    @Published var savedDraftAt: Date?
    @Published var savingDraft = false
    let id = UUID()
    static let zoomRange: ClosedRange<CGFloat> = 0.5...2.5

    enum ToolbarTool: Equatable {
        case select, search, batch, inspect(InspectorTool)
    }

    enum Tool {
        case select, signature(CGImage), mask(RedactionStyle)
    }

    struct Hint {
        let full: String
        let compact: String

        init(_ full: String, _ compact: String) {
            self.full = L10n.text(full)
            self.compact = L10n.text(compact)
        }
    }

    struct Snapshot {
        var sheets: [Sheet]
        let bookmarks: [Bookmark]
        var pageID: Int?
        var nextNumber: Int
        let revision: UUID
    }

    @Published var sheets: [Sheet] = [] {
        didSet { scheduleDraft(); invalidateResults(); if batchVisible { batchRows = batch.parse(sheets) } }
    }
    @Published var pageID: Int?
    @Published private(set) var scrollRequest = UUID()
    struct MarkEdit {
        // Reflow from the selection's anchor so shortening text near an edge restores its position.
        var anchor: Mark
        var id: UUID { anchor.id }
        var options: InspectorOptions
        var issue: String?
        var issueField: InvalidField = .text
    }

    @Published private(set) var markEdit: MarkEdit?
    enum InvalidField: Hashable { case text, color, watermark, number }
    @Published private(set) var validationRequest = UUID()

    weak var inlineText: PageTextInput?
    private(set) var signatureImage: CGImage?
    private var previewingWatermark = false

    // Preview only the visible canvas copy. Export, search and history use sheets.
    func previewWatermark(on id: Int) -> Watermark? {
        guard previewingWatermark, inspector == .watermark, markEdit == nil,
              inspectorOptions.allPages || pageID == id else { return nil }
        let value = inspectorOptions.watermark
        return value.text.isEmpty ? nil : value
    }

    @discardableResult
    func validateEdit() -> Bool {
        guard draft == nil else { notice = L10n.text("请先应用或取消密码设置。"); return false }
        guard finishBookmark(), inlineText?.finish() != false else { return false }
        guard markEdit?.issue != nil else { return true }
        validationRequest = UUID()
        return false
    }

    func discardInvalidInput() {
        guard let edit = markEdit, edit.issue != nil, !exporting else { return }
        // Rebuild the inspector from the last valid page, including any live changes.
        markEdit = nil
        lastEdit = nil
        editSelectedMark()
    }

    private var lastEdit: (field: String, time: TimeInterval)?
    @Published var selection: UUID? {
        didSet {
            if oldValue != selection {
                markEdit = nil
                lastEdit = nil
            }
        }
    }
    @Published private(set) var selectedPages: Set<Int> = []
    @Published var tool: Tool = .select
    @Published private(set) var isReading = false {
        didSet { readingSearch = false }
    }
    @Published var readingSearch = false
    @Published var zoom: CGFloat = 1
    @Published var history: [Snapshot] = []
    @Published private(set) var future: [Snapshot] = []
    @Published var notice: String?
    @Published private(set) var status = ""
    private var feedbackID = UUID()

    private func confirmOutput(_ message: String) {
        status = message
        let token = UUID()
        feedbackID = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.feedbackID == token else { return }
            self.status = ""
        }
    }
    @Published var exporting = false
    @Published private(set) var searchRequest = UUID()
    @Published private(set) var toolbarTool: ToolbarTool?
    @Published var searchQuery = "" {
        didSet { if oldValue != searchQuery { resetQuery() } }
    }
    @Published var inspectorOptions = InspectorOptions()
    @Published private(set) var currentSearchHit: SearchHit?
    @Published private(set) var searchPosition: Int?
    @Published private(set) var searchCount: Int?
    private var searchHits: [SearchHit] = []
    private var searchAnchor: SearchHit?
    private var originalMatches: [Int: [CGRect]]?
    private var submittedQuery: String?
    private static let searchQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private var pendingSearch: BlockOperation?
    @Published private(set) var searching = false
    lazy var indexedPDF: PDFDocument? = document.flatMap { PDFDocument(data: $0.data) }
    @Published var previewPane: PreviewPane = .thumbnails
    @Published var bookmarks: [Bookmark] = [] { didSet { scheduleDraft() } }
    @Published var bookmarkField: BookmarkField?
    @Published var bookmarkSelection: UUID?
    @Published var collapsed = Set<UUID>()
    @Published var batch = BookmarkBatch() {
        didSet { batchRows = batch.parse(sheets) }
    }
    @Published var batchRows = [BookmarkBatch.Row]()
    @Published var selectedBatchRow: Int?
    @Published var calibratingExisting = false
    var batchVisible: Bool { toolbarTool == .batch && !isReading }
    var bookmarkTarget: CGPoint?


    let document: LocalPDF?
    @Published var infoVisible = false
    @Published var shortcutExpansion = ShortcutExpansion()
    @Published var inspectorTab: InspectorTab = .general
    @Published var authorizedOwner = false
    @Published var protection: Protection?
    @Published var configured = false
    @Published var protectionDirty = false
    @Published var draft: PasswordDraft?
    var requiresPassword = false
    var sourceMask: UInt = 255
    var protectedSource: Bool { indexedPDF?.isEncrypted == true }
    var restricted: Bool { protectedSource && !authorizedOwner && sourceMask != 255 }

    private let originalRevision = UUID()
    @Published private var revision: UUID
    @Published private var exportedRevision: UUID?
    private var snapshot: Snapshot {
        Snapshot(sheets: sheets, bookmarks: bookmarks, pageID: pageID, nextNumber: inspectorOptions.graphics.nextNumber, revision: revision)
    }

    var source: URL? { document?.source }
    var name: String { source?.lastPathComponent ?? L10n.text("本地 PDF 编辑器") }
    var hasUnsavedChanges: Bool {
        protectionDirty || draft != nil || (revision != originalRevision && revision != exportedRevision)
    }
    var index: Int? { sheets.firstIndex { $0.id == pageID } }
    var sheet: Sheet? { index.map { sheets[$0] } }
    @Published var showsPreviewSidebar = false
    var showsSearch: Bool { isReading ? readingSearch : toolbarTool == .search }
    var inspector: InspectorTool? {
        guard !isReading else { return nil }
        if case let .inspect(inspector) = toolbarTool { return inspector }
        return nil
    }

    var isMasking: Bool {
        if case .mask = tool { return !isReading && !exporting }
        return false
    }

    @Published private(set) var lastMaskID: UUID?

    private func confirmMask(_ id: UUID) {
        lastMaskID = id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            guard self?.lastMaskID == id else { return }
            self?.lastMaskID = nil
        }
    }

    var operationHint: Hint? {
        switch tool {
        case .signature: return Hint("点击页面，放置签名。", "点击放置签名")
        case .mask: return Hint("拖动框选遮盖区域，按 Esc 退出。", "拖动框选 · Esc 退出")
        case .select: break
        }
        if let edit = markEdit {
            if edit.issue != nil { return Hint("请修正右侧输入，或点「取消」。", "请修正输入") }
            return Hint("修改会同步到页面，点击「完成」结束编辑。", "修改已同步")
        }
        if !selectedPages.isEmpty || selectedSignature { return nil }
        switch toolbarTool {
        case .batch: return nil
        case .search:
            return searchCount == nil && !searching ? Hint("输入关键词，按回车查找。", "回车查找") : nil
        case .inspect(.text):
            return Hint("点击页面输入文字，按 Esc 取消。", "点击页面输入文字")
        case .inspect(.signature):
            return Hint("导入 PNG 签名，再点击页面放置。", "导入 PNG 签名")
        case .inspect(.watermark):
            return Hint("设置水印和应用范围，再点击「应用水印」。", "设置水印和范围")
        case .inspect(.graphic):
            switch inspectorOptions.graphics.kind {
            case .marker:
                return Hint("拖动涂画，按住 Shift 画水平或竖直线，按 Esc 退出。", "拖动画线 · Shift 横竖直线")
            case .number:
                return Hint("点击页面添加序号，按 Esc 退出。", "点击添加序号")
            default:
                return Hint("拖动绘制，按住 Shift 约束方向或比例，按 Esc 退出。", "拖动绘制 · Shift 约束")
            }
        case .inspect(.redaction):
            return Hint("拖动框选遮盖区域，按 Esc 退出。", "拖动框选 · Esc 退出")
        case .select:
            return Hint("点击标记进行编辑，从灰色区域拖动可框选页面。", "点击标记进行编辑")
        case nil:
            return showsPreviewSidebar ? Hint("点击缩略图或目录项跳转页面。", "点击预览项跳页") : nil
        }
    }

    var selectedSignature: Bool {
        guard let selection, let mark = sheet?.marks.first(where: { $0.id == selection }),
              case .signature = mark.content else { return false }
        return true
    }

    weak var documentScrollView: PageScrollView?

    func toggleReading() {
        if isReading && restricted && sourceMask & 236 != 236 {
            securityNotice()
            return
        }
        guard !exporting, validateEdit() else { return }
        if isReading && !trackingDraft && !resumeOnEdit {
            guard prepareDraftForEditing(), isReading else { return }
        }
        documentScrollView?.prepareModeChange()
        if !isReading { setToolbarTool(nil) }
        if !isReading { flushDraft() }
        isReading.toggle()
        if isReading && bookmarks.isEmpty { previewPane = .thumbnails }
        if showsSearch { resumeSearch() }
    }

    func activate(_ tool: Tool) {
        guard !exporting, validateEdit() else { return }
        self.tool = tool
        selection = nil
        selectedPages = []
    }

    init(document: LocalPDF? = nil) {
        self.document = document
        revision = originalRevision
        if let document {
            isReading = true
            sheets = document.sheets
            if let indexedPDF {
                requiresPassword = indexedPDF.isLocked
                if indexedPDF.isEncrypted {
                    if !document.password.isEmpty { _ = indexedPDF.unlock(withPassword: document.password) }
                    sourceMask = indexedPDF.accessPermissions.rawValue
                    authorizedOwner = indexedPDF.permissionsStatus.rawValue == 2
                }
                bookmarks = Bookmark.read(indexedPDF)
                collapsed = Set(bookmarks.readingOutline.filter { $0.depth >= 1 }.map(\.id))
            }
            pageID = sheets.first?.id
        }
    }

    func show(_ id: Int) {
        guard !exporting, validateEdit() else { return }
        guard sheets.contains(where: { $0.id == id }) else { return }
        selectedPages = []
        currentSearchHit = nil
        bookmarkTarget = nil
        focus(id)
        scrollRequest = UUID()
    }

    func focus(_ id: Int) {
        guard pageID != id, markEdit?.issue == nil else { return }
        pageID = id
        bookmarkSelection = nil
        bookmarkTarget = nil
        selection = nil
    }

    private func indexOfMark(_ id: UUID?, on pageIndex: Int) -> Int? {
        sheets[pageIndex].marks.firstIndex { $0.id == id }
    }

    func selectMark(_ mark: Mark?, on id: Int, openInspector: Bool = true) {
        guard !exporting, validateEdit() else { return }
        selectedPages = []
        focus(id)
        selection = mark?.id
        if openInspector { editSelectedMark() }
    }

    func editSelectedMark() {
        guard let id = selection, markEdit == nil,
              let mark = sheet?.marks.first(where: { $0.id == id }) else { return }
        var options = InspectorOptions()
        let inspector: InspectorTool
        switch mark.content {
        case let .graphic(g):
            inspector = .graphic
            options.graphics.current = g
        case let .text(string, style):
            inspector = .text
            options.textOptions = .init(text: string, style: style)
        case .signature:
            inspector = .signature
            options.signatureName = mark.signatureName
        case let .watermark(value):
            inspector = .watermark
            options.watermarkText = value.text
            options.tiledWatermark = value.tiled
            options.watermarkSize = value.size
            options.watermarkSpacing = value.spacing
            options.watermarkOpacity = (value.opacity * 100).rounded()
            options.allPages = sheets.count > 1 && sheets.allSatisfy { page in
                page.marks.contains { $0.watermarkGroup == mark.watermarkGroup }
            }
        case let .redaction(style):
            inspector = .redaction
            options.redactionStyle = style
        }
        tool = .select
        setToolbarTool(.inspect(inspector))
        previewingWatermark = false
        markEdit = MarkEdit(anchor: mark, options: options)
    }

    func updateMarkOptions(_ value: InspectorOptions, target: UUID?) {
        guard !exporting, target == markEdit?.id else { return }
        guard let target else {
            inspectorOptions = value
            if inspector == .watermark { previewingWatermark = true }
            return
        }
        guard selection == target, var edit = markEdit, let index,
              let position = indexOfMark(target, on: index) else { return }
        let previous = edit.options
        edit.options = value
        edit.issue = nil
        switch sheets[index].marks[position].content {
        case let .graphic(old):
            let g = value.graphics.current
            if value.graphics.ink.color != nil, g.kind == .number, let raw = value.numberInput,
               !(1...9999).contains(Int(raw) ?? 0) {
                edit.issue = "请输入 1 到 9999 的序号。"
                edit.issueField = .number
                markEdit = edit
                return
            }
            guard value.graphics.ink.color != nil else {
                edit.issue = "请输入六位十六进制颜色，例如 B82033。"
                edit.issueField = .color
                markEdit = edit
                return
            }
            guard g.kind == old.kind else { return }
            if old != g {
                let slider = old.weight != g.weight ? "weight" : old.diameter != g.diameter ? "diameter" :
                    old.opacity != g.opacity ? "opacity" : nil
                checkpointEdit(slider)
                edit.anchor = applyGraphicChange(g, diameterChanged: old.diameter != g.diameter,
                                                 pageIndex: index, position: position)
            }
        case let .redaction(style):
            guard style != value.redactionStyle else { return }
            checkpoint()
            sheets[index].marks[position].replaceRedactionStyle(value.redactionStyle)
        case .watermark:
            guard let group = edit.anchor.watermarkGroup else { return }
            let text = value.watermarkText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                edit.options.allPages = previous.allPages
                edit.issue = "请输入水印文字，或点「取消」恢复上次内容。"
                edit.issueField = .watermark
                markEdit = edit
                return
            }
            let scopeChanged = previous.allPages != value.allPages
            let field: String?
            if scopeChanged || previous.tiledWatermark != value.tiledWatermark { field = nil }
            else if previous.watermarkText != value.watermarkText { field = "watermarkText" }
            else if previous.watermarkSize != value.watermarkSize { field = "size" }
            else if previous.watermarkSpacing != value.watermarkSpacing { field = "spacing" }
            else if previous.watermarkOpacity != value.watermarkOpacity { field = "opacity" }
            else { return }
            checkpointEdit(field)
            applyWatermarkChange(value, group: group, scopeChanged: scopeChanged, pageIndex: index)
        default: return
        }
        markEdit = edit
    }

    private func applyGraphicChange(_ graphic: Graphic, diameterChanged: Bool,
                                    pageIndex index: Int, position: Int) -> Mark {
        var page = sheets[index]
        var mark = page.marks[position]
        mark.replaceGraphic(graphic)
        if diameterChanged {
            let center = CGPoint(x: mark.rect.midX, y: mark.rect.midY)
            _ = mark.reshape(from: center, to: center, constrained: false, in: page.bounds)
        }
        page.marks[position] = mark
        page.syncSpotlight(graphic)
        if graphic.kind == .spotlight {
            inspectorOptions.graphics.rememberLight(graphic)
        }
        sheets[index] = page
        return mark
    }

    private func applyWatermarkChange(_ value: InspectorOptions, group: UUID,
                                      scopeChanged: Bool, pageIndex index: Int) {
        // Group by insertion, never by watermark text or appearance.
        var pages = sheets
        let watermark = value.watermark
        for i in pages.indices where i == index || scopeChanged || value.allPages {
            if let j = pages[i].marks.firstIndex(where: { $0.watermarkGroup == group }) {
                if i != index && !value.allPages {
                    pages[i].marks.remove(at: j)
                } else {
                    pages[i].marks[j].replaceWatermark(watermark)
                }
            } else if value.allPages {
                let bounds = pages[i].bounds
                pages[i].marks.append(Mark(rect: bounds, content: .watermark(watermark), watermarkGroup: group))
            }
        }
        sheets = pages
    }

    func updateTextOptions(_ input: InspectorOptions.TextOptions, target: UUID?) {
        guard !exporting, target == markEdit?.id else { return }
        var value = input
        let previous = markEdit?.options.textOptions ?? inspectorOptions.textOptions
        if value.fontFamily != previous.fontFamily {
            let faces = value.faces
            value.fontFace = faces.first(where: { $0.label == "Regular" })?.id ?? faces.first?.id ?? ""
        }
        guard value != previous else { return }
        guard let target else {
            inspectorOptions.textOptions = value
            return
        }
        guard selection == target, let index,
              let position = indexOfMark(target, on: index) else { return }
        guard var edit = markEdit else { return }
        edit.options.textOptions = value
        edit.issue = nil
        defer { markEdit = edit }
        edit.issueField = .text
        guard !value.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            edit.issue = "请输入文字，或点「取消」恢复上次内容。"
            return
        }
        guard let color = value.color else {
            edit.issue = "请输入六位十六进制颜色，例如 B82033。"
            edit.issueField = .color
            return
        }
        var mark = edit.anchor
        guard case let .text(old, style) = sheets[index].marks[position].content else { return }
        let font = value.font
        guard old != value.draft || style.font != font || style.color != color else { return }
        guard mark.replaceText(value.draft, style: TextStyle(font: font, color: color),
                               within: sheets[index].bounds) else {
            edit.issue = "文字超出页面尺寸，请缩短文字或减小字号。"
            return
        }

        // Group a burst of typing, but keep each formatting change separately undoable.
        let typing = old != value.draft && style.font == font && style.color == color
        checkpointEdit(typing ? "text" : nil)
        sheets[index].marks[position] = mark
    }

    func selectPages(_ ids: Set<Int>) {
        guard !exporting, validateEdit() else { return }
        selection = nil
        selectedPages = ids
    }

    func step(_ delta: Int) {
        guard let index, sheets.indices.contains(index + delta) else { return }
        show(sheets[index + delta].id)
    }

    func stepZoom(_ direction: Int) {
        let percent = (zoom * 100).rounded() + CGFloat(direction) * 10
        zoom = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, percent / 100))
    }

    func toggleToolbarTool(_ requested: ToolbarTool) {
        guard !exporting, validateEdit() else { return }
        if toolbarTool == requested { setToolbarTool(nil) }
        else if requested == .search { requestSearch() }
        else {
            setToolbarTool(requested)
            switch requested {
            case .inspect(.redaction): activate(.mask(inspectorOptions.redactionStyle))
            case .inspect(.signature):
                if let image = signatureImage { activate(.signature(image)) }
                else if !chooseSignature() { setToolbarTool(nil) }
            case .inspect(.watermark):
                inspectorOptions.watermarkText = ""
                previewingWatermark = true
            case .inspect(.text), .inspect(.graphic): activate(.select)
            default: break
            }
        }
    }

    func setToolbarTool(_ requested: ToolbarTool?) {
        if requested != nil { infoVisible = false }
        guard toolbarTool != requested else { return }
        if toolbarTool == .batch {
            batch = BookmarkBatch()
            selectedBatchRow = nil
            calibratingExisting = false
        }
        if markEdit != nil { selection = nil }
        switch tool {
        case .select where requested != .select: break
        default: activate(.select)
        }
        previewingWatermark = false
        toolbarTool = requested
    }

    func requestSearch() {
        guard !exporting, validateEdit() else { return }
        if isReading { readingSearch = true } else { setToolbarTool(.search) }
        resumeSearch()
        searchRequest = UUID()
    }

    // Edits invalidate visible hits immediately. Reproject on demand, never
    // rescan the immutable PDF on each keystroke or jump while another tool is active.
    private func invalidateResults() {
        guard submittedQuery != nil else { return }
        searchHits = []
        searchCount = nil
        searchPosition = nil
        currentSearchHit = nil
        if showsSearch {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.showsSearch, self.searchCount == nil else { return }
                self.resumeSearch()
            }
        }
    }

    func clearSearch() {
        if searchQuery.isEmpty { resetQuery() } else { searchQuery = "" }
    }

    private func resetQuery() {
        pendingSearch?.cancel()
        pendingSearch = nil
        if searching { searching = false }
        invalidateResults()
        originalMatches = nil
        submittedQuery = nil
        searchAnchor = nil
    }

    private func resumeSearch() {
        guard let query = submittedQuery, !searching else { return }
        guard searchCount != nil else {
            find(query)
            return
        }
        guard !searchHits.isEmpty else { searchPosition = 0; return }
        var index = 0
        if let anchor = searchAnchor {
            if let exact = searchHits.firstIndex(where: { $0.pageID == anchor.pageID && $0.origin == anchor.origin }) {
                index = exact
            } else {
                // Page IDs remain in source order when pages are removed.
                let point = CGPoint(x: anchor.bounds.midX, y: anchor.bounds.midY)
                func distance(_ hit: SearchHit) -> (Int, CGFloat) {
                    (abs(hit.pageID - anchor.pageID), hypot(hit.bounds.midX - point.x, hit.bounds.midY - point.y))
                }
                index = searchHits.indices.min { distance(searchHits[$0]) < distance(searchHits[$1]) } ?? 0
            }
        }
        searchPosition = index + 1
        if showsSearch { moveSearch(0) }
    }

    func find(_ input: String) {
        guard let data = document?.data, !exporting, validateEdit() else { return }
        if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) != input.trimmingCharacters(in: .whitespacesAndNewlines) { searchQuery = input }
        let password = document?.password ?? ""
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !searching else { return }
        if submittedQuery == query, searchCount != nil { resumeSearch(); return }
        let cached = originalMatches
        let pages = sheets
        let version = revision
        submittedQuery = query
        let operation = BlockOperation()
        pendingSearch = operation
        searching = true
        operation.addExecutionBlock { [weak self, weak operation] in
            guard let operation, !operation.isCancelled else { return }
            let result = Result {
                try autoreleasepool { () throws -> ([Int: [CGRect]], [SearchHit]) in
                    let matches: [Int: [CGRect]]
                    if let cached {
                        matches = cached
                    } else {
                        guard let pdf = PDFDocument(data: data) else { throw PDFError.unreadable }
                        if pdf.isLocked && !pdf.unlock(withPassword: password) { throw PDFError.locked }
                        matches = DocumentSearch.sourceMatches(query, in: pdf)
                    }
                    let local = try LocalPDF.workerPages(pages, data: data, password: password)
                    return (matches, DocumentSearch.hits(query, original: matches, sheets: local))
                }
            }
            DispatchQueue.main.async {
                guard let self, self.pendingSearch === operation, !operation.isCancelled else { return }
                self.pendingSearch = nil
                self.searching = false
                do {
                    let (original, hits) = try result.get()
                    self.originalMatches = original
                    guard version == self.revision else {
                        if self.showsSearch { self.resumeSearch() }
                        return
                    }
                    self.searchHits = hits
                    self.searchCount = hits.count
                    self.resumeSearch()
                } catch { self.notice = error.localizedDescription }
            }
        }
        Self.searchQueue.addOperation(operation)
    }

    func moveSearch(_ direction: Int) {
        guard !exporting, validateEdit() else { return }
        guard !searchHits.isEmpty else { return }
        let index = ((searchPosition ?? (direction > 0 ? 0 : 1)) - 1 + direction + searchHits.count) % searchHits.count
        let hit = searchHits[index]
        selectedPages = []
        focus(hit.pageID)
        selection = nil
        searchAnchor = hit
        currentSearchHit = hit
        searchPosition = index + 1
        scrollRequest = UUID()
    }

    func chooseSignature() -> Bool {
        guard !exporting else { return false }
        let target = markEdit?.id
        let panel = NSOpenPanel()
        panel.title = L10n.text("导入签名 PNG…")
        panel.prompt = L10n.text("选择")
        panel.allowedContentTypes = [.png]
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        guard url.isFileURL, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              (CGImageSourceGetType(source) as String?) == UTType.png.identifier,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048
              ] as CFDictionary) else {
            notice = PDFError.invalidImage.localizedDescription
            return false
        }
        guard !exporting, target == markEdit?.id else { return false }
        // Only this open document owns the reusable image. No file bookmark or preferences.
        signatureImage = image
        inspectorOptions.signatureName = url.lastPathComponent
        if let target {
            replaceSignature(image, name: url.lastPathComponent, target: target)
        } else {
            activate(.signature(image))
        }
        return true
    }

    func replaceSignature(_ image: CGImage, name: String, target: UUID) {
        guard !exporting, target == markEdit?.id, selectedSignature, let index,
              let position = indexOfMark(target, on: index) else { return }
        let bounds = sheets[index].bounds
        checkpoint()
        sheets[index].marks[position].replaceSignature(image, name: name, within: bounds)
        markEdit?.options.signatureName = name
    }

    var drawingGraphic: Graphic? {
        guard inspector == .graphic, markEdit == nil else { return nil }
        return inspectorOptions.graphics.current
    }

    func beginGraphic(_ kind: GraphicKind) {
        guard !exporting, validateEdit() else { return }
        activate(.select)
        inspectorOptions.graphics.kind = kind
    }

    func commitGraphic(_ mark: Mark, on id: Int, replacing: Bool) {
        guard !isReading, !exporting, validateEdit(), let g = mark.graphic,
              let index = sheets.firstIndex(where: { $0.id == id }) else { return }
        var page = sheets[index]
        if replacing {
            guard let pos = page.marks.firstIndex(where: { $0.id == mark.id }) else { return }
            page.marks[pos] = mark
        } else {
            page.marks.append(mark)
        }
        checkpoint()
        page.syncSpotlight(g)
        sheets[index] = page
        if replacing {
            if markEdit?.id == mark.id {
                markEdit?.anchor = mark
                markEdit?.options.graphics.current = g
            }
        } else {
            selection = nil
            if g.kind == .number { inspectorOptions.graphics.nextNumber = min(9999, g.number + 1) }
        }
    }

    // Only probe on a double click. Exclude PDF text and annotations, then check
    // a small rendered patch for scanned text, line art or other visible ink.
    func isBlank(_ point: CGPoint, in sheet: Sheet) -> Bool {
        let source = sheet.sourcePoint(for: point)
        guard let page = indexedPDF?.page(at: sheet.id - 1), page.annotation(at: source) == nil else { return false }
        let index = page.characterIndex(at: source)
        if index >= 0, index < page.numberOfCharacters,
           page.characterBounds(at: index).insetBy(dx: -1, dy: -1).contains(source) { return false }
        let side = 16
        guard let sample = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                     bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let bytes = sample.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        sample.setFillColor(CGColor.white)
        sample.fill(CGRect(x: 0, y: 0, width: side, height: side))
        sample.translateBy(x: 8, y: 8)
        sample.scaleBy(x: 2, y: 2)
        sample.translateBy(x: -point.x, y: -point.y)
        var original = sheet
        original.marks = []
        PDFDrawing.draw(original, into: sample, mode: .preview)
        return stride(from: 0, to: side * side * 4, by: 4).allSatisfy {
            min(bytes[$0], bytes[$0 + 1], bytes[$0 + 2]) >= 235
        }
    }

    func insertText(_ string: String, on id: Int, at point: CGPoint) -> Bool {
        guard !exporting, !isReading, let index = sheets.firstIndex(where: { $0.id == id }),
              let color = inspectorOptions.textOptions.color else { return false }
        let style = TextStyle(font: inspectorOptions.textOptions.font, color: color)
        let size = PDFDrawing.textSize(string, style: style)
        let bounds = sheets[index].bounds
        guard size.width <= bounds.width, size.height <= bounds.height else {
            notice = L10n.text("文字超出页面尺寸，请缩短文字或减小字号。")
            return false
        }
        let rect = CGRect(x: point.x, y: point.y - size.height, width: size.width, height: size.height)
        checkpoint()
        sheets[index].marks.append(Mark(rect: bounded(rect, in: bounds), content: .text(string, style)))
        return true
    }

    func signatureRect(_ image: CGImage, at start: CGPoint, in page: Sheet) -> CGRect {
        let ratio = CGFloat(image.height) / CGFloat(image.width)
        let width = min(145, page.size.width * 0.55, page.size.height * 0.42 / ratio)
        return bounded(CGRect(x: start.x, y: start.y - width * ratio, width: width, height: width * ratio), in: page.bounds)
    }

    func place(in page: Sheet, from start: CGPoint, to end: CGPoint, dragged: Mark?) {
        guard !exporting, validateEdit(), let index = sheets.firstIndex(where: { $0.id == page.id }) else { return }
        focus(page.id)
        if let dragged {
            guard hypot(end.x - start.x, end.y - start.y) > 1,
                  let markIndex = indexOfMark(dragged.id, on: index) else { return }
            checkpoint()
            sheets[index].marks[markIndex].rect = bounded(
                dragged.rect.offsetBy(dx: end.x - start.x, dy: end.y - start.y), in: page.bounds
            )
            if markEdit?.id == dragged.id { markEdit?.anchor = sheets[index].marks[markIndex] }
            return
        }
        var mark: Mark
        switch tool {
        case .select:
            return
        case let .signature(image):
            mark = Mark(rect: signatureRect(image, at: start, in: page), content: .signature(image),
                        signatureName: inspectorOptions.signatureName)
        case let .mask(style):
            let rect = CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y)
                .standardized.intersection(page.bounds)
            guard !rect.isNull, rect.width >= 2, rect.height >= 2 else { return }
            mark = Mark(rect: rect, content: .redaction(style))
        }
        checkpoint()
        sheets[index].marks.append(mark)
        if mark.isRedaction { confirmMask(mark.id) } else { tool = .select }
        selection = mark.id
        if !mark.isRedaction, inspector != nil { editSelectedMark() }
    }

    func nudge(dx: CGFloat, dy: CGFloat) {
        guard !isReading, !exporting, validateEdit(), let index,
              let position = indexOfMark(selection, on: index) else { return }
        let mark = sheets[index].marks[position]
        // A watermark is anchored to the page, just as it is for mouse interactions.
        if case .watermark = mark.content { return }
        let next = bounded(mark.rect.offsetBy(dx: dx, dy: dy), in: sheets[index].bounds)
        guard next != mark.rect else { return }
        checkpointEdit("nudge")
        sheets[index].marks[position].rect = next
        if markEdit?.id == mark.id { markEdit?.anchor = sheets[index].marks[position] }
    }

    func scaleSignature(by factor: CGFloat) {
        guard !exporting, let index, let id = selection,
              let markIndex = indexOfMark(id, on: index),
              case .signature = sheets[index].marks[markIndex].content else { return }
        let page = sheets[index]
        let rect = page.marks[markIndex].rect
        let scale = min(factor, page.size.width / rect.width, page.size.height / rect.height)
        guard max(rect.width, rect.height) * scale >= 8, abs(scale - 1) > 0.001 else { return }
        checkpoint()
        sheets[index].marks[markIndex].rect = bounded(
            CGRect(x: rect.midX - rect.width * scale / 2, y: rect.midY - rect.height * scale / 2,
                   width: rect.width * scale, height: rect.height * scale), in: page.bounds
        )
    }

    func addWatermark(_ watermark: Watermark, all: Bool) {
        guard !exporting, validateEdit() else { return }
        guard let index else { return }
        checkpoint()
        let group = UUID()
        for i in all ? Array(sheets.indices) : [index] {
            let bounds = sheets[i].bounds
            sheets[i].marks.append(Mark(rect: bounds, content: .watermark(watermark), watermarkGroup: group))
        }
        activate(.select)
        setToolbarTool(nil)
    }

    func removeSelection() {
        guard !exporting else { return }
        guard let index, let selection,
              sheets[index].marks.contains(where: { $0.id == selection }) else { return }
        checkpoint()
        sheets[index].marks.removeAll { $0.id == selection }
        self.selection = nil
    }

    func deleteSelection() {
        guard !exporting, validateEdit() else { return }
        guard !isReading else { return }
        if selection != nil { removeSelection() }
        else if !selectedPages.isEmpty { requestPageDeletion(selectedPages) }
    }

    func rotateSelectedPages() {
        guard !exporting, validateEdit() else { return }
        let ids = selectedPages
        guard let first = sheets.first(where: { ids.contains($0.id) }) else { return }
        let id = pageID.flatMap { ids.contains($0) ? $0 : nil } ?? first.id
        checkpoint()
        var rotated = sheets
        for index in rotated.indices where ids.contains(rotated[index].id) {
            rotated[index].rotateCounterclockwise()
        }
        sheets = rotated
        selection = nil
        focus(id)
        scrollRequest = UUID()
    }

    func requestPageDeletion(_ requested: Set<Int>) {
        guard !exporting, validateEdit() else { return }
        let ids = requested.intersection(Set(sheets.map(\.id)))
        guard !ids.isEmpty else { return }
        guard ids.count < sheets.count else {
            notice = L10n.text("PDF 必须至少保留一页。")
            return
        }
        let alert = NSAlert()
        alert.messageText = ids.count == 1 ? L10n.text("删除当前页？") : L10n.format("删除选中的%lld页？", ids.count)
        alert.informativeText = L10n.text("可以通过撤销恢复页面。")
        alert.addButton(withTitle: L10n.text("取消"))
        alert.addButton(withTitle: L10n.text("删除"))
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        let nearestIndex = sheets.firstIndex { ids.contains($0.id) } ?? 0
        checkpoint()
        let current = pageID
        sheets.removeAll { ids.contains($0.id) }
        if let current, !ids.contains(current) {
            show(current)
        } else {
            show(sheets[min(nearestIndex, sheets.count - 1)].id)
        }
        selection = nil
    }

    func undo() {
        guard !exporting, validateEdit() else { return }
        guard let previous = history.popLast() else { return }
        future.append(snapshot)
        restore(previous)
    }

    func redo() {
        guard !exporting, validateEdit() else { return }
        guard let next = future.popLast() else { return }
        history.append(snapshot)
        restore(next)
    }

    private func restore(_ snapshot: Snapshot) {
        let editingID = markEdit?.id
        inspectorOptions.graphics.nextNumber = snapshot.nextNumber
        bookmarks = snapshot.bookmarks
        bookmarkSelection = nil
        sheets = snapshot.sheets
        if pageID != snapshot.pageID, let id = snapshot.pageID { show(id) }
        activate(.select)
        if let editingID, let page = sheet, let mark = page.marks.first(where: { $0.id == editingID }) {
            selectMark(mark, on: page.id)
        }
        if inspector == .redaction && markEdit == nil { tool = .mask(inspectorOptions.redactionStyle) }
        if inspector == .signature && markEdit == nil { setToolbarTool(nil) }
        revision = snapshot.revision
        lastEdit = nil
    }

    private func checkpointEdit(_ field: String?) {
        let now = ProcessInfo.processInfo.systemUptime
        if field == nil || lastEdit?.field != field || !hasUnsavedChanges || now - (lastEdit?.time ?? -1) > 0.8 {
            checkpoint()
        }
        lastEdit = field.map { ($0, now) }
    }

    func checkpoint() {
        lastEdit = nil
        history.append(snapshot)
        if history.count > 50 { history.removeFirst() }
        future.removeAll()
        revision = UUID()
    }

    private func bounded(_ rect: CGRect, in bounds: CGRect) -> CGRect {
        CGRect(x: max(0, min(rect.minX, bounds.maxX - rect.width)),
               y: max(0, min(rect.minY, bounds.maxY - rect.height)),
               width: rect.width, height: rect.height)
    }

    func savePDF() {
        guard let document, !exporting, validateEdit() else { return }
        if protectedSource && !configured { securityNotice(); return }
        if batchVisible && !sheets.hasRedactions {
            notice = L10n.text("请先应用或取消目录预览。")
            return
        }
        let pages = sheets
        let redacted = pages.hasRedactions
        if !redacted && hasBrokenBookmarks {
            showsPreviewSidebar = true
            previewPane = .outline
            collapsed.removeAll()
            notice = L10n.text("目录指向已删除的页面。请修正红色页码或删除相应目录。")
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.directoryURL = document.source.deletingLastPathComponent()
        let name = document.source.deletingPathExtension().lastPathComponent
        let suffix = L10n.text(redacted ? "-脱敏" : "-编辑版")
        var proposed = "\(name)\(suffix).pdf"
        var counter = 2
        while FileManager.default.fileExists(atPath: document.source.deletingLastPathComponent().appendingPathComponent(proposed).path) {
            proposed = "\(name)\(suffix)-\(counter).pdf"
            counter += 1
        }
        panel.nameFieldStringValue = proposed
        panel.title = L10n.text(redacted ? "另存为安全遮盖副本" : "另存为 PDF")
        panel.prompt = L10n.text("另存为")
        panel.nameFieldLabel = L10n.text("文件名：")
        panel.message = L10n.text(redacted ? "安全遮盖副本的所有页面都将转为图像。目录、原文字层、链接和表单不会保留。"
            : "保留文档内的目录跳转。原交互表单、外部链接和原有批注不会保留。")
        panel.message = (panel.message ?? "") + "\n" + L10n.text(protection == nil ? "副本未加密" : "副本将加密")
        status = ""
        exporting = true
        guard panel.runModal() == .OK, let url = panel.url else {
            exporting = false
            return
        }
        runOutput(.pdf(url), pages: pages)
    }

    func printPDF() {
        if restricted && sourceMask & 3 != 3 { securityNotice(); return }
        guard document != nil, !sheets.isEmpty, !exporting, validateEdit() else { return }
        exporting = true
        runOutput(.print, pages: sheets)
    }

    func exportImages(pageIDs: Set<Int>) {
        if restricted && sourceMask & 16 == 0 { securityNotice(); return }
        guard let document, !exporting, validateEdit() else { return }
        let pages = sheets.enumerated().compactMap { index, sheet -> (number: Int, sheet: Sheet)? in
            pageIDs.contains(sheet.id) ? (index + 1, sheet) : nil
        }
        guard !pages.isEmpty else { return }

        let panel = NSOpenPanel()
        panel.title = L10n.text("选择图片保存位置")
        panel.prompt = L10n.text("保存为图片")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = document.source.deletingLastPathComponent()
        status = ""
        exporting = true
        guard panel.runModal() == .OK, let parent = panel.url else {
            exporting = false
            return
        }

        let stem = document.source.deletingPathExtension().lastPathComponent + L10n.text("-图片")
        var destination = parent.appendingPathComponent(stem, isDirectory: true)
        var suffix = 2
        while FileManager.default.fileExists(atPath: destination.path) {
            destination = parent.appendingPathComponent("\(stem)-\(suffix)", isDirectory: true)
            suffix += 1
        }
        runOutput(.images(destination, pages.map(\.number)), pages: pages.map(\.sheet))
    }

    private enum Output {
        case pdf(URL), images(URL, [Int]), print
    }

    // Bound raster memory even when different tabs submit large exports together.
    private static let outputQueue = DispatchQueue(label: "local.pdf.output", qos: .userInitiated)

    private func runOutput(_ output: Output, pages: [Sheet]) {
        guard let document, validateEdit() else { exporting = false; return }
        let source = document.source
        let data = document.data
        let password = document.password
        let security = protection
        let outline = pages.hasRedactions ? [] : bookmarks
        let version = revision
        let total = pages.count
        let label: String
        switch output {
        case .print: label = L10n.text("正在准备打印…")
        case .pdf: label = L10n.text("正在另存为 PDF…")
        case .images: label = L10n.text("正在保存图片…")
        }
        feedbackID = UUID()
        status = label
        Self.outputQueue.async {
            let progress: (Int) -> Void = { done in
                guard done == total || done % max(1, total / 100) == 0 else { return }
                DispatchQueue.main.async { self.status = "\(label) \(done) / \(total)" }
            }
            let result = Result { () throws -> URL? in
                let local = try LocalPDF.workerPages(pages, data: data, password: password)
                switch output {
                case .pdf(let url):
                    try PDFExport.write(local, source: source, destination: url,
                                        redacted: local.hasRedactions, bookmarks: outline, protection: security, progress: progress)
                case .images(let directory, let numbers):
                    try PDFExport.writeImages(Array(zip(numbers, local)), to: directory, progress: progress)
                case .print:
                    return try DocumentPrinting.prepare(pages: local, source: source, progress: progress)
                }
                return nil
            }
            DispatchQueue.main.async {
                defer { self.exporting = false }
                self.status = ""
                do {
                    let prepared = try result.get()
                    switch output {
                    case .pdf(let url):
                        self.protectionDirty = false
                        self.exportedRevision = version
                        if self.revision == version { self.clearOwnedDraft() }
                        self.confirmOutput(L10n.format("已保存 %@", url.lastPathComponent))
                    case .images(let directory, _):
                        self.confirmOutput(L10n.format("已保存 %lld 张图片到 %@", total, directory.lastPathComponent))
                    case .print:
                        guard let prepared else { throw PDFError.exportFailed }
                        defer { try? FileManager.default.removeItem(at: prepared.deletingLastPathComponent()) }
                        guard let info = NSPrintInfo.shared.copy() as? NSPrintInfo else { throw PDFError.exportFailed }
                        try DocumentPrinting.withOperation(prepared: prepared, info: info) {
                            $0.jobTitle = L10n.text("本地 PDF 编辑器")
                            $0.showsPrintPanel = true
                            $0.printPanel.options.insert(.showsPreview)
                            $0.showsProgressPanel = true
                            if $0.run() { self.confirmOutput(L10n.text("打印任务已提交")) }
                        }
                    }
                } catch {
                    self.notice = error.localizedDescription + "\n" + L10n.text("请检查目标位置、写入权限或打印机设置后重试。")
                }
            }
        }
    }
}

extension Editor {
    var canCloseWithDraft: Bool {
        DraftStore.enabled && ownsDraft && draftFailure == nil && !protectionDirty && draft == nil
    }

    func scheduleDraft() {
        if resumeOnEdit { trackingDraft = true; resumeOnEdit = false }
        guard trackingDraft else { return }
        draftTimer?.cancel()
        savedDraftAt = nil
        guard DraftStore.enabled else { return }
        let task = DispatchWorkItem { [weak self] in self?.flushDraft() }
        draftTimer = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: task)
    }

    func clearOwnedDraft() {
        draftTimer?.cancel()
        draftTimer = nil
        savedDraftAt = nil
        draftFailure = nil
        guard ownsDraft, let source else { return }
        do {
            try DraftStore.remove(DraftStore.file(source))
            NotificationCenter.default.post(name: .draftsUpdated, object: nil)
            ownsDraft = false
            draftFailure = nil
        } catch { draftFailure = error.localizedDescription }
    }

    func flushDraft() {
        draftTimer?.cancel()
        draftTimer = nil
        guard trackingDraft, DraftStore.enabled, let document else { return }
        var pages = sheets
        var typing = false
        if let input = inlineText, !input.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let index = pages.firstIndex(where: { $0.id == input.pageID }),
           let ink = inspectorOptions.textOptions.color {
            let style = TextStyle(font: inspectorOptions.textOptions.font, color: ink)
            let size = PDFDrawing.textSize(input.string, style: style)
            let frame = CGRect(x: input.anchor.x, y: input.anchor.y - size.height, width: size.width, height: size.height)
            pages[index].marks.append(Mark(rect: bounded(frame, in: pages[index].bounds), content: .text(input.string, style)))
            typing = true
        }
        guard typing || (revision != originalRevision && revision != exportedRevision) else {
            clearOwnedDraft()
            return
        }
        guard !draftBlocked else {
            draftFailure = L10n.text("已有草稿受到保护。请先另存 PDF 或在设置中删除旧草稿。")
            return
        }
        savingDraft = true
        defer { savingDraft = false }
        do {
            let digest = draftFingerprint ?? Data(SHA256.hash(data: document.data))
            draftFingerprint = digest
            let record = EditRecord(source: document.source, fingerprint: digest,
                                    owner: protectedSource && authorizedOwner,
                                    pages: try pages.map(DraftPage.init), outline: bookmarks,
                                    page: pageID, zoom: zoom, number: inspectorOptions.graphics.nextNumber,
                                    hadProtection: configured || protectionDirty || draft != nil)
            try DraftStore.write(record)
            NotificationCenter.default.post(name: .draftsUpdated, object: nil)
            ownsDraft = true
            savedDraftAt = Date()
            draftFailure = nil
        } catch { draftFailure = error.localizedDescription }
    }

    // Reading a PDF never requires its draft key. Check metadata only on entry
    // to editing, and keep an unclaimed draft protected from future writes.
    private func prepareDraftForEditing() -> Bool {
        guard let document else { return false }
        let file = DraftStore.file(document.source)
        guard FileManager.default.fileExists(atPath: file.path) else {
            draftBlocked = false
            trackingDraft = true
            return true
        }
        draftBlocked = true
        do {
            if try DraftStore.expired(file) {
                try DraftStore.remove(file)
                draftBlocked = false
                trackingDraft = true
                return true
            }
            let date = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            let alert = NSAlert()
            alert.messageText = L10n.text("是否继续上次的编辑？")
            alert.informativeText = name + "\n" + (date?.formatted() ?? "") + "\n" +
                L10n.text("打开原件会保留旧草稿，并暂停此文档的自动保存。")
            let encrypted = try DraftStore.encrypted(file)
            if encrypted && !DraftStore.hasKey {
                alert.informativeText += "\n" + L10n.text("此草稿已加密，继续编辑可能需要钥匙串授权。")
            }
            alert.addButton(withTitle: L10n.text("继续编辑"))
            alert.addButton(withTitle: L10n.text("打开原件")).keyEquivalent = "\u{1b}"
            guard alert.runModal() == .alertFirstButtonReturn else {
                trackingDraft = true
                return true
            }
            if encrypted { DraftStore.allowRetry() }
            let record = try DraftStore.read(file)
            let fingerprint = Data(SHA256.hash(data: document.data))
            guard fingerprint == record.fingerprint else {
                notice = L10n.text("原件已更改，已保留旧草稿，无法自动恢复。")
                trackingDraft = true
                return true
            }
            guard (!record.owner || authorizedOwner) && (!restricted || sourceMask & 236 == 236) else {
                notice = L10n.text("恢复草稿需要原件的编辑权限。")
                return false
            }
            try applyRecord(record)
            draftFingerprint = fingerprint
            savedDraftAt = date
            trackingDraft = true
            if record.hadProtection {
                notice = L10n.text("密码和权限设置不会恢复，请在导出前重新设置。")
            }
            return true
        } catch {
            notice = L10n.text("无法读取草稿，已保留原记录。") + "\n" + error.localizedDescription
            return false
        }
    }

    func applyRecord(_ record: EditRecord) throws {
        guard let document else { throw PDFError.invalidPage }
        let originals = Dictionary(uniqueKeysWithValues: document.sheets.map { ($0.id, $0) })
        let restored = try record.pages.map { try $0.restore(from: originals) }
        guard !restored.isEmpty, Set(restored.map(\.id)).count == restored.count else { throw PDFError.invalidPage }
        sheets = restored
        bookmarks = record.outline
        zoom = record.zoom
        inspectorOptions.graphics.nextNumber = record.number
        isReading = false
        revision = UUID()
        show(record.page.flatMap { originals[$0]?.id } ?? restored[0].id)
        draftBlocked = false
        ownsDraft = true
    }
}
