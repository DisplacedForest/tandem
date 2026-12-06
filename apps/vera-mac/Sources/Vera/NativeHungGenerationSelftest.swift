import Foundation

final class NativeHungCredential: @unchecked Sendable {
    private let lock = NSLock()
    private var blocking: Double
    private var running = 0
    private var peak = 0
    private var calls = 0

    init(blocking: Double) { self.blocking = blocking }

    var most: Int { lock.withLock { peak } }
    var total: Int { lock.withLock { calls } }

    func unblock() { lock.withLock { blocking = 0 } }

    func read(_ id: String) -> String? {
        let wait: Double = lock.withLock {
            running += 1
            calls += 1
            peak = max(peak, running)
            return blocking
        }
        if wait > 0 { Thread.sleep(forTimeInterval: wait) }
        lock.withLock { running -= 1 }
        return "synthetic-binding-key"
    }
}

@MainActor
extension SelfTest {
    private static func hungJob(_ binding: NativeTaskAdmissionBinding, remote: String, attempt: String, deadline: Double) -> NativeTaskGenerationJob {
        let messages = [NativeTaskGenerationMessage(role: "user", content: "Count the seed trays")]
        return NativeTaskGenerationJob(id: UUID().uuidString, taskID: remote, bindingID: binding.id,
            enrollmentDigest: binding.enrollmentDigest, admissionBase: binding.admissionBase,
            phase: "plan", attempt: attempt, messages: messages,
            messagesDigest: NativeTaskGenerationJob.digest(messages), deadlineSeconds: deadline, generation: 1)
    }

    static func runHungGeneration() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let engine = try NativeTaskEngineIdentity(URL(string: "https://runner.test/api")!)
        let endpoint = NativeEndpointProfile(id: "hung-profile", name: "Hung", baseURL: "https://provider.test/v1",
            discoveredModels: ["hung-model"], selectedModel: "hung-model", selectionBasis: .user, lastDiscoveryAt: nil)
        var settings = NativeChatSettings.fresh
        settings.profiles = [endpoint]
        settings.activeProfileID = endpoint.id
        let frozen = settings
        let credential = NativeHungCredential(blocking: 1.5)
        let adapter = NativeTaskConfiguration(settings: { frozen }, credentialSeconds: 0.2, credential: { credential.read($0) })
        let profile = NativeTaskProfileBinding(id: UUID().uuidString, profileID: endpoint.id,
            provider: try NativeTaskEngineIdentity(URL(string: endpoint.baseURL)!),
            savedModel: "hung-model", executionModel: "hung-model",
            limits: try NativeTaskGenerationLimits(maximumRequests: 4), requiresCredential: true)
        let request = try NativeResearchTaskRequest(objective: "Count the seed trays", deliverables: ["A number"])
        let reference = try repository.prepareTaskReference(origin: NativeTaskFixture.origin(repository), engine: engine, request: request, profile: profile)
        let remote = UUID().uuidString
        let saved = try repository.acknowledgeTaskReference(id: reference.id,
            snapshot: JSONDecoder().decode(NativeTaskSnapshot.self, from: NativeTaskFixture.snapshot(reference, id: remote, state: "running")))
        guard let binding = saved.createRequest.payload.nativeBinding else { throw NativeTaskFixture.Failure.assertion("The work carries its binding") }
        let deadline = 0.3
        let current = NativeHungWire()
        current.set(hungJob(binding, remote: remote, attempt: "hung-0", deadline: deadline))
        let delivered = NativeHungWire()
        let client = NativeTaskClient { _, url, body, _ in
            if url.lastPathComponent == "ready", let wire = current.wire { return (wire, 200) }
            if url.lastPathComponent == "result" {
                let answer = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                if answer?["response"] is String { delivered.mark() }
                return (Data("{}".utf8), 200)
            }
            throw NativeTaskHTTPError.unavailable
        }
        let broker = NativeTaskGenerationBroker(repository: repository, client: client, configuredBase: { engine.base },
            isProfileAvailable: { await adapter.isAvailable($0) },
            complete: { binding, _ in
                _ = try await adapter.load(binding)
                return .text("There are fourteen seed trays.")
            })

        let probe = Task.detached { () -> Double in
            try? await Task.sleep(for: .milliseconds(100))
            let asked = ContinuousClock.now
            await MainActor.run {}
            return nativeTaskSeconds(asked.duration(to: .now))
        }
        let started = ContinuousClock.now
        await broker.poll()
        let held = nativeTaskSeconds(started.duration(to: .now))
        let mainWait = await probe.value
        try require(mainWait < 0.25, "A credential read that hangs never holds the main thread, so work waiting on it isn't stuck: \(mainWait) s")
        try require(held < deadline + 0.7, "A credential read that hangs can't hold the broker past the request's own deadline: held \(held) s")

        for _ in 0..<5 { await broker.poll() }
        try require(credential.most <= 1, "Repeated polls while the credential hangs keep at most one read outstanding: \(credential.most)")

        try await Task.sleep(for: .milliseconds(1_600))
        credential.unblock()
        current.set(hungJob(binding, remote: remote, attempt: "hung-1", deadline: 5))
        let recovered = ContinuousClock.now
        var returned = false
        for _ in 0..<20 where !returned {
            await broker.poll()
            returned = delivered.seen
            if !returned { try await Task.sleep(for: .milliseconds(50)) }
        }
        let took = nativeTaskSeconds(recovered.duration(to: .now))
        try require(returned && took < 1.5, "Once the credential answers again, the next generation goes through within a poll or two: \(took) s")
        print("  hung generation OK (credential hang bounded by the request deadline, one read outstanding, recovery)")
    }
}

final class NativeHungWire: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    private var marked = false

    var wire: Data? { lock.withLock { data } }
    var seen: Bool { lock.withLock { marked } }

    func set(_ job: NativeTaskGenerationJob) { lock.withLock { data = try? nativeTaskEncoded(job) } }
    func mark() { lock.withLock { marked = true } }
}
