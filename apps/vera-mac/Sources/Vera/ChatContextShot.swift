import AppKit
import SwiftUI

@MainActor
enum ChatContextShot {
    static let views: Set<String> = ["context-panel-half", "context-panel-soon", "context-panel-unknown", "context-panel-chosen"]

    static func budget(_ view: String) -> (budget: NativeChatBudget, chosen: Int?) {
        func text(_ bytes: Int) -> String { String(repeating: "a", count: bytes) }
        func chat(messages: Int, results: Int) -> [NativeChatMessage] {
            [NativeChatMessage(role: "system", content: text(9_000)),
             NativeChatMessage(role: "user", content: text(messages / 2)),
             NativeChatMessage(role: "assistant", content: "", toolCalls: [NativeChatToolCall(id: "one", name: "look", arguments: "{}")]),
             NativeChatMessage(role: "tool", content: text(results), toolCallID: "one"),
             NativeChatMessage(role: "assistant", content: text(messages / 2)),
             NativeChatMessage(role: "user", content: "And then?")]
        }
        let tools = [NativeToolSchema(name: "look", description: text(6_000), parameters: .object(["type": .string("object")]))]
        switch view {
        case "context-panel-soon":
            return (NativeChatBudget.measure(chat(messages: 14_000, results: 5_500), schemas: tools, ruleBytes: 1_200, window: .reported(32_768), outputTokens: nil), nil)
        case "context-panel-unknown":
            return (NativeChatBudget.measure(chat(messages: 38_000, results: 9_000), schemas: tools, ruleBytes: 1_200, window: nil, outputTokens: nil), nil)
        case "context-panel-chosen":
            return (NativeChatBudget.measure(chat(messages: 30_000, results: 9_000), schemas: tools, ruleBytes: 1_200, window: .reported(131_072), outputTokens: nil, compactAt: 16_000), 16_000)
        default:
            return (NativeChatBudget.measure(chat(messages: 5_000, results: 1_500), schemas: tools, ruleBytes: 1_200, window: .reported(32_768), outputTokens: nil), nil)
        }
    }

    static func render(view: String, to path: String, appearance: String) {
        let scheme: ColorScheme = appearance == "light" ? .light : .dark
        let size = NSSize(width: 720, height: 520)
        NSApplication.shared.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        let made = budget(view)
        let reading = ChatContextReading(made.budget.choosing(made.chosen), chosen: made.chosen)
        let root = VStack(alignment: .trailing, spacing: 10) {
            Spacer(minLength: 0)
            ChatContextPanel(reading: reading, still: true, onChoose: { _ in }, onCompact: {})
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.surface))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
                .padding(.trailing, 34)
            HStack(alignment: .center, spacing: 8) {
                ComposerControlGlyph(kind: .plus)
                Text("Message").font(.system(size: ConversationMetrics.bodySize)).foregroundStyle(Theme.textSecondary)
                Spacer(minLength: 0)
                if reading.showsRing { ChatContextRing(reading: reading) }
                ComposerControlGlyph(kind: .send(active: false, generating: false))
            }
            .padding(.horizontal, 8).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: ConversationMetrics.composerRadius, style: .continuous).fill(Theme.cardFill))
            .overlay(RoundedRectangle(cornerRadius: ConversationMetrics.composerRadius, style: .continuous).stroke(Theme.cardStroke, lineWidth: 1))
        }
        .padding(24)
        .environment(\.colorScheme, scheme)
        .frame(width: size.width, height: size.height)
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
