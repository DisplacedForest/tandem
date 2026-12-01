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
        let camel: [(String, String)] = [
            ("GetFileContents", "Get file contents"), ("getFileContents", "Get file contents"), ("listPRs", "List PRs"),
            ("getHTTPStatus", "Get HTTP status"), ("fetchV2Items", "Fetch v2 items"), ("read_wiki_structure", "Read wiki structure"),
            ("GET_FILE_CONTENTS", "Get file contents"), ("HTTP", "HTTP"), ("search", "Search"), ("readPage2", "Read page2"),
        ]
        for (raw, expected) in camel {
            let words = IntegrationsText.words(raw)
            try check(words == expected, "\(raw) becomes \(expected), not \(words)")
        }
        for raw in ["read_wiki_structure", "list_notifications", "a_b", "delete_repository", "getFileContents", "GetFileContents", "listPRs", "getHTTPStatus", "search"] {
            try check(IntegrationsText.rowTitle(description: "", title: nil, remoteName: raw) != raw, "The raw name \(raw) is never drawn")
        }

        let labels = IntegrationsText.rowLabels([
            (id: "a", description: "Reads a page.", title: nil, remoteName: "read_wiki_page"),
            (id: "b", description: "reads a page.", title: nil, remoteName: "readWikiPageRaw"),
            (id: "c", description: "Lists pages.", title: nil, remoteName: "list_pages"),
            (id: "d", description: "", title: nil, remoteName: "ask_question"),
        ])
        try check(labels["a"] == IntegrationsRowLabel(title: "Reads a page.", detail: "Read wiki page"), "A shared description gets the tidied name underneath")
        try check(labels["b"] == IntegrationsRowLabel(title: "reads a page.", detail: "Read wiki page raw"), "Every row sharing the title is told apart")
        try check(labels["c"]?.detail == nil && labels["d"] == IntegrationsRowLabel(title: "Ask question", detail: nil), "Unique titles carry no second line")
        try check(IntegrationsText.accessibleTitle(labels["a"]!) == "Reads a page., Read wiki page"
                  && IntegrationsText.tryLabel(IntegrationsText.accessibleTitle(labels["a"]!)) == "Try, Reads a page., Read wiki page",
                  "The switch and Try speak the second line too")
        try check(IntegrationsText.accessibleTitle(labels["c"]!) == "Lists pages.", "A unique row speaks only its title")

        let range = NativeMCPServerConfiguration.timeoutRange
        let note = IntegrationsText.timeoutUnreadable
        try check(note.contains(IntegrationsText.seconds(range.lowerBound)) && note.contains(IntegrationsText.seconds(range.upperBound)),
                  "The timeout message states the allowed range: \(note)")
        let id = UUID().uuidString.lowercased()
        let address = "https://mcp.deepwiki.com/mcp"
        let existing: [String: Any] = ["id": id, "name": "Fixture", "url": address, "scopes": ["focused"], "timeout_seconds": 15.0]
        try check(NativeMCPServerConfiguration.load(["native_mcp_servers": [existing]]).0.count == 1, "The fixture row is a valid configuration")
        try check(IntegrationsManageSheet.timeoutText(existing) == "15", "A saved whole-second timeout loads as plain digits")
        try check(IntegrationsManageSheet.fields(existing).timeout == "15", "The Manage sheet loads the same timeout")
        try check(IntegrationsManageSheet.timeoutText(["timeout_seconds": 12.5]) == "12.5", "A fractional timeout keeps its fraction")
        try check(IntegrationsManageSheet.timeoutText(["timeout_seconds": Double.infinity]) == nil, "A non-finite saved timeout is not shown")
        try check(IntegrationsManageSheet.timeoutText([:]) == nil, "A row without a timeout keeps the default")
        func saved(_ seconds: Double) -> [String: Any] {
            IntegrationsManageSheet.row(existing, id: id, name: "Fixture", endpoint: address, reads: "", acts: "", scopes: ["focused"], seconds: seconds, authentication: .none)
        }
        let entries = ["5", " 12.5 ", IntegrationsText.seconds(range.lowerBound), IntegrationsText.seconds(range.upperBound), "0", "0.05", "-1", "25", "20.5",
                       "abc", "", "nan", "inf", "-inf", "1e400"]
        for entry in entries {
            let accepted = IntegrationsManageSheet.timeoutSeconds(entry)
            let raw = Double(entry.trimmingCharacters(in: .whitespaces))
            let configAccepts = raw.map { NativeMCPServerConfiguration.load(["native_mcp_servers": [saved($0)]]).0.count == 1 } ?? false
            try check((accepted != nil) == configAccepts, "The sheet and the configuration agree on \"\(entry)\"")
            if let accepted {
                let row = saved(accepted)
                try check(row["timeout_seconds"] as? Double == accepted, "The edited timeout \(entry) is what gets saved")
                try check(IntegrationsManageSheet.timeoutText(row).flatMap(IntegrationsManageSheet.timeoutSeconds) == accepted, "The saved timeout \(entry) loads back unchanged")
            }
        }
        try check(IntegrationsManageSheet.timeoutSeconds("5") == 5 && IntegrationsManageSheet.timeoutSeconds("25") == nil
                  && IntegrationsManageSheet.timeoutSeconds("nan") == nil && IntegrationsManageSheet.timeoutSeconds("inf") == nil,
                  "Valid timeouts pass, out of range and non-finite ones are refused")

        let present: Set<String> = ["/", "/Volumes", "/Volumes/disk"]
        let missing = URL(fileURLWithPath: "/Volumes/disk/.tandem/logs/run.log")
        try check(EngineSection.nearestExisting(missing) { present.contains($0) }.path == "/Volumes/disk", "Finder opens the nearest folder that still exists")
        try check(EngineSection.nearestExisting(URL(fileURLWithPath: "/Volumes")) { present.contains($0) }.path == "/Volumes", "An existing item is shown as is")
        try check(EngineSection.nearestExisting(URL(fileURLWithPath: "/nothing/here")) { _ in false }.path == "/", "With nothing left it stops at the top")
        print("  settings plain words OK (copy, tabs without a server, local address, tool titles and look-alikes, camel case, timeout range, nearest folder)")
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw NativeTaskFixture.Failure.assertion(message) }
    }
}
