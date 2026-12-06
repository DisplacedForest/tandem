import Foundation

extension SelfTest {
    @MainActor
    static func runPlainWords() throws {
        try plainWordsWorkPanel()
        try plainWordsRuleRows()
        try plainWordsPlugins()
        print("  plain words OK (ongoing work only lists running, waiting or set aside work, finished work under its own heading, rule rows name tools in plain words and prefer the live name, Plugins named Plugins)")
    }

    @MainActor
    private static func plainWordsWorkPanel() throws {
        let require = NativeTaskFixture.require
        let fixture = OngoingWorkFixture.self
        let here = "plain-words-here"
        let running = try fixture.reference(conversationID: here, title: "Seed trays", state: "running")
        let finished = try fixture.reference(conversationID: here, title: "Plant guide", workerType: "document", state: "completed",
                                             result: fixture.documentResult("Plant guide"))
        let stopped = try fixture.reference(conversationID: here, title: "Old search", state: "canceled")
        let waiting = try fixture.reference(conversationID: here, title: "Needs a choice", state: "needs_decision", decision: fixture.decision)
        let one = OngoingWork.split(OngoingWork.items([finished, running], conversationID: here))
        try require(one.ongoing.map(\.title) == ["Seed trays"] && one.finished.map(\.title) == ["Plant guide"],
                    "With one finished and one running, only the running one is ongoing and the finished one is listed apart")
        let all = OngoingWork.split(OngoingWork.items([finished, running, stopped, waiting], conversationID: here))
        try require(Set(all.ongoing.map(\.title)) == ["Seed trays", "Needs a choice"] && Set(all.finished.map(\.title)) == ["Plant guide", "Old search"],
                    "Waiting work stays ongoing and stopped work moves to the finished list")
        let held = OngoingWorkItem(id: "held", conversationID: here, title: "Set aside", state: "Set aside", glyph: .held, artifact: nil, reference: nil)
        try require(held.isOngoing && !held.isActive, "Set aside work stays in the ongoing list without counting as running")
        try require(all.ongoing.first { $0.title == "Needs a choice" }?.state == "Waiting for you to retry",
                    "Ongoing work that only needs a retry says it is waiting for one")
        try require(OngoingWork.ongoingTitle == "Ongoing work" && OngoingWork.finishedTitle == "Finished or stopped", "Each list has a heading that says what it is")
    }

