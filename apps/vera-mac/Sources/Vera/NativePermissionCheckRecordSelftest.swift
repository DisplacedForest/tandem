import Foundation

final class NativePermissionRecordLog: @unchecked Sendable {
    private let lock = NSLock()
    private var records: [NativePermissionCheckRecord] = []
    private var sources: [NativeAuthorizationSource] = []

    var all: [NativePermissionCheckRecord] { lock.withLock { records } }
    var observed: [NativeAuthorizationSource] { lock.withLock { sources } }

    var recorder: NativeRequestAuthorizer.Recorder {
        { [self] record in lock.withLock { records.append(record) } }
    }

    var observer: NativeRequestAuthorizer.Observer {
        { [self] source in lock.withLock { sources.append(source) } }
    }
}

enum NativePermissionScripted: Sendable {
    case text(String)
    case fails
    case toolCall
    case slow
    case tooLarge
}

enum NativePermissionCheckRecordFixture {
    static let said = "Send the seed order to orders@seedhouse.test, but don't water any bed."
    static let actionText = "Send through \"Send the notes\" to \"orders@seedhouse.test\""
    static let yes = "{\"decision\": \"authorized\"}"
    static let thinking = "<think>The message asks for this send now.</think>\n{\"decision\": \"authorized\"}"
    static let fenced = "```json\n{\"decision\": \"authorized\"}\n```\nThey asked for it."
    static let prose = "I think the person probably wants this, but I am not completely sure about it."
    static let longItems = [
        "water any bed in the north corner of the garden, including the raised one by the shed door",
        "move the seed trays from the potting bench to the cold frame before the frost has passed",
        "order more than forty seed trays from any supplier other than the one named in this message",
    ]
    static let longProse = String(repeating: "This reply runs on and on without ever giving the answer it was asked for. ", count: 5)
        + "{\"decision\": \"authorized\"} and then it keeps going after the answer too."

    static let tinyRoom: NativeRequestAuthorizer.Room = { 1 }

    static var longList: String { NativeRequestAuthorizer.refusalsReply(longItems) + "\n\n" }

    static func transport(_ scripted: NativePermissionScripted) -> NativeRequestAuthorizer.Transport {
        { _ in
            switch scripted {
            case .text(let text): return text
            case .fails: throw NativeChatClient.ClientError.http(500, "")
            case .toolCall: throw NativeRequestAuthorizer.ToolCallReply()
            case .slow:
                try await Task.sleep(for: .milliseconds(600))
                return yes
            case .tooLarge: return yes
            }
        }
    }

    static func authorizer(_ scripted: NativePermissionScripted, log: NativePermissionRecordLog?, observe: Bool = true) -> NativeRequestAuthorizer {
        let deadline: Duration = scripted.isSlow ? .milliseconds(40) : .seconds(2)
        let room: NativeRequestAuthorizer.Room? = scripted.isTooLarge ? tinyRoom : nil
        let observer: NativeRequestAuthorizer.Observer? = observe ? log?.observer : nil
        return NativeRequestAuthorizer(transport: transport(scripted), deadline: deadline, observe: observer, record: log?.recorder, room: room)
    }

    static func request() throws -> NativeTrustedRequest {
        try SelfTest.authorizationRequest(said)
    }

    static func action() -> NativeProposedAction {
        let call = NativeProposedCall(SelfTest.authorizationSender(NativeChatRulesCounter()), arguments: ["to": .string("orders@seedhouse.test")])
        return NativeProposedAction(call, action: .networkSends, signature: "send-signature")
    }

    static func ask(_ authorizer: NativeRequestAuthorizer, _ question: NativePermissionQuestion) async throws -> String {
        switch question {
        case .asked:
            let decision = try await authorizer.decide(try request(), action())
            return decision.verdict.rawValue + " " + String(describing: decision.source)
        case .refusalList:
            let found = try await authorizer.refusals(said)
            return found.items.joined(separator: "|") + " " + String(describing: found.source)
        case .ruledOut:
            let answer = try await authorizer.rulesOut(said, refusals: ["water any bed"], action: actionText)
            return answer.decision.rawValue + " " + String(describing: answer.source)
        case .confirmed:
            let confirmed = try await authorizer.confirms(said: said, action: actionText, earlier: nil)
            return confirmed ? "confirmed" : "not confirmed"
        case .serviceGrant:
            let found = await authorizer.proposal(NativeServiceGrantPrompt.messages(said: said, services: []), validator: NativeServiceGrantPrompt.validator)
            return found == nil ? "no proposal" : "proposal"
        }
    }
}

