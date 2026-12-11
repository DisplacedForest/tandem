import Foundation
import Network

final class ChatLimitsClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Double = 0

    var seconds: Double { lock.withLock { current } }
    func advance(_ by: Double) { lock.withLock { current += by } }
    var clock: NativeChatLimitClock { NativeChatLimitClock { [self] in seconds } }
}

final class ChatLimitsWire: @unchecked Sendable {
    private let lock = NSLock()
    private let listener: NWListener
    private let queue = DispatchQueue(label: "chat-limits-wire")
    private let contentType: String
    private let holdHeaders: Bool
    private let answer: @Sendable (Int, Data) -> Data?
    private var received: [Data] = []
    private var scripted: [NWConnection] = []
    private var headed: Set<ObjectIdentifier> = []
    private var ended: Set<ObjectIdentifier> = []
    private var dropped: Set<ObjectIdentifier> = []
    private var everything: [NWConnection] = []
    private(set) var port: UInt16 = 0

    var base: URL { URL(string: "http://127.0.0.1:\(port)/v1")! }
    var requests: Int { lock.withLock { received.count } }
    var bodies: [Data] { lock.withLock { received } }
    var held: Int { lock.withLock { scripted.count } }
    var closedByClient: Int { lock.withLock { scripted.filter { dropped.contains(ObjectIdentifier($0)) }.count } }

    init(contentType: String = "text/event-stream", holdHeaders: Bool = false,
         answer: @escaping @Sendable (Int, Data) -> Data? = { _, _ in nil }) async throws {
        self.contentType = contentType
        self.holdHeaders = holdHeaders
        self.answer = answer
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let ready = listener
        let gate = NativePiReadyGate()
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        port = try await withCheckedThrowingContinuation { continuation in
            ready.stateUpdateHandler = { state in
                switch state {
                case .ready: gate.finish { continuation.resume(returning: ready.port?.rawValue ?? 0) }
                case .failed(let error): gate.finish { continuation.resume(throwing: error) }
                default: break
                }
            }
            ready.start(queue: queue)
        }
        try NativeTaskFixture.require(port != 0, "The chat limits wire listens")
    }

    func stop() {
        listener.cancel()
        let open = lock.withLock { everything }
        open.forEach { $0.cancel() }
    }

    func send(_ bytes: Data) {
        guard let connection = lock.withLock({ scripted.last }) else { return }
        head(connection)
        var frame = Data(String(bytes.count, radix: 16).utf8)
        frame.append(Data("\r\n".utf8))
        frame.append(bytes)
        frame.append(Data("\r\n".utf8))
        connection.send(content: frame, completion: .idempotent)
    }

    func end() {
        guard let connection = lock.withLock({ scripted.last }) else { return }
        head(connection)
        _ = lock.withLock { ended.insert(ObjectIdentifier(connection)) }
        connection.send(content: Data("0\r\n\r\n".utf8), completion: .contentProcessed { _ in connection.cancel() })
    }

    private func head(_ connection: NWConnection) {
        let first = lock.withLock { headed.insert(ObjectIdentifier(connection)).inserted }
        guard first else { return }
        let head = "HTTP/1.1 200 OK\r\nContent-Type: \(contentType)\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8), completion: .idempotent)
    }

    private func accept(_ connection: NWConnection) {
        lock.withLock { everything.append(connection) }
        connection.start(queue: queue)
        read(connection, Data())
    }

    private func read(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self).lowercased()
                let length = head.split(separator: "\r\n").first { $0.hasPrefix("content-length:") }
                    .flatMap { Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) } ?? 0
                let body = buffer[end.upperBound...]
                if !head.hasPrefix("post ") {
                    let refusal = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    connection.send(content: Data(refusal.utf8), completion: .contentProcessed { _ in connection.cancel() })
                    return
                }
                if body.count >= length {
                    respond(connection, Data(body.prefix(length)))
                    return
                }
            }
            guard !complete, error == nil else { return }
            read(connection, buffer)
        }
    }

    private func respond(_ connection: NWConnection, _ body: Data) {
        let index = lock.withLock { () -> Int in
            received.append(body)
            return received.count - 1
        }
        if let canned = answer(index, body) {
            lock.withLock { scripted.append(connection) }
            send(canned)
            end()
            return
        }
        lock.withLock { scripted.append(connection) }
        if !holdHeaders { head(connection) }
        watchClose(connection)
    }

    private func watchClose(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] _, _, complete, error in
            guard let self else { return }
            if complete || error != nil {
                let id = ObjectIdentifier(connection)
                lock.withLock { if !ended.contains(id) { dropped.insert(id) } }
                return
            }
            watchClose(connection)
        }
    }

    static func event(_ delta: [String: Any], finish: String? = nil) -> Data { TaskLimitsWire.event(delta, finish: finish) }
    static let done = TaskLimitsWire.done
    static let opening = event(["role": "assistant", "content": ""])
    static let keepAlive = Data(": keep-alive\n\n".utf8)
    static let bareLine = Data("\n".utf8)
    static let nothing = Data("data: {\"choices\":[{\"index\":0,\"delta\":{}}]}\n\n".utf8)

    static let quarter = 64 * 1024
    static func text(_ value: String) -> Data { event(["content": value]) }
    static func filler(_ letter: String) -> String { String(repeating: letter, count: quarter) }
    static func thinking(_ value: String) -> Data { event(["reasoning_content": value]) }
    static func finished(_ reason: String = "stop") -> Data { event([:], finish: reason) + done }

    static func call(_ id: String, _ name: String, _ arguments: String) -> Data {
        event(["tool_calls": [["index": 0, "id": id, "type": "function", "function": ["name": name, "arguments": arguments]]]])
    }

    static func whole(_ content: String, calls: [NativeChatToolCall] = [], finish: String = "stop") -> Data {
        var stream = opening + text(content)
        for (index, call) in calls.enumerated() {
            stream += event(["tool_calls": [["index": index, "id": call.id, "type": "function",
                                             "function": ["name": call.name, "arguments": call.arguments]]]])
        }
        return stream + finished(calls.isEmpty ? finish : "tool_calls")
    }
}

