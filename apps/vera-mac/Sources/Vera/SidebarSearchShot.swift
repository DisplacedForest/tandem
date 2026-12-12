import AppKit
import SwiftUI

@MainActor
enum SidebarSearchShot {
    static let views: Set<String> = ["sidebar-search-none", "sidebar-search-chats"]

    static func render(view: String, to path: String, appearance: String) {
        let scheme: ColorScheme = appearance == "light" ? .light : .dark
        NSApplication.shared.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        let size = CGSize(width: VeraSidebar.expandedWidth, height: 620)
        let store = ProjectShotFixture.store(variant: "projects").store
        store.section = .chat
        store.conversations.append(Conversation(id: "search-compost", title: "Compost ratios", messages: [Message(role: .user, text: "Ratios?")], updatedAt: Date()))
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
        let words = view == "sidebar-search-none" ? "Desk checklist" : "Compost"
        let hosting = NSHostingView(rootView: VeraSidebar(collapsed: .constant(false), search: .constant(words), onSelect: { _ in })
            .environment(\.renderSafe, true)
            .environmentObject(store)
            .environmentObject(config)
            .environmentObject(UpdateChecker())
            .frame(width: size.width, height: size.height)
            .background(Theme.bg)
            .environment(\.colorScheme, scheme))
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
        guard let png = bitmap.representation(using: .png, properties: [:]) else { exit(1) }
        do { try png.write(to: AppLocations.checkedOutput(path)); print("wrote \(path)"); exit(0) }
        catch { exit(1) }
    }
}
