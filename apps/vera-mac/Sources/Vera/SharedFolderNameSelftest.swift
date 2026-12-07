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
