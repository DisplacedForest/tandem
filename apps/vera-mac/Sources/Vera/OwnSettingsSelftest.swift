import Foundation
import Security
import Network
import WebKit

final class OwnSettingsLoopbackServer: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [String] = []
    private let listener: NWListener
    private(set) var port: UInt16 = 0

    var paths: [String] { lock.withLock { seen } }

    init() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
        let started = listener
        let gate = NativePiReadyGate()
        port = try await withCheckedThrowingContinuation { continuation in
            started.stateUpdateHandler = { state in
                switch state {
                case .ready: gate.finish { continuation.resume(returning: started.port?.rawValue ?? 0) }
                case .failed(let error): gate.finish { continuation.resume(throwing: error) }
                default: break
                }
            }
            started.start(queue: DispatchQueue(label: "own-settings-loopback"))
        }
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: DispatchQueue(label: "own-settings-loopback-connection"))
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            let line = data.flatMap { String(data: $0, encoding: .utf8) }?.components(separatedBy: "\r\n").first ?? ""
            let parts = line.split(separator: " ")
            if parts.count > 1 { self?.record(String(parts[1])) }
            let path = parts.count > 1 ? String(parts[1]) : ""
            if let target = self?.redirects[path] {
                let moved = "HTTP/1.1 302 Found\r\nLocation: \(target)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(moved.utf8), completion: .contentProcessed { _ in connection.cancel() })
                return
            }
            let gif = Data([0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0x01, 0x00, 0x01, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0xff, 0xff, 0xff,
                            0x21, 0xf9, 0x04, 0x01, 0x00, 0x00, 0x00, 0x00, 0x2c, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x02, 0x02, 0x44, 0x01, 0x00, 0x3b])
            let head = "HTTP/1.1 200 OK\r\nContent-Type: image/gif\r\nContent-Length: \(gif.count)\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(head.utf8) + gif, completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    private func record(_ path: String) { lock.withLock { seen.append(path) } }

    var redirects: [String: String] {
        get { lock.withLock { routes } }
        set { lock.withLock { routes = newValue } }
    }
    private var routes: [String: String] = [:]

    func stop() { listener.cancel() }
}

final class OwnSettingsWire: URLProtocol, @unchecked Sendable {
    static let host = "fixture.example"

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("fixture".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class OwnSettingsRedirectWitness: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [String] = []
    var asked: [String] { lock.withLock { seen } }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        lock.withLock { seen.append(request.url?.path ?? "") }
        completionHandler(request)
    }
}

@MainActor
enum OwnSettingsSelftest {
    static let probeSetting = "VERA_TRAP_PROBE"
    static let probes = ["settings", "keychain", "keychain-read", "preferences", "database", "database-wal"]

