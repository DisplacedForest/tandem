import AppKit
import SwiftUI

@MainActor
enum CompanionNoSettingsShot {
    static let views: Set<String> = ["companion-menus", "start-over-confirmation"]

    static func menuCards(name: String) -> [TopBarMenuProposal.Card] {
        [
            TopBarMenuProposal.Card(title: "Top bar", items: ConversationTopBarModel.companionMenu(name: name, profileOpen: false, paused: false)),
            TopBarMenuProposal.Card(title: "Top bar, paused", items: ConversationTopBarModel.companionMenu(name: name, profileOpen: false, paused: true)),
            TopBarMenuProposal.Card(title: "Sidebar", items: [ConversationTopBarMenuItem(title: "Pause", action: .pause)]),
            TopBarMenuProposal.Card(title: "Profile", items: [
                ConversationTopBarMenuItem(id: "profile-pause", title: CompanionOverviewModel.pauseTitle(name: name, paused: false), children: []),
                ConversationTopBarMenuItem(id: "profile-appearance", title: "Appearance", children: []),
            ]),
        ]
    }

    static func render(view: String, to path: String, appearance: String) {
        NSApplication.shared.appearance = NSAppearance(named: appearance == "light" ? .aqua : .darkAqua)
        let png: Data?
        if view == "start-over-confirmation" {
            png = confirmation(appearance: appearance)
        } else {
            let renderer = ImageRenderer(content: TopBarMenuProposal(cards: menuCards(name: "Ada"))
                .frame(width: 1380, height: 300)
                .environment(\.colorScheme, appearance == "light" ? .light : .dark))
            renderer.scale = 2.0
            png = renderer.nsImage?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:])
        }
        guard let png else {
            FileHandle.standardError.write(Data("render failed\n".utf8))
            exit(1)
        }
        do { try png.write(to: URL(fileURLWithPath: path)) } catch {
            FileHandle.standardError.write(Data("write failed\n".utf8))
            exit(1)
        }
    }

    private static func confirmation(appearance: String) -> Data? {
        let summary = NativeDotRemovalSummary(messages: 42, memories: 3, schedules: 2, rules: true, folders: true)
        let scheme: ColorScheme = appearance == "light" ? .light : .dark
        let dialog = VStack(alignment: .leading, spacing: 10) {
            if let icon = Brand.icon { Image(nsImage: icon).resizable().frame(width: 64, height: 64) }
            Text(DotProfileCopy.startOverTitle("Ada")).font(.system(size: 13, weight: .bold))
            Text(summary.sentence(name: "Ada")).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Text("Cancel").frame(maxWidth: .infinity).padding(.vertical, 6)
                    .background(Capsule().fill(Color.primary.opacity(0.1)))
                Text("Start over").foregroundStyle(Color.red).frame(maxWidth: .infinity).padding(.vertical, 6)
                    .background(Capsule().fill(Color.red.opacity(0.18)))
            }
            .font(.system(size: 13)).padding(.top, 6)
        }
        .padding(16)
        .frame(width: 260)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.primary.opacity(0.12), lineWidth: 1))
        .padding(24)
        .background(Theme.conversationBackground)
        .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: dialog)
        renderer.scale = 2.0
        return renderer.nsImage?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:])
    }
}
