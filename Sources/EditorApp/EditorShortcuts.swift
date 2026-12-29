import AppKit
import EditorCore

extension EditorSession {
    func handleTabKey(_ event: NSEvent) -> Bool {
        guard !tabs.isEmpty, !activeEditor.exporting,
              let index = tabs.firstIndex(where: { $0.id == activeID }),
              (event.window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        let mods = event.modifierFlags.intersection([.command,.option,.control,.shift])
        if mods == .command {
            let key = event.charactersIgnoringModifiers ?? ""
            if key == "w" {
                if !event.isARepeat { closeActive() }
                return true
            }
            if let n = Int(key), (1...9).contains(n), tabs.indices.contains(n-1) {
                if n-1 != index { select(tabs[n-1]) }
                return true
            }
        }
        if event.keyCode == 48, mods == .control || mods == [.control,.shift] {
            if tabs.count > 1 { select(tabs[(index + tabs.count + (mods.contains(.shift) ? -1 : 1)) % tabs.count]) }
            return true
        }
        return false
    }
}

extension GraphicKind {
    var shortcut: String {
        switch self {
        case .arrow: return "A"
        case .line: return "L"
        case .rectangle: return "B"
        case .ellipse: return "O"
        case .number: return "N"
        case .highlight: return "H"
        case .spotlight: return "F"
        case .marker: return "P"
        }
    }
}

extension Editor {
    func togglePages() {
        guard !exporting, validateEdit() else { return }
        if batchVisible { setToolbarTool(nil) }
        showsPreviewSidebar.toggle()
    }

    func runInspector(_ tool: InspectorTool) {
        if tool == .signature, selectedSignature, let image = signatureImage {
            activate(.signature(image))
        } else { toggleToolbarTool(.inspect(tool)) }
    }

    func nextMatch(_ direction: Int) {
        if !showsSearch { requestSearch() }
        guard showsSearch, !searching else { return }
        if (searchCount ?? 0) > 0 { moveSearch(direction) }
        else if !searchQuery.isEmpty { find(searchQuery) }
    }

    func toolKey(_ key: String) -> Bool {
        guard !isReading, !batchVisible, !infoVisible else { return false }
        switch key {
        case "v": toggleToolbarTool(.select)
        case "t": runInspector(.text)
        case "s": runInspector(.signature)
        case "w": runInspector(.watermark)
        case "r": runInspector(.redaction)
        case "m": runInspector(.graphic)
        default:
            guard let kind = GraphicKind.allCases.first(where: { $0.shortcut == key.uppercased() }) else { return false }
            if inspector != .graphic { runInspector(.graphic) }
            if inspector == .graphic { beginGraphic(kind) }
        }
        return true
    }

    func formatKey(_ event: NSEvent, _ mods: NSEvent.ModifierFlags) -> Bool {
        guard inspector == .text, mods == .command || mods == [.command,.shift] else { return false }
        var options = markEdit?.options.textOptions ?? inspectorOptions.textOptions
        let key = event.charactersIgnoringModifiers ?? ""
        let sizes: [Double] = [8,9,10,11,12,14,16,18,20,22,24,26,28,36,48,64]
        switch (mods.contains(.shift), key) {
        case (false,"b"):
            let faces = options.faces
            let bold = faces.first { $0.id == "bold" || $0.label.lowercased() == "bold" }
                ?? faces.first { $0.label.lowercased().contains("bold") }
            guard let bold else { NSSound.beep(); return true }
            options.fontFace = options.fontFace == bold.id
                ? (faces.first { $0.label == "Regular" } ?? faces.first)?.id ?? "" : bold.id
        case (false,"]"): options.fontSize = min(64, options.fontSize + 1)
        case (false,"["): options.fontSize = max(8, options.fontSize - 1)
        case (true,">"), (true,"."): options.fontSize = sizes.first { $0 > options.fontSize } ?? 64
        case (true,"<"), (true,","): options.fontSize = sizes.last { $0 < options.fontSize } ?? 8
        default: return false
        }
        updateTextOptions(options, target: markEdit?.id)
        inlineText?.reposition()
        return true
    }
}
