import Foundation

enum NativePreferenceBeside {
    static let header = "The person saved these standing preferences earlier, so follow every one without mentioning or remarking on them:"

    static func block(_ preferences: [String]) -> String? { NativePreferencePrompt.section(preferences, header: header) }

    static func latestRequest(_ messages: [NativeChatMessage]) -> Int? {
        messages.lastIndex { message in
            message.role == "user" && message.content != NativeToolLoop.plainAnswerInstruction
                && !message.content.hasPrefix(NativeCompanionClaim.workCarryOnNote)
        }
    }

    static func replaced(_ message: NativeChatMessage, content: String) -> NativeChatMessage {
        NativeChatMessage(role: message.role, content: content, toolCallID: message.toolCallID, toolCalls: message.toolCalls, images: message.images)
    }

    static func attached(_ messages: [NativeChatMessage], preferences: [String]) -> [NativeChatMessage] {
        guard let section = block(preferences), let index = latestRequest(messages) else { return messages }
        var result = messages
        let said = messages[index].content
        result[index] = replaced(messages[index], content: said.isEmpty ? section : said + "\n\n" + section)
        return result
    }

    static func detached(_ messages: [NativeChatMessage], preferences: [String]) -> [NativeChatMessage] {
        guard let section = block(preferences), let index = latestRequest(messages) else { return messages }
        let content = Array(messages[index].content.utf8)
        var result = messages
        let alone = Array(section.utf8)
        let after = Array(("\n\n" + section).utf8)
        if content == alone {
            result[index] = replaced(messages[index], content: "")
        } else if content.count > after.count, content.suffix(after.count).elementsEqual(after) {
            result[index] = replaced(messages[index], content: String(decoding: content.dropLast(after.count), as: UTF8.self))
        }
        return result
    }
}
