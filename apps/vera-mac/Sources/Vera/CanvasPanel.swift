import SwiftUI
import WebKit
import MarkdownUI

struct CanvasPanel: View {
    @EnvironmentObject var store: ChatStore
    @State private var mode: Mode = .preview
    @State private var copies = CopyFeedback()
    enum Mode { case preview, source }

    private var artifact: Artifact? { store.activeArtifact }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.hairline).frame(height: 1)
            if let a = artifact {
                Group {
                    switch mode {
                    case .source: sourceEditor
                    case .preview: ArtifactPreview(artifact: a)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer()
                Text("No artifact open").font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
        .onChange(of: artifact?.id) { _, _ in mode = .preview; copies.clear() }
        .onChange(of: store.selectedID) { _, _ in copies.clear() }
        .onDisappear { copies.clear() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(artifact?.title ?? "Canvas").font(.system(size: 14, weight: .semibold)).lineLimit(1)
                if let language = artifact?.shownLanguage {
                    Text(language)
                        .font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.textSecondary)
                }
            }
            Spacer()
            if let shown = artifact {
                HStack(spacing: 10) {
                    Picker("", selection: $mode) {
                        Text("Preview").tag(Mode.preview); Text("Source").tag(Mode.source)
                    }.pickerStyle(.segmented).fixedSize().labelsHidden()
                    Button { copy() } label: {
                        InterfaceIconView(icon: copies.outcome(for: shown.id) == .copied ? .tick : .copy, size: InterfaceIconSize.regular)
                    }.buttonStyle(.plain)
                        .help("Copy").accessibilityLabel("Copy")
                }
                .copyFeedback(copies, id: shown.id, placement: .before)
            }
            Button { store.closeCanvas() } label: { InterfaceIconView(icon: .close, size: InterfaceIconSize.regular) }.buttonStyle(.plain)
                .help("Close").accessibilityLabel("Close")
        }
        .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
        // 36 top — the panel runs under the hidden title bar.
        .padding(.horizontal, 14).padding(.top, 36).padding(.bottom, 10)
    }

    private var sourceEditor: some View {
        ScrollView {
            Text(artifact?.content ?? "")
                .font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
        }
    }

    private func copy() {
        guard let a = artifact else { return }
        copies.copy(a.id) { .text(a.content) }
    }
}

/// Renders an artifact by type. html/svg/mermaid via WKWebView; markdown rendered; code as text.
struct ArtifactPreview: View {
    let artifact: Artifact

    var body: some View {
        switch artifact.type {
        case .html:    ArtifactWebView(html: artifact.content)
        case .svg:     ArtifactWebView(html: Self.wrapSVG(artifact.content))
        case .mermaid: ArtifactWebView(html: Self.wrapMermaid(artifact.content))
        case .markdown:
            ScrollView {
                Markdown(MarkdownRepair.apply(artifact.content))
                    .markdownTextStyle { ForegroundColor(Theme.textPrimary); FontSize(14) }
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
        case .code, .unknown:
            ScrollView([.vertical, .horizontal]) {
                Text(artifact.content).font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
        }
    }

    static func wrapSVG(_ svg: String) -> String {
        "<!doctype html><html><body style='margin:0;display:flex;align-items:center;justify-content:center;height:100vh;background:#fff'>\(svg)</body></html>"
    }

    static func wrapMermaid(_ src: String) -> String {
        let js = VeraResources.url("mermaid.min", ext: "js").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        let escaped = src.replacingOccurrences(of: "</", with: "<\\/")
        return """
        <!doctype html><html><head><meta charset="utf-8"><script>\(js)</script></head>
        <body style="margin:0;background:#fff;display:flex;justify-content:center">
        <pre class="mermaid">\(escaped)</pre>
        <script>mermaid.initialize({startOnLoad:true,theme:'default'});</script>
        </body></html>
        """
    }
}

/// Minimal WKWebView wrapper that loads an HTML string and reloads when it changes.
struct ArtifactWebView: NSViewRepresentable {
    let html: String
    func makeNSView(context: Context) -> WKWebView {
        let v = OutboundGuard.webView()
        v.setValue(false, forKey: "drawsBackground")
        return v
    }
    func updateNSView(_ v: WKWebView, context: Context) {
        v.loadHTMLString(html, baseURL: nil)
    }
}
