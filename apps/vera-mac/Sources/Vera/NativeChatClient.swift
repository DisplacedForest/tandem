import Foundation

struct NativeChatConfig: Sendable, Equatable {
    let baseURL: URL
    let apiKey: String?
    let model: String
    let chatTemplateKwargs: String?
    let streaming: Bool
    let options: NativeChatRequestOptions

    init(
        baseURL: URL, apiKey: String?, model: String, chatTemplateKwargs: String?,
        streaming: Bool = true, options: NativeChatRequestOptions = .none
    ) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.chatTemplateKwargs = chatTemplateKwargs
        self.streaming = streaming
        self.options = options
    }

    var completionsURL: URL { baseURL.appendingPathComponent("chat/completions") }
    var modelsURL: URL { baseURL.appendingPathComponent("models") }

    static func load() -> NativeChatConfig? {
        let env = ProcessInfo.processInfo.environment
        let file = ConfigFile.read()
        func value(_ envKey: String, _ fileKey: String) -> String? {
            if let raw = env[envKey]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                return raw
            }
            if let raw = (file[fileKey] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                return raw
            }
            return nil
        }
        guard let rawBase = value("VERA_MODEL_BASE", "model_base"),
              let base = URL(string: rawBase),
              base.scheme == "http" || base.scheme == "https",
              base.lastPathComponent == "v1",
              let model = value("VERA_MODEL", "model") else { return nil }
        return NativeChatConfig(
            baseURL: base,
            apiKey: value("VERA_MODEL_API_KEY", "model_api_key"),
            model: model,
            chatTemplateKwargs: value("VERA_CHAT_TEMPLATE_KWARGS", "chat_template_kwargs"))
    }

    func chatTemplateKwargsObject() -> [String: Any]? {
        guard let raw = chatTemplateKwargs,
              let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              !object.isEmpty else { return nil }
        return object
    }
}

struct NativeChatMessage: Sendable, Equatable {
    let role: String
    let content: String
    let toolCallID: String?
    let toolCalls: [NativeChatToolCall]
    let images: [String]

    init(
        role: String, content: String, toolCallID: String? = nil,
        toolCalls: [NativeChatToolCall] = [], images: [String] = []
    ) {
        self.role = role
        self.content = content
        self.toolCallID = toolCallID
        self.toolCalls = toolCalls
        self.images = images
    }
}

struct NativeChatStreamSnapshot: Sendable, Equatable {
    let content: String
    let toolCalls: [NativeChatToolCall]
    let finishReason: String?
}

protocol NativeChatTransport: Sendable {
    func discoverModels() async throws -> [String]
    func stream(
        messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]
    ) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error>
    func stream(
        messages: [NativeChatMessage], model: String, tools: [NativeToolSchema],
        validateRequest: @escaping @Sendable () async throws -> Void
    ) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error>
    func withThinkingOff() -> any NativeChatTransport
    var contextClient: NativeChatClient? { get }
}

extension NativeChatTransport {
    func withThinkingOff() -> any NativeChatTransport { self }
    var contextClient: NativeChatClient? { nil }

