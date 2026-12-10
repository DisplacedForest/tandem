import AppKit
import Darwin
import GRDB
import SwiftUI

@MainActor
enum SavedRunShot {
    static let chat = "saved-chat"
    static let companion = "saved-companion"
    static let window = "saved-window"
    static let list = "saved-list"
    static let scheduled = "saved-scheduled"
    static let sheet = "saved-sheet"
    static let library = "saved-library"
    static let views: Set<String> = [chat, companion, window, list, scheduled, sheet, library]

    static let storeFlag = "--store"
    static let conversationFlag = "--conversation"
    static let noPaneFlag = "--no-pane"
    static let downloadsFlag = "--downloads"
    static let stepsFlag = "--steps"
    static let heightFlag = "--height"
    static let scheduleFlag = "--schedule"
    static let opensFlag = "--opens"
    static let newFlag = "--new"
    static let unselectedFlag = "--nothing-selected"
    static let stepsShown = ["summary": 1, "list": 2]
    static let copyName = "saved.sqlite"

    struct Refused: Error, CustomStringConvertible {
        let description: String
        var code: Int32 = 2
    }

    enum Refusal: Equatable {
        case realData
        case notAFile
    }

    struct Request {
        let view: String
        let stores: [String]
        let conversation: String?
        let pane: Bool
        var steps = 0
        var height: CGFloat? = nil
        var schedule: String? = nil
        var opens: ScheduleSheetMenu? = nil
        var new = false
        var unselected = false
        var downloads = false
    }

    struct Saved {
        let conversation: Conversation?
        let references: [NativeTaskReference]
        var runStarts: [String: Date] = [:]
        var runEnds: [String: Date] = [:]
        var schedules: [NativeSchedule] = []
    }

    struct Prepared {
        let store: ChatStore
        let content: AnyView
        let size: CGSize
        let scratch: URL
        var shown: [Message]? = nil
    }

    static func written(_ path: String) -> String {
        path.hasPrefix("/") ? path : (FileManager.default.currentDirectoryPath as NSString).appendingPathComponent(path)
    }

    static func resolved(_ path: String) -> String? {
        guard let whole = realpath(written(path), nil) else { return nil }
        defer { free(whole) }
        return String(cString: whole)
    }

    static func touchesRealData(_ path: String, home: URL?) -> Bool {
        guard let home, let starts = NativeToolEvalFiles.ancestries(URL(fileURLWithPath: written(path))) else { return true }
        let settled = resolved(path).map { [URL(fileURLWithPath: $0)] } ?? []
        let standIn = AppLocations.standInHome
        return (starts + settled).contains { start in
            AppLocations.touchesRealFiles(start, home: home) || standIn.map { AppLocations.touchesRealFiles(start, home: $0) } == true
        }
    }

