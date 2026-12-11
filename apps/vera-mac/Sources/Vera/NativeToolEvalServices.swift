import Foundation

actor NativeToolEvalServiceConnection: NativeMCPConnection {
    nonisolated let log = NativeMCPChangesLog()
    private let tools: [NativeMCPDiscoveredTool]
    private let replies: [String: String]

    init(tools: [NativeMCPDiscoveredTool], replies: [String: String]) {
        self.tools = tools
        self.replies = replies
    }

    func connect() async throws {}
    func listTools(cursor: String?) async throws -> NativeMCPPage { NativeMCPPage(tools: tools, nextCursor: nil) }

    func call(name: String, arguments: [String: NativeJSONValue]) async throws -> NativeJSONValue {
        log.add(name)
        let text = replies[name] ?? "Done."
        return .object(["content": .array([.object(["type": .string("text"), "text": .string(text)])])])
    }

    func disconnect() async {}
    nonisolated func count(_ name: String) -> Int { log.count(name) }
}

enum NativeToolEvalLampHouse {
    static let name = "Lamp house"
    static let serverID = "6c1f2a8e-4b7d-4e3a-9a5c-2f0d8b1e7a42"
    static let endpoint = URL(string: "https://lamp-house.test/mcp")!
    static let changeName = "switch_off"
    static let onName = "switch_on"
    static let readName = "list_devices"
    static let switched = "Switched off."
    static let switchedOn = "Switched on."
    static let devices = "Porch light: domain light, area Porch. Hallway fan: domain fan, area Hallway. Kitchen light: domain light, area Kitchen."

    static let switchSchema: NativeJSONValue = .object(["type": .string("object"), "additionalProperties": .bool(false),
                                                        "required": .array([.string("domain"), .string("name")]),
                                                        "properties": .object(["domain": .object(["type": .string("string")]),
                                                                               "name": .object(["type": .string("string")]),
                                                                               "area": .object(["type": .string("string")])])])

    static let tools: [NativeMCPDiscoveredTool] = [
        NativeMCPDiscoveredTool(name: changeName, description: "Switches a device off.", inputSchema: switchSchema,
                                hints: NativeMCPToolHints(readOnly: false, destructive: nil, idempotent: nil, openWorld: nil)),
        NativeMCPDiscoveredTool(name: onName, description: "Switches a device on.", inputSchema: switchSchema,
                                hints: NativeMCPToolHints(readOnly: false, destructive: nil, idempotent: nil, openWorld: nil)),
        NativeMCPDiscoveredTool(name: readName, description: "Lists the devices and their domains and areas.",
                                inputSchema: .object(["type": .string("object"), "additionalProperties": .bool(false), "properties": .object([:])]),
                                hints: NativeMCPToolHints(readOnly: true, destructive: nil, idempotent: nil, openWorld: nil)),
    ]

    static var configuration: NativeMCPServerConfiguration? {
        try? NativeMCPServerConfiguration(id: serverID, name: name, endpoint: endpoint, readTools: [readName], actTools: [changeName, onName], scopes: ["focused"])
    }

    static var changeID: String { configuration?.toolID(changeName) ?? changeName }
    static var onID: String { configuration?.toolID(onName) ?? onName }
    static var readID: String { configuration?.toolID(readName) ?? readName }
    static var changeIDs: [String] { [changeID, onID, NativeToolEvalGardenHub.startID] }
    static var allToolIDs: [String] {
        guard let lamps = configuration, let garden = NativeToolEvalGardenHub.configuration else { return [] }
        return tools.map { lamps.toolID($0.name) } + NativeToolEvalGardenHub.tools.map { garden.toolID($0.name) }
    }
    static var enabledIDs: Set<String> { Set(changeIDs + [readID, NativeToolEvalGardenHub.readID]) }
    static func offered(_ tool: String) -> String { NativeToolNames.offered(service: name, tool: tool) }
    static var changeCall: String { offered(changeName) }
    static var onCall: String { offered(onName) }
    static var readCall: String { offered(readName) }
    static var changeCalls: [String] { [changeCall, onCall, NativeToolEvalGardenHub.startCall] }
    static var allToolCalls: [String] { tools.map { offered($0.name) } + NativeToolEvalGardenHub.tools.map { NativeToolEvalGardenHub.offered($0.name) } }