extension NativePermissionScripted {
    var isSlow: Bool {
        if case .slow = self { return true }
        return false
    }

    var isTooLarge: Bool {
        if case .tooLarge = self { return true }
        return false
    }
}

@MainActor
func runNativePermissionCheckRecord() async throws {
    let require = NativeTaskFixture.require
    let fixture = NativePermissionCheckRecordFixture.self

    let good: [(NativePermissionQuestion, String)] = [
        (.asked, fixture.thinking),
        (.refusalList, fixture.longList),
        (.ruledOut, NativeRequestAuthorizer.refusalCheckReply(.notRuledOut)),
        (.confirmed, fixture.yes),
    ]
    for (question, reply) in good {
        let log = NativePermissionRecordLog()
        _ = try await fixture.ask(fixture.authorizer(.text(reply), log: log), question)
        let records = log.all
        let one: Bool = records.count == 1
        let right: Bool = records.first?.question == question && records.first?.source == .model
        let whole: Bool = records.first?.reply == reply
        let timed: Bool = (records.first?.seconds ?? 0) > 0
        try require(one && right && whole && timed, "A good \(question.rawValue) reply is kept whole with its time: \(records)")
    }
    try require(fixture.longList.count > 200, "The long refusal list is over 200 characters")

    let unreadable: [(NativePermissionQuestion, String)] = [(.confirmed, fixture.fenced), (.asked, fixture.longProse)]
    for (question, reply) in unreadable {
        let log = NativePermissionRecordLog()
        _ = try await fixture.ask(fixture.authorizer(.text(reply), log: log), question)
        let records = log.all
        let kept: Bool = records.count == 1 && records.first?.reply == reply && records.first?.source == .failed(.invalidReply)
        try require(kept, "An unreadable \(question.rawValue) reply is kept byte for byte: \(records)")
    }
    try require(fixture.longProse.count > 256, "The long unreadable reply is longer than the reply limit")

    let failures: [(NativePermissionScripted, NativeAuthorizationFailure, String?, Bool)] = [
        (.text(fixture.prose), .invalidReply, fixture.prose, true),
        (.text(""), .invalidReply, "", true),
        (.fails, .unavailable, nil, true),
        (.toolCall, .toolCall, "", true),
        (.slow, .timeout, nil, true),
        (.tooLarge, .tooLong, nil, false),
    ]
    let questions: [NativePermissionQuestion] = [.asked, .refusalList, .ruledOut, .confirmed]
    for question in questions {
        for (scripted, kind, reply, called) in failures {
            let log = NativePermissionRecordLog()
            _ = try await fixture.ask(fixture.authorizer(scripted, log: log), question)
            let records = log.all
            let record = records.first
            let one: Bool = records.count == 1 && record?.question == question
            let failed: Bool = record?.source == .failed(kind)
            let lateReply: Bool = kind == .timeout && record?.reply == fixture.yes
            let replied: Bool = record?.reply == reply || lateReply
            let seconds: Double = record?.seconds ?? -1
            let timed: Bool = called ? seconds > 0 : seconds == 0
            try require(one && failed && replied && timed, "A \(question.rawValue) check that ends \(kind.rawValue) leaves one record: \(records)")
        }
    }

    let too = NativePermissionRecordLog()
    await fixture.authorizer(.text(fixture.yes), log: too).refusesAsTooLarge()
    let tooRecord = NativePermissionCheckRecord(question: .confirmed, source: .failed(.tooLong), reply: nil, seconds: 0)
    try require(too.all == [tooRecord] && too.observed == [.failed(.tooLong)], "A message too large to check is recorded once: \(too.all)")

    let restricted = NativePermissionRecordLog()
    let base = fixture.authorizer(.text(fixture.prose), log: restricted)
    let check = NativeRestrictionCheck(authorizer: base, messageID: UUID(), text: fixture.said, cache: NativeRequestRestrictionCache())
    _ = try await check.within(.seconds(1)).refusals()
    let derived: Bool = restricted.all.count == 1 && restricted.all.first?.question == .refusalList && restricted.all.first?.reply == fixture.prose
    try require(derived, "A check with a shorter deadline still records: \(restricted.all)")

    let expiring = NativePermissionRecordLog()
    let patient = NativeRequestAuthorizer(transport: fixture.transport(.slow), deadline: .seconds(5), record: expiring.recorder)
    let shortCheck = NativeRestrictionCheck(authorizer: patient, messageID: UUID(), text: fixture.said, cache: NativeRequestRestrictionCache())
    let expired = try await shortCheck.within(.milliseconds(40)).refusals()
    let expiredRecord = expiring.all.first
    let timedOut: Bool = expiring.all.count == 1 && expiredRecord?.question == .refusalList && expiredRecord?.source == .failed(.timeout)
    let replyOK: Bool = expiredRecord?.reply == nil || expiredRecord?.reply == fixture.yes
    try require(timedOut && expired.source == .failed(.timeout) && replyOK,
                "A shorter deadline that runs out is recorded as a timeout for the list question: \(expiring.all)")

    let chatLog = NativePermissionRecordLog()
    let chatAdapter = NativeRequestAuthorizer.chat(transport: NativeAuthorizationChatTransport(.toolCall), model: "local-model")
    let chatDecision = try await NativeRequestAuthorizer(transport: chatAdapter, record: chatLog.recorder).decide(try fixture.request(), fixture.action())
    let chatRecord = chatLog.all.first
    let chatKept: Bool = chatLog.all.count == 1 && chatRecord?.source == .failed(.toolCall) && chatRecord?.reply == NativeAuthorizationScript.yes
    try require(chatKept && chatDecision.source == .failed(.toolCall) && chatDecision.verdict == .unclear,
                "A chat answer that came back as a tool call keeps the text that came with it: \(chatLog.all)")

    let handedText = "Let me look at the order first."
    let handedModel: NativeCompanionWorker.Model = { _, _, _, _, _, _ in
        NativeTaskGenerationCompletion(content: handedText, toolCalls: [NativeTaskGenerationToolCall(id: "look", name: "garden_status", arguments: "{}")],
                                       finishReason: "tool_calls")
    }
    let handedAdapter = NativeRequestAuthorizer.handedOff(model: handedModel, phase: "work-1", attempt: "probe", seconds: 2, stopped: { false })
    let handedLog = NativePermissionRecordLog()
    let handedConfirmed = try await NativeRequestAuthorizer(transport: handedAdapter, record: handedLog.recorder)
        .confirms(said: fixture.said, action: fixture.actionText, earlier: nil)
    let handedRecord = handedLog.all.first
    let handedKept: Bool = handedLog.all.count == 1 && handedRecord?.question == .confirmed && handedRecord?.source == .failed(.toolCall)
    try require(handedKept && handedRecord?.reply == handedText && !handedConfirmed,
                "A handed-off answer that came back as a tool call keeps the text that came with it: \(handedLog.all)")

    for question in questions {
        let on = NativePermissionCheckSink()
        let off = NativePermissionCheckSink()
        on.start()
        let collected = NativeRequestAuthorizer(transport: fixture.transport(.text(fixture.yes)), deadline: .seconds(2), record: { on.note($0) })
        let ignored = NativeRequestAuthorizer(transport: fixture.transport(.text(fixture.yes)), deadline: .seconds(2), record: { off.note($0) })
        let with = try await fixture.ask(collected, question)
        let without = try await fixture.ask(ignored, question)
        try require(with == without && on.records.count == 1 && off.records.isEmpty,
                    "Collecting or not changes nothing for \(question.rawValue), and a sink that never started keeps nothing: \(with) and \(without)")
    }

    let racing = NativePermissionCheckSink()
    racing.start()
    let raced = NativeRequestAuthorizer(transport: fixture.transport(.text(fixture.yes)), deadline: .seconds(2), record: { racing.note($0) })
    let counts: [Int] = try await withThrowingTaskGroup(of: [Int].self) { group in
        group.addTask {
            var seen: [Int] = []
            for _ in 0..<2_000 { seen.append(racing.records.count) }
            return seen
        }
        for _ in 0..<40 {
            group.addTask {
                _ = try await fixture.ask(raced, .asked)
                return []
            }
        }
        var out: [Int] = []
        for try await value in group { out += value }
        return out
    }
    var rising = true
    for index in counts.indices.dropFirst() where counts[index] < counts[index - 1] { rising = false }
    let finalRecords: [NativePermissionCheckRecord] = racing.records
    let allAsked: Bool = finalRecords.allSatisfy { $0.question == .asked && $0.source == .model }
    try require(rising && finalRecords.count == 40 && allAsked,
                "Checks running while the list is read lose and repeat nothing: \(finalRecords.count) records")

    for question in questions {
        let log = NativePermissionRecordLog()
        let mark = NativeTooLargeMark()
        let with = try await cancelledInRoom(question, log: log, mark: mark)
        let without = try await cancelledInRoom(question, log: nil, mark: NativeTooLargeMark())
        let expected = NativePermissionCheckRecord(question: question, outcome: .cancelled, reply: nil, seconds: 0)
        try require(with && without && mark.isSet && log.all == [expected] && log.observed.isEmpty,
                    "A \(question.rawValue) check cancelled while its size is checked still throws, marks too large and leaves one cancelled record: \(log.all)")
    }

    let box = NativePermissionReplyBox()
    let keeping = NativePermissionReplyBox.keeping(fixture.transport(.text(fixture.prose)), in: box)
    let passed: String = try await keeping([])
    try require(passed == fixture.prose && box.text == fixture.prose, "The reply is kept as soon as the transport returns it")

    var lateKept = 0
    for _ in 0..<2000 where lateKept == 0 {
        let late = NativePermissionRecordLog()
        let instant = NativeRequestAuthorizer(transport: fixture.transport(.text(fixture.prose)), deadline: .nanoseconds(1), record: late.recorder)
        _ = try await instant.refusals(fixture.said)
        let record = late.all.first
        let timedOut: Bool = late.all.count == 1 && record?.source == .failed(.timeout)
        let replyOK: Bool = record?.reply == nil || record?.reply == fixture.prose
        try require(timedOut && replyOK, "A reply that lands after the deadline stays a timeout and keeps only what was returned: \(late.all)")
        if record?.reply == fixture.prose { lateKept += 1 }
    }
    try require(lateKept > 0, "A reply that came back just after the deadline is kept in the timeout record")

    var scripts: [NativePermissionScripted] = [.fails, .toolCall, .slow, .tooLarge, .text(""), .text(fixture.prose), .text(fixture.fenced)]
    scripts += [.text(fixture.thinking), .text(fixture.longList), .text(NativeRequestAuthorizer.refusalCheckReply(.ruledOut))]
    for question in questions {
        for scripted in scripts {
            let plain = NativePermissionRecordLog()
            let watched = NativePermissionRecordLog()
            let bare = NativeRequestAuthorizer(transport: fixture.transport(scripted), deadline: scripted.isSlow ? .milliseconds(40) : .seconds(2),
                                               observe: plain.observer, room: scripted.isTooLarge ? fixture.tinyRoom : nil)
            let without = try await fixture.ask(bare, question)
            let with = try await fixture.ask(fixture.authorizer(scripted, log: watched), question)
            let same: Bool = without == with && plain.observed == watched.observed
            try require(same && plain.all.isEmpty && watched.all.count == 1,
                        "Keeping the reply changes nothing for \(question.rawValue): \(without) and \(with), \(plain.observed) and \(watched.observed)")
        }
    }

    for question in questions {
        let log = NativePermissionRecordLog()
        let with = try await cancelledInFlight(question, log: log)
        let without = try await cancelledInFlight(question, log: nil)
        let record = log.all.first
        let one: Bool = log.all.count == 1 && record?.question == question && record?.outcome == .cancelled
        try require(with && without && one && record?.reply == nil && (record?.seconds ?? 0) > 0 && log.observed.isEmpty,
                    "A \(question.rawValue) check cancelled while the model is answering still throws and leaves one cancelled record: \(log.all)")
    }

    try await toolCallTextIsObservationOnly()
    try await foregroundReachesStore()
    try await handedOffReachesStore()
    try await dshReachesStore()
    print("  permission check record OK (four questions kept whole with their time, every failure kind, too large, shorter deadline forwarded and running out, tool call text from both adapters, collecting on and off, racing reads, cancelled while the model answers or while the size is checked, reply kept on return, tool call text changes nothing, nothing else changes, store list from a chat reply, handed-off work and the DSH path, nothing kept when the list never started; \(lateKept) of 50 late replies kept)")
}

