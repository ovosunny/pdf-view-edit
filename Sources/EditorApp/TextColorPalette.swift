import AppKit
import SwiftUI

struct TextColorPalette: View {
    // Allow for the headings, automatic color row, margins and popover arrow.
    static func layout(above: CGFloat, below: CGFloat) -> (edge: Edge, cell: CGFloat) {
        for (edge, space) in [(Edge.bottom, below), (.top, above)] {
            if space >= 264 { return (edge, space >= 278 ? 24 : 22) }
        }
        return (.leading, 22)
    }

    static func darkCheckmark(on color: NSColor) -> Bool {
        func linear(_ channel: CGFloat) -> CGFloat {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent)
            + 0.0722 * linear(color.blueComponent)
        return luminance > 0.179
    }

    // The first row holds the theme colors, followed by their five shades.
    static let theme = [
        "FFFFFF", "000000", "E7E6E6", "44546A", "4472C4", "FF8000", "FFB800", "70AD47", "00B0A0", "FF4060",
        "F2F2F2", "7F7F7F", "D0CECE", "D6DCE4", "DAE3F3", "FCE4D6", "FFF2CC", "E2F0D9", "D0F4F0", "FFDBE1",
        "D9D9D9", "595959", "AEAAAA", "ADB9CA", "B4C7E7", "F8CBAD", "FFE699", "C6E0B4", "9AE8E2", "FFB4C0",
        "BFBFBF", "404040", "767171", "8497B0", "8EA9DB", "F4B183", "FFD966", "A9D18E", "52DCD1", "FF8CA0",
        "A6A6A6", "262626", "3B3838", "333F50", "2F5597", "C55A11", "BF9000", "548235", "008F83", "D40032",
        "808080", "0D0D0D", "171717", "222A35", "203864", "833C0C", "806000", "385723", "00645C", "910023"
    ]
    static let standard = [
        "C00000", "FF0000", "FFC000", "FFFF00", "92D050", "00B050", "00B0F0", "0070C0", "002060", "7030A0"
    ]

    let cell: CGFloat
    let selection: String?
    let select: (String?) -> Void
    @State private var hovered: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                select(nil)
            } label: {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 3).fill(.black).frame(width: 15, height: 15)
                        .overlay { RoundedRectangle(cornerRadius: 3).stroke(.secondary.opacity(0.5)) }
                    Text("自动")
                    Spacer()
                    if selection == nil { Image(systemName: "checkmark") }
                }
                .padding(4)
                .background(.primary.opacity(hovered == "auto" ? 0.13 : 0.06), in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .buttonHint("使用自动颜色")
            .accessibilityAddTraits(selection == nil ? .isSelected : [])
            .onHover { hovered = $0 ? "auto" : nil }
            Text("主题颜色").foregroundStyle(.secondary)
            swatches(Self.theme, group: "theme")
            Text("标准色").foregroundStyle(.secondary)
            swatches(Self.standard, group: "standard")
        }
        .font(.system(size: 11))
        .padding(8).environment(\.embeddedHints, true)
        .fixedSize()
    }

    private func swatches(_ codes: [String], group: String) -> some View {
        Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            ForEach(0..<(codes.count / 10), id: \.self) { row in
                GridRow {
                    ForEach(0..<10, id: \.self) { column in
                        let index = row * 10 + column
                        let key = group + String(index)
                        let code = codes[index]
                        let ink = InspectorOptions.TextOptions.parseColor(code) ?? .black
                        let selected = selection == code
                        Button {
                            select(code)
                        } label: {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color(nsColor: ink))
                                .frame(width: cell - 4, height: cell - 4)
                                .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(.primary.opacity(0.22)) }
                                .overlay {
                                    if selected {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 12, weight: .bold))
                                            .foregroundStyle(Self.darkCheckmark(on: ink) ? Color.black : Color.white)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .frame(width: cell, height: cell)
                                .overlay {
                                    if hovered == key {
                                        RoundedRectangle(cornerRadius: 5).strokeBorder(.primary, lineWidth: 1.5)
                                    }
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .onHover { hovered = $0 ? key : nil }
                        .buttonHint("#" + code)
                        .accessibilityLabel("#" + code)
                    }
                }
            }
        }
    }
}
