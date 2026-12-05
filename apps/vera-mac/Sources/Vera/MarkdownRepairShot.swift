import AppKit
import SwiftUI

@MainActor
enum MarkdownRepairShot {
    static let view = "markdown-repair"

    static let reply = """
        Most seed-starting mixes cost about ~$20 a month, up to ~$240 a year for a busy grower. Old pots are ~~free~~ cheap at a swap.

        | Source | Seeds | Years |
        |---|---|---|
        | [Seed Viability Chart | Johnny's Selected Seeds](https://www.johnnyseeds.com/viability) | Tomato | 4 |
        | [Saving Seeds | University Extension](https://extension.example.edu/seeds) | Bean | 3 |
        | https://www.seedsavers.example/storage | Lettuce | 1 |
        """

    static let pricing = """
        ## Pricing

        | Plan | Cost | Notes |
        |---|---|---|
        | Basic | ~$20/mo (~$240/yr) | One bed |
        | Pro | ~$45/mo | Whole garden |
        """

    static func render(to path: String, appearance: String) {
        let scheme: ColorScheme = appearance == "light" ? .light : .dark
        let size = NSSize(width: 900, height: 1180)
        func pane(_ title: String, _ content: some View) -> some View {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                content
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface))
        }
        let root = VStack(alignment: .leading, spacing: 18) {
            pane("Reply", ProseMarkdown(text: reply))
            pane("Document", NativeArtifactMarkdown(text: reply))
            pane("Library", NativeArtifactMarkdown(text: pricing))
        }
        .padding(24)
        .environment(\.colorScheme, scheme)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(Theme.bg)
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSApplication.shared.appearance
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        hosting.layoutSubtreeIfNeeded()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { exit(1) }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { exit(1) }
        do { try data.write(to: AppLocations.checkedOutput(path)); print("wrote \(path)"); exit(0) }
        catch { exit(1) }
    }
}
