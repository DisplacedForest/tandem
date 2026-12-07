import AppKit
import SwiftUI

@MainActor
enum MenuAccessSelftest {
    struct Failure: Error, CustomStringConvertible { let description: String }

    static func check(_ value: Bool, _ message: String) throws {
        if !value { throw Failure(description: "Menu access: " + message) }
    }

    static func run() async throws {
        let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let previous = NSApplication.shared.accessibilityAttributeValue(enhanced) ?? false
        NSApplication.shared.accessibilitySetValue(true, forAttribute: enhanced)
        defer { NSApplication.shared.accessibilitySetValue(previous, forAttribute: enhanced) }
        settle()
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent("menu-access-\(UUID().uuidString)", isDirectory: true)
        let artifacts = base.appendingPathComponent("artifacts", isDirectory: true)
        let projects = base.appendingPathComponent("projects", isDirectory: true)
        for folder in [artifacts, projects] { try manager.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? manager.removeItem(at: base) }
        let repository = try LocalChatRepository(inMemory: true, artifactDirectory: artifacts, projectsDirectory: projects)
        let model = NativeChatConfig(baseURL: URL(string: "https://model.example/v1")!, apiKey: nil, model: "local-model", chatTemplateKwargs: nil)
        let store = ChatStore(nativeConfig: model, nativeTransport: ArtifactScriptTransport(), repository: repository,
                              attachmentStore: NativeAttachmentStore(directory: artifacts), artifactPersistenceEnabled: false)
        let disk = EndpointEditorFixtureDisk()
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { disk.contents },
                                 nativeMCP: NativeMCPManager(servers: []),
                                 writeConfiguration: { disk.contents = $0; disk.writes.append($0) })


        store.newConversation()
        guard let chat = store.selected else { throw Failure(description: "Menu access: no chat") }
        try check(menuButtons(ComposerField(), store: store, config: config) >= 1,
                  "the composer's plus menu is a menu button that can be pressed")
        try check(menuButtons(ConversationTopBar(conversation: chat), store: store, config: config) == 1,
                  "the top bar's more menu is a menu button that can be pressed in an ordinary chat")
        try check(menuButtons(SidebarChatEntry(convo: chat, selected: true), store: store, config: config) == 1,
                  "a sidebar chat's options can be pressed without hovering")
        try check(buttons(SidebarChatEntry(convo: chat, selected: true), store: store, config: config) >= 1,
                  "the sidebar chat itself can still be pressed beside its options")
        let sidebar = VeraSidebar(collapsed: .constant(false), search: .constant(""), workflowEditor: WorkflowEditorStore(), onSelect: { _ in })
        try check(menuButtons(sidebar.environmentObject(UpdateChecker()), store: store, config: config) >= 1,
                  "the sidebar's More destinations menu can be pressed")
        try check(menuButtons(SidebarChatEntry(convo: chat, selected: false, hovering: true), store: store, config: config) == 1,
                  "a hovered sidebar chat shows one options menu, not two")
        try check(buttons(SidebarChatEntry(convo: chat, selected: false, hovering: true), store: store, config: config) >= 1,
                  "a hovered sidebar chat can still be pressed beside its options")

        store.ensureVeraThread()
        guard let companionID = store.veraThreadID, let companion = store.conversations.first(where: { $0.id == companionID }) else {
            throw Failure(description: "Menu access: no companion conversation")
        }
        store.selectedID = companionID
        try check(menuButtons(ComposerField(), store: store, config: config) >= 1,
                  "the composer's plus menu can be pressed in the companion's conversation")
        let profile = Binding.constant(CompanionProfileState(launchedAt: Date()))
        try check(menuButtons(ConversationTopBar(profile: profile, conversation: companion), store: store, config: config) == 1,
                  "the top bar's more menu can be pressed in the companion's conversation")
        print("  menu access OK (the composer's plus menu, the top bar's more menu, each sidebar chat's options and the sidebar's More destinations are menu buttons that can be pressed, at rest and in the companion's conversation)")
    }

    static func menuButtons<Content: View>(_ view: Content, store: ChatStore, config: ConfigStore) -> Int {
        let root = view.environmentObject(store).environmentObject(config).frame(width: 640, height: 240)
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 240)
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 640, height: 240), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        window.orderFrontRegardless()
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        settle()
        hosting.layoutSubtreeIfNeeded()
        let count = pressableMenus(window)
        window.orderOut(nil)
        window.contentView = nil
        return count
    }

    static func settle() {
        let app = NSApplication.shared
        let timer = Timer(timeInterval: 0.3, repeats: false) { _ in
            app.stop(nil)
            if let wake = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                             windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
                app.postEvent(wake, atStart: true)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        app.run()
    }

    static func send(_ object: NSObject, _ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }

    static func role(_ object: NSObject) -> String { (send(object, "accessibilityRole") as? String) ?? "" }

    static func children(_ object: NSObject) -> [Any] { (send(object, "accessibilityChildren") as? [Any]) ?? [] }

    static func buttons<Content: View>(_ view: Content, store: ChatStore, config: ConfigStore) -> Int {
        let root = view.environmentObject(store).environmentObject(config).frame(width: 640, height: 240)
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 240)
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 640, height: 240), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        window.orderFrontRegardless()
        hosting.layoutSubtreeIfNeeded()
        settle()
        let count = pressable(window, role: NSAccessibility.Role.button.rawValue)
        window.orderOut(nil)
        window.contentView = nil
        return count
    }

    static func pressable(_ element: Any, role wanted: String) -> Int {
        guard let object = element as? NSObject else { return 0 }
        let own = role(object) == wanted && object.responds(to: NSSelectorFromString("accessibilityPerformPress")) ? 1 : 0
        return own + children(object).reduce(0) { $0 + pressable($1, role: wanted) }
    }

    static func pressableMenus(_ element: Any) -> Int {
        guard let object = element as? NSObject else { return 0 }
        let pressable = object.responds(to: NSSelectorFromString("accessibilityPerformPress"))
        let own = role(object) == NSAccessibility.Role.menuButton.rawValue && pressable ? 1 : 0
        return own + children(object).reduce(0) { $0 + pressableMenus($1) }
    }
}