    static func run() async throws {
        guard let runRoot = AppLocations.headlessRoot else { throw NativeTaskFixture.Failure.assertion("This check runs inside a headless run") }
        let scratch = runRoot.appendingPathComponent("own-settings-check-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try checkGuardPredicate()
        try checkPlainStoreHasNoConnection()
        try await checkRequestsStopBeforeConnecting()
        try checkSettingsFile(runRoot, scratch: scratch.appendingPathComponent("settings", isDirectory: true))
        try checkDatabase(runRoot, scratch: scratch.appendingPathComponent("database", isDirectory: true))
        try checkRealFiles(scratch.appendingPathComponent("real-files", isDirectory: true))
        try checkToolsProbe(scratch.appendingPathComponent("tools-probe", isDirectory: true))
        try checkOutputs(scratch.appendingPathComponent("outputs", isDirectory: true))
        try await checkWebViews()
        try await checkRedirects()
        try checkKeysStayInMemory()
        try checkPreferences()
        try checkRetiredKeys()
        try checkTraps()
    }

    static func checkGuardPredicate() throws {
        let require = NativeTaskFixture.require
        let selftest = LaunchPlan.Mode.run("--selftest")
        try require(OutboundGuard.policy(for: .app, environment: [:]) == .open, "A plain start reaches any address, as before")
        for live in LaunchPlan.realDataModes {
            try require(OutboundGuard.policy(for: .run(live), environment: [:]) == .open, "A live mode reaches any address, as before: \(live)")
        }
        try require(OutboundGuard.policy(for: .run("--shot"), environment: [:]) == .loopbackOnly([]), "A shot only reaches this Mac")
        try require(OutboundGuard.policy(for: selftest, environment: [:]) == .loopbackOnly([]), "A selftest only reaches this Mac")
        let local = OutboundGuard.Policy.loopbackOnly([])
        func permits(_ text: String, _ policy: OutboundGuard.Policy = local) -> Bool { OutboundGuard.permits(URL(string: text), policy: policy) }
        for loopback in ["http://127.0.0.1:8080/v1", "http://127.4.5.6/", "http://[::1]:9000/", "http://localhost/", "http://LOCALHOST./",
                         "ws://127.0.0.1:8188/ws", "http://[::ffff:127.0.0.1]/", "file:///tmp/x.json", "data:text/plain,ok"] {
            try require(permits(loopback), "A loopback address stays reachable in a test run: \(loopback)")
        }
        for lan in ["http://[fd12:3456::8]:6590/", "http://100.64.0.9/", "http://[fe80::1]/", "http://printer.local:8089/", "http://169.254.1.1/", "http://nas.internal/"] {
            try require(!permits(lan), "A private network address is refused in a test run: \(lan)")
        }
        for outside in ["https://openrouter.ai/api/v1", "https://8.8.8.8/", "https://127.evil.example/", "http://localhost.example/",
                        "http://127.0.0.1.example/", "https://[2001:db8::1]/", "wss://image.example/ws", "mailto:someone", "x-unknown:thing"] {
            try require(!permits(outside), "A public or unknown address is refused in a test run: \(outside)")
        }
        let optIn = OutboundGuard.policy(for: selftest, environment: ["VERA_MEMORY_LIVE_BASE": "http://Memory.Example:8080/v1",
                                                                     "VERA_IMAGE_LIVE_BASE": "http://198.51.100.20:8083"])
        try require(optIn == .loopbackOnly(["memory.example", "198.51.100.20"]), "An explicit live address allows exactly its host")
        try require(permits("http://memory.example:9999/v1/embeddings", optIn) && permits("http://198.51.100.20:8083/prompt", optIn),
                    "The named host is reachable for that run")
        try require(!permits("http://sub.memory.example/v1", optIn) && !permits("http://memory.example.net/", optIn)
                    && !permits("http://198.51.100.21:8083/", optIn) && !permits("https://openrouter.ai/api/v1", optIn),
                    "Nothing wider than the named host is reachable")
        try require(OutboundGuard.policy(for: .run("--shot"), environment: ["VERA_MEMORY_LIVE_BASE": "not a url"]) == .loopbackOnly([]),
                    "An unusable live address allows nothing")
        try require(permits("https://openrouter.ai/api/v1", .open) && permits("http://[fd12:3456::8]/", .open), "An open run reaches every address")
        try require(OutboundGuard.policy != .open, "This test run only reaches this Mac")
        try require(!LaunchPlan.isShotRun, "Only a shot uses the built-in site icon, never a selftest")
        try require(LaunchPlan.drawsBuiltInSiteIcon(.run(LaunchPlan.shotMode)), "A shot draws the built-in site icon")
        try require(!LaunchPlan.drawsBuiltInSiteIcon(.app), "A plain start loads real site icons")
        try require(!LaunchPlan.drawsBuiltInSiteIcon(.run(LaunchPlan.selftestMode)) && !LaunchPlan.drawsBuiltInSiteIcon(.run(LaunchPlan.documentArtifactMode))
                    && LaunchPlan.realDataModes.allSatisfy { !LaunchPlan.drawsBuiltInSiteIcon(.run($0)) },
                    "Selftests and live modes keep the real site icon loader")
    }

    static func checkPlainStoreHasNoConnection() throws {
        let require = NativeTaskFixture.require
        let store = ChatStore()
        try require(store.currentNativeConfig == nil && !store.hasChatTransport, "The plain store in a test run has no live model connection")
        try require(store.companionDefaults is MemoryPreferences, "The plain store in a test run keeps its preferences in memory")
    }

    static func refusal(_ operation: () async throws -> Void) async -> (refused: Bool, seconds: Double) {
        let started = Date()
        do {
            try await operation()
            return (false, Date().timeIntervalSince(started))
        } catch let error as NSError where error.domain == OutboundGuard.errorDomain {
            return (true, Date().timeIntervalSince(started))
        } catch is OutboundGuard.Refusal {
            return (true, Date().timeIntervalSince(started))
        } catch {
            return (false, Date().timeIntervalSince(started))
        }
    }

    static func checkRequestsStopBeforeConnecting() async throws {
        let require = NativeTaskFixture.require
        let unroutable = URL(string: "http://198.51.100.7:9/probe")!
        var request = URLRequest(url: unroutable)
        request.timeoutInterval = 20
        let before = OutboundGuard.refusals
        let shared = await refusal { _ = try await URLSession.shared.data(for: request) }
        try require(shared.refused && shared.seconds < 5, "A shared-session request to an outside address fails at once, before any connection")
        try require(OutboundGuard.refusals > before, "The guard handled that request itself")
        let session = OutboundGuard.session()
        defer { session.invalidateAndCancel() }
        let made = await refusal { _ = try await session.data(for: request) }
        try require(made.refused && made.seconds < 5, "A request from a made session to an outside address fails at once")
        let download = await refusal { _ = try await URLSession.shared.download(from: unroutable) }
        try require(download.refused, "A download from an outside address fails at once")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OwnSettingsWire.self]
        let fixtureSession = OutboundGuard.session(configuration: configuration)
        defer { fixtureSession.invalidateAndCancel() }
        let (data, _) = try await fixtureSession.data(from: URL(string: "https://\(OwnSettingsWire.host)/answer")!)
        try require(data == Data("fixture".utf8), "A fixture transport still answers its own requests")
        let beside = await refusal { _ = try await fixtureSession.data(from: URL(string: "https://openrouter.ai/api/v1/models")!) }
        try require(beside.refused, "A request the fixture doesn't answer is refused, not sent")
        let client = NativeChatClient(config: NativeChatConfig(baseURL: URL(string: "https://openrouter.ai/api/v1")!, apiKey: "synthetic-never-sent",
                                                               model: "fixture", chatTemplateKwargs: nil))
        let models = await refusal { _ = try await client.discoverModels() }
        try require(models.refused, "A model client in a test run can't reach a hosted model")
        let page = await refusal { _ = try await NativePageTransport.pinnedAddress("example.com") }
        try require(page.refused, "A page read in a test run stops before looking the name up")
        let socket = await refusal { try OutboundGuard.check(URL(string: "ws://[fd12:3456::9]:8188/ws")) }
        try require(socket.refused, "A socket to another machine is refused in a test run")
        try require((try? OutboundGuard.check(URL(string: "ws://127.0.0.1:8188/ws"))) != nil, "A socket on this Mac is allowed")
    }

