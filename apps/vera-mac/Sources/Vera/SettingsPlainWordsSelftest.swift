import Foundation

@MainActor
enum SettingsPlainWordsSelftest {
    static let banned = ["vera", "/users", "~/", "/library", "configuration file", "\u{2014}"]

    static func run() throws {
        let shown = ServicesSettingsCopy.fixed + AboutSettingsCopy.fixed + IdentitySettingsCopy.fixed + KnowledgeSettingsCopy.fixed
            + PluginsSettingsCopy.fixed + IntegrationsText.fixed + SettingsTab.allCases.map(\.title)
        for text in shown {
            let lowered = text.lowercased()
            if let word = banned.first(where: { lowered.contains($0) }) {
                throw NativeTaskFixture.Failure.assertion("Settings shows \"\(word)\" in: \(text)")
            }
        }

        let all = SettingsTab.allCases
        try check(SettingsTab.visible(serverConnected: true) == all, "Every tab shows while a server address is set")
        let offline = SettingsTab.visible(serverConnected: false)
        try check(offline == all.filter { $0 != .knowledge && $0 != .plugins }, "Knowledge and Plugins hide without a server, the rest keep their order")
        try check(SettingsTab.resolved(.knowledge, serverConnected: false) == .services, "A hidden Knowledge tab falls back to Services")
        try check(SettingsTab.resolved(.plugins, serverConnected: false) == .services, "A hidden Plugins tab falls back to Services")
        try check(SettingsTab.resolved(.plugins, serverConnected: true) == .plugins, "Plugins stays selected while a server is set")
        try check(SettingsTab.resolved(.memory, serverConnected: false) == .memory, "Tabs that need no server keep their selection")

        for port in [8089, 49152] {
            let address = EngineSection.localAddress(port: port)
            try check(address == "http://127.0.0.1:\(String(port))" && !address.contains(","), "The local address prints port \(port) as plain digits: \(address)")
        }

        try check(IntegrationsText.rowTitle(description: "List the documentation topics.", title: "Wiki structure", remoteName: "read_wiki_structure")
                  == "List the documentation topics.", "A tool row leads with the service's description")
        try check(IntegrationsText.rowTitle(description: "  ", title: "Wiki structure", remoteName: "read_wiki_structure") == "Wiki structure",
                  "Without a description a tool row uses its declared title")
        let tidied = IntegrationsText.rowTitle(description: "", title: nil, remoteName: "read_wiki_structure")
        try check(tidied == "Read wiki structure", "A bare name becomes words: \(tidied)")
        try check(IntegrationsText.rowTitle(description: "", title: "", remoteName: "get-file__contents") == "Get file contents", "Dashes and doubled separators collapse")
        for raw in ["read_wiki_structure", "list_notifications", "a_b", "delete_repository"] {
            try check(IntegrationsText.rowTitle(description: "", title: nil, remoteName: raw) != raw, "The raw name \(raw) is never drawn")
        }

        let existing: [String: Any] = ["id": "fixture", "name": "Fixture", "url": "https://fixture.example/mcp", "timeout_seconds": 45.0]
        let loaded = IntegrationsManageSheet.timeoutText(existing)
        try check(loaded == "45", "A saved whole-second timeout loads as plain digits")
        try check(IntegrationsManageSheet.fields(existing).timeout == "45", "The Manage sheet loads the same timeout")
        try check(IntegrationsManageSheet.timeoutText(["timeout_seconds": 12.5]) == "12.5", "A fractional timeout keeps its fraction")
        try check(IntegrationsManageSheet.timeoutText([:]) == nil, "A row without a timeout keeps the default")
        try check(IntegrationsManageSheet.timeoutSeconds("abc") == nil, "An unreadable timeout is refused")
        guard let edited = IntegrationsManageSheet.timeoutSeconds(" 30 ") else {
            throw NativeTaskFixture.Failure.assertion("An edited timeout parses")
        }
        let saved = IntegrationsManageSheet.row(existing, id: "fixture", name: "Fixture", endpoint: "https://fixture.example/mcp", reads: "", acts: "",
                                                scopes: ["focused"], seconds: edited, authentication: .none)
        try check(saved["timeout_seconds"] as? Double == 30, "The edited timeout is what gets saved")
        try check(IntegrationsManageSheet.timeoutText(saved) == "30", "The saved timeout loads back unchanged")
        print("  settings plain words OK (copy, tabs without a server, local address, tool titles, timeout round trip)")
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw NativeTaskFixture.Failure.assertion(message) }
    }
}
