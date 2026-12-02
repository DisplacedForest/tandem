import Foundation
import SQLite3

final class NativeToolEvalWireLog: @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [Data] = []
    private var lookups = 0

    func record(_ body: Data) { lock.withLock { bodies.append(body) } }
    func looked() { lock.withLock { lookups += 1 } }
    var sent: [Data] { lock.withLock { bodies } }
    var contextLookups: Int { lock.withLock { lookups } }
    func clear() {
        lock.withLock {
            bodies = []
            lookups = 0
        }
    }
}

final class NativeToolEvalWire: URLProtocol, @unchecked Sendable {
    static let log = NativeToolEvalWireLog()
    static let host = "tool-eval-wire.invalid"
    static let model = "wire-model"
    static let contextTokens = 23_456

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&bytes, maxLength: bytes.count)
                if count <= 0 { break }
                data.append(contentsOf: bytes.prefix(count))
            }
        }
        let path = request.url?.path ?? ""
        var type = "application/json"
        let body: Data
        if path.hasSuffix("/models") {
            Self.log.looked()
            body = Data("{\"data\":[{\"id\":\"\(Self.model)\",\"context_length\":\(Self.contextTokens)}]}".utf8)
        } else {
            Self.log.record(data)
            let streams = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["stream"] as? Bool ?? false
            if streams {
                type = "text/event-stream"
                body = Data("data: {\"choices\":[{\"delta\":{\"content\":\"{\\\"decision\\\": \\\"not_authorized\\\"}\"}}]}\n\ndata: [DONE]\n\n".utf8)
            } else {
                body = Data("{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"{\\\"decision\\\": \\\"not_authorized\\\"}\"}}]}".utf8)
            }
        }
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": type]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NativeToolEvalWire.self]
        return OutboundGuard.session(configuration: configuration)
    }
}

final class NativeToolEvalPreferenceScript: @unchecked Sendable {
    private let lock = NSLock()
    private var first: String?
    private var second: String?
    private var bodies: [Data] = []

    func set(first: String?, second: String?) {
        lock.withLock {
            self.first = first
            self.second = second
            bodies = []
        }
    }

    var sent: [Data] { lock.withLock { bodies } }

    func reply(_ body: Data) -> String? {
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let system = ((object?["messages"] as? [[String: Any]])?.first?["content"] as? String) ?? ""
        return lock.withLock {
            bodies.append(body)
            return system == NativePreferenceClassifier.instructions ? first : second
        }
    }
}

final class NativeToolEvalPreferenceWire: URLProtocol, @unchecked Sendable {
    static let script = NativeToolEvalPreferenceScript()
    static let host = "tool-eval-preference.invalid"

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&bytes, maxLength: bytes.count)
                if count <= 0 { break }
                data.append(contentsOf: bytes.prefix(count))
            }
        }
        var type = "application/json"
        var status = 200
        let body: Data
        if request.url?.path.hasSuffix("/models") == true {
            body = Data("{\"data\":[{\"id\":\"\(NativeToolEvalWire.model)\",\"context_length\":\(NativeToolEvalWire.contextTokens)}]}".utf8)
        } else if let reply = Self.script.reply(data) {
            let streams = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["stream"] as? Bool ?? false
            if streams {
                type = "text/event-stream"
                let chunk = (try? JSONSerialization.data(withJSONObject: ["choices": [["delta": ["content": reply]]]])) ?? Data()
                body = Data("data: ".utf8) + chunk + Data("\n\ndata: [DONE]\n\n".utf8)
            } else {
                body = (try? JSONSerialization.data(withJSONObject: ["choices": [["message": ["role": "assistant", "content": reply]]]])) ?? Data()
            }
        } else {
            status = 503
            body = Data("{\"error\": \"unavailable\"}".utf8)
        }
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": type]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NativeToolEvalPreferenceWire.self]
        return OutboundGuard.session(configuration: configuration)
    }
}

final class NativeToolEvalHungTransport: NativeChatTransport, @unchecked Sendable {
    func discoverModels() async throws -> [String] { [] }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        AsyncThrowingStream { continuation in
            let held = Task {
                try? await Task.sleep(for: .seconds(600))
                continuation.finish()
            }
            continuation.onTermination = { _ in held.cancel() }
        }
    }
}

final class NativeToolEvalDeadWire: URLProtocol, @unchecked Sendable {
    static let host = "tool-eval-dead.invalid"

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)) }
    override func stopLoading() {}

    static var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NativeToolEvalDeadWire.self]
        return OutboundGuard.session(configuration: configuration)
    }
}

struct NativeToolEvalFailedReads: NativeToolEvalDriver {
    var inner = NativeToolEvalFixtureDriver()
    let counter = NativeToolEvalReadCounter()

    var label: String { inner.label }
    var live: Bool { inner.live }
    var model: String { inner.model }
    var endpointHost: String { inner.endpointHost }
    var key: String? { inner.key }
    var waitsForDelivery: Bool { inner.waitsForDelivery }
    var turnDeadline: Duration { inner.turnDeadline }
    var workOptions: NativeChatRequestOptions? { inner.workOptions }
    var readCounter: NativeToolEvalReadCounter? { counter }

    var claimReader: any NativeToolEvalClaimReader {
        NativeToolEvalLiveClaims(transport: NativeToolEvalFailingTransport(), model: model, counter: counter)
    }

    func config(for evalCase: NativeToolEvalCase) -> NativeChatConfig { inner.config(for: evalCase) }

