import EditorCore
import PDFKit
import SwiftUI

enum PreviewPane: CaseIterable {
    case thumbnails, outline

    var title: String { L10n.text(self == .thumbnails ? "缩略图" : "目录") }
}

struct PreviewSidebar: View {
    @ObservedObject var editor: Editor

    var body: some View {
        VStack(spacing: 0) {
            if !editor.isReading || !editor.bookmarks.isEmpty {
                HStack(spacing: 2) {
                    ForEach(PreviewPane.allCases, id: \.self) { pane in
                        let selected = editor.previewPane == pane
                        Button { if editor.finishBookmark() { editor.previewPane = pane } } label: {
                            Text(verbatim: pane.title)
                                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                                .lineLimit(1).minimumScaleFactor(0.72)
                                .frame(maxWidth: .infinity, minHeight: 24)
                                .background(selected ? Color(nsColor: EditorAppearance.sidebar) : .clear,
                                            in: RoundedRectangle(cornerRadius: 5))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(selected ? .primary : .secondary)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .buttonHint(pane.title)
                    }
                }
                .padding(2)
                .background(Color(nsColor: EditorAppearance.canvas), in: RoundedRectangle(cornerRadius: 7))
                .padding(.horizontal, 6)
                .frame(height: 40)
                EditorAppearance.horizontalRule
            }
            Group {
                if editor.previewPane == .thumbnails {
                    ContinuousPages(editor: editor, thumbnails: true)
                } else {
                    BookmarkList(editor: editor)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: EditorAppearance.sidebar))
    }

}

private struct BookmarkList: View {
    @ObservedObject var editor: Editor
    @FocusState private var focused: UUID?
    @FocusState private var typing: Bool
    @State private var rowFrames: [UUID: CGRect] = [:]
    @State private var dropID: UUID?
    @State private var placement = Editor.Placement.before

    private var editable: Bool { !editor.isReading && !editor.batchVisible }

    private var rows: [Bookmark] {
        var list = editor.batchVisible ? editor.batchPreview : editor.bookmarks
        if let field = editor.bookmarkField, let index = field.insertion {
            list.insert(field.item,at:min(index,list.count))
        }
        if editor.isReading { list = list.readingOutline }
        return list
    }

    var body: some View {
        let list = rows
        let numbers = editor.pageNumbers
        let current = editor.bookmarkSelection ?? list.currentBookmark(page:editor.pageID,numbers:numbers)
        let active = editor.bookmarkField?.item.id ?? current
        let visible = visibleIndices(list).map { OutlineRow(id: list[$0].id, index: $0) }
        VStack(spacing:0) {
            if editable {
                HStack {
                    Button { editor.addBookmark(page:editor.pageID) } label: { Image(systemName:"plus").frame(width:24,height:26) }
                        .buttonHint("添加到目录").accessibilityLabel("添加到目录")
                    Spacer()
                    Menu {
                        Button("批量创建目录") { editor.startBatch() }
                        Button("校准页码") { editor.startBatch(calibrate:true) }.disabled(editor.bookmarks.isEmpty)
                    } label: { Image(systemName:"ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width:24).buttonHint("更多目录操作")
                }.buttonStyle(.plain).padding(.horizontal,8).padding(.vertical,3)
                EditorAppearance.horizontalRule
            } else if editor.batchVisible {
                Text("目录预览").font(.caption).foregroundStyle(.secondary).padding(6)
            }
            if list.isEmpty {
                Spacer()
                Image(systemName:"list.bullet").font(.title2).foregroundStyle(.secondary)
                Text("此 PDF 没有内嵌目录").font(.callout).multilineTextAlignment(.center).padding(6)
                if editable {
                    Button("添加当前页") { editor.addBookmark(page:editor.pageID) }.buttonHint("添加到目录")
                    Button("批量创建目录") { editor.startBatch() }.buttonStyle(.link).padding(.top,6).buttonHint("批量创建目录")
                }
                Spacer()
            } else {
                GeometryReader { viewport in
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing:2) {
                                ForEach(visible) { entry in
                                    let i = entry.index
                                    let item = list[i]
                                    let child = i+1 < list.count && list[i+1].depth > item.depth
                                    row(item,number:item.pageID.flatMap { numbers[$0] },active:item.id == active,
                                        children:child, narrow:viewport.size.width < 140)
                                        .id(item.id)
                                }
                            }.padding(4).background(InspectorScrollStyle())
                        }
                        .coordinateSpace(name: "outlineViewport")
                        .onPreferenceChange(OutlineFrames.self) { rowFrames = $0 }
                        .task(id:OutlineFocus(id:active,size:viewport.size)) {
                            guard let active else {return}
                            await Task.yield()
                            guard !Task.isCancelled else {return}
                            proxy.scrollTo(active)
                        }
                    }
                }
            }
        }
    }

    private func visibleIndices(_ list: [Bookmark]) -> [Int] {
        var hidden: Int?
        var result = [Int]()
        for i in list.indices {
            if let hidden, list[i].depth > hidden {continue}
            result.append(i)
            hidden = !editor.batchVisible && editor.collapsed.contains(list[i].id) ? list[i].depth : nil
        }
        return result
    }

    @ViewBuilder
    private func row(_ item: Bookmark,number: Int?,active: Bool,children: Bool,narrow: Bool) -> some View {
        let id = item.id
        if editor.bookmarkField?.item.id == id {
            TextField("目录标题",text:Binding(get:{editor.bookmarkField?.value ?? ""},set:{editor.bookmarkField?.value = $0}))
                .textFieldStyle(.roundedBorder).focused($typing)
                .onSubmit { _ = editor.finishBookmark() }
                .onExitCommand { editor.bookmarkField = nil }
                .onAppear { DispatchQueue.main.async { typing = true } }
                .onChange(of:typing) { value in
                    if !value && editor.bookmarkField?.item.id == id && editor.notice == nil { _ = editor.finishBookmark() }
                }
        } else {
            HStack(spacing:2) {
                if children {
                    Button {
                        if !editor.collapsed.insert(id).inserted {editor.collapsed.remove(id)}
                    } label: {
                        Image(systemName:editor.collapsed.contains(id) ? "chevron.right":"chevron.down")
                            .font(.system(size:9)).frame(width:12,height:20)
                    }.buttonStyle(.plain).disabled(editor.batchVisible).buttonHint(L10n.text(editor.collapsed.contains(id) ? "展开子目录" : "收起子目录"))
                }
                Text(verbatim:item.title.isEmpty ? L10n.text("无标题") : item.title)
                    .font(.system(size:12,weight:item.depth==0 ? .semibold:.regular))
                    .lineLimit(2).frame(maxWidth:.infinity,alignment:.leading)
                    .contentShape(Rectangle())
                    .onTapGesture(count:2) { if editable {editor.editBookmark(item,page:false)} }
                    .simultaneousGesture(TapGesture().onEnded { navigate(item) })
                if let number {
                    Text(verbatim:String(number)).font(.caption.monospacedDigit()).fixedSize()
                        .foregroundStyle(.secondary).padding(.vertical,5).contentShape(Rectangle())
                        .onTapGesture(count:2) { if editable {editor.editBookmark(item,page:true)} }
                        .simultaneousGesture(TapGesture().onEnded {navigate(item)})
                } else if editable || editor.batchVisible {
                    Button {editor.editBookmark(item,page:true)} label:{
                        Image(systemName:item.pageID == nil ? "minus" : "exclamationmark.triangle")
                            .foregroundStyle(item.pageID == nil ? Color.secondary : Color.red)
                    }.buttonStyle(.plain).disabled(!editable).buttonHint("修改页码")
                }
            }
            .padding(.leading,CGFloat(min(item.depth,4)) * (narrow ? 5:13)+3)
            .padding(.trailing,4).padding(.vertical,4)
            .background(active ? Color.accentColor.opacity(0.14):.clear,in:RoundedRectangle(cornerRadius:5))
            .contentShape(Rectangle())
            .help(item.title)
            .accessibilityAddTraits(active ? .isSelected:[])
            .modifier(BookmarkInteraction(editor:editor,item:item,enabled:editable,focused:$focused,
                                           frames:rowFrames,dropID:$dropID,placement:$placement))
        }
    }

    private func navigate(_ item:Bookmark) {
        if editable {focused = item.id}
        editor.jump(item)
    }
}

private struct OutlineRow: Identifiable {
    let id: UUID
    let index: Int
}

private struct OutlineFocus: Equatable {
    let id: UUID?
    let size: CGSize
}

private struct BookmarkInteraction: ViewModifier {
    @ObservedObject var editor: Editor
    var item: Bookmark
    var enabled: Bool
    var focused: FocusState<UUID?>.Binding
    let frames: [UUID: CGRect]
    @Binding var dropID: UUID?
    @Binding var placement: Editor.Placement