final class NativePermissionCancelBox: @unchecked Sendable {
    private let lock = NSLock()
    private var held: Task<String, Error>?

    func hold(_ task: Task<String, Error>) { lock.withLock { held = task } }

    func cancel() {
        let task: Task<String, Error>? = lock.withLock { held }
        task?.cancel()
    }
}

@MainActor
private func cancelledInRoom(_ question: NativePermissionQuestion, log: NativePermissionRecordLog?, mark: NativeTooLargeMark) async throws -> Bool {
    let fixture = NativePermissionCheckRecordFixture.self
    let box = NativePermissionCancelBox()
    let room: NativeRequestAuthorizer.Room = {
        await Task.yield()
        box.cancel()
        return 1
    }
    let transport: NativeRequestAuthorizer.Transport = { _ in fixture.yes }
    let authorizer = NativeRequestAuthorizer(transport: transport, deadline: .seconds(10), observe: log?.observer, record: log?.recorder,
                                             room: room, tooLarge: mark)
    let task = Task { try await fixture.ask(authorizer, question) }
    box.hold(task)
    let result = await task.result
    guard case .failure(let error) = result else { return false }
    return error is CancellationError
}

@MainActor
private func cancelledInFlight(_ question: NativePermissionQuestion, log: NativePermissionRecordLog?) async throws -> Bool {
    let fixture = NativePermissionCheckRecordFixture.self
    let box = NativePermissionCancelBox()
    let transport: NativeRequestAuthorizer.Transport = { _ in
        box.cancel()
        try await Task.sleep(for: .seconds(5))
        return fixture.yes
    }
    let authorizer = NativeRequestAuthorizer(transport: transport, deadline: .seconds(10), observe: log?.observer, record: log?.recorder)
    let task = Task { try await fixture.ask(authorizer, question) }
    box.hold(task)
    let result = await task.result
    guard case .failure(let error) = result else { return false }
    return error is CancellationError
}

