import Foundation

final class NativeTaskWaitingLink: @unchecked Sendable {
    private let lock = NSLock()
    private var up: Bool
    private var taskID: String?
    private var holdAfterWait: Bool

    init(up: Bool, holdAfterWait: Bool = false) {
        self.up = up
        self.holdAfterWait = holdAfterWait
    }

    func set(up next: Bool) { lock.withLock { up = next } }
    func watch(_ id: String) { lock.withLock { taskID = id } }
    func release() { lock.withLock { holdAfterWait = false; up = true } }

    func available(_ store: NativeTaskStore) -> Bool {
        let (up, id, hold) = lock.withLock { (self.up, taskID, holdAfterWait) }
        guard up else { return false }
        guard hold, let id, let task = try? store.get(id), task.state == .blocked else { return true }
        let checkpoint = (try? NativeTaskStore.object(task.checkpoint)) ?? [:]
        return checkpoint["native_wait"] as? String != NativeTaskExecutorUnavailable.Cause.waitRanOut.rawValue
    }
}

@MainActor
enum NativeTaskWaitingSelftest {
    static let title = "Lumber prices this month"
    static let fixLine = "Keep Tandem open with the original model profile. Research will continue when it is available."
    static let credentialLine = "Keep Tandem open with the original model profile and its saved credential. Research will continue when it is available."
    static let researchNote = "Open Tandem with the saved model profile to continue this research."

    static func binding(requiresCredential: Bool = false) throws -> NativeTaskProfileBinding {
        NativeTaskProfileBinding(id: "waiting-binding", profileID: "fixture-profile",
            provider: try NativeTaskEngineIdentity(URL(string: "https://provider.test/v1")!),
            savedModel: "fixture-model", executionModel: "fixture-model", limits: try NativeTaskGenerationLimits(),
            requiresCredential: requiresCredential)
    }

    static let saved = NativeSavedProfiles(profiles: [NativeEndpointProfile(id: "fixture-profile", name: "Fixture", baseURL: "https://provider.test/v1",
        discoveredModels: ["fixture-model"], selectedModel: "fixture-model", selectionBasis: nil, lastDiscoveryAt: nil)])
    static let removed = NativeSavedProfiles(profiles: [])

    static func parked(_ checkpoint: [String: Any], profile: NativeTaskProfileBinding?, scheduleID: String? = nil,
                       conversationID: String = "waiting-work") throws -> NativeTaskReference {
        let request = try NativeResearchTaskRequest(objective: title, deliverables: ["A short summary"], title: title, scheduleID: scheduleID)
        let base = try OngoingWorkFixture.reference(conversationID: conversationID, title: title, state: "blocked",
                                                    checkpoint: checkpoint, request: request)
        return NativeTaskReference(id: base.id, origin: base.origin, engine: base.engine, request: base.request,
            createRequest: base.createRequest, body: base.body, profile: profile, remoteTaskID: base.remoteTaskID,
            deliveryState: base.deliveryState, cancelRequested: false, cancelDelivered: false, lastDeliveryError: nil,
            snapshot: base.snapshot)
    }

    static func milestone(_ reference: NativeTaskReference, _ profiles: NativeSavedProfiles?) throws -> String {
        try NativeSavedProfiles.$scoped.withValue(profiles) {
            try NativeTaskProjection.display(reference: reference, snapshot: reference.snapshot).card.milestone
        }
    }

    static func heading(_ reference: NativeTaskReference, _ profiles: NativeSavedProfiles?) throws -> String {
        try NativeSavedProfiles.$scoped.withValue(profiles) {
            try NativeTaskProjection.display(reference: reference, snapshot: reference.snapshot).card.statusTitle
        }
    }

    static func run() async throws {
        try decision()
        try cards()
        try olderCheckpoints()
        try scheduledRuns()
        try await workersSaveTheCause()
        try await waitRanOutBehindChat()
        try await linkAbsentForAMoment()
    }

