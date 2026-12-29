import PDFKit
import AppKit
import CoreText
import Darwin
import ImageIO
import UniformTypeIdentifiers

public enum PDFError: LocalizedError {
    case invalidOutline
    case unreadable, locked, invalidPage, invalidImage, localFilesOnly, tooLarge, noRedactions, invalidRedaction, pendingRedactions, sourceDestination, outputExists, exportFailed, imageExportFailed

    public var errorDescription: String? {
        switch self {
        case .invalidOutline: return L10n.text("目录校验失败，请检查目录层级和目标页。")
        case .unreadable: return L10n.text("无法读取此 PDF。请检查文件是否完整。")
        case .locked: return L10n.text("密码错误或加密格式不受支持。")
        case .invalidPage: return L10n.text("页面尺寸无效，或文档没有可保存的页面。")
        case .invalidImage: return L10n.text("无法读取所选图片。")
        case .localFilesOnly: return L10n.text("请选择本机文件或文件夹。")
        case .tooLarge: return L10n.text("页面过大，无法以当前分辨率生成图片。")
        case .noRedactions: return L10n.text("请先框选需要遮盖的区域。")
        case .invalidRedaction: return L10n.text("遮盖区域无效。请删除后重新框选，再另存为安全遮盖副本。")
        case .pendingRedactions: return L10n.text("当前文档包含遮盖，请使用「另存为」生成安全遮盖副本。")
        case .sourceDestination: return L10n.text("请选择新文件名，原 PDF 不会被覆盖。")
        case .outputExists: return L10n.text("目标文件已存在，请使用另一个文件名。")
        case .exportFailed: return L10n.text("无法生成完整的 PDF。")
        case .imageExportFailed: return L10n.text("无法保存页面图片。")
        }
    }
}

public struct TextStyle {
    public let font: NSFont
    public let color: NSColor

    public init(font: NSFont, color: NSColor = .black) {
        self.font = font
        self.color = color.usingColorSpace(.sRGB) ?? .black
    }

    public init(size: CGFloat) {
        self.init(font: .systemFont(ofSize: size))
    }
}

public enum RedactionStyle: String, CaseIterable, Codable {
    case white = "标白"
    case black = "标黑"
    case mosaic = "马赛克"
    public var title: String { L10n.text(rawValue) }
}

public struct Watermark: Codable {
    public let text: String
    public let tiled: Bool
    public let size: CGFloat
    public let spacing: CGFloat
    public let opacity: CGFloat

    public init(_ text: String, tiled: Bool = false, size: CGFloat = 36,
                spacing: CGFloat = 40, opacity: CGFloat = 0.24) {
        self.text = text
        self.tiled = tiled
        self.size = min(500, max(8, size))
        self.spacing = min(400, max(8, spacing))
        self.opacity = min(1, max(0.05, opacity))
    }
}

public struct Mark: Identifiable {
    public enum Content {
        case text(String, TextStyle)
        case signature(CGImage)
        case watermark(Watermark)
        case redaction(RedactionStyle)
        case graphic(Graphic)
    }

    public let id: UUID
    public var rect: CGRect
    public private(set) var content: Content
    public private(set) var signatureName: String?
    public let watermarkGroup: UUID?
    var markerPath: CGPath?
    var turns = 0

    public init(rect: CGRect, content: Content, signatureName: String? = nil, watermarkGroup: UUID? = nil) {
        self.id = UUID()
        self.rect = rect
        self.content = content
        self.signatureName = signatureName
        if case .watermark = content { self.watermarkGroup = watermarkGroup ?? UUID() }
        else { self.watermarkGroup = nil }
    }

    public mutating func replaceGraphic(_ graphic: Graphic, resetRotation: Bool = false) {
        guard case .graphic = content else { return }
        if resetRotation { turns = 0 }
        content = .graphic(graphic)
    }

    public mutating func replaceWatermark(_ value: Watermark) {
        guard case .watermark = content else { return }
        content = .watermark(value)
    }