    static func checkSettingsFile(_ runRoot: URL, scratch: URL) throws {
        let require = NativeTaskFixture.require
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let current = AppLocations.current
        if case .setting(let folder) = current.situation {
            try require(AppLocations.isInside(current.configFile, folder), "With the setting the settings file stays in that folder")
        } else {
            try require(AppLocations.isInside(current.configFile, runRoot), "A test run reads its settings from its own scratch folder")
        }
        try require(ConfigFile.defaultURL == current.configFile, "The settings file goes through the one resolver")
        try require(AppLocations.isInside(NativeCapabilityTools.defaultDirectory, current.configFile.deletingLastPathComponent()),
                    "The tools folder follows the settings file")
        try require(current.configFile != AppLocations.realSettingsFile, "A test run never resolves the real settings file")
        let home = scratch.appendingPathComponent("home", isDirectory: true)
        let setting = scratch.appendingPathComponent("elsewhere", isDirectory: true)
        let support = scratch.appendingPathComponent("support", isDirectory: true)
        let run = scratch.appendingPathComponent("run", isDirectory: true)
        let headless = AppLocations.resolve(environment: [:], home: home, applicationSupport: support, headlessRoot: run)
        try require(headless.configFile == run.appendingPathComponent("config.json"), "Headless with no setting: the settings file is in the scratch root")
        let namesStandard = AppLocations.resolve(environment: [AppLocations.settingName: home.appendingPathComponent(".vera").path],
                                                 home: home, applicationSupport: support, headlessRoot: run)
        try require(namesStandard.configFile == run.appendingPathComponent("config.json"),
                    "A test run whose setting names the standard folder still reads its own settings")
        let separate = AppLocations.resolve(environment: [AppLocations.settingName: setting.path], home: home, applicationSupport: support, headlessRoot: run)
        try require(separate.configFile.path == setting.appendingPathComponent("config.json").path, "A separate setting keeps its own settings file")
        let plain = AppLocations.resolve(environment: [:], home: home, applicationSupport: support, headlessRoot: nil)
        try require(plain.configFile == AppLocations.realSettingsFile(home: home), "A plain start reads the settings file where it always did")

        let standIn = AppLocations.realSettingsFile(home: home)
        try FileManager.default.createDirectory(at: standIn.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: standIn)
        let link = scratch.appendingPathComponent("linked.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: standIn)
        let hard = scratch.appendingPathComponent("hard.json")
        try FileManager.default.linkItem(at: standIn, to: hard)
        let dotted = home.appendingPathComponent(".vera/../.vera/config.json")
        let upper = home.appendingPathComponent(".VERA/CONFIG.JSON")
        try require(AppLocations.isRealSettingsFile(standIn, realFile: standIn), "The trap knows the settings file itself")
        try require(AppLocations.isRealSettingsFile(link, realFile: standIn), "The trap follows a link to the settings file")
        try require(AppLocations.isRealSettingsFile(hard, realFile: standIn), "The trap knows the same file under another name")
        try require(AppLocations.isRealSettingsFile(dotted, realFile: standIn), "The trap reads through dot segments")
        try require(AppLocations.isRealSettingsFile(upper, realFile: standIn, foldCase: true), "On a case-insensitive volume a differently cased name is the same file")
        try require(AppLocations.isRealSettingsFile(upper, realFile: standIn) == AppLocations.isCaseInsensitiveVolume(standIn),
                    "A differently cased name matches only on a case-insensitive volume")
        try require(!AppLocations.isRealSettingsFile(run.appendingPathComponent("config.json"), realFile: standIn), "A scratch settings file is not the real one")
        if let real = AppLocations.realSettingsFile {
            try require(AppLocations.isRealSettingsFile(real), "The trap knows the real settings file")
            try require(!AppLocations.isRealSettingsFile(current.configFile), "This run's settings file is not the real one")
        }
    }

    static func checkDatabase(_ runRoot: URL, scratch: URL) throws {
        let require = NativeTaskFixture.require
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let current = AppLocations.current
        if case .setting(let folder) = current.situation {
            try require(AppLocations.isInside(current.database, folder), "With the setting the database stays in that folder")
        } else {
            try require(AppLocations.isInside(current.database, runRoot), "A test run's default database is in its own scratch folder")
        }
        try require(LocalChatRepository.defaultURL == current.database, "The database goes through the one resolver")
        if let real = AppLocations.realDatabase {
            try require(!AppLocations.isRealDatabaseFile(current.database), "This run's default database is not the real one")
            try require(AppLocations.isRealDatabaseFile(real) && AppLocations.isRealDatabaseFile(URL(fileURLWithPath: real.path + "-wal"))
                        && AppLocations.isRealDatabaseFile(URL(fileURLWithPath: real.path + "-shm")), "The trap knows the real database and its siblings")
        }
        let home = scratch.appendingPathComponent("home", isDirectory: true)
        let support = scratch.appendingPathComponent("support", isDirectory: true)
        let run = scratch.appendingPathComponent("run", isDirectory: true)
        let setting = scratch.appendingPathComponent("elsewhere", isDirectory: true)
        let headless = AppLocations.resolve(environment: [:], home: home, applicationSupport: support, headlessRoot: run)
        try require(headless.database == run.appendingPathComponent(AppLocations.databaseName) && headless.configDirectory == run,
                    "Headless with no setting: the database and everything kept beside the settings file are in the scratch root")
        let engine = EngineLayout(root: headless.configFile.deletingLastPathComponent(), home: home)
        try require(AppLocations.isInside(engine.engineRoot, run) && AppLocations.isInside(engine.dataDir, run) && AppLocations.isInside(engine.logFile, run)
                    && AppLocations.isInside(engine.launchAgent, run) && engine.label != EngineManager.label,
                    "A test run's local server folders, log and launch file are in its scratch root under their own label")
        let namesStandard = AppLocations.resolve(environment: [AppLocations.settingName: home.appendingPathComponent(".vera").path],
                                                 home: home, applicationSupport: support, headlessRoot: run)
        try require(namesStandard.database == run.appendingPathComponent(AppLocations.databaseName),
                    "A test run whose setting names the standard folder still gets its own database")
        let separate = AppLocations.resolve(environment: [AppLocations.settingName: setting.path], home: home, applicationSupport: support, headlessRoot: run)
        try require(separate.database.path == setting.appendingPathComponent(AppLocations.databaseName).path, "A separate setting keeps its own database")
        let plain = AppLocations.resolve(environment: [:], home: home, applicationSupport: support, headlessRoot: nil)
        try require(plain.database == AppLocations.realDatabase(home: home), "A plain start opens the database where it always did")

        let standIn = AppLocations.realDatabase(home: home)
        try FileManager.default.createDirectory(at: standIn.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("stand-in".utf8).write(to: standIn)
        let link = scratch.appendingPathComponent("linked.sqlite")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: standIn)
        let hard = scratch.appendingPathComponent("hard.sqlite")
        try FileManager.default.linkItem(at: standIn, to: hard)
        let linkedFolder = scratch.appendingPathComponent("linked-folder", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: linkedFolder, withDestinationURL: standIn.deletingLastPathComponent())
        try require(AppLocations.isRealDatabaseFile(standIn, realFile: standIn), "The trap knows the database itself")
        try require(AppLocations.isRealDatabaseFile(link, realFile: standIn), "The trap follows a link to the database")
        try require(AppLocations.isRealDatabaseFile(hard, realFile: standIn), "The trap knows the same database under another name")
        try require(AppLocations.isRealDatabaseFile(home.appendingPathComponent(".vera/../.vera/vera.sqlite"), realFile: standIn), "The trap reads through dot segments")
        for suffix in ["-wal", "-shm", "-journal"] {
            try require(AppLocations.isRealDatabaseFile(URL(fileURLWithPath: standIn.path + suffix), realFile: standIn),
                        "The trap knows the database's \(suffix) sibling by folder and name")
            try require(AppLocations.isRealDatabaseFile(linkedFolder.appendingPathComponent(AppLocations.databaseName + suffix), realFile: standIn),
                        "The trap knows the \(suffix) sibling through a linked folder")
        }
        try require(AppLocations.isRealDatabaseFile(home.appendingPathComponent(".VERA/VERA.SQLITE-WAL"), realFile: standIn, foldCase: true)
                    && !AppLocations.isRealDatabaseFile(home.appendingPathComponent(".vera/VERA.SQLITE-WAL"), realFile: standIn, foldCase: false),
                    "Letter case follows the volume's rules")
        try require(!AppLocations.isRealDatabaseFile(run.appendingPathComponent(AppLocations.databaseName), realFile: standIn)
                    && !AppLocations.isRealDatabaseFile(URL(fileURLWithPath: standIn.path + "-other"), realFile: standIn)
                    && !AppLocations.isRealDatabaseFile(standIn.deletingLastPathComponent().appendingPathComponent("gate.sqlite"), realFile: standIn),
                    "A scratch database or an unrelated name is not the real database")
    }

    static func checkRealFiles(_ root: URL) throws {
        let require = NativeTaskFixture.require
        let home = root.appendingPathComponent("home", isDirectory: true)
        let config = AppLocations.realConfigFolder(home: home)
        let data = AppLocations.dataFolder(home: home)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let settings = AppLocations.realSettingsFile(home: home)
        try Data("{}".utf8).write(to: settings)
        let plain = root.appendingPathComponent("plain.json")
        try Data("{}".utf8).write(to: plain)
        let link = root.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: settings)
        let hard = root.appendingPathComponent("hard.json")
        try FileManager.default.linkItem(at: settings, to: hard)
        let other = config.appendingPathComponent("tools.d/other.json")
        let dataFile = data.appendingPathComponent("attachments/a.png")
        let folderLink = root.appendingPathComponent("linked-config", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: folderLink, withDestinationURL: config)
        try require(!AppLocations.touchesRealFiles(plain, home: home), "A plain scratch file passes")
        try require(AppLocations.touchesRealFiles(link, home: home), "A link to the real settings file stops")
        try require(AppLocations.touchesRealFiles(hard, home: home), "A hard link to the real settings file stops")
        try require(AppLocations.touchesRealFiles(other, home: home) && AppLocations.touchesRealFiles(dataFile, home: home),
                    "A file inside the real config or data folder stops")
        try require(AppLocations.touchesRealFiles(folderLink.appendingPathComponent("anything.json"), home: home),
                    "A file reached through a linked config folder stops")
        try require(AppLocations.touchesRealFiles(URL(fileURLWithPath: AppLocations.realDatabase(home: home).path + "-wal"), home: home),
                    "The real database's siblings stop")
        let bare = root.appendingPathComponent("bare-home", isDirectory: true)
        try FileManager.default.createDirectory(at: bare, withIntermediateDirectories: true)
        let unmade = AppLocations.realSettingsFile(home: bare)
        let dangling = root.appendingPathComponent("dangling.json")
        try FileManager.default.createSymbolicLink(at: dangling, withDestinationURL: unmade)
        let chained = root.appendingPathComponent("chained.json")
        try FileManager.default.createSymbolicLink(at: chained, withDestinationURL: dangling)
        let relative = root.appendingPathComponent("relative.json")
        try FileManager.default.createSymbolicLink(atPath: relative.path, withDestinationPath: "bare-home/.vera/config.json")
        let nowhere = root.appendingPathComponent("nowhere.json")
        try FileManager.default.createSymbolicLink(at: nowhere, withDestinationURL: root.appendingPathComponent("absent/file.json"))
        let loopA = root.appendingPathComponent("loop-a.json")
        let loopB = root.appendingPathComponent("loop-b.json")
        try FileManager.default.createSymbolicLink(at: loopA, withDestinationURL: loopB)
        try FileManager.default.createSymbolicLink(at: loopB, withDestinationURL: loopA)
        try require(!FileManager.default.fileExists(atPath: unmade.path)
                    && AppLocations.touchesRealFiles(dangling, home: bare) && AppLocations.touchesRealFiles(chained, home: bare)
                    && AppLocations.touchesRealFiles(relative, home: bare),
                    "A link to a real settings file that has not been made yet stops, directly, through another link and by a relative path")
        let kept = root.appendingPathComponent("kept-home", isDirectory: true)
        let work = kept.appendingPathComponent("work", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: AppLocations.realConfigFolder(home: kept), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: work.appendingPathComponent("probe.json").path, withDestinationPath: "../.vera/config.json")
        let alias = root.appendingPathComponent("alias", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: work)
        let detour = root.appendingPathComponent("detour.json")
        try FileManager.default.createSymbolicLink(atPath: detour.path, withDestinationPath: "alias/../.vera/config.json")
        try require(AppLocations.touchesRealFiles(alias.appendingPathComponent("probe.json"), home: kept)
                    && AppLocations.touchesRealFiles(detour, home: kept)
                    && !AppLocations.touchesRealFiles(alias.appendingPathComponent("other.json"), home: kept),
                    "A link that climbs out of a linked folder to a settings file not made yet stops, because the climb is taken from where the link really is")
        try require(AppLocations.canonicalPath(plain) == AppLocations.canonicalPath(link.deletingLastPathComponent().appendingPathComponent("plain.json"))
                    && AppLocations.canonicalPath(link) == AppLocations.canonicalPath(settings)
                    && AppLocations.canonicalPath(root.appendingPathComponent("absent/deeper/file.json"))
                        == AppLocations.canonicalPath(root) + "/absent/deeper/file.json"
                    && AppLocations.canonicalPath(URL(fileURLWithPath: "/")) == "/",
                    "Paths that exist, links to files that exist and missing files under a real folder resolve as they did before")
        try require(!AppLocations.touchesRealFiles(nowhere, home: bare) && !AppLocations.touchesRealFiles(loopA, home: bare)
                    && !AppLocations.touchesRealFiles(plain, home: bare),
                    "A link to nowhere in particular, a loop of links and a plain file still pass")
        try require(AppLocations.holdsRealFiles(home, home: home) && AppLocations.holdsRealFiles(config, home: home)
                    && !AppLocations.holdsRealFiles(root.appendingPathComponent("elsewhere", isDirectory: true), home: home),
                    "A folder that holds the real config or data stops, a separate one passes")
        if let real = AppLocations.realSettingsFile {
            try require(AppLocations.touchesRealFiles(real) && !AppLocations.touchesRealFiles(AppLocations.current.configFile),
                        "The real settings file stops and this run's own passes")
        }
    }

