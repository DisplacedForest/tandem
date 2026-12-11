import CryptoKit
import Foundation

@MainActor
enum LegacyScreensSelftest {
    static func run() throws {
        try checkLaunchMakesNoServerCheck()
        try checkLegacyConfigLoadsUntouched()
        try checkOnboardingSteps()
        try checkSavedPulseMessageStaysReadable()
        try checkSavedGroundingStillLoads()
        print("  legacy screens OK (no server check at launch, legacy config untouched, onboarding steps, saved Pulse messages, saved grounding)")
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
        for file in files where file.lastPathComponent != own {
            let text = try String(contentsOf: file, encoding: .utf8)
            try require(!text.contains("reconcileOnLaunch") && !text.contains("EngineManager"),
                        "\(file.lastPathComponent) has no way to check or install the old server")
        }
        try require(LaunchPlan.mode([], isolatedModes: []) == .app, "A plain start opens the app")
        try require(!SettingsTab.allCases.map(\.rawValue).contains { ["services", "plugins", "knowledge"].contains($0) },
                    "Settings offers no server installer, no old Plugins tab and no Knowledge tab")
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
        let standIns: [URL: String] = [
            scratch.appendingPathComponent("server/0.4.0/vera-api/vera-api"): "old server program",
            scratch.appendingPathComponent("server/activation.json"): "{\"candidate\":\"0.4.0\"}",
            scratch.appendingPathComponent("server/server.log"): "old server log",
            scratch.appendingPathComponent("data/pulse.db"): "pulse history",
            scratch.appendingPathComponent("data/veins.d/garden.yaml"): "name: garden",
            scratch.appendingPathComponent("login-items/com.example.legacy.plist"): "login item",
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
        let base = VeraAPIClient.effectiveBase(mode: config["engine_mode"], remote: config["vera_api_base"], port: Int(config["engine_port"]) ?? 8089)
        try require(base?.absoluteString == "http://127.0.0.1:8090", "The saved server keys still resolve the same address")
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

    static func checkSavedPulseMessageStaysReadable() throws {
        let require = NativeTaskFixture.require
        guard let runRoot = AppLocations.headlessRoot else { throw NativeTaskFixture.Failure.assertion("This check runs inside a headless run") }
        let scratch = runRoot.appendingPathComponent("legacy-pulse-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let repository = try LocalChatRepository(url: scratch.appendingPathComponent("chats.sqlite"))
        let card = PulseCard(id: "saved-card", title: "River briefing", preview: "The gauge is trending up.", subtitle: "Pulse",
                             sourceList: [PulseSource(n: 1, title: "Gauge report", url: "https://a.example/one")],
                             body: "The river rose overnight. [1]")
        let saved = Message(role: .assistant, text: "River briefing", state: .complete, pulse: card, sources: card.sourceList, contentType: .pulseCard)
        try repository.saveConversation(Conversation(id: "pulse-chat", title: "River briefing", messages: [], updatedAt: Date()))
        try repository.saveMessage(saved, conversationID: "pulse-chat", ordinal: 0)
        guard let loaded = try repository.messages(conversationID: "pulse-chat").first else {
            throw NativeTaskFixture.Failure.assertion("The saved Pulse message did not load")
        }
        try require(loaded.contentType == .pulseCard && loaded.pulse?.title == card.title && loaded.pulse?.body == card.body
                    && loaded.sources.map(\.url) == ["https://a.example/one"], "A Pulse card saved in a chat still opens as its card")
    }

    static func checkSavedGroundingStillLoads() throws {
        let require = NativeTaskFixture.require
        let selection = ["papers", "garden notes"]
        let encoded = KnowledgeGrounding.encodeSelection(selection)
        try require(encoded != nil && KnowledgeGrounding.decodeSelection(encoded) == selection, "A grounding selection round-trips")
        try require(KnowledgeGrounding.encodeSelection([]) == nil && KnowledgeGrounding.decodeSelection(nil).isEmpty
                    && KnowledgeGrounding.decodeSelection("not json").isEmpty, "An empty or unreadable selection loads as none")
        guard let runRoot = AppLocations.headlessRoot else { throw NativeTaskFixture.Failure.assertion("This check runs inside a headless run") }
        let scratch = runRoot.appendingPathComponent("legacy-grounding-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let repository = try LocalChatRepository(url: scratch.appendingPathComponent("chats.sqlite"))
        var grounded = Conversation(id: "grounded-chat", title: "Grounded", messages: [], updatedAt: Date())
        grounded.grounding = selection
        try repository.saveConversation(grounded)
        try repository.saveConversation(Conversation(id: "plain-chat", title: "Plain", messages: [], updatedAt: Date()))
        let loaded = try repository.listConversations()
        try require(loaded.first(where: { $0.id == "grounded-chat" })?.grounding == selection,
                    "A conversation saved with a grounding selection loads with it intact")
        try require(loaded.first(where: { $0.id == "plain-chat" })?.grounding == [], "A conversation without one loads with none")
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