    @ViewBuilder func body(content:Content) -> some View {
        if enabled {
            content.focusable().focused(focused,equals:item.id)
                .onDeleteCommand { if focused.wrappedValue == item.id { editor.removeBookmark(item.id) } }
                .contextMenu {
                    Button("添加同级目录") {editor.addBookmark(page:editor.pageID,relative:item.id)}
                    Button("添加子目录") {editor.addBookmark(page:editor.pageID,relative:item.id,child:true)}
                        .disabled(item.depth >= 2)
                    Divider()
                    Button("重命名") {editor.editBookmark(item,page:false)}
                    Button("修改页码") {editor.editBookmark(item,page:true)}
                    Button("将当前页设为目标页") {editor.changeTarget(item.id)}
                    Divider()
                    Button("提升一级") {editor.indentBookmark(item.id,by:-1)}.disabled(item.depth==0)
                    Button("降低一级") {editor.indentBookmark(item.id,by:1)}.disabled(item.depth>=2)
                    Divider()
                    Button("删除目录并保留子项",role:.destructive) {editor.removeBookmark(item.id)}
                }
                .background(GeometryReader { geometry in
                    Color.clear.preference(key: OutlineFrames.self, value: [
                        item.id: geometry.frame(in: .named("outlineViewport"))
                    ])
                })
                .simultaneousGesture(
                    DragGesture(minimumDistance: 5, coordinateSpace: .named("outlineViewport"))
                        .onChanged { value in
                            guard let hit = destination(value.location) else { dropID = nil; return }
                            dropID = hit.0
                            placement = hit.1
                        }
                        .onEnded { value in
                            dropID = nil
                            guard let hit = destination(value.location) else { return }
                            editor.moveBookmark(item.id, to: hit.0, at: hit.1)
                        }
                )
                .overlay {
                    if dropID == item.id {
                        Rectangle().fill(Color.accentColor).frame(height:2)
                            .padding(.leading,placement == .inside ? 18:0)
                            .frame(maxHeight:.infinity,alignment:placement == .before ? .top:.bottom)
                            .allowsHitTesting(false)
                    }
                }
        } else { content }
    }

