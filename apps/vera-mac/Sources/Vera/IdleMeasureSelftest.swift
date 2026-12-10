import Combine
import Foundation

@MainActor
enum IdleMeasureSelftest {
    static func run() throws {
        let require = NativeTaskFixture.require
        let half = IdleMeasure.reading(cpuBefore: 1, cpuAfter: 6, changes: 20, seconds: 10)
        try require(half == IdleMeasure.Reading(cpu: 50, changes: 2), "Five seconds of work in ten is half of one core")
        try require(IdleMeasure.reading(cpuBefore: 1, cpuAfter: 2, changes: 3, seconds: 0) == IdleMeasure.Reading(cpu: 0, changes: 0), "No time gives no reading")
        try require(IdleMeasure.cpuSeconds() > 0, "The process's own time can be read")
        let repository = try LocalChatRepository(inMemory: true)
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository, artifactPersistenceEnabled: false)
        store.reloadNativeTaskReferences()
        var announced = 0
        let watching = store.objectWillChange.sink { _ in announced += 1 }
        store.reloadNativeTaskReferences()
        store.reloadNativeTaskReferences()
        watching.cancel()
        try require(announced == 0, "Reading saved work again when nothing changed announces no change")
        print("  idle measure OK (a reading's maths, the process's own time, an unchanged reload announces nothing)")
    }
}