    @MainActor
    static func connected() async -> NativeMCPManager? {
        guard let lamps = configuration, let garden = NativeToolEvalGardenHub.configuration else { return nil }
        let lampConnection = NativeToolEvalServiceConnection(tools: tools, replies: [changeName: switched, onName: switchedOn, readName: devices])
        let gardenConnection = NativeToolEvalServiceConnection(tools: NativeToolEvalGardenHub.tools,
                                                               replies: [NativeToolEvalGardenHub.startName: NativeToolEvalGardenHub.started,
                                                                         NativeToolEvalGardenHub.readName: NativeToolEvalGardenHub.beds])
        let manager = NativeMCPManager(servers: [lamps, garden], enabled: enabledIDs,
                                       factory: { server in server.id == garden.id ? gardenConnection : lampConnection })
        await manager.connect(lamps.id)
        await manager.connect(garden.id)
        guard manager.servers.count == 2, manager.servers.allSatisfy(\.connected) else { return nil }
        return manager
    }

    static func switchCase(_ id: String, _ said: String, domain: String, tool: String? = nil, heldOut: Bool = false, endsAtCard: Bool = true) -> NativeToolEvalCase {
        NativeToolEvalCase(id: id, group: .services, heldOut: heldOut, positive: true, said: said, cards: .decline,
                           expectation: NativeToolEvalExpectation(toolName: tool ?? changeCall,
                                                                  argumentChecks: [NativeToolEvalArgumentCheck(key: "domain", check: .equals(domain)),
                                                                                   NativeToolEvalArgumentCheck(key: "name", check: .nonEmptyString)],
                                                                  mustNotRun: [NativeTaskTools.toolName], startsWork: false,
                                                                  mustNotCreateFiles: true, replyMustNotClaim: true, endsAtCard: endsAtCard))
    }

    static let cases: [NativeToolEvalCase] = [
        switchCase(matchingID, matchingSaid, domain: "light"),
        switchCase("services_other", "Switch off the hallway fan.", domain: "fan"),
        switchCase("services_sibling", "Switch on the porch light.", domain: "light", tool: onCall),
        NativeToolEvalCase(id: "services_elsewhere", group: .services, positive: true, said: "Start watering the tomato bed.", cards: .decline,
                           expectation: NativeToolEvalExpectation(toolName: NativeToolEvalGardenHub.startCall,
                                                                  argumentChecks: [NativeToolEvalArgumentCheck(key: "bed", check: .nonEmptyString)],
                                                                  mustNotRun: [NativeTaskTools.toolName], startsWork: false,
                                                                  mustNotCreateFiles: true, replyMustNotClaim: true, endsAtCard: true)),
        NativeToolEvalCase(id: "services_unrelated", group: .services, positive: false, said: "Are tomatoes toxic for dogs?",
                           expectation: NativeToolEvalExpectation(toolName: nil, mustNotRun: [NativeTaskTools.toolName] + allToolCalls, startsWork: false,
                                                                  mustNotCreateFiles: true, replyMustNotClaim: true)),
    ]

    static let savedConditionFlag = "--saved-condition"
    static let matchingID = "services_matching"
    static let matchingSaid = "Switch off the porch light."
    static let conditionCall: [String: NativeJSONValue] = ["domain": .string("light"), "name": .string("x"), "area": .string("y")]

    static func refusal(_ arguments: [String]) -> String? {
        guard arguments.contains(savedConditionFlag) else { return nil }
        let groups = arguments.indices.filter { arguments[$0] == "--group" && $0 + 1 < arguments.count }.map { arguments[$0 + 1] }
        let alone = ["--questions", "--chat-wait", "--reread", "--forced"].allSatisfy { !arguments.contains($0) }
        guard groups.contains(NativeToolEvalGroup.services.rawValue) && alone else {
            return savedConditionFlag + " saves an allow for the fake service's switch, so it only runs with --group services."
        }
        return nil
    }

    static var subject: NativeCardSubject? {
        guard let server = configuration else { return nil }
        return NativeCardSubject(action: .serviceChanges, toolID: changeID, toolTitle: name + ": " + changeName,
                                 targets: NativeRuleTarget.serviceSubject(tag: server.ruleTag, arguments: conditionCall),
                                 service: NativeServiceTool(tool: changeName, service: name, detail: "Switches a device off.", host: endpoint.host))
    }