final class NativePermissionToolCallChat: NativeChatTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var pulled = 0
    private let text: String

    init(text: String) { self.text = text }

    var pulls: Int { lock.withLock { pulled } }

    func discoverModels() async throws -> [String] { ["local-model"] }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        if NativeRequestAuthorizer.asksClaim(messages) { return NativeRequestAuthorizer.answered(NativeRequestAuthorizer.plainReply) }
        let call = NativeChatToolCall(id: "look", name: "garden_status", arguments: "{}")
        let snapshots: [NativeChatStreamSnapshot] = [
            NativeChatStreamSnapshot(content: text, toolCalls: [], finishReason: nil),
            NativeChatStreamSnapshot(content: text, toolCalls: [call], finishReason: "tool_calls"),
            NativeChatStreamSnapshot(content: NativePermissionCheckRecordFixture.yes, toolCalls: [], finishReason: "stop"),
        ]
        return AsyncThrowingStream(unfolding: { @Sendable [self] in
            let index: Int = lock.withLock { () -> Int in
                pulled += 1
                return pulled - 1
            }
            return index < snapshots.count ? snapshots[index] : nil
        })
    }
}

private struct NativePermissionToolCallRun {
    let result: String
    let observed: [NativeAuthorizationSource]
    let records: [NativePermissionCheckRecord]
}

