import Foundation

enum NativeTaskHTTPError: Error, LocalizedError, Equatable, Sendable {
    case unavailable
    case status(Int)
    case invalidResponse

    var canRetry: Bool {
        switch self {
        case .unavailable, .invalidResponse: return true
        case .status(let status): return status == 408 || status == 429 || status >= 500
        }
    }

    var errorDescription: String? {
        switch self {
        case .unavailable: return "This couldn't be reached."
        case .status(let status) where status == 401 || status == 403:
            return "This request wasn't allowed."
        case .status(let status) where status == 404:
            return "This couldn't be found."
        case .status(let status) where status == 409:
            return "This conflicts with an earlier request."
        case .status(let status) where status == 422:
            return "This request couldn't be accepted."
        case .status: return "This couldn't start right now."
        case .invalidResponse: return "The reply couldn't be read."
        }
    }
}

final class NativeTaskRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct NativeTaskClient: Sendable {
    let request: @Sendable (String, URL, Data?, TimeInterval) async throws -> (Data, Int)

    static let live = NativeTaskClient { method, url, body, timeout in
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        let session = OutboundGuard.session(configuration: configuration, delegate: NativeTaskRedirectGuard(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let response = response as? HTTPURLResponse else { throw NativeTaskHTTPError.invalidResponse }
            var data = Data()
            let maximumBytes = url.path.hasSuffix("/native/ready") ? 8_000_000 : NativeTaskStore.maximumSnapshotBytes
            for try await byte in bytes {
                guard data.count < maximumBytes else { throw NativeTaskHTTPError.invalidResponse }
                data.append(byte)
            }
            return (data, response.statusCode)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as NativeTaskHTTPError {
            throw error
        } catch {
            throw NativeTaskHTTPError.unavailable
        }
    }

    static let stoppedPath = "stopped"

    func create(_ reference: NativeTaskReference) async throws -> NativeTaskSnapshot {
        try await create(reference, at: Self.collection(reference))
    }

    func createStopped(_ reference: NativeTaskReference) async throws -> NativeTaskSnapshot {
        try await create(reference, at: Self.collection(reference).appendingPathComponent(Self.stoppedPath))
    }

    private static func collection(_ reference: NativeTaskReference) -> URL {
        reference.engine.base.appendingPathComponent("tasks")
    }

    private func create(_ reference: NativeTaskReference, at url: URL) async throws -> NativeTaskSnapshot {
        guard try reference.createRequest.encoded() == reference.body else {
            throw NativeTaskError.invalidRequest("The saved research request no longer matches its original payload.")
        }
        let (data, status) = try await request("POST", url, reference.body, 5)
        guard (200..<300).contains(status) else { throw NativeTaskHTTPError.status(status) }
        try NativeTaskJSON.validate(data, maximumBytes: NativeTaskStore.maximumSnapshotBytes)
        guard data.count <= NativeTaskStore.maximumSnapshotBytes,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let receivedPayload = object["payload"] as? [String: Any],
              let original = try? JSONSerialization.jsonObject(with: reference.body) as? [String: Any],
              let expectedPayload = original["payload"] as? [String: Any],
              try Self.canonical(receivedPayload) == Self.canonical(expectedPayload),
              let snapshot = try? JSONDecoder().decode(NativeTaskSnapshot.self, from: data),
              snapshot.workerType == reference.createRequest.workerType,
              UUID(uuidString: snapshot.id) != nil else { throw NativeTaskHTTPError.invalidResponse }
        return snapshot
    }

    func fetch(_ reference: NativeTaskReference) async throws -> NativeTaskSnapshot {
        guard let id = reference.remoteTaskID, UUID(uuidString: id) != nil else { throw NativeTaskHTTPError.invalidResponse }
        let (data, status) = try await request("GET", reference.engine.base.appendingPathComponent("tasks/\(id)"), nil, 5)
        guard status == 200 else { throw NativeTaskHTTPError.status(status) }
        try NativeTaskJSON.validate(data, maximumBytes: NativeTaskStore.maximumSnapshotBytes)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let received = object["payload"] as? [String: Any],
              let original = try JSONSerialization.jsonObject(with: reference.body) as? [String: Any],
              let expected = original["payload"] as? [String: Any],
              try Self.canonical(received) == Self.canonical(expected) else { throw NativeTaskHTTPError.invalidResponse }
        let snapshot = try JSONDecoder().decode(NativeTaskSnapshot.self, from: data)
        guard snapshot.id == id, snapshot.workerType == reference.createRequest.workerType else { throw NativeTaskHTTPError.invalidResponse }
        return snapshot
    }

    func cancel(_ reference: NativeTaskReference) async throws -> NativeTaskSnapshot {
        try await act("cancel", reference)
    }

    func pause(_ reference: NativeTaskReference) async throws -> NativeTaskSnapshot {
        try await act("pause", reference)
    }

    func resume(_ reference: NativeTaskReference) async throws -> NativeTaskSnapshot {
        try await act("resume", reference)
    }

    private func act(_ verb: String, _ reference: NativeTaskReference) async throws -> NativeTaskSnapshot {
        guard let id = reference.remoteTaskID, UUID(uuidString: id) != nil else {
            throw NativeTaskHTTPError.invalidResponse
        }
        let (data, status) = try await request(
            "POST", reference.engine.base.appendingPathComponent("tasks").appendingPathComponent(id)
                .appendingPathComponent(verb), Data("{}".utf8), 5)
        guard (200..<300).contains(status) else { throw NativeTaskHTTPError.status(status) }
        try NativeTaskJSON.validate(data, maximumBytes: NativeTaskStore.maximumSnapshotBytes)
        guard data.count <= NativeTaskStore.maximumSnapshotBytes,
              let snapshot = try? JSONDecoder().decode(NativeTaskSnapshot.self, from: data),
              snapshot.id == id, snapshot.workerType == reference.createRequest.workerType else {
            throw NativeTaskHTTPError.invalidResponse
        }
        return snapshot
    }

    static func canonical(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }
}
