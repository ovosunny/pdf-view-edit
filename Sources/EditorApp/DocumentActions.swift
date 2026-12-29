import AppKit
import EditorCore
import PDFKit

struct SearchHit: Equatable {
    let pageID: Int
    let bounds: CGRect
    // Stable across rotations and moves. Never retain matched text.
    enum Origin: Equatable { case source(CGRect), mark(UUID) }
    let origin: Origin
}

enum DocumentSearch {
    static func sourceMatches(_ query: String, in document: PDFDocument) -> [Int: [CGRect]] {
        var original: [Int: [CGRect]] = [:]
        for selection in document.findString(query, withOptions: .caseInsensitive) {
            for page in selection.pages {
                original[document.index(for: page) + 1, default: []].append(selection.bounds(for: page))
            }
        }
        return original
    }

    static func hits(_ query: String, original: [Int: [CGRect]], sheets: [Sheet]) -> [SearchHit] {
        return sheets.flatMap { sheet -> [SearchHit] in
            let masks = sheet.marks.filter(\.isRedaction)
            var matches = (original[sheet.id] ?? []).map {
                SearchHit(pageID: sheet.id, bounds: sheet.visibleBounds(forSourceRect: $0), origin: .source($0))
            }
            for mark in sheet.marks {
                if case let .text(text, _) = mark.content, text.localizedCaseInsensitiveContains(query) {
                    matches.append(SearchHit(pageID: sheet.id, bounds: mark.rect.intersection(sheet.bounds), origin: .mark(mark.id)))
                }
            }
            return matches.filter { hit in
                !hit.bounds.isEmpty && !masks.contains { $0.rect.intersects(hit.bounds) }
            }.sorted {
                $0.bounds.midY == $1.bounds.midY ? $0.bounds.minX < $1.bounds.minX : $0.bounds.midY > $1.bounds.midY
            }
        }
    }
}

enum DocumentPrinting {
    // Prepare on the worker. The print panel and NSPrintOperation stay on the UI thread.
    static func prepare(pages: [Sheet], source: URL, progress: (Int) -> Void) throws -> URL {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("LocalPDFPrint-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let url = folder.appendingPathComponent("Print.pdf")
        do {
            try PDFExport.write(pages, source: source, destination: url, redacted: pages.hasRedactions,
                                progress: progress)
            return url
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }

    @MainActor static func withOperation(prepared url: URL, info: NSPrintInfo,
                                         run: (NSPrintOperation) -> Void) throws {
        guard let document = PDFDocument(url: url),
              let operation = document.printOperation(for: info, scalingMode: .pageScaleDownToFit, autoRotate: true) else {
            throw PDFError.exportFailed
        }
        withExtendedLifetime(document) { run(operation) }
    }
}
