import Foundation

final class NativeTaskStopPresses: @unchecked Sendable {
    private let lock = NSLock()
    private var pressed: Set<UUID> = []

    func insert(_ id: UUID) { lock.withLock { _ = pressed.insert(id) } }

    func remove(_ id: UUID) { lock.withLock { _ = pressed.remove(id) } }

    func contains(_ id: UUID) -> Bool { lock.withLock { pressed.contains(id) } }
}
