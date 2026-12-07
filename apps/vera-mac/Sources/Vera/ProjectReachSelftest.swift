import Foundation

@MainActor
enum ProjectReachSelftest {
    struct Failure: Error, CustomStringConvertible { let description: String }

    static func check(_ value: Bool, _ message: String) throws {
        if !value { throw Failure(description: "Project reach: " + message) }
    }

    static func run() async throws {
        try notes()
        try await workAndSchedules()
    }

    static func notes() throws {
        let off: Set<String> = [NativeFolderTools.toolID, NativeCommandTools.toolID]
        try check(NativeFolderTools.accessNotes(enabledIDs: off, grants: [], companionThread: true, projectFolders: true) == [NativeFolderTools.companionProjectFolders],
                  "with folders in projects, the companion is told its work can use them and not that it has no folder")
        try check(NativeFolderTools.accessNotes(enabledIDs: off, grants: [], companionThread: true) == [NativeFolderTools.noFolderCompanion],
                  "with no folder anywhere, the companion keeps today's note")
        try check(NativeFolderTools.accessNotes(enabledIDs: off, grants: [], projectFolders: true) == [NativeFolderTools.noFolderChat],
                  "an ordinary chat isn't told about the companion's work")
        try check(NativeFolderTools.accessNotes(enabledIDs: off, grants: [], namingNoFolder: false, companionThread: true, projectFolders: true).isEmpty,
                  "handed-off work, which lists its folders itself, gets neither note")
    }

    static func workAndSchedules() async throws {
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent("project-reach-\(UUID().uuidString)", isDirectory: true)
        let artifacts = base.appendingPathComponent("artifacts", isDirectory: true)
        let projects = base.appendingPathComponent("projects", isDirectory: true)
        let beds = base.appendingPathComponent("Beds", isDirectory: true)
        let shed = base.appendingPathComponent("Shed", isDirectory: true)
        let journal = base.appendingPathComponent("Journal", isDirectory: true)
        for folder in [artifacts, projects, beds, shed, journal] { try manager.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? manager.removeItem(at: base) }
        let repository = try LocalChatRepository(inMemory: true, artifactDirectory: artifacts, projectsDirectory: projects)
        let config = NativeChatConfig(baseURL: URL(string: "https://model.example/v1")!, apiKey: nil, model: "local-model", chatTemplateKwargs: nil)
        let store = ChatStore(nativeConfig: config, nativeTransport: ArtifactScriptTransport(), repository: repository,
                              nativeEnabledToolIDs: [NativeFolderTools.toolID, NativeCommandTools.toolID],
                              attachmentStore: NativeAttachmentStore(directory: artifacts), artifactPersistenceEnabled: false)
        store.ensureVeraThread()
        guard let companion = store.veraThreadID else { throw Failure(description: "Project reach: no companion conversation") }
        let emptyWork = store.companionWorkerContext(connectedToolIDs: nil)?.sharedFolders ?? [FolderGrant(path: "/missing")]
        try check(emptyWork.isEmpty && store.allProjectFolders.isEmpty, "with no folders anywhere, handed-off work has none")
        guard let garden = store.createProject(name: "Garden"), let house = store.createProject(name: "House") else {
            throw Failure(description: "Project reach: the projects were not created")
        }
        store.addProjectFolder(garden.id, url: beds)
        store.addProjectFolder(house.id, url: shed)
        if let index = store.conversations.firstIndex(where: { $0.id == companion }) {
            store.conversations[index].grants = [try FolderGrant.make(url: journal)]
            store.refreshConversationGrants(companion)
        }
        let bedsPath = try FolderGrant.make(url: beds).path
        let shedPath = try FolderGrant.make(url: shed).path
        let journalPath = try FolderGrant.make(url: journal).path
        let work = store.companionWorkerContext(connectedToolIDs: nil)?.sharedFolders.map(\.path) ?? []
        try check(Set(work) == [bedsPath, shedPath, journalPath], "handed-off work gets every project's folders and the companion's own: \(work)")
        let before = store.nativeGrantSource.revision
        try check(Set(store.nativeGrantSource.projectFolders.map(\.path)) == [bedsPath, shedPath], "the live list holds every project folder")
        _ = store.saveProjectEdits(house.id, name: "House", instructions: "", grants: [])
        try check(!store.nativeGrantSource.projectFolders.contains { $0.path == shedPath } && store.nativeGrantSource.revision > before,
                  "removing a project folder reaches work already running, and changes the revision it checks")
        let afterRemoval = store.companionWorkerContext(connectedToolIDs: nil)?.sharedFolders.map(\.path) ?? []
        try check(!afterRemoval.contains(shedPath), "work started after the removal doesn't get the folder")
        store.addProjectFolder(house.id, url: shed)
        let tools = store.companionWorkerTools(connectedToolIDs: nil)?.tools ?? []
        try check(tools.contains { $0.name == NativeFolderTools.readName }, "handed-off work has the file tools to use them")
        let preview = store.fullPromptPreview(companion: true, now: Date(), timeZone: .current).text
        try check(preview.contains(NativeFolderTools.companionProjectFolders) && !preview.contains(NativeFolderTools.noFolderCompanion),
                  "the companion's own prompt says its work can use project folders, not that it has none")

        let schedules = NativeScheduleStore(database: repository.database)
        store.nativeScheduleStore = schedules
        var draft = NativeScheduleDraft()
        draft.title = "Morning beds"
        draft.instruction = "List what's in the beds folder."
        draft.projectID = garden.id
        guard let placed = store.createSchedule(draft) else { throw Failure(description: "Project reach: the schedule was not saved") }
        try check(try schedules.get(placed.id)?.projectID == garden.id, "a schedule made in a project keeps that project")
        guard let runChat = store.scheduleConversation(placed) else { throw Failure(description: "Project reach: no run chat") }
        try check(store.projectForConversation(runChat)?.id == garden.id, "its run chat is created inside the project")
        try check(store.grants(for: runChat).contains { $0.path == bedsPath }, "the run chat can use the project's folder")
        var loose = NativeScheduleDraft()
        loose.title = "Weather"
        loose.instruction = "Check the weather."
        guard let unplaced = store.createSchedule(loose) else { throw Failure(description: "Project reach: the second schedule was not saved") }
        try check(unplaced.projectID == nil, "a schedule made outside a project carries none")
        guard let looseChat = store.scheduleConversation(unplaced) else { throw Failure(description: "Project reach: no second run chat") }
        try check(store.projectForConversation(looseChat) == nil, "its run chat stays outside every project")
        draft.projectID = "gone"
        try check(store.createSchedule(draft)?.projectID == nil, "a schedule can't be tied to a project that doesn't exist")
        print("  project reach OK (handed-off work gets every project's folders and the companion's own, the companion is told its work can use them, schedules keep their project and run inside it)")
    }
}
