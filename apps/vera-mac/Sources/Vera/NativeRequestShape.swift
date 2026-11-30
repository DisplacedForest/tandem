import Foundation

enum NativeRequestShape {
    static func lateSystemIndex(_ roles: [String]) -> Int? {
        roles.indices.first { $0 > 0 && roles[$0] == "system" }
    }

    static func lateSystemIndex(_ messages: [NativeChatMessage]) -> Int? {
        lateSystemIndex(messages.map(\.role))
    }

    static func lateSystemIndex(_ messages: [NativeTaskGenerationMessage]) -> Int? {
        lateSystemIndex(messages.map(\.role))
    }

    static func withOpeningInstruction(_ history: [NativeChatMessage], _ instruction: String) -> [NativeChatMessage] {
        guard let first = history.first, first.role == "system" else {
            return [NativeChatMessage(role: "system", content: instruction)] + history
        }
        let content = first.content.isEmpty ? instruction : first.content + "\n\n" + instruction
        return [NativeChatMessage(role: "system", content: content, toolCallID: first.toolCallID, toolCalls: first.toolCalls, images: first.images)]
            + history.dropFirst()
    }
}