    func stream(
        messages: [NativeChatMessage], model: String, tools: [NativeToolSchema],
        validateRequest: @escaping @Sendable () async throws -> Void
    ) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await validateRequest()
                    for try await snapshot in stream(messages: messages, model: model, tools: tools) {
                        continuation.yield(snapshot)
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

struct NativeChatDeltaAccumulator: Sendable {
    private struct Builder: Sendable {
        var id = ""
        var name = ""
        var arguments = ""
    }

    private var content = ""
    private var builders: [Int: Builder] = [:]
    private(set) var thinkingBytes = 0
    var secrets: [String] = []

    mutating func consume(_ payload: String) throws -> NativeChatStreamSnapshot {
        guard let data = payload.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NativeChatClient.ClientError.malformedEvent
        }
        if let error = object["error"] as? [String: Any] {
            throw NativeChatClient.ClientError.provider(error, secrets: secrets)
        }
        guard let choice = (object["choices"] as? [[String: Any]])?.first else {
            throw NativeChatClient.ClientError.malformedEvent
        }
        let delta = choice["delta"] as? [String: Any]
        if let fragment = delta?["content"] as? String { content += fragment }
        for key in ["reasoning_content", "reasoning"] {
            if let thinking = delta?[key] as? String { thinkingBytes += thinking.utf8.count }
        }
        if let calls = delta?["tool_calls"] as? [[String: Any]] {
            for call in calls {
                guard let index = call["index"] as? Int else {
                    throw NativeChatClient.ClientError.malformedEvent
                }
                var builder = builders[index] ?? Builder()
                if let id = call["id"] as? String, !id.isEmpty { builder.id = id }
                if let function = call["function"] as? [String: Any] {
                    if let name = function["name"] as? String { builder.name += name }
                    if let arguments = function["arguments"] as? String { builder.arguments += arguments }
                }
                builders[index] = builder
            }
        }
        let finishReason = choice["finish_reason"] as? String
        let toolCalls = builders.keys.sorted().compactMap { index -> NativeChatToolCall? in
            guard let builder = builders[index] else { return nil }
            return NativeChatToolCall(id: builder.id, name: builder.name, arguments: builder.arguments)
        }
        if finishReason == "tool_calls", toolCalls.contains(where: { $0.id.isEmpty || $0.name.isEmpty }) {
            throw NativeChatClient.ClientError.malformedEvent
        }
        return NativeChatStreamSnapshot(content: content, toolCalls: toolCalls, finishReason: finishReason)
    }
}

struct ChatSSEDecoder: Sendable {
    private var buffer = Data()

    mutating func feed(_ data: Data, finishing: Bool = false) throws -> [String] {
        buffer.append(data)
        var payloads: [String] = []
        while let boundary = Self.boundary(in: buffer) {
            let event = buffer.prefix(boundary.start)
            buffer.removeSubrange(..<boundary.end)
            if let payload = Self.payload(from: event) { payloads.append(payload) }
        }
        if finishing, !buffer.isEmpty {
            if let payload = Self.payload(from: buffer) { payloads.append(payload) }
            buffer.removeAll(keepingCapacity: false)
        }
        return payloads
    }

    private static func boundary(in data: Data) -> (start: Int, end: Int)? {
        let bytes = [UInt8](data)
        guard bytes.count >= 2 else { return nil }
        for i in 0..<(bytes.count - 1) {
            if bytes[i] == 10, bytes[i + 1] == 10 { return (i, i + 2) }
            if i + 3 < bytes.count,
               bytes[i] == 13, bytes[i + 1] == 10,
               bytes[i + 2] == 13, bytes[i + 3] == 10 { return (i, i + 4) }
        }
        return nil
    }

    private static func payload(from data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.split(whereSeparator: \.isNewline)
        let values = lines.compactMap { line -> String? in
            guard line.hasPrefix("data:") else { return nil }
            return String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
        }
        let joined = values.joined(separator: "\n")
        return joined.isEmpty ? nil : joined
    }
}

struct NativeChatClient: NativeChatTransport, Sendable {
    enum ClientError: Error, LocalizedError, Equatable {
        case invalidResponse
        case http(Int, String)
        case malformedEvent
        case noUsableModels
        case server(String)
        case provider(String, String)
        case interrupted

        static let providerDetailLimit = 1_000

        func redacting(_ secrets: [String]) -> ClientError {
            let clean = { (text: String) in NativeDiagnosticRedaction.text(text, secrets: secrets) }
            switch self {
            case .http(let status, let detail): return .http(status, clean(detail))
            case .server(let detail): return .server(clean(detail))
            case .provider(let message, let raw): return .provider(clean(message), clean(raw))
            case .invalidResponse, .malformedEvent, .noUsableModels, .interrupted: return self
            }
        }

        static func provider(_ error: [String: Any], secrets: [String] = []) -> ClientError {
            let raw = NativeDiagnosticRedaction.serialized(error, secrets: secrets)
            let message = (error["message"] as? String).map { NativeDiagnosticRedaction.text($0, secrets: secrets) } ?? "The model endpoint reported an error"
            return .provider(message, String(raw.prefix(providerDetailLimit)))
        }

