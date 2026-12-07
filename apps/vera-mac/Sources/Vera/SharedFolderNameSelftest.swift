import Foundation

enum SharedFolderNameSelftest {
    struct Failure: Error, CustomStringConvertible { let description: String }

    static func check(_ value: Bool, _ message: String) throws {
        if !value { throw Failure(description: "Same-named folders: " + message) }
    }

    static func run() async throws {
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent("shared-names-\(UUID().uuidString)", isDirectory: true)
        let gardenNotes = base.appendingPathComponent("garden/Notes", isDirectory: true)
        let houseNotes = base.appendingPathComponent("house/Notes", isDirectory: true)
        let seeds = base.appendingPathComponent("Seeds", isDirectory: true)
        for folder in [gardenNotes, houseNotes, seeds] { try manager.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? manager.removeItem(at: base) }
        let garden = try FolderGrant.make(url: gardenNotes)
        let house = try FolderGrant.make(url: houseNotes)
        let distinct = try FolderGrant.make(url: seeds)
        let names = [garden.path: "Garden, Notes", house.path: "House, Notes"]
        func tools(_ reachable: [FolderGrant]) -> [NativeToolDefinition] {
            NativeFolderTools.definitions(grants: { reachable }, ledger: NativeFileChangeLedger(), edits: .act(.rule), trash: .ask,
                                          liveTargets: { _, _ in NativeRuleVerdict(.act(.instruction)) },
                                          instruction: { _, _, _ in nil }, placeName: { names[$0.path] ?? NativeFolderTools.location($0) })
        }
        func write(_ reachable: [FolderGrant]) -> NativeToolDefinition? { tools(reachable).first { $0.name == NativeFolderTools.writeName } }
        let into: [String: NativeJSONValue] = ["path": .string(garden.path + "/summary.txt"), "content": .string("Summary")]

        guard let shared = write([garden, house]), let alone = write([garden, distinct]) else {
            throw Failure(description: "Same-named folders: the write tool is offered")
        }
        try check(shared.sharedPlace?(into) == "Garden, Notes", "a write into one of two same-named folders names the place in full")
        try check(shared.confirmationFor?(into) == true, "a write into one of two same-named folders asks, even when the typed request would allow it")
        try check(shared.instructionFor?(into) == nil, "the typed request isn't taken as the yes for it")
        try check(shared.chatDecision?(into).decision == .ask, "an ordinary chat decides to ask")
        try check(alone.sharedPlace?(into) == nil && alone.confirmationFor?(into) == false,
                  "with distinct folder names the same typed write doesn't ask")
        let reading = tools([garden, house]).first { $0.name == NativeFolderTools.readName }
        try check(reading?.sharedPlace == nil, "reads never ask because of a shared name")

        let commands = ChatStore.companionCommandDefinitions(grants: { [garden, house] }, placeName: { names[$0.path] ?? NativeFolderTools.location($0) })
        let commandArguments: [String: NativeJSONValue] = ["command": .string("mkdir seedlings"), "directory": .string(garden.path)]
        guard let command = commands.first(where: { $0.id == NativeCommandTools.toolID }) else { throw Failure(description: "Same-named folders: the command tool is offered") }
        try check(command.sharedPlace?(commandArguments) == "Garden, Notes" && command.confirmationFor?(commandArguments) == true,
                  "a command run in one of two same-named folders asks, with the place in full")
        let elsewhere = ChatStore.companionCommandDefinitions(grants: { [garden, house, distinct] }).first { $0.id == NativeCommandTools.toolID }
        let operand: [String: NativeJSONValue] = ["command": .string("mkdir " + garden.path + "/seedlings"), "directory": .string(distinct.path)]
        try check(elsewhere?.confirmationFor?(operand) == true, "a command run elsewhere while two folders share a name still asks")
        try check(elsewhere?.confirmationFor?(["command": .string("mkdir seedlings")]) == true, "so does one that leaves out its folder")
        let nested = gardenNotes.appendingPathComponent("Seedlings", isDirectory: true)
        try manager.createDirectory(at: nested, withIntermediateDirectories: true)
        let inner = try FolderGrant.make(url: nested)
        let nestedWrite = write([garden, house, inner])
        let intoInner: [String: NativeJSONValue] = ["path": .string(inner.path + "/summary.txt"), "content": .string("x")]
        try check(nestedWrite?.sharedPlace?(intoInner) == "Garden, Notes", "a write inside a separately added child of a same-named folder still asks, naming the outer place")
        let scratch = base.appendingPathComponent("Scratch/Sprouts", isDirectory: true)
        try manager.createDirectory(at: scratch, withIntermediateDirectories: true)
        let sprouts = try FolderGrant.make(url: scratch)
        try manager.moveItem(at: scratch, to: gardenNotes.appendingPathComponent("Sprouts", isDirectory: true))
        let movedIn = write([garden, house, sprouts])
        let movedTarget = try NativeFolderAccess(grants: [garden, house, sprouts]).locate(sprouts.current()?.path ?? sprouts.path).path + "/summary.txt"
        try check(movedIn?.sharedPlace?(["path": .string(movedTarget), "content": .string("x")]) == "Garden, Notes",
                  "a folder moved into a same-named folder is checked where it is now")
        let lone = ChatStore.companionCommandDefinitions(grants: { [garden, distinct] }).first { $0.id == NativeCommandTools.toolID }
        try check(lone?.sharedPlace?(commandArguments) == nil, "a command in a folder whose name isn't shared doesn't ask for that")
        let before = base.appendingPathComponent("Ledger", isDirectory: true)
        let after = base.appendingPathComponent("Ledger moved", isDirectory: true)
        try manager.createDirectory(at: before, withIntermediateDirectories: true)
        let moving = try FolderGrant.make(url: before)
        try manager.moveItem(at: before, to: after)
        let movedWrite = write([moving])
        let located = try? NativeFolderAccess(grants: [moving]).locate("summary.txt")
        try check(located.map { $0.root.path != moving.path } == true, "the moved folder is found at its new place: \(String(describing: located?.root.path))")
        try check(movedWrite?.sharedPlace?(["path": .string("summary.txt"), "content": .string("x")]) == nil,
                  "a single moved folder is never mistaken for a second one with its own name")
        var readOnlyFiles = distinct
        readOnlyFiles.readOnly = true
        let merged = ChatStore.workGrants([distinct], projects: [readOnlyFiles])
        try check(merged.count == 1 && merged[0].readOnly, "a project's read-only files folder stays read-only when the companion also has it")

        let resolver = NativeRuleResolver(global: NativeRules(choices: [.fileEdits: .act]), conversation: NativeConversationRules(),
                                          requestText: "write summary.txt beside the README", revision: 1)
        try check(NativeCompanionWorker.ruleDecision(shared, into, resolver: resolver, honoringLimitedUse: true).decision == .ask,
                  "handed-off work asks for the same write")
        try check(NativeCompanionWorker.ruleDecision(alone, into, resolver: resolver, honoringLimitedUse: true).decision != .ask,
                  "and doesn't with distinct names")

        let writeArguments = String(decoding: try JSONSerialization.data(withJSONObject: ["path": garden.path + "/summary.txt", "content": "Summary"]), as: UTF8.self)
        var harness = try NativeCompanionHarness(rules: [.fileEdits: .act]) { messages in
            NativeCompanionScriptedModel.toolResults(messages).isEmpty
                ? NativeCompanionScriptedModel.call(NativeFolderTools.writeName, writeArguments) : .text("Nothing was written.")
        }
        let thread = harness.thread
        let offered = tools([garden, house])
        harness.environment.context = { _, _ in NativeCompanionWorkerContext(assistantName: "Ada", threadID: thread.current, tools: offered) }
        _ = try harness.create("Write summary.txt beside the README in the Notes folder", said: "Write summary.txt beside the README in the Notes folder")
        let asked = try await harness.runUntilSettled()
        try check(asked.state == .needsDecision, "the handed-off write stops at a card")
        let prompt = (try harness.decision(asked)["prompt"] as? String) ?? ""
        try check(prompt.hasSuffix(" wants to write a file in Garden, Notes."), "the card's sentence names the place in full: \(prompt)")
        let details = (try harness.decision(asked)["details"] as? String) ?? ""
        try check(!details.contains("In Garden"), "and no separate place line is added: \(details)")
        let choices = (try harness.decision(asked)["choices"] as? [String]) ?? []
        try check(!choices.contains("allow_always") && !choices.contains("allow_here"), "the card offers no standing allowance for it: \(choices)")
        _ = try harness.reply(asked, "decline")
        _ = try await harness.runUntilSettled()
        try check(!manager.fileExists(atPath: gardenNotes.appendingPathComponent("summary.txt").path)
                  && !manager.fileExists(atPath: houseNotes.appendingPathComponent("summary.txt").path),
                  "declining the card writes nothing in either folder")
        print("  same-named folders OK (a write, move or delete into one of two same-named folders asks with the place in full, distinct names don't, reads never do, declining writes nothing anywhere)")
    }
}
