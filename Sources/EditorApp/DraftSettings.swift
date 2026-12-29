import SwiftUI
import EditorCore

struct DraftSettings: View {
    @ObservedObject var session: EditorSession
    @AppStorage("disableDrafts") var disabled = false
    @AppStorage(DraftStore.encryptionPreference) private var encrypt = false
    @AppStorage("draftDays") var days = 30
    @State private var rows: [Row] = []
    @State private var failure = ""
    struct Row: Identifiable {
        let id: URL
        let source: URL?
        let date: Date
        let size: Int
        let locked: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle("自动保存编辑草稿", isOn: Binding(get: { !disabled }, set: { value in
                disabled = !value
                for editor in session.tabs where !editor.resumeOnEdit { editor.scheduleDraft() }
            })).buttonHint("自动保存编辑草稿")
            Toggle("加密保护本地草稿", isOn: $encrypt)
                .buttonHint("使用本机钥匙串保护草稿")
                .onChange(of: encrypt) { enabled in
                    if enabled { DraftStore.allowRetry() }
                    for editor in session.tabs where editor.trackingDraft && !editor.draftBlocked {
                        editor.scheduleDraft()
                    }
                }
            Text(encrypt ? "下次自动保存时加密。未重新保存的草稿保持原有格式。" : "新草稿不加密，可能包含文字和签名。已有加密草稿仍受保护。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("草稿保留时间", selection: $days) {
                Text("30 天").tag(30)
                Text("永久保留").tag(0)
            }.fixedSize().buttonHint("草稿保留时间")
            Divider()
            HStack {
                Text("本地草稿").bold()
                Text(Int64(rows.reduce(0) { $0 + $1.size }).formatted(.byteCount(style: .file)))
                Spacer()
                Button("清除全部") { delete(rows) }.disabled(rows.isEmpty).buttonHint("删除所有本地草稿")
            }
            List(rows) { row in
                HStack {
                    VStack(alignment: .leading) {
                        Text(row.source?.lastPathComponent ?? L10n.text(row.locked ? "加密草稿" : "无法读取草稿"))
                            .lineLimit(1).truncationMode(.middle).help(row.source?.path ?? "")
                        Text(row.date.formatted()).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(Int64(row.size).formatted(.byteCount(style: .file))).foregroundStyle(.secondary)
                    if row.locked {
                        Button("解锁") {
                            do {
                                DraftStore.allowRetry()
                                _ = try DraftStore.read(row.id)
                                failure = ""
                                reload()
                            } catch { failure = error.localizedDescription }
                        }.buttonHint("使用本机钥匙串解锁草稿")
                    } else if let source = row.source {
                        Button("打开") {
                            NSApp.keyWindow?.orderOut(nil)
                            session.open([source])
                            let editor = session.activeEditor
                            if editor.isReading, editor.source.map(DraftStore.file) == row.id,
                               !editor.hasUnsavedChanges {
                                editor.trackingDraft = false
                                editor.toggleReading()
                            }
                            NSApp.windows.first { $0.isVisible && $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
                        }.buttonHint("打开草稿对应的原件")
                    }
                    Button("删除") { delete([row]) }.buttonHint("删除此草稿")
                }.buttonStyle(.bordered)
            }.frame(height: 200)
            if !failure.isEmpty { Text(failure).foregroundStyle(.orange) }
        }
        .padding(20).frame(width: 510).environment(\.embeddedHints, true).onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for: .draftsUpdated)) { _ in reload() }
    }

    private func reload() {
        do {
            rows = try DraftStore.files().map { url in
                let info = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                let locked = !DraftStore.hasKey && ((try? DraftStore.encrypted(url)) == true)
                let source = locked ? nil : (try? DraftStore.read(url, allowKeychain: false))?.source
                return Row(id: url, source: source,
                           date: info.contentModificationDate ?? .distantPast, size: info.fileSize ?? 0, locked: locked)
            }.sorted { $0.date > $1.date }
        } catch { failure = error.localizedDescription }
    }

    private func delete(_ items: [Row]) {
        let alert = NSAlert()
        alert.messageText = L10n.text("删除所选草稿？")
        alert.informativeText = L10n.text("无法撤销。原始 PDF 不受影响。")
        alert.addButton(withTitle: L10n.text("取消"))
        alert.addButton(withTitle: L10n.text("删除"))
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        defer { reload() }
        do {
            for item in items {
                try DraftStore.remove(item.id)
                for editor in session.tabs where editor.source.map(DraftStore.file) == item.id {
                    editor.ownsDraft = false
                    editor.draftBlocked = false
                    editor.draftFailure = nil
                    editor.savedDraftAt = nil
                    editor.draftTimer?.cancel()
                    editor.trackingDraft = false
                    editor.resumeOnEdit = true
                }
            }
        } catch { failure = error.localizedDescription }
    }
}

extension Notification.Name {
    static let draftsUpdated = Notification.Name("LocalPDFDraftsUpdated")
}

struct DraftBadge: View {
    @ObservedObject var editor: Editor
    @AppStorage("disableDrafts") private var disabled = false
    @State private var expanded = false
    var body: some View {
        Group {
            if editor.draftFailure != nil, DraftStore.needsRetry, !editor.draftBlocked, !disabled {
                Button {
                    DraftStore.allowRetry()
                    editor.flushDraft()
                } label: {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                }.buttonStyle(.plain).buttonHint("重试加密保存草稿")
            } else if let message = editor.draftFailure, !disabled {
                Button { editor.notice = message } label: {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                }.buttonStyle(.plain).buttonHint("草稿保存失败")
            } else if editor.savingDraft {
                ProgressView().controlSize(.small)
            } else if let date = editor.savedDraftAt, !disabled {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle")
                    if expanded && editor.documentScrollView?.window?.frame.width ?? 0 > 900 {
                        Text("草稿已保存").font(.caption)
                    }
                }.foregroundStyle(.secondary).buttonHint(L10n.text("草稿已保存") + " " + date.formatted())
                .task(id: date) {
                    expanded = true
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    if !Task.isCancelled { expanded = false }
                }
            }
        }
    }
}
