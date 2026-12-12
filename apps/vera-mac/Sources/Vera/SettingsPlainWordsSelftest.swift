import Foundation

@MainActor
enum SettingsPlainWordsSelftest {
    static let banned = ["vera", "/users", "~/", "/library", "configuration file", "\u{2014}"]

    static func run() throws {
        let shown = ServicesSettingsCopy.fixed + AboutSettingsCopy.fixed + IdentitySettingsCopy.fixed
            + IntegrationsText.fixed + SettingsTab.allCases.map(\.title)
        for text in shown {
            let lowered = text.lowercased()
            if let word = banned.first(where: { lowered.contains($0) }) {
                throw NativeTaskFixture.Failure.assertion("Settings shows \"\(word)\" in: \(text)")
            }
        }

        try check(SettingsTab.allCases == [.connection, .model, .persona, .memory, .nativeTools, .rules, .image, .search, .identity, .about],
                  "Settings lists the same tabs with or without a server address")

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

        let plistName = "settings.plist"
        let systemError = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError, userInfo: [
            NSLocalizedDescriptionKey: "You don't have permission to save the file \u{201C}\(plistName)\u{201D} in the folder \u{201C}LaunchAgents\u{201D}.",
            NSFilePathErrorKey: "/private/tmp/example/LaunchAgents/" + plistName,
        ])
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

        print("  settings plain words OK (copy, tabs, tool titles and look-alikes, camel case, timeout range, punctuation, twins, plain failures)")
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw NativeTaskFixture.Failure.assertion(message) }
    }
}
