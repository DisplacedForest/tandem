import AppKit
import SwiftUI

@MainActor
enum ReplyWorkShot {
    static let views: Set<String> = ["reply-work-closed", "reply-work-open", "reply-work-steps", "reply-work-running", "reply-work-failed",
                                     "companion-work-closed", "companion-work-open"]

    static let first = "I'll look at what Home Assistant reports first."
    static let second = "Home Assistant looks healthy apart from a few sensors. I'll check whether the plug firmware has a known fault."
    static let answer = """
    Two things stand out today.

    1. **Back door sensor** hasn't reported since last night. Its battery was at 4 percent yesterday.
    2. **Three smart plugs** show as unavailable. The maker lists a firmware fault that drops them off Wi-Fi after an update.

    Nothing needs an update, and no repairs are flagged.
    """

    static func call(_ id: String, _ tool: String, _ title: String, _ request: String, after: Int, state: NativeToolActivityState = .succeeded,
                     result: String? = "{}", until: Date?) -> NativeToolActivity {
        var made = NativeToolActivity(id: id, toolID: tool, name: tool, title: title, round: 0, request: request, result: result, state: state,
                                      confirmationRequired: false)
        made.after = after
        made.until = until
        return made
    }

    static func reply(view: String, now: Date) -> Message {
        let began = now.addingTimeInterval(view == "reply-work-running" ? -12 : -476)
        let running = view == "reply-work-running"
        let failed = view == "reply-work-failed"
        let one = first.count
        let two = (first + ReplyWorkModel.separator + second).count
        var activities = [
            call("a1", "home-get-overview", "Home Assistant: get_overview", "{}", after: one, until: now),
            call("a2", "home-get-overview", "Home Assistant: get_overview", "{}", after: one, until: now),
            call("a3", "home-get-system-health", "Home Assistant: get_system_health", "{}", after: one, until: now),
            call("a4", "home-get-updates", "Home Assistant: get_updates", "{}", after: one,
                 state: failed ? .failed : .succeeded, result: failed ? "{\"error\":\"Home Assistant didn't answer in time.\"}" : "{}", until: now),
        ]
        var text = first
        if !running {
            activities += [
                call("b1", NativeWebTools.searchToolID, "Web search", "{\"query\":\"smart plug firmware drops off Wi-Fi after update\"}", after: two, until: now),
                call("b2", NativeCommandTools.toolID, "Run a command", "{\"command\":\"ping -c 3 back-door-sensor.local\"}", after: two, until: now),
            ]
            text = [first, second, answer].joined(separator: ReplyWorkModel.separator)
        } else {
            activities[3].state = .pending
            activities[3].result = nil
            activities[3].until = nil
        }
        var message = Message(role: .assistant, text: text, toolActivities: activities)
        message.createdAt = began
        message.state = running ? .streaming : .complete
        return message
    }

    static func render(view: String, to path: String, appearance: String) {
        let scheme: ColorScheme = appearance == "light" ? .light : .dark
        NSApplication.shared.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        let size = CGSize(width: 1180, height: 760)
        let store = ChatStore()
        store.adoptAssistantName(NativeDotShotFixture.name)
        store.ensureVeraThread()
        let transcript = [Message(role: .user, text: "Anything odd in Home Assistant today? Like anything needing updates or not online that we'd expect?"),
                          reply(view: view, now: Date())]
        let companion = view.hasPrefix("companion")
        let id: String
        if companion, let thread = store.veraThreadID, let index = store.conversations.firstIndex(where: { $0.id == thread }) {
            store.conversations[index].messages = transcript
            id = thread
        } else {
            id = "house"
            store.conversations.append(Conversation(id: id, title: "House check", messages: transcript, updatedAt: Date()))
        }
        store.selectedID = id
        let shown = ["reply-work-open": 1, "companion-work-open": 1, "reply-work-steps": 2, "reply-work-failed": 2][view] ?? 0
        let settings: [String: String] = ["assistant_name": NativeDotShotFixture.name]
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { settings }, writeConfiguration: { _ in })
        let hosting = NSHostingView(rootView: ShotView(store: store, section: .chat, transcript: transcript, width: size.width)
            .environment(\.renderSafe, true)
            .environment(\.scheduledStepsShown, shown)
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