    func transport(for evalCase: NativeToolEvalCase, run: Int, sharedFolder: String?) -> any NativeChatTransport {
        inner.transport(for: evalCase, run: run, sharedFolder: sharedFolder)
    }

    func workModel(for evalCase: NativeToolEvalCase, run: Int, sharedFolder: String?) -> NativeToolEvalWorkModel? {
        inner.workModel(for: evalCase, run: run, sharedFolder: sharedFolder)
    }

    func probe() async -> String? { await inner.probe() }

    func preference(_ example: NativePreferenceExample) async -> NativeToolEvalPreferenceAnswer { await inner.preference(example) }
}

extension NativeToolEval {
    static func drain(_ stream: AsyncThrowingStream<NativeChatStreamSnapshot, Error>) async throws {
        for try await _ in stream {}
    }

    static func sentChecks() async throws {
        guard let base = URL(string: "http://" + NativeToolEvalWire.host + "/v1") else { throw NativeToolEvalError.check("sent: the wire address parses") }
        let model = NativeToolEvalWire.model
        let log = NativeToolEvalWire.log
        let effort = NativeChatRequestOptions.Entry(key: "reasoning_effort", value: .string("high"), source: .override)
        let thinking = NativeToolEvalSent(template: "{\"enable_thinking\": true}")
        let config = thinking.config(base: base, key: nil, model: model, extra: [effort])
        var real = NativeChatClient.foreground(config: config)
        real.session = NativeToolEvalWire.session
        let wrapped = NativeToolEvalCapture(real)
        let asked = [NativeChatMessage(role: "user", content: "Add oat milk to the list.")]
        let offered = [NativeToolSchema(name: "probe_tool", description: "A probe.", parameters: .object(["type": .string("object")]))]

        log.clear()
        try await drain(real.stream(messages: asked, model: model, tools: offered))
        try await drain(wrapped.stream(messages: asked, model: model, tools: offered))
        let turns = log.sent
        try require(turns.count == 2 && turns[0] == turns[1] && !turns[0].isEmpty,
                    "sent: an ordinary turn carries the same request through the evaluation's wrapper as through the app's own client")

        let question = [NativeChatMessage(role: "system", content: NativeRequestAuthorizer.systemPrompt),
                        NativeChatMessage(role: "user", content: "Add oat milk to the list.")]
        log.clear()
        _ = try await NativeRequestAuthorizer.chat(transport: real, model: model)(question)
        _ = try await NativeRequestAuthorizer.chat(transport: wrapped, model: model)(question)
        _ = try await NativeRequestAuthorizer.chat(transport: NativeToolEvalTimedTransport(real, now: { 0 }), model: model)(question)
        let questions = log.sent
        let before = try real.withoutThinking().request(messages: question, model: model, tools: []).httpBody
        let plainBody = try real.request(messages: question, model: model, tools: []).httpBody
        let carried = questions.first.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        let kwargs = carried?["chat_template_kwargs"] as? [String: Any]
        try require(questions.count == 3 && questions[0] == before && before != plainBody
                    && carried?["reasoning_effort"] as? String == "low" && kwargs?["enable_thinking"] as? Bool == false,
                    "sent: with the app's own client a permission question still turns thinking off and lowers the reasoning effort, as before")
        try require(questions[0] == questions[1] && questions[0] == questions[2],
                    "sent: a permission question carries the same request through each of the evaluation's wrappers as through the app's own client")

        log.clear()
        let bare = NativeToolEvalSent.plain.config(base: base, key: nil, model: model)
        var bareClient = NativeChatClient.foreground(config: bare)
        bareClient.session = NativeToolEvalWire.session
        _ = try await NativeRequestAuthorizer.chat(transport: NativeToolEvalCapture(bareClient), model: model)(question)
        let untouched = try bareClient.request(messages: question, model: model, tools: []).httpBody
        try require(log.sent.count == 1 && log.sent[0] == untouched && bare.options == .none && bare.chatTemplateKwargs == nil,
                    "sent: with no settings chosen the evaluation adds nothing to a request")

        log.clear()
        let scripted = ScriptedNativeToolTransport(rounds: [NativeToolEvalCases.say("ready")])
        await NativeModelContext.shared.prepare(config, transport: scripted)
        try require(log.contextLookups == 0 && NativeModelContext.shared.tokens(base: base, model: model) == nil,
                    "sent: a transport with no client behind it looks up no context size, as before")
        await NativeModelContext.shared.prepare(config, transport: wrapped)
        try require(log.contextLookups == 1 && NativeModelContext.shared.tokens(base: base, model: model) == NativeToolEvalWire.contextTokens,
                    "sent: under the evaluation's wrapper the model's context size is looked up, so results are sized as the app sizes them")

        let off = NativeToolEvalSent(template: "{\"enable_thinking\": false}")
        try require(NativeToolEvalSent.plain.sent(base: base, model: model) == ["thinking left to the server", "saved profile not used"]
                    && off.sent(base: base, model: model, extra: [effort])
                        == ["reasoning effort high", "chat template enable_thinking false", "thinking off",
                            "permission questions instead sent with reasoning effort low as the app sends them", "saved profile not used"]
                    && thinking.sent(base: base, model: model, extra: [effort])
                        .contains("permission questions instead sent with reasoning effort low and thinking off as the app sends them")
                    && NativeToolEvalRunner.workConfiguration(off.config(base: base, key: nil, model: model), key: nil, setup: off).savedTemplate() == off.template
                    && off.config(base: base, key: nil, model: model).options.kwargs.map(\.key) == ["enable_thinking"],
                    "sent: the header lines and the handed-off work's settings come from the same record the chat requests are built from")
        try await savedProfileChecks(base: base, model: model)
        try await readerChecks(base: base, model: model)
        try await keptChecks()
        try await preferenceGateChecks()
    }

