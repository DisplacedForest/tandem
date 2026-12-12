import Foundation
import GRDB

extension NativePreferenceStore {
    static func identity(_ base: NativeWorkerIdentity, database: DatabaseQueue) -> NativeWorkerIdentity {
        var identity = base
        identity.preferences = NativePreferenceStore(database: database).activeStatements()
        identity.outputRules = { NativePreferenceStore(database: database).outputRules() }
        return identity
    }

    static func turnGuard(id: UUID, attempt: UUID?) -> @Sendable (Database) throws -> Bool {
        let key = id.uuidString
        return { db in
            guard let attempt, let row = try Row.fetchOne(db, sql: "SELECT state, attempt FROM native_conversation_turns WHERE id = ?",
                                                          arguments: [key]) else { return false }
            let state: String? = row["state"]
            let saved: String? = row["attempt"]
            return state == NativeConversationTurn.State.running.rawValue && saved.flatMap(UUID.init(uuidString:)) == attempt
        }
    }
}

final class NativeStepPreferences: @unchecked Sendable {
    private let lock = NSLock()
    private var last: [String]
    private let read: @Sendable () throws -> [String]

    init(opening: [String], read: @escaping @Sendable () throws -> [String]) {
        last = opening
        self.read = read
    }

    func next() -> [String] {
        let fresh = try? read()
        return lock.withLock {
            if let fresh {
                let active = Set(fresh)
                last = last.filter { active.contains($0) }
            }
            return last
        }
    }

    var latest: [String] { lock.withLock { last } }
}

extension ChatStore {
    var nativePreferenceStore: NativePreferenceStore? {
        (repository as? LocalChatRepository).map { NativePreferenceStore(database: $0.database) }
    }

    func activePreferenceStatements() -> [String] {
        nativePreferenceStore?.activeStatements() ?? []
    }

    static func preferenceCaptureRequest(for turn: NativeConversationTurn, text: String, stored: [Message]?) -> NativePreferenceCaptureRequest? {
        guard turn.preferenceEligible == true, turn.mode == .chat, turn.companionEvent == nil,
              let current = turn.history.lastIndex(where: { $0.id == turn.userMessageID }),
              turn.history[current].role == Message.Role.user.rawValue else { return nil }
        let written = turn.history[current].text
        guard written == text, !written.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var previous: String?
        if let stored, let position = stored.firstIndex(where: { $0.id == turn.userMessageID }) {
            previous = stored[..<position].last(where: { $0.role == .user && $0.contentType != .runOrigin })?.id.uuidString
        }
        return NativePreferenceCaptureRequest(
            key: NativePreferenceCaptureKey(turnID: turn.id.uuidString, conversationID: turn.conversationID,
                                            userMessageID: turn.userMessageID.uuidString),
            previousUserMessageID: previous, text: written)
    }

    func capturePreference(for turn: NativeConversationTurn, text: String, transport: any NativeChatTransport,
                           model: String) async -> NativePreferenceCaptureOutcome {
        guard capturesPreferences, let local = repository as? LocalChatRepository, (turnRepository as? LocalChatRepository) === local,
              let store = nativePreferenceStore,
              let request = Self.preferenceCaptureRequest(for: turn, text: text,
                                                          stored: try? repository?.messages(conversationID: turn.conversationID)) else { return .none }
        let classify: @Sendable (String) async -> String?
        if let preferenceClassifier {
            classify = preferenceClassifier
        } else if !model.isEmpty {
            let timeout = preferenceClassifierTimeout
            classify = { body in await NativePreferenceClassifier.request(transport: transport, model: model, body: body, timeout: timeout) }
        } else {
            classify = { _ in nil }
        }
        let stillCurrent = NativePreferenceStore.turnGuard(id: turn.id, attempt: turn.attempt)
        let isCurrent: @Sendable () async -> Bool = { @MainActor [weak self] in
            guard let self else { return false }
            return await self.turnCurrency(turn) == .current
        }
        let outcome = await NativePreferenceCapture.run(request, store: store, classify: classify,
                                                        isCurrent: isCurrent, stillCurrent: stillCurrent)
        switch outcome {
        case .saved, .changed, .removed:
            preferencesRevision += 1
            refreshPreferenceMarkers(conversationID: turn.conversationID)
        case .none, .failed, .full, .tooLong, .unavailable, .removalFailed, .changeFailed, .unclear, .unchanged, .permission, .askFirst: break
        }
        return outcome
    }

    func currentPreferenceNote(_ outcome: NativePreferenceCaptureOutcome, turn: NativeConversationTurn) -> String? {
        guard let store = nativePreferenceStore else { return nil }
        let record = try? store.capture(turnID: turn.id.uuidString, userMessageID: turn.userMessageID.uuidString)
        return NativePreferenceCapture.promptNote(outcome, record: record, store: store)
    }

    func keptPreference(_ turn: NativeConversationTurn) -> String? {
        ((try? nativePreferenceStore?.captureMarkers(conversationID: turn.conversationID)) ?? nil)?[turn.userMessageID]?.text
    }

    func revertPreferenceCapture(_ turn: NativeConversationTurn) {
        guard let store = nativePreferenceStore, (try? store.revertCapture(turnID: turn.id.uuidString)) == true else { return }
        preferencesRevision += 1
        refreshPreferenceMarkers(conversationID: turn.conversationID)
    }

    func refreshPreferenceMarkers(conversationID: String) {
        guard let store = nativePreferenceStore, let current = try? store.captureMarkers(conversationID: conversationID) else { return }
        let next = current.isEmpty ? nil : current
        if preferenceMarkers[conversationID] != next { preferenceMarkers[conversationID] = next }
    }

    func preferenceMarker(for message: Message, in conversationID: String) -> TranscriptMarker? {
        preferenceMarkers[conversationID]?[message.id]
    }
}
