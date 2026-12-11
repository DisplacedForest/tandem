import Foundation
import os

struct NativeChatTransportLimits: Sendable, Equatable {
    static let defaultConnectSeconds: Double = 10
    static let defaultFirstLineSeconds: Double = 120
    static let defaultQuietSeconds: Double = 120
    static let transportMarginSeconds: Double = 30
    static let connectSetting = "VERA_CHAT_CONNECT_SECONDS"
    static let firstLineSetting = "VERA_CHAT_FIRST_LINE_SECONDS"
    static let quietSetting = "VERA_CHAT_QUIET_SECONDS"
    static let configured = NativeChatTransportLimits(environment: ProcessInfo.processInfo.environment)

    var connect: Double
    var firstLine: Double
    var quiet: Double

    init(connect: Double = Self.configured.connect, firstLine: Double = Self.configured.firstLine,
         quiet: Double = Self.configured.quiet) {
        self.connect = connect
        self.firstLine = firstLine
        self.quiet = quiet
    }

    init(environment: [String: String]) {
        func seconds(_ name: String, _ fallback: Double) -> Double {
            guard let raw = environment[name]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let value = Double(raw), value.isFinite, value > 0, value <= 86400 else { return fallback }
            return value
        }
        self.init(connect: seconds(Self.connectSetting, Self.defaultConnectSeconds),
                  firstLine: seconds(Self.firstLineSetting, Self.defaultFirstLineSeconds),
                  quiet: seconds(Self.quietSetting, Self.defaultQuietSeconds))
    }

    var valid: Bool {
        [connect, firstLine, quiet].allSatisfy { $0.isFinite && $0 > 0 }
    }

    var transportSeconds: Double { max(connect, firstLine, quiet) + Self.transportMarginSeconds }

    var pollSeconds: Double { min(0.05, connect / 4, firstLine / 4, quiet / 4) }
}

enum NativeChatLimit: String, Sendable, Equatable {
    case connect
    case firstLine = "first_line"
    case quiet
    case sizeCap = "size_cap"
}

struct NativeChatLimitError: Error, LocalizedError, Equatable, Sendable {
    let limit: NativeChatLimit
    let seconds: Double

    init(_ limit: NativeChatLimit, seconds: Double = 0) {
        self.limit = limit
        self.seconds = seconds
    }

    var errorDescription: String? {
        limit == .sizeCap ? ReplyStatus.unfinished : NativeInferenceAdmission.AdmissionError.deadline.errorDescription
    }

    static func log(_ error: NativeChatLimitError) {
        Logger(subsystem: Bundle.main.bundleIdentifier ?? "app", category: "replies")
            .notice("chat_request_limit \(error.limit.rawValue, privacy: .public) \(error.seconds, privacy: .public)")
    }
}

struct NativeChatLimitClock: Sendable {
    let now: @Sendable () -> Double

    static let continuous: NativeChatLimitClock = {
        let origin = ContinuousClock.now
        return NativeChatLimitClock { nativeTaskSeconds(origin.duration(to: .now)) }
    }()
}

final class NativeChatLineWatch: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let limits: NativeChatTransportLimits
    private let clock: NativeChatLimitClock
    private let expectedBytes: Int64
    private let started: Double
    private var sent: Double?
    private var lastLine: Double?
    private var lineCount = 0

    init(limits: NativeChatTransportLimits, clock: NativeChatLimitClock, expectedBytes: Int) {
        self.limits = limits
        self.clock = clock
        self.expectedBytes = Int64(expectedBytes)
        self.started = clock.now()
    }

    var lines: Int { lock.withLock { lineCount } }

    func connected() {
        let now = clock.now()
        lock.withLock { sent = sent ?? now }
    }

    func line() {
        let now = clock.now()
        lock.withLock {
            sent = sent ?? now
            lastLine = now
            lineCount += 1
        }
    }

    func expired() -> NativeChatLimitError? {
        let now = clock.now()
        return lock.withLock {
            guard let sent else {
                return now - started >= limits.connect ? NativeChatLimitError(.connect, seconds: now - started) : nil
            }
            guard let lastLine else {
                return now - sent >= limits.firstLine ? NativeChatLimitError(.firstLine, seconds: now - sent) : nil
            }
            return now - lastLine >= limits.quiet ? NativeChatLimitError(.quiet, seconds: now - lastLine) : nil
        }
    }

    func watch() async throws {
        while true {
            try await Task.sleep(for: .seconds(limits.pollSeconds))
            if let fired = expired() { throw fired }
        }
    }

    func run<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) async throws -> T {
        do {
            return try await withThrowingTaskGroup(of: T?.self) { group in
                group.addTask { try await body() }
                group.addTask { try await self.watch(); return nil }
                defer { group.cancelAll() }
                while let next = try await group.next() {
                    if let value = next { return value }
                }
                throw CancellationError()
            }
        } catch let fired as NativeChatLimitError {
            NativeChatLimitError.log(fired)
            throw fired
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard expectedBytes > 0, totalBytesSent >= expectedBytes else { return }
        connected()
    }
}
