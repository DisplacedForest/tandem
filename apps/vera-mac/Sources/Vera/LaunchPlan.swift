import Foundation

enum LaunchPlan {
    enum Mode: Equatable {
        case app
        case run(String)
        case refused(String)
    }

    static let credentialMode = "--credential-reauthorization"
    static let documentArtifactMode = "--document-artifact-selftest"
    static let shotMode = "--shot"
    static let selftestMode = "--selftest"
    static let weatherLiveMode = "--weather-live-check"
    static let toolEvalLiveMode = "--tool-eval-live"
    static let namedModes = [IdleMeasure.mode, "--openrouter-smoke", "--provider-smoke-selftest", "--mcp-selftest", "--domain-state-selftest", "--domain-extraction-selftest", "--shared-runtime-memory-selftest", "--memory-gate-selftest", "--tool-eval-selftest", toolEvalLiveMode, "--companion-live", "--memory-gate-live", "--memory-evidence-selftest", "--companion-introduction-selftest", "--rule-records-selftest", "--preferences-selftest", "--preferences-live", selftestMode, "--dump-context"]

    static let realDataModes: Set<String> = ["--memory-gate-live", "--companion-live", "--preferences-live", "--openrouter-smoke", "--dump-context", "--pi-checkpoint", credentialMode]

    nonisolated(unsafe) private(set) static var current: Mode = .app

    static func settle(_ mode: Mode) { current = mode }

    static func drawsBuiltInSiteIcon(_ mode: Mode) -> Bool { mode == .run(shotMode) }

    static var isShotRun: Bool { drawsBuiltInSiteIcon(current) }

    static func mode(_ arguments: [String], isolatedModes piModes: Set<String>) -> Mode {
        if arguments.contains(weatherLiveMode) {
            guard arguments.first == weatherLiveMode, (try? NativeWeatherLiveCheck.place(Array(arguments.dropFirst()))) != nil else { return .refused(weatherLiveMode) }
            return .run(weatherLiveMode)
        }
        switch SelectedCredentialAuthorization.dispatch(arguments) {
        case .authorize, .reject:
            return .run(credentialMode)
        case .unrelated:
            break
        }
        let first = arguments.first ?? ""
        let asksForIsolatedMode = arguments.contains { $0.hasPrefix("--pi-") }
        if asksForIsolatedMode && !piModes.contains(first) { return .refused(first) }
        if first == documentArtifactMode { return .run(documentArtifactMode) }
        if piModes.contains(first) { return .run(first) }
        if let index = arguments.firstIndex(of: shotMode), index + 1 < arguments.count { return .run(shotMode) }
        if let named = namedModes.first(where: { arguments.contains($0) }) { return .run(named) }
        if let flag = arguments.first(where: { $0.hasPrefix("--") }) { return .refused(flag) }
        return .app
    }

    static func usesRealData(_ mode: Mode, environment: [String: String]) -> Bool {
        guard case .run(let flag) = mode else { return false }
        return realDataModes.contains(flag)
    }

    static func isHeadless(_ mode: Mode, environment: [String: String]) -> Bool {
        guard case .run = mode else { return false }
        return !usesRealData(mode, environment: environment)
    }

    static func refusal(_ flag: String) -> String {
        "Tandem doesn't recognize the option \(flag). Nothing was started."
    }
}