    // Resolve the release point against visible rows, including wrapped titles.
    private func destination(_ point: CGPoint) -> (UUID, Editor.Placement)? {
        guard let (id, frame) = frames.first(where: { $0.value.insetBy(dx: 0, dy: -1).contains(point) }),
              id != item.id, let target = editor.bookmarks.first(where: { $0.id == id }) else { return nil }
        let center = abs(point.y - frame.midY) < frame.height * 0.25
        if center && point.x > frame.minX + 55 && target.depth < 2 { return (id, .inside) }
        return (id, point.y < frame.midY ? .before : .after)
    }
}

private struct OutlineFrames: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

extension Array where Element == Bookmark {
    // Reading can elide a book's wrapper. Editing and writing always use the complete tree.
    var readingOutline: [Bookmark] {
        var rows = self
        while let first = rows.first, rows.count > 1, rows[1].depth == 1,
              !rows.dropFirst().contains(where:{$0.depth == 0}) {
            let title = first.title.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
            let wrapper = ["目录","目錄","书签","書籤","contents","table of contents","bookmarks",""].contains(title)
            guard wrapper || title.hasPrefix("《") || (first.pageID == nil && rows[1].depth == 1) else { break }
            rows.removeFirst()
            for i in rows.indices { rows[i].depth -= 1 }
        }
        return rows
    }
}
