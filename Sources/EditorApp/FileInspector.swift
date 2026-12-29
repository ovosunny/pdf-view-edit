import SwiftUI
import PDFKit
import EditorCore

func openProtected(_ url: URL) throws -> LocalPDF? {
    do { return try LocalPDF(url: url) }
    catch PDFError.locked {
        let alert = NSAlert()
        alert.messageText = url.lastPathComponent
        alert.informativeText = L10n.text("请输入打开密码")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 26))
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: L10n.text("打开"))
        alert.addButton(withTitle: L10n.text("取消")).keyEquivalent = "\u{1b}"
        while alert.runModal() == .alertFirstButtonReturn {
            do { return try LocalPDF(url: url, password: field.stringValue) }
            catch PDFError.locked {
                field.stringValue = ""
                alert.informativeText = PDFError.locked.localizedDescription
            }
        }
        return nil
    }
}

struct PasswordDraft {
    var requireOpen = false
    var limit = false
    var printing = true
    var copying = true
    var editing = false
    var reader = "", repeatReader = "", owner = "", repeatOwner = ""
    var mask: UInt {
        limit ? 32 | (printing ? 3 : 0) | (copying ? 16 : 0) | (editing ? 204 : 0) : 255
    }
    var issue: String? {
        if limit && mask == 255 { return "请至少限制一项权限" }
        var pairs: [(String, String)] = []
        if requireOpen { pairs.append((reader, repeatReader)) }
        if limit { pairs.append((owner, repeatOwner)) }
        for (a, b) in pairs {
            guard !a.isEmpty && !b.isEmpty else { return "请填写并确认密码" }
            guard a == b else { return "两次输入的密码不一致" }
            guard a.utf8.count <= 32 && a.utf8.allSatisfy({ (32...126).contains($0) }) else { return "请使用最多 32 位英文、数字或半角符号" }
        }
        if requireOpen && limit && reader == owner { return "两种密码必须不同" }
        return nil
    }
}

enum InspectorTab { case general, security, shortcuts }

extension Editor {
    func toggleInfo() {
        guard !exporting, source != nil, validateEdit() else { return }
        if !infoVisible {
            if batchVisible { notice = L10n.text("请先应用或取消目录预览。"); return }
            setToolbarTool(nil)
            inspectorTab = .general
        }
        infoVisible.toggle()
    }

    func securityNotice() {
        guard !exporting, draft == nil else { return }
        if !infoVisible { toggleInfo() }
        inspectorTab = .security
        notice = L10n.text(restricted ? "原文件有权限限制，请先验证管理密码。" : "请先为副本设置密码与权限，或明确取消保护。")
    }

    func authorize(_ password: String) {
        guard let data = document?.data, let check = PDFDocument(data: data),
              !password.isEmpty, check.unlock(withPassword: password),
              check.permissionsStatus.rawValue == 2 else {
            notice = L10n.text("管理密码错误")
            return
        }
        authorizedOwner = true
    }