final class ChatLimitsRun<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [Element] = []
    private var outcome: Result<Void, Error>?
    private var task: Task<Void, Never>?

    init(_ stream: AsyncThrowingStream<Element, Error>) {
        task = Task { [self] in
            do {
                for try await element in stream { lock.withLock { seen.append(element) } }
                lock.withLock { outcome = .success(()) }
            } catch {
                lock.withLock { outcome = .failure(error) }
            }
        }
    }

    var count: Int { lock.withLock { seen.count } }
    var last: Element? { lock.withLock { seen.last } }
    var all: [Element] { lock.withLock { seen } }
    var ended: Bool { lock.withLock { outcome != nil } }
    var failure: Error? {
        lock.withLock {
            if case .failure(let error)? = outcome { return error }
            return nil
        }
    }
    var succeeded: Bool {
        lock.withLock {
            if case .success? = outcome { return true }
            return false
        }
    }
    var limit: NativeChatLimit? { (failure as? NativeChatLimitError)?.limit }

    func cancel() { task?.cancel() }
}

actor ChatLimitsLedger {
    var runs = 0
    var gate = false
    func ran() { runs += 1 }
    func open() { gate = true }
}

@MainActor
enum ChatRequestLimitsSelftest {
    static let require = NativeTaskFixture.require

    static func run() async throws {
        try limitsFromEnvironment()
        try watchPhases()
        try await firstLineLimit()
        try await quietLimit()
        try await steadyForAnHour()
        try await signsOfLifeHoldOpen()
        try await rejectedLinesFail()
        try await thinkingHoldsOpen()
        try await notStreamed()
        try await sizeCap()
        try await stopAtEachPhase()
        try await toolRoundsEachWait()
        try await toolCallStopped()
        try await toolCallOverCap()
        try await closingAnswer()
        try await sharingTheModel()
        try await savedEndings()
        print("  chat request limits OK (connect, first line and quiet waits; any line keeps a reply open; no total; 4 MiB cap; Stop closes the request; the model is shared and released)")
    }

