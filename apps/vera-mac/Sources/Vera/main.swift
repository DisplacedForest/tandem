import Foundation
import AppKit

let arguments = CommandLine.arguments
let piModes: Set<String> = ["--pi-document-contract", "--pi-task-stream-contract", "--pi-native-selftest", "--pi-native-reopen-contract", "--pi-native-contract", "--pi-native-recovery-contract", "--pi-checkpoint-selftest", "--pi-checkpoint", "--pi-provider-wiring-selftest", "--pi-candidate-mock", "--pi-candidate-contract", "--pi-candidate-selftest", "--pi-candidate-recovery-contract", "--pi-broker-mock", "--pi-broker-selftest"]
let launchMode = LaunchPlan.mode(Array(arguments.dropFirst()), isolatedModes: piModes)
LaunchPlan.settle(launchMode)
if LaunchPlan.isHeadless(launchMode, environment: ProcessInfo.processInfo.environment) {
    AppLocations.isolateForHeadlessRun()
}
OutboundGuard.install(OutboundGuard.policy(for: launchMode, environment: ProcessInfo.processInfo.environment))
AppLocations.settle()
AppLocations.refuseRealArguments(Array(arguments.dropFirst()))
AppLocations.checkSettingDataRoot()
switch SelectedCredentialAuthorization.dispatch(Array(arguments.dropFirst())) {
case .authorize(let values):
    SelectedCredentialAuthorization.main(values, configuration: { ConfigFile.read() })
case .reject:
    SelectedCredentialAuthorization.rejectInvocation()
case .unrelated:
    break
}
if arguments.dropFirst().contains(where: { $0.hasPrefix("--pi-") }) && !piModes.contains(arguments.dropFirst().first ?? "") {
    FileHandle.standardError.write(Data("Unsupported isolated mode\n".utf8))
    exit(2)
}
if case .refused(let flag) = launchMode {
    FileHandle.standardError.write(Data((LaunchPlan.refusal(flag) + "\n").utf8))
    exit(2)
}
if launchMode == .run(LaunchPlan.weatherLiveMode) {
    NativeWeatherLiveCheck.main(Array(arguments.dropFirst(2)))
} else if arguments.dropFirst().first == "--document-artifact-selftest" {
    if arguments.contains("--shot") {
        do {
            try NativeApplicationEntry.prepare { await NativeDocumentArtifactSelftest.run(Array(arguments.dropFirst(2))) }
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("Document artifact fixture could not render.\n".utf8))
            exit(1)
        }
    }
    NativeApplicationEntry.runAsync { await NativeDocumentArtifactSelftest.run(Array(arguments.dropFirst(2))) }
} else if arguments.dropFirst().first == "--pi-document-contract" {
    NativeApplicationEntry.runAsync { await NativeDocumentContract.run(Array(arguments.dropFirst(2))) }
} else if arguments.dropFirst().first == "--pi-native-selftest" {
    if arguments.contains("--task-card-shot") {
        do {
            try NativeApplicationEntry.prepare { await NativePiPresentationSelftest.run() }
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("The transcript fixture could not render.\n".utf8))
            exit(1)
        }
    }
    NativeApplicationEntry.runAsync { await NativePiPresentationSelftest.run() }
} else if arguments.dropFirst().first == "--pi-task-stream-contract" {
    NativeApplicationEntry.runAsync { await NativePiTaskStreamFixture.run(Array(arguments.dropFirst(2))) }
} else if ["--pi-native-reopen-contract", "--pi-native-contract", "--pi-native-recovery-contract"].contains(arguments.dropFirst().first ?? "") {
    NativeApplicationEntry.runAsync { await NativePiNativeContract.run(Array(arguments.dropFirst(2)), recovery: arguments[1] == "--pi-native-recovery-contract", reopen: arguments[1] == "--pi-native-reopen-contract") }
} else if arguments.dropFirst().first == "--pi-checkpoint-selftest" {
    NativeApplicationEntry.runAsync { await NativePiCheckpointSelftest.run(Array(arguments.dropFirst(2))) }
} else if arguments.dropFirst().first == "--pi-checkpoint" {
    NativeApplicationEntry.runAsync { await NativePiCheckpoint.main(Array(arguments.dropFirst(2))) }
} else if arguments.dropFirst().first == "--pi-candidate-mock" {
    do {
        try NativeApplicationEntry.prepare(onTimeout: NativePiNativeContext.cancelBootstrap) { try await NativePiNativeContext.prepareFixture(Array(arguments.dropFirst(2))) }
        VeraApp.main()
    } catch {
        FileHandle.standardError.write(Data("The isolated assistant could not start. Saved work was preserved.\n".utf8))
        exit(1)
    }
} else if arguments.dropFirst().first == "--pi-provider-wiring-selftest" {
    NativeApplicationEntry.runAsync { await NativePiProviderSelftest.run(Array(arguments.dropFirst(2))) }
} else if arguments.dropFirst().first == "--pi-candidate-selftest" {
    NativeApplicationEntry.runAsync { await NativePiCandidateSelftest.run(Array(arguments.dropFirst(2))) }
} else if ["--pi-candidate-contract", "--pi-candidate-recovery-contract"].contains(arguments.dropFirst().first ?? "") {
    NativeApplicationEntry.runAsync { await NativePiCandidate.main(Array(arguments.dropFirst(2)), contract: arguments[1] == "--pi-candidate-contract", recovery: arguments[1] == "--pi-candidate-recovery-contract") }
} else if arguments.dropFirst().first == "--pi-broker-selftest" {
    NativeApplicationEntry.runAsync { await NativePiModelBrokerFixture.run() }
} else if arguments.dropFirst().first == "--pi-broker-mock" {
    NativeApplicationEntry.runAsync { await NativePiRuntimeSession.main(Array(arguments.dropFirst(2))) }
} else if let idx = arguments.firstIndex(of: "--shot"), idx + 1 < arguments.count {
    let path = arguments[idx + 1]
    let view = arguments.firstIndex(of: "--view").map { arguments[$0 + 1] } ?? "chat"
    let appearance = arguments.firstIndex(of: "--appearance").map { arguments[$0 + 1] } ?? "dark"
    Shot.render(view: view, to: path, appearance: appearance)
} else if arguments.contains("--openrouter-smoke") {
    NativeApplicationEntry.runAsync { await NativeProviderSmoke.run(arguments: arguments) }
} else if arguments.contains("--provider-smoke-selftest") {
    NativeProviderSmoke.selfTest()
} else if arguments.contains("--mcp-selftest") {
    NativeApplicationEntry.runAsync {
        do {
            try await NativeMCPAuthoritySelftest.run()
            try await NativeMCPTransportSelftest.run()
            try await NativeMCPOAuthSelftest.run()
            try await NativeMCPOAuthUISelftest.run()
            try await NativeMCPReadTestSelftest.run()
            try await NativeMCPIntegrationFixture.run(Array(arguments.dropFirst(2)))
            print("NATIVE MCP SELFTEST OK")
        } catch { print("NATIVE MCP SELFTEST FAILED: \(error)"); exit(1) }
    }
} else if arguments.contains("--domain-state-selftest") {
    NativeApplicationEntry.runAsync {
        do { try NativeDomainStateSelftest.run(); try await NativeDomainRepositorySelftest.run() }
        catch { print("domain-state: FAIL \(error.localizedDescription)"); exit(1) }
    }
} else if arguments.contains("--domain-extraction-selftest") {
    NativeApplicationEntry.runAsync {
        do { try await NativeDomainExtractionSelftest.run() }
        catch { print("domain-extraction: FAIL \(error.localizedDescription)"); exit(1) }
    }
} else if arguments.contains("--shared-runtime-memory-selftest") {
    NativeApplicationEntry.runAsync {
        do { try await NativeRuntimeMemorySelftest.run() }
        catch { print("shared-runtime-memory: FAIL \(error.localizedDescription)"); exit(1) }
    }
} else if arguments.contains("--memory-gate-selftest") {
    NativeApplicationEntry.runAsync {
        do { try await NativeMemoryGate.selftest() }
        catch { print("memory-gate: FAIL \(error.localizedDescription)"); exit(1) }
    }
} else if arguments.contains("--tool-eval-selftest") {
    NativeApplicationEntry.runAsync { exit(await NativeToolEval.selftest()) }
} else if arguments.contains("--tool-eval-live") {
    NativeApplicationEntry.runAsync { exit(await NativeToolEval.live(arguments: Array(arguments.dropFirst()))) }
} else if arguments.contains(IdleMeasure.mode) {
    IdleMeasure.main(arguments)
} else if arguments.contains("--companion-live") {
    NativeApplicationEntry.runAsync { exit(await NativeCompanionLive.run(arguments: arguments)) }
} else if arguments.contains("--memory-gate-live") {
    NativeApplicationEntry.runAsync { exit(await NativeMemoryGate.live()) }
} else if arguments.contains("--memory-evidence-selftest") {
    NativeApplicationEntry.runAsync {
        do { try await NativeMemoryEvidenceSelftest.run() }
        catch { print("native-memory-evidence: FAIL \(error.localizedDescription)"); exit(1) }
    }
} else if arguments.contains("--companion-introduction-selftest") {
    NativeApplicationEntry.runAsync {
        do { try await SelfTest.runCompanionIntroduction(); print("companion-introduction: PASS"); exit(0) }
        catch { print("companion-introduction: FAIL \(error)"); exit(1) }
    }
} else if arguments.contains("--rule-records-selftest") {
    NativeApplicationEntry.runAsync {
        do { try await NativeRuleRecordsSelftest.run() }
        catch { print("native-rule-records: FAIL \(error)"); exit(1) }
    }
} else if arguments.contains("--preferences-selftest") {
    NativeApplicationEntry.runAsync {
        do { try await NativePreferencesSelftest.run() }
        catch { print("native-preferences: FAIL \(error)"); exit(1) }
    }
} else if arguments.contains("--preferences-live") {
    NativeApplicationEntry.runAsync { exit(await NativePreferenceEval.run(arguments: arguments)) }
} else if arguments.contains("--selftest") {
    NativeApplicationEntry.runAsync { await SelfTest.run() }
} else if arguments.contains("--dump-context") {
    SelfTest.dumpContext()
} else if launchMode == .app {
    VeraApp.main()
} else {
    FileHandle.standardError.write(Data((LaunchPlan.refusal(arguments.dropFirst().first ?? "") + "\n").utf8))
    exit(2)
}
