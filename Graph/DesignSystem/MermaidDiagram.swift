import SwiftUI
import WebKit

/// Only a static snapshot reaches the UI. Diagram links and handlers are never interactive.
struct MermaidDiagram: View {
    let source: String
    @Environment(\.colorScheme) private var scheme
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable().scaledToFit()
                    .frame(maxWidth: image.size.width)
                    .accessibilityLabel(source)
            } else {
                Text(verbatim: source).appFont(.control, design: .monospaced)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
        .task(id: scheme) {
            image = nil
            let result = try? await MermaidRenderer.render(source, dark: scheme == .dark)
            guard !Task.isCancelled else { return }
            image = result
        }
    }
}

@MainActor
enum MermaidRenderer {
    private static let script = Bundle.main.url(forResource: "mermaid.min", withExtension: "js")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    static func render(_ source: String, dark: Bool) async throws -> NSImage? {
        guard source.utf8.count <= 32_000, let script else { return nil }
        try Task.checkCancellation()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1200, height: 1600), configuration: config)
        // Set the policy on the empty document before handing any repository content to Mermaid.
        _ = try await view.evaluateJavaScript("""
            const policy = document.createElement('meta');
            policy.httpEquiv = 'Content-Security-Policy';
            policy.content = "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'";
            document.head.appendChild(policy);
            document.body.style.margin = '0';
            """)
        _ = try await view.evaluateJavaScript(script + "\n;void 0")
        try Task.checkCancellation()
        let result = try await view.callAsyncJavaScript("""
            mermaid.initialize({startOnLoad: false, securityLevel: 'strict', maxEdges: 300,
                                theme: dark ? 'dark' : 'default', suppressErrorRendering: true});
            document.body.style.background = dark ? '#202124' : '#ffffff';
            const {svg} = await mermaid.render('diagram', source);
            const template = document.createElement('template');
            template.innerHTML = svg;
            const diagram = template.content.firstElementChild;
            if (!(diagram instanceof SVGSVGElement)) return null;
            document.body.replaceChildren(diagram);
            const {width, height} = diagram.viewBox.baseVal;
            if (!(width > 0 && height > 0)) return null;
            const scale = Math.min(1, 1200 / width, 1600 / height);
            const w = Math.ceil(width * scale), h = Math.ceil(height * scale);
            diagram.style.display = 'block'; diagram.style.width = w + 'px'; diagram.style.height = h + 'px';
            diagram.getBoundingClientRect();
            return [w, h];
            """, arguments: ["source": source, "dark": dark], in: nil, contentWorld: .page)
        guard let size = result as? [NSNumber], size.count == 2 else { return nil }
        try Task.checkCancellation()
        let snapshot = WKSnapshotConfiguration()
        snapshot.rect = CGRect(x: 0, y: 0, width: size[0].doubleValue, height: size[1].doubleValue)
        return try await view.takeSnapshot(configuration: snapshot)
    }
}