    public mutating func replaceRedactionStyle(_ style: RedactionStyle) {
        guard isRedaction else { return }
        content = .redaction(style)
    }

    public mutating func replaceSignature(_ image: CGImage, name: String, within bounds: CGRect) {
        guard case .signature = content else { return }
        // Preserve the signature's local width and center, including on rotated pages.
        let ratio = CGFloat(image.height) / CGFloat(image.width)
        let size = unrotatedSize(CGSize(width: localBounds.width, height: localBounds.width * ratio), turns: turns)
        let scale = min(1, bounds.width / size.width, bounds.height / size.height)
        let w = size.width * scale, h = size.height * scale
        rect = CGRect(x: max(bounds.minX, min(rect.midX - w / 2, bounds.maxX - w)),
                      y: max(bounds.minY, min(rect.midY - h / 2, bounds.maxY - h)), width: w, height: h)
        content = .signature(image)
        signatureName = name
    }

    // Keep the local top-left corner fixed, including after a page rotation.
    public mutating func replaceText(_ string: String, style: TextStyle, within bounds: CGRect) -> Bool {
        guard case .text = content else { return false }
        let size = PDFDrawing.textSize(string, style: style)
        let box = CGRect(x: 0, y: localBounds.height - size.height, width: size.width, height: size.height)
            .applying(localToPage)
        guard box.width <= bounds.width, box.height <= bounds.height else { return false }
        rect = CGRect(x: max(bounds.minX, min(box.minX, bounds.maxX - box.width)),
                      y: max(bounds.minY, min(box.minY, bounds.maxY - box.height)),
                      width: box.width, height: box.height)
        content = .text(string, style)
        return true
    }

    public var isRedaction: Bool {
        if case .redaction = content { return true }
        return false
    }

    var localBounds: CGRect {
        CGRect(origin: .zero, size: unrotatedSize(rect.size, turns: turns))
    }

    var localToPage: CGAffineTransform {
        quarterTurn(localBounds.size, turns: turns)
            .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY))
    }
}

private func unrotatedSize(_ size: CGSize, turns: Int) -> CGSize {
    turns.isMultiple(of: 2) ? size : CGSize(width: size.height, height: size.width)
}

private func quarterTurn(_ size: CGSize, turns: Int) -> CGAffineTransform {
    switch turns {
    case 1: return .init(a: 0, b: 1, c: -1, d: 0, tx: size.height, ty: 0)
    case 2: return .init(a: -1, b: 0, c: 0, d: -1, tx: size.width, ty: size.height)
    case 3: return .init(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: size.width)
    default: return .identity
    }
}

public struct Sheet: Identifiable {
    public let id: Int
    public let page: CGPDFPage
    private let sourceSize: CGSize
    var turns = 0
    public var size: CGSize { unrotatedSize(sourceSize, turns: turns) }
    public var marks: [Mark] = []

    public var bounds: CGRect { CGRect(origin: .zero, size: size) }
    fileprivate var sourceDrawingTransform: CGAffineTransform {
        let sourceBounds = CGRect(origin: .zero, size: sourceSize)
        return page.getDrawingTransform(.cropBox, rect: sourceBounds, rotate: 0, preserveAspectRatio: true)
            .concatenating(quarterTurn(sourceSize, turns: turns))
    }

    public func bookmarkPoint(_ point: CGPoint?) -> CGPoint {
        guard let point else { return CGPoint(x: 0, y: size.height) }
        let p = point.applying(sourceDrawingTransform)
        return CGPoint(x: min(size.width, max(0, p.x)), y: min(size.height, max(0, p.y)))
    }

    public func sourcePoint(for point: CGPoint) -> CGPoint {
        point.applying(sourceDrawingTransform.inverted())
    }

    public func visibleBounds(forSourceRect rect: CGRect) -> CGRect {
        rect.applying(sourceDrawingTransform).intersection(bounds)
    }

