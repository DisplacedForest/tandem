import CryptoKit
import Foundation

@MainActor
enum LegacyScreensSelftest {
    static func run() throws {
        try checkLaunchMakesNoServerCheck()
        try checkLegacyConfigLoadsUntouched()
        try checkOnboardingSteps()
        print("  legacy screens OK (no server check at launch, legacy config untouched, onboarding steps)")
    }

    static func checkLaunchMakesNoServerCheck() throws {
        let require = NativeTaskFixture.require
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let own = URL(fileURLWithPath: #filePath).lastPathComponent
        let files = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        let launchFiles = ["VeraApp.swift", "main.swift", "ContentView.swift", "Store.swift", "LaunchPlan.swift", "NativeApplicationEntry.swift"]
        for name in launchFiles {
            let text = try String(contentsOf: sources.appendingPathComponent(name), encoding: .utf8)
            try require(!text.contains("EngineManager") && !text.contains("reconcileOnLaunch") && !text.contains("installAndStart"),
                        "\(name) neither builds nor checks nor installs the old server at launch")
        }
        for file in files where file.lastPathComponent != own && file.lastPathComponent != "EngineManager.swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            try require(!text.contains("reconcileOnLaunch"), "\(file.lastPathComponent) never runs the launch-time server check")
        }
        try require(LaunchPlan.mode([], isolatedModes: []) == .app, "A plain start opens the app")
        for connected in [false, true] {
            let tabs = SettingsTab.visible(serverConnected: connected)
            try require(!tabs.contains(.services) && !tabs.contains(.plugins), "Settings offers no server installer and no old Plugins tab")
        }
    }

    static func checkLegacyConfigLoadsUntouched() throws {
        let require = NativeTaskFixture.require
        guard let runRoot = AppLocations.headlessRoot else { throw NativeTaskFixture.Failure.assertion("This check runs inside a headless run") }
        let scratch = runRoot.appendingPathComponent("legacy-config-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try require(!AppLocations.isInsideRealDataFolder(scratch), "The check runs in its own scratch folder")

        let address = "http://legacy-server.example:8089"
        let configURL = scratch.appendingPathComponent("config.json")
        let text = """
        {
          "engine_mode" : "local",
          "engine_port" : "8090",
          "native_chat" : {
            "onboardingState" : "inProgress",
            "onboardingStep" : 2
          },
          "native_mcp_servers" : [],
          "vera_api_base" : "\(address)"
        }

        """
        try Data(text.utf8).write(to: configURL)
        let layout = EngineLayout(root: scratch, home: scratch.appendingPathComponent("home", isDirectory: true))
        let standIns: [URL: String] = [
            layout.binary("0.4.0"): "old server program",
            layout.engineRoot.appendingPathComponent("activation.json"): "{\"candidate\":\"0.4.0\"}",
            layout.logFile: "old server log",
            layout.dataDir.appendingPathComponent("pulse.db"): "pulse history",
            layout.dataDir.appendingPathComponent("veins.d/garden.yaml"): "name: garden",
            layout.launchAgent: "login item",
        ]
        for (url, body) in standIns {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(body.utf8).write(to: url)
        }
        let before = try fingerprint(scratch)
        let configBefore = try Data(contentsOf: configURL)

        var writes = 0
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(),
                                 readConfiguration: { ConfigFile.read(at: configURL) },
                                 cleansRetiredKeys: true,
                                 writeConfiguration: { raw in writes += 1; try ConfigFile.write(raw, at: configURL) })
        try require(config["vera_api_base"] == address && config["engine_mode"] == "local" && config["engine_port"] == "8090",
                    "The old keys still load")
        try require(config.nativeSettings.onboardingStep == 2, "The saved onboarding step loads")
        try require(LaunchPlan.mode([], isolatedModes: []) == .app, "The launch plan is a plain start")
        let connected = config.veraAPIBase != nil
        try require(!SettingsTab.visible(serverConnected: connected).contains(.services), "A saved server address does not bring back the installer")
        try require(OnboardingSheet.startingStep(saved: config.nativeSettings.onboardingStep) == 2, "The saved step still opens Memory")

        try require(writes == 0, "Loading a config with the old keys writes nothing")
        try require(try Data(contentsOf: configURL) == configBefore, "The config file is byte for byte unchanged")
        try require(try fingerprint(scratch) == before, "No stand-in file was removed or changed")
    }

    static func checkOnboardingSteps() throws {
        let require = NativeTaskFixture.require
        try require(OnboardingSheet.steps == ["Endpoint", "Model", "Memory"], "Onboarding has Endpoint, Model and Memory")
        let mapped = [-1, 0, 1, 2, 3, 9].map { OnboardingSheet.startingStep(saved: $0) }
        try require(mapped == [0, 0, 1, 2, 2, 2], "Every saved step opens a valid step, and the old Pulse step opens Memory: \(mapped)")
    }

    static func fingerprint(_ root: URL) throws -> [String: String] {
        var seen: [String: String] = [:]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { return seen }
        for case let url as URL in walker {
            guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
                seen[url.path] = "folder"
                continue
            }
            let digest = SHA256.hash(data: try Data(contentsOf: url))
            seen[url.path] = digest.map { String(format: "%02x", $0) }.joined()
        }
        return seen
    }
}
