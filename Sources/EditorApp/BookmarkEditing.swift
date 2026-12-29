import EditorCore
import PDFKit
import SwiftUI

struct BookmarkField {
    var item: Bookmark
    var value: String
    var isPage = false
    var insertion: Int?
}

extension Array where Element == Bookmark {
    fileprivate func bookmarkIndex(for id: UUID?) -> Int? {
        firstIndex { $0.id == id }
    }

    func subtree(_ i: Int) -> Range<Int> {
        var end = i + 1
        while end < count && self[end].depth > self[i].depth { end += 1 }
        return i..<end
    }

    func currentBookmark(page: Int?, numbers: [Int:Int]) -> UUID? {
        guard let page, let target = numbers[page] else { return nil }
        var best = 0, section = 0
        var chapterID: UUID?, sectionID: UUID?
        for row in self {
            guard let id = row.pageID, let number = numbers[id], number <= target else { continue }
            if row.depth == 1 && number >= section { section = number; sectionID = row.id }
            if row.depth == 0 && number >= best { best = number; chapterID = row.id }
        }
        return sectionID ?? chapterID
    }
}

extension Editor {
    var pageNumbers: [Int:Int] {
        Dictionary(uniqueKeysWithValues: sheets.enumerated().map { ($1.id, $0 + 1) })
    }

    var hasBrokenBookmarks: Bool {
        let ids = Set(sheets.map(\.id))
        return bookmarks.contains { row in row.pageID.map { !ids.contains($0) } ?? false }
    }

    func jump(_ item: Bookmark) {
        guard let id = item.pageID, let sheet = sheets.first(where: { $0.id == id }),
              validateEdit() else { return }
        show(id)
        bookmarkSelection = item.id
        bookmarkTarget = item.sourcePoint.map { sheet.bookmarkPoint($0) }
    }

    func commitBookmarks(_ next: [Bookmark]) {
        guard !exporting, !isReading, next != bookmarks else { return }
        checkpoint()
        bookmarks = next
    }

    func addBookmark(page: Int?, relative: UUID? = nil, child: Bool = false) {
        guard !isReading, !exporting, let page, validateEdit(), !batchVisible else { return }
        setToolbarTool(nil)
        activate(.select)
        showsPreviewSidebar = true
        previewPane = .outline
        var depth = 0
        var insertion = bookmarks.count
        if let i = bookmarks.bookmarkIndex(for: relative) {
            insertion = bookmarks.subtree(i).upperBound
            depth = bookmarks[i].depth + (child ? 1 : 0)
            if child { collapsed.remove(bookmarks[i].id) }
        } else {
            let numbers = pageNumbers
            if let currentNumber = numbers[page] {
                insertion = bookmarks.firstIndex { row in
                    row.depth == 0 && (row.pageID.flatMap { numbers[$0] } ?? 0) > currentNumber
                } ?? insertion
            }
        }
        show(page)
        let item = Bookmark("", pageID: page, depth: depth)
        bookmarkField = BookmarkField(item: item, value: "", insertion: insertion)
    }

    func editBookmark(_ item: Bookmark, page: Bool) {
        guard !isReading, !batchVisible, validateEdit() else { return }
        let number = item.pageID.flatMap { pageNumbers[$0] }
        bookmarkField = BookmarkField(item: item, value: page ? number.map(String.init) ?? "" : item.title, isPage: page)
    }

    @discardableResult
    func finishBookmark() -> Bool {
        guard let field = bookmarkField else { return true }
        var item = field.item
        let value = field.value.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty && field.insertion != nil { bookmarkField = nil; return true }
        if field.isPage {
            guard let n = Int(value), n > 0, n <= sheets.count else {
                notice = L10n.text("请输入有效的目标页码。")
                return false
            }
            item.pageID = sheets[n-1].id
            item.sourcePoint = nil
            item.zoom = 0
        } else {
            guard !value.isEmpty else { notice = L10n.text("请填写目录标题。"); return false }
            item.title = value
        }
        var next = bookmarks
        if let i = field.insertion { next.insert(item, at: min(i, next.count)) }
        else if let i = next.bookmarkIndex(for: item.id) { next[i] = item }
        bookmarkField = nil
        commitBookmarks(next)
        bookmarkSelection = item.pageID == pageID ? item.id : nil
        return true
    }

    func changeTarget(_ id: UUID) {
        guard let pageID, validateEdit(), let i = bookmarks.bookmarkIndex(for: id) else { return }
        var next = bookmarks
        next[i].pageID = pageID
        next[i].sourcePoint = nil
        next[i].zoom = 0
        commitBookmarks(next)
    }

    func removeBookmark(_ id: UUID) {
        guard !batchVisible, validateEdit(), let i = bookmarks.bookmarkIndex(for: id) else { return }
        var next = bookmarks
        for j in next.subtree(i).dropFirst() { next[j].depth -= 1 }
        next.remove(at: i)
        commitBookmarks(next)
        bookmarkSelection = nil
    }

    func indentBookmark(_ id: UUID, by delta: Int) {
        guard validateEdit(), let i = bookmarks.bookmarkIndex(for: id) else { return }
        let level = bookmarks[i].depth
        var next = bookmarks
        let group = next.subtree(i)
        if delta > 0 {
            guard next[group].allSatisfy({ $0.depth < 2 }), i > 0, let parent = next[..<i].last(where: { $0.depth <= level }),
                  parent.depth == level else { return }
            collapsed.remove(parent.id)
        } else {
            guard level > 0, let parent = next[..<i].lastIndex(where: { $0.depth < level }) else { return }
            // Outdent after the parent's remaining children, so siblings do not become children.
            let end = next.subtree(parent).upperBound
            let moved = Array(next[group])
            next.removeSubrange(group)
            next.insert(contentsOf: moved, at: end - group.count)
        }
        let ids = Set(bookmarks[group].map(\.id))
        for j in next.indices where ids.contains(next[j].id) { next[j].depth += delta }
        commitBookmarks(next)
    }

    enum Placement { case before, after, inside }
    func moveBookmark(_ id: UUID, to target: UUID, at placement: Placement) {
        guard !batchVisible, validateEdit(), let i = bookmarks.bookmarkIndex(for: id) else { return }
        var next = bookmarks
        let range = next.subtree(i)
        var group = Array(next[range])
        next.removeSubrange(range)
        guard let j = next.bookmarkIndex(for: target) else { return }
        let depth = next[j].depth + (placement == .inside ? 1 : 0)
        let delta = depth - group[0].depth
        guard delta <= 0 || group.allSatisfy({ $0.depth + delta <= 2 }) else { return }
        if placement == .inside { collapsed.remove(target) }
        for k in group.indices { group[k].depth += delta }
        next.insert(contentsOf: group, at: placement == .before ? j : next.subtree(j).upperBound)
        commitBookmarks(next)
    }
}