    private static func plainWordsRuleRows() throws {
        let require = NativeTaskFixture.require
        try require(RuleRows.readsInternal("Call HA-MCP Tool") && RuleRows.readsInternal("call_ha_mcp_tool")
                    && RuleRows.readsInternal("setWidget") && RuleRows.readsInternal("get-state"), "Internal names are recognized")
        try require(!RuleRows.readsInternal("Post to the garden log") && !RuleRows.readsInternal("Turn on a light")
                    && !RuleRows.readsInternal("Search") && !RuleRows.readsInternal("Wi-Fi status") && !RuleRows.readsInternal("Wi-Fi")
                    && !RuleRows.readsInternal("USB-C status") && !RuleRows.readsInternal("Search GitHub") && !RuleRows.readsInternal("iPhone backup")
                    && !RuleRows.readsInternal("YouTube") && !RuleRows.readsInternal("Search iMessage") && !RuleRows.readsInternal("OpenStreetMap")
                    && !RuleRows.readsInternal("Node.js") && !RuleRows.readsInternal("eBay") && !RuleRows.readsInternal("HassTurnOn"),
                    "Plain titles and ordinary product names are left alone")
        try require(RuleRows.readsInternal("get_state") && !RuleRows.readsInternal("Get state"), "Code-style names are caught")
        let twins = RuleRows.toolNames([
            (id: "one", title: RuleRows.plainTool(title: "Search", detail: "Searches.", service: "GitHub"), hints: ["api-prod.example"]),
            (id: "two", title: RuleRows.plainTool(title: "Search", detail: "Searches.", service: "GitHub"), hints: ["api.prod.example"]),
        ])
        let first = RuleRows.sentence(NativeRuleRecord(scope: .everywhere, action: .networkSends, toolID: "one", target: nil, effect: .allow, statement: "Allow: Search",
                                                       origin: .confirmCard, originConversationID: nil, remainingUses: nil, expiresAt: nil, status: .active, createdAt: Date()), tools: twins)
        let second = RuleRows.sentence(NativeRuleRecord(scope: .everywhere, action: .networkSends, toolID: "two", target: nil, effect: .allow, statement: "Allow: Search",
                                                        origin: .confirmCard, originConversationID: nil, remainingUses: nil, expiresAt: nil, status: .active, createdAt: Date()), tools: twins)
        try require(first == "Always allow: Search in GitHub (api-prod.example)" && second == "Always allow: Search in GitHub (api.prod.example)",
                    "Two tools with the same name keep their service and telling labels as written: \(first) | \(second)")
        let service = NativeServiceTool(tool: "Call HA-MCP Tool", service: "Home Assistant",
                                        detail: "Calls a tool on the Home Assistant server by name. Use it for anything the house can do.")
        let named = RuleRows.plainTool(title: service.tool, detail: service.detail, service: service.service)
        try require(named == "Home Assistant (calls a tool on the Home Assistant server by name)",
                    "An internal service title becomes the service and what it does: \(named)")
        try require(RuleRows.plainTool(title: "Turn on a light", detail: "Turns on a light.", service: "Home Assistant") == "Turn on a light in Home Assistant",
                    "A plain service title keeps the existing wording")
        let quotedTitle = "\u{201C}Call HA-MCP Tool\u{201D} in Home Assistant"
        try require(RuleRows.plainTool(title: "Call HA-MCP Tool", detail: "", service: "Home Assistant") == quotedTitle,
                    "With no description an internal-looking title is quoted as the service sent it, with the service")
        try require(RuleRows.plainTool(title: "Call HA-MCP Tool", detail: nil, service: "Home Assistant") == quotedTitle,
                    "With a missing description the title is quoted the same way")
        let leaky = RuleRows.plainTool(title: "Call HA-MCP Tool", detail: "Calls call_ha_mcp_tool.", service: "Home Assistant")
        try require(leaky == quotedTitle && !leaky.contains("_"), "A description that names the raw tool isn't used: \(leaky)")
        for detail in ["Calls callHaMcpTool.", "Calls get-state.", "Runs HA-MCP calls.", "Calls (call_ha_mcp_tool) by name."] {
            let shown = RuleRows.plainTool(title: "Call HA-MCP Tool", detail: detail, service: "Home Assistant")
            try require(shown == quotedTitle, "A description holding a selector anywhere isn't used: \(detail) -> \(shown)")
        }
        try require(!quotedTitle.contains("HA MCP"), "The service's title is never respelled into words it didn't send")
        try require(RuleRows.readable("setWidget in Home Assistant") == "set widget in Home Assistant"
                    && RuleRows.readable("post_update in Synthetic tracker") == "post update in Synthetic tracker"
                    && RuleRows.readable("Search GitHub in Code") == "Search GitHub in Code"
                    && RuleRows.readable("Call HA-MCP Tool") == "Call HA MCP Tool", "A saved name is made readable word by word, leaving ordinary words alone")
        for title in ["Call get-state", "Call getState", "Run call_service now"] {
            let tool = NativeServiceTool(tool: title, service: "Home Assistant", detail: "Reads the state of a device.")
            let label = RuleRows.plainTool(title: tool.tool, detail: tool.detail, service: tool.service)
            var embedded = RulePlaces()
            embedded.chats["plain-words-chat"] = "Evening lights"
            embedded.services["mcp-embedded"] = tool
            embedded.tools["mcp-embedded"] = label
            let rule = NativeRuleRecord(scope: .conversation("plain-words-chat"), action: .serviceChanges, toolID: "mcp-embedded", target: nil, effect: .allow,
                                        statement: "Always allow: \(title) in Home Assistant", origin: .confirmCard, originConversationID: nil,
                                        remainingUses: nil, expiresAt: nil, status: .active, createdAt: Date())
            let line = RuleRows.sentence(rule, tools: embedded.tools)
            let asked = RuleRows.confirm(rule, places: embedded)
            try require(line == "Always allow Home Assistant (reads the state of a device)" && asked?.question == "Allow everything this tool can do in Home Assistant without asking?"
                        && asked.map { !($0.question + $0.quotes.map(\.title).joined()).contains(title) } == true,
                        "A title with a selector inside is replaced in the row and its widening question: \(title) -> \(line)")
        }
        let savedSelector = NativeRuleRecord(scope: .everywhere, action: .serviceChanges, toolID: "mcp-gone", target: nil, effect: .allow,
                                             statement: "Always allow: setWidget in Home Assistant", origin: .confirmCard, originConversationID: nil,
                                             remainingUses: nil, expiresAt: nil, status: .active, createdAt: Date())
        let savedLine = RuleRows.sentence(savedSelector, tools: [:])
        try require(!savedLine.contains("setWidget") && savedLine.contains("\u{201C}set widget\u{201D} in Home Assistant"), "A saved raw name is quoted in readable words: \(savedLine)")
        try require(RuleRows.plainTool(title: "OpenStreetMap", detail: "Looks up places.", service: "Maps") == "OpenStreetMap in Maps",
                    "A product name stays as written")
        try require(RuleRows.plainTool(title: "call_ha_mcp_tool", detail: "Calls a Home Assistant tool.", service: nil) == "calls a Home Assistant tool",
                    "A tool file with an internal title uses what it does")
        try require(RuleRows.plainTool(title: "call_ha_mcp_tool", detail: nil, service: nil) == "\u{201C}call ha mcp tool\u{201D}", "With nothing else a raw name is quoted in readable words")
        try require(RuleRows.plainTool(title: "Set_Widget", detail: nil, service: "Hub", titled: true) == "\u{201C}Set_Widget\u{201D} in Hub"
                    && RuleRows.plainTool(title: "Set_Widget", detail: nil, service: "Hub") == "\u{201C}Set Widget\u{201D} in Hub",
                    "A title the service sent is quoted exactly, and only a bare raw name is made readable")
        let nested = NativeRuleRecord(scope: .everywhere, action: .serviceChanges, toolID: "mcp-nested", target: nil, effect: .allow,
                                      statement: "Always allow: set_widget in Tools in Studio", origin: .confirmCard, originConversationID: nil,
                                      remainingUses: nil, expiresAt: nil, status: .active, createdAt: Date())
        var setUp = RulePlaces()
        setUp.serviceNames = ["0a1b2c3d-0000-4000-8000-0000000000aa": "Tools in Studio", "0a1b2c3d-0000-4000-8000-0000000000bb": "Studio"]
        var taggedNested = nested
        taggedNested.target = NativeRuleTarget.make(.service, "0a1b2c3d-0000-4000-8000-0000000000aa:binding")
        try require(setUp.serviceNames(for: taggedNested) == ["Tools in Studio"]
                    && RuleRows.sentence(taggedNested, tools: [:], services: setUp.serviceNames(for: taggedNested)) == "Always allow \u{201C}set widget\u{201D} in Tools in Studio",
                    "A tagged rule is matched only against its own set-up service")
        var removedNested = nested
        removedNested.target = NativeRuleTarget.make(.service, "0a1b2c3d-0000-4000-8000-0000000000cc:binding")
        setUp.serviceNames.removeValue(forKey: "0a1b2c3d-0000-4000-8000-0000000000aa")
        setUp.serviceIDs = ["0a1b2c3d-0000-4000-8000-0000000000bb"]
        let removedNote = RuleRows.row(removedNested, places: setUp, now: Date(), calendar: .current).note?.plain(name: nil) ?? ""
        try require(setUp.serviceNames(for: removedNested).isEmpty && !removedNote.contains("Studio is no longer here") && removedNote.hasPrefix("Its service is no longer here"),
                    "A removed service is never reported as one that is still set up: \(removedNote)")
        var never = taggedNested
        never.effect = .forbid
        never.scope = .conversation("plain-words-chat")
        var neverPlaces = RulePlaces()
        neverPlaces.chats["plain-words-chat"] = "Evening lights"
        neverPlaces.serviceNames = ["0a1b2c3d-0000-4000-8000-0000000000aa": "Tools in Studio"]
        neverPlaces.serviceIDs = ["0a1b2c3d-0000-4000-8000-0000000000aa"]
        let neverRow = RuleRows.row(never, places: neverPlaces, now: Date(), calendar: .current)
        try require(neverRow.widenQuestion == "Never allow \u{201C}set widget\u{201D} in Tools in Studio, everywhere?",
                    "Apply everywhere asks with the same service name as the row: \(String(describing: neverRow.widenQuestion))")
        try require(RuleRows.sentence(nested, tools: [:], services: ["Tools in Studio"]) == "Always allow \u{201C}set widget\u{201D} in Tools in Studio",
                    "A set-up service whose name holds the word in is matched whole: \(RuleRows.sentence(nested, tools: [:], services: ["Tools in Studio"]))")
        let quotedTool = NativeRuleRecord(scope: .everywhere, action: .otherChanges, toolID: "tool-quoted", target: nil, effect: .allow,
                                          statement: "Always allow: Call HA-MCP Tool", origin: .confirmCard, originConversationID: nil,
                                          remainingUses: nil, expiresAt: nil, status: .active, createdAt: Date())
        try require(RuleRows.sentence(quotedTool, tools: ["tool-quoted": "\u{201C}Call HA-MCP Tool\u{201D}"]) == "Always allow \u{201C}Call HA-MCP Tool\u{201D}"
                    && RuleRows.sentence(quotedTool, tools: [:]) == "Always allow \u{201C}Call HA-MCP Tool\u{201D}",
                    "A quoted tool name follows the lead with no colon, live or saved")
        try require(RuleRows.doesWhat("API key check. Second sentence.") == "API key check", "An acronym at the start keeps its case")

        let now = Date()
        let record = NativeRuleRecord(scope: .everywhere, action: .serviceChanges, toolID: "mcp-ha-call", target: nil, effect: .allow,
                                      statement: "Always allow: Call HA-MCP Tool", origin: .confirmCard, originConversationID: nil,
                                      remainingUses: nil, expiresAt: nil, status: .active, createdAt: now)
        var places = RulePlaces()
        places.tools = ["mcp-ha-call": named]
        let live = RuleRows.sentence(record, tools: places.tools)
        try require(live == "Always allow Home Assistant (calls a tool on the Home Assistant server by name)" && !live.contains("HA-MCP"),
                    "The rule row shows the service and a plain description, not the raw title: \(live)")
        let gone = RuleRows.sentence(record, tools: [:])
        try require(gone == "Always allow \u{201C}Call HA-MCP Tool\u{201D}", "Without the live tool the saved title is quoted as it was sent: \(gone)")
        let savedWithService = NativeRuleRecord(scope: .everywhere, action: .serviceChanges, toolID: "mcp-ha-call", target: nil, effect: .allow,
                                                statement: "Always allow: Call HA-MCP Tool in Home Assistant", origin: .confirmCard, originConversationID: nil,
                                                remainingUses: nil, expiresAt: nil, status: .active, createdAt: now)
        try require(RuleRows.sentence(savedWithService, tools: [:]) == "Always allow " + quotedTitle,
                    "A saved rule keeps its quoted title and its service when the tool isn't live")
        var removed = RulePlaces()
        let removedRow = RuleRows.row(savedWithService, places: removed, now: now, calendar: .current)
        try require(removedRow.line.plain(name: nil) == "Always allow \(quotedTitle), everywhere"
                    && removedRow.note?.plain(name: nil).hasPrefix("Home Assistant is no longer here") == true,
                    "A removed service's rule keeps the quoted name and says the service is no longer here: \(removedRow.line.plain(name: nil)) | \(String(describing: removedRow.note?.plain(name: nil)))")
        removed.serviceToolIDs = ["mcp-ha-call"]
        removed.serviceIDs = ["5c6f2b1e-7a0d-4c8e-9a51-2f3b7d9e1c40"]
        try require(RuleRows.row(savedWithService, places: removed, now: now, calendar: .current).note.map { !$0.plain(name: nil).contains("no longer here") } ?? true,
                    "A configured service that isn't connected right now is not called gone")
        var unlisted = RulePlaces()
        unlisted.serviceIDs = ["0a1b2c3d-0000-4000-8000-000000000001"]
        try require(RuleRows.row(savedWithService, places: unlisted, now: now, calendar: .current).note.map { !$0.plain(name: nil).contains("no longer here") } ?? true,
                    "An untagged rule isn't called gone while any service is set up, even one that no longer lists its tool")
        var tagged = savedWithService
        tagged.target = NativeRuleTarget.make(.service, "9d2e4f61-3b8a-4f0c-b7d2-6a1c5e8f0b93:binding")
        try require(RuleRows.row(tagged, places: unlisted, now: now, calendar: .current).note?.plain(name: nil).hasPrefix("Home Assistant is no longer here") == true,
                    "A rule tagged with a service that isn't configured is called gone")
        try require(RuleRows.row(savedWithService, places: places, now: now, calendar: .current).note.map { !$0.plain(name: nil).contains("no longer here") } ?? true,
                    "A live tool's rule has no gone note")
        var widen = record
        widen.scope = .conversation("plain-words-chat")
        var servicePlaces = RulePlaces()
        servicePlaces.chats["plain-words-chat"] = "Evening lights"
        servicePlaces.services["mcp-ha-call"] = service
        servicePlaces.tools["mcp-ha-call"] = named
        let confirm = RuleRows.confirm(widen, places: servicePlaces)
        try require(confirm?.question == "Allow everything this tool can do in Home Assistant without asking?"
                    && confirm?.quotes.first?.title == "What Home Assistant says it does"
                    && confirm.map { !($0.question + $0.quotes.map(\.title).joined()).contains("HA-MCP") } == true,
                    "Applying the rule everywhere asks in plain words: \(String(describing: confirm?.question))")
        let plainService = NativeServiceTool(tool: "post_update", service: "Synthetic tracker", detail: "Posts an update.")
        servicePlaces.services["mcp-ha-call"] = NativeServiceTool(tool: "Post an update", service: "Synthetic tracker", detail: "Posts an update.")
        try require(RuleRows.confirm(widen, places: servicePlaces)?.question == "Allow everything Post an update can do in Synthetic tracker without asking?",
                    "A plain tool name keeps the existing question")
        _ = plainService
        let plainRecord = NativeRuleRecord(scope: .everywhere, action: .networkSends, toolID: "garden-log", target: nil, effect: .allow,
                                           statement: "Allow: Post to the garden log", origin: .confirmCard, originConversationID: nil,
                                           remainingUses: nil, expiresAt: nil, status: .active, createdAt: now)
        try require(RuleRows.sentence(plainRecord, tools: ["garden-log": "Post to the garden log"]) == "Always allow: Post to the garden log",
                    "A plain tool reads as before")
    }

    private static func plainWordsPlugins() throws {
        let require = NativeTaskFixture.require
        try require(SettingsToolsCopy.services == "Connected services are managed under Plugins." && SettingsToolsCopy.openIntegrations == "Open Plugins",
                    "The Tools tab sends people to Plugins")
        try require(AppSection.integrations.title == "Plugins", "The section is called Plugins")
    }
}
