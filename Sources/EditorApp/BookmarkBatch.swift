import SwiftUI
import EditorCore
import PDFKit

struct BookmarkBatch {
    struct Row: Identifiable {
        var id: Int
        var bookmark: Bookmark
        var error: String?
        var warning: String?
    }
    var text = ""
    // Preserve PDF destinations and exact punctuation for unmodified extracted rows.
    var embedded: [Int: (line: String, item: Bookmark)] = [:]
    var extraction: UUID?
    var auto = true
    var replace = false
    var printed = "1"
    var actual = "1"
    var offset = 0
    private static let pattern = try! NSRegularExpression(pattern: #"^(.+?)(?:[\s.·•…⋯。・∙‧⋅_\-—]+)([0-9]+)\s*$"#)
    private static let numbering = try! NSRegularExpression(pattern: #"^([0-9]+(?:\.[0-9]+)+)(?:\D|$)"#)

    fileprivate static func pageID(for number: Int, in sheets: [Sheet]) -> Int? {
        guard number > 0, number <= sheets.count else { return nil }
        return sheets[number - 1].id
    }

    func parse(_ sheets: [Sheet]) -> [Row] {
        var rows = [Row]()
        var seen = Set<String>()
        var previous = 0
        for (index,raw) in text.components(separatedBy: "\n").enumerated() {
            let line = raw.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            var title = line
            var number: Int?
            let ns = line as NSString
            if let m = Self.pattern.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                title = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
                number = Int(ns.substring(with: m.range(at: 2)))
            }
            let indent = raw.prefix(while: { $0.isWhitespace }).reduce(0) { $0 + ($1 == " " ? 1 : 2) }
            var depth = (indent+1)/2
            let source = embedded[index].flatMap { $0.line == raw ? $0.item : nil }
            if let source {
                title = source.title
                depth = source.depth
            } else if auto {
                if let match = Self.numbering.firstMatch(in: title, range: NSRange(location: 0, length: (title as NSString).length)) {
                    depth = (title as NSString).substring(with: match.range(at: 1)).filter { $0 == "." }.count
                } else if let prefix = title.range(of: #"^第\s*[〇零一二三四五六七八九十百千万两0-9]+\s*[章节節]"#, options: .regularExpression) {
                    depth = title[prefix].last == "章" ? 0 : 1
                }
            }
            var error: String?
            var warning: String?
            var target: Int?
            if let number {
                let (n,overflow) = number.addingReportingOverflow(offset)
                if !overflow, let id = Self.pageID(for: n, in: sheets) {
                    target = id
                    if n < previous { warning = "页码倒序" }
                    previous = n
                } else { error = "页码越界" }
            } else { error = Int(line) == nil ? "缺少页码" : "缺少标题" }
            if title.isEmpty { error = "缺少标题" }
            if !seen.insert(title).inserted { warning = "标题重复" }
            let limit = min(2,(rows.last?.bookmark.depth ?? -1)+1)
            if depth > limit { depth = limit; warning = "已调整跳级" }
            var item = Bookmark(title,pageID:target,depth:depth)
            if let source, source.pageID == target {
                item.sourcePoint = source.sourcePoint
                item.zoom = source.zoom
            }
            rows.append(Row(id:index,bookmark:item,error:error,warning:warning))
        }
        return rows
    }
}

extension Editor {
    func startBatch(calibrate: Bool = false) {
        guard !isReading, !exporting, validateEdit() else { return }
        let pages = selectedPages
        setToolbarTool(.batch)
        activate(.select)
        selectPages(pages)
        showsPreviewSidebar = true
        previewPane = .outline
        batch = BookmarkBatch()
        batch.actual = String((index ?? 0)+1)
        calibratingExisting = calibrate
    }

    private func validateExtractionPages(_ pages: some Sequence<Sheet>) -> Bool {
        guard !pages.contains(where: { $0.marks.contains(where: \.isRedaction) }) else {
            notice = L10n.text("不能从含遮盖的页面提取目录。")
            return false
        }
        return true
    }

