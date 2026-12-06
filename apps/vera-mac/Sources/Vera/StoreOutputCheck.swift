import Foundation

extension ChatStore {
    func canRewriteAnswer(_ messageID: UUID) -> Bool {
        guard currentNativeTransport != nil, currentNativeConfig != nil, !outputRewriting.contains(messageID) else { return false }
        return conversations.contains { $0.messages.contains { $0.id == messageID && $0.outputNote != nil && $0.state == .complete } }
    }

    func recordOutputRewrites(_ messageID: UUID, _ spent: Int) {
        guard let c = conversations.firstIndex(where: { $0.messages.contains { $0.id == messageID } }),
              let r = conversations[c].messages.firstIndex(where: { $0.id == messageID }) else { return }
        conversations[c].messages[r].outputRewrites = max(conversations[c].messages[r].outputRewrites, spent)
        try? repository?.saveMessage(conversations[c].messages[r], conversationID: conversations[c].id, ordinal: r)
    }

    func outputRewriteStatus(_ messageID: UUID) -> String? {
        outputRewriting.contains(messageID) ? Self.checkingStatus : nil
    }

    func outputRules() -> NativeOutputRules {
        NativeOutputRules((try? nativePreferenceStore?.active()) ?? [])
    }

    func rewriteAnswer(_ messageID: UUID) {
        guard canRewriteAnswer(messageID), let transport = currentNativeTransport, let model = currentNativeConfig?.model,
              let conversation = conversations.firstIndex(where: { $0.messages.contains { $0.id == messageID } }),
              let reply = conversations[conversation].messages.firstIndex(where: { $0.id == messageID }) else { return }
        let conversationID = conversations[conversation].id
        let original = conversations[conversation].messages[reply]
        let earlier = Array(conversations[conversation].messages[..<reply])
        let preferenceStore = nativePreferenceStore
        let current: @Sendable () async -> NativeOutputRules = { NativeOutputRules((try? preferenceStore?.active()) ?? []) }
        let system = NativePreferencePrompt.section((try? preferenceStore?.active().map(\.statement)) ?? []) ?? ""
        let history = NativeChatHistoryBuilder.build(messages: earlier, systemPrompt: system)
        let judge = NativeOutputCheck.judge(transport: NativeRequestAuthorizer.chat(transport: transport, model: model))
        let rewrite: NativeOutputCheck.Rewrite = { draft, instruction in
            let asked = NativeRequestShape.withOpeningInstruction(history + [NativeChatMessage(role: "assistant", content: draft)], instruction)
            return try await NativeInferenceDeadline.run(seconds: 60) {
                var final = NativeChatStreamSnapshot(content: "", toolCalls: [], finishReason: nil)
                for try await snapshot in transport.stream(messages: asked, model: model, tools: []) {
                    guard snapshot.toolCalls.isEmpty else { throw NativeToolError.failed(NativeToolLoop.unusableAnswerMessage) }
                    final = snapshot
                }
                guard final.finishReason == "stop" else { throw NativeToolError.failed(NativeToolLoop.incompleteAnswerMessage) }
                return final.content
            }
        }
        outputRewriting.insert(messageID)
        Task { [weak self] in
            let outcome = await NativeOutputCheck.enforce(original.text, rules: current, judge: judge, rewrite: rewrite, retry: true)
            await MainActor.run {
                guard let self else { return }
                self.outputRewriting.remove(messageID)
                guard let c = self.conversations.firstIndex(where: { $0.id == conversationID }),
                      let r = self.conversations[c].messages.firstIndex(where: { $0.id == messageID }),
                      self.conversations[c].messages[r].text == original.text else { return }
                self.conversations[c].messages[r].text = outcome.text
                self.conversations[c].messages[r].outputNote = outcome.note
                self.conversations[c].messages[r].outputRewrites += outcome.rewrites
                let saved = self.conversations[c].messages[r]
                do {
                    try self.repository?.saveMessage(saved, conversationID: conversationID, ordinal: r)
                } catch {
                    self.chatConfigurationError = "The rewritten answer couldn't be saved: \(error.localizedDescription)"
                }
            }
        }
    }
}