    static func eventually(_ what: String, seconds: Double = 60, _ condition: () async -> Bool) async throws {
        let until = ContinuousClock.now.advanced(by: .seconds(seconds))
        while ContinuousClock.now < until {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw NativeTaskFixture.Failure.assertion(what)
    }

    static func holds(_ what: String, seconds: Double = 0.3, _ condition: () -> Bool) async throws {
        let until = ContinuousClock.now.advanced(by: .seconds(seconds))
        while ContinuousClock.now < until {
            try require(condition(), what)
            try await Task.sleep(for: .milliseconds(10))
        }
        try require(condition(), what)
    }

    static func settle() async { try? await Task.sleep(for: .milliseconds(60)) }

    static func client(_ wire: ChatLimitsWire, _ clock: ChatLimitsClock, streaming: Bool = true,
                       limits: NativeChatTransportLimits = NativeChatTransportLimits(environment: [:]),
                       admission: NativeInferenceAdmission? = nil) -> NativeChatClient {
        let config = NativeChatConfig(baseURL: wire.base, apiKey: nil, model: "limits-model", chatTemplateKwargs: nil, streaming: streaming)
        return NativeChatClient(config: config, session: OutboundGuard.session(configuration: .ephemeral),
                                admission: admission, limits: limits, clock: clock.clock)
    }

    static func ask(_ client: NativeChatClient) -> ChatLimitsRun<NativeChatStreamSnapshot> {
        ChatLimitsRun(client.stream(messages: [NativeChatMessage(role: "user", content: "Write a long piece.")],
                                    model: "limits-model", tools: []))
    }

    static func started(_ wire: ChatLimitsWire, count: Int = 1) async throws {
        try await eventually("The request reaches the scripted server") { wire.held >= count }
        await settle()
    }

    static func line(_ wire: ChatLimitsWire, _ bytes: Data, _ run: ChatLimitsRun<NativeChatStreamSnapshot>, yields: Bool = true) async throws {
        let before = run.count
        wire.send(bytes)
        if yields {
            do {
                try await eventually("A scripted line reaches the reply") { run.count > before || run.ended }
            } catch {
                throw NativeTaskFixture.Failure.assertion("A scripted line reaches the reply: \(String(decoding: bytes.prefix(80), as: UTF8.self)) after \(before) lines, held \(wire.held), ended \(run.ended) \(String(describing: run.failure))")
            }
        } else {
            await settle()
        }
    }

    static func limitsFromEnvironment() throws {
        let defaults = NativeChatTransportLimits(environment: [:])
        try require(defaults == NativeChatTransportLimits(connect: 10, firstLine: 120, quiet: 120),
                    "Chat waits default to 10, 120 and 120 seconds")
        let tuned = NativeChatTransportLimits(environment: [
            NativeChatTransportLimits.connectSetting: "4", NativeChatTransportLimits.firstLineSetting: " 300 ",
            NativeChatTransportLimits.quietSetting: "75.5"])
        try require(tuned == NativeChatTransportLimits(connect: 4, firstLine: 300, quiet: 75.5), "Each chat wait reads its own setting")
        let invalid = NativeChatTransportLimits(environment: [
            NativeChatTransportLimits.connectSetting: "0", NativeChatTransportLimits.firstLineSetting: "soon",
            NativeChatTransportLimits.quietSetting: "inf"])
        try require(invalid == defaults, "Unusable chat settings keep the defaults")
        try require(NativeTaskTransportLimits(environment: [:]) == NativeTaskTransportLimits(connectAndSend: 10, firstReply: 180, replyIdle: 45, request: 600),
                    "The waits for other work are unchanged")
        let client = NativeChatClient(config: NativeChatConfig(baseURL: URL(string: "http://127.0.0.1:9/v1")!, apiKey: nil,
                                                               model: "m", chatTemplateKwargs: nil), limits: defaults)
        let timeout = try client.request(messages: [NativeChatMessage(role: "user", content: "Hi")], model: "m").timeoutInterval
        try require(timeout > defaults.quiet && timeout > defaults.firstLine && timeout == 150,
                    "The connection's own no-data timer sits past every chat wait, so the chat wait fires first: \(timeout)")
    }

    static func watchPhases() throws {
        let clock = ChatLimitsClock()
        let watch = NativeChatLineWatch(limits: NativeChatTransportLimits(environment: [:]), clock: clock.clock, expectedBytes: 10)
        clock.advance(9.9)
        try require(watch.expired() == nil, "Connecting is not ended before 10 seconds")
        clock.advance(0.1)
        try require(watch.expired()?.limit == .connect, "Connecting ends at 10 seconds")
        let sent = NativeChatLineWatch(limits: NativeChatTransportLimits(environment: [:]), clock: clock.clock, expectedBytes: 10)
        clock.advance(5)
        sent.connected()
        clock.advance(119)
        try require(sent.expired() == nil, "No line for 119 seconds after sending is not ended")
        clock.advance(1)
        try require(sent.expired()?.limit == .firstLine, "No line for 120 seconds after sending ends at the first-line wait")
        sent.line()
        clock.advance(119.9)
        try require(sent.expired() == nil, "A line restarts the wait")
        clock.advance(0.1)
        try require(sent.expired()?.limit == .quiet, "Quiet for 120 seconds after a line ends at the quiet wait")
    }

    static func firstLineLimit() async throws {
        let wire = try await ChatLimitsWire()
        defer { wire.stop() }
        let clock = ChatLimitsClock()
        let run = ask(client(wire, clock))
        try await started(wire)
        clock.advance(119)
        try await holds("No line at all for 119 seconds does not end the request") { !run.ended }
        clock.advance(1)
        try await eventually("No line at all for 120 seconds ends the request") { run.ended }
        try require(run.limit == .firstLine && !(run.failure is URLError),
                    "It ends by the first-line wait, named as such, not by the connection timer: \(String(describing: run.failure))")
        try require(run.failure?.localizedDescription == "The request to the model took too long. Try again.",
                    "The ending reads as the existing line: \(run.failure?.localizedDescription ?? "-")")
        try await eventually("The ended request closes its connection") { wire.closedByClient == 1 }
    }

    static func quietLimit() async throws {
        let wire = try await ChatLimitsWire()
        defer { wire.stop() }
        let clock = ChatLimitsClock()
        let run = ask(client(wire, clock))
        try await started(wire)
        try await line(wire, ChatLimitsWire.opening, run)
        clock.advance(30)
        try await line(wire, ChatLimitsWire.text("The first part"), run)
        clock.advance(119)
        try await holds("No bytes at all for 119 seconds after a line does not end the request") { !run.ended }
        clock.advance(1)
        try await eventually("No bytes at all for 120 seconds after the last line ends the request") { run.ended }
        try require(run.limit == .quiet && !(run.failure is URLError),
                    "It ends by the quiet wait counted from the last line, not by the connection timer: \(String(describing: run.failure))")
        try require(run.last?.content == "The first part", "The text so far is kept: \(run.last?.content ?? "-")")
    }

    static func steadyForAnHour() async throws {
        let wire = try await ChatLimitsWire()
        defer { wire.stop() }
        let clock = ChatLimitsClock()
        let run = ask(client(wire, clock))
        try await started(wire)
        try await line(wire, ChatLimitsWire.opening, run)
        for index in 0..<360 {
            clock.advance(10)
            try await line(wire, ChatLimitsWire.text("w\(index) "), run)
        }
        try require(!run.ended && clock.seconds >= 3600,
                    "Steady writing past 120 seconds, past 300 seconds, and for an hour is still running: \(String(describing: run.failure))")
        wire.send(ChatLimitsWire.finished("length"))
        try await eventually("The provider's output limit ends the reply") { run.ended }
        try require(run.succeeded && run.last?.finishReason == "length" && run.last?.content.hasPrefix("w0 w1 ") == true,
                    "The output limit arrives as the length finish reason with the text kept: \(String(describing: run.failure))")
    }

    static func signsOfLifeHoldOpen() async throws {
        let kinds: [(String, Data, Bool)] = [
            ("keep-alive comment lines", ChatLimitsWire.keepAlive, false),
            ("empty lines of data", ChatLimitsWire.opening, true),
            ("bare line breaks", ChatLimitsWire.bareLine, false),
            ("data lines with nothing after the colon", Data("data:\n\n".utf8), false),
            ("events that add nothing", ChatLimitsWire.nothing, true),
            ("tool-call entries with no new text", ChatLimitsWire.call("call-1", "look", ""), true),
        ]
        for (label, bytes, yields) in kinds {
            let wire = try await ChatLimitsWire()
            defer { wire.stop() }
            let clock = ChatLimitsClock()
            let run = ask(client(wire, clock))
            try await started(wire)
            try await line(wire, ChatLimitsWire.opening, run)
            try await line(wire, ChatLimitsWire.text("Hi"), run)
            let steps = yields ? 60 : 6
            for _ in 0..<steps {
                clock.advance(60)
                try await line(wire, bytes, run, yields: yields)
            }
            try require(!run.ended, "\(label.capitalized) alone hold a request open past the quiet wait: \(String(describing: run.failure))")
            clock.advance(119)
            try await holds("\(label.capitalized): still open 119 seconds after the last one") { !run.ended }
            wire.send(label.hasPrefix("tool") ? ChatLimitsWire.call("call-1", "look", "{}") + ChatLimitsWire.finished("tool_calls")
                                              : ChatLimitsWire.finished())
            try await eventually("\(label.capitalized): the reply then finishes") { run.ended }
            try require(run.succeeded && run.last?.content == "Hi", "\(label.capitalized): the reply finishes whole: \(String(describing: run.failure))")
        }
    }

    static func rejectedLinesFail() async throws {
        let shapes: [(String, Data, (Error?) -> Bool)] = [
            ("An unreadable event", Data("data: {broken\n\n".utf8), { ($0 as? NativeChatClient.ClientError) == .malformedEvent }),
            ("An error event", Data("data: {\"error\":{\"message\":\"Model overloaded\",\"code\":503}}\n\n".utf8), {
                if case .provider? = $0 as? NativeChatClient.ClientError { return true }
                return false
            }),
            ("An event with no choices", Data("data: {\"object\":\"chat.completion.chunk\"}\n\n".utf8), { ($0 as? NativeChatClient.ClientError) == .malformedEvent }),
        ]
        for (label, bytes, matches) in shapes {
            let wire = try await ChatLimitsWire()
            defer { wire.stop() }
            let clock = ChatLimitsClock()
            let run = ask(client(wire, clock))
            try await started(wire)
            try await line(wire, ChatLimitsWire.opening, run)
            wire.send(bytes)
            try await eventually("\(label) fails the request at once, with no time passing") { run.ended }
            try require(clock.seconds == 0 && matches(run.failure), "\(label) fails the request: \(String(describing: run.failure))")
        }
    }

    static func thinkingHoldsOpen() async throws {
        let wire = try await ChatLimitsWire()
        defer { wire.stop() }
        let clock = ChatLimitsClock()
        let run = ask(client(wire, clock))
        try await started(wire)
        try await line(wire, ChatLimitsWire.opening, run)
        for index in 0..<40 {
            clock.advance(60)
            try await line(wire, ChatLimitsWire.thinking("considering lighthouses \(index). "), run)
        }
        try require(!run.ended, "Thinking alone holds a request open for 40 minutes: \(String(describing: run.failure))")
        try await line(wire, ChatLimitsWire.text("The answer."), run)
        wire.send(ChatLimitsWire.finished())
        try await eventually("The reply finishes after thinking") { run.ended }
        try require(run.succeeded && run.last?.content == "The answer."
                    && !run.all.contains { $0.content.contains("considering") },
                    "None of the thinking reaches the reply text: \(run.last?.content ?? "-")")
    }

    static func notStreamed() async throws {
        let roomy = NativeChatTransportLimits(connect: 10, firstLine: 300, quiet: 120)
        let wire = try await ChatLimitsWire(contentType: "application/json", holdHeaders: true)
        defer { wire.stop() }
        let clock = ChatLimitsClock()
        let run = ask(client(wire, clock, streaming: false, limits: roomy))
        try await started(wire)
        clock.advance(200)
        try await holds("A response not streamed is still awaited 200 seconds after sending, past the old 120 second total") { !run.ended }
        let words = String(repeating: "lighthouse ", count: 2000)
        wire.send(TaskReplyCauseWire.choice(words, finish: "stop"))
        wire.end()
        try await eventually("The whole response arrives") { run.ended }
        try require(run.succeeded && run.last?.content == words, "The late whole response is kept whole: \(String(describing: run.failure))")
        let sent = wire.bodies.first.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        try require(sent?["stream"] as? Bool == false, "Streaming off sends a request that is not streamed")

        let never = try await ChatLimitsWire(contentType: "application/json", holdHeaders: true)
        defer { never.stop() }
        let neverClock = ChatLimitsClock()
        let waiting = ask(client(never, neverClock, streaming: false, limits: roomy))
        try await started(never)
        neverClock.advance(299)
        try await holds("A response not streamed is not ended before the first-line wait") { !waiting.ended }
        neverClock.advance(1)
        try await eventually("A response that never arrives ends at the first-line wait") { waiting.ended }
        try require(waiting.limit == .firstLine, "It ends by the first-line wait: \(String(describing: waiting.failure))")
    }

    static func sizeCap() async throws {
        let cap = NativeChatClient.maximumReplyBytes
        let megabyte = 1024 * 1024
        let wire = try await ChatLimitsWire()
        defer { wire.stop() }
        let clock = ChatLimitsClock()
        let run = ask(client(wire, clock))
        try await started(wire)
        try await line(wire, ChatLimitsWire.opening, run)
        for _ in 0..<64 { try await line(wire, ChatLimitsWire.text(ChatLimitsWire.filler("a")), run) }
        try require(!run.ended && run.last?.content.utf8.count == cap, "A reply of exactly 4 MiB is still held")
        wire.send(ChatLimitsWire.text("b"))
        try await eventually("Passing 4 MiB ends the request") { run.ended }
        try require(run.limit == .sizeCap && run.last?.content.utf8.count == cap,
                    "The request ends at the cap with the text so far kept: \(String(describing: run.failure))")
        try require(run.failure?.localizedDescription == ReplyStatus.unfinished, "The cap reads as an existing line")

        let mixed = try await ChatLimitsWire()
        defer { mixed.stop() }
        let mixedRun = ask(client(mixed, ChatLimitsClock()))
        try await started(mixed)
        try await line(mixed, ChatLimitsWire.opening, mixedRun)
        for _ in 0..<48 { try await line(mixed, ChatLimitsWire.thinking(ChatLimitsWire.filler("t")), mixedRun) }
        for _ in 0..<8 { try await line(mixed, ChatLimitsWire.text(ChatLimitsWire.filler("c")), mixedRun) }
        mixed.send(ChatLimitsWire.call("call-1", "look", ChatLimitsWire.filler("x")))
        for _ in 0..<15 { mixed.send(ChatLimitsWire.event(["tool_calls": [["index": 0, "function": ["arguments": ChatLimitsWire.filler("x")]]]])) }
        try await eventually("Reply text, thinking and tool call text together past 4 MiB end the request") { mixedRun.ended }
        try require(mixedRun.limit == .sizeCap && mixedRun.last?.content.utf8.count == megabyte / 2
                    && mixedRun.all.allSatisfy { !$0.content.contains("t") },
                    "Thinking and the arriving call count toward the cap, and neither reaches the text: \(String(describing: mixedRun.failure))")
    }

    static func stopAtEachPhase() async throws {
        let phases: [(String, [Data])] = [
            ("before the first event", []),
            ("while thinking", [ChatLimitsWire.opening, ChatLimitsWire.thinking("hmm")]),
            ("mid-reply", [ChatLimitsWire.opening, ChatLimitsWire.text("Partly written")]),
            ("while a tool call is still being written", [ChatLimitsWire.opening, ChatLimitsWire.opening, ChatLimitsWire.opening]),
        ]
        for (label, lines) in phases {
            let wire = try await ChatLimitsWire()
            defer { wire.stop() }
            let clock = ChatLimitsClock()
            let run = ask(client(wire, clock))
            try await started(wire)
            for bytes in lines {
                clock.advance(10)
                try await line(wire, bytes, run)
            }
            let before = run.all
            let pressed = ContinuousClock.now
            run.cancel()
            try await eventually("Stop \(label) closes the model request's connection", seconds: 2) { wire.closedByClient == 1 }
            let closed = nativeTaskSeconds(pressed.duration(to: .now))
            wire.send(ChatLimitsWire.text("late"))
            await settle()
            try require(run.all == before && closed < 2, "Stop \(label) adds no text after the press (\(closed) s)")
        }
    }

    static func lookLoop(_ wire: ChatLimitsWire, _ clock: ChatLimitsClock, ledger: ChatLimitsLedger, waits: Bool = false,
                         companion: Bool = false) -> ChatLimitsRun<NativeToolTurnSnapshot> {
        let look = NativeToolDefinition(id: "fixture-look", name: "look", title: "Read notes", description: "Read the shared notes",
            parameters: .object(["type": .string("object")]), confirmation: .none, timeout: .seconds(600), effect: .read,
            isAvailable: { true }, execute: { _ in
                await ledger.ran()
                if waits {
                    while !(await ledger.gate) { try await Task.sleep(for: .milliseconds(5)) }
                }
                return .object(["page": .string("Last frost: April 20")])
            })
        let loop = NativeToolLoop(transport: client(wire, clock), registry: NativeToolRegistry(definitions: [look])).inCompanionThread(companion)
        return ChatLimitsRun(loop.stream(messages: [NativeChatMessage(role: "system", content: "Answer plainly."),
                                                    NativeChatMessage(role: "user", content: "Look it up.")],
                                         model: "limits-model", enabledToolIDs: ["fixture-look"]))
    }

    static func toolRoundsEachWait() async throws {
        let wire = try await ChatLimitsWire()
        defer { wire.stop() }
        let clock = ChatLimitsClock()
        let ledger = ChatLimitsLedger()
        let run = lookLoop(wire, clock, ledger: ledger)
        try await started(wire)
        wire.send(ChatLimitsWire.opening)
        for _ in 0..<10 {
            clock.advance(10)
            wire.send(ChatLimitsWire.opening)
            await settle()
        }
        try require(!run.ended, "A round of 100 seconds of empty lines every ten seconds is still open")
        wire.send(ChatLimitsWire.call("call-1", "look", "{}") + ChatLimitsWire.finished("tool_calls"))
        try await eventually("The whole tool call runs") { await ledger.runs == 1 }
        try await started(wire, count: 2)
        clock.advance(119)
        try await holds("The second round gets its own first-line wait, 219 seconds into the turn") { !run.ended }
        wire.send(ChatLimitsWire.whole("Last frost is April 20."))
        try await eventually("The second round answers") { run.ended }
        try require(run.succeeded && run.last?.content.contains("Last frost is April 20.") == true,
                    "Several rounds each get their own wait and the turn completes: \(String(describing: run.failure))")

        let silent = try await ChatLimitsWire()
        defer { silent.stop() }
        let silentClock = ChatLimitsClock()
        let silentLedger = ChatLimitsLedger()
        let silentRun = lookLoop(silent, silentClock, ledger: silentLedger)
        try await started(silent)
        silent.send(ChatLimitsWire.call("call-1", "look", "{}") + ChatLimitsWire.finished("tool_calls"))
        try await started(silent, count: 2)
        silentClock.advance(120)
        try await eventually("A second round with no line at all ends at its first-line wait") { silentRun.ended }
        try require((silentRun.failure as? NativeChatLimitError)?.limit == .firstLine, "The second round names its wait")
    }

    static func toolCallStopped() async throws {
        let wire = try await ChatLimitsWire()
        defer { wire.stop() }
        let clock = ChatLimitsClock()
        let ledger = ChatLimitsLedger()
        let run = lookLoop(wire, clock, ledger: ledger)
        try await started(wire)
        wire.send(ChatLimitsWire.opening + ChatLimitsWire.call("call-1", "look", ""))
        for _ in 0..<3 {
            clock.advance(10)
            wire.send(ChatLimitsWire.opening)
            await settle()
        }
        run.cancel()
        try await eventually("Stop while the call is still being written closes the request", seconds: 2) { wire.closedByClient == 1 }
        wire.send(ChatLimitsWire.call("call-1", "look", "{}") + ChatLimitsWire.finished("tool_calls"))
        await settle()
        try require(await ledger.runs == 0 && wire.requests == 1, "The half-written call is never run and nothing else is asked")

        let running = try await ChatLimitsWire()
        defer { running.stop() }
        let runningLedger = ChatLimitsLedger()
        let busy = lookLoop(running, ChatLimitsClock(), ledger: runningLedger, waits: true)
        try await started(running)
        running.send(ChatLimitsWire.whole("", calls: [NativeChatToolCall(id: "call-1", name: "look", arguments: "{}")]))
        try await eventually("The tool is running") { await runningLedger.runs == 1 }
        busy.cancel()
        await runningLedger.open()
        await settle()
        try require(running.requests == 1, "Stop during a running tool starts no new model request")
    }

    static func toolCallOverCap() async throws {
        let wire = try await ChatLimitsWire()
        defer { wire.stop() }
        let ledger = ChatLimitsLedger()
        let run = lookLoop(wire, ChatLimitsClock(), ledger: ledger)
        try await started(wire)
        wire.send(ChatLimitsWire.opening + ChatLimitsWire.text("Looking."))
        let piece = ChatLimitsWire.filler("y")
        wire.send(ChatLimitsWire.call("call-1", "look", "{\"q\":\"" + piece))
        for _ in 0..<79 { wire.send(ChatLimitsWire.event(["tool_calls": [["index": 0, "function": ["arguments": piece]]]])) }
        try await eventually("A tool call past 4 MiB ends the request as it arrives", seconds: 60) { run.ended }
        await settle()
        let ran = await ledger.runs
        try require((run.failure as? NativeChatLimitError)?.limit == .sizeCap && ran == 0
                    && run.last?.content.contains("Looking.") == true,
                    "The call still arriving is not run and the text so far is kept: \(String(describing: run.failure))")
    }

    static func closingAnswer() async throws {
        let twice = [NativeChatToolCall(id: "same", name: "look", arguments: "{}"), NativeChatToolCall(id: "same", name: "look", arguments: "{}")]
        let first: @Sendable (Int, Data) -> Data? = { index, _ in index == 0 ? ChatLimitsWire.whole("Checking.", calls: twice) : nil }
        for companion in [false, true] {
            let wire = try await ChatLimitsWire(answer: first)
            defer { wire.stop() }
            let clock = ChatLimitsClock()
            let run = lookLoop(wire, clock, ledger: ChatLimitsLedger(), companion: companion)
            try await started(wire, count: 2)
            try await eventually("The closing answer is asked with no tools") {
                wire.bodies.count == 2 && (try? JSONSerialization.jsonObject(with: wire.bodies[1]) as? [String: Any])?["tools"] == nil
            }
            wire.send(ChatLimitsWire.opening)
            var written = ""
            for index in 0..<20 {
                await settle()
                clock.advance(15)
                let part = String(repeating: "\(index % 10)", count: 5000)
                written += part
                wire.send(ChatLimitsWire.text(part))
            }
            await settle()
            try require(!run.ended && clock.seconds >= 300, "A closing answer written for 300 seconds, past the old 20 seconds, is still running: \(String(describing: run.failure))")
            wire.send(ChatLimitsWire.finished())
            try await eventually("The closing answer finishes") { run.ended }
            try require(run.succeeded && run.last?.isPartial == false && run.last?.content.contains(written) == true && written.utf8.count > 65536,
                        "A closing answer over 65536 bytes is kept whole (\(companion ? "companion" : "ordinary chat")): \(String(describing: run.failure))")
        }

        let capped = try await ChatLimitsWire(answer: first)
        defer { capped.stop() }
        let cappedRun = lookLoop(capped, ChatLimitsClock(), ledger: ChatLimitsLedger())
        try await started(capped, count: 2)
        capped.send(ChatLimitsWire.opening)
        for _ in 0..<80 { capped.send(ChatLimitsWire.text(ChatLimitsWire.filler("z"))) }
        try await eventually("A closing answer past 4 MiB ends", seconds: 60) { cappedRun.ended }
        try require((cappedRun.failure as? NativeChatLimitError)?.limit == .sizeCap && cappedRun.last?.isPartial == true
                    && (cappedRun.last?.content.utf8.count ?? 0) >= 1024 * 1024,
                    "A closing answer past 4 MiB ends as it accumulates and keeps its text: \(String(describing: cappedRun.failure))")

        let stopped = try await ChatLimitsWire(answer: first)
        defer { stopped.stop() }
        let stoppedRun = lookLoop(stopped, ChatLimitsClock(), ledger: ChatLimitsLedger())
        try await started(stopped, count: 2)
        stopped.send(ChatLimitsWire.opening + ChatLimitsWire.text("Half of the closing answer"))
        await settle()
        try require(!stoppedRun.ended, "The closing answer is still arriving")
        let before = stoppedRun.all
        stoppedRun.cancel()
        try await eventually("Stop in the closing answer closes its request", seconds: 2) { stopped.closedByClient == 1 }
        stopped.send(ChatLimitsWire.text(" and more"))
        await settle()
        try require(stoppedRun.all == before, "Stop in the closing answer adds no text after the press")
    }

    static func sharingTheModel() async throws {
        let arbiter = NativeInferenceArbiter(cooldown: 0)
        let admission = NativeInferenceAdmission.local(arbiter)
        let wire = try await ChatLimitsWire()
        defer { wire.stop() }
        let resource = try NativeInferenceAdmission.resource(for: wire.base)
        let clock = ChatLimitsClock()
        let running = try await arbiter.acquire(resource: resource, priority: .background, queueSeconds: 1)
        let long = ask(client(wire, clock, admission: admission))
        try await started(wire)
        try require(await arbiter.activeCounts(resource: resource) == (1, true),
                    "A chat reply is admitted at once while other work already running holds the model")
        await arbiter.release(running)
        let admitted = ChatLimitsLedger()
        let background = Task {
            try await admission.perform(endpoint: wire.base, priority: .background, requestedSeconds: 30, queueSeconds: 20) { _ in
                await admitted.ran()
                return "done"
            }
        }
        try await line(wire, ChatLimitsWire.opening, long)
        for _ in 0..<5 {
            clock.advance(60)
            try await line(wire, ChatLimitsWire.text("more "), long)
        }
        try await holds("New other work waits while a long chat reply holds the model") { !long.ended }
        try require(await admitted.runs == 0, "The waiting work has not started")
        let second = try await ChatLimitsWire()
        defer { second.stop() }
        let other = ask(client(second, ChatLimitsClock(), admission: admission))
        try await eventually("A second chat reply is admitted at once") { second.held == 1 }
        second.send(ChatLimitsWire.whole("Short."))
        try await eventually("The second chat reply finishes") { other.ended }
        try require(await admitted.runs == 0, "The other work still waits while the long reply holds the model")
        wire.send(ChatLimitsWire.finished())
        try await eventually("The long reply finishes") { long.ended }
        try await eventually("The waiting work is admitted once chat releases the model") { await admitted.runs == 1 }
        try require(try await background.value == "done", "The waiting work runs to its result")

        let endings: [(String, (ChatLimitsWire, ChatLimitsClock, ChatLimitsRun<NativeChatStreamSnapshot>) async throws -> Void)] = [
            ("finish", { wire, _, _ in wire.send(ChatLimitsWire.whole("Done.")) }),
            ("the first-line wait", { _, clock, _ in clock.advance(120) }),
            ("the quiet wait", { wire, clock, run in
                try await line(wire, ChatLimitsWire.opening, run)
                clock.advance(120)
            }),
            ("the size cap", { wire, _, _ in
                wire.send(ChatLimitsWire.opening)
                for _ in 0..<80 { wire.send(ChatLimitsWire.text(ChatLimitsWire.filler("s"))) }
            }),
            ("Stop", { _, _, run in run.cancel() }),
        ]
        for (label, end) in endings {
            let endingWire = try await ChatLimitsWire()
            defer { endingWire.stop() }
            let endingClock = ChatLimitsClock()
            let endingResource = try NativeInferenceAdmission.resource(for: endingWire.base)
            let run = ask(client(endingWire, endingClock, admission: admission))
            try await started(endingWire)
            try require(await arbiter.activeCounts(resource: endingResource).foreground == 1, "A chat reply holds the model (\(label))")
            try await end(endingWire, endingClock, run)
            try await eventually("The model is released when a reply ends by \(label)") {
                await arbiter.activeCounts(resource: endingResource).foreground == 0
            }
        }
    }

    static func savedEndings() async throws {
        try await savedEnding("the quiet wait", expected: "The request to the model took too long. Try again.", kept: "The first part") { wire, clock, _ in
            wire.send(ChatLimitsWire.opening + ChatLimitsWire.text("The first part"))
            await settle()
            clock.advance(120)
        }
        try await savedEnding("the output limit", expected: ReplyStatus.unfinished, kept: "Cut off at the") { wire, _, _ in
            wire.send(ChatLimitsWire.opening + ChatLimitsWire.text("Cut off at the") + ChatLimitsWire.finished("length"))
        }
        try await savedEnding("the size cap", expected: ReplyStatus.unfinished, kept: ChatLimitsWire.filler("k")) { wire, _, _ in
            wire.send(ChatLimitsWire.opening)
            for _ in 0..<80 { wire.send(ChatLimitsWire.text(ChatLimitsWire.filler("k"))) }
        }
        try await savedEnding("Stop with several megabytes held", expected: ReplyStatus.stopped, kept: ChatLimitsWire.filler("m")) { wire, _, store in
            wire.send(ChatLimitsWire.opening)
            for _ in 0..<48 { wire.send(ChatLimitsWire.text(ChatLimitsWire.filler("m"))) }
            try await eventually("Several megabytes are on screen") {
                (store.selected?.messages.last?.text.utf8.count ?? 0) >= 3 * 1024 * 1024
            }
            guard let reply = store.selected?.messages.last else { return }
            let pressed = ContinuousClock.now
            store.stopAnswer(reply.id)
            let took = nativeTaskSeconds(pressed.duration(to: .now))
            try require(took < 1, "Stop answers at once with several megabytes held: \(took) s")
            try await eventually("Stop closes the request", seconds: 2) { wire.closedByClient == 1 }
            wire.send(ChatLimitsWire.text("after Stop"))
            await settle()
        }

        let wire = try await ChatLimitsWire(answer: { index, _ in index == 0 ? nil : ChatLimitsWire.whole("A title") })
        defer { wire.stop() }
        let clock = ChatLimitsClock()
        let (store, repository) = try chatStore(wire, clock)
        store.newConversation()
        store.sendText("Think, then answer.")
        try await started(wire)
        wire.send(ChatLimitsWire.opening + ChatLimitsWire.thinking("private reasoning"))
        for _ in 0..<5 {
            clock.advance(60)
            wire.send(ChatLimitsWire.thinking(" more reasoning"))
            await settle()
        }
        wire.send(ChatLimitsWire.text("Plain answer.") + ChatLimitsWire.finished())
        try await eventually("The reply after thinking completes") { store.selected?.messages.last?.state == .complete }
        let saved = try repository.messages(conversationID: store.selectedID!).last
        try require(saved?.text == "Plain answer." && store.selected?.messages.last?.text == "Plain answer.",
                    "Thinking is never shown or saved as reply text: \(saved?.text ?? "-")")
    }

    static func chatStore(_ wire: ChatLimitsWire, _ clock: ChatLimitsClock) throws -> (ChatStore, LocalChatRepository) {
        let repository = try LocalChatRepository(inMemory: true)
        let transport = client(wire, clock)
        let store = ChatStore(nativeConfig: transport.config, nativeTransport: transport, repository: repository,
                              artifactPersistenceEnabled: false)
        return (store, repository)
    }

    static func savedEnding(_ label: String, expected: String, kept: String,
                            _ end: (ChatLimitsWire, ChatLimitsClock, ChatStore) async throws -> Void) async throws {
        let wire = try await ChatLimitsWire()
        defer { wire.stop() }
        let clock = ChatLimitsClock()
        let (store, repository) = try chatStore(wire, clock)
        store.newConversation()
        store.sendText("Write a long piece.")
        try await started(wire)
        try await end(wire, clock, store)
        try await eventually("A reply ended by \(label) is saved") {
            !store.generating && store.selected?.messages.last?.state == .interrupted
        }
        let shown = store.selected?.messages.last
        let saved = try repository.messages(conversationID: store.selectedID!).last
        try require(shown?.failure == expected && saved?.failure == expected && saved?.state == .interrupted,
                    "A reply ended by \(label) is saved interrupted with an existing status line: \(shown?.failure ?? "-")")
        try require(shown?.text.hasPrefix(kept) == true && saved?.text == shown?.text && shown?.text.contains("after Stop") == false,
                    "A reply ended by \(label) keeps the text so far and nothing after: \(shown?.text.prefix(40) ?? "-")")
        try require(shown.map(ReplyStatus.offersRetry) == true, "A reply ended by \(label) offers Retry")
        try require(wire.requests == 1, "Nothing else is asked after a reply ended by \(label)")
    }
}
