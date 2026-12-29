import AppKit
import EditorCore
import SwiftUI
import UniformTypeIdentifiers

final class EditorSession: ObservableObject {
    @Published private(set) var tabs: [Editor] = []
    @Published private(set) var activeID: UUID?
    @Published var openError: String?
    private let emptyEditor = Editor()

    var activeEditor: Editor { tabs.first { $0.id == activeID } ?? emptyEditor }

    func choosePDF() {
        let panel = NSOpenPanel()
        panel.title = L10n.text("打开本地 PDF")
        panel.prompt = L10n.text("打开")
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { open(panel.urls) }
    }

    private func finishActiveEditing() -> Bool {
        activeEditor.finishBookmark() && activeEditor.inlineText?.finish() != false
    }

    func open(_ urls: [URL]) {
        guard finishActiveEditing() else { return }
        var errors: [String] = []
        for url in urls {
            let path = url.standardizedFileURL.resolvingSymlinksInPath()
            if let existing = tabs.first(where: { $0.source?.standardizedFileURL.resolvingSymlinksInPath() == path }) {
                activeEditor.flushDraft()
                activeID = existing.id
                continue
            }
            do {
                guard let file = try openProtected(url) else { continue }
                let editor = Editor(document: file)
                guard editor.indexedPDF?.isLocked == false else { throw PDFError.locked }
                activeEditor.flushDraft()
                tabs.append(editor)
                activeID = editor.id
            } catch {
                errors.append("\(url.lastPathComponent) — \(error.localizedDescription)")
            }
        }
        if !errors.isEmpty { openError = errors.joined(separator: "\n") }
    }

    func select(_ editor: Editor) {
        guard finishActiveEditing() else { return }
        guard tabs.contains(where: { $0 === editor }) else { return }
        activeEditor.flushDraft()
        activeID = editor.id
    }

    // Disambiguate only colliding names, including folders with identical leaf names.
    func title(for editor: Editor) -> String {
        guard let source = editor.source else { return editor.name }
        let peers = tabs.filter { $0 !== editor && $0.name == editor.name }
        guard !peers.isEmpty else { return editor.name }
        let parts = source.deletingLastPathComponent().pathComponents
        let others = peers.compactMap { $0.source?.deletingLastPathComponent().pathComponents }
        for depth in 1...parts.count {
            let suffix = parts.suffix(depth)
            if !others.contains(where: { $0.suffix(depth).elementsEqual(suffix) }) {
                let path = suffix.first == "/" ? source.deletingLastPathComponent().path : suffix.joined(separator: "/")
                return editor.name + " · " + path
            }
        }
        return source.path
    }

    func closeActive() { close(activeEditor) }

    func close(_ editor: Editor) {
        guard !editor.exporting, confirmDiscard([editor]),
              let index = tabs.firstIndex(where: { $0 === editor }) else { return }
        editor.clearSearch()
        tabs.remove(at: index)
        if activeID == editor.id {
            activeID = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)].id
        }
    }

    func closeAll() -> Bool {
        guard !tabs.contains(where: \.exporting), confirmDiscard(tabs) else { return false }
        tabs.forEach { $0.clearSearch() }
        tabs = []
        activeID = nil
        return true
    }

    private func confirmDiscard(_ editors: [Editor]) -> Bool {
        guard editors.allSatisfy({ $0.finishBookmark() && $0.inlineText?.finish() != false }) else { return false }
        editors.forEach { $0.flushDraft() }
        let changed = editors.filter { ($0.hasUnsavedChanges && !$0.canCloseWithDraft) || $0.markEdit?.issue != nil || ($0.batchVisible && !$0.batch.text.isEmpty) }
        guard !changed.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = L10n.text("放弃未保存的修改？已有草稿会保留。")
        alert.informativeText = changed.map { title(for: $0) + ($0.draftFailure.map { " — " + $0 } ?? "") }.joined(separator: "\n")
        alert.addButton(withTitle: L10n.text("取消"))
        alert.addButton(withTitle: L10n.text("放弃修改"))
        return alert.runModal() == .alertSecondButtonReturn
    }
}

struct EditorWorkspace: View {
    @ObservedObject var session: EditorSession
    @AppStorage("editorAppearance") private var appearance = ""
    @State private var fullScreen = false
    @State private var tabsWidth: CGFloat?
    @State private var preferredLeftWidth: CGFloat?
    @State private var preferredRightWidth: CGFloat = 286

    var body: some View {
        VStack(spacing: 0) {
            if session.tabs.isEmpty {
                Text("本地 PDF 编辑器")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background(Color(nsColor: EditorAppearance.sidebar))
            } else {
                tabStrip.frame(height: 38).zIndex(1)
            }
            EditorView(editor: session.activeEditor, choosePDF: session.choosePDF,
                       preferredLeftWidth: $preferredLeftWidth,
                       preferredRightWidth: $preferredRightWidth)
                .id(session.activeEditor.id)
        }
        .background(WindowModeObserver(fullScreen: $fullScreen))
        .ignoresSafeArea(.container, edges: .top)
        .preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
        .navigationTitle(session.title(for: session.activeEditor))
        .alert("操作未完成", isPresented: Binding(
            get: { session.openError != nil },
            set: { if !$0 { session.openError = nil } }
        )) {
            Button("确定") { session.openError = nil }
        } message: {
            Text(session.openError ?? "")
        }
    }

