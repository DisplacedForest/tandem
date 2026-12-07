import AppKit
import SwiftUI

@MainActor
enum ResultHighlightShot {
    static let view = "result-highlight"

    static func render(to path: String, appearance: String) {
        let scheme: ColorScheme = appearance == "light" ? .light : .dark
        let size = NSSize(width: 520, height: 220)
        let root = VStack(alignment: .leading, spacing: 40) {
            ConversationResultRow(title: "Temperate vegetable garden planting calendar", action: "Open document")
                .modifier(TranscriptHighlight(active: false))
            ConversationResultRow(title: "Temperate vegetable garden planting calendar", action: "Open document")
                .modifier(TranscriptHighlight(active: true))
        }
        .padding(32)
        .environment(\.colorScheme, scheme)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(Theme.conversationBackground)
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance == "light" ? .aqua : .darkAqua)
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
