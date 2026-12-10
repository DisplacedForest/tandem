import AppKit
import Combine
import Darwin
import Foundation

@MainActor
enum IdleMeasure {
    nonisolated static let mode = "--idle-measure"
    static let storeFlag = "--store"
    static let windowFlag = "--window"
    static let companionFlag = "--companion"
    static let secondsFlag = "--seconds"
    static let settleFlag = "--settle"

    struct Context {
        let config: ConfigStore
        let database: URL
        let seconds: Double
        let settle: Double
        let companion: Bool
    }

    struct Reading: Equatable {
        let cpu: Double
        let changes: Double
    }

    static var context: Context?
    private static var watching: AnyCancellable?
    private static var changes = 0

    static func cpuSeconds() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        return Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000
            + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000
    }

    static func reading(cpuBefore: Double, cpuAfter: Double, changes: Int, seconds: Double) -> Reading {
        guard seconds > 0 else { return Reading(cpu: 0, changes: 0) }
        return Reading(cpu: (cpuAfter - cpuBefore) / seconds * 100, changes: Double(changes) / seconds)
    }

    static func number(_ flag: String, in arguments: [String], default fallback: Double) throws -> Double {
        guard arguments.contains(flag) else { return fallback }
        guard let raw = NativeToolEval.value(flag, in: arguments), let value = Double(raw), value.isFinite, value >= 0, value > 0 || flag == settleFlag else {
            throw SavedRunShot.Refused(description: "\(flag) takes a number of seconds.")
        }
        return value
    }

    static func prepare(_ arguments: [String]) throws {
        guard AppLocations.isHeadless, let root = AppLocations.headlessRoot else {
            throw SavedRunShot.Refused(description: "This measurement keeps its own files and can't start without them.")
        }
        if let setting = NativeToolEvalIsolation.liveRefusal(ProcessInfo.processInfo.environment) {
            throw SavedRunShot.Refused(description: "Unset \(setting) first. This measurement keeps its own files and settings.")
        }
        guard let path = NativeToolEval.value(storeFlag, in: arguments), !path.isEmpty else {
            throw SavedRunShot.Refused(description: "Pass \(storeFlag) with a copy of a saved conversation file to measure.")
        }
        if let refused = SavedRunShot.refusal(path) {
            throw SavedRunShot.Refused(description: refused == .realData
                ? "\(path) is inside the app's own settings or data, so nothing was measured. Pass a copy."
                : "\(path) isn't a saved conversation file, so nothing was measured.")
        }
        guard SavedRunShot.resolved(path) != nil else {
            throw SavedRunShot.Refused(description: "\(path) isn't a saved conversation file, so nothing was measured.")
        }
        let folder = root.appendingPathComponent("idle-measure", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let database = try SavedRunShot.copy(path, into: folder)
        var settings = NativeChatSettings.fresh
        settings.onboardingState = .skipped
        let raw = settings.merging(into: [:])
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { raw }, cleansRetiredKeys: false, writeConfiguration: { _ in })
        context = Context(config: config, database: database, seconds: try number(secondsFlag, in: arguments, default: 60),
                          settle: try number(settleFlag, in: arguments, default: 30), companion: arguments.contains(companionFlag))
    }

    static func watch(_ store: ChatStore) {
        guard let context, watching == nil else { return }
        watching = store.objectWillChange.sink { _ in changes += 1 }
        Task {
            try? await Task.sleep(for: .seconds(context.settle))
            if context.companion { store.section = .vera }
            if context.companion { try? await Task.sleep(for: .seconds(5)) }
            let started = Date()
            let cpuStart = cpuSeconds()
            let changesStart = changes
            var cpuLast = cpuStart
            var changesLast = changesStart
            var last = started
            while Date().timeIntervalSince(started) < context.seconds {
                try? await Task.sleep(for: .seconds(5))
                let now = Date()
                let cpuNow = cpuSeconds()
                let step = reading(cpuBefore: cpuLast, cpuAfter: cpuNow, changes: changes - changesLast, seconds: now.timeIntervalSince(last))
                print(String(format: "idle-measure: %.1f%% of one core, %.1f store changes a second", step.cpu, step.changes))
                cpuLast = cpuNow
                changesLast = changes
                last = now
            }
            let whole = reading(cpuBefore: cpuStart, cpuAfter: cpuSeconds(), changes: changes - changesStart, seconds: Date().timeIntervalSince(started))
            let passes = await store.nativeTaskTracker?.fullPasses ?? 0
            print(String(format: "idle-measure: OVERALL %.1f%% of one core, %.1f store changes a second over %.0f seconds, %d saved work items, %d conversations, %d full passes since start",
                         whole.cpu, whole.changes, Date().timeIntervalSince(started), store.nativeTaskReferences.count, store.conversations.count, passes))
            exit(0)
        }
    }

    static func runHeadless() async {
        guard let context else { exit(2) }
        let locations = AppLocations.current
        let repository: LocalChatRepository
        do {
            repository = try LocalChatRepository(url: context.database, artifactDirectory: locations.attachments, projectsDirectory: locations.projects)
        } catch {
            FileHandle.standardError.write(Data("The saved conversation file couldn't be opened, so nothing was measured.\n".utf8))
            exit(1)
        }
        let config = context.config
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository,
                              nativeTaskConfiguration: NativeTaskConfiguration(settings: { config.nativeSettings },
                                                                               savedTemplate: { config["chat_template_kwargs"] }))
        store.companionDefaults = AppLocations.scratchPreferences()
        await store.connect()
        watch(store)
        while true { try? await Task.sleep(for: .seconds(3600)) }
    }

    static func main(_ arguments: [String]) -> Never {
        do {
            try prepare(arguments)
        } catch let refused as SavedRunShot.Refused {
            FileHandle.standardError.write(Data((refused.description + "\n").utf8))
            exit(refused.code)
        } catch {
            FileHandle.standardError.write(Data("The measurement couldn't start.\n".utf8))
            exit(1)
        }
        if arguments.contains(windowFlag) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
                MainActor.assumeIsolated {
                    guard watching == nil else { return }
                    FileHandle.standardError.write(Data("The window never started, so nothing was measured.\n".utf8))
                    exit(4)
                }
            }
            VeraApp.main()
        }
        NativeApplicationEntry.runAsync { await runHeadless() }
    }
}