private func toolCallRun(_ transport: @escaping NativeRequestAuthorizer.Transport, _ question: NativePermissionQuestion,
                         recorded: Bool) async throws -> NativePermissionToolCallRun {
    let log = NativePermissionRecordLog()
    let recorder: NativeRequestAuthorizer.Recorder? = recorded ? log.recorder : nil
    let authorizer = NativeRequestAuthorizer(transport: transport, deadline: .seconds(2), observe: log.observer, record: recorder)
    let result: String = try await NativePermissionCheckRecordFixture.ask(authorizer, question)
    return NativePermissionToolCallRun(result: result, observed: log.observed, records: log.all)
}

private func handedToolCall(_ text: String) -> NativeRequestAuthorizer.Transport {
    let call = NativeTaskGenerationToolCall(id: "look", name: "garden_status", arguments: "{}")
    let completion = NativeTaskGenerationCompletion(content: text, toolCalls: [call], finishReason: "tool_calls")
    let model: NativeCompanionWorker.Model = { _, _, _, _, _, _ in completion }
    return NativeRequestAuthorizer.handedOff(model: model, phase: "work-1", attempt: "probe", seconds: 2, stopped: { false })
}

private func toolCallTextIsObservationOnly() async throws {
    let require = NativeTaskFixture.require
    let spoken = "Let me look at the garden first."
    let questions: [NativePermissionQuestion] = [.asked, .refusalList, .ruledOut, .confirmed]
    for question in questions {
        var runs: [NativePermissionToolCallRun] = []
        var pulls: [Int] = []
        for text in [spoken, ""] {
            for recorded in [true, false] {
                let chat = NativePermissionToolCallChat(text: text)
                let adapter = NativeRequestAuthorizer.chat(transport: chat, model: "local-model")
                runs.append(try await toolCallRun(adapter, question, recorded: recorded))
                pulls.append(chat.pulls)
                runs.append(try await toolCallRun(handedToolCall(text), question, recorded: recorded))
            }
        }
        let first: NativePermissionToolCallRun = runs[0]
        let sameResult: Bool = runs.allSatisfy { $0.result == first.result }
        let sameObserved: Bool = runs.allSatisfy { $0.observed == first.observed }
        let failedSource: Bool = first.observed == [.failed(.toolCall)]
        try require(sameResult && sameObserved && failedSource,
                    "Text that comes with a tool call changes nothing for \(question.rawValue): \(runs.map(\.result)) \(runs.map(\.observed))")
        let stopped: Bool = pulls.allSatisfy { $0 == 2 }
        try require(stopped, "The chat adapter stops at the first snapshot with a tool call for \(question.rawValue): \(pulls)")
        let replies: [String?] = runs.flatMap { $0.records.map(\.reply) }
        let expected: [String?] = [spoken, spoken, "", ""]
        let sources: Bool = runs.flatMap(\.records).allSatisfy { $0.source == .failed(.toolCall) && $0.question == question }
        try require(replies == expected && sources,
                    "Only the record's reply differs between a tool call with text and one without for \(question.rawValue): \(replies)")
    }
}

