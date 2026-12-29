import PDFKit
import Vision

// PDFKit flattens indentation and sometimes interleaves both columns in one line.
enum ContentsLines {
    static func hasHeading(_ text: String) -> Bool {
        text.split(whereSeparator: { $0.isNewline }).prefix(4).contains {
            ["目录","目錄","contents","tableofcontents"].contains($0.lowercased().filter { !$0.isWhitespace })
        }
    }

    private struct Run {
        var text: String
        var box: CGRect
    }

    private static func scan(_ page: PDFPage, previous: inout [CGFloat]) throws -> [String] {
        let size = page.bounds(for: .cropBox).size
        let width: CGFloat = 600
        let height = width * size.height / max(1,size.width)
        func recognize(_ limit: CGFloat, maxScale: CGFloat) throws -> [Run] {
            let scale = min(maxScale, limit / max(size.width,size.height,1))
            let thumb = page.thumbnail(of: CGSize(width:size.width*scale,height:size.height*scale), for:.cropBox)
            guard let image = thumb.cgImage(forProposedRect:nil,context:nil,hints:nil) else { return [] }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans","en-US"]
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage:image).perform([request])
            let runs = (request.results ?? []).compactMap { observation -> Run? in
                guard let candidate = observation.topCandidates(1).first else { return nil }
                let box = observation.boundingBox.applying(CGAffineTransform(scaleX:width,y:height))
                return Run(text:candidate.string.trimmingCharacters(in:.whitespaces),box:box)
            }
            return runs
        }
        var runs = try recognize(3000, maxScale: 4)
        // Small titles can disappear when an image is upscaled. Recover only
        // missing text on the same baseline, keeping the first pass intact.
        let orphaned = runs.filter { number in
            Int(number.text) != nil && number.box.midY > height * 0.1 &&
            !runs.contains { title in
                title.box.midX < number.box.midX && title.text.contains(where: { $0.isLetter }) &&
                abs(title.box.midY - number.box.midY) < max(4,number.box.height*0.6)
            }
        }
        let numberColumns = runs.filter { Int($0.text) != nil }
        let missingNumbers = runs.filter { title in
            guard title.text.contains(where: { $0.isLetter }), !hasHeading(title.text),
                  title.text.last?.isNumber != true else { return false }
            return numberColumns.contains { column in
                column.box.midX > title.box.maxX &&
                !runs.contains { other in
                    other.box.midX > title.box.maxX && other.box.midX <= column.box.midX + 12 &&
                    abs(other.box.midY-title.box.midY) < max(4,title.box.height*0.55)
                }
            }
        }
        if !orphaned.isEmpty || !missingNumbers.isEmpty {
            for limit: CGFloat in [1600, 1200] {
                guard let retry = try? recognize(limit, maxScale: 3) else { continue }
                for candidate in retry {
                    let isNumber = Int(candidate.text) != nil
                    let anchors = isNumber ? missingNumbers : orphaned
                    guard isNumber || candidate.text.contains(where: { $0.isLetter }),
                          !runs.contains(where: { $0.box.intersects(candidate.box) }),
                          anchors.contains(where: { anchor in
                              let aligned = abs(anchor.box.midY-candidate.box.midY) < max(4,anchor.box.height*0.55)
                              return aligned && (isNumber ? anchor.box.maxX < candidate.box.midX : anchor.box.midX > candidate.box.maxX)
                          }) else { continue }
                    if isNumber && !numberColumns.contains(where: { abs($0.box.midX-candidate.box.midX)<12 }) { continue }
                    runs.append(candidate)
                }
            }
        }
        return assemble(runs, bounds:CGRect(x:0,y:0,width:width,height:height), previous:&previous)
    }

    static func read(_ data: Data, password: String, pages: [Int]) throws -> String {
        guard let pdf = PDFDocument(data:data), !pdf.isLocked || pdf.unlock(withPassword:password) else { return "" }
        var lines = [String]()
        var previous = [CGFloat]()
        for id in pages {
            guard let page = pdf.page(at:id-1) else { return "" }
            let rows = try autoreleasepool { try extract(page, previous:&previous) }
            guard !rows.isEmpty else { return "" }
            lines += rows
        }
        return lines.joined(separator:"\n")
    }

    private static func extract(_ page: PDFPage, previous: inout [CGFloat]) throws -> [String] {
        let text = page.string ?? ""
        guard text.contains(where: { $0.isLetter }) else { return try scan(page, previous:&previous) }
        let fallback = text.split(whereSeparator: { $0.isNewline }).map(String.init)
        let bounds = page.bounds(for: .cropBox)
        guard page.rotation == 0, page.numberOfCharacters == text.utf16.count else { return fallback }
        var runs = [Run]()
        var offset = 0
        var spaced = false
        var newLine = true
        var lastWide = false
        for c in text {
            defer { offset += c.utf16.count }
            if c.isWhitespace {
                spaced = true
                if c.isNewline { newLine = true }
                continue
            }
            var box = page.selection(for:NSRange(location:offset,length:c.utf16.count))?.bounds(for:page) ?? .zero
            guard !box.isEmpty, box.midX.isFinite, box.midY.isFinite else { return fallback }
            // PDFKit may apportion a column gap equally to two adjacent glyphs.
            let wide = box.width > 2 * box.height
            if wide {
                if lastWide && !newLine { box.origin.x = box.maxX - box.height * 0.84 }
                box.size.width = box.height * 0.84
            }
            if !newLine, let prev = runs.last,
               abs(box.midY - prev.box.midY) < max(box.height,prev.box.height)*0.5,
               box.minX - prev.box.maxX < max(12,box.height), box.minX >= prev.box.minX - 1 {
                let i = runs.count - 1
                if spaced { runs[i].text += " " }
                runs[i].text.append(c)
                runs[i].box = prev.box.union(box)
            } else {
                runs.append(Run(text:String(c),box:box))
            }
            lastWide = wide
            spaced = false
            newLine = false
        }
        return assemble(runs,bounds:bounds,previous:&previous)
    }

    private static func assemble(_ runs: [Run], bounds: CGRect, previous: inout [CGFloat]) -> [String] {
        var lines = [[Run]]()
        for run in runs.sorted(by: { $0.box.midY > $1.box.midY }) {
            if let first = lines.last?.first, abs(first.box.midY-run.box.midY) < max(3, first.box.height*0.45) {
                lines[lines.count-1].append(run)
            } else { lines.append([run]) }
        }
        // Split only when repeated rows have a left page number and a right title.
        let ordered = lines.map { $0.sorted { $0.box.minX < $1.box.minX } }
        let paired = ordered.filter { row in
            row.contains { $0.box.midX < bounds.midX && $0.text.last?.isNumber == true }
                && row.contains { $0.box.minX > bounds.midX && $0.text.contains(where: { $0.isLetter }) }
        }.count >= 2
        var result = [String]()
        for col in 0..<(paired ? 2 : 1) {
            var levels = [CGFloat]()
            var rows = [Run]()
            for line in ordered {
                let parts = line.filter { !paired || ($0.box.midX < bounds.midX ? 0 : 1) == col }
                guard let first = parts.first else { continue }
                let title = parts.map(\.text).joined(separator:" ")
                if hasHeading(title) { continue }
                if Int(title) != nil {
                    if let last = rows.last, last.text.last?.isNumber != true,
                       first.box.minX > last.box.minX, last.box.midY-first.box.midY < 2*last.box.height {
                        rows[rows.count-1].text += " " + title
                        continue
                    }
                    if first.box.midY < bounds.minY + 0.1*bounds.height || first.box.midY > bounds.maxY - 0.1*bounds.height { continue }
                }
                rows.append(Run(text:title,box:first.box))
                if !levels.contains(where: { abs($0-first.box.minX)<5 }) { levels.append(first.box.minX) }
            }
            // Carry indentation across a page or column break when the next
            // column begins with a continuation at an established indent.
            levels.sort()
            let origin = bounds.minX + CGFloat(col) * bounds.width / 2
            let relative = levels.map { ($0 - origin) * 600 / bounds.width }
            let continuation = relative.count < 3 && relative.allSatisfy { x in
                previous.contains { abs($0 - x) < 5 }
            }
            if continuation { levels = previous.map { origin + $0 * bounds.width / 600 } }
            else if !relative.isEmpty { previous = relative }
            for row in rows {
                let depth = min(2, levels.firstIndex { abs($0-row.box.minX)<5 } ?? 0)
                result.append(String(repeating:"  ",count:depth)+row.text)
            }
        }
        return result
    }
}
