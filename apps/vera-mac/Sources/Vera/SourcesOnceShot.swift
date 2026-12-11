import AppKit
import SwiftUI

@MainActor
enum SourcesOnceShot {
    static let views: Set<String> = ["sources-once-closed", "sources-once-open", "sources-once-companion"]

    static func sources() -> [PulseSource] {
        [
            PulseSource(n: 1, title: "Get a library card", url: "https://www.citylibrary.example.org/cards"),
            PulseSource(n: 2, title: "Fees and fines", url: "https://www.citylibrary.example.org/fees"),
            PulseSource(n: 3, title: "County library cards", url: "https://countylibrary.example.org/join"),
            PulseSource(n: 4, title: "Borrowing limits", url: "https://countylibrary.example.org/borrowing"),
            PulseSource(n: 5, title: "Library card comparison", url: "https://localnews.example.com/library-cards"),
            PulseSource(n: 6, title: "E-book lending explained", url: "https://ebooks.example.net/lending"),
            PulseSource(n: 7, title: "State library directory", url: "https://statelibrary.example.gov/directory"),
            PulseSource(n: 8, title: "Reciprocal borrowing", url: "https://statelibrary.example.gov/reciprocal"),
            PulseSource(n: 9, title: "Library news", url: "https://localnews.example.com/library-news"),
            PulseSource(n: 10, title: "Reading programs", url: "https://www.citylibrary.example.org/programs"),
        ]
    }

    static let text = """
    The city card is the better pick if you mostly borrow e-books.

    **City library.** Free for residents, with no late fines since last year [1][2]. You can hold 25 items at once [1].

    **County library.** Also free, but fines still apply after a week [3]. It lends more physical books at a time, up to 50 [4].

    Both let you use the other's branches under the state's reciprocal scheme [8].

    Sources: [Get a library card](https://www.citylibrary.example.org/cards), [County library cards](https://countylibrary.example.org/join)
    """

    static func render(view: String, to path: String, appearance: String) {
        let scheme: ColorScheme = appearance == "light" ? .light : .dark
        NSApplication.shared.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        let size = CGSize(width: 1180, height: 860)
        let store = ChatStore()
        store.adoptAssistantName(NativeDotShotFixture.name)
        store.ensureVeraThread()
        var reply = Message(role: .assistant, text: text)
        reply.sources = sources()
        let transcript = [Message(role: .user, text: "Which library card should I get, city or county?"), reply]
        let id: String
        if view == "sources-once-companion", let thread = store.veraThreadID, let index = store.conversations.firstIndex(where: { $0.id == thread }) {
            store.conversations[index].messages = transcript
            id = thread
        } else {
            id = "cards"
            store.conversations.append(Conversation(id: id, title: "Library cards", messages: transcript, updatedAt: Date()))
        }
        store.selectedID = id
        let settings: [String: String] = ["assistant_name": NativeDotShotFixture.name]
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { settings }, writeConfiguration: { _ in })
        let hosting = NSHostingView(rootView: ShotView(store: store, section: .chat, transcript: transcript, width: size.width)
            .environment(\.renderSafe, true)
            .environment(\.sourcesListExpanded, view == "sources-once-open")
            .environment(\.companionAppearance, CompanionAppearance(shape: .fold, color: .periwinkle))
            .environment(\.companionName, NativeDotShotFixture.name)
            .environmentObject(store)
            .environmentObject(config)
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
