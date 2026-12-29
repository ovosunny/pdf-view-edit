import PDFKit

// Preorder, with stable identities independent of the document's displayed page numbers.
// Only local navigation data crosses the export boundary. Never copy actions or file links.
public struct Bookmark: Identifiable, Equatable, Codable {
    public let id: UUID
    public var title: String
    public var depth: Int
    public var pageID: Int?
    public var sourcePoint: CGPoint?
    public var zoom: CGFloat = 0

    public init(_ title: String, pageID: Int?, depth: Int = 0, id: UUID = UUID()) {
        self.title = title
        self.pageID = pageID
        self.depth = depth
        self.id = id
    }

    public static func read(_ document: PDFDocument) -> [Bookmark] {
        guard let root = document.outlineRoot else { return [] }
        var result = [Bookmark]()
        var stack = [(root, -1)]
        var visited = Set<PDFOutline>()
        while let (item, level) = stack.popLast() {
            guard visited.insert(item).inserted else { continue }
            if level >= 0 {
                var entry = Bookmark(item.label ?? "", pageID: nil, depth: level)
                if let dest = item.destination ?? (item.action as? PDFActionGoTo)?.destination,
                   let page = dest.page, page.document === document {
                    let index = document.index(for: page)
                    if (0..<document.pageCount).contains(index) {
                        entry.pageID = index + 1
                        let p = dest.point
                        if p.x.isFinite, p.y.isFinite, abs(p.x) < 1e8, abs(p.y) < 1e8 {
                            entry.sourcePoint = p
                        }
                        if dest.zoom.isFinite && dest.zoom > 0 && dest.zoom < 1000 { entry.zoom = dest.zoom }
                    }
                }
                result.append(entry)
            }
            for i in (0..<item.numberOfChildren).reversed() {
                if let child = item.child(at: i) { stack.append((child, level + 1)) }
            }
        }
        return result
    }

    // Write into a second staging file. Only publish after reopening and checking every entry.
    static func write(_ entries: [Bookmark], pages: [Sheet], input: URL, output: URL) throws {
        // PDFKit may copy an untouched backing file verbatim for outline-only edits.
        // Build a fresh container from the rendered pages, never from the source PDF.
        guard let rendered = PDFDocument(url: input) else { throw PDFError.exportFailed }
        let pdf = try assemble(entries, pages: pages, rendered: rendered)
        guard pdf.write(to: output), let reopened = PDFDocument(url: output),
              reopened.pageCount == pages.count else { throw PDFError.exportFailed }
        try verify(entries, pages: pages, reopened: reopened)
    }

    private static func pagePositions(_ pages: [Sheet]) -> [Int: Int] {
        Dictionary(uniqueKeysWithValues: pages.enumerated().map { ($1.id, $0) })
    }

    static func assemble(_ entries: [Bookmark], pages: [Sheet], rendered: PDFDocument) throws -> PDFDocument {
        let pdf = PDFDocument()
        for i in pages.indices {
            guard let page = rendered.page(at: i) else { throw PDFError.exportFailed }
            pdf.insert(page, at: i)
        }
        let root = PDFOutline()
        let positions = pagePositions(pages)
        var parents = [root]
        for entry in entries {
            guard parents.indices.contains(entry.depth) else { throw PDFError.invalidOutline }
            parents.removeLast(parents.count - entry.depth - 1)
            let parent = parents[entry.depth]
            let node = PDFOutline()
            node.label = entry.title
            parent.insertChild(node, at: parent.numberOfChildren)
            if let id = entry.pageID {
                guard let i = positions[id], let page = pdf.page(at: i) else { throw PDFError.invalidOutline }
                let dest = PDFDestination(page: page, at: pages[i].bookmarkPoint(entry.sourcePoint))
                if entry.zoom > 0 { dest.zoom = entry.zoom }
                node.destination = dest
            }
            parents.append(node)
        }
        if !entries.isEmpty { pdf.outlineRoot = root }
        return pdf
    }

    static func verify(_ entries: [Bookmark], pages: [Sheet], reopened: PDFDocument) throws {
        let positions = pagePositions(pages)
        let actual = read(reopened)
        guard actual.count == entries.count else { throw PDFError.invalidOutline }
        for (a,b) in zip(entries,actual) {
            guard a.depth == b.depth, a.title == b.title,
                  a.pageID.flatMap({ positions[$0] }).map({ $0 + 1 }) == b.pageID
            else { throw PDFError.invalidOutline }
        }
    }
}