        var errorDescription: String? {
            switch self {
            case .invalidResponse: return "The model endpoint returned an invalid response"
            case .http(let status, let detail):
                return detail.isEmpty ? "The model endpoint answered HTTP \(status)" : "The model endpoint answered HTTP \(status): \(detail)"
            case .malformedEvent: return "The model endpoint returned a malformed stream"
            case .noUsableModels: return "The endpoint responded, but none of its model entries had a usable identifier"
            case .server(let detail), .provider(let detail, _): return detail
            case .interrupted: return "The response stream ended before completion"
            }
        }
    }

    let config: NativeChatConfig
    var session: URLSession = URLSession.shared
    var admission: NativeInferenceAdmission? = nil
    var thinkingOff = false
    var limits: NativeChatTransportLimits = .configured
    var clock: NativeChatLimitClock = .continuous

    func withoutThinking() -> NativeChatClient {
        var copy = self
        copy.thinkingOff = true
        return copy
    }

    func withThinkingOff() -> any NativeChatTransport { withoutThinking() }
    var contextClient: NativeChatClient? { self }

    static func foreground(config: NativeChatConfig) -> NativeChatClient {
        NativeChatClient(config: config, admission: .configured())
    }

    private func admitted<T: Sendable>(
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        guard let admission else { return try await operation() }
        return try await admission.holdForeground(endpoint: config.baseURL) { try await operation() }
    }

    static let maximumReplyBytes = NativeTaskGenerationCompletion.maximumBytes

    static func heldBytes(_ snapshot: NativeChatStreamSnapshot, thinking: Int) -> Int {
        thinking + snapshot.content.utf8.count
            + snapshot.toolCalls.reduce(0) { $0 + $1.id.utf8.count + $1.name.utf8.count + $1.arguments.utf8.count }
    }

    static func checkHeld(_ snapshot: NativeChatStreamSnapshot, thinking: Int) throws {
        guard heldBytes(snapshot, thinking: thinking) <= maximumReplyBytes else { throw NativeChatLimitError(.sizeCap) }
    }

    private func watched<T: Sendable>(
        _ request: URLRequest, _ body: @escaping @Sendable (NativeChatLineWatch) async throws -> T
    ) async throws -> T {
        guard limits.valid else { throw NativeChatLimitError(.connect) }
        let watch = NativeChatLineWatch(limits: limits, clock: clock, expectedBytes: request.httpBody?.count ?? 0)
        return try await watch.run { try await body(watch) }
    }

    var redactionSecrets: [String] { [config.apiKey].compactMap { $0 }.filter { !$0.isEmpty } }

    func sanitized(_ error: Error) -> Error {
        (error as? ClientError)?.redacting(redactionSecrets) ?? error
    }

    func discoverModels() async throws -> [String] {
        var request = URLRequest(url: config.modelsURL)
        request.timeoutInterval = 10
        applyAuthorization(to: &request)
        do {
            let (data, response) = try await session.data(for: request)
            let status = try statusCode(response)
            guard (200..<300).contains(status) else {
                throw ClientError.http(status, Self.errorDetail(data, secrets: redactionSecrets))
            }
            return try Self.modelIDs(from: data)
        } catch {
            throw sanitized(error)
        }
    }

