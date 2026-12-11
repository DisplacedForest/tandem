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

        let all = SettingsTab.allCases.filter { $0 != .services && $0 != .plugins }
        try check(SettingsTab.visible(serverConnected: true) == all, "Every tab but Services and Plugins shows while a server address is set")
        let offline = SettingsTab.visible(serverConnected: false)
        try check(offline == all.filter { $0 != .knowledge }, "Knowledge hides without a server, the rest keep their order")
        for connected in [false, true] {
            let shown = SettingsTab.visible(serverConnected: connected)
            try check(!shown.contains(.services) && !shown.contains(.plugins), "Settings never shows the Services or the old Plugins tab")
            try check(SettingsTab.resolved(.services, serverConnected: connected) == .connection, "A link to Services opens Endpoints")
            try check(SettingsTab.resolved(.plugins, serverConnected: connected) == .connection, "A link to the old Plugins tab opens Endpoints")
        }
        try check(SettingsTab.resolved(.knowledge, serverConnected: false) == .connection, "A hidden Knowledge tab falls back to Endpoints")
        try check(SettingsTab.resolved(.knowledge, serverConnected: true) == .knowledge, "Knowledge stays selected while a server is set")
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

        let punctuated: [(String, String)] = [
            ("GET.FILE", "Get file"), ("repo/list", "Repo list"), ("___", IntegrationsText.unnamed), ("", IntegrationsText.unnamed),
            ("a.b", "A b"), ("liste_\u{E9}l\u{E9}ments", "Liste \u{E9}l\u{E9}ments"), ("...", IntegrationsText.unnamed),
        ]
        for (raw, expected) in punctuated {
            let words = IntegrationsText.words(raw)
            try check(words == expected, "\(raw) becomes \(expected), not \(words)")
        }
        for raw in ["GET.FILE", "repo/list", "a.b", "read_file", "readFile", "x-y", "A B", "fetch.v2/items"] {
            try check(IntegrationsText.words(raw) != raw, "A name with a separator or a case change is never drawn as is: \(raw)")
        }

        let twins = IntegrationsText.rowLabels([
            (id: "a", description: "Reads a  file.", title: nil, remoteName: "read_file"),
            (id: "b", description: "reads a file.", title: nil, remoteName: "readFile"),
            (id: "c", description: "Reads a file.", title: nil, remoteName: "list_files"),
        ])
        try check(twins["a"]?.detail == "read_file" && twins["b"]?.detail == "readFile", "Names that tidy alike fall back to the exact name")
        try check(twins["c"]?.detail == "List files", "A row whose tidied name is still unique keeps it")
        let names = ["read_file", "readFile", "ReadFile", "read-file", "READ_FILE", "read.file", "Read file", "readFILE", "read__file", "list_files",
                     "listFiles", "get", "Get", "___", "", "x", "X"]
        let crowd = IntegrationsText.rowLabels(names.enumerated().map { (id: String($0.offset), description: "Same.", title: nil, remoteName: $0.element) })
        for (i, first) in names.enumerated() {
            for (j, second) in names.enumerated() where i < j && first != second {
                let one = crowd[String(i)], two = crowd[String(j)]
                try check(one != two, "\(first) and \(second) are told apart")
                try check(one.map(IntegrationsText.accessibleTitle) != two.map(IntegrationsText.accessibleTitle), "\(first) and \(second) sound different")
            }
        }

        let plistName = EngineManager.label + ".plist"
        let systemError = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError, userInfo: [
            NSLocalizedDescriptionKey: "You don't have permission to save the file \u{201C}\(plistName)\u{201D} in the folder \u{201C}LaunchAgents\u{201D}.",
            NSFilePathErrorKey: "/private/tmp/example/LaunchAgents/" + plistName,
        ])
        let failures: [Error] = [systemError, EngineCommandFailure(tool: "launchctl", status: 5), URLError(.notConnectedToInternet)]
        for error in failures {
            for operation in [EngineFailure.start, .stop, .removeFiles, .deleteData] {
                let shown = EngineManager.shownFailure(error, operation: operation)
                let lowered = shown.lowercased()
                try check(!banned.contains(where: lowered.contains) && !shown.contains("/") && !lowered.contains("launch") && !lowered.contains("plist"),
                          "The Services tab hides the system's wording: \(shown)")
                try check(ServicesSettingsCopy.fixed.contains(shown), "A failure shows one of the plain sentences: \(shown)")
            }
        }
        try check(EngineManager.shownFailure(EngineError("Checksum did not match. Nothing was installed."), operation: .start)
                  == "Checksum did not match. Nothing was installed.", "The app's own wording is kept")
        let recovery = EngineLifecycleError(message: "Recovery needs attention.", detail: systemError.localizedDescription)
        try check(EngineManager.shownFailure(recovery, operation: .start) == "Recovery needs attention.", "A wrapped system error stays out of the message")
        let updateLine = UpdateError.shown(systemError)
        try check(updateLine == UpdateError.installFailed && !banned.contains(where: updateLine.lowercased().contains) && !updateLine.contains("/"),
                  "A failed update shows a plain sentence: \(updateLine)")
        try check(UpdateError.shown(UpdateError("The update download failed")) == "Install failed: The update download failed",
                  "The updater's own wording is kept")
        try check(UpdateError.shown(AppReplacementError("Update archive is truncated")) == "Install failed: Update archive is truncated",
                  "The installer's own wording is kept")
        let saveLine = ServicesSettingsCopy.saveFailure(systemError)
        try check(saveLine == ServicesSettingsCopy.saveFailed && !saveLine.lowercased().contains("plist") && !saveLine.contains("/"),
                  "A failed save shows a plain sentence: \(saveLine)")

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
        print("  settings plain words OK (copy, tabs without a server, local address, tool titles and look-alikes, camel case, timeout range, nearest folder, punctuation, twins, plain failures)")
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw NativeTaskFixture.Failure.assertion(message) }
    }
}
