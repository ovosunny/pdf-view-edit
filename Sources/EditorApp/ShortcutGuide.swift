import SwiftUI
import EditorCore

struct ShortcutExpansion {
    var reading: Set<String> = ["文档与标签", "阅读与搜索"]
    var editing: Set<String> = ["编辑操作", "编辑工具", "图形标注"]

    subscript(readingMode: Bool) -> Set<String> {
        get { readingMode ? reading : editing }
        set { if readingMode { reading = newValue } else { editing = newValue } }
    }
}

struct ShortcutGuide: View {
    @ObservedObject var editor: Editor
    @State private var query = ""

    struct Entry: Identifiable {
        let id: String
        let keys: String
        init(_ name: String, _ keys: String) { id = name; self.keys = keys }

        var caps: [String] {
            let prefix = keys.prefix { "⌘⇧⌃⌥".contains($0) }
            return prefix.map(String.init) + [String(keys.dropFirst(prefix.count))]
        }

        func matches(_ term: String) -> Bool {
            if L10n.text(id).localizedCaseInsensitiveContains(term) { return true }
            var input = term.lowercased().filter { !$0.isWhitespace }
            for (symbol, name) in ShortcutGuide.modifiers + [("⌘","cmd"),("⌥","alt"),("⌃","ctrl"),("−","-")] {
                input = input.replacingOccurrences(of: name.lowercased(), with: symbol)
                input = input.replacingOccurrences(of: symbol + "+", with: symbol)
            }
            if input == "⌘" && term.hasSuffix("+") { input += "+" }
            let parts = input.prefix { "⌘⇧⌃⌥".contains($0) }
            let suffix = input.dropFirst(parts.count)
            let combo = keys.lowercased()
            let mods = combo.prefix { "⌘⇧⌃⌥".contains($0) }
            if suffix.isEmpty { return Set(parts).isSubset(of: Set(mods)) }
            guard parts.isEmpty || Set(parts) == Set(mods) else { return false }
            let key = combo.dropFirst(mods.count)
            return key == suffix || (key == "1–9" && suffix.count == 1 && "123456789".contains(suffix))
        }
    }

    struct Section: Identifiable {
        let id: String
        let rows: [Entry]
        init(_ name: String, _ rows: [Entry]) { id = name; self.rows = rows }
    }

    static let modifiers = [("⌘","Command"),("⇧","Shift"),("⌥","Option"),("⌃","Control")]
    static let sections = [
        Section("文档与标签", [
            Entry("打开 PDF", "⌘O"),
            Entry("保存副本", "⌘S"),
            Entry("另存为", "⇧⌘S"),
            Entry("打印", "⌘P"),
            Entry("关闭当前文档", "⌘W"),
            Entry("下一文档", "⌃Tab"),
            Entry("上一文档", "⌃⇧Tab"),
            Entry("切换到指定文档", "⌘1–9")
        ]),
        Section("阅读与搜索", [
            Entry("切换阅读与编辑", "⇧⌘E"),
            Entry("显示或隐藏页面栏", "⌥⌘S"),
            Entry("显示或隐藏检查器", "⌘I"),
            Entry("搜索", "⌘F"),
            Entry("下一处", "⌘G"),
            Entry("上一处", "⇧⌘G"),
            Entry("上一页", "←"),
            Entry("下一页", "→"),
            Entry("向上滚动", "↑"),
            Entry("向下滚动", "↓"),
            Entry("首页", "⌘↑"),
            Entry("末页", "⌘↓"),
            Entry("向下阅读一屏", "Space"),
            Entry("向上阅读一屏", "⇧Space"),
            Entry("放大页面", "⌘+"),
            Entry("缩小页面", "⌘−"),
            Entry("恢复到 100%", "⌘0")
        ]),
        Section("编辑操作", [
            Entry("撤销", "⌘Z"),
            Entry("重做", "⇧⌘Z"),
            Entry("添加到目录", "⌘D"),
            Entry("下一个标记", "Tab"),
            Entry("上一个标记", "⇧Tab"),
            Entry("删除所选内容", "Delete"),
            Entry("取消操作", "Esc")
        ]),
        Section("编辑工具", [
            Entry("选择", "V"),
            Entry("文字", "T"),
            Entry("标注", "M"),
            Entry("签名", "S"),
            Entry("水印", "W"),
            Entry("遮盖", "R")
        ]),
        Section("图形标注", GraphicKind.allCases.map { Entry($0.rawValue, $0.shortcut) }),
        Section("文字输入", [
            Entry("切换粗体", "⌘B"),
            Entry("字号增加 1 磅", "⌘]"),
            Entry("字号减小 1 磅", "⌘["),
            Entry("增大字号", "⇧⌘>"),
            Entry("减小字号", "⇧⌘<"),
            Entry("完成文字输入", "⌘Return"),
            Entry("全选", "⌘A"),
            Entry("剪切", "⌘X"),
            Entry("复制", "⌘C"),
            Entry("粘贴", "⌘V")
        ]),
    ]