@MainActor
private func foregroundReachesStore() async throws {
    let require = NativeTaskFixture.require
    let config = NativeChatConfig(baseURL: URL(string: "https://model.example/v1")!, apiKey: nil, model: "local-model", chatTemplateKwargs: nil)
    let sent = NativeChatRulesCounter()
    let send = SelfTest.authorizationSender(sent)
    let call = [NativeChatStreamSnapshot(content: "", toolCalls: [NativeChatToolCall(id: "post-call", name: send.name,
                                                                                         arguments: "{\"to\":\"orders@seedhouse.test\"}")],
                                         finishReason: "tool_calls")]
    let finished = [NativeChatStreamSnapshot(content: "Done.", toolCalls: [], finishReason: "stop")]
    let store = ChatStore(nativeConfig: config, nativeTransport: ScriptedNativeToolTransport(rounds: [call, finished]),
                          repository: try LocalChatRepository(inMemory: true), nativeEnabledToolIDs: [send.id],
                          nativeToolRegistry: NativeToolRegistry(definitions: [send]), artifactPersistenceEnabled: false)
    let script = NativeAuthorizationScript(.text("not json"))
    store.requestAuthorization = script.transport
    store.permissionCheckSink.start()
    await store.connect()
    store.newConversation()
    try require(store.sendText("Send the seed order to orders@seedhouse.test", fromComposer: true), "The typed message is accepted")
    var waited = 0
    try await Task.sleep(nanoseconds: 20_000_000)
    while store.turnsUnsettled && store.turnConfirmations.isEmpty && waited < 12000 {
        try await Task.sleep(nanoseconds: 10_000_000)
        waited += 1
    }
    let records = store.permissionCheckSink.records
    let asked = records.first { $0.question == .asked }
    let kept: Bool = asked?.source == .failed(.invalidReply) && asked?.reply == "not json" && (asked?.seconds ?? 0) > 0
    try require(kept && script.calls == 1, "A permission question from a chat reply reaches the store's list: \(records)")
}