    func request(
        messages: [NativeChatMessage], model: String, tools: [NativeToolSchema] = []
    ) throws -> URLRequest {
        var payload: [String: Any] = [
            "model": model,
            "stream": config.streaming,
            "messages": messages.map(Self.messageObject),
        ]
        if !tools.isEmpty {
            payload["tools"] = tools.map(\.requestObject)
            payload["tool_choice"] = "auto"
        }
        for entry in config.options.topLevel
        where !ModelParameterCatalog.reservedWireKeys.contains(entry.key) {
            payload[entry.key] = entry.payloadAny
        }
        if let kwargs = config.options.kwargsObject() {
            payload["chat_template_kwargs"] = kwargs
        } else if let kwargs = config.chatTemplateKwargsObject() {
            payload["chat_template_kwargs"] = kwargs
        }
        if thinkingOff {
            if payload["reasoning_effort"] != nil { payload["reasoning_effort"] = "low" }
            if var kwargs = payload["chat_template_kwargs"] as? [String: Any], kwargs["enable_thinking"] != nil {
                kwargs["enable_thinking"] = false
                payload["chat_template_kwargs"] = kwargs
            }
        }
        var request = URLRequest(url: config.completionsURL)
        request.httpMethod = "POST"
        request.timeoutInterval = limits.transportSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes])
        applyAuthorization(to: &request)
        return request
    }

    func stream(
        messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]
    ) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        stream(messages: messages, model: model, tools: tools, validateRequest: {})
    }

    func stream(
        messages: [NativeChatMessage], model: String, tools: [NativeToolSchema],
        validateRequest: @escaping @Sendable () async throws -> Void
    ) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        guard config.streaming else {
            return AsyncThrowingStream { continuation in
                let task = Task {
                    do {
                        try await admitted {
                            try await validateRequest()
                            try Task.checkCancellation()
                            let request = try request(messages: messages, model: model, tools: tools)
                            let snapshot = try await watched(request) { watch in
                                let (bytes, response) = try await session.bytes(for: request, delegate: watch)
                                watch.connected()
                                var data = Data()
                                for try await byte in bytes {
                                    try Task.checkCancellation()
                                    data.append(byte)
                                    if byte == 10 || data.count % 1024 == 0 { watch.line() }
                                }
                                let status = try statusCode(response)
                                guard (200..<300).contains(status) else {
                                    throw ClientError.http(status, Self.errorDetail(data, secrets: redactionSecrets))
                                }
                                let snapshot = try Self.completeSnapshot(from: data, secrets: redactionSecrets)
                                try Self.checkHeld(snapshot, thinking: Self.completeThinkingBytes(from: data))
                                return snapshot
                            }
                            try Task.checkCancellation()
                            continuation.yield(snapshot)
                        }
                        continuation.finish()
                    } catch is CancellationError {
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: sanitized(error))
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await admitted {
                        try await validateRequest()
                        try Task.checkCancellation()
                        let request = try request(messages: messages, model: model, tools: tools)
                        try await watched(request) { watch in
                            let (bytes, response) = try await session.bytes(for: request, delegate: watch)
                            watch.connected()
                            let status = try statusCode(response)
                            guard (200..<300).contains(status) else {
                                var body = Data()
                                for try await byte in bytes { body.append(byte) }
                                throw ClientError.http(status, Self.errorDetail(body, secrets: redactionSecrets))
                            }
                            var decoder = ChatSSEDecoder()
                            var chunk = Data()
                            var accumulator = NativeChatDeltaAccumulator()
                            accumulator.secrets = redactionSecrets
                            var lastSnapshot = NativeChatStreamSnapshot(content: "", toolCalls: [], finishReason: nil)
                            var completed = false
                            for try await byte in bytes {
                                try Task.checkCancellation()
                                chunk.append(byte)
                                if chunk.count >= 1024 || byte == 10 {
                                    watch.line()
                                    for payload in try decoder.feed(chunk) {
                                        chunk.removeAll(keepingCapacity: true)
                                        if payload == "[DONE]" { completed = true; break }
                                        lastSnapshot = try accumulator.consume(payload)
                                        try Self.checkHeld(lastSnapshot, thinking: accumulator.thinkingBytes)
                                        continuation.yield(lastSnapshot)
                                    }
                                    chunk.removeAll(keepingCapacity: true)
                                }
                                if completed { break }
                            }
                            if !chunk.isEmpty {
                                for payload in try decoder.feed(chunk, finishing: true) {
                                    if payload == "[DONE]" { completed = true; break }
                                    lastSnapshot = try accumulator.consume(payload)
                                    try Self.checkHeld(lastSnapshot, thinking: accumulator.thinkingBytes)
                                    continuation.yield(lastSnapshot)
                                }
                            }
                            guard completed else { throw ClientError.interrupted }
                            if !lastSnapshot.toolCalls.isEmpty, lastSnapshot.finishReason != "tool_calls" {
                                throw ClientError.malformedEvent
                            }
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: sanitized(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func completeThinkingBytes(from data: Data) -> Int {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = (object["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any] else { return 0 }
        return ["reasoning_content", "reasoning"].reduce(0) { $0 + ((message[$1] as? String)?.utf8.count ?? 0) }
    }

    static func completeSnapshot(from data: Data, secrets: [String] = []) throws -> NativeChatStreamSnapshot {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ClientError.invalidResponse
        }
        if let error = object["error"] as? [String: Any] {
            throw ClientError.provider(error, secrets: secrets)
        }
        guard let choice = (object["choices"] as? [[String: Any]])?.first,
              let message = choice["message"] as? [String: Any] else {
            throw ClientError.invalidResponse
        }
        let content = (message["content"] as? String) ?? ""
        let calls = (message["tool_calls"] as? [[String: Any]] ?? []).map { call -> NativeChatToolCall in
            let function = call["function"] as? [String: Any]
            return NativeChatToolCall(
                id: (call["id"] as? String) ?? "",
                name: (function?["name"] as? String) ?? "",
                arguments: (function?["arguments"] as? String) ?? "")
        }
        let finishReason = choice["finish_reason"] as? String
        if !calls.isEmpty,
           finishReason != "tool_calls" || calls.contains(where: { $0.id.isEmpty || $0.name.isEmpty }) {
            throw ClientError.invalidResponse
        }
        return NativeChatStreamSnapshot(content: content, toolCalls: calls, finishReason: finishReason)
    }

    static func content(from payload: String) throws -> String? {
        var accumulator = NativeChatDeltaAccumulator()
        let snapshot = try accumulator.consume(payload)
        return snapshot.content.isEmpty ? nil : snapshot.content
    }

    func modelContexts() async throws -> [String: Int] {
        var request = URLRequest(url: config.modelsURL)
        request.timeoutInterval = 10
        applyAuthorization(to: &request)
        do {
            let (data, response) = try await session.data(for: request)
            guard (200..<300).contains(try statusCode(response)) else { return [:] }
            return Self.modelContexts(from: data)
        } catch {
            throw sanitized(error)
        }
    }

    static func modelContexts(from data: Data) -> [String: Int] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["data"] as? [[String: Any]] else { return [:] }
        var contexts: [String: Int] = [:]
        for row in rows {
            guard let id = (row["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { continue }
            let top = row["top_provider"] as? [String: Any]
            let candidates = [row["context_length"], top?["context_length"], row["max_model_len"]]
            if let tokens = candidates.lazy.compactMap({ Self.positiveInteger($0) }).first { contexts[id] = tokens }
        }
        return contexts
    }

    private static func positiveInteger(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let whole = Int(exactly: number.doubleValue), whole > 0 else { return nil }
        return whole
    }

    static func modelIDs(from data: Data) throws -> [String] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["data"] as? [[String: Any]] else { throw ClientError.invalidResponse }
        let models = rows.compactMap { row -> String? in
            guard let id = row["id"] as? String else { return nil }
            let value = id.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }
        if !rows.isEmpty, models.isEmpty { throw ClientError.noUsableModels }
        guard models.count == rows.count, Set(models).count == models.count else {
            throw ClientError.invalidResponse
        }
        return models.sorted()
    }

    private func applyAuthorization(to request: inout URLRequest) {
        if let key = config.apiKey, !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
    }

    static func messageObject(_ message: NativeChatMessage) -> [String: Any] {
        var object: [String: Any] = ["role": message.role]
        if message.images.isEmpty {
            object["content"] = message.content.isEmpty ? NSNull() : message.content
        } else {
            var parts: [[String: Any]] = []
            if !message.content.isEmpty {
                parts.append(["type": "text", "text": message.content])
            }
            parts.append(contentsOf: message.images.map {
                ["type": "image_url", "image_url": ["url": $0]]
            })
            object["content"] = parts
        }
        if let toolCallID = message.toolCallID { object["tool_call_id"] = toolCallID }
        if !message.toolCalls.isEmpty {
            object["tool_calls"] = message.toolCalls.map { call in
                [
                    "id": call.id,
                    "type": "function",
                    "function": ["name": call.name, "arguments": call.arguments],
                ]
            }
        }
        return object
    }

    private func statusCode(_ response: URLResponse) throws -> Int {
        guard let http = response as? HTTPURLResponse else { throw ClientError.invalidResponse }
        return http.statusCode
    }

    static func errorDetail(_ data: Data, secrets: [String] = []) -> String {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let error = object["error"] as? [String: Any], let message = error["message"] as? String {
            let summary = NativeTransientFailure.summary(of: NativeDiagnosticRedaction.value(error, secrets: secrets)) ?? message
            return NativeDiagnosticRedaction.text(summary, secrets: secrets)
        }
        return NativeDiagnosticRedaction.payload(data, secrets: secrets)
    }
}
