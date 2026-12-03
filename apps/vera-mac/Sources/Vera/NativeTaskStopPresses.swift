import Foundation

final class NativeTaskStopPresses: @unchecked Sendable {
    private let lock = NSLock()
    private var pressed: [UUID: Int] = [:]

    func insert(_ id: UUID) { lock.withLock { pressed[id, default: 0] += 1 } }

    func remove(_ id: UUID) {
        lock.withLock {
            guard let count = pressed[id] else { return }
            pressed[id] = count > 1 ? count - 1 : nil
        }
    }

    func contains(_ id: UUID) -> Bool { lock.withLock { pressed[id] != nil } }
}

enum NativeTaskSendGate {
    @TaskLocal static var admit: (@Sendable () async throws -> Void)?
}
