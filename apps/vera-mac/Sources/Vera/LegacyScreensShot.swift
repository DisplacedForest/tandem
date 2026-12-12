import AppKit
import SwiftUI

@MainActor
enum LegacyScreensShot {
    static let views: Set<String> = ["more-menu-open", "settings-tabs-no-server", "settings-tabs-with-server", "settings-tabs", "settings-marks", "onboarding-step-0", "onboarding-step-1",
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
            content = AnyView(SettingsTabsFixture())
        case "settings-tabs":
            size = NSSize(width: 860, height: 160)
            content = AnyView(SettingsTabsIconFixture())
        case "settings-marks":
            size = NSSize(width: 860, height: 520)
            content = AnyView(SettingsMarksFixture())
        default:
            size = NSSize(width: 660, height: 660)
            content = AnyView(OnboardingSheet())
        }
        let root = content
            .environmentObject(store).environmentObject(config)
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
    var body: some View {
        HStack(spacing: 18) {
            ForEach(SettingsTab.allCases) { tab in
                VStack(spacing: 4) {
                    InterfaceTabImage.image(tab.icon)
                    Text(tab.title).font(.system(size: 11))
                }
                .foregroundStyle(tab == .connection ? Theme.accent : Theme.textSecondary)
            }
        }
        .padding(.vertical, 12).padding(.horizontal, 16)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .padding(.top, 24)
    }
}

private struct SettingsTabsIconFixture: View {
    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(SettingsTab.allCases) { tab in
                VStack(spacing: 8) {
                    InterfaceTabImage.image(tab.icon)
                    Text(tab.title).font(.system(size: 11))
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.top, 56).padding(.horizontal, 12)
        .foregroundStyle(Theme.textPrimary)
    }
}

private struct SettingsMarksFixture: View {
    private let rows: [(InterfaceIcon, Color, String)] = [
        (.done, .green, "Model list loaded, a saved change, the bridge is set up"),
        (.info, Theme.textSecondary, "The endpoint answered with no models"),
        (.warning, .orange, "No usable model, a notice, versions differ, storage unavailable"),
        (.locked, .red, "The endpoint refused the key"),
        (.offline, .red, "The endpoint could not be reached"),
        (.document, .red, "The endpoint's answer could not be read"),
        (.failed, .red, "A check or a save failed, a problem with a setting"),
        (.tool, Theme.textSecondary, "No tools yet"),
        (.refresh, Theme.textSecondary, "A step still under way"),
        (.more, Theme.textSecondary, "A rule's menu"),
        (.trash, Theme.textSecondary, "Remove an advanced control"),
        (.radioOn, Theme.textPrimary, "The chosen model"),
        (.radioOff, Theme.textPrimary, "A model not chosen"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                Label { Text(row.2) } icon: { InterfaceIconView(icon: row.0, size: InterfaceIconSize.small) }
                    .font(.system(size: 12)).foregroundStyle(row.1)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
