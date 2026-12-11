import Foundation

extension NativeMCPAuthority {
    nonisolated func offeredName(_ id: String, scope: String = "focused") -> String {
        definitions(scope: scope).first { $0.id == id }?.name ?? id
    }
}

@MainActor
enum NativeToolNamesSelftest {
    static let require = NativeTaskFixture.require
    static let wrong = "mcp_802d2103c3903a2a9c8"
    static let said = "anything odd in home assistant today?"
    static let answer = "The Bedroom Light is showing as unavailable, so it looks offline."
    static let updateText = "No exposed entities found in domain(s): update"
    static let writtenCall = "<tool_call>\n<function=home_assistant__GetLiveContext>\n</function>\n</tool_call>"

    static func run() async throws {
        try names()
        try await authorityNames()
        try resolution()
        try await loopFindsTheTool()
        try await loopAsksAgain()
        try await loopEndsQuietly()
        try await loopKeepsCutOffAnswer()
        try await loopAsksPlainlyAfterEmptyRound()
        try await retry()
        try rows()
        try await savedState()
        print("  connected tool names OK (names, authority, resolution, loop, retry, rows, saved state)")
    }

    static func valid(_ name: String) -> Bool {
        !name.isEmpty && name.count <= NativeToolNames.maximumLength
            && name.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "_") }
    }

    static func names() throws {
        let home = NativeToolNames.offered(service: "Home Assistant", tool: "GetLiveContext")
        try require(home == "home_assistant__GetLiveContext", "A connected tool is offered as its service and tool names joined: \(home)")
        try require(valid(home) && home.contains("home_assistant") && home.contains("GetLiveContext"),
                    "An offered name holds only letters, digits and underscores and names both the service and the tool")
        let long = (String(repeating: "Service ", count: 20), String(repeating: "VeryLongToolName", count: 10))
        let odd: [(String, String)] = [("", ""), ("   ", "???"), ("Caf\u{E9} \u{1F3E0}", "t\u{FC}r \u{F6}ffnen"), ("a.b/c", "x y-z"), long]
        for (service, tool) in odd {
            let made = NativeToolNames.offered(service: service, tool: tool)
            try require(valid(made), "Odd service and tool names still make a valid name of at most 64 characters: \(made)")
        }
        try require(NativeToolNames.offered(service: long.0, tool: long.1).count == NativeToolNames.maximumLength,
                    "A very long service and tool name is cut to exactly 64 characters")

        let distinct = NativeToolNames.unique([(id: "mcp_aaa111", name: "one__look"), (id: "mcp_bbb222", name: "two__look")])
        try require(distinct == ["mcp_aaa111": "one__look", "mcp_bbb222": "two__look"], "Distinct names are left alone")
        let first = "mcp_" + String(repeating: "a", count: 34) + "123456"
        let second = "mcp_" + String(repeating: "b", count: 34) + "654321"
        let full = String(NativeToolNames.offered(service: long.0, tool: long.1))
        for name in [home, full] {
            let tools: [(id: String, name: String)] = [(id: first, name: name), (id: second, name: name)]
            let made = NativeToolNames.unique(tools)
            let one = made[first] ?? "", other = made[second] ?? ""
            try require(one != other && valid(one) && valid(other), "Two tools offered under the same name get two different valid names: \(one) \(other)")
            try require(NativeToolNames.unique(Array(tools.reversed())) == made, "The names two tools get do not depend on their order")
        }
        let cased = NativeToolNames.unique([(id: first, name: "svc__Look"), (id: second, name: "svc__look")])
        try require(NativeToolNames.key(cased[first] ?? "") != NativeToolNames.key(cased[second] ?? ""),
                    "Names that differ only in case are made distinct too")
    }

    static func secondHome() throws -> (NativeMCPServerConfiguration, [NativeMCPDiscoveredTool]) {
        typealias H = NativeToolEvalHomeAssistant
        let tools = H.tools.filter { [H.liveContextName, "HassTurnOn"].contains($0.name) }
        let server = try NativeMCPServerConfiguration(id: "4f2a9c61-7d3e-4b8a-9e15-6c0d2b7a8f43", name: H.name, endpoint: URL(string: "https://second-home.test/mcp")!,
                                                      readTools: [H.liveContextName], actTools: ["HassTurnOn"], scopes: ["focused"])
        return (server, tools)
    }

    static func authorityNames() async throws {
        typealias H = NativeToolEvalHomeAssistant
        guard let home = H.configuration else { throw NativeTaskFixture.Failure.assertion("The stand-in service is configured") }
        let (other, otherTools) = try secondHome()
        try require(otherTools.count == 2, "The second stand-in has the live context read and one change")
        let homeConnection = NativeToolEvalHomeConnection(tools: H.tools)
        let otherConnection = NativeToolEvalHomeConnection(tools: otherTools)
        let enabled = H.enabledIDs.union(otherTools.map { other.toolID($0.name) })
        let manager = NativeMCPManager(servers: [home, other], enabled: enabled,
                                       factory: { server in server.id == other.id ? otherConnection : homeConnection })
        await manager.connect(home.id)
        await manager.connect(other.id)
        try require(manager.servers.count == 2 && manager.servers.allSatisfy(\.connected), "Both stand-in services connect")

        let offered = manager.authority.definitions(scope: "focused")
        let expected = Set(H.tools.map { home.toolID($0.name) } + otherTools.map { other.toolID($0.name) })
        try require(offered.count == H.tools.count + otherTools.count && Set(offered.map(\.id)) == expected,
                    "Every tool of both services is offered under its unchanged id")
        try require(offered.allSatisfy { valid($0.name) && !$0.name.hasPrefix("mcp_") }, "Every offered name is readable: \(offered.map(\.name))")
        try require(Set(offered.map(\.name)).count == offered.count, "No two offered tools share a name: \(offered.map(\.name))")
        for definition in offered {
            let remote = definition.title.components(separatedBy: ": ").dropFirst().joined(separator: ": ")
            try require(definition.id.hasPrefix("mcp_") && [home.toolID(remote), other.toolID(remote)].contains(definition.id),
                        "A tool's id is still the service's id for its remote name: \(definition.title)")
        }
        let homeLive = manager.authority.offeredName(home.toolID(H.liveContextName))
        let otherLive = manager.authority.offeredName(other.toolID(H.liveContextName))
        try require(homeLive != otherLive && homeLive.hasPrefix("home_assistant__GetLiveContext_") && otherLive.hasPrefix("home_assistant__GetLiveContext_"),
                    "The same tool on two services with the same name gets two names that still read as that tool: \(homeLive) \(otherLive)")
        try require(manager.authority.offeredName(home.toolID(H.dateTimeName)) == "home_assistant__GetDateTime",
                    "A tool whose name no other tool shares keeps its plain name")
        try require(manager.authority.definitions(scope: "focused").map(\.name) == offered.map(\.name), "Asking again gives the same names")
        try require(NativeToolNames.resolved("GetLiveContext", among: offered.map(\.name)) == "GetLiveContext",
                    "A bare tool name both services have stays unresolved")
        try require(NativeToolNames.resolved(homeLive.uppercased(), among: offered.map(\.name)) == homeLive,
                    "A differently cased copy of one of the two names finds that one")

        let unreadable = manager.authority.definitions(scope: "focused", readable: false)
        try require(unreadable.count == offered.count && unreadable.allSatisfy { $0.name == $0.id },
                    "The handed-off work catalog keeps offering each tool under its id")
        await manager.disconnect(home.id)
        await manager.disconnect(other.id)
    }

    static func resolution() throws {
        let live = NativeToolNames.offered(service: "Home Assistant", tool: "GetLiveContext")
        let time = NativeToolNames.offered(service: "Home Assistant", tool: "GetDateTime")
        let lamp = NativeToolNames.offered(service: "Lamp house", tool: "list_devices")
        let offered = [live, time, lamp, "web_search"]
        let found: [(String, String)] = [
            (live, live), ("web_search", "web_search"), ("HOME_ASSISTANT__getlivecontext", live), ("home-assistant.GetLiveContext", live),
            ("home_assistant__GetLive", live), ("GetLiveContext", live), ("get_live_context", live), ("list_devices", lamp), ("lamp house list", lamp),
        ]
        for (asked, wanted) in found {
            let got = NativeToolNames.resolved(asked, among: offered)
            try require(got == wanted, "A miscopied name that matches one offered tool finds it: \(asked) gave \(got)")
        }
        let twice = offered + [NativeToolNames.offered(service: "Office hub", tool: "GetLiveContext")]
        let kept: [(String, [String])] = [
            ("home_assistant", offered), ("home_assistant__Get", offered), ("GetLiveContext", twice), ("ab", offered), ("Get", offered),
            (wrong, offered), ("", offered), ("LiveContext", offered), ("search", offered),
        ]
        for (asked, among) in kept {
            let got = NativeToolNames.resolved(asked, among: among)
            try require(got == asked, "A name that matches no offered tool, or more than one, is left as sent: \(asked) gave \(got)")
        }

        try require(NativeToolNames.resolved("LiveContext", among: offered) == "LiveContext",
                    "Part of a tool's name does not find the tool")
        try require(NativeToolNames.resolved("search", among: offered) == "search", "A bare tail never resolves to a built-in tool")
        try require(NativeToolNames.resolved("web_sea", among: offered) == "web_sea" && NativeToolNames.resolved("shelf_c", among: ["shelf_lookup", "shelf_count"]) == "shelf_c",
                    "The start of a built-in tool's name never resolves to that tool")
        try require(NativeToolNames.resolved("Web-Search", among: offered) == "web_search", "A built-in tool resolves only on its whole name, ignoring case and punctuation")
        try require(NativeToolNames.resolved("search", among: ["library__search", "search__refresh_index"]) == "search",
                    "A name that is one tool's bare name and the start of another's resolves to neither")
        try require(NativeToolNames.resolved("ls", among: ["files__ls", "web_search"]) == "files__ls", "A short whole bare tool name resolves")
        for blank in ["", "  ", "--.__", "?!"] {
            try require(NativeToolNames.resolved(blank, among: offered + ["files__ls"]) == blank, "An empty or punctuation-only name does not resolve: \(blank)")
        }
        let calls = [
            NativeChatToolCall(id: "c1", name: "GetLiveContext", arguments: "{\"domain\":[\"light\"]}"),
            NativeChatToolCall(id: "c2", name: lamp, arguments: "{}"),
            NativeChatToolCall(id: "c3", name: wrong, arguments: "{\"x\":1}"),
        ]
        let snapshot = NativeChatStreamSnapshot(content: "Looking.", toolCalls: calls, finishReason: "tool_calls")
        let fixed = NativeToolNames.resolved(snapshot, among: offered)
        try require(fixed.toolCalls.map(\.name) == [live, lamp, wrong] && fixed.toolCalls.map(\.id) == calls.map(\.id)
                    && fixed.toolCalls.map(\.arguments) == calls.map(\.arguments) && fixed.content == snapshot.content
                    && fixed.finishReason == snapshot.finishReason,
                    "Only the miscopied names in a reply change, and ids, arguments and text are kept: \(fixed.toolCalls.map(\.name))")
        let clean = NativeChatStreamSnapshot(content: "", toolCalls: [calls[1]], finishReason: "tool_calls")
        try require(NativeToolNames.resolved(clean, among: offered) == clean, "A reply whose names are all offered is unchanged")
    }

    static func step(_ calls: [(String, String, String)]) -> [NativeChatStreamSnapshot] {
        [NativeChatStreamSnapshot(content: "", toolCalls: calls.map { NativeChatToolCall(id: $0.0, name: $0.1, arguments: $0.2) }, finishReason: "tool_calls")]
    }

    static func say(_ text: String) -> [NativeChatStreamSnapshot] {
        [NativeChatStreamSnapshot(content: text, toolCalls: [], finishReason: "stop")]
    }

    static func connected() async throws -> (NativeMCPManager, NativeToolEvalHomeConnection) {
        let connection = NativeToolEvalHomeConnection(tools: NativeToolEvalHomeAssistant.tools)
        guard let manager = await NativeToolEvalHomeAssistant.connected(connection) else {
            throw NativeTaskFixture.Failure.assertion("The stand-in service connects")
        }
        return (manager, connection)
    }

    static func loop(_ manager: NativeMCPManager, _ rounds: [[NativeChatStreamSnapshot]]) async throws
        -> (snapshot: NativeToolTurnSnapshot, transport: ScriptedNativeToolTransport) {
        let definitions = manager.authority.definitions(scope: "focused")
        let transport = ScriptedNativeToolTransport(rounds: rounds)
        let loop = NativeToolLoop(transport: transport, registry: NativeToolRegistry(definitions: definitions))
        var last: NativeToolTurnSnapshot?
        for try await snapshot in loop.stream(messages: [NativeChatMessage(role: "user", content: said)], model: "local-model",
                                              enabledToolIDs: Set(definitions.map(\.id))) {
            last = snapshot
        }
        guard let last else { throw NativeTaskFixture.Failure.assertion("The turn ends with a reply") }
        return (last, transport)
    }

    static func loopFindsTheTool() async throws {
        typealias H = NativeToolEvalHomeAssistant
        let (manager, connection) = try await connected()
        let liveName = manager.authority.offeredName(H.liveContextID)
        let offID = H.id("HassTurnOff")
        let offName = manager.authority.offeredName(offID)
        try require(liveName == "home_assistant__GetLiveContext" && offName == "home_assistant__HassTurnOff", "The stand-in's tools are offered under readable names")
        let (final, transport) = try await loop(manager, [
            step([("d1-read", "GetLiveContext", "{}"), ("d1-change", offName, "{\"name\":\"Porch Light\"}")]),
            say(answer),
        ])
        try require(final.content == answer && !final.isPartial, "A turn whose miscopied name found its tool ends with the model's answer: \(final.content)")
        guard let read = final.activities.first(where: { $0.id == "d1-read" }), let change = final.activities.first(where: { $0.id == "d1-change" }) else {
            throw NativeTaskFixture.Failure.assertion("Both calls have a row")
        }
        try require(read.toolID == H.liveContextID && read.name == liveName && read.title == H.name + ": " + H.liveContextName
                    && read.state == .succeeded && read.result?.contains("Live Context") == true,
                    "A miscopied name that matches one tool runs that tool under its real id and title: \(read.toolID) \(read.title)")
        try require(connection.count(H.liveContextName) == 1, "The read reached the service once")
        try require(read.reads == true && change.reads == nil && change.toolID == offID,
                    "A connected service's read is marked as a read and its change is not")
        try require(transport.histories.count == 2, "No correction round was needed: \(transport.histories.count) requests")
        let second = transport.histories.last ?? []
        try require(second.flatMap(\.toolCalls).map(\.name) == [liveName, offName], "The history carries the resolved names")
        try require(second.filter { $0.role == "tool" }.allSatisfy { !$0.content.contains(NativeToolCallFault.unknownTool.rawValue) && !$0.content.contains(NativeToolRepair.choose) },
                    "No correction was sent for a name that resolved")
        try require(NativeTurnSafety.canReplay(read) && !NativeTurnSafety.canReplay(change), "Retry is allowed after the read and not after the change")
    }

    static func deadEnd(_ manager: NativeMCPManager, ending: String, update: Bool,
                        first: [NativeChatStreamSnapshot]? = nil) async throws
        -> (snapshot: NativeToolTurnSnapshot, transport: ScriptedNativeToolTransport) {
        let liveName = manager.authority.offeredName(NativeToolEvalHomeAssistant.liveContextID)
        var middle = [("e-wrong-2", wrong, "{}")]
        if update { middle.insert(("e-update", liveName, "{\"domain\":[\"update\"]}"), at: 0) }
        return try await loop(manager, [
            step([("e-read", liveName, "{}"), ("e-wrong-1", wrong, "{}")]),
            step(middle),
            step([("e-wrong-3", wrong, "{}")]),
            first ?? say(writtenCall),
            say(ending),
        ])
    }

    static func asksWithoutTools(_ transport: ScriptedNativeToolTransport) -> [[NativeChatMessage]] {
        transport.histories.enumerated().filter { transport.schemas.indices.contains($0.offset) && transport.schemas[$0.offset].isEmpty }.map(\.element)
    }

    static func asksPlainly(_ messages: [NativeChatMessage]) -> Bool {
        messages.last?.role == "user" && messages.last?.content == NativeToolLoop.plainAnswerInstruction
            && messages.filter { $0.content.contains(NativeToolLoop.plainAnswerInstruction) }.count == 1
    }

    static func opensClosedTurn(_ messages: [NativeChatMessage]) -> Bool {
        (messages.first?.content.contains(NativeToolLoop.wrapUpInstruction) ?? false)
            && !(messages.first?.content.contains(NativeToolLoop.plainAnswerInstruction) ?? true)
    }

    static func neverKept(_ final: NativeToolTurnSnapshot) -> Bool {
        !final.content.contains(NativeToolLoop.plainAnswerInstruction)
            && !final.activities.contains { ($0.result ?? "").contains(NativeToolLoop.plainAnswerInstruction) }
    }

    static let cutOff = "The Bedroom Light is showing as unavailable, so it looks offline, and"

    static func loopKeepsCutOffAnswer() async throws {
        let (manager, _) = try await connected()
        let (final, transport) = try await deadEnd(manager, ending: writtenCall, update: false,
                                                   first: [NativeChatStreamSnapshot(content: cutOff, toolCalls: [], finishReason: "length")])
        try unknownRows(final)
        let asks = asksWithoutTools(transport)
        try require(asks.count == 2, "A cut-off last answer is asked for once more")
        try require(asks.allSatisfy(opensClosedTurn) && !asksPlainly(asks[0]) && asksPlainly(asks[1]),
                    "Only the second last request ends with the plain-answer message, and the opening instruction is unchanged")
        try require(neverKept(final), "The plain-answer message is not kept in the reply")
        try require(final.isPartial && final.content.contains(cutOff) && !final.content.contains("<tool_call>"),
                    "When the second last answer is only a written-out tool call, the reply keeps the cut-off first answer: \(final.content)")
    }

    static func emptyRound(_ ending: String) async throws -> (snapshot: NativeToolTurnSnapshot, transport: ScriptedNativeToolTransport) {
        let (manager, _) = try await connected()
        let liveName = manager.authority.offeredName(NativeToolEvalHomeAssistant.liveContextID)
        return try await loop(manager, [
            step([("p-read", liveName, "{}")]),
            say(writtenCall),
            say(ending),
        ])
    }

    static func loopAsksPlainlyAfterEmptyRound() async throws {
        let (answered, transport) = try await emptyRound(answer)
        let plain = asksWithoutTools(transport)
        try require(transport.schemas.count == 3 && plain.count == 1 && asksPlainly(plain[0]) && opensClosedTurn(plain[0]),
                    "A round that comes back empty after a tool ran gets exactly one request without tools asking for a plain answer: \(transport.schemas.map(\.count))")
        try require(answered.content == answer && !answered.isPartial && neverKept(answered), "That request's answer is the reply: \(answered.content)")

        let (quiet, quietTransport) = try await emptyRound(writtenCall)
        try require(quietTransport.schemas.count == 3 && asksWithoutTools(quietTransport).count == 1 && asksPlainly(asksWithoutTools(quietTransport)[0]) && neverKept(quiet),
                    "When the plain request also comes back empty it is not asked again: \(quietTransport.schemas.map(\.count))")
        try require(quiet.isPartial && quiet.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && !quiet.content.contains(NativeToolLoop.unfinishedLead) && !quiet.content.contains("<tool_call>"),
                    "An ordinary chat that never gets an answer ends unfinished with no sentence the app wrote: \(quiet.content)")
        try require(quiet.activities.first { $0.id == "p-read" }.map { $0.state == .succeeded && $0.result?.contains("Live Context") == true } == true,
                    "The read keeps its result on its row")
    }

    static func unknownRows(_ final: NativeToolTurnSnapshot) throws {
        let rows = final.activities.filter { $0.id.hasPrefix("e-wrong") }
        try require(rows.count == 3 && rows.allSatisfy { $0.title == NativeToolRepair.unknownStep && $0.title != wrong && $0.state == .failed },
                    "A call to a name that was never offered shows as a step that isn't available, never the raw name: \(rows.map(\.title))")
        try require(rows.allSatisfy { NativeToolActivityChip.activityLabel($0) == NativeToolRepair.unknownStep },
                    "The row label for a name that was never offered is the plain step wording")
        try require(rows.allSatisfy { $0.reads == nil } && !rows.contains { NativeTurnSafety.canReplay($0) },
                    "A call to a name that was never offered is not marked as a read")
    }

    static func loopAsksAgain() async throws {
        let (manager, _) = try await connected()
        let liveName = manager.authority.offeredName(NativeToolEvalHomeAssistant.liveContextID)
        try require(NativeStrayCall.removed(writtenCall).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    "A tool call written out as text is stripped to nothing")
        let (final, transport) = try await deadEnd(manager, ending: answer, update: false)
        try unknownRows(final)
        try require(transport.schemas.count == 5 && transport.schemas.filter(\.isEmpty).count == 2,
                    "After tool use closes, a last answer that is only a written-out tool call is asked for once more: \(transport.schemas.map(\.count))")
        try require(final.content == answer && !final.isPartial, "The second last answer is the reply: \(final.content)")
        let asks = asksWithoutTools(transport)
        try require(asks.count == 2 && asks.allSatisfy(opensClosedTurn) && !asksPlainly(asks[0]) && asksPlainly(asks[1])
                    && asks[0].last?.content != NativeToolLoop.plainAnswerInstruction,
                    "Only the second last request ends with the plain-answer message, and the opening instruction is the same in both")
        try require(neverKept(final), "The plain-answer message is not kept in the reply")
        let firstWrong = transport.histories.dropFirst().first?.first { $0.role == "tool" && $0.toolCallID == "e-wrong-1" }?.content ?? ""
        try require(firstWrong.contains(NativeToolCallFault.unknownTool.rawValue) && firstWrong.contains(liveName),
                    "The correction for a name that matches nothing lists the offered names: \(firstWrong)")
        try require(final.activities.first { $0.id == "e-read" }?.state == .succeeded, "The read in the same turn still ran")
    }

    static func loopEndsQuietly() async throws {
        let (manager, _) = try await connected()
        let (final, transport) = try await deadEnd(manager, ending: writtenCall, update: true)
        try unknownRows(final)
        try require(transport.schemas.filter(\.isEmpty).count == 2, "Both last requests were sent")
        try require(final.isPartial && final.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !final.content.contains(NativeToolLoop.unfinishedLead),
                    "An ordinary chat whose last answers are both only written-out tool calls ends unfinished with no sentence the app wrote and no call text: \(final.content)")
        guard let read = final.activities.first(where: { $0.id == "e-read" }), let update = final.activities.first(where: { $0.id == "e-update" }) else {
            throw NativeTaskFixture.Failure.assertion("The reads have rows")
        }
        try require(read.state == .succeeded && read.result?.contains("Live Context") == true, "The successful read keeps its result")
        let sent = transport.histories.last?.first { $0.role == "tool" && $0.toolCallID == "e-update" }?.content ?? ""
        try require(update.state == .failed && sent == update.result && sent.contains(updateText) && sent.contains(NativeMCPAuthority.serviceTextLabel),
                    "The model is sent the service's own error text: \(sent)")
        try require(NativeToolActivityChip.failureSummary(update) == NativeMCPAuthority.serviceFailureLead
                    && NativeToolActivityChip.shownResult(update.result ?? "", toolID: update.toolID) == NativeMCPAuthority.serviceFailureLead,
                    "The row for a service error shows only the plain lead")
    }

    static func dispatched(_ activities: [NativeToolActivity]) throws -> Bool {
        let repository = try LocalChatRepository(inMemory: true)
        let conversation = Conversation(id: UUID().uuidString, title: "Service reads", messages: [], updatedAt: Date())
        let user = Message(role: .user, text: said)
        let reply = Message(role: .assistant, text: "", state: .streaming)
        let turn = NativeConversationTurn(id: UUID(), conversationID: conversation.id, userMessageID: user.id, assistantMessageID: reply.id,
            mode: .chat, profile: "", enabledToolIDs: [], persona: "Persona", userScope: "", instructions: "", grounding: [],
            memorySettings: .fresh, createdAt: Date(), history: [NativeTurnHistoryMessage(user)])
        try repository.acceptTurn(turn, conversation: conversation, user: user, reply: reply)
        let attempt = UUID()
        guard try repository.claimTurn(turn.id, attempt: attempt) != nil else { throw NativeTaskFixture.Failure.assertion("The turn is claimed") }
        for activity in activities { try repository.markTurnDispatch(turn.id, attempt: attempt, activity: activity) }
        guard let saved = try repository.conversationTurns().first(where: { $0.id == turn.id }) else {
            throw NativeTaskFixture.Failure.assertion("The turn is saved")
        }
        return saved.mayHaveEffect
    }

    static func activity(_ id: String, toolID: String, name: String, reads: Bool? = nil) -> NativeToolActivity {
        NativeToolActivity(id: id, toolID: toolID, name: name, title: "Home Assistant: " + name, round: 1, request: "{}", result: nil,
                           state: .pending, confirmationRequired: false, reads: reads)
    }

    static func retry() async throws {
        typealias H = NativeToolEvalHomeAssistant
        let read = activity("r1", toolID: H.liveContextID, name: "home_assistant__GetLiveContext", reads: true)
        let again = activity("r2", toolID: H.id(H.dateTimeName), name: "home_assistant__GetDateTime", reads: true)
        let change = activity("c1", toolID: H.id("HassTurnOff"), name: "home_assistant__HassTurnOff")
        let unmarked = activity("r3", toolID: H.liveContextID, name: "home_assistant__GetLiveContext")
        try require(NativeTurnSafety.canReplay(read) && !NativeTurnSafety.canReplay(change) && !NativeTurnSafety.canReplay(unmarked),
                    "Only a connected-service call marked as a read can be replayed")
        let builtIn: [(NativeToolActivity, Bool)] = [
            (NativeToolActivity(id: "w", toolID: NativeWebTools.searchToolID, name: "web_search", title: "Search", round: 1, request: "{}", result: nil,
                                state: .succeeded, confirmationRequired: false), true),
            (NativeToolActivity(id: "l", toolID: "apple-reminders", name: "apple_reminders_list", title: "Reminders", round: 1, request: "{}", result: nil,
                                state: .succeeded, confirmationRequired: false), true),
            (NativeToolActivity(id: "m", toolID: "apple-reminders", name: "apple_reminders_create", title: "Reminders", round: 1, request: "{}", result: nil,
                                state: .succeeded, confirmationRequired: false), false),
            (NativeToolActivity(id: "s", toolID: NativeWebTools.searchToolID, name: "other_search", title: "Search", round: 1, request: "{}", result: nil,
                                state: .succeeded, confirmationRequired: false), false),
        ]
        for (built, expected) in builtIn {
            try require(NativeTurnSafety.canReplay(built) == expected, "Built-in tools replay as before: \(built.name)")
        }
        try require(try !dispatched([read, again]), "A turn whose only dispatched calls are connected-service reads can be retried")
        try require(try dispatched([read, change]), "A turn that dispatched a connected-service change may have had an effect")

        let (manager, _) = try await connected()
        let definitions = manager.authority.definitions(scope: "focused")
        let reads = definitions.filter { NativeToolNames.reads($0) == true }
        try require(Set(reads.map(\.id)) == Set(H.readNames.map(H.id)) && definitions.filter { $0.effect != .read }.allSatisfy { NativeToolNames.reads($0) == nil },
                    "Exactly the connected service's reads are marked as reads")
        try require(NativeToolNames.reads(nil) == nil, "A name that was never offered is not a read")
    }

    static func rows() throws {
        let failure = NativeMCPAuthority.serviceFailure(NativeToolEvalHomeAssistant.failureText)
        for cut in [false, true] {
            let shown = NativeToolActivityChip.shownError(failure, cut: cut)
            try require(shown == NativeMCPAuthority.serviceFailureLead && !shown.contains("untrusted") && !shown.contains("{") && !shown.contains("domain"),
                        "A service error shows only the plain lead on screen: \(shown)")
        }
        let result = try NativeToolResultBudget.serializedError(failure, maximumBytes: 16_000)
        try require(result.contains(updateText) && result.contains(NativeMCPAuthority.serviceTextLabel), "The tool result keeps the service's text")
        let shown = NativeToolActivityChip.shownResult(result, toolID: NativeToolEvalHomeAssistant.liveContextID)
        try require(shown == NativeMCPAuthority.serviceFailureLead, "A service error result shows only the plain lead: \(shown)")
        try require(NativeToolActivityChip.shownError(NativeToolError.unavailable.localizedDescription, cut: false) == NativeToolActivityChip.unavailable,
                    "Other errors keep their wording")
        let unknown = NativeToolActivity(id: "u", toolID: wrong, name: wrong, title: NativeToolRepair.unknownStep, round: 1, request: "{}",
                                         result: nil, state: .failed, confirmationRequired: false)
        try require(NativeToolActivityChip.activityLabel(unknown) == NativeToolRepair.unknownStep, "A step that was never offered is labeled in plain words")
        let known = NativeToolActivity(id: "k", toolID: NativeToolEvalHomeAssistant.liveContextID, name: "home_assistant__GetLiveContext",
                                       title: "Home Assistant: GetLiveContext", round: 1, request: "{}", result: nil, state: .succeeded, confirmationRequired: false)
        try require(NativeToolActivityChip.activityLabel(known) == "Home Assistant", "A connected tool's row is labeled with its service")
    }

    static func savedState() async throws {
        typealias H = NativeToolEvalHomeAssistant
        let tools = H.tools
        let server = try NativeMCPServerConfiguration(id: H.serverID, name: H.name, endpoint: H.endpoint, readTools: Set(H.readNames),
                                                      actTools: Set(H.changeNames), scopes: ["focused"],
                                                      permissions: NativeMCPStandingPermission(tools: ["HassTurnOn"]))
        let onID = H.id("HassTurnOn"), offID = H.id("HassTurnOff")
        try require(server.toolID(H.liveContextName) == H.liveContextID && server.toolID("HassTurnOn") == onID,
                    "A tool's id does not depend on how it is offered")
        let connection = NativeToolEvalHomeConnection(tools: tools)
        let manager = NativeMCPManager(servers: [server], enabled: [H.liveContextID, onID, offID], factory: { _ in connection })
        await manager.connect(server.id)
        try require(manager.servers.first?.connected == true, "The stand-in service connects")
        let offered = manager.authority.definitions(scope: "focused")
        try require(Set(offered.map(\.id)) == [H.liveContextID, onID, offID] && offered.allSatisfy { !$0.name.hasPrefix("mcp_") },
                    "A saved set of enabled tool ids still picks the same tools, now under readable names: \(offered.map(\.name))")
        try require(NativeToolRegistry(definitions: offered).active(enabledIDs: [H.liveContextID]).map(\.id) == [H.liveContextID],
                    "Enabling by id still finds the tool")
        guard let on = offered.first(where: { $0.id == onID }), let off = offered.first(where: { $0.id == offID }) else {
            throw NativeTaskFixture.Failure.assertion("Both changes are offered")
        }
        let rules = NativeRuleSource()
        func chat(_ definition: NativeToolDefinition) -> NativeRuleDecision? {
            ChatStore.ruled(definition, rules: rules, store: nil, conversationID: "fixture-chat", requestText: "Turn off the porch light")
                .chatDecision?(["name": .string("Porch Light")]).decision
        }
        try require(chat(on) == .act(.grant) && chat(off) == .ask, "A saved permission for a tool still applies to it, and a tool without one still asks")
        let tag = try ServiceRulesSelftest.tag(server.ruleTag)
        rules.setRecords([ServiceRulesSelftest.record(.forbid, tool: offID, target: tag)])
        try require(chat(off) == .handOff && chat(on) == .act(.grant), "A rule saved for a tool's id still governs that tool")
        manager.setEnabled([])
        try require(manager.authority.definitions(scope: "focused").isEmpty, "Turning the tools off by id removes them")
        await manager.disconnect(server.id)
    }
}
