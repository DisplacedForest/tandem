import Foundation

extension ChatStore {
    func serviceGrantServices() -> [NativeServiceGrantService] {
        guard let authority = nativeMCP?.authority else { return [] }
        let change = Set(authority.definitions(scope: "focused").filter { $0.action == .serviceChanges }.map(\.id))
        guard !change.isEmpty else { return [] }
        return NativeServiceGrants.services(authority.access.snapshot().flatMap(\.tools), change: change, shown: authority.serviceTool)
    }

    func proposeServiceGrant(_ typed: String, turnID: String, authorizer: NativeRequestAuthorizer) async -> NativeServiceGrantOutcome {
        let services = serviceGrantServices()
        guard !services.isEmpty else { return .none }
        return await NativeServiceGrants.propose(said: NativeTypedWords.own(typed), services: services, turnID: turnID,
                                                 authorizer: authorizer, through: serviceGrantModel)
    }

    func attachServiceGrant(after turn: NativeConversationTurn) {
        guard let store = nativePreferenceStore,
              let record = try? store.capture(turnID: turn.id.uuidString, userMessageID: turn.userMessageID.uuidString),
              record.turnID == turn.id.uuidString, let held = record.held, held.kind == .permission,
              case .card(let grant)? = held.grant,
              let conversation = conversations.first(where: { $0.id == turn.conversationID }),
              let reply = conversation.messages.first(where: { $0.id == turn.assistantMessageID }),
              !reply.displayBlocks.contains(where: { $0.id == grant.blockID }) else { return }
        attachDisplayBlock(.serviceGrant(grant), turn: turn)
    }

    func serviceGrantStillSetUp(_ candidate: NativeServiceGrantCandidate) -> Bool {
        guard let servers = nativeMCP?.servers, servers.contains(where: { $0.configuration.ruleTag == candidate.tag }) else { return false }
        return Self.serviceTags(servers)[candidate.toolID] == candidate.tag
    }

    func answerServiceGrant(_ answer: NativeServiceGrantAnswer, messageID: UUID, blockID: String) {
        guard let conversation = conversations.first(where: { $0.messages.contains { $0.id == messageID } }),
              let message = conversation.messages.first(where: { $0.id == messageID }),
              case .serviceGrant(var grant)? = message.displayBlocks.first(where: { $0.id == blockID }), grant.open else { return }
        func show(_ state: NativeServiceGrant.State, failed: Bool = false) {
            grant.state = state
            grant.failed = failed
            updateServiceGrant(grant, messageID: messageID)
        }
        switch answer {
        case .choose(let index):
            guard grant.state == .choosing, grant.candidates.indices.contains(index) else { return }
            grant.chosen = index
            show(.waiting)
        case .decline:
            show(.declined)
        case .allow:
            guard grant.state == .waiting, let candidate = grant.current else { return }
            guard serviceGrantStillSetUp(candidate),
                  let record = NativeServiceGrants.record(candidate, said: grant.said, conversationID: conversation.id,
                                                          messageID: messageID.uuidString) else {
                show(.stale)
                return
            }
            guard let saved = addRuleRecord(record) else {
                show(.waiting, failed: true)
                return
            }
            grant.saved = RuleRows.serviceToolSentence(saved, places: rulePlaces(for: [saved]))
            show(.saved)
        }
    }

    func updateServiceGrant(_ grant: NativeServiceGrant, messageID: UUID) {
        let block = NativeDisplayBlock.serviceGrant(grant)
        let stored = try? (repository as? LocalChatRepository)?.replaceDisplayBlock(block, messageID: messageID)
        guard let ci = conversations.firstIndex(where: { $0.messages.contains { $0.id == messageID } }),
              let mi = conversations[ci].messages.firstIndex(where: { $0.id == messageID }) else { return }
        if let stored {
            conversations[ci].messages[mi].displayBlocks = stored
        } else if let index = conversations[ci].messages[mi].displayBlocks.firstIndex(where: { $0.id == block.id }) {
            conversations[ci].messages[mi].displayBlocks[index] = block
        }
    }
}