    func extractContents() {
        guard batchVisible, batch.extraction == nil, !exporting else { return }
        if restricted && sourceMask & 16 == 0 { securityNotice(); return }
        let ids = selectedPages.isEmpty ? Set([pageID].compactMap { $0 }) : selectedPages
        let chosen = sheets.filter { ids.contains($0.id) }
        guard validateExtractionPages(chosen) else { return }
        guard let pdf = indexedPDF else { return }
        // A cover or body page has no printed contents. Prefer real destinations
        // when extracting the whole book, without appending a duplicate tree.
        let wholeBook = selectedPages.isEmpty || chosen.count == sheets.count
        if wholeBook, batch.text.isEmpty, !sheets.hasRedactions {
            let outline = Bookmark.read(pdf)
            let numbers = pageNumbers
            if !outline.isEmpty, outline.allSatisfy({ $0.pageID.flatMap { numbers[$0] } != nil }),
               !chosen.contains(where: { ContentsLines.hasHeading(pdf.page(at: $0.id - 1)?.string ?? "") }) {
                var next = batch
                var lines = [String]()
                for item in outline {
                    guard let page = item.pageID.flatMap({ numbers[$0] }) else { return }
                    let title = item.title.components(separatedBy: .newlines).joined(separator: " ")
                    let line = String(repeating: "  ", count: min(2,item.depth)) + title + " " + String(page)
                    next.embedded[lines.count] = (line,item)
                    lines.append(line)
                }
                next.text = lines.joined(separator: "\n")
                next.offset = 0
                if bookmarks.count == outline.count && zip(bookmarks,outline).allSatisfy({
                    $0.title == $1.title && $0.pageID == $1.pageID && $0.depth == $1.depth
                }) { next.replace = true }
                batch = next
                return
            }
        }
        guard let document, !chosen.isEmpty else { return }
        if !batch.embedded.isEmpty {
            if !batch.text.isEmpty { return }
            batch.embedded.removeAll()
        }
        let pages = chosen.map(\.id)
        let token = UUID()
        batch.extraction = token
        let data = document.data, password = document.password
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = try? ContentsLines.read(data, password: password, pages: pages)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.batchVisible, self.batch.extraction == token else { return }
                self.batch.extraction = nil
                guard let result, !result.isEmpty else {
                    self.notice = L10n.text("未提取到文字，请粘贴目录文本。")
                    return
                }
                let currentPages = self.sheets.lazy.filter { ids.contains($0.id) }
                guard self.validateExtractionPages(currentPages) else { return }
                self.batch.text += (self.batch.text.isEmpty ? "" : "\n") + result
            }
        }
    }

    var batchPreview: [Bookmark] {
        if calibratingExisting {
            let numbers = pageNumbers
            return bookmarks.map { row in
                var b = row
                if let id = b.pageID, let n = numbers[id], batch.offset != 0 {
                    let target = n + batch.offset
                    b.pageID = BookmarkBatch.pageID(for: target, in: sheets) ?? -1
                    b.sourcePoint = nil
                    b.zoom = 0
                }
                return b
            }
        }
        return (batch.replace ? [] : bookmarks) + batchRows.map(\.bookmark)
    }

    var canApplyBatch: Bool {
        if calibratingExisting {
            let numbers = pageNumbers
            return batch.offset != 0 && !batchPreview.contains { $0.pageID.map { numbers[$0] == nil } ?? false }
        }
        return batch.extraction == nil && !batchRows.isEmpty && !batchRows.contains { $0.error != nil }
    }

    func applyBatch() {
        guard batchVisible, canApplyBatch, validateEdit() else { return }
        commitBookmarks(batchPreview)
        bookmarkSelection = nil
        selectedBatchRow = nil
        setToolbarTool(nil)
    }
}

struct BatchInspector: View {
    @ObservedObject var editor: Editor