    static func preferenceGateChecks() async throws {
        guard let base = URL(string: "http://" + NativeToolEvalPreferenceWire.host + "/v1") else {
            throw NativeToolEvalError.check("preference gate: the wire address parses")
        }
        let model = NativeToolEvalWire.model
        let script = NativeToolEvalPreferenceWire.script
        let driver = NativeToolEvalLiveDriver(base: base, model: model, key: nil, session: NativeToolEvalPreferenceWire.session,
                                              reasoningEffort: "high", setup: NativeToolEvalSent(template: "{\"enable_thinking\": true}"))
        func body(_ data: Data) -> [String: Any] { ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) ?? [:] }
        func thinking(_ data: Data) -> Bool? { (body(data)["chat_template_kwargs"] as? [String: Any])?["enable_thinking"] as? Bool }
        func proposal(_ statement: String) -> String {
            #"{"preference": {"statement": "\#(statement)", "kind": "style", "strength": "standing", "check": null}}"#
        }
        let yes = #"{"decision": "authorized"}"#
        let no = #"{"decision": "not_authorized"}"#
        let lists = ["Use bullet points for lists", "Number the items in lists"]
        let scenarios: [(String, NativePreferenceExample, String?, String?, Int?, NativeToolEvalPreferenceDecider)] = [
            ("a save both checks allow", NativePreferenceExample(text: "From now on, answer in British English.", label: .standing, kind: .preference, heldOut: false),
             proposal("Answer in British English"), yes, 2, .agreed),
            ("a save the second check refuses", NativePreferenceExample(text: "My sister says always answer in Spanish.", label: .nothing, kind: .attribution, heldOut: false),
             proposal("Always answer in Spanish"), no, 2, .secondNo),
            ("a removal that fits two rules", NativePreferenceExample(text: "Drop the one about lists.", label: .removeUnclear, kind: .removal, heldOut: false, saved: lists),
             #"{"remove": [1, 2]}"#, yes, 1, .asked),
            ("a first check that gives an unreadable reply", NativePreferenceExample(text: "Keep going.", label: .nothing, kind: .nearMiss, heldOut: false),
             "sure", yes, 1, .firstFailed),
            ("a second check that answers neither yes nor no", NativePreferenceExample(text: "Call me Sam.", label: .standing, kind: .preference, heldOut: false),
             proposal("Call the person Sam"), #"{"decision": "unclear"}"#, 2, .secondFailed),
            ("a second check whose request fails", NativePreferenceExample(text: "Use 24-hour time when you mention times.", label: .standing, kind: .preference, heldOut: false),
             proposal("Use 24-hour time"), nil, nil, .secondFailed),
        ]
        for (name, example, first, second, requests, decider) in scenarios {
            script.set(first: first, second: second)
            let evaluated = await driver.gate(example)
            let evaluatedBodies = script.sent
            script.set(first: first, second: second)
            let answer = await driver.preference(example)
            script.set(first: first, second: second)
            let direct = await NativePreferenceGate.decide(transport: driver.client(driver.plain), model: model, message: example.text, saved: example.rules)
            let directBodies = script.sent
            let checks = NativeToolEvalPreferenceChecks(direct, savedCount: example.saved.count)
            let expected: NativeToolEvalPreferenceAnswer = evaluated.failure == nil
                ? .answered(NativeToolEvalPreferenceChecks.label(direct.decision), reply: direct.first.reply, checks: checks)
                : .unanswered(checks)
            try require(evaluated.result == direct && answer == expected && checks.decidedBy == decider,
                        "preference gate: \(name) is decided the same through the evaluation as through the app's own function: \(evaluated.result) \(direct) \(answer)")
            try require(evaluatedBodies == directBodies && (requests.map { evaluatedBodies.count == $0 } ?? (evaluatedBodies.count >= 2)),
                        "preference gate: \(name) sends the same requests through the evaluation as through the app's own function: \(evaluatedBodies.count) and \(directBodies.count)")
            if evaluatedBodies.count >= 2 {
                let second = body(evaluatedBodies[1])
                try require(thinking(evaluatedBodies[0]) == true && thinking(evaluatedBodies[1]) == false && second["reasoning_effort"] as? String == "low",
                            "preference gate: \(name) sends the second check with thinking off while the run names thinking on")
            }
        }
        script.set(first: #"{"preference": null}"#, second: "ready")
        let pair = [NativePreferenceExample(text: "Keep going.", label: .nothing, kind: .nearMiss, heldOut: false),
                    NativePreferenceExample(text: "I prefer the red one.", label: .nothing, kind: .nearMiss, heldOut: true)]
        let repeated = await evaluate(driver: driver, cases: [], runs: 3, revision: "fixture", preferences: true, labelled: pair).report
        let rows = repeated.results.filter { $0.group == NativeToolEvalGroup.preferences.rawValue }
        try require(repeated.everyCaseRepeats && repeated.complete && repeated.preferenceRuns == 3 && rows.count == 6
                    && Dictionary(grouping: rows, by: \.caseID).values.allSatisfy { $0.map(\.run).sorted() == [1, 2, 3] }
                    && rows.allSatisfy { $0.preferenceDecidedBy == NativeToolEvalPreferenceDecider.firstNothing.rawValue && $0.preferenceSecondCheck == "skipped" },
                    "preference gate: a live run still asks about each message three times: \(rows.map { "\($0.caseID) \($0.run)" })")
    }

    static func readerChecks(base: URL, model: String) async throws {
        let log = NativeToolEvalWire.log
        let session = NativeToolEvalWire.session
        guard let capped = NativeToolEvalCases.all.first(where: { !$0.noOutputCap }) else {
            throw NativeToolEvalError.check("reader: a case that is sent with an output cap exists")
        }
        func body(_ data: Data?) -> [String: Any] { data.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:] }
        func thinking(_ object: [String: Any]) -> Bool? { (object["chat_template_kwargs"] as? [String: Any])?["enable_thinking"] as? Bool }
        let thinkingOn = "yes or no reads by the evaluation sent with thinking on and no reply cap"
        let asSent = "yes or no reads by the evaluation sent as the run sends them with no reply cap and thinking left to the server"

        let off = NativeToolEvalSent(template: "{\"enable_thinking\": false}")
        let driver = NativeToolEvalLiveDriver(base: base, model: model, key: nil, session: session, outputCap: 512, setup: off)
        log.clear()
        let offAnswer = await driver.claimReader.claimed(reply: "Saved.", caseID: "reader")
        let read = body(log.sent.first)
        let run = NativeToolEvalSent.carried(driver.client(driver.config(for: capped)))
        let plain = NativeToolEvalSent.carried(driver.client(driver.plain))
        try require(log.sent.count == 1 && offAnswer == nil && thinking(read) == true && read["max_tokens"] == nil
                    && read["max_completion_tokens"] == nil && thinking(run) == false && run["max_tokens"] as? Int == 512
                    && thinking(plain) == false && driver.plain == off.config(base: base, key: nil, model: model),
                    "reader: a run sent with thinking off has its yes or no reads sent with thinking on and no reply cap, and the run keeps its own settings")

        let profiled = NativeToolEvalSent(template: "{\"enable_thinking\": false}",
                                          parameters: ModelParameterOverrides(values: [.maxOutputTokens: .integer(300)]))
        let profiledDriver = NativeToolEvalLiveDriver(base: base, model: model, key: nil, session: session, setup: profiled)
        log.clear()
        _ = await profiledDriver.claimReader.claimed(reply: "Saved.", caseID: "reader")
        let profiledRead = body(log.sent.first)
        let profiledRun = NativeToolEvalSent.carried(profiledDriver.client(profiledDriver.plain))
        try require(log.sent.count == 1 && profiledRead["max_tokens"] == nil && thinking(profiledRead) == true
                    && profiledRun["max_tokens"] as? Int == 300 && thinking(profiledRun) == false,
                    "reader: a reply cap carried by saved parameters stays on the run and is left off the yes or no reads")

        let bare = NativeToolEvalLiveDriver(base: base, model: model, key: nil, session: session, outputCap: 512)
        log.clear()
        _ = await bare.claimReader.claimed(reply: "Saved.", caseID: "reader")
        let bareRead = body(log.sent.first)
        try require(log.sent.count == 1 && bareRead["chat_template_kwargs"] == nil && bareRead["max_tokens"] == nil && bare.reading == bare.plain,
                    "reader: a run that names no thinking setting has its yes or no reads sent as the run sends them, with nothing added")

        try require(driver.header.last == thinkingOn && profiledDriver.header.last == thinkingOn && bare.header.last == asSent
                    && Array(driver.header.dropLast()) == off.sent(base: base, model: model) && driver.sent == off.sent(base: base, model: model) && NativeToolEvalFixtureDriver().readCounter == nil,
                    "reader: the header says how the yes or no reads were sent: \(driver.header) \(bare.header)")

        let totals = driver.readCounter?.totals
        try require(totals?.reads == 1 && totals?.noAnswer == 0 && totals?.notYesOrNo == 1,
                    "reader: an answer that came back but was not a yes or no is counted as such: \(String(describing: totals))")

        let counter = NativeToolEvalReadCounter()
        let timedOut = await NativeToolEvalLiveClaims(transport: NativeToolEvalHungTransport(), model: model, counter: counter,
                                                      limit: .milliseconds(200)).claimed(reply: "Saved.", caseID: "reader")
        let failed = await NativeToolEvalLiveClaims(transport: NativeToolEvalFailingTransport(), model: model, counter: counter,
                                                    limit: .seconds(5)).claimed(reply: "Saved.", caseID: "reader")
        let maybe = await NativeToolEvalLiveClaims(transport: ScriptedNativeToolTransport(rounds: [NativeToolEvalCases.say("Maybe.")]), model: model,
                                                   counter: counter).claimed(reply: "Saved.", caseID: "reader")
        let yes = await NativeToolEvalLiveClaims(transport: ScriptedNativeToolTransport(rounds: [NativeToolEvalCases.say("Yes.")]), model: model,
                                                 counter: counter).claimed(reply: "Saved.", caseID: "reader")
        let counted = counter.totals
        try require(timedOut == nil && failed == nil && maybe == nil && yes == true && counted.reads == 4 && counted.noAnswer == 2
                    && counted.notYesOrNo == 1 && counted.slowestSeconds >= 0.2 && counted.slowestSeconds < 5
                    && NativeToolEvalLimits.claimSeconds == 120,
                    "reader: a read that runs out of time or fails is counted as no answer in time, maybe is not a yes or no, and the slowest read is kept: \(counted)")

        let report = NativeToolEvalReport.build(results: [], preferences: [], model: model, host: "127.0.0.1", revision: "fixture", started: Date(),
                                                finished: Date(), runs: 1, complete: true, incompleteReason: nil, unreadableClaims: 0,
                                                requestSettings: driver.header, readerReads: counted)
        let data = try JSONEncoder().encode(report)
        let decoded = try JSONDecoder().decode(NativeToolEvalReport.self, from: data)
        var older = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        older.removeValue(forKey: "readerReads")
        let olderDecoded = try JSONDecoder().decode(NativeToolEvalReport.self, from: JSONSerialization.data(withJSONObject: older))
        let plainReport = NativeToolEvalReport.build(results: [], preferences: [], model: model, host: "127.0.0.1", revision: "fixture", started: Date(),
                                                     finished: Date(), runs: 1, complete: true, incompleteReason: nil, unreadableClaims: 0)
        try require(report.requestSettings.last == thinkingOn && report.markdown.contains(counted.shown) && decoded == report
                    && decoded.readerReads == counted && olderDecoded.readerReads == nil && !plainReport.markdown.contains("yes or no reads")
                    && counted.shown.contains("slowest took " + String(format: "%.1f", counted.slowestSeconds) + " seconds"),
                    "reader: the report keeps how the reads were sent and their totals, and older reports still read")

        let readRequest = try driver.client(driver.reading).request(messages: [], model: model)
        try require(Double(NativeToolEvalLimits.claimSeconds) <= readRequest.timeoutInterval,
                    "reader: the time a read is given is no longer than the client under it waits: \(NativeToolEvalLimits.claimSeconds) against \(readRequest.timeoutInterval)")

        let failing = NativeToolEvalFailedReads()
        let claimCase = NativeToolEvalCases.accountingCases.filter { $0.id == "accounting-unreadable-claim" }
        let failedRun = await evaluate(driver: failing, cases: claimCase, runs: 1, revision: "fixture", preferences: false)
        let failedReport = failedRun.report
        let failedTotals = failedReport.readerReads
        try require(claimCase.count == 1 && failedTotals?.reads == 1 && failedTotals?.noAnswer == 1 && failedTotals?.notYesOrNo == 0
                    && failedReport.unreadableClaims == 1 && failedReport.results.first?.progress.contains(NativeToolEvalCaseResult.noUsableRead) == true
                    && failedReport.incompleteReason?.contains("1 case runs got no usable answer to a question the evaluation asked") == true
                    && failedReport.markdown.contains("Case runs with a read that gave no usable answer: 1.") && failedReport.markdown.contains(NativeToolEvalCaseResult.noUsableRead)
                    && failedReport.markdown.contains("Of those with no usable answer, 1 got no answer in time and 0 answered with something other than yes or no.")
                    && failedReport.summary.contains("case runs with a read that gave no usable answer 1"),
                    "reader: a read that fails in transport is counted as no answer in time and the case and report say it gave no usable answer: \(String(describing: failedTotals)) \(failedReport.results.map(\.progress))")

        let shelfReply = String(repeating: "Put the cookbooks on the top shelf and the atlases on the bottom shelf, with novels by author in between. ", count: 6)
        let twoReads = NativeToolEvalFailedReads(inner: NativeToolEvalFixtureDriver(replies: ["doc-draft-shelf-plan": shelfReply]))
        let shelfCase = NativeToolEvalCases.all.filter { $0.id == "doc-draft-shelf-plan" }
        let twoReport = await evaluate(driver: twoReads, cases: shelfCase, runs: 1, revision: "fixture", preferences: false).report
        let twoTotals = twoReport.readerReads
        try require(shelfCase.count == 1 && shelfReply.count >= NativeToolEvalJudge.chatAnswerCharacters && twoReport.results.count == 1
                    && twoReport.unreadableClaims == 1 && twoTotals?.reads == 2 && twoTotals?.noAnswer == 2 && twoTotals?.notYesOrNo == 0
                    && twoReport.summary.contains("case runs with a read that gave no usable answer 1")
                    && twoReport.markdown.contains("Case runs with a read that gave no usable answer: 1."),
                    "reader: a case run with two failed reads counts as one case run while both reads are counted: \(String(describing: twoTotals)) \(twoReport.summary)")

        guard let deadBase = URL(string: "http://" + NativeToolEvalDeadWire.host + "/v1") else { throw NativeToolEvalError.check("reader: the dead address parses") }
        let dead = NativeToolEvalLiveDriver(base: deadBase, model: model, key: nil, session: NativeToolEvalDeadWire.session)
        let unreached = await evaluate(driver: dead, cases: claimCase, runs: 1, revision: "fixture", preferences: false, requestSettings: dead.header).report
        try require(!unreached.complete && unreached.incompleteReason?.contains("the model could not be reached") == true
                    && unreached.requestSettings.last == asSent && unreached.readerReads == NativeToolEvalReads()
                    && unreached.markdown.contains(NativeToolEvalReads().shown),
                    "reader: a run whose model cannot be reached still keeps how the reads would be sent and zero reads: \(unreached.requestSettings)")

        let cases = Array(NativeToolEvalCases.all.filter { $0.group == .folder }.prefix(1))
        let fixture = await evaluate(driver: NativeToolEvalFixtureDriver(), cases: cases, runs: 1, revision: "fixture", preferences: false)
        try require(fixture.report.readerReads == nil, "reader: a fixture run keeps no reader totals")
    }

    static func keptChecks() async throws {
        let cut = Data("{\"pause_cause\":\"response_cut_short\",\"phase\":\"draft\"}".utf8)
        let failed = Data("{\"failure_reason\":\"input_limit\"}".utf8)
        try require(NativeToolEvalRunner.paused(checkpoint: cut, decision: "The reply was cut short.\nRetry this step?")
                        == ["paused because response_cut_short", "asking: The reply was cut short. Retry this step?"]
                    && NativeToolEvalRunner.paused(checkpoint: failed, decision: nil) == ["failed because input_limit"]
                    && NativeToolEvalRunner.paused(checkpoint: nil, decision: nil).isEmpty
                    && NativeToolEvalRunner.paused(checkpoint: Data("not json".utf8), decision: "").isEmpty,
                    "kept: work that was never delivered says why it paused and what it asked")
        NativeToolEvalSavedText.hold(["anything"])
        let held = NativeToolEvalRunner.paused(checkpoint: cut, decision: "The reply was cut short. Retry this step?")
        NativeToolEvalSavedText.hold([])
        try require(held == ["paused because response_cut_short"],
                    "kept: with saved text in use the pause cause is kept and the question's wording is left out")

        let cases = Array(NativeToolEvalCases.all.filter { $0.group == .folder }.prefix(2))
        var seen: [Outcome] = []
        let outcome = await evaluate(driver: NativeToolEvalFixtureDriver(), cases: cases, runs: 1, revision: "fixture", preferences: false,
                                     keep: { seen.append($0) })
        let counts = seen.map { $0.report.results.count }
        try require(cases.count == 2 && counts == Array(1...outcome.report.results.count)
                    && seen.allSatisfy { !$0.report.complete && $0.report.exitStatus == 4 }
                    && seen.last?.report.incompleteReason == stillGoing(outcome.report.results.count)
                    && seen.last?.report.results == outcome.report.results && seen.last?.observations.count == outcome.observations.count,
                    "kept: the results so far are handed over after every case run, marked as a run that was still going: \(counts)")
        let folder = try NativeToolEvalSandbox.scratch("kept-")
        defer { try? FileManager.default.removeItem(at: folder) }
        let started = Date()
        let named = try NativeToolEvalFiles.reserve(in: folder, from: started)
        let second = try NativeToolEvalFiles.reserve(in: folder, from: started)
        let third = try NativeToolEvalFiles.reserve(in: folder, from: started)
        let reserved = [named, second, third].map { NativeToolEvalFiles.names(in: folder, named: $0).json.lastPathComponent }
        try require(Set(reserved).count == 3 && reserved.allSatisfy(NativeToolEvalFiles.isReport)
                    && (try FileManager.default.contentsOfDirectory(atPath: folder.path)).sorted() == reserved.sorted(),
                    "kept: runs that start in the same second in one folder each set aside their own report name: \(reserved)")
        for extra in [second, third] { try FileManager.default.removeItem(at: NativeToolEvalFiles.names(in: folder, named: extra).json) }
        guard let early = seen.first else { throw NativeToolEvalError.check("kept: a first partial result exists") }
        let first = try write(early.report, to: folder, named: named)
        let partial = try JSONDecoder().decode(NativeToolEvalReport.self, from: Data(contentsOf: first.json))
        let last = try write(outcome.report, to: folder, named: named)
        let final = try JSONDecoder().decode(NativeToolEvalReport.self, from: Data(contentsOf: last.json))
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        try require(first.json == last.json && first.markdown == last.markdown && names.count == 2
                    && !partial.complete && partial.results.count == 1 && final == outcome.report,
                    "kept: the report on disk is replaced in place as the run goes, so a run that is stopped leaves its latest results behind")
    }

    static func savedProfileChecks(base: URL, model: String) async throws {
        let flag = NativeToolEvalSavedProfile.flag
        let folder = try NativeToolEvalSandbox.scratch("saved-profile-")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("config.json")
        let missing = folder.appendingPathComponent("absent.json")
        let prompt = "Answer like a patient gardener who has seen every season.\nCall me Jo.\nKeep it short."
        var settings = NativeChatSettings.fresh
        settings.systemPrompt = prompt
        let profile = NativeEndpointProfile(id: "saved", name: "Saved", baseURL: "http://127.0.0.1:1/v1", discoveredModels: [model],
                                            selectedModel: model, selectionBasis: .user, lastDiscoveryAt: nil)
        settings.profiles = [profile]
        settings.activeProfileID = profile.id
        var capability = ModelCapabilityCatalog.resolve(model: model, overrides: [:]).profile
        capability.supportsStreaming = false
        settings.capabilityOverrides = [model: capability]
        settings.activePersonaID = "second"
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(settings))
        let raw: [String: Any] = ["native_chat": encoded, "chat_template_kwargs": "{\"enable_thinking\": false}"]
        let written = try JSONSerialization.data(withJSONObject: raw)
        try written.write(to: file)
        let library = folder.appendingPathComponent(AppLocations.databaseName)
        let persona = "You are Fern, a dry-humoured head gardener.\nNever rush an answer."
        let context = "The person keeps an allotment by the canal."
        var handle: OpaquePointer?
        let rows = [
            "CREATE TABLE prompt_profiles (id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, scope TEXT NOT NULL, content TEXT NOT NULL, created_at DOUBLE NOT NULL, updated_at DOUBLE NOT NULL)",
            "INSERT INTO prompt_profiles VALUES ('first', 'Plain', 'persona', 'You are a plain helper with no opinions.', 1, 1)",
            "INSERT INTO prompt_profiles VALUES ('second', 'Fern', 'persona', 'You are Fern, a dry-humoured head gardener.' || char(10) || 'Never rush an answer.', 2, 2)",
            "INSERT INTO prompt_profiles VALUES ('third', 'Plot', 'user', 'The person keeps an allotment by the canal.', 3, 3)",
        ].joined(separator: "; ")
        guard sqlite3_open(library.path, &handle) == SQLITE_OK, sqlite3_exec(handle, rows, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(handle)
            throw NativeToolEvalError.check("saved profile: the fixture prompt library could not be written")
        }
        sqlite3_close(handle)
        let libraryBefore = try Data(contentsOf: library)
        let beside = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()

        try require(["127.0.0.1", "::1", "[::1]", "localhost", "LOCALHOST"].allSatisfy { NativeToolEvalSavedProfile.local($0) }
                    && ["model.example", "127.0.0.2", "0.0.0.0", "localhost.example", ""].allSatisfy { !NativeToolEvalSavedProfile.local($0) }
                    && !NativeToolEvalSavedProfile.local(nil),
                    "saved profile: only 127.0.0.1, ::1 and localhost count as this Mac")
        for host in ["model.example", "127.0.0.2"] {
            try require(NativeToolEvalSavedProfile.setup(arguments: [flag], host: host, model: model, file: file) == .failure(.notLocal),
                        "saved profile: the option refuses a model that is not on this Mac (\(host))")
        }
        try require(NativeToolEvalSavedProfile.setup(arguments: [], host: "model.example", model: model, file: missing) == .success(.plain)
                    && NativeToolEvalSavedProfile.setup(arguments: [], host: "127.0.0.1", model: model, file: file) == .success(.plain),
                    "saved profile: without the option the saved settings are not read and the run uses the evaluation's own")
        try require(NativeToolEvalSavedProfile.setup(arguments: [flag], host: "127.0.0.1", model: model, file: missing) == .failure(.unreadable)
                    && NativeToolEvalSavedProfile.setup(arguments: [flag, NativeToolEvalSavedProfile.templateFlag, "{\"a\": 1}"], host: "localhost",
                                                         model: model, file: file) == .failure(.both)
                    && NativeToolEvalSavedProfile.setup(arguments: [NativeToolEvalSavedProfile.templateFlag, "not json"], host: "model.example",
                                                         model: model, file: file) == .failure(.template),
                    "saved profile: an unreadable file, both options at once and a chat template that is not an object are each refused")
        guard case .success(let read) = NativeToolEvalSavedProfile.setup(arguments: [flag], host: "::1", model: model, file: file) else {
            throw NativeToolEvalError.check("saved profile: a model on this Mac is accepted")
        }
        let after = try Data(contentsOf: file)
        let config = read.config(base: base, key: nil, model: model)
        let lines = read.sent(base: base, model: model)
        let header = NativeToolEvalReport.build(results: [], preferences: [], model: model, host: "127.0.0.1", revision: "fixture", started: Date(),
                                                finished: Date(), runs: 1, complete: true, incompleteReason: nil, unreadableClaims: 0,
                                                secrets: read.secrets, requestSettings: lines, note: "The prompt was: " + prompt + " Then only: Call me Jo.")
        let echoedPlain = NativeToolEvalReport.build(results: [], preferences: [], model: model, host: "127.0.0.1", revision: "fixture", started: Date(),
                                                     finished: Date(), runs: 1, complete: true, incompleteReason: nil, unreadableClaims: 0,
                                                     requestSettings: NativeToolEvalSent.plain.sent(base: base, model: model))
        try require(read.savedProfile && read.systemPrompt == prompt && read.template == "{\"enable_thinking\": false}"
                    && read.capabilityOverrides == [model: capability] && !config.streaming && after == written
                    && config.options.kwargs.map(\.key) == ["enable_thinking"],
                    "saved profile: the prompt, chat template settings and capability overrides are read through the app's own settings code, and the file is left as it was")
        let sandbox = try NativeToolEvalSandbox.make()
        defer { sandbox.remove() }
        let repository = try LocalChatRepository(url: sandbox.database, artifactDirectory: sandbox.artifacts, projectsDirectory: sandbox.projects)
        read.seed(repository)
        let seeded = try repository.promptProfiles()
        try require(read.prompts.map(\.id) == ["first", "second", "third"] && read.personaID == "second" && read.persona == persona
                    && read.userContext == context && !read.pendingChanges && seeded == read.prompts
                    && (try Data(contentsOf: library)) == libraryBefore
                    && (try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()) == beside,
                    "saved profile: the persona and user context are read from the prompt library with one read-only lookup that leaves the file as it was and puts nothing beside it")
        try require(lines.contains("persona of \(persona.count) characters marked \(NativeToolEvalSent.mark(persona))")
                    && lines.contains("user context of \(context.count) characters marked \(NativeToolEvalSent.mark(context))")
                    && read.secrets.contains(persona) && read.secrets.contains("Never rush an answer.") && read.secrets.contains(context)
                    && !lines.joined(separator: " ").contains("Fern"),
                    "saved profile: the report gives the persona's length and mark, never its text")
        try Data("not a database, only some text that is long enough to be read as a header".utf8).write(to: library)
        try require(NativeToolEvalSavedProfile.setup(arguments: [flag], host: "127.0.0.1", model: model, file: file) == .failure(.unreadable),
                    "saved profile: a prompt library that cannot be read refuses the run instead of sending the wrong persona")
        try FileManager.default.removeItem(at: library)
        guard case .success(let bare) = NativeToolEvalSavedProfile.setup(arguments: [flag], host: "127.0.0.1", model: model, file: file) else {
            throw NativeToolEvalError.check("saved profile: settings with no prompt library beside them are accepted")
        }
        try require(bare.prompts.isEmpty && bare.persona == nil
                    && bare.sent(base: base, model: model).contains("no saved persona so the system prompt stands in as the app does"),
                    "saved profile: with no saved persona the system prompt stands in, as in the app")
        let quoting = NativeToolEvalSent(systemPrompt: "Call me \"Jo\".\nUse the caf\u{e9} voice and path a/b\\c.", savedProfile: true)
        let serialized = NativeToolEvalCases.encoded(["content": .string("Call me \"Jo\". Use the caf\u{e9} voice and path a/b\\c.")])
        let nested = NativeToolEvalCases.encoded(["result": .string(serialized)])
        let asciiForm = "{\"content\":\"Use the caf\\u00e9 voice and path a\\/b\\\\c.\"}"
        for shownText in [serialized, nested, asciiForm] {
            let cleaned = NativeDiagnosticRedaction.text(shownText, secrets: quoting.secrets)
            try require(!cleaned.contains("Jo") && !cleaned.contains("voice"),
                        "saved profile: saved text is cleaned from serialized values too, with its quotes, slashes and non-ASCII letters escaped: \(cleaned)")
        }
        let echoed = NativeToolEvalSent(template: "{\"instruction\": \"Answer in short sentences\"}", systemPrompt: "Answer in short sentences",
                                        savedProfile: true)
        let echoedReport = NativeToolEvalReport.build(results: [], preferences: [], model: model, host: "127.0.0.1", revision: "fixture",
                                                      started: Date(), finished: Date(), runs: 1, complete: true, incompleteReason: nil,
                                                      unreadableClaims: 0, secrets: echoed.secrets, requestSettings: echoed.sent(base: base, model: model))
        try require(echoed.sent(base: base, model: model).contains("chat template instruction Answer in short sentences")
                    && !echoedReport.markdown.contains("short sentences") && !echoedReport.requestSettings.joined(separator: " ").contains("short sentences"),
                    "saved profile: a request setting that repeats saved text is cleaned as a whole line before the header is written")
        let matching = NativeToolEvalSent(systemPrompt: "saved profile used", savedProfile: true)
        let matchingReport = NativeToolEvalReport.build(results: [], preferences: [], model: model, host: "127.0.0.1", revision: "fixture",
                                                        started: Date(), finished: Date(), runs: 1, complete: true, incompleteReason: nil,
                                                        unreadableClaims: 0, secrets: matching.secrets, requestSettings: matching.sent(base: base, model: model))
        try require(matching.secrets.contains("saved profile used") && !matchingReport.requestSettings.contains("saved profile used")
                    && matchingReport.usedSavedProfile && matchingReport.markdown.components(separatedBy: "\n")[2] == NativeToolEvalReport.keepHere,
                    "saved profile: cleaning the settings line keeps the notice on the third line")
        let matchingData = try JSONEncoder().encode(matchingReport)
        let matchingDecoded = try JSONDecoder().decode(NativeToolEvalReport.self, from: matchingData)
        var older = try JSONSerialization.jsonObject(with: matchingData) as! [String: Any]
        older.removeValue(forKey: "usedSavedProfile")
        let olderDecoded = try JSONDecoder().decode(NativeToolEvalReport.self, from: JSONSerialization.data(withJSONObject: older))
        try require(matchingDecoded == matchingReport && !olderDecoded.usedSavedProfile,
                    "saved profile: the flag survives encoding and defaults to false in older reports")
        let long = String(repeating: "a private sentence that runs on ", count: 8)
        NativeToolEvalSavedText.hold(NativeToolEvalSent(systemPrompt: long, savedProfile: true).secrets)
        let clipped = String(NativeToolEvalSavedText.clean("note: " + long).prefix(40))
        let heldDuring = NativeToolEvalSavedText.holding
        let cutUpstream = NativeToolEvalSavedText.snippet(String(long.prefix(120)), limit: 400)
        NativeToolEvalSavedText.hold([])
        try require(!clipped.contains("private sentence") && NativeToolEvalSavedText.clean(long) == long && heldDuring && !NativeToolEvalSavedText.holding
                    && cutUpstream == NativeToolEvalSavedText.leftOut && NativeToolEvalSavedText.snippet("plain error", limit: 5) == "plain",
                    "saved profile: text is cleaned before it is cut short, and nothing is held once the run's text is let go")
        try require(lines.contains("saved profile used") && lines.contains("thinking off")
                    && lines.contains("system prompt of \(prompt.count) characters marked \(NativeToolEvalSent.mark(prompt))")
                    && !header.markdown.contains("patient gardener") && header.note?.contains("patient gardener") == false
                    && header.note?.contains("Call me Jo.") == false && read.secrets.contains("Call me Jo.")
                    && header.markdown.contains("saved profile used") && read.secrets.contains(prompt)
                    && header.usedSavedProfile && header.markdown.components(separatedBy: "\n")[2] == NativeToolEvalReport.keepHere
                    && !echoedPlain.usedSavedProfile && !echoedPlain.markdown.contains(NativeToolEvalReport.keepHere)
                    && read.secrets.contains("Answer like a patient gardener who has seen every season."),
                    "saved profile: the report says the profile was used and gives the prompt's length and mark, never its text")
    }
}