    fileprivate func rebound(to page: CGPDFPage) throws -> Sheet {
        var copy = try Sheet(id: id, page: page)
        guard copy.sourceSize == sourceSize else { throw PDFError.invalidPage }
        copy.turns = turns
        copy.marks = marks
        return copy
    }

    public mutating func rotateCounterclockwise() {
        let transform = quarterTurn(size, turns: 1)
        turns = (turns + 1) % 4
        for i in marks.indices {
            marks[i].rect = marks[i].rect.applying(transform)
            marks[i].turns = (marks[i].turns + 1) % 4
        }
    }

    public init(id: Int, page: CGPDFPage) throws {
        let crop = page.getBoxRect(.cropBox).intersection(page.getBoxRect(.mediaBox))
        let rotated = abs(page.rotationAngle % 180) == 90
        let size = rotated ? CGSize(width: crop.height, height: crop.width) : crop.size
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            throw PDFError.invalidPage
        }
        self.id = id
        self.page = page
        self.sourceSize = size
    }
}

public extension Array where Element == Sheet {
    var hasRedactions: Bool { contains { $0.marks.contains(where: \.isRedaction) } }
}

public struct LocalPDF {
    public let source: URL
    public let sheets: [Sheet]
    // All decoders see the same immutable input, even if the path is later replaced.
    public let data: Data
    public let password: String
    private let document: CGPDFDocument

    public static func workerPages(_ pages: [Sheet], data: Data, password: String = "") throws -> [Sheet] {
        guard let provider = CGDataProvider(data: data as CFData),
              let decoder = CGPDFDocument(provider) else { throw PDFError.unreadable }
        guard decoder.isUnlocked || decoder.unlockWithPassword(password) else { throw PDFError.locked }
        return try pages.map { original in
            guard let page = decoder.page(at: original.id) else { throw PDFError.invalidPage }
            return try original.rebound(to: page)
        }
    }

    public init(url: URL, password: String = "") throws {
        guard url.isFileURL else { throw PDFError.localFilesOnly }
        // Reject non-PDF input before asking Core Graphics to parse it.
        let signature = Data("%PDF-".utf8)
        guard let file = try? FileHandle(forReadingFrom: url) else { throw PDFError.unreadable }
        defer { try? file.close() }
        guard let header = try? file.read(upToCount: 1024 + signature.count - 1),
              header.range(of: signature) != nil else { throw PDFError.unreadable }
        // Open once and validate with the same decoder used by previews and exports.
        guard let data = try? Data(contentsOf: url),
              let provider = CGDataProvider(data: data as CFData),
              let document = CGPDFDocument(provider) else { throw PDFError.unreadable }
        self.password = password
        guard document.isUnlocked || document.unlockWithPassword(password) else { throw PDFError.locked }
        guard document.numberOfPages > 0 else { throw PDFError.unreadable }
        self.source = url
        self.data = data
        self.document = document
        self.sheets = try (1...document.numberOfPages).map { index in
            guard let page = document.page(at: index) else { throw PDFError.invalidPage }
            return try Sheet(id: index, page: page)
        }
    }
}

public enum PDFDrawing {
    public enum Mode { case preview, regular, raster }

    // All editing coordinates are in visible page points, with the origin at bottom left.
    public static func draw(_ sheet: Sheet, into context: CGContext, mode: Mode) {
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: sheet.bounds)
        context.setFillColor(CGColor.white)
        context.fill(sheet.bounds)
        context.saveGState()
        context.concatenate(sheet.sourceDrawingTransform)
        context.drawPDFPage(sheet.page)
        context.restoreGState()

