import Combine
import Foundation
import SwiftUI

extension SelfTest {
    @MainActor
    static func runCompanionTranscriptContinuity() throws {
        let defaults = AppLocations.scratchPreferences()
        let require = NativeTaskFixture.require
        let messages = [UUID(), UUID(), UUID()]
        let continuity = CompanionTranscriptContinuity(defaults: defaults)
        try require(continuity.begin(conversationID: "first", messages: messages) == nil, "A new transcript opens at latest")
        continuity.scrollPhaseChanged(.interacting)
        continuity.observe(nearBottom: false, conversationID: "first")
        continuity.observe(visible: [messages[0]], ordered: messages, conversationID: "first")
        try require(continuity.position.followsLatest, "Initial layout cannot overwrite restored position")
        continuity.finishRestoring(conversationID: "first")
        try require(continuity.shouldFollowLatest, "Streaming follows latest when first opened")
        continuity.scrollPhaseChanged(.animating)
        continuity.observe(nearBottom: false, conversationID: "first")
        try require(continuity.shouldFollowLatest, "Programmatic animation never arms position writeback")
        continuity.scrollPhaseChanged(.interacting)
        continuity.observe(visible: [messages[1], messages[2]], ordered: messages, conversationID: "first")
        continuity.observe(nearBottom: false, conversationID: "first")
        try require(!continuity.shouldFollowLatest, "Reading earlier messages prevents streaming from pulling to bottom")
        let restarted = CompanionTranscriptContinuity(defaults: defaults)
        try require(restarted.begin(conversationID: "first", messages: messages) == messages[1], "Coming back while the app is open, with nothing new said, restores the first visible message")
        restarted.observe(nearBottom: true, conversationID: "first")
        try require(restarted.position.messageID == messages[1] && !restarted.position.followsLatest, "Restoration geometry does not erase saved history position")
        restarted.finishRestoring(conversationID: "first")
        restarted.scrollPhaseChanged(.interacting)
        restarted.observe(nearBottom: true, conversationID: "first")
        try require(restarted.shouldFollowLatest, "Returning to latest resumes following replies")
        restarted.scrollPhaseChanged(.idle)
        restarted.observe(nearBottom: false, conversationID: "first")
        restarted.observe(visible: [messages[0]], ordered: messages, conversationID: "first")
        try require(restarted.shouldFollowLatest && restarted.position.messageID == messages[1],
                    "Content growth at rest cannot change the reading anchor or stop following latest")
        try require(restarted.begin(conversationID: "second", messages: messages) == nil, "Another conversation has independent position")
        restarted.finishRestoring(conversationID: "second")
        restarted.scrollPhaseChanged(.interacting)
        restarted.observe(nearBottom: false, conversationID: "first")
        try require(restarted.shouldFollowLatest, "A stale view callback cannot modify another conversation")
        try require(continuity.begin(conversationID: "first", messages: messages) == nil, "Navigation restores updated latest preference")
        continuity.finishRestoring(conversationID: "first")
        continuity.scrollPhaseChanged(.interacting)
        continuity.observe(visible: [messages[1]], ordered: messages, conversationID: "first")
        continuity.observe(nearBottom: false, conversationID: "first")
        try require(restarted.begin(conversationID: "first", messages: [messages[0]]) == nil,
                    "Removed anchor falls back to latest without mutating transcript")
        let unavailable = ChatStore(nativeConfig: nil, nativeTransport: nil,
                                    repository: try LocalChatRepository(inMemory: true), artifactPersistenceEnabled: false)
        unavailable.loadDotProfile()
        unavailable.ensureVeraThread()
        unavailable.openVeraThread()
        try require(unavailable.companionOpeningError?.contains("Settings") == true && unavailable.conversationTurns.isEmpty,
                    "Missing connection shows an action without admitting a forever-pending opening")
        let missingHistory = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: nil, artifactPersistenceEnabled: false)
        try require(missingHistory.companionOpeningError?.contains("Reopen Tandem") == true,
                    "Missing history has a recovery action instead of a permanent spinner")
        try runCompanionTranscriptOpening()
        try runCompanionTranscriptScrolling()
        print("companion transcript continuity: PASS")
    }

    @MainActor
    static func runCompanionTranscriptOpening() throws {
        let require = NativeTaskFixture.require
        let whileOpen = MemoryPreferences()
        let messages = (0..<5).map { _ in UUID() }
        func scrolledUp(_ continuity: CompanionTranscriptContinuity, in thread: [UUID], to message: UUID) {
            continuity.finishRestoring(conversationID: "companion")
            continuity.scrollPhaseChanged(.interacting)
            continuity.observe(visible: [message], ordered: thread, conversationID: "companion")
            continuity.observe(nearBottom: false, conversationID: "companion")
            continuity.scrollPhaseChanged(.idle)
        }
        let continuity = CompanionTranscriptContinuity(defaults: whileOpen)
        var thread = Array(messages.prefix(3))
        try require(continuity.begin(conversationID: "companion", messages: thread) == nil, "The first opening shows the newest message")
        scrolledUp(continuity, in: thread, to: thread[0])
        continuity.left()
        try require(continuity.begin(conversationID: "companion", messages: thread) == thread[0],
                    "Leaving and coming back with nothing new said keeps the place")
        continuity.finishRestoring(conversationID: "companion")
        continuity.left()
        thread.append(messages[3])
        continuity.seen(newest: messages[3], conversationID: "companion")
        try require(continuity.begin(conversationID: "companion", messages: thread) == nil,
                    "A message that arrived while away opens the conversation on the newest message")
        try require(continuity.position.followsLatest && continuity.shouldFollowLatest == false, "The old place is dropped, and following starts once it has opened")
        continuity.finishRestoring(conversationID: "companion")
        try require(continuity.shouldFollowLatest, "After opening on the newest message it follows the latest")
        continuity.left()
        try require(continuity.begin(conversationID: "companion", messages: thread) == nil, "A dropped place does not come back on the next opening")
        scrolledUp(continuity, in: thread, to: thread[1])
        thread.append(messages[4])
        continuity.seen(newest: messages[4], conversationID: "companion")
        try require(!continuity.shouldFollowLatest && continuity.position.messageID == thread[1],
                    "A reply that arrives while reading earlier messages in the conversation leaves the place alone")
        continuity.left()
        try require(continuity.begin(conversationID: "companion", messages: thread) == thread[1],
                    "A reply seen arriving while in the conversation still counts as nothing new on coming back")
        continuity.finishRestoring(conversationID: "companion")
        continuity.left()
        try require(continuity.begin(conversationID: "companion", messages: thread, answered: 1) == nil,
                    "A reply that filled in its waiting message while away opens the conversation on the newest message")
        scrolledUp(continuity, in: thread, to: thread[2])
        let second = CompanionTranscriptContinuity(defaults: whileOpen)
        _ = second.begin(conversationID: "companion", messages: thread, answered: 1)
        scrolledUp(second, in: thread, to: thread[0])
        scrolledUp(continuity, in: thread, to: thread[2])
        let grown = thread + [UUID()]
        continuity.seen(newest: grown.last, answered: 1, conversationID: "companion")
        second.seen(newest: grown.last, answered: 1, conversationID: "companion")
        continuity.left()
        try require(continuity.begin(conversationID: "companion", messages: grown, answered: 1) == thread[2],
                    "A message arriving with the conversation open in two windows leaves the place last read where it was")
        let reopened = CompanionTranscriptContinuity(defaults: MemoryPreferences())
        try require(reopened.begin(conversationID: "companion", messages: thread) == nil, "After quitting and reopening it shows the newest message")
        let earlier = AppLocations.scratchPreferences()
        let old = try JSONEncoder().encode(["messageID": thread[1].uuidString])
        let saved = try JSONSerialization.jsonObject(with: old) as? [String: Any] ?? [:]
        earlier.set(try JSONSerialization.data(withJSONObject: saved.merging(["followsLatest": false]) { _, new in new }),
                    forKey: "companion.transcript.position.companion")
        try require(CompanionTranscriptContinuity(defaults: earlier).begin(conversationID: "companion", messages: thread) == nil,
                    "A place saved by an earlier version has no newest message with it and is ignored")
        try require(CompanionTranscriptContinuity.whileOpen !== AppLocations.preferences, "The place is kept for the life of the app and not in the saved preferences")
    }

    @MainActor
    static func runCompanionTranscriptScrolling() throws {
        let require = NativeTaskFixture.require
        let defaults = MemoryPreferences()
        let messages = (0..<6).map { _ in UUID() }
        let continuity = CompanionTranscriptContinuity(defaults: defaults)
        var publishes = 0
        let watch = continuity.objectWillChange.sink { _ in publishes += 1 }
        defer { watch.cancel() }
        _ = continuity.begin(conversationID: "scrolling", messages: messages)
        continuity.finishRestoring(conversationID: "scrolling")
        continuity.scrollPhaseChanged(.interacting)
        continuity.observe(visible: [messages[1], messages[2]], ordered: messages, conversationID: "scrolling")
        continuity.observe(visible: [messages[1], messages[2]], ordered: messages, conversationID: "scrolling")
        try require(defaults.writes == 1, "The same position set twice is written once, wrote \(defaults.writes)")
        let before = defaults.writes
        var distinct = 0
        var last: UUID?
        for tick in 0..<120 {
            let first = messages[2 + tick / 40]
            let visible = Array(messages[messages.firstIndex(of: first)!...].prefix(2 + tick % 2))
            if first != last { distinct += 1; last = first }
            continuity.observe(visible: visible, ordered: messages, conversationID: "scrolling")
        }
        try require(defaults.writes - before <= distinct,
                    "120 visibility changes write at most once per distinct position, wrote \(defaults.writes - before) for \(distinct)")
        continuity.observe(nearBottom: false, conversationID: "scrolling")
        continuity.observe(nearBottom: false, conversationID: "scrolling")
        continuity.follows(false, conversationID: "scrolling")
        try require(publishes == 0, "Scrolling never republishes the conversation pane, published \(publishes) times")
        let relaunched = CompanionTranscriptContinuity(defaults: defaults)
        let reopened = relaunched.objectWillChange.sink { _ in publishes += 1 }
        defer { reopened.cancel() }
        try require(relaunched.begin(conversationID: "scrolling", messages: messages) == messages[4],
                    "Coming back while the app is open restores the last saved reading position")
        try require(publishes == 0, "Restoring on open does not publish either")
    }
}

