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
        try require(OngoingWork.ongoingTitle == "Ongoing work" && OngoingWork.finishedTitle == "Finished or stopped", "Each list has a heading that says what it is")
    }

    private static func plainWordsRuleRows() throws {
        let require = NativeTaskFixture.require
        try require(RuleRows.readsInternal("Call HA-MCP Tool") && RuleRows.readsInternal("call_ha_mcp_tool")
                    && RuleRows.readsInternal("HassTurnOn") && RuleRows.readsInternal("get-state"), "Internal names are recognized")
        try require(!RuleRows.readsInternal("Post to the garden log") && !RuleRows.readsInternal("Turn on a light")
                    && !RuleRows.readsInternal("Search") && !RuleRows.readsInternal("Wi-Fi status"), "Plain titles are left alone")
        let service = NativeServiceTool(tool: "Call HA-MCP Tool", service: "Home Assistant",
                                        detail: "Calls a tool on the Home Assistant server by name. Use it for anything the house can do.")
        let named = RuleRows.plainTool(title: service.tool, detail: service.detail, service: service.service)
        try require(named == "Home Assistant (calls a tool on the Home Assistant server by name)",
                    "An internal service title becomes the service and what it does: \(named)")
        try require(RuleRows.plainTool(title: "Turn on a light", detail: "Turns on a light.", service: "Home Assistant") == "Turn on a light in Home Assistant",
                    "A plain service title keeps the existing wording")
        try require(RuleRows.plainTool(title: "Call HA-MCP Tool", detail: "", service: "Home Assistant") == "an action in Home Assistant",
                    "With no description the service is still named")
        try require(RuleRows.plainTool(title: "call_ha_mcp_tool", detail: "Calls a Home Assistant tool.", service: nil) == "calls a Home Assistant tool",
                    "A tool file with an internal title uses what it does")
        try require(RuleRows.plainTool(title: "call_ha_mcp_tool", detail: nil, service: nil) == "call ha mcp tool", "With nothing else the name is made readable")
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
        try require(gone == "Always allow Call HA MCP Tool" && !gone.contains("HA-MCP"), "Without the live tool the saved name is made readable: \(gone)")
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
