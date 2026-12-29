import AppKit

// Only editable overlays and source page references. Never serialize PDF pages or passwords.
public struct DraftPage: Codable {
    let id, rotation: Int
    private let marks: [Overlay]

    public init(_ sheet: Sheet) throws {
        id = sheet.id
        rotation = sheet.turns
        marks = try sheet.marks.map(Overlay.init)
    }

    public func restore(from originals: [Int: Sheet]) throws -> Sheet {
        guard var sheet = originals[id], (0...3).contains(rotation) else { throw PDFError.invalidPage }
        for _ in 0..<rotation { sheet.rotateCounterclockwise() }
        sheet.marks = try marks.map { try $0.restore() }
        return sheet
    }
}

private enum Payload: Codable {
    case text(String, Data, Data)
    case signature(Data)
    case watermark(Watermark)
    case mask(RedactionStyle)
    case graphic(GraphicKind, Data, CGFloat, CGFloat, Int, CGFloat, Bool, Bool, Bool, Bool, [[CGPoint]])
}

private struct Overlay: Codable {
    let rect: CGRect
    let rotation: Int
    let group: UUID?
    let name: String?
    let payload: Payload

    init(_ mark: Mark) throws {
        rect = mark.rect
        rotation = mark.turns
        group = mark.watermarkGroup
        name = mark.signatureName
        func archive(_ value: Any) throws -> Data {
            try NSKeyedArchiver.archivedData(withRootObject: value, requiringSecureCoding: true)
        }
        switch mark.content {
        case .text(let text, let style):
            payload = .text(text, try archive(style.font), try archive(style.color))
        case .signature(let image):
            guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { throw PDFError.exportFailed }
            payload = .signature(data)
        case .watermark(let w): payload = .watermark(w)
        case .redaction(let r): payload = .mask(r)
        case .graphic(let g):
            var path = [[CGPoint]]()
            mark.markerPath?.applyWithBlock { ptr in
                let e = ptr.pointee
                let count = [1,1,2,3,0][Int(e.type.rawValue)]
                path.append([CGPoint(x: Int(e.type.rawValue), y: 0)] + (0..<count).map { e.points[$0] })
            }
            payload = .graphic(g.kind, try archive(g.color), g.weight, g.diameter, g.number,
                               g.opacity, g.filled, g.oval, g.reverseX, g.reverseY, path)
        }
    }

    func restore() throws -> Mark {
        func color(_ data: Data) throws -> NSColor {
            guard let c = try NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data)
            else { throw PDFError.invalidPage }
            return c
        }
        let content: Mark.Content
        var stroke: CGPath?
        switch payload {
        case .text(let text, let data, let ink):
            guard let font = try NSKeyedUnarchiver.unarchivedObject(ofClass: NSFont.self, from: data)
            else { throw PDFError.invalidPage }
            content = .text(text, TextStyle(font: font, color: try color(ink)))
        case .signature(let data):
            guard let image = NSBitmapImageRep(data: data)?.cgImage else { throw PDFError.invalidPage }
            content = .signature(image)
        case .watermark(let w): content = .watermark(w)
        case .mask(let r): content = .redaction(r)
        case let .graphic(kind, ink, weight, diameter, number, opacity, filled, oval, x, y, path):
            var g = Graphic(kind)
            g.color = try color(ink)
            g.weight = weight
            g.diameter = diameter
            g.number = number
            g.opacity = opacity
            g.filled = filled
            g.oval = oval
            g.reverseX = x
            g.reverseY = y
            content = .graphic(g)
            if !path.isEmpty {
                let p = CGMutablePath()
                for points in path {
                    switch (points.first?.x, points.count) {
                    case (0,2): p.move(to: points[1])
                    case (1,2): p.addLine(to: points[1])
                    case (2,3): p.addQuadCurve(to: points[2], control: points[1])
                    case (3,4): p.addCurve(to: points[3], control1: points[1], control2: points[2])
                    case (4,1): p.closeSubpath()
                    default: throw PDFError.invalidPage
                    }
                }
                stroke = p
            }
        }
        var mark = Mark(rect: rect, content: content, signatureName: name, watermarkGroup: group)
        mark.turns = rotation
        mark.markerPath = stroke
        return mark
    }
}