        for mark in sheet.marks {
            if let g = mark.graphic, g.kind.highlights { mark.drawGraphic(g, in: context) }
        }
        let watermarks = watermarkLayouts(in: sheet)
        for mark in sheet.marks {
            switch mark.content {
            case let .text(string, style):
                context.saveGState()
                context.concatenate(mark.localToPage)
                drawText(string, style: style, in: mark.localBounds, context: context)
                context.restoreGState()
            case let .signature(image):
                context.saveGState()
                context.concatenate(mark.localToPage)
                context.draw(image, in: mark.localBounds)
                context.restoreGState()
            case .watermark:
                if let layout = watermarks[mark.id] {
                    context.saveGState()
                    let visible = context.boundingBoxOfClipPath
                    context.setAlpha(layout.opacity)
                    context.concatenate(layout.transform)
                    context.textMatrix = .identity
                    for origin in layout.origins(in: visible) {
                        context.textPosition = origin
                        CTLineDraw(layout.line, context)
                    }
                    context.restoreGState()
                }
            case .redaction, .graphic:
                break
            }
        }

        drawSpotlights(sheet, in: context)
        for mark in sheet.marks {
            if let g = mark.graphic, !g.kind.highlights && g.kind != .spotlight {
                mark.drawGraphic(g, in: context)
            }
        }

