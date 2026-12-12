import AppKit
import Foundation

@MainActor
enum SettingsIconsSelftest {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Settings icons: " + message) }
    }

    static func run() throws {
        for icon in InterfaceIcon.allCases {
            try require(icon.url != nil && icon.image != nil, "the \(icon.rawValue) icon loads from the app resources")
        }
        for tab in SettingsTab.allCases {
            try require(InterfaceIconCache.shared.image(tab.icon.resource) != nil, "the \(tab.title) tab has an icon that loads")
        }
        try require(SettingsTab.connection.icon != SettingsTab.model.icon, "the Endpoints and Model tabs have different icons")
        try require(Set(SettingsTab.allCases.map(\.icon)).count == SettingsTab.allCases.count, "every tab has its own icon")
    }
}