    private var tabStrip: some View {
        // Only the tabs scroll. Cap their viewport at the measured content width.
        HStack(spacing: 0) {
            PageBarButton(editor: session.activeEditor).padding(.trailing, 4)
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        ForEach(session.tabs) { editor in
                            DocumentTab(editor: editor, title: session.title(for: editor), selected: session.activeID == editor.id,
                                        select: { session.select(editor) }, close: { session.close(editor) })
                                .id(editor.id)
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 5)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tabsWidth = $0 }
                }
                .scrollIndicators(.hidden)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { _ in
                    if let id = session.activeID { proxy.scrollTo(id) }
                }
                .onChange(of: session.tabs.map(\.id)) { _ in
                    if let id = session.activeID { proxy.scrollTo(id) }
                }
                .onAppear {
                    if let id = session.activeID { proxy.scrollTo(id) }
                }
                .onChange(of: session.activeID) { id in
                    if let id { proxy.scrollTo(id) }
                }
            }
            .frame(maxWidth: tabsWidth)
            OpenTabButton(action: session.choosePDF).padding(.leading, 2)
            Spacer(minLength: 4)
            InspectorButton(editor: session.activeEditor)
        }
        // Keep traffic lights and a window drag target outside the scrolling tabs.
        .padding(.leading, fullScreen ? 10 : 86)
        .background(Color(nsColor: EditorAppearance.canvas))
        .overlay(alignment: .bottom) { EditorAppearance.horizontalRule }
    }
}

// Observe only the document window, never the Settings window or a save panel.
private struct WindowModeObserver: NSViewRepresentable {
    @Binding var fullScreen: Bool

    func makeNSView(context: Context) -> Probe { Probe(fullScreen: $fullScreen) }
    func updateNSView(_ view: Probe, context: Context) {}

    final class Probe: NSView {
        let state: Binding<Bool>
        init(fullScreen: Binding<Bool>) {
            state = fullScreen
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            guard let window else { return }
            for event in [NSWindow.didEnterFullScreenNotification, NSWindow.willExitFullScreenNotification,
                          NSWindow.didExitFullScreenNotification] {
                center.addObserver(self, selector: #selector(changed(_:)), name: event, object: window)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                self.state.wrappedValue = window.styleMask.contains(.fullScreen)
            }
        }

        @objc private func changed(_ note: Notification) {
            state.wrappedValue = note.name == NSWindow.didEnterFullScreenNotification
        }
    }
}

private struct InspectorButton: View {
    @ObservedObject var editor: Editor
    var body: some View {
        Button { editor.toggleInfo() } label: {
            Image(systemName: "info.circle")
                .frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(EditorToolButtonStyle(active: editor.infoVisible))
        .buttonHint(L10n.text(editor.infoVisible ? "关闭检查器（⌘I）" : "打开检查器（⌘I）")).accessibilityLabel("检查器")
        .accessibilityAddTraits(editor.infoVisible ? .isSelected : [])
        .disabled(editor.exporting)
        .font(.system(size: 16, weight: .regular))
        .fixedSize()
        .padding(.trailing, 10)
    }
}

private struct PageBarButton: View {
    @ObservedObject var editor: Editor

    var body: some View {
        let name = "页面栏"
        return Button {
            editor.togglePages()
        } label: {
            Image(systemName: "sidebar.leading")
                .font(.system(size: 15, weight: .medium))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(EditorToolButtonStyle(active: editor.showsPreviewSidebar))
        .disabled(editor.exporting)
        .foregroundStyle(editor.showsPreviewSidebar ? Color.accentColor : Color.primary)
        .accessibilityLabel(L10n.text(name))
        .accessibilityAddTraits(editor.showsPreviewSidebar ? .isSelected : [])
        .buttonHint(L10n.text(editor.showsPreviewSidebar ? "收起页面栏" : "展开页面栏") + "  ⌥⌘S")
    }

}

private struct OpenTabButton: View {
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button {
            hovered = false
            action()
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(.primary.opacity(hovered ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel("打开 PDF…")
        .buttonHint("打开 PDF（⌘O）")
    }
}

private struct DocumentTab: View {
    @ObservedObject var editor: Editor
    let title: String
    let selected: Bool
    let select: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            Button(action: select) {
                HStack(spacing: 0) {
                    Text(editor.name).truncationMode(.middle)
                    if title != editor.name {
                        Text(String(title.dropFirst(editor.name.count)))
                            .truncationMode(.tail).frame(maxWidth: 146, alignment: .leading)
                            .layoutPriority(1)
                    }
                }
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                    .frame(minWidth: 82, maxWidth: title == editor.name ? 178 : 242, alignment: .leading)
                    .padding(.leading, 13)
                    .overlay(alignment: .leading) {
                        if editor.hasUnsavedChanges {
                            Circle().frame(width: 6, height: 6).padding(.leading, 4)
                        }
                    }
                    .frame(height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(editor.hasUnsavedChanges ? L10n.text("有尚未另存的修改") : "")
            .buttonHint([editor.source?.path ?? editor.name,
                   editor.hasUnsavedChanges ? L10n.text("有尚未另存的修改") : nil]
                .compactMap { $0 }.joined(separator: "\n"))
            .accessibilityAddTraits(selected ? .isSelected : [])

            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: 23, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .disabled(editor.exporting)
            .buttonHint(L10n.text("关闭文档"))
            .accessibilityLabel(L10n.format("关闭 %@", title))
            .padding(.trailing, 2)
        }
        .background(selected ? Color(nsColor: EditorAppearance.sidebar) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6))
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: EditorAppearance.rule))
                    .allowsHitTesting(false)
            }
        }
    }
}