    static func spawn(_ arguments: [String], environment extra: [String: String]) throws -> (status: Int32, errors: String, printed: String) {
        guard let binary = Bundle.main.executableURL else { throw NativeTaskFixture.Failure.assertion("The selftest binary is known") }
        let process = Process()
        process.executableURL = binary
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(extra) { $1 }
        let errors = Pipe()
        let output = Pipe()
        process.standardError = errors
        process.standardOutput = output
        try process.run()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
                String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }

    static func checkOutputs(_ root: URL) throws {
        let require = NativeTaskFixture.require
        let home = root.appendingPathComponent("home", isDirectory: true)
        let config = AppLocations.realConfigFolder(home: home)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: AppLocations.dataFolder(home: home), withIntermediateDirectories: true)
        let settings = AppLocations.realSettingsFile(home: home)
        let original = Data("stand-in settings".utf8)
        try original.write(to: settings)
        let linkedParent = root.appendingPathComponent("linked-parent", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: linkedParent, withDestinationURL: config)
        let fresh = config.appendingPathComponent("new-shot.png")
        try require(AppLocations.touchesRealFiles(settings, home: home), "An output aimed at the settings file is refused")
        try require(AppLocations.touchesRealFiles(fresh, home: home), "An output that doesn't exist yet inside the config folder is refused")
        try require(AppLocations.touchesRealFiles(linkedParent.appendingPathComponent("other.png"), home: home), "An output under a linked parent is refused")
        try require(AppLocations.touchesRealFiles(AppLocations.dataFolder(home: home).appendingPathComponent("x.png"), home: home),
                    "An output inside the data folder is refused")
        try require(!AppLocations.touchesRealFiles(root.appendingPathComponent("shot.png"), home: home), "An ordinary scratch output is allowed")
        try require(AppLocations.standInHome == nil && AppLocations.checkedOutput(root.appendingPathComponent("shot.png").path) == root.appendingPathComponent("shot.png"),
                    "A checked output is the path that was asked for")