    static func decision() throws {
        let require = NativeTaskFixture.require
        try require(NativeTaskExecutorUnavailable().cause == .linkAbsent, "An unavailable model link without a cause reads as the link not being there")
        try require(NativeTaskWaiting.waits(.waitRanOut, profileSaved: true) && NativeTaskWaiting.waits(.linkAbsent, profileSaved: true)
                    && NativeTaskWaiting.waits(nil, profileSaved: true),
                    "Work whose profile is still saved is waiting, whatever parked it")
        try require(!NativeTaskWaiting.waits(.waitRanOut, profileSaved: false) && !NativeTaskWaiting.waits(.linkAbsent, profileSaved: false),
                    "Work whose profile is gone needs fixing, whatever parked it")
        try require(NativeTaskWaiting.waits(.waitRanOut, profileSaved: nil) && !NativeTaskWaiting.waits(.linkAbsent, profileSaved: nil)
                    && !NativeTaskWaiting.waits(nil, profileSaved: nil),
                    "When the profile can't be checked, only a wait that ran out reads as waiting")
        let plain = try binding()
        try require(saved.holds(plain) && !removed.holds(plain), "A profile is saved only while Settings still holds it")
        let otherModel = NativeTaskProfileBinding(id: "b", profileID: "fixture-profile", provider: plain.provider, savedModel: "another-model",
                                                  executionModel: "another-model", limits: plain.limits)
        try require(!saved.holds(otherModel), "A profile whose model changed is not the profile the work was started with")
    }

    static func cards() throws {
        let require = NativeTaskFixture.require
        let plain = try binding()
        let credentialed = try binding(requiresCredential: true)
        for cause in NativeTaskExecutorUnavailable.Cause.allCases {
            let checkpoint: [String: Any] = ["native_unavailable": plain.id, "native_wait": cause.rawValue]
            let waiting = try milestone(try parked(checkpoint, profile: plain), saved)
            try require(waiting == NativeTaskWaiting.line && !waiting.lowercased().contains("profile"),
                        "Parked work whose profile is still saved reads the waiting line: \(cause.rawValue)")
            try require(try milestone(try parked(checkpoint, profile: plain), removed) == fixLine,
                        "Parked work whose profile was removed reads today's line: \(cause.rawValue)")
            try require(try milestone(try parked(checkpoint, profile: credentialed), removed) == credentialLine,
                        "Parked work whose credential profile was removed reads today's credential line: \(cause.rawValue)")
            try require(try milestone(try parked(checkpoint, profile: credentialed), saved) == NativeTaskWaiting.line,
                        "A saved credential profile is treated as present: \(cause.rawValue)")
        }
        let unknownWait = try parked(["native_unavailable": plain.id, "native_wait": "wait_ran_out"], profile: nil)
        try require(try milestone(unknownWait, saved) == NativeTaskWaiting.line, "A wait that ran out reads as waiting when the profile can't be checked")
        let unknownLink = try parked(["native_unavailable": plain.id, "native_wait": "link_absent"], profile: nil)
        try require(try milestone(unknownLink, saved) == fixLine, "A missing link reads today's line when the profile can't be checked")
        let held = try parked(["native_unavailable": plain.id, "native_wait": "wait_ran_out"], profile: plain)
        try require(try heading(held, saved) == NativeTaskWaiting.title && NativeTaskWaiting.title == "Waiting",
                    "A card waiting for the model is headed Waiting")
        try require(try heading(held, removed) == NativeTaskCardPresentation.Status.queued.title && NativeTaskCardPresentation.Status.queued.title == "Ready to continue",
                    "A parked card whose profile was removed keeps its heading")
        var unreached = try NativeSavedProfiles.$scoped.withValue(saved) {
            try NativeTaskProjection.display(reference: held, snapshot: held.snapshot).card
        }
        unreached.connectionNote = NativeTaskProjection.refreshFailedNote
        let shown = NativeDisplayBlocksView.displayed(unreached, connected: true)
        try require(NativeTaskCardView(card: shown.card, waiting: shown.waiting).heading == NativeTaskWaiting.title,
                    "A card waiting for the model keeps its heading when its progress can't be read")
        let other = try parked([:], profile: plain)
        try require(try heading(other, saved) == NativeTaskCardPresentation.Status.queued.title, "Work parked for another reason keeps its heading")
        try require(try milestone(other, saved) == "Waiting for research to become available again.",
                    "Work blocked for another reason keeps its own line")
        let companion = try OngoingWorkFixture.reference(conversationID: "waiting-work", title: "Check the garden", workerType: "companion",
                                                         state: "blocked", checkpoint: ["native_unavailable": plain.id, "native_wait": "wait_ran_out"])
        try require(try milestone(companion, nil) == NativeTaskWaiting.line, "Companion work that waited too long reads the waiting line")
    }