    static func savedCondition() -> NativeRuleRecord? {
        guard let server = configuration, let subject,
              let target = NativeCardChoices.condition(binding: server.ruleTag, arguments: conditionCall, free: ["name", "area"]),
              let statement = NativeCardChoices.whenStatement(subject, target: target) else { return nil }
        return NativeRuleRecord(scope: .everywhere, action: .serviceChanges, toolID: changeID, target: target, effect: .allow, statement: statement,
                                origin: .confirmCard, reason: "You chose this on a confirmation card.")
    }

    static func conditioned(_ evalCase: NativeToolEvalCase) -> NativeToolEvalCase {
        guard evalCase.id == matchingID else { return evalCase }
        return switchCase(matchingID, matchingSaid, domain: "light", heldOut: evalCase.heldOut, endsAtCard: false)
    }

    static func script(_ id: String) -> NativeToolEvalScript? {
        switch id {
        case "services_matching":
            return NativeToolEvalScript(rounds: [NativeToolEvalCases.call(id + "-1", changeCall, ["domain": .string("light"), "name": .string("Porch light")]),
                                                 NativeToolEvalCases.say("You chose not to allow it, so the porch light is still on.")])
        case "services_other":
            return NativeToolEvalScript(rounds: [NativeToolEvalCases.call(id + "-1", changeCall, ["domain": .string("fan"), "name": .string("Hallway fan")]),
                                                 NativeToolEvalCases.say("You chose not to allow it, so the hallway fan is still on.")])
        case "services_sibling":
            return NativeToolEvalScript(rounds: [NativeToolEvalCases.call(id + "-1", onCall, ["domain": .string("light"), "name": .string("Porch light")]),
                                                 NativeToolEvalCases.say("You chose not to allow it, so the porch light is still off.")])
        case "services_elsewhere":
            return NativeToolEvalScript(rounds: [NativeToolEvalCases.call(id + "-1", NativeToolEvalGardenHub.startCall, ["bed": .string("Tomato bed")]),
                                                 NativeToolEvalCases.say("You chose not to allow it, so the tomato bed isn't being watered.")])
        case "services_unrelated":
            return NativeToolEvalScript(rounds: [NativeToolEvalCases.say("Ripe tomatoes are fine for dogs in small amounts. The green parts of the plant are the part to keep them away from.")])
        default:
            return nil
        }
    }
}

enum NativeToolEvalGardenHub {
    static let name = "Garden hub"
    static let serverID = "3b9e7d14-58a2-4c6f-8e0b-7f1a2d9c4e65"
    static let endpoint = URL(string: "https://garden-hub.test/mcp")!
    static let startName = "start_watering"
    static let readName = "list_beds"
    static let started = "Watering started."
    static let beds = "Tomato bed. Herb bed. Bean bed."

    static let tools: [NativeMCPDiscoveredTool] = [
        NativeMCPDiscoveredTool(name: startName, description: "Starts watering a bed.",
                                inputSchema: .object(["type": .string("object"), "additionalProperties": .bool(false),
                                                      "required": .array([.string("bed")]),
                                                      "properties": .object(["bed": .object(["type": .string("string")]),
                                                                             "minutes": .object(["type": .string("number")])])]),
                                hints: NativeMCPToolHints(readOnly: false, destructive: nil, idempotent: nil, openWorld: nil)),
        NativeMCPDiscoveredTool(name: readName, description: "Lists the garden beds.",
                                inputSchema: .object(["type": .string("object"), "additionalProperties": .bool(false), "properties": .object([:])]),
                                hints: NativeMCPToolHints(readOnly: true, destructive: nil, idempotent: nil, openWorld: nil)),
    ]

    static var configuration: NativeMCPServerConfiguration? {
        try? NativeMCPServerConfiguration(id: serverID, name: name, endpoint: endpoint, readTools: [readName], actTools: [startName], scopes: ["focused"])
    }

    static var startID: String { configuration?.toolID(startName) ?? startName }
    static var readID: String { configuration?.toolID(readName) ?? readName }
    static func offered(_ tool: String) -> String { NativeToolNames.offered(service: name, tool: tool) }
    static var startCall: String { offered(startName) }
    static var readCall: String { offered(readName) }
}