        let standIn = [AppLocations.standInHomeSetting: home.path]
        let shot = try spawn(["--shot", settings.path, "--view", "chat"], environment: standIn)
        try require(shot.status == 3 && shot.errors.contains("This test run keeps its own files") && (try? Data(contentsOf: settings)) == original,
                    "A shot aimed at the stand-in settings file stops with exit 3 and leaves it byte for byte")
        let linked = try spawn(["--shot", linkedParent.appendingPathComponent("through-link.png").path, "--view", "chat"], environment: standIn)
        try require(linked.status == 3 && !FileManager.default.fileExists(atPath: config.appendingPathComponent("through-link.png").path),
                    "A shot aimed through a linked parent stops and writes nothing")
        let repository = try spawn(["--selftest"], environment: standIn.merging([probeSetting: "repository"]) { $1 })
        try require(repository.status == 3 && !repository.printed.contains("PROBE NOT STOPPED") && (try? Data(contentsOf: settings)) == original,
                    "A history opened on the stand-in settings file stops before it is read or changed")
    }

    static func checkToolsProbe(_ root: URL) throws {
        let require = NativeTaskFixture.require
        guard let real = AppLocations.realSettingsFile, let binary = Bundle.main.executableURL else { return }
        let tools = root.appendingPathComponent("config/tools.d", isDirectory: true)
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        let probe = tools.appendingPathComponent("probe.json")
        try FileManager.default.createSymbolicLink(at: probe, withDestinationURL: real)
        let process = Process()
        process.executableURL = binary
        process.arguments = ["--selftest"]
        var environment = ProcessInfo.processInfo.environment
        environment[probeSetting] = "tools"
        environment[AppLocations.settingName] = root.appendingPathComponent("config", isDirectory: true).path
        process.environment = environment
        let errors = Pipe()
        let output = Pipe()
        process.standardError = errors
        process.standardOutput = output
        try process.run()
        process.waitUntilExit()
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let printed = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        try require(process.terminationStatus != 0 && !printed.contains("PROBE NOT STOPPED") && message.contains("This test run keeps its own files"),
                    "A tool declaration linked to the real settings file stops the run before it is read")
    }

    static func checkWebViews() async throws {
        let require = NativeTaskFixture.require
        try require(OutboundGuard.webRules(for: .open) == nil, "An open run gets today's web view with no rules")
        try require(type(of: OutboundGuard.webView(policy: .open)) == WKWebView.self, "An open run's web view is exactly today's")
        let rules = OutboundGuard.webRules(for: .loopbackOnly(["memory.example"])) ?? ""
        try require(rules.contains("\"block\"") && rules.contains("memory\\\\.example"), "The rules block everything but loopback and the named host")
        try require(OutboundGuard.webView() is GuardedWebView, "A test run's web view is the restricted one")
        let compiled = try await GuardedWebRules.compiled(OutboundGuard.webRules(for: OutboundGuard.policy) ?? "")
        try require(compiled != nil, "The restriction compiles, so a web view can load at all")

        let server = try await OwnSettingsLoopbackServer()
        defer { server.stop() }
        let port = server.port
        let restricted = OutboundGuard.webView()
        let script = "<script>document.title = 'script ran'; new Image().src = 'http://127.0.0.1:\(port)/script.gif';</script>"
        let html = "<html><body><img src='http://127.0.0.1:\(port)/inside.gif'><img src='http://localhost.:\(port)/trailing.gif'><img src='http://198.51.100.7:9/outside.gif'>\(script)</body></html>"
        _ = restricted.loadHTMLString(html, baseURL: nil)
        let started = Date()
        var settled = false
        while Date().timeIntervalSince(started) < 15 {
            try await Task.sleep(for: .milliseconds(200))
            let complete = try? await restricted.evaluateJavaScript("Array.from(document.images).length == 3 && Array.from(document.images).every(function (i) { return i.complete })") as? Bool
            if complete == true && server.paths.contains("/inside.gif") { settled = true; break }
        }
        let elapsed = Date().timeIntervalSince(started)
        try require(settled && server.paths.contains("/inside.gif"), "A test run's web view loads from a loopback fixture")
        try require(!server.paths.contains("/trailing.gif"), "A blocked address is never attempted, even one that would reach this Mac")
        try require(elapsed < 15, "The outside image finished at once instead of waiting on a connection")
        try await Task.sleep(for: .milliseconds(500))
        let title = try? await restricted.evaluateJavaScript("document.title") as? String
        try require(!server.paths.contains("/script.gif") && title != "script ran", "Page script never runs in a test run's web view")

        let open = OutboundGuard.webView(policy: .open)
        let controlScript = "<script>new Image().src = 'http://127.0.0.1:\(port)/script-control.gif';</script>"
        _ = open.loadHTMLString("<html><body><img src='http://localhost.:\(port)/control.gif'>\(controlScript)</body></html>", baseURL: nil)
        let controlStarted = Date()
        while Date().timeIntervalSince(controlStarted) < 15 && !(server.paths.contains("/control.gif") && server.paths.contains("/script-control.gif")) {
            try await Task.sleep(for: .milliseconds(200))
        }
        try require(server.paths.contains("/control.gif"), "Without the restriction the same kind of address does reach the fixture, so the block is what stopped it")
        try require(server.paths.contains("/script-control.gif"), "Without the restriction the same page script does run, so the restriction is what stopped it")
    }

    static func checkRedirects() async throws {
        let require = NativeTaskFixture.require
        let server = try await OwnSettingsLoopbackServer()
        defer { server.stop() }
        let port = server.port
        let base = "http://127.0.0.1:\(port)"
        server.redirects = [
            "/to-outside": "http://198.51.100.7:9/outside",
            "/to-near": "http://127.1:\(port)/after-near",
            "/to-near-data": "http://127.1:\(port)/after-data",
            "/to-near-download": "http://127.1:\(port)/after-download",
            "/to-near-bytes": "http://127.1:\(port)/after-bytes",
            "/to-near-upload": "http://127.1:\(port)/after-upload",
            "/to-near-factory": "http://127.1:\(port)/after-factory",
            "/socket": "ws://127.1:\(port)/after-socket",
            "/control": "http://127.1:\(port)/after-control",
            "/redirect-allowed": "http://127.0.0.1:\(port)/after-allowed",
        ]
        try require(!OutboundGuard.permits(URL(string: "http://127.1:\(port)/"), policy: OutboundGuard.policy),
                    "The redirect target is an address the guard refuses, though it would reach this Mac")
        func url(_ path: String) -> URL { URL(string: base + path)! }
        var before = OutboundGuard.refusals
        let outside = await refusal { _ = try await URLSession.shared.data(from: url("/to-outside")) }
        try require(outside.refused && outside.seconds < 5 && OutboundGuard.refusals > before,
                    "A loopback request redirected outside fails with the guard's error at once")
        let shared = await refusal { _ = try await URLSession.shared.data(from: url("/to-near-data")) }
        let download = await refusal { _ = try await URLSession.shared.download(from: url("/to-near-download")) }
        let bytes = await refusal {
            let (stream, _) = try await URLSession.shared.bytes(from: url("/to-near-bytes"))
            for try await _ in stream {}
        }
        var upload = URLRequest(url: url("/to-near-upload"))
        upload.httpMethod = "POST"
        let uploaded = await refusal { _ = try await URLSession.shared.upload(for: upload, from: Data("x".utf8)) }
        let factory = OutboundGuard.session()
        defer { factory.invalidateAndCancel() }
        before = OutboundGuard.refusals
        let (_, factoryResponse) = try await factory.data(from: url("/to-near-factory"))
        try require(shared.refused && download.refused && bytes.refused && uploaded.refused,
                    "Redirected data, download, bytes and upload requests on the shared session all fail with the guard's error")
        try require((factoryResponse as? HTTPURLResponse)?.statusCode == 302 && OutboundGuard.refusals > before,
                    "A made session refuses the redirect itself, hands back the redirect response, and counts the refusal")
        let wrappedDelegate = OwnSettingsRedirectWitness()
        let wrapped = OutboundGuard.session(delegate: wrappedDelegate)
        defer { wrapped.invalidateAndCancel() }
        _ = try? await wrapped.data(from: url("/to-near-factory"))
        _ = try? await wrapped.data(from: url("/redirect-allowed"))
        try require(wrappedDelegate.asked == ["/after-allowed"], "A caller's own redirect handling still runs for allowed redirects, and never sees refused ones")
        try await Task.sleep(for: .milliseconds(300))
        let followed = server.paths.filter { $0.hasPrefix("/after-") && $0 != "/after-allowed" }
        try require(followed.isEmpty, "No redirected request ever reached its new address: \(followed)")

        before = OutboundGuard.refusals
        let socket = try OutboundGuard.webSocketTask(with: URL(string: "ws://127.0.0.1:\(port)/socket")!)
        socket.resume()
        let socketFailed = await refusal {
            do { _ = try await socket.receive() } catch { throw NSError(domain: OutboundGuard.errorDomain, code: OutboundGuard.refusalCode) }
        }
        socket.cancel()
        try await Task.sleep(for: .milliseconds(300))
        try require(socketFailed.refused && server.paths.contains("/socket") && !server.paths.contains("/after-socket"),
                    "A guarded socket whose handshake is redirected fails, and the new address is never contacted")
        try require(OutboundGuard.refusals > before, "The socket redirect refusal is counted")
        let socketRefused = await refusal { _ = try OutboundGuard.webSocketTask(with: URL(string: "wss://198.51.100.7/ws")!) }
        try require(socketRefused.refused, "A guarded socket to an outside address is refused before it is made")
        try require(try OutboundGuard.webSocketTask(with: URL(string: "ws://198.51.100.7/ws")!, policy: .open).currentRequest?.url?.host == "198.51.100.7",
                    "With the open policy the socket comes from the shared session exactly as today")

        let open = OutboundGuard.session(policy: .open)
        defer { open.invalidateAndCancel() }
        _ = try? await open.data(from: url("/control"))
        try require(server.paths.contains("/after-control"), "Without the guard the same redirect does reach the new address, so the guard is what stopped it")
    }

    static func checkKeysStayInMemory() throws {
        let require = NativeTaskFixture.require
        let store = AppLocations.credentialStore()
        try require(store is NativeCredentialFixtureStore && (store as AnyObject) === AppLocations.runCredentials, "A test run keeps saved keys in memory")
        try require(AppLocations.credentialStore(allowsInteraction: false) is NativeCredentialFixtureStore, "Every key store a test run gets is in memory")
        let config = ConfigStore(readConfiguration: { [:] }, writeConfiguration: { _ in })
        let id = "own-settings-\(UUID().uuidString.lowercased())"
        try AppLocations.runCredentials.set("synthetic-memory-key", for: id)
        try require(AppLocations.runCredentials.values[id] == "synthetic-memory-key", "A key saved in a test run stays in memory")
        try AppLocations.runCredentials.set(nil, for: id)
        try require(config.credentialError == nil, "The default settings store opens with the memory key store")
        let configuration = NativeTaskConfiguration(settings: { .fresh })
        try require(configuration.credential("missing-\(id)") == nil, "Saved-profile setup reads keys from memory in a test run")
    }

    static func checkPreferences() throws {
        let require = NativeTaskFixture.require
        try require(AppLocations.preferences is MemoryPreferences && AppLocations.preferences === AppLocations.runPreferences,
                    "A test run's preferences live in memory")
        let first = AppLocations.scratchPreferences()
        let second = AppLocations.scratchPreferences()
        try require(first !== second && first is MemoryPreferences, "Fixtures that need separate preferences get separate ones")
        first.set("one", forKey: "own-settings")
        first.set(true, forKey: "own-settings-flag")
        try require(first.string(forKey: "own-settings") == "one" && first.bool(forKey: "own-settings-flag")
                    && second.string(forKey: "own-settings") == nil && !second.bool(forKey: "own-settings-flag"),
                    "Separate preferences don't share values")
        first.removeObject(forKey: "own-settings")
        try require(first.string(forKey: "own-settings") == nil, "A removed preference is gone")
        first.set(Data([1, 2]), forKey: "own-settings-data")
        try require(first.data(forKey: "own-settings-data") == Data([1, 2]), "Data round trips in memory")
        first.removePersistentDomain(forName: "own-settings")
        try require(first.dictionaryRepresentation()["own-settings-data"] == nil, "Clearing a memory store empties it")
    }

    static func checkRetiredKeys() throws {
        let require = NativeTaskFixture.require
        try require(ConfigStore.cleansRetiredKeys(.app, headless: false), "The app's own plain start tidies retired keys")
        try require(!ConfigStore.cleansRetiredKeys(.run("--selftest"), headless: true) && !ConfigStore.cleansRetiredKeys(.run("--shot"), headless: true)
                    && !ConfigStore.cleansRetiredKeys(.app, headless: true), "A test run never rewrites settings to tidy retired keys")
        for live in LaunchPlan.realDataModes {
            try require(!ConfigStore.cleansRetiredKeys(.run(live), headless: false), "A live mode never rewrites settings to tidy retired keys: \(live)")
        }
        try require(!ConfigStore.cleansRetiredKeysInThisRun, "This test run can't tidy retired keys")
        var written: [String: Any]?
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(),
                                 readConfiguration: { ["base": "http://old.example", "api_key": "k", "owner_name": "Test"] },
                                 writeConfiguration: { written = $0 })
        try require(written == nil && config["base"].isEmpty, "In a test run retired keys drop from memory and nothing is written")
    }

    static func probe(_ kind: String) -> Never {
        switch kind {
        case "settings":
            if let real = AppLocations.realSettingsFile { _ = ConfigFile.read(at: real) }
        case "keychain":
            _ = KeychainNativeCredentialStore()
        case "keychain-read":
            let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "own-settings-probe-\(UUID().uuidString)"]
            _ = NativeKeychainOperations().read(query as CFDictionary, nil)
        case "preferences":
            _ = AppLocations.standardPreferences
        case "repository":
            guard let home = AppLocations.standInHome else { break }
            let target = AppLocations.realSettingsFile(home: home)
            guard AppLocations.isHeadless, AppLocations.protectsFile(target) else { break }
            _ = try? LocalChatRepository(url: target)
        case "tools":
            let folder = NativeCapabilityTools.defaultDirectory
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            guard AppLocations.isHeadless, !files.isEmpty, files.allSatisfy({ AppLocations.touchesRealFiles($0) }) else { break }
            _ = NativeCapabilityTools.catalog(directory: folder)
        case "database", "database-wal":
            guard let real = AppLocations.realDatabase else { break }
            let target = kind == "database" ? real : URL(fileURLWithPath: real.path + "-wal")
            guard AppLocations.isHeadless, AppLocations.isRealDatabaseFile(target) else { break }
            _ = try? LocalChatRepository(url: target, artifactDirectory: AppLocations.current.attachments, projectsDirectory: AppLocations.current.projects)
        default:
            break
        }
        print("PROBE NOT STOPPED")
        exit(0)
    }

    static func checkTraps() throws {
        let require = NativeTaskFixture.require
        guard let binary = Bundle.main.executableURL else { throw NativeTaskFixture.Failure.assertion("The selftest binary is known") }
        for kind in probes {
            let process = Process()
            process.executableURL = binary
            process.arguments = ["--selftest"]
            var environment = ProcessInfo.processInfo.environment
            environment[probeSetting] = kind
            process.environment = environment
            let errors = Pipe()
            let output = Pipe()
            process.standardError = errors
            process.standardOutput = output
            try process.run()
            process.waitUntilExit()
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let printed = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            try require(process.terminationStatus != 0 && !printed.contains("PROBE NOT STOPPED") && message.contains("This test run keeps its own"),
                        "A test run stops before it reaches the real \(kind)")
        }
    }
}
