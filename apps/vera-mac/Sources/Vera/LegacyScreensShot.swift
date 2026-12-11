import AppKit
import SwiftUI

@MainActor
enum LegacyScreensShot {
    static let views: Set<String> = ["more-menu-open", "settings-tabs-no-server", "settings-tabs-with-server", "onboarding-step-0", "onboarding-step-1",
                                     "onboarding-step-2", "onboarding-step-3"]

    static func render(view: String, to path: String, appearance: String) {
        let scheme: ColorScheme = appearance == "light" ? .light : .dark
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("legacy-screens-shot-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: nil,
                              attachmentStore: NativeAttachmentStore(directory: directory))
        var seed: [String: Any] = [:]
        if view.hasPrefix("onboarding-step-"), let step = Int(view.dropFirst("onboarding-step-".count)) {
            seed["native_chat"] = ["onboardingState": "inProgress", "onboardingStep": step]
        }
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { seed }, writeConfiguration: { _ in })
        let engine = EngineManager(configURL: directory.appendingPathComponent("config.json"))
        let updates = UpdateChecker()
        let companion = CompanionCoordinator(store: store, config: config)
        let presence = TandemLogoPresence(store: store)
        NSApplication.shared.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        let size: NSSize
        let content: AnyView
        switch view {
        case "more-menu-open":
            size = NSSize(width: 360, height: 300)
            content = AnyView(MoreMenuFixture())
        case "settings-tabs-no-server", "settings-tabs-with-server":
            size = NSSize(width: 1120, height: 120)
            content = AnyView(SettingsTabsFixture(serverConnected: view == "settings-tabs-with-server"))
        default:
            size = NSSize(width: 660, height: 660)
            content = AnyView(OnboardingSheet())
        }
        let root = content
            .environmentObject(store).environmentObject(config).environmentObject(engine)
            .environmentObject(updates).environmentObject(companion).environmentObject(presence)
            .environment(\.colorScheme, scheme)
            .frame(width: size.width, height: size.height, alignment: .top)
            .background(Theme.bg)
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(origin: .zero, size: size)
        let host = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        host.appearance = NSApplication.shared.appearance
        host.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        hosting.layoutSubtreeIfNeeded()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { exit(1) }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { exit(1) }
        do { try data.write(to: AppLocations.checkedOutput(path)); print("wrote \(path)"); exit(0) }
        catch { exit(1) }
    }
}

private struct MoreMenuFixture: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(SidebarDestination.secondary) { destination in
                HStack(spacing: 8) {
                    InterfaceIconView(icon: destination.glyph, size: InterfaceIconSize.menu)
                    Text(destination.title).font(.system(size: 13))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12).frame(height: 26)
            }
        }
        .padding(.vertical, 6)
        .frame(width: 220)
        .foregroundStyle(Theme.textPrimary)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.hairline, lineWidth: 1))
        .padding(.top, 24)
    }
}

private struct SettingsTabsFixture: View {
    let serverConnected: Bool

    var body: some View {
        HStack(spacing: 18) {
            ForEach(SettingsTab.visible(serverConnected: serverConnected)) { tab in
                VStack(spacing: 4) {
                    Image(systemName: tab.symbol).font(.system(size: 16))
                    Text(tab.title).font(.system(size: 11))
                }
                .foregroundStyle(tab == SettingsTab.resolved(.connection, serverConnected: serverConnected) ? Theme.accent : Theme.textSecondary)
            }
        }
        .padding(.vertical, 12).padding(.horizontal, 16)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .padding(.top, 24)
    }
}