        if mode != .regular {
            for mark in sheet.marks {
                guard case let .redaction(style) = mark.content else { continue }
                let rect = mode == .raster ? mark.rect.intersection(sheet.bounds) : mark.rect
                drawRedaction(style, in: rect, into: context, exporting: mode == .raster)
            }
        }
    }

    private static func drawRedaction(_ style: RedactionStyle, in rect: CGRect, into context: CGContext, exporting: Bool) {
        guard rect.width > 0, rect.height > 0 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        let covered: CGRect
        if exporting {
            let pixels = context.convertToDeviceSpace(rect).standardized.integral
            covered = context.convertToUserSpace(pixels).standardized
            context.setBlendMode(.copy)
            context.setShouldAntialias(false)
        } else {
            covered = rect
        }
        // Replace the covered pixels before encoding the standalone page image.
        context.setFillColor(style == .black ? CGColor.black : CGColor.white)
        context.fill(covered)
        if style == .mosaic {
            context.saveGState()
            context.clip(to: covered)
            context.setShouldAntialias(false)
            let side = max(6, max(covered.width, covered.height) / 160)
            let tones: [CGFloat] = [0.70, 0.83, 0.92, 0.76, 0.88, 0.97]
            for row in 0..<Int(ceil(covered.height / side)) {
                for column in 0..<Int(ceil(covered.width / side)) {
                    let tone = tones[(row * 7 + column * 13 + row * column * 3) % tones.count]
                    context.setFillColor(CGColor(gray: tone, alpha: 1))
                    context.fill(CGRect(x: covered.minX + CGFloat(column) * side, y: covered.minY + CGFloat(row) * side,
                                        width: side, height: side))
                }
            }
            context.restoreGState()
        }
        if !exporting {
            context.setStrokeColor(NSColor.systemRed.cgColor)
            context.setLineWidth(1.5)
            context.stroke(covered)
        }
    }

    public static func textSize(_ string: String, style: TextStyle) -> CGSize {
        let layout = textLayout(string, style: style)
        return CGSize(width: ceil(layout.width) + 8, height: ceil(layout.height) + 6)
    }

    private static func line(_ string: String, style: TextStyle) -> CTLine {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: style.font, .foregroundColor: style.color
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
    }

    private static func textLayout(_ string: String, style: TextStyle)
        -> (rows: [(line: CTLine, ascent: CGFloat, height: CGFloat)], width: CGFloat, height: CGFloat) {
        var width: CGFloat = 0
        var height: CGFloat = 0
        let rows = string.components(separatedBy: "\n").map { value in
            let row = line(value, style: style)
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let advance = CTLineGetTypographicBounds(row, &ascent, &descent, &leading)
            let ink = CTLineGetBoundsWithOptions(row, [.useGlyphPathBounds])
            width = max(width, advance, ink.isNull ? 0 : ink.maxX)
            ascent = max(ascent, style.font.ascender, ink.isNull ? 0 : ink.maxY)
            descent = max(descent, -style.font.descender, ink.isNull ? 0 : -ink.minY)
            let rowHeight = max(ascent + descent + max(0, leading) + 2, style.font.pointSize * 1.25)
            height += rowHeight
            return (row, ascent, rowHeight)
        }
        return (rows, width, height)
    }

    private static func drawText(_ string: String, style: TextStyle, in rect: CGRect, context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: rect)
        context.textMatrix = .identity
        var top = rect.maxY - 3
        for row in textLayout(string, style: style).rows {
            context.textPosition = CGPoint(x: rect.minX + 4, y: top - row.ascent)
            CTLineDraw(row.line, context)
            top -= row.height
        }
    }

    public static func mark(at point: CGPoint, in sheet: Sheet) -> Mark? {
        if let mask = sheet.marks.reversed().first(where: { $0.isRedaction && $0.rect.contains(point) }) {
            return mask
        }
        // An open frame should not intercept clicks on the marks inside it.
        var interior: Mark?
        for mark in sheet.marks.reversed() {
            guard let g = mark.graphic else { continue }
            let path = mark.graphicPath(g)
            if g.kind == .number && path.contains(point) { return mark }
            if g.kind != .highlight && path.copy(strokingWithWidth: g.weight + 8,
                lineCap: .round, lineJoin: .round, miterLimit: 2).contains(point) { return mark }
            guard g.kind != .marker, !g.kind.linear, path.contains(point) else { continue }
            if interior == nil || (interior?.graphic?.kind == .spotlight && g.kind != .spotlight) {
                interior = mark
            }
        }
        let watermarks = watermarkLayouts(in: sheet)
        return sheet.marks.reversed().first { mark in
            if mark.graphic != nil { return false }
            if let layout = watermarks[mark.id] {
                let local = point.applying(layout.transform.inverted())
                let hit = CGRect(x: point.x - 8, y: point.y - 8, width: 16, height: 16)
                return layout.origins(in: hit).contains {
                    layout.bounds.offsetBy(dx: $0.x, dy: $0.y).insetBy(dx: -4, dy: -4).contains(local)
                }
            }
            return mark.rect.contains(point)
        } ?? interior
    }

    public static func outline(for mark: Mark, in sheet: Sheet) -> CGPath {
        if let g = mark.graphic { return mark.graphicPath(g) }
        guard let layout = watermarkLayouts(in: sheet)[mark.id] else {
            return CGPath(rect: mark.rect.insetBy(dx: -1, dy: -1), transform: nil)
        }
        let outline = CGMutablePath()
        for origin in layout.origins(in: sheet.bounds) {
            outline.addRect(layout.bounds.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -3, dy: -3),
                            transform: layout.transform)
        }
        return outline
    }

    private struct WatermarkLayout {
        let line: CTLine
        let transform: CGAffineTransform
        let bounds: CGRect
        let pitch: CGSize?
        let opacity: CGFloat

        func origins(in pageArea: CGRect) -> [CGPoint] {
            guard let pitch else { return [.zero] }
            guard !pageArea.isEmpty, !pageArea.isInfinite else { return [] }
            let local = pageArea.applying(transform.inverted())
            let minX = Int(ceil((local.minX - bounds.maxX) / pitch.width))
            let maxX = Int(floor((local.maxX - bounds.minX) / pitch.width))
            let minY = Int(ceil((local.minY - bounds.maxY) / pitch.height))
            let maxY = Int(floor((local.maxY - bounds.minY) / pitch.height))
            guard minX <= maxX, minY <= maxY else { return [] }
            return (minY...maxY).flatMap { row in
                (minX...maxX).map { column in
                    CGPoint(x: CGFloat(column) * pitch.width, y: CGFloat(row) * pitch.height)
                }
            }
        }
    }

    private static func watermarkLayouts(in sheet: Sheet) -> [UUID: WatermarkLayout] {
        let watermarks = sheet.marks.compactMap { mark -> (Mark, Watermark)? in
            guard case let .watermark(watermark) = mark.content else { return nil }
            return (mark, watermark)
        }
        var layouts: [UUID: WatermarkLayout] = [:]
        for (index, (mark, watermark)) in watermarks.enumerated() {
            let space = min(52, mark.localBounds.height * 0.55 / CGFloat(max(1, watermarks.count - 1)))
            let offset = (CGFloat(index) - CGFloat(watermarks.count - 1) / 2) * space
            layouts[mark.id] = watermarkLayout(watermark, mark: mark, offset: offset)
        }
        return layouts
    }

    private static func watermarkLayout(_ watermark: Watermark, mark: Mark, offset: CGFloat) -> WatermarkLayout {
        let rect = mark.localBounds
        let color = NSColor(white: 0.24, alpha: 1)
        let original = line(watermark.text, style: TextStyle(font: .systemFont(ofSize: watermark.size), color: color))
        let ink = CTLineGetBoundsWithOptions(original, [.useGlyphPathBounds])
        let fit = min(1, rect.width * 0.86 / max(1, ink.width), rect.height * 0.6 / max(1, ink.height))
        let fitted = fit == 1 ? original : line(watermark.text, style: TextStyle(font: .systemFont(ofSize: watermark.size * fit), color: color))
        let fittedInk = CTLineGetBoundsWithOptions(fitted, [.useGlyphPathBounds])
        let bounds = fittedInk.isNull || fittedInk.isEmpty ? CGRect(x: 0, y: 0, width: 1, height: 1) : fittedInk
        let intoMark = CGAffineTransform(translationX: rect.midX, y: rect.midY + offset)
            .rotated(by: .pi / 7).translatedBy(x: -bounds.midX, y: -bounds.midY)
        let transform = intoMark.concatenating(mark.localToPage)
        let localPage = rect.applying(intoMark.inverted())
        let pitch = watermark.tiled ? CGSize(width: max(bounds.width + watermark.spacing, localPage.width / 40),
                                             height: max(bounds.height + watermark.spacing, localPage.height / 40)) : nil
        return WatermarkLayout(line: fitted, transform: transform, bounds: bounds, pitch: pitch, opacity: watermark.opacity)
    }
}

