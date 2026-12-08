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
    func block(_ seconds: Double) { lock.withLock { blocking = seconds } }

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

    private static func hungCredentialThroughTheQueue() async throws {
        let require = NativeTaskFixture.require
        let endpoint = NativeEndpointProfile(id: "fixture-profile", name: "Fixture", baseURL: "https://provider.test/v1",
            discoveredModels: ["fixture-model"], selectedModel: "fixture-model", selectionBasis: .user, lastDiscoveryAt: nil)
        var settings = NativeChatSettings.fresh
        settings.profiles = [endpoint]
        settings.activeProfileID = endpoint.id
        let frozen = settings
        let credential = NativeHungCredential(blocking: 0)
        let configuration = NativeTaskConfiguration(settings: { frozen }, credentialSeconds: 0.3, credential: { credential.read($0) })
        let binding = NativeTaskProfileBinding(id: UUID().uuidString, profileID: endpoint.id,
            provider: try NativeTaskEngineIdentity(URL(string: endpoint.baseURL)!), savedModel: endpoint.selectedModel,
            executionModel: endpoint.selectedModel, limits: try NativeTaskGenerationLimits(), requiresCredential: true)
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let harness = try NativeTaskEngineHarness.makeTurns(repository: repository, counter: counter,
            isProfileAvailable: { _ in await configuration.isAvailable(binding) },
            profileState: { _ in await configuration.state(binding) }) { job in
            _ = try await configuration.load(binding)
            if job.phase == "outline" {
                return .text("{\"sections\":[{\"heading\":\"Layout\",\"instructions\":\"Describe the bench layout\"},{\"heading\":\"Tools\",\"instructions\":\"List the tools\"}]}")
            }
            return job.phase.hasPrefix("draft") ? .text("{\"text\":\"Draft for \(job.phase).\"}") : .text("{\"text\":\"Revised \(job.phase).\"}")
        }
        try await harness.start()
        let warm = try await harness.submitDocument(title: "Shed plan", brief: "Workshop notes for the shed", inputs: ["Shed by the gate"])
        try require(try await harness.wait(seconds: 30) { try harness.state(warm) == .completed }, "With the credential answering, work finishes")

        credential.block(4)
        let first = ContinuousClock.now
        let one = try await harness.submitDocument(title: "Bench plan", brief: "Workshop notes for the bench", inputs: ["Bench along the wall"])
        try require(try await harness.wait(seconds: 10) { try harness.state(one) == .needsDecision },
                    "Work whose credential read hangs before its request is fetched stops and asks, instead of waiting out the request limit")
        let settled = nativeTaskSeconds(first.duration(to: .now))
        let snapshot = try repository.taskProjection(id: one.id)!.snapshot!
        let card = try NativeTaskProjection.display(reference: try repository.taskReference(id: one.id)!, snapshot: snapshot).card
        try require(card.canRetry && card.milestone == NativeTaskWorkerFailures.credentialUnreadableMessage,
                    "It says plainly that the credential couldn't be read and offers Retry: \(card.milestone)")
        let second = ContinuousClock.now
        let two = try await harness.submitDocument(title: "Shelf plan", brief: "Workshop notes for the shelf", inputs: ["Shelf above the bench"])
        try require(try await harness.wait(seconds: 10) { try harness.state(two) == .needsDecision },
                    "With the first read still hung, the next piece of work gets its turn and settles too")
        let next = nativeTaskSeconds(second.duration(to: .now))
        try require(settled < 3 && next < 3 && credential.most <= 1 && configuration.reads.outstanding <= 1,
                    "Both settled within the read limit and a few polls, with one read outstanding: \(settled) s, \(next) s, \(credential.most)")
        credential.unblock()
        let ended = ContinuousClock.now
        while configuration.reads.outstanding > 0, nativeTaskSeconds(ended.duration(to: .now)) < 10 {
            try await Task.sleep(for: .milliseconds(50))
        }
        try require(configuration.reads.outstanding == 0 && configuration.reads.waiters == 0, "The hung read ends and nothing is left reading or waiting")
        let before = await counter.count("generate:outline")
        await harness.tracker.retry(one.id)
        try require(try await harness.wait(seconds: 30) { try harness.state(one) == .completed }, "Retry finishes once the credential answers")
        let after = await counter.count("generate:outline")
        try require(after == before + 1, "The retry asked for its outline exactly once: \(after - before)")
        await harness.stop()
    }

    private static func canceledReads() async throws {
        let require = NativeTaskFixture.require
        let reads = NativeCredentialReads()
        let slow = NativeHungCredential(blocking: 2)
        let call = NativeCredentialCall(call: { slow.read($0) })
        let early = Task { () -> NativeCredentialRead? in
            withUnsafeCurrentTask { $0?.cancel() }
            return await reads.value("early", seconds: 5, read: call)
        }
        let started = ContinuousClock.now
        let earlyValue = await early.value
        try require(earlyValue == nil && nativeTaskSeconds(started.duration(to: .now)) < 0.5 && slow.total == 0,
                    "A check that is already canceled gives up at once and starts no read")
        let racing = Task { await reads.value("racing", seconds: 5, read: call) }
        try await Task.sleep(for: .milliseconds(100))
        let cancelAt = ContinuousClock.now
        racing.cancel()
        let racingValue = await racing.value
        try require(racingValue == nil && nativeTaskSeconds(cancelAt.duration(to: .now)) < 0.5 && reads.waiters == 0,
                    "Canceling a check during a hung read lets go at once and leaves nothing waiting")
        let holder = Task { await reads.value("shared", seconds: 5, read: call) }
        try await Task.sleep(for: .milliseconds(100))
        let readsBefore = slow.total
        let joining = Task { () -> NativeCredentialRead? in
            withUnsafeCurrentTask { $0?.cancel() }
            return await reads.value("shared", seconds: 5, read: call)
        }
        let joinAt = ContinuousClock.now
        let joinValue = await joining.value
        try require(joinValue == nil && nativeTaskSeconds(joinAt.duration(to: .now)) < 0.5 && slow.total == readsBefore && reads.waiters == 1,
                    "A canceled check beside a read already running gives up at once, starts nothing and leaves only the first waiting")
        let held = await holder.value
        let ended = ContinuousClock.now
        while reads.outstanding > 0, nativeTaskSeconds(ended.duration(to: .now)) < 10 {
            try await Task.sleep(for: .milliseconds(50))
        }
        try require(held?.value == "synthetic-binding-key" && reads.waiters == 0 && reads.outstanding == 0,
                    "The first check still gets its answer, and nothing is left behind")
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
                if let failure = answer?["failure"] as? String { delivered.fail(failure, job: answer?["job_id"] as? String ?? "") }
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
        try require(credential.most <= 1 && adapter.reads.outstanding <= 1,
                    "Repeated polls while the credential hangs keep at most one read outstanding: \(credential.most)")
        try await Task.sleep(for: .milliseconds(300))
        try require(adapter.reads.waiters == 0, "Every check that gave up has let go, so nothing is left waiting on the hung read: \(adapter.reads.waiters)")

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
        let checks = NativeHungCounter()
        let lapseJob = hungJob(binding, remote: remote, attempt: "hung-2", deadline: 5)
        current.set(lapseJob)
        let lapsing = NativeTaskGenerationBroker(repository: repository, client: client, configuredBase: { engine.base },
            isProfileAvailable: { _ in checks.next() == 1 },
            unavailableCode: { _ in "credential_unavailable" },
            complete: { _, _ in .text("Unreachable") })
        await lapsing.poll()
        try require(delivered.failed(job: lapseJob.id) == ["credential_unavailable"],
                    "When the credential lapses after a request was handed over, the request is answered with that failure instead of left waiting: \(delivered.failed(job: lapseJob.id))")

        let quietCredential = NativeHungCredential(blocking: 3)
        let quiet = NativeTaskConfiguration(settings: { frozen }, credentialSeconds: 2, credential: { quietCredential.read($0) })
        let answered = NativeHungWire()
        answered.set(hungJob(binding, remote: remote, attempt: "hung-3", deadline: 5))
        let quietClient = NativeTaskClient { _, url, body, _ in
            if url.lastPathComponent == "ready", let wire = answered.wire { return (wire, 200) }
            if url.lastPathComponent == "result" {
                let answer = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                if let failure = answer?["failure"] as? String { answered.fail(failure) }
                return (Data("{}".utf8), 200)
            }
            throw NativeTaskHTTPError.unavailable
        }
        let stopping = NativeTaskGenerationBroker(repository: repository, client: quietClient, configuredBase: { engine.base },
            isProfileAvailable: { await quiet.isAvailable($0) }, profileState: { await quiet.state($0) },
            complete: { _, _ in .text("Unreachable") })
        let polling = Task { await stopping.poll() }
        try await Task.sleep(for: .milliseconds(150))
        polling.cancel()
        await polling.value
        try await Task.sleep(for: .milliseconds(300))
        try require(answered.failed.isEmpty, "A poll stopped while it waits on the credential reports nothing, so no work is wrongly marked as failed: \(answered.failed)")

        try await canceledReads()
        try await hungCredentialThroughTheQueue()
        print("  hung generation OK (credential hang bounded by the request deadline, one read outstanding, no waiters left, work settles and the queue frees, recovery)")
    }
}

final class NativeHungWire: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    private var marked = false

    private var failures: [(job: String, code: String)] = []

    var wire: Data? { lock.withLock { data } }
    var seen: Bool { lock.withLock { marked } }
    var failed: [String] { lock.withLock { failures.map(\.code) } }

    func failed(job: String) -> [String] { lock.withLock { failures.filter { $0.job == job }.map(\.code) } }

    func fail(_ code: String, job: String = "") { lock.withLock { failures.append((job, code)) } }

    func set(_ job: NativeTaskGenerationJob) { lock.withLock { data = try? nativeTaskEncoded(job) } }
    func mark() { lock.withLock { marked = true } }
}

final class NativeHungCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> Int { lock.withLock { count += 1; return count } }
}
