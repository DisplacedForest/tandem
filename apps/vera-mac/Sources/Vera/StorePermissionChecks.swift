import Foundation
import OSLog

extension ChatStore {
    static let permissionFailuresBeforeNotice = 3

    var permissionQuestionsNotice: String? {
        permissionCheckFailures >= Self.permissionFailuresBeforeNotice ? RulesCopy.permissionQuestionsFailing : nil
    }

    func noteMessageNotRead(_ answer: UUID) {
        if !answersWithUnreadMessage.contains(answer) { answersWithUnreadMessage.insert(answer) }
    }

    func forgetMessageNotRead(_ answer: UUID) {
        if answersWithUnreadMessage.contains(answer) { answersWithUnreadMessage.remove(answer) }
    }

    func checkNote(_ messageID: UUID) -> String? {
        answersWithUnreadMessage.contains(messageID) ? NativeRefusalList.tooLongNote : nil
    }

    func notePermissionCheckRecord(_ record: NativePermissionCheckRecord) {
        permissionCheckRecorded?(record)
    }

    func notePermissionCheck(_ source: NativeAuthorizationSource) {
        switch source {
        case .model:
            if permissionCheckFailures != 0 { permissionCheckFailures = 0 }
        case .remembered:
            return
        case .failed(let failure):
            guard failure != .tooLong else { return }
            permissionCheckFailures += 1
            Self.rulesLog.error("permission_check_failed \(failure.rawValue, privacy: .public)")
        }
    }
}
