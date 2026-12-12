import Foundation

enum CompanionUnreadCopySelftest {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Quick ask new replies: " + message) }
    }

    static func run() throws {
        try require(CompanionUnreadCopy.pill(0) == nil && CompanionUnreadCopy.pill(-1) == nil, "with nothing new there is no pill")
        try require(CompanionUnreadCopy.pill(1) == "1 new reply", "one unseen reply is named as one new reply")
        try require(CompanionUnreadCopy.pill(3) == "3 new replies" && CompanionUnreadCopy.pill(12) == "12 new replies",
                    "more than one says how many new replies")
    }
}