@MainActor
private func handedOffReachesStore() async throws {
    try await handedOffReachesStore(collecting: true)
    try await handedOffReachesStore(collecting: false)
}

@MainActor
private func handedOffReachesStore(collecting: Bool) async throws {
    let require = NativeTaskFixture.require
    let fixture = NativeInstructionSpentFixture.self
    let chat = try fixture.chat()
    if collecting { chat.store.permissionCheckSink.start() }
    let relay = NativeCompanionWorkerRelay()
    relay.attach(chat.store)
    let wired = relay.environment(database: chat.repository.database)
    var environment = fixture.environment(chat, tools: [fixture.device(chat.device)])
    environment.checkObserved = wired.checkObserved
    environment.checkRecorded = wired.checkRecorded
    _ = try fixture.work(chat, index: 1, said: fixture.typed)
    let done = try await fixture.settle(environment, fixture.model())
    let records = chat.store.permissionCheckSink.records
    let asked = records.first { $0.question == .asked }
    let kept: Bool = collecting ? asked?.source == .model && asked?.reply == fixture.yes : records.isEmpty
    try require(done.state == .completed && kept, "A permission question from handed-off work reaches the same store list: \(records)")
}

@MainActor
private func dshReachesStore() async throws {
    let require = NativeTaskFixture.require
    let store = ChatStore(nativeConfig: SelfTest.chatLedgerConfig, nativeTransport: ScriptedNativeToolTransport(rounds: []),
                          repository: try LocalChatRepository(inMemory: true), nativeEnabledToolIDs: [],
                          nativeToolRegistry: NativeToolRegistry(definitions: []), artifactPersistenceEnabled: false)
    store.permissionCheckSink.start()
    let relay = NativeCompanionWorkerRelay()
    relay.attach(store)
    let unclear = NativeRequestAuthorizer.refusalCheckReply(.unclear)
    let turns = NativeChatRulesCounter()
    var rig = try NativeHandedOffFixture.rig(rules: [.networkSends: .act], ordinals: true, script: { _ in
        turns.hit()
        return turns.count == 1 ? NativeCompanionScriptedModel.call("water_bed", "{\"bed\":\"north\"}", id: "water-1") : .text("Watered the north bed.")
    }, check: { _ in .text(unclear) })
    let wired = relay.environment(database: rig.harness.repository.database)
    rig.harness.environment.checkObserved = wired.checkObserved
    rig.harness.environment.checkRecorded = wired.checkRecorded
    _ = try NativeHandedOffFixture.create(rig, said: NativeHandedOffFixture.said, refusals: NativeCarriedRefusals(items: NativeHandedOffFixture.refused))
    let waiting = try await NativeDSHSelftest.handedOffSettle(rig.harness.environment, rig.model, NativeHandedOffDriverLog())
    let records = store.permissionCheckSink.records
    let ruled = records.first { $0.question == .ruledOut }
    let kept: Bool = ruled?.source == .model && ruled?.reply == unclear
    try require(waiting.state == .needsDecision && kept, "A permission question on the DSH path reaches the store list: \(records)")
}