    static func results(_ term: String) -> [Section] {
        guard !term.isEmpty else { return sections }
        return sections.compactMap { group in
            if L10n.text(group.id).localizedCaseInsensitiveContains(term) { return group }
            let hits = group.rows.filter { $0.matches(term) }
            return hits.isEmpty ? nil : Section(group.id, hits)
        }
    }

    private func cap(_ key: String) -> some View {
        Text(verbatim: key).font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 4).frame(minWidth: 21, minHeight: 21)
            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.13)))
            .fixedSize()
    }

    private func groupView(_ group: Section, searching: Bool) -> some View {
        let open = searching || editor.shortcutExpansion[editor.isReading].contains(group.id)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if !searching { editor.shortcutExpansion[editor.isReading].formSymmetricDifference([group.id]) }
            } label: {
                HStack(spacing: 6) {
                    if !searching {
                        Image(systemName: open ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold)).frame(width: 12)
                            .foregroundStyle(.secondary)
                    }
                    Text(verbatim: L10n.text(group.id)).font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text("\(group.rows.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }.frame(minHeight: 35).contentShape(Rectangle())
            }.buttonStyle(.plain).allowsHitTesting(!searching)
            .accessibilityValue(open ? Text("已展开") : Text("已折叠"))
            if open {
                if group.id == "编辑工具" || (searching && group.id == "图形标注") {
                    Text("在编辑模式下关闭检查器，退出输入框后再使用字母键。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 5)
                }
                ForEach(group.rows) { entry in
                    HStack(spacing: 5) {
                        Text(verbatim: L10n.text(entry.id)).font(.system(size: 12))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        HStack(spacing: 3) {
                            ForEach(entry.caps, id: \.self) { cap($0) }
                        }
                    }.frame(minHeight: 29).accessibilityElement(children: .combine)
                }
                Color.clear.frame(height: 7)
            }
            EditorAppearance.horizontalRule
        }
    }

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let groups = Self.results(term)
        VStack(spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索快捷键", text: $query).textFieldStyle(.plain)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel("清空搜索").buttonHint("清空搜索")
                }
            }.padding(.horizontal, 8).frame(height: 28)
            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7))
            .padding(.horizontal, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if groups.isEmpty {
                        Text("未找到匹配的快捷键").foregroundStyle(.secondary).padding(.vertical)
                    }
                    ForEach(groups) { groupView($0, searching: !term.isEmpty) }
                    if term.isEmpty {
                        LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 6) {
                            ForEach(Self.modifiers, id: \.0) { item in
                                Text(verbatim: item.0 + "  " + item.1).font(.caption).foregroundStyle(.secondary)
                            }
                        }.padding(.vertical, 14)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 13)
            }.id(editor.isReading ? "read-" + term : "edit-" + term)
        }
    }
}