    private var difference: Int? {
        guard let a = Int(editor.batch.actual), let p = Int(editor.batch.printed),
              a > 0, a <= editor.sheets.count, p > 0, p < 100000000 else { return nil }
        return a-p
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(editor.calibratingExisting ? "校准页码" : "批量创建目录").font(.headline)
                Spacer()
                Button { editor.toggleToolbarTool(.batch) } label: { Image(systemName:"xmark") }
                    .buttonStyle(.plain).buttonHint("取消目录预览")
            }.padding(12)
            EditorAppearance.horizontalRule
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !editor.calibratingExisting {
                        HStack {
                            Button("从页面提取") { editor.extractContents() }.disabled(editor.batch.extraction != nil).buttonHint("从页面提取目录文字")
                            if editor.batch.extraction != nil { ProgressView().controlSize(.small) }
                            Button("粘贴") {
                                if let value = NSPasteboard.general.string(forType:.string) {
                                    editor.batch.text += (editor.batch.text.isEmpty ? "" : "\n") + value
                                }
                            }.buttonHint("粘贴剪贴板中的目录")
                        }
                        Text("每行一个标题和页码，例如「第一章 绪论 1」。用两个空格缩进一级。")
                            .font(.caption).foregroundStyle(.secondary)
                        TextEditor(text:$editor.batch.text).font(.system(size:12,design:.monospaced))
                            .frame(height:150).border(Color.secondary.opacity(0.25)).accessibilityLabel("目录文本")
                        Toggle("自动识别层级",isOn:$editor.batch.auto).buttonHint("自动识别层级")
                        Picker("写入方式",selection:$editor.batch.replace) {
                            Text("追加").tag(false)
                            Text("替换").tag(true)
                        }.pickerStyle(.segmented).labelsHidden().buttonHint("选择目录写入方式")
                        if editor.batch.replace && !editor.bookmarks.isEmpty {
                            Text("应用后将替换原目录，可撤销。").foregroundStyle(.orange)
                        }
                    }
                    Divider()
                    Text("校准页码").font(.headline)
                    HStack { Text("印刷页码"); Spacer(); TextField("",text:$editor.batch.printed).frame(width:62) }
                    HStack { Text("PDF 页码"); Spacer(); TextField("",text:$editor.batch.actual).frame(width:62) }
                    Button("使用当前页") { editor.batch.actual = String((editor.index ?? 0)+1) }.buttonHint("使用当前 PDF 页码")
                    HStack {
                        Button("校准") { if let d = difference { editor.batch.offset = d } }.disabled(difference == nil).buttonHint("根据印刷页码校准目录")
                        Button("重置") { editor.batch.offset = 0 }.buttonHint("重置页码偏移")
                        Spacer()
                        Text(verbatim:String(format:"%+d",editor.batch.offset))
                    }
                    if editor.calibratingExisting && !editor.canApplyBatch && editor.batch.offset != 0 {
                        Text("页码越界").foregroundStyle(.red)
                    }
                    if !editor.calibratingExisting {
                        Divider()
                        let issues = editor.batchRows.filter { $0.error != nil || $0.warning != nil }
                        Text(L10n.format("共 %lld 项，%lld 项需要检查",editor.batchRows.count,issues.count))
                        ForEach(issues) { row in
                            Button {
                                editor.selectedBatchRow = row.id
                                editor.jump(row.bookmark)
                            } label: {
                                Text(verbatim:"\(row.id+1) · "+L10n.text(row.error ?? row.warning ?? "")+" · "+row.bookmark.title)
                                    .lineLimit(2).foregroundStyle(row.error != nil ? Color.red : .orange)
                            }.buttonStyle(.plain).buttonHint("跳转并修正此行")
                        }
                        if let line = editor.selectedBatchRow, editor.batch.text.components(separatedBy:"\n").indices.contains(line) {
                            TextField("修正此行",text:Binding(get:{
                                let lines = editor.batch.text.components(separatedBy:"\n")
                                return lines.indices.contains(line) ? lines[line] : ""
                            },set:{ value in
                                var lines = editor.batch.text.components(separatedBy:"\n")
                                guard lines.indices.contains(line) else { return }
                                lines[line] = value
                                editor.batch.text = lines.joined(separator:"\n")
                            })).textFieldStyle(.roundedBorder)
                        }
                    }
                }.padding(12)
            }
            EditorAppearance.horizontalRule
            HStack {
                Button("取消") { editor.toggleToolbarTool(.batch) }.buttonHint("取消目录预览")
                Spacer()
                Button("应用目录") { editor.applyBatch() }.buttonStyle(.borderedProminent).disabled(!editor.canApplyBatch).buttonHint("应用目录")
            }.padding(12)
        }.background(Color(nsColor:EditorAppearance.sidebar))
    }
}
