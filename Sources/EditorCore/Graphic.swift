import AppKit
import CoreText

public enum GraphicKind: String, CaseIterable, Codable {
    case arrow = "箭头", line = "直线", rectangle = "矩形", ellipse = "椭圆"
    case number = "序号", highlight = "高亮", spotlight = "聚光灯", marker = "荧光笔"

    var highlights: Bool { self == .highlight || self == .marker }
    public var linear: Bool { self == .arrow || self == .line }
}

public struct Graphic: Equatable {
    public let kind: GraphicKind
    public var color: NSColor
    public var weight: CGFloat = 3
    public var diameter: CGFloat = 32
    public var number = 1
    public var opacity: CGFloat
    public var filled = false
    public var oval = false
    var reverseX = false
    var reverseY = false

    public init(_ kind: GraphicKind) {
        self.kind = kind
        opacity = kind.highlights ? 30 : 55
        if kind == .marker { weight = 16 }
        switch kind {
        case .highlight, .marker: color = NSColor(srgbRed: 1, green: 0.88, blue: 0, alpha: 1)
        case .spotlight: color = .black
        default: color = NSColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1)
        }
    }
}

extension Mark {
    public var graphic: Graphic? {
        if case let .graphic(g) = content { return g }
        return nil
    }

    // Store the stroke in mark-local coordinates so movement and page rotation
    // share the same transform as other annotations.
    public static func marker(_ style: Graphic, path: CGPath) -> Mark? {
        let box = path.boundingBoxOfPath
        guard style.kind == .marker, !box.isNull, max(box.width, box.height) >= 0.5 else { return nil }
        var offset = CGAffineTransform(translationX: -box.minX, y: -box.minY)
        guard let local = path.copy(using: &offset) else { return nil }
        var mark = Mark(rect: box, content: .graphic(style))
        mark.markerPath = local
        return mark
    }

    public var handles: [CGPoint] {
        guard let g = graphic, g.kind != .number, g.kind != .marker else { return [] }
        if g.kind.linear {
            let box = localBounds
            let a = CGPoint(x: g.reverseX ? box.width : 0, y: g.reverseY ? box.height : 0)
            let b = CGPoint(x: box.width - a.x, y: box.height - a.y)
            return [a.applying(localToPage), b.applying(localToPage)]
        }
        return [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
    }

    // Both drag preview and final placement use page coordinates, including after rotation.
    public mutating func reshape(from a: CGPoint, to end: CGPoint, constrained: Bool, in page: CGRect) -> Bool {
        guard var g = graphic else { return false }
        var dx = end.x - a.x, dy = end.y - a.y
        if g.kind == .number {
            let d = min(g.diameter, page.width, page.height)
            rect = CGRect(x: max(0, min(a.x - d/2, page.width - d)),
                          y: max(0, min(a.y - d/2, page.height - d)), width: d, height: d)
            return true
        }
        if constrained {
            let limitX = dx < 0 ? a.x : page.width - a.x
            let limitY = dy < 0 ? a.y : page.height - a.y
            if g.kind.linear {
                let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
                let x = cos(angle), y = sin(angle)
                let length = min(hypot(dx, dy), abs(x) < 0.001 ? .infinity : limitX/abs(x),
                                 abs(y) < 0.001 ? .infinity : limitY/abs(y))
                dx = length*x
                dy = length*y
            } else {
                let side = min(max(abs(dx), abs(dy)), limitX, limitY)
                dx = dx < 0 ? -side : side
                dy = dy < 0 ? -side : side
            }
        }
        guard g.kind.linear ? hypot(dx, dy) >= 3 : min(abs(dx), abs(dy)) >= 3 else { return false }
        rect = CGRect(x: a.x, y: a.y, width: dx, height: dy).standardized
        g.reverseX = dx < 0
        g.reverseY = dy < 0
        replaceGraphic(g, resetRotation: true)
        return true
    }

    func graphicPath(_ g: Graphic) -> CGPath {
        if g.kind == .marker {
            var transform = localToPage
            return markerPath?.copy(using: &transform) ?? CGMutablePath()
        }
        if g.kind.linear {
            let points = handles
            let path = CGMutablePath()
            path.move(to: points[0])
            path.addLine(to: points[1])
            if g.kind == .arrow {
                let tip = points[1]
                let dx = points[0].x - tip.x, dy = points[0].y - tip.y
                let angle = atan2(dy, dx)
                let length = min(hypot(dx, dy)*0.48, 6 + g.weight*3)
                for offset: CGFloat in [-0.48, 0.48] {
                    path.move(to: tip)
                    path.addLine(to: CGPoint(x: tip.x + cos(angle + offset)*length,
                                             y: tip.y + sin(angle + offset)*length))
                }
            }
            return path
        }
        if g.kind == .ellipse || g.kind == .number || (g.kind == .spotlight && g.oval) {
            return CGPath(ellipseIn: rect, transform: nil)
        }
        return CGPath(rect: rect, transform: nil)
    }

    func drawGraphic(_ g: Graphic, in c: CGContext) {
        c.saveGState()
        defer { c.restoreGState() }
        c.setFillColor(g.color.cgColor)
        c.setStrokeColor(g.color.cgColor)
        c.setLineWidth(g.weight)
        c.setLineCap(.round)
        c.setLineJoin(.round)
        switch g.kind {
        case .spotlight: break
        case .highlight, .marker:
            c.setBlendMode(.multiply)
            c.setAlpha(g.opacity/100)
            if g.kind == .marker {
                // Stroke once to avoid dark seams at sample joins.
                c.addPath(graphicPath(g))
                c.strokePath()
            } else {
                c.fill(rect)
            }
        case .number:
            c.fillEllipse(in: rect)
            c.concatenate(localToPage)
            let rgb = g.color.usingColorSpace(.sRGB) ?? .black
            let luma = rgb.redComponent * 0.299 + rgb.greenComponent * 0.587 + rgb.blueComponent * 0.114
            let ink: NSColor = luma > 0.58 ? .black : .white
            let text = String(g.number)
            let size = localBounds.width * min(0.58, 1.14 / CGFloat(text.count))
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .bold), .foregroundColor: ink
            ]))
            let box = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            c.textMatrix = .identity
            c.textPosition = CGPoint(x: localBounds.midX - box.midX, y: localBounds.midY - box.midY)
            CTLineDraw(line, c)
        default:
            let path = graphicPath(g)
            if g.filled && !g.kind.linear {
                c.setFillColor(g.color.withAlphaComponent(0.22).cgColor)
                c.addPath(path)
                c.fillPath()
            }
            c.addPath(path)
            c.strokePath()
        }
    }
}

extension PDFDrawing {
    static func drawSpotlights(_ sheet: Sheet, in c: CGContext) {
        let lights = sheet.marks.filter { $0.graphic?.kind == .spotlight }
        guard let style = lights.last?.graphic else { return }
        c.saveGState()
        defer { c.restoreGState() }
        // Intersect the outsides of the holes so even overlapping lights stay clear.
        for mark in lights {
            guard let g = mark.graphic else { continue }
            c.addRect(sheet.bounds)
            c.addPath(mark.graphicPath(g))
            c.clip(using: .evenOdd)
        }
        c.setFillColor(style.color.withAlphaComponent(style.opacity / 100).cgColor)
        c.fill(sheet.bounds)
    }
}
