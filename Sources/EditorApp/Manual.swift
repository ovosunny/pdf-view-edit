import SwiftUI
import WebKit

struct ManualWindow: View {
    @AppStorage("editorAppearance") private var appearance = ""

    var body: some View {
        Group {
            if let url = Bundle.main.url(forResource: "Manual", withExtension: "html") {
                ManualPage(url: url)
            } else {
                Text("未找到内置使用手册，请检查应用是否完整。")
            }
        }
        .frame(minWidth: 520, minHeight: 380)
        .preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
    }
}

private struct ManualPage: NSViewRepresentable {
    let url: URL
    @Environment(\.colorScheme) private var scheme

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.allowsBackForwardNavigationGestures = true
        // The bundled manual embeds its own illustrations and needs access only to itself.
        view.loadFileURL(url, allowingReadAccessTo: url)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        view.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    }
}
