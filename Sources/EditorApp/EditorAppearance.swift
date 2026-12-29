import AppKit
import SwiftUI

enum EditorAppearance {
    static let chrome = surface(light: (246, 248, 251), dark: (40, 44, 52))
    static let sidebar = surface(light: (252, 253, 254), dark: (35, 39, 47))
    static let canvas = surface(light: (232, 237, 243), dark: (26, 29, 35))
    static let rule = surface(light: (216, 223, 232), dark: (60, 67, 80))

    static var horizontalRule: some View {
        Rectangle().fill(Color(nsColor: rule)).frame(height: 1)
    }

    private static func surface(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> NSColor {
        NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: rgb.0 / 255, green: rgb.1 / 255, blue: rgb.2 / 255, alpha: 1)
        }
    }
}
