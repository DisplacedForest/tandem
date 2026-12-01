import Foundation

struct NativeMemoryGroomOutcome: Equatable, Sendable {
    var removedIDs: [String]
    var invalidatedProposalCount: Int
    var dryRun: Bool
    var error: String?
    var finishedAt: Date

    var removedCount: Int { removedIDs.count }

    var label: String {
        if error != nil { return MemoryScreenCopy.groomFailed }
        if dryRun { return MemoryScreenCopy.groomWouldRemove(removedCount) }
        if removedCount == 0, invalidatedProposalCount > 0 { return MemoryScreenCopy.groomDismissed(invalidatedProposalCount) }
        return MemoryScreenCopy.groomRemoved(removedCount)
    }
}

enum NativeMemoryGroom {
    static func expired(
        records: [NativeMemoryRecord], now: Date, calendar: Calendar
    ) -> [NativeMemoryRecord] {
        records.filter { isExpired($0, now: now, calendar: calendar) }
    }

    static func isExpired(_ record: NativeMemoryRecord, now: Date, calendar: Calendar) -> Bool {
        guard record.status == .approved, record.durability == .episodic,
              let expiry = record.expiry else { return false }
        var storage = Calendar(identifier: .gregorian)
        storage.timeZone = TimeZone(secondsFromGMT: 0) ?? storage.timeZone
        var local = Calendar(identifier: .gregorian)
        local.timeZone = calendar.timeZone
        let expiryDay = storage.dateComponents([.year, .month, .day], from: expiry)
        let today = local.dateComponents([.year, .month, .day], from: now)
        guard let expiryYear = expiryDay.year, let expiryMonth = expiryDay.month,
              let expiryDate = expiryDay.day, let todayYear = today.year,
              let todayMonth = today.month, let todayDate = today.day else { return false }
        return (expiryYear, expiryMonth, expiryDate) < (todayYear, todayMonth, todayDate)
    }

    static func danglingProposals(
        pending: [NativeMemoryProposal], liveRecordIDs: Set<String>
    ) -> [NativeMemoryProposal] {
        pending.filter { proposal in
            !proposal.targetIDs.isEmpty
                && proposal.targetIDs.contains { !liveRecordIDs.contains($0) }
        }
    }

    static func missingTarget(
        of proposal: NativeMemoryProposal, liveRecordIDs: Set<String>
    ) -> String? {
        proposal.targetIDs.first { !liveRecordIDs.contains($0) }
    }
}
