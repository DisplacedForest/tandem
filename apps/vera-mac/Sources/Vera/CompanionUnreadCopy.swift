import Foundation

enum CompanionUnreadCopy {
    static func pill(_ unread: Int) -> String? {
        guard unread > 0 else { return nil }
        return unread == 1 ? "1 new reply" : "\(unread) new replies"
    }
}
