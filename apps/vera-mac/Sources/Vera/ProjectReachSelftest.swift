import Foundation

@MainActor
enum ProjectReachSelftest {
    struct Failure: Error, CustomStringConvertible { let description: String }

    static func check(_ value: Bool, _ message: String) throws {
        if !value { throw Failure(description: "Project reach: " + message) }
    }

    static func run() async throws {
        try payload()
        try toolSchema()
        try await handOffAndWork()
    }

    static func payload() throws {
        let old = Data(#"{"assignment":"Water the beds","mode":"manual"}"#.utf8)
        let decoded = try JSONDecoder().decode(NativeCompanionTaskPayload.self, from: old)
        try check(decoded.projectID == nil, "work saved before projects could be named still loads, with no project")
        let named = try NativeCompanionTaskPayload(assignment: "Water the beds", mode: "manual", projectID: "garden")
        let again = try JSONDecoder().decode(NativeCompanionTaskPayload.self, from: JSONEncoder().encode(named))
        try check(again.projectID == "garden", "a named project survives being saved and read back")
        try check(NativeCompanionTaskPayload.payloadKeys.contains("project_id"), "the saved work's project is an accepted key")
        try check((try? NativeCompanionTaskPayload(assignment: "Water the beds", mode: "manual", projectID: "")) == nil,
                  "an empty project is refused")
    }

    static func toolSchema() throws {
        let repository = try LocalChatRepository(inMemory: true)
        let service = NativeTaskHandoffService(repository: repository, configuredBase: { nil })
        let origin = NativeTaskOrigin(conversationID: "companion", userMessageID: UUID(), assistantMessageID: UUID())
        func properties(_ definition: NativeToolDefinition) -> [String: NativeJSONValue] {
            guard case .object(let schema) = definition.parameters, case .object(let properties)? = schema["properties"] else { return [:] }
            return properties
        }
        let named = NativeTaskTools.definition(service: service, origin: origin, profile: nil,
                                               general: { _, _ in throw NativeToolError.unavailable },
                                               projects: [NativeProjectSummary(name: "Garden", folders: ["Beds", "Seed packets"]),
                                                          NativeProjectSummary(name: "House", folders: []),
                                                          NativeProjectSummary(name: "Garden", folders: ["Shed"])], didSave: { _ in })
        guard case .object(let project)? = properties(named)["project"], case .array(let names)? = project["enum"] else {
            throw Failure(description: "Project reach: the companion's hand-off lists the projects it can name")
        }
        try check(names == [.string("Garden"), .string("House")], "each project name is offered once: \(names)")
        try check(project["description"] == .string(NativeTaskTools.projectDescription + " Each project's folders: Garden: Beds, Seed packets. Garden: Shed."),
                  "the description lists each project's folders by name, and leaves out a project with none: \(String(describing: project["description"]))")
        try check(NativeProjectSummary.folderSentence([NativeProjectSummary(name: "House", folders: [])]).isEmpty,
                  "with no folders anywhere there is no folder sentence")
        let none = NativeTaskTools.definition(service: service, origin: origin, profile: nil,
                                              general: { _, _ in throw NativeToolError.unavailable }, projects: [], didSave: { _ in })
        try check(properties(none)["project"] == nil, "with no projects there's nothing to name")
        let chat = NativeTaskTools.definition(service: service, origin: origin, profile: nil,
                                              projects: [NativeProjectSummary(name: "Garden", folders: ["Beds"])], didSave: { _ in })
        try check(properties(chat)["project"] == nil, "an ordinary chat's research and documents can't name a project")
    }

    static func handOffAndWork() async throws {
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent("project-reach-\(UUID().uuidString)", isDirectory: true)
        let artifacts = base.appendingPathComponent("artifacts", isDirectory: true)
        let projects = base.appendingPathComponent("projects", isDirectory: true)
        let beds = base.appendingPathComponent("Beds", isDirectory: true)
        let shed = base.appendingPathComponent("Shed", isDirectory: true)
        for folder in [artifacts, projects, beds, shed] { try manager.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? manager.removeItem(at: base) }
        let repository = try LocalChatRepository(inMemory: true, artifactDirectory: artifacts, projectsDirectory: projects)
        let config = NativeChatConfig(baseURL: URL(string: "https://model.example/v1")!, apiKey: nil, model: "local-model", chatTemplateKwargs: nil)
        let store = ChatStore(nativeConfig: config, nativeTransport: ArtifactScriptTransport(), repository: repository,
                              nativeEnabledToolIDs: [NativeFolderTools.toolID, NativeCommandTools.toolID],
                              attachmentStore: NativeAttachmentStore(directory: artifacts), artifactPersistenceEnabled: false)
        store.ensureVeraThread()
        guard let garden = store.createProject(name: "Garden"), let house = store.createProject(name: "House") else {
            throw Failure(description: "Project reach: the projects were not created")
        }
        store.addProjectFolder(garden.id, url: beds)
        store.addProjectFolder(house.id, url: shed)
        let bedsPath = try FolderGrant.make(url: beds).path
        let shedPath = try FolderGrant.make(url: shed).path

        let handOff = store.companionHandOff()
        let named = try await handOff("Water the beds", "Garden")
        try check(named.dot?.projectID == garden.id, "naming a project carries it with the work")
        let unnamed = try await handOff("Check the weather", nil)
        try check(unnamed.dot?.projectID == nil, "work that names no project carries none")
        do {
            _ = try await handOff("Water the beds", "Orchard")
            throw Failure(description: "Project reach: an unknown project started work")
        } catch let refusal as NativeTaskTools.NotStarted {
            try check(refusal.message == ChatStore.projectNotFound("Orchard"), "an unknown project starts nothing and says why")
        }
        _ = store.createProject(name: "Garden")
        do {
            _ = try await handOff("Water the beds", "Garden")
            throw Failure(description: "Project reach: an ambiguous project started work")
        } catch let refusal as NativeTaskTools.NotStarted {
            try check(refusal.message == ChatStore.projectAmbiguous("Garden"), "two projects with the same name start nothing and ask which")
        }

        let gardenWork = store.companionWorkerContext(connectedToolIDs: nil, projectID: garden.id)?.sharedFolders.map(\.path) ?? []
        try check(gardenWork.contains(bedsPath) && !gardenWork.contains(shedPath), "work for a project gets that project's folders and no other's")
        let plainWork = store.companionWorkerContext(connectedToolIDs: nil)?.sharedFolders.map(\.path) ?? []
        try check(!plainWork.contains(bedsPath) && !plainWork.contains(shedPath), "work that names no project gets no project's folders")
        try check(store.companionWorkerContext(connectedToolIDs: nil, projectID: "gone")?.sharedFolders.isEmpty == true,
                  "a project that no longer exists adds no folders")

        let schedules = NativeScheduleStore(database: repository.database)
        store.nativeScheduleStore = schedules
        var draft = NativeScheduleDraft()
        draft.title = "Morning beds"
        draft.instruction = "List what's in the beds folder."
        draft.projectID = garden.id
        guard let placed = store.createSchedule(draft) else { throw Failure(description: "Project reach: the schedule was not saved") }
        try check(try schedules.get(placed.id)?.projectID == garden.id, "a schedule made in a project keeps that project")
        try check(try placed.taskRequest().dot?.projectID == garden.id, "its runs carry the project to the work")
        guard let runChat = store.scheduleConversation(placed) else { throw Failure(description: "Project reach: no run chat") }
        try check(store.projectForConversation(runChat)?.id == garden.id, "its run chat is created inside the project")
        try check(store.grants(for: runChat).contains { $0.path == bedsPath }, "the run chat can use the project's folder")
        var loose = NativeScheduleDraft()
        loose.title = "Weather"
        loose.instruction = "Check the weather."
        guard let unplaced = store.createSchedule(loose) else { throw Failure(description: "Project reach: the second schedule was not saved") }
        try check(unplaced.projectID == nil && (try unplaced.taskRequest().dot?.projectID) == nil, "a schedule made outside a project carries none")
        guard let looseChat = store.scheduleConversation(unplaced) else { throw Failure(description: "Project reach: no second run chat") }
        try check(store.projectForConversation(looseChat) == nil, "its run chat stays outside every project")
        draft.projectID = "gone"
        let orphan = store.createSchedule(draft)
        try check(orphan?.projectID == nil, "a schedule can't be tied to a project that doesn't exist")
        print("  project reach OK (saved work names its project, the companion's hand-off offers project names and refuses unknown or repeated ones, work gets only its project's folders, schedules keep their project and run inside it)")
    }
}
