import SwiftUI
import EditorCore

struct GraphicOptions {
    var kind = GraphicKind.arrow
    var nextNumber = 1
    private var styles: [GraphicKind: Graphic] = [:]
    private var inputs: [GraphicKind: InspectorOptions.TextOptions] = [:]

    var current: Graphic {
        get {
            var value = styles[kind] ?? Graphic(kind)
            if kind == .number { value.number = nextNumber }
            return value
        }
        set {
            kind = newValue.kind
            styles[kind] = newValue
            if kind == .number { nextNumber = max(1, min(9999, newValue.number)) }
        }
    }

    mutating func rememberLight(_ light: Graphic) {
        var style = styles[.spotlight] ?? Graphic(.spotlight)
        style.color = light.color
        style.opacity = light.opacity
        styles[.spotlight] = style
        inputs[.spotlight] = nil
    }

    var ink: InspectorOptions.TextOptions {
        get {
            if let stored = inputs[kind] { return stored }
            let color = current.color.usingColorSpace(.sRGB) ?? .black
            return .init(colorHex: InspectorOptions.TextOptions.hex(fromSRGB: color))
        }
        set {
            inputs[kind] = newValue
            if let color = newValue.color { current.color = color }
        }
    }
}

extension Sheet {
    mutating func syncSpotlight(_ style: Graphic) {
        guard style.kind == .spotlight else { return }
        for i in marks.indices {
            guard var light = marks[i].graphic, light.kind == .spotlight else { continue }
            light.color = style.color
            light.opacity = style.opacity
            marks[i].replaceGraphic(light)
        }
    }
}

extension Binding where Value == CGFloat {
    var asDouble: Binding<Double> {
        Binding<Double>(get: { Double(wrappedValue) }, set: { wrappedValue = CGFloat($0) })
    }
}

extension GraphicKind {
    var symbol: String {
        switch self {
        case .arrow: return "arrow.up.right"
        case .line: return "line.diagonal"
        case .rectangle: return "rectangle"
        case .ellipse: return "oval"
        case .number: return "1.circle"
        case .highlight: return "rectangle.bottomhalf.filled"
        case .marker: return "highlighter"
        case .spotlight: return "scope"
        }
    }
}

struct GraphicGrid: View {
    let selected: GraphicKind
    let choose: (GraphicKind) -> Void

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 4), count: 4), spacing: 5) {
            ForEach(GraphicKind.allCases, id: \.self) { kind in
                let active = selected == kind
                Button { choose(kind) } label: {
                    VStack(spacing: 5) {
                        Image(systemName: kind.symbol).font(.system(size: 17, weight: .medium)).frame(height: 21)
                        Text(L10n.text(kind.rawValue)).font(.system(size: 11))
                            .lineLimit(1).minimumScaleFactor(0.72)
                    }
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .foregroundStyle(active ? Color.accentColor : Color.primary)
                    .background(active ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.045),
                                in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
                .buttonHint(L10n.text(kind.rawValue) + "  " + kind.shortcut)
            }
        }
    }
}