    func applyProtection() {
        guard !exporting, !restricted, let draft, draft.issue == nil else { return }
        if !draft.requireOpen && !draft.limit && !protectedSource && protection == nil {
            self.draft = nil
            return
        }
        if !draft.requireOpen && !draft.limit {
            let alert = NSAlert()
            alert.messageText = L10n.text("确认另存为不受保护的副本？")
            alert.addButton(withTitle: L10n.text("取消"))
            alert.addButton(withTitle: L10n.text("取消保护"))
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        protection = draft.limit || draft.requireOpen ? Protection(
            reader: draft.requireOpen ? draft.reader : "",
            owner: draft.limit ? draft.owner : String(UUID().uuidString.replacingOccurrences(of: "-", with: "")),
            mask: draft.mask) : nil
        configured = true
        protectionDirty = true
        self.draft = nil
    }
}

struct FileInspector: View {
    @ObservedObject var editor: Editor
    @State private var admin = ""
    @State private var reveal = false
    private var pdf: PDFDocument? { editor.indexedPDF }
    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: L10n.text(label))
            Spacer(minLength: 6)
            Text(verbatim: value).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }.font(.callout).padding(.vertical, 3)
    }
    @ViewBuilder private func attribute(_ label: String, _ key: PDFDocumentAttribute) -> some View {
        if let value = pdf?.documentAttributes?[key] as? String, !value.isEmpty { row(label, value) }
        else if let date = pdf?.documentAttributes?[key] as? Date { row(label, date.formatted(date: .numeric, time: .shortened)) }
    }
    private func paper(_ size: CGSize) -> String {
        let w = size.width * 25.4 / 72, h = size.height * 25.4 / 72
        let name = [(210,297,"A4"),(297,420,"A3"),(216,279,"Letter")].first {
            abs(min(w,h)-CGFloat($0.0)) < 1 && abs(max(w,h)-CGFloat($0.1)) < 1
        }?.2
        return (name.map { $0 + " · " } ?? "") + String(format: "%.1f × %.1f mm", w,h)
    }
    @ViewBuilder private var general: some View {
        if let file = editor.document {
            GroupBox {
                row("文件名称", file.source.lastPathComponent)
                row("原文件大小", ByteCountFormatter.string(fromByteCount: Int64(file.data.count), countStyle: .file))
                Button { NSWorkspace.shared.activateFileViewerSelecting([file.source]) } label: {
                    row("文件位置", file.source.deletingLastPathComponent().lastPathComponent + " ↗")
                }.buttonStyle(.plain).buttonHint(L10n.text("在访达中显示原件") + "\n" + file.source.path)
            }
            GroupBox {
                row("总页数", String(editor.sheets.count))
                if let size = editor.sheet?.size {
                    if editor.sheets.contains(where: { $0.size != size }) { Text("混合尺寸").font(.caption) }
                    row("当前页尺寸", paper(size))
                    row("页面方向", L10n.text(size.width > size.height ? "横向" : "纵向"))
                }
            }
            GroupBox {
                attribute("标题", .titleAttribute)
                attribute("作者", .authorAttribute)
                attribute("创建日期", .creationDateAttribute)
                attribute("修改日期", .modificationDateAttribute)
            }
            DisclosureGroup("更多信息") {
                if let pdf { row("PDF 版本", "\(pdf.majorVersion).\(pdf.minorVersion)") }
                attribute("主题", .subjectAttribute)
                attribute("制作软件", .producerAttribute)
                attribute("创建工具", .creatorAttribute)
                if let words = pdf?.documentAttributes?[PDFDocumentAttribute.keywordsAttribute] as? [String], !words.isEmpty {
                    row("关键词", words.joined(separator: ", "))
                }
            }
        }
    }
    private func permissions(_ mask: UInt) -> some View {
        GroupBox {
            ForEach([3,16,4,8,64], id: \.self) { bit in
                let title = [3:"打印",16:"复制内容",4:"修改文档",8:"管理页面",64:"添加标注"][bit]!
                row(title, L10n.text(mask & UInt(bit) == UInt(bit) ? "允许" : "受限"))
            }
        }
    }
    @ViewBuilder private var security: some View {
        row("原文件", L10n.text(editor.protectedSource ? "已加密" : "未加密"))
        row("打开密码", L10n.text(editor.requiresPassword ? "需要" : "无需"))
        permissions(editor.sourceMask)
        if editor.protectedSource && !editor.configured {
            Text("请先为副本设置密码与权限，或明确取消保护。").font(.caption)
        }
        if editor.restricted {
            SecureField("权限管理密码", text: $admin)
            Button("验证管理密码") { editor.authorize(admin); admin = "" }.buttonHint("验证管理密码")
        } else {
            if editor.configured {
                row(editor.protectionDirty ? "待另存" : "副本设置", L10n.text(editor.protection == nil ? "副本未加密" : "副本将加密"))
                if let protection = editor.protection {
                    row("打开密码", L10n.text(protection.reader.isEmpty ? "无需" : "需要"))
                    permissions(protection.mask)
                }
            }
            Button("设置密码与权限") {
                reveal = false
                var d = PasswordDraft()
                let m = editor.protection?.mask ?? (editor.configured ? 255 : editor.sourceMask)
                d.requireOpen = editor.configured ? !(editor.protection?.reader ?? "").isEmpty : editor.requiresPassword
                d.limit = m != 255
                d.printing = m & 3 == 3
                d.copying = m & 16 != 0
                d.editing = m & 204 == 204 && d.limit
                editor.draft = d
            }.buttonHint("设置密码与权限")
        }
        Text("设置仅应用于另存的 PDF 副本。部分阅读器可能不遵守权限限制，敏感内容请使用遮盖。").font(.caption).foregroundStyle(.secondary)
    }
    @ViewBuilder private func password(_ label: LocalizedStringKey, _ value: Binding<String>) -> some View {
        if reveal { TextField(label, text: value) } else { SecureField(label, text: value) }
    }
    private func form(_ d: Binding<PasswordDraft>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("打开文件需要密码", isOn: d.requireOpen).buttonHint("打开文件需要密码")
            if d.wrappedValue.requireOpen {
                password("打开密码", d.reader)
                password("确认密码", d.repeatReader)
            }
            Divider()
            Toggle("限制使用权限", isOn: d.limit).buttonHint("限制使用权限")
            if d.wrappedValue.limit {
                Text("允许接收者").font(.caption)
                Toggle("打印", isOn: d.printing).buttonHint("允许打印")
                Toggle("复制内容", isOn: d.copying).buttonHint("允许复制内容")
                Toggle("修改文档、管理页面和标注", isOn: d.editing).buttonHint("允许编辑页面和标注")
                password("权限管理密码", d.owner)
                password("确认管理密码", d.repeatOwner)
                Text("管理密码用于修改或取消限制，请妥善保管。").font(.caption)
            }
            if d.wrappedValue.requireOpen || d.wrappedValue.limit { Toggle("显示密码", isOn: $reveal).buttonHint("显示密码") }
            if let issue = d.wrappedValue.issue { Text(verbatim: L10n.text(issue)).font(.caption).foregroundStyle(.secondary) }
            HStack {
                Button("取消") { editor.draft = nil }.buttonHint("取消本次设置")
                Spacer()
                Button("应用设置") { editor.applyProtection() }.disabled(d.wrappedValue.issue != nil).buttonStyle(.borderedProminent).buttonHint("应用到另存的 PDF 副本")
            }
        }
    }
    private func tabs(compact: Bool) -> some View {
        Picker("检查器", selection: $editor.inspectorTab) {
            Text(compact ? "一般" : "一般信息").tag(InspectorTab.general)
            Text(compact ? "加密" : "加密与权限").tag(InspectorTab.security)
            Text("快捷键").tag(InspectorTab.shortcuts)
        }.labelsHidden().pickerStyle(.segmented)
    }

    var body: some View {
        VStack {
            HStack {
                Text("检查器").font(.headline)
                Spacer()
                Button { editor.toggleInfo() } label: { Image(systemName:"xmark") }.buttonStyle(.plain).buttonHint("关闭检查器")
            }.padding(.horizontal, 12).padding(.top, 12)
            ViewThatFits(in: .horizontal) {
                tabs(compact: false)
                tabs(compact: true).controlSize(.small)
            }
            .padding(.horizontal, 10).disabled(editor.draft != nil)
            .buttonHint("查看一般信息、加密与权限或快捷键")
            if editor.inspectorTab == .shortcuts && editor.draft == nil {
                ShortcutGuide(editor: editor)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if editor.draft != nil {
                            // SwiftUI may read controls once more while dismissing the form.
                            form(Binding(get: { editor.draft ?? PasswordDraft() }, set: { value in
                                if editor.draft != nil { editor.draft = value }
                            }))
                        }
                        else if editor.inspectorTab == .security { security }
                        else { general }
                    }.padding(10)
                }.id(editor.inspectorTab)
            }
        }.disabled(editor.exporting).background(Color(nsColor: EditorAppearance.sidebar))
    }
}