public enum PDFExport {
    public static func writeImages(_ pages: [(number: Int, sheet: Sheet)], to directory: URL, progress: (Int) -> Void = { _ in }) throws {
        guard directory.isFileURL else { throw PDFError.localFilesOnly }
        guard !pages.isEmpty else { throw PDFError.invalidPage }
        let fm = FileManager.default
        guard !fm.fileExists(atPath: directory.path) else { throw PDFError.outputExists }
        let staging = directory.deletingLastPathComponent()
            .appendingPathComponent(".local-png-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        for (index, (number, sheet)) in pages.enumerated() {
            try autoreleasepool {
                let image = try rasterized(sheet)
                let name = L10n.format("第 %03lld 页.png", number)
                let url = staging.appendingPathComponent(name)
                guard let writer = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                    throw PDFError.imageExportFailed
                }
                CGImageDestinationAddImage(writer, image, nil)
                guard CGImageDestinationFinalize(writer) else { throw PDFError.imageExportFailed }
            }
            progress(index + 1)
        }
        // Publish every image together, and never replace an existing directory.
        guard renamex_np(staging.path, directory.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw PDFError.outputExists }
            throw PDFError.imageExportFailed
        }
    }

    public static func write(_ sheets: [Sheet], source: URL, destination: URL, redacted: Bool,
                             bookmarks: [Bookmark] = [], protection: Protection? = nil,
                             progress: (Int) -> Void = { _ in }) throws {
        guard source.isFileURL, destination.isFileURL else { throw PDFError.localFilesOnly }
        let fm = FileManager.default
        let sourcePath = source.standardizedFileURL.resolvingSymlinksInPath()
        guard sourcePath != destination.standardizedFileURL.resolvingSymlinksInPath() else {
            throw PDFError.sourceDestination
        }
        guard !fm.fileExists(atPath: destination.path) else { throw PDFError.outputExists }
        guard let first = sheets.first else { throw PDFError.invalidPage }
        let hasMasks = sheets.hasRedactions
        if redacted && !hasMasks { throw PDFError.noRedactions }
        if !redacted && hasMasks { throw PDFError.pendingRedactions }

        // Same directory allows an atomic, exclusive publish using a hard link.
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".local-pdf-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let temporary = staging.appendingPathComponent("export.pdf")
        var box = first.bounds
        // Protected exports never stage a plaintext PDF on disk.
        let buffer = NSMutableData()
        let sink = protection == nil ? CGDataConsumer(url: temporary as CFURL) : CGDataConsumer(data: buffer)
        guard let sink, let context = CGContext(consumer: sink, mediaBox: &box, nil) else { throw PDFError.exportFailed }
        do {
            for (index, sheet) in sheets.enumerated() {
                try autoreleasepool {
                    let image = redacted ? try rasterized(sheet) : nil
                    var bounds = sheet.bounds
                    let boxData = Data(bytes: &bounds, count: MemoryLayout<CGRect>.size)
                    context.beginPDFPage([kCGPDFContextMediaBox: boxData] as CFDictionary)
                    if let image {
                        context.draw(image, in: bounds)
                    } else {
                        PDFDrawing.draw(sheet, into: context, mode: .regular)
                    }
                    context.endPDFPage()
                }
                progress(index + 1)
            }
        } catch {
            context.closePDF()
            throw error
        }
        context.closePDF()
        var finished = temporary
        if let protection {
            guard let rendered = PDFDocument(data: buffer as Data) else { throw PDFError.exportFailed }
            let outline = hasMasks ? [] : bookmarks
            let pdf = try Bookmark.assemble(outline, pages: sheets, rendered: rendered)
            try protection.publish(pdf, at: finished, pages: sheets, outline: outline)
        } else {
            if !hasMasks && !bookmarks.isEmpty {
                finished = staging.appendingPathComponent("indexed.pdf")
                try Bookmark.write(bookmarks, pages: sheets, input: temporary, output: finished)
            }
            guard let check = CGPDFDocument(finished as CFURL), check.numberOfPages == sheets.count,
                  (1...sheets.count).allSatisfy({ check.page(at: $0) != nil }) else {
                throw PDFError.exportFailed
            }
        }
        do {
            try fm.linkItem(at: finished, to: destination)
        } catch {
            if fm.fileExists(atPath: destination.path) { throw PDFError.outputExists }
            throw error
        }
    }

    private static func rasterized(_ sheet: Sheet) throws -> CGImage {
        // A skipped mask must never be reported as a successfully redacted export.
        for mark in sheet.marks where mark.isRedaction {
            let rect = mark.rect
            guard rect.origin.x.isFinite, rect.origin.y.isFinite,
                  rect.size.width.isFinite, rect.size.height.isFinite,
                  rect.size.width > 0, rect.size.height > 0,
                  rect.maxX.isFinite, rect.maxY.isFinite,
                  !rect.intersection(sheet.bounds).isEmpty else {
                throw PDFError.invalidRedaction
            }
        }
        let scale: CGFloat = 3
        let scaledWidth = ceil(sheet.size.width * scale)
        let scaledHeight = ceil(sheet.size.height * scale)
        guard scaledWidth * scaledHeight <= 32_000_000 else { throw PDFError.tooLarge }
        let width = Int(scaledWidth)
        let height = Int(scaledHeight)
        guard let bitmap = CGContext(data: nil, width: width, height: height,
                                     bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw PDFError.tooLarge
        }
        bitmap.scaleBy(x: CGFloat(width) / sheet.size.width, y: CGFloat(height) / sheet.size.height)
        PDFDrawing.draw(sheet, into: bitmap, mode: .raster)
        guard let image = bitmap.makeImage() else { throw PDFError.exportFailed }
        return image
    }
}