    static func olderCheckpoints() throws {
        let require = NativeTaskFixture.require
        let older = Data(#"{"native_unavailable":"waiting-binding","phase":"plan"}"#.utf8)
        let decoded = try JSONDecoder().decode(NativeTaskCheckpoint.self, from: older)
        try require(decoded.nativeUnavailable == "waiting-binding" && decoded.nativeWait == nil, "An older checkpoint decodes with its marker and no cause")
        let unknown = try JSONDecoder().decode(NativeTaskCheckpoint.self, from: Data(#"{"native_unavailable":"b","native_wait":"later_cause"}"#.utf8))
        try require(unknown.nativeUnavailable == "b" && unknown.nativeWait == nil, "A cause this build doesn't know reads as no cause")
        try require(try JSONDecoder().decode(NativeResearchCheckpoint.self, from: older).nativeWait == nil
                    && JSONDecoder().decode(NativeResearchCheckpoint.self, from: older).nativeUnavailable == "waiting-binding",
                    "An older research checkpoint decodes")
        try require(try JSONDecoder().decode(NativeDocumentCheckpoint.self, from: Data(#"{"native_unavailable":"waiting-binding"}"#.utf8)).nativeWait == nil,
                    "An older document checkpoint decodes")
        var earlier = NativeCompanionCheckpoint()
        earlier.nativeUnavailable = "waiting-binding"
        let earlierData = try earlier.encoded()
        try require(try NativeTaskStore.object(earlierData)["native_wait"] == nil, "A companion checkpoint without a cause saves no cause")
        let companion = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: earlierData)
        try require(companion.nativeUnavailable == "waiting-binding" && companion.nativeWait == nil, "An older companion checkpoint decodes")
        let plain = try binding()
        let reference = try parked(["native_unavailable": plain.id], profile: plain)
        try require(reference.snapshot?.checkpoint.nativeWait == nil, "The older card has no cause")
        try require(try milestone(reference, saved) == NativeTaskWaiting.line, "An older parked card whose profile is still saved reads the waiting line")
        try require(try milestone(reference, removed) == fixLine, "An older parked card whose profile was removed reads today's line")
    }

    static func scheduledRuns() throws {
        let require = NativeTaskFixture.require
        let plain = try binding()
        let waited = try parked(["native_unavailable": plain.id, "native_wait": "wait_ran_out"], profile: plain, scheduleID: "frost")
        let gone = try parked(["native_unavailable": plain.id, "native_wait": "link_absent"], profile: plain, scheduleID: "frost")
        let older = try parked(["native_unavailable": plain.id], profile: plain, scheduleID: "frost")
        func note(_ reference: NativeTaskReference, _ profiles: NativeSavedProfiles) -> String {
            NativeSavedProfiles.$scoped.withValue(profiles) { NativeScheduler.blockedLine(reference: reference, snapshot: reference.snapshot) }
        }
        try require(note(waited, saved) == NativeTaskWaiting.line, "A scheduled run parked for the wait shows the waiting line")
        try require(note(gone, removed) == NativeScheduler.blockedNote && note(waited, removed) == NativeScheduler.blockedNote,
                    "A scheduled run whose profile was removed shows today's note")
        try require(note(older, saved) == NativeTaskWaiting.line && note(older, removed) == NativeScheduler.blockedNote,
                    "A scheduled run parked by an older build follows the same rule")
        try require(NativeScheduler.blockedLine(reference: older, snapshot: nil) == NativeScheduler.blockedNote,
                    "A run without a snapshot keeps today's note")
        try require(try milestone(waited, saved) == NativeTaskWaiting.line, "A scheduled run's card reads the waiting line")
        try require(try milestone(gone, removed) == fixLine.replacingOccurrences(of: "Research", with: "Work"),
                    "A scheduled run's card whose profile was removed reads today's line")
    }

    static func parkedStep(_ name: String, store: NativeTaskStore, taskID: String, generation: Int, step: NativeTaskStepResult,
                           cause: NativeTaskExecutorUnavailable.Cause, marker: String, otherwise: String) throws {
        let require = NativeTaskFixture.require
        let checkpoint = try NativeTaskStore.object(step.checkpoint)
        let message = try NativeTaskStore.object(step.data)["message"] as? String
        try require(step.state == .blocked && checkpoint["native_unavailable"] as? String == marker
                    && checkpoint["native_wait"] as? String == cause.rawValue,
                    "\(name) parks with its marker and saves why: \(cause.rawValue)")
        try require(message == (cause == .waitRanOut ? NativeTaskWaiting.line : otherwise),
                    "\(name) saves the note that matches why it parked: \(cause.rawValue)")
        _ = try store.commitStep(taskID, generation: generation, step: step)
        try require(try store.resume(taskID, checkpointMatch: ["native_unavailable": marker]).state == .queued,
                    "\(name) still resumes on its marker: \(cause.rawValue)")
    }

    static func workersSaveTheCause() async throws {
        let modelBinding = NativeTaskAdmissionBinding(id: "waiting-binding", admissionBase: URL(string: "https://provider.test/v1")!,
                                                      enrollmentDigest: String(repeating: "a", count: 64))
        let identity = NativeWorkerIdentity(assistantName: "Nova", ownerName: "Jordan")
        let resource = try NativeInferenceAdmission.resource(for: modelBinding.admissionBase)
        for cause in NativeTaskExecutorUnavailable.Cause.allCases {
            for kind in ["research", "document"] {
                let repository = try LocalChatRepository(inMemory: true)
                let store = NativeTaskStore(database: repository.database)
                let arbiter = NativeInferenceArbiter(cooldown: 0)
                let exchange = NativeTaskGenerationExchange(store: store, admission: { .local(arbiter) }, queueSeconds: 0.2)
                let request = kind == "research"
                    ? try NativeResearchTaskRequest(objective: "What color is the fictional moon Luma?", deliverables: ["A cited answer"])
                    : try NativeResearchTaskRequest(objective: "Workshop plan", deliverables: ["Benches"], workerType: "document", title: "Workshop plan")
                _ = try store.create(workerType: kind, payload: try nativeTaskEncoded(NativeResearchTaskPayload(request: request, nativeBinding: modelBinding)),
                                     idempotencyKey: kind + cause.rawValue)
                guard let task = try store.claim(workerTypes: [kind]) else { throw NativeTaskFixture.Failure.assertion("The \(kind) work is claimed") }
                var chat: NativeInferenceArbiter.Lease?
                if cause == .waitRanOut {
                    _ = try await exchange.ready(taskID: task.id, binding: modelBinding)
                    chat = try await arbiter.acquire(resource: resource, priority: .foreground, queueSeconds: 1)
                }
                let step: NativeTaskStepResult
                if kind == "research" {
                    let search = NativeResearchSearch { _, _ in [] }
                    step = try await NativeResearchWorker.step(task, exchange: exchange, search: search, identity: identity)
                } else {
                    step = try await NativeDocumentWorker.step(task, exchange: exchange, identity: identity)
                }
                if let chat { await arbiter.release(chat) }
                try parkedStep(kind, store: store, taskID: task.id, generation: task.generation, step: step, cause: cause, marker: modelBinding.id,
                               otherwise: kind == "research" ? researchNote : "Open Tandem with the saved model profile to continue writing this document.")
            }
            for dsh in [false, true] {
                let harness = try NativeCompanionHarness(rules: [:]) { _ in .text("Done.") }
                let dot = try NativeCompanionTaskPayload(assignment: "Check the garden", mode: "manual")
                let payload = NativeResearchTaskPayload(request: try NativeResearchTaskRequest(dot: dot), nativeBinding: modelBinding)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                _ = try harness.store.create(workerType: "companion", payload: try NativeTaskStore.canonical(try encoder.encode(payload)),
                                             idempotencyKey: "companion" + cause.rawValue)
                guard let task = try harness.store.claim(workerTypes: ["companion"]) else { throw NativeTaskFixture.Failure.assertion("The companion work is claimed") }
                let step: NativeTaskStepResult
                if dsh {
                    step = try await NativeDSHWorker.step(task, environment: harness.environment,
                        driver: { _, _ in throw NativeTaskExecutorUnavailable(cause: cause) },
                        model: { _, _, _, _, _, _ in throw NativeTaskExecutorUnavailable(cause: cause) })
                } else {
                    step = try await NativeCompanionWorker.step(task, environment: harness.environment) { _, _, _, _, _, _ in
                        throw NativeTaskExecutorUnavailable(cause: cause)
                    }
                }
                try parkedStep(dsh ? "The fourth kind of work" : "Companion work", store: harness.store, taskID: task.id, generation: task.generation,
                               step: step, cause: cause, marker: modelBinding.id, otherwise: "Open Tandem with the saved model profile to continue this work.")
            }
        }
    }

    nonisolated static func answer(_ job: NativeTaskGenerationJob) -> NativeTaskGenerationCompletion {
        .text(job.phase == "plan" ? "{\"subquestions\": [\"What is Luma?\"]}" : "Luma is blue [1].\n\nSources\n[1] Fictional moon guide")
    }

    static func card(_ harness: NativeTaskEngineHarness, _ reference: NativeTaskReference) throws -> String {
        guard let current = try harness.repository.taskReference(id: reference.id),
              let snapshot = try harness.repository.taskProjection(id: reference.id)?.snapshot else {
            throw NativeTaskFixture.Failure.assertion("The parked work has a card")
        }
        return try NativeSavedProfiles.$scoped.withValue(saved) {
            try NativeTaskProjection.display(reference: current, snapshot: snapshot).card.milestone
        }
    }

    static func waitRanOutBehindChat() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let arbiter = NativeInferenceArbiter(cooldown: 0)
        let watcher = NativeTaskStore(database: repository.database)
        let link = NativeTaskWaitingLink(up: true, holdAfterWait: true)
        let harness = try NativeTaskEngineHarness.makeTurns(repository: repository, counter: counter,
            isProfileAvailable: { _ in link.available(watcher) }, arbiter: arbiter, queueSeconds: 0.3) { answer($0) }
        let resource = try NativeInferenceAdmission.resource(for: harness.profile.provider.base)
        let chat = try await arbiter.acquire(resource: resource, priority: .foreground, queueSeconds: 1)
        try await harness.start()
        let reference = try await harness.submit("What color is the fictional moon Luma?")
        guard let remote = reference.remoteTaskID else { throw NativeTaskFixture.Failure.assertion("The work is handed off") }
        link.watch(remote)
        let parked = try await harness.wait(seconds: 60) {
            let task = try watcher.get(remote)
            let checkpoint = try NativeTaskStore.object(task.checkpoint)
            return task.state == .blocked && checkpoint["native_wait"] as? String == NativeTaskExecutorUnavailable.Cause.waitRanOut.rawValue
                && checkpoint["native_unavailable"] as? String == harness.profile.id
        }
        try require(parked, "Work that waits too long behind a chat reply is parked, not failed")
        try require(try await harness.wait(seconds: 30) { try harness.state(reference) == .blocked }, "The card sees the parked work")
        let line = try card(harness, reference)
        try require(line == NativeTaskWaiting.line && !line.lowercased().contains("profile"),
                    "The card of work that waited too long reads the waiting line and names no profile: \(line)")
        try require(await counter.count(prefix: "generate:") == 0, "Nothing reached the model while the chat reply held it")
        await arbiter.release(chat)
        link.release()
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed },
                    "The parked work carries on by itself once the model is free")
        let plans = await counter.count("generate:plan")
        let syntheses = await counter.count("generate:synthesize")
        let searches = await counter.count("search")
        try require(plans == 1 && syntheses == 1 && searches == 1, "No step ran twice: \([plans, syntheses, searches])")
        await harness.stop()
    }

    static func linkAbsentForAMoment() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let watcher = NativeTaskStore(database: repository.database)
        let link = NativeTaskWaitingLink(up: false)
        let harness = try NativeTaskEngineHarness.makeTurns(repository: repository, counter: counter,
            isProfileAvailable: { _ in link.available(watcher) }) { answer($0) }
        try await harness.start()
        let reference = try await harness.submit("What color is the fictional moon Luma?")
        guard let remote = reference.remoteTaskID else { throw NativeTaskFixture.Failure.assertion("The work is handed off") }
        let parked = try await harness.wait(seconds: 60) {
            let task = try watcher.get(remote)
            let checkpoint = try NativeTaskStore.object(task.checkpoint)
            return task.state == .blocked && checkpoint["native_wait"] as? String == NativeTaskExecutorUnavailable.Cause.linkAbsent.rawValue
        }
        try require(parked, "Work started while the model link is away is parked")
        try require(try await harness.wait(seconds: 30) { try harness.state(reference) == .blocked }, "The card sees the parked work")
        let line = try card(harness, reference)
        try require(line == NativeTaskWaiting.line, "While the link is away and the profile is still saved, the card reads the waiting line: \(line)")
        link.set(up: true)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed },
                    "When the link checks in, the work starts and runs to its result with nothing pressed")
        let plans = await counter.count("generate:plan")
        let syntheses = await counter.count("generate:synthesize")
        let searches = await counter.count("search")
        try require(plans == 1 && syntheses == 1 && searches == 1, "No step ran twice: \([plans, syntheses, searches])")
        await harness.stop()
    }
}