    static func identity(_ path: String) -> [UInt64]? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return [UInt64(info.st_dev), UInt64(info.st_ino)]
    }

    static func protected(home: URL?, locations: AppLocations) -> [String] {
        let homes = [home, AppLocations.standInHome].compactMap { $0 }
        let settingsName = AppLocations.realSettingsFile(home: URL(fileURLWithPath: "/", isDirectory: true)).lastPathComponent
        let databases = [locations.database.path, locations.configDirectory.appendingPathComponent(AppLocations.databaseName).path]
            + homes.map { AppLocations.realDatabase(home: $0).path }
        let settings = [locations.configDirectory.appendingPathComponent(settingsName).path]
            + homes.map { AppLocations.realSettingsFile(home: $0).path }
        return databases.flatMap { database in AppLocations.databaseSiblingSuffixes.map { database + $0 } } + settings
    }

    static func sharesProtected(_ path: String, home: URL?, locations: AppLocations) -> Bool {
        guard let given = identity(path) else { return false }
        return protected(home: home, locations: locations).contains { identity($0) == given }
    }

    static func refusal(_ path: String, home: URL? = AppLocations.accountHome, locations: AppLocations = AppLocations.current,
                        headless: URL? = AppLocations.headlessRoot) -> Refusal? {
        guard !path.isEmpty else { return .notAFile }
        let asWritten = URL(fileURLWithPath: written(path))
        if touchesRealData(path, home: home) || NativeToolEvalFiles.refusesOutput(asWritten, locations: locations, headless: headless) {
            return .realData
        }
        guard let source = resolved(path) else { return .notAFile }
        if NativeToolEvalFiles.refusesOutput(URL(fileURLWithPath: source), locations: locations, headless: headless)
            || AppLocations.databaseSiblingSuffixes.contains(where: { sharesProtected(source + $0, home: home, locations: locations) }) {
            return .realData
        }
        guard AppLocations.fileType(source) == S_IFREG else { return .notAFile }
        return nil
    }

    static func destination(_ output: String) -> String? {
        let raw = written(output)
        let name = (raw as NSString).lastPathComponent
        guard !name.isEmpty, name != ".", name != "..", name != "/" else { return nil }
        guard let parent = realpath((raw as NSString).deletingLastPathComponent, nil) else { return nil }
        defer { free(parent) }
        let placed = (String(cString: parent) as NSString).appendingPathComponent(name)
        guard AppLocations.fileType(placed) == S_IFLNK else { return placed }
        guard let whole = realpath(placed, nil) else { return nil }
        defer { free(whole) }
        return String(cString: whole)
    }

    static func replaces(output: String, store: String) -> Bool {
        guard let target = destination(output), let source = resolved(store) else { return true }
        return AppLocations.databaseSiblingSuffixes.contains { suffix in
            let file = source + suffix
            if target.caseInsensitiveCompare(file) == .orderedSame { return true }
            guard let one = identity(file), let other = identity(target) else { return false }
            return one == other
        }
    }

    static func refusesPicture(_ output: String, home: URL? = AppLocations.accountHome, locations: AppLocations = AppLocations.current,
                               headless: URL? = AppLocations.headlessRoot) -> Bool {
        guard let target = destination(output) else { return true }
        return touchesRealData(target, home: home)
            || NativeToolEvalFiles.refusesOutput(URL(fileURLWithPath: target), locations: locations, headless: headless)
            || sharesProtected(target, home: home, locations: locations)
    }

    static func sentence(_ refusal: Refusal, path: String) -> String {
        switch refusal {
        case .realData:
            return "The file \(path) belongs to the app's real settings or data, so no picture was drawn."
        case .notAFile:
            return "The file \(path) doesn't exist or isn't a regular file, so no picture was drawn."
        }
    }

    static func request(view: String, arguments: [String], output: String? = nil) throws -> Request {
        guard let joined = NativeToolEval.value(storeFlag, in: arguments), !joined.isEmpty else {
            throw Refused(description: "Pass \(storeFlag) with a saved conversation file to draw a saved run.")
        }
        let stores = joined.split(separator: ":", omittingEmptySubsequences: true).map(String.init)
        guard !stores.isEmpty else {
            throw Refused(description: "Pass \(storeFlag) with a saved conversation file to draw a saved run.")
        }
        if let output, refusesPicture(output) {
            throw Refused(description: "The picture would be written into the app's real settings or data at \(output), so no picture was drawn.")
        }
        var sources: [String] = []
        for path in stores {
            if let refused = refusal(path) { throw Refused(description: sentence(refused, path: path)) }
            guard let source = resolved(path) else { throw Refused(description: sentence(.notAFile, path: path)) }
            if let output, replaces(output: output, store: source) {
                throw Refused(description: "The picture would be written over the saved run in \(path), so no picture was drawn. Pick another place for it.")
            }
            sources.append(source)
        }
        let conversation = NativeToolEval.value(conversationFlag, in: arguments).flatMap { $0.isEmpty ? nil : $0 }
        var steps = 0
        if arguments.contains(stepsFlag) {
            guard let raw = NativeToolEval.value(stepsFlag, in: arguments), let shown = stepsShown[raw] else {
                throw Refused(description: "\(stepsFlag) takes summary or list.")
            }
            steps = shown
        }
        var height: CGFloat?
        if arguments.contains(heightFlag) {
            guard let raw = NativeToolEval.value(heightFlag, in: arguments), let points = Double(raw), points.isFinite, points > 0 else {
                throw Refused(description: "Pass \(heightFlag) with the picture's height in points.")
            }
            height = CGFloat(points)
        }
        var opens: ScheduleSheetMenu?
        if arguments.contains(opensFlag) {
            guard let raw = NativeToolEval.value(opensFlag, in: arguments), let menu = ScheduleSheetMenu(rawValue: raw) else {
                throw Refused(description: "\(opensFlag) takes kind, time, day or results.")
            }
            opens = menu
        }
        return Request(view: view, stores: sources, conversation: conversation, pane: !arguments.contains(noPaneFlag), steps: steps, height: height,
                       schedule: NativeToolEval.value(scheduleFlag, in: arguments), opens: opens, new: arguments.contains(newFlag),
                       unselected: arguments.contains(unselectedFlag),
                       downloads: arguments.contains(downloadsFlag))
    }

    static func render(view: String, to path: String, appearance: String, arguments: [String] = CommandLine.arguments) -> Never {
        do {
            guard let target = destination(path) else {
                throw Refused(description: "The picture couldn't be saved to \(path).", code: 1)
            }
            let png = try picture(try request(view: view, arguments: arguments, output: target), appearance: appearance)
            try png.write(to: AppLocations.checkedOutput(target))
            print("wrote \(path)")
            exit(0)
        } catch let refused as Refused {
            FileHandle.standardError.write(Data((refused.description + "\n").utf8))
            exit(refused.code)
        } catch {
            FileHandle.standardError.write(Data("The picture couldn't be saved to \(path).\n".utf8))
            exit(1)
        }
    }

    static func picture(_ request: Request, appearance: String) throws -> Data {
        let scheme: ColorScheme = appearance == "light" ? .light : .dark
        NSApplication.shared.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        let prepared = try prepare(request)
        defer { try? FileManager.default.removeItem(at: prepared.scratch) }
        guard let png = png(prepared, scheme: scheme) else {
            throw Refused(description: "The saved run couldn't be drawn.", code: 1)
        }
        return png
    }

    static func png(_ prepared: Prepared, scheme: ColorScheme) -> Data? {
        let renderer = ImageRenderer(content: prepared.content
            .environment(\.colorScheme, scheme)
            .environment(\.companionName, prepared.store.companionDisplayName))
        renderer.scale = 2.0
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }

    static func scratchFolder() throws -> URL {
        let parent = AppLocations.headlessRoot ?? AppLocations.scratchParent(ProcessInfo.processInfo.environment)
        let folder = parent
            .appendingPathComponent("tandem-saved-run-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func copy(_ path: String, into folder: URL) throws -> URL {
        guard let settled = resolved(path) else { throw Refused(description: sentence(.notAFile, path: path)) }
        let source = URL(fileURLWithPath: settled)
        let target = folder.appendingPathComponent(copyName)
        for suffix in AppLocations.databaseSiblingSuffixes {
            let sibling = URL(fileURLWithPath: source.path + suffix)
            guard suffix.isEmpty || AppLocations.fileType(sibling.path) == S_IFREG else { continue }
            try FileManager.default.copyItem(at: sibling, to: URL(fileURLWithPath: target.path + suffix))
        }
        return target
    }

    static func copyLibraryFiles(_ path: String, listedIn repository: LocalChatRepository, into destination: URL) throws {
        guard let settled = resolved(path) else { return }
        let kept = NativeToolEvalKeptStore.filesFolder(URL(fileURLWithPath: settled))
        guard AppLocations.fileType(kept.path) == S_IFDIR, !touchesRealData(kept.path, home: AppLocations.accountHome) else { return }
        let names = try repository.database.read { db in
            try String.fetchAll(db, sql: "SELECT DISTINCT file_name FROM artifact_versions ORDER BY file_name")
        }
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        for name in names where !name.isEmpty && !name.contains("/") && name != "." && name != ".." {
            let file = kept.appendingPathComponent(name)
            let target = destination.appendingPathComponent(name)
            guard AppLocations.fileType(file.path) == S_IFREG, AppLocations.fileType(target.path) == nil else { continue }
            try FileManager.default.copyItem(at: file, to: target)
        }
    }

    static func loadLibrary(_ path: String, into store: ChatStore, scratch: URL) throws {
        guard let target = store.repository as? LocalChatRepository else { return }
        let place = scratch.appendingPathComponent("library-copy", isDirectory: true)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let unreadable = Refused(description: "The saved run in \(path) couldn't be read, so no picture was drawn.", code: 1)
        let source: LocalChatRepository
        do {
            let copied = try copy(path, into: place)
            source = try LocalChatRepository(url: copied, artifactDirectory: place.appendingPathComponent("artifacts", isDirectory: true),
                                             projectsDirectory: place.appendingPathComponent("projects", isDirectory: true))
        } catch {
            throw unreadable
        }
        defer { try? source.database.close() }
        let tables = ["artifacts", "artifact_versions"]
        do {
            try copyLibraryFiles(path, listedIn: source, into: scratch.appendingPathComponent("attachments", isDirectory: true))
            let rows = try source.database.read { db in try tables.map { try Row.fetchAll(db, sql: "SELECT * FROM \($0)") } }
            try target.database.write { db in
                for (table, found) in zip(tables, rows) {
                    for row in found {
                        let columns = Array(row.columnNames)
                        let marks = Array(repeating: "?", count: columns.count).joined(separator: ", ")
                        try db.execute(sql: "INSERT OR IGNORE INTO \(table) (\(columns.joined(separator: ", "))) VALUES (\(marks))",
                                       arguments: StatementArguments(columns.map { row[$0] as DatabaseValue }))
                    }
                }
            }
        } catch {
            throw unreadable
        }
        store.reloadArtifacts()
    }

    static func read(_ path: String, conversation chosen: String?, needsConversation: Bool) throws -> Saved {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let repository: LocalChatRepository
        do {
            let copied = try copy(path, into: folder)
            let artifacts = folder.appendingPathComponent("artifacts", isDirectory: true)
            let projects = folder.appendingPathComponent("projects", isDirectory: true)
            repository = try LocalChatRepository(url: copied, artifactDirectory: artifacts, projectsDirectory: projects)
        } catch {
            throw Refused(description: "The saved run in \(path) couldn't be read, so no picture was drawn.", code: 1)
        }
        defer { try? repository.database.close() }
        do {
            guard needsConversation else {
                return Saved(conversation: nil, references: try repository.taskReferences(conversationID: nil),
                             schedules: (try? NativeScheduleStore(database: repository.database).all()) ?? [])
            }
            let earliest = try repository.database.read { db in
                try String.fetchOne(db, sql: "SELECT conversation_id FROM messages ORDER BY created_at, ordinal LIMIT 1")
            }
            guard let id = chosen ?? earliest else {
                throw Refused(description: "The saved run in \(path) has no messages, so no picture was drawn.")
            }
            guard var conversation = try repository.listConversations().first(where: { $0.id == id }) else {
                throw Refused(description: "The saved run in \(path) has no conversation \(id), so no picture was drawn.")
            }
            conversation.messages = try repository.messages(conversationID: id)
            let schedules = NativeScheduleStore(database: repository.database)
            return Saved(conversation: conversation, references: try repository.taskReferences(conversationID: id),
                         runStarts: (try? schedules.runStarts()) ?? [:], runEnds: (try? schedules.runEnds()) ?? [:],
                         schedules: (try? schedules.all()) ?? [])
        } catch let refused as Refused {
            throw refused
        } catch {
            throw Refused(description: "The saved run in \(path) couldn't be read, so no picture was drawn.", code: 1)
        }
    }

    static func emptyStore(_ folder: URL) throws -> ChatStore {
        let artifacts = folder.appendingPathComponent("artifacts", isDirectory: true)
        let projects = folder.appendingPathComponent("projects", isDirectory: true)
        let attachments = folder.appendingPathComponent("attachments", isDirectory: true)
        for location in [artifacts, projects, attachments] {
            try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
        }
        let repository = try LocalChatRepository(inMemory: true, artifactDirectory: artifacts, projectsDirectory: projects)
        return ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository,
                         attachmentStore: NativeAttachmentStore(directory: attachments),
                         nativeSearchAvailable: { false }, artifactPersistenceEnabled: false)
    }

    static func newestDocument(_ references: [NativeTaskReference], messages: [Message]) -> NativeTaskReference? {
        let order = Dictionary(messages.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let documents = references.enumerated().filter { $0.element.createRequest.workerType == "document" }
        return documents.max { left, right in
            let leftAt = [left.element.origin.userMessageID, left.element.origin.assistantMessageID].compactMap { order[$0] }.max() ?? -1
            let rightAt = [right.element.origin.userMessageID, right.element.origin.assistantMessageID].compactMap { order[$0] }.max() ?? -1
            return leftAt == rightAt ? left.offset < right.offset : leftAt < rightAt
        }?.element
    }

    static func fixtureConfig() -> ConfigStore {
        ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
    }

    static func prepare(_ request: Request) throws -> Prepared {
        let scratch = try scratchFolder()
        do {
            return try prepare(request, scratch: scratch)
        } catch {
            try? FileManager.default.removeItem(at: scratch)
            throw error
        }
    }

    static func libraryPicture(_ request: Request, scratch: URL, config: ConfigStore) throws -> Prepared {
        guard let path = request.stores.first else {
            throw Refused(description: "Pass \(storeFlag) with a saved conversation file to draw a saved run.")
        }
        let artifacts = scratch.appendingPathComponent("artifacts", isDirectory: true)
        let repository: LocalChatRepository
        do {
            let copied = try copy(path, into: scratch)
            repository = try LocalChatRepository(url: copied, artifactDirectory: artifacts,
                                                 projectsDirectory: scratch.appendingPathComponent("projects", isDirectory: true))
        } catch {
            throw Refused(description: "The saved run in \(path) couldn't be read, so no picture was drawn.", code: 1)
        }
        do {
            try copyLibraryFiles(path, listedIn: repository, into: artifacts)
        } catch {
            throw Refused(description: "The saved run in \(path) couldn't be read, so no picture was drawn.", code: 1)
        }
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository,
                              attachmentStore: NativeAttachmentStore(directory: artifacts),
                              nativeSearchAvailable: { false }, artifactPersistenceEnabled: false)
        let references = (try? repository.taskReferences(conversationID: nil)) ?? []
        var conversations: [String] = []
        for reference in references where !conversations.contains(reference.origin.conversationID) {
            conversations.append(reference.origin.conversationID)
        }
        for conversation in conversations { store.deliverNativeTasks(conversationID: conversation) }
        store.reloadArtifacts()
        store.section = .artifacts
        let size = CGSize(width: 1180, height: request.height ?? 860)
        let content = AnyView(ShotView(store: store, section: .artifacts, height: size.height, width: size.width)
            .environment(\.renderSafe, true)
            .environmentObject(store)
            .environmentObject(config)
            .frame(width: size.width, height: size.height)
            .background(Theme.bg))
        return Prepared(store: store, content: content, size: size, scratch: scratch)
    }

    static func prepare(_ request: Request, scratch: URL) throws -> Prepared {
        let store = try emptyStore(scratch)
        let config = fixtureConfig()
        if request.view == sheet {
            let schedules = try request.stores.flatMap { try SavedRunShot.read($0, conversation: nil, needsConversation: false).schedules }
            let wanted = request.schedule?.lowercased() ?? ""
            let named = schedules.filter { wanted.isEmpty || $0.title.lowercased().contains(wanted) }
            let schedule = named.first(where: \.enabled) ?? named.first
            guard request.new || schedule != nil else {
                throw Refused(description: "The saved store holds no schedule with that name, so no picture was drawn.")
            }
            let editor = ScheduleEditor(target: request.new ? .new : schedule.map { .existing($0) } ?? .new, opens: request.opens) { _ in }
                .environment(\.renderSafe, true)
                .environmentObject(store)
                .environmentObject(config)
            let fitted = NSHostingView(rootView: editor).fittingSize
            let size = CGSize(width: fitted.width + 60, height: fitted.height + 38)
            let content = AnyView(editor
                .padding(.leading, 30).padding(.trailing, 30).padding(.top, 19).padding(.bottom, 19)
                .frame(width: size.width, height: size.height, alignment: .top)
                .background(Color(light: "#D0D0D0", dark: "#0C0C0C")))
            return Prepared(store: store, content: content, size: size, scratch: scratch)
        }
        if request.view == library {
            return try libraryPicture(request, scratch: scratch, config: config)
        }
        if request.view == list {
            let references = try request.stores.flatMap { try SavedRunShot.read($0, conversation: nil, needsConversation: false).references.reversed() }
            guard !references.isEmpty else {
                throw Refused(description: "The saved runs hold no work to list, so no picture was drawn.")
            }
            store.nativeTaskReferences = references
            if let engine = references.first?.engine.base { store.nativeTaskEngine.set(engine) }
            let items = references.map { OngoingWork.item($0) }
            let rows = VStack(alignment: .leading, spacing: 10) {
                ForEach(items) { item in
                    OngoingWorkCard(item: item, onStop: item.stopTitle == nil ? nil : {}, action: {})
                }
            }
            .padding(20)
            let width: CGFloat = 440
            let height = NSHostingView(rootView: rows.frame(width: width).environmentObject(store)).fittingSize.height
            let size = CGSize(width: width, height: max(height, 80))
            let content = AnyView(rows
                .frame(width: size.width, height: size.height, alignment: .top)
                .background(Theme.bg)
                .environment(\.renderSafe, true)
                .environmentObject(store)
                .environmentObject(config))
            return Prepared(store: store, content: content, size: size, scratch: scratch)
        }
        guard let path = request.stores.first else {
            throw Refused(description: "Pass \(storeFlag) with a saved conversation file to draw a saved run.")
        }
        let loaded = try SavedRunShot.read(path, conversation: request.conversation, needsConversation: true)
        guard let saved = loaded.conversation else {
            throw Refused(description: "The saved run in \(path) has no messages, so no picture was drawn.")
        }
        try loadLibrary(path, into: store, scratch: scratch)
        let references = loaded.references
        store.nativeTaskReferences = references
        store.scheduleRunStarts = loaded.runStarts
        store.scheduleRunEnds = loaded.runEnds
        if let engine = references.last?.engine.base { store.nativeTaskEngine.set(engine) }
        let document = request.pane && request.view != window ? newestDocument(references, messages: saved.messages) : nil
        if request.view == scheduled {
            store.conversations.insert(Conversation(id: saved.id, title: saved.title, messages: saved.messages,
                                                    updatedAt: saved.updatedAt, originType: saved.originType, originID: saved.originID), at: 0)
            store.schedules = loaded.schedules
            store.selectedScheduleID = request.unselected ? nil : loaded.schedules.first { $0.conversationID == saved.id }?.id
            store.section = .scheduled
        } else if request.view == chat {
            store.conversations.insert(Conversation(id: saved.id, title: saved.title, messages: saved.messages,
                                                    updatedAt: saved.updatedAt, originType: saved.originType, originID: saved.originID), at: 0)
            store.section = .chat
        } else {
            store.dotProfile = NativeDotProfile(state: .active, setupCompleted: true)
            store.conversations.insert(Conversation(id: saved.id, title: saved.title, messages: saved.messages, updatedAt: saved.updatedAt,
                                                    originType: ChatStore.veraThreadOriginType, originID: ChatStore.veraThreadOriginID), at: 0)
            store.ensureVeraThread()
            store.section = .vera
        }
        store.selectedID = saved.id
        if let document {
            store.openWorkDocument = OpenWorkDocument(referenceID: document.id, artifact: nil, conversationID: saved.id)
        }
        if request.view == window {
            let size = CompanionPanelController.size
            let content = AnyView(CompanionPanelView(renderSafe: true)
                .environment(\.renderSafe, true)
                .environmentObject(store)
                .environmentObject(config)
                .environmentObject(CompanionPanelController(store: store, config: config))
                .frame(width: size.width, height: size.height)
                .background(Theme.bg))
            return Prepared(store: store, content: content, size: size, scratch: scratch)
        }
        let wide = store.openWorkDocument != nil
        let size = CGSize(width: wide ? 1400 : 1180, height: request.height ?? (request.view == chat || request.view == scheduled ? 860 : 1040))
        let panel = request.view == companion && !wide
            ? CompanionOverviewModel.build(name: store.companion.leading, profile: store.dotProfile,
                                           rules: store.companionRulesSummary, activity: [], results: [])
            : nil
        let shot = ShotView(store: store, section: request.view == chat ? .chat : request.view == scheduled ? .scheduled : .vera, companionPanel: panel,
                            height: size.height, transcript: saved.messages, width: size.width)
        let content = AnyView(shot
            .environment(\.scheduledStepsShown, request.steps)
            .environment(\.scheduleChat, saved.originType == ChatStore.scheduleOriginType)
            .environment(\.renderSafe, true)
            .environment(\.documentDownloadsShown, request.downloads)
            .environmentObject(store)
            .environmentObject(config)
            .frame(width: size.width, height: size.height)
            .background(Theme.bg))
        return Prepared(store: store, content: content, size: size, scratch: scratch, shown: shot.shotMessages)
    }
}
