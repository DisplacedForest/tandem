import Foundation

@MainActor
enum ProjectFolderSelftest {
    struct Failure: Error, CustomStringConvertible { let description: String }

    static func check(_ value: Bool, _ message: String) throws {
        if !value { throw Failure(description: "Project folders: " + message) }
    }

    static func run() throws {
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent("project-folders-\(UUID().uuidString)", isDirectory: true)
        let artifacts = base.appendingPathComponent("artifacts", isDirectory: true)
        let projects = base.appendingPathComponent("projects", isDirectory: true)
        let beds = base.appendingPathComponent("Beds", isDirectory: true)
        let inner = beds.appendingPathComponent("North", isDirectory: true)
        let shed = base.appendingPathComponent("Shed", isDirectory: true)
        let loose = base.appendingPathComponent("Loose", isDirectory: true)
        for folder in [artifacts, projects, inner, shed, loose] { try manager.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? manager.removeItem(at: base) }
        let repository = try LocalChatRepository(inMemory: true, artifactDirectory: artifacts, projectsDirectory: projects)
        let config = NativeChatConfig(baseURL: URL(string: "https://model.example/v1")!, apiKey: nil, model: "local-model", chatTemplateKwargs: nil)
        let store = ChatStore(nativeConfig: config, nativeTransport: ArtifactScriptTransport(), repository: repository,
                              attachmentStore: NativeAttachmentStore(directory: artifacts), artifactPersistenceEnabled: false)

        guard let project = store.createProject(name: "Garden") else { throw Failure(description: "Project folders: the project was not created") }
        store.newConversation(inProject: project.id)
        guard let first = store.selectedID else { throw Failure(description: "Project folders: no project chat is selected") }
        let ticks = store.grantConsentTick
        store.grantFolder(beds)
        let bedsPath = try FolderGrant.make(url: beds).path
        try check(store.project(project.id)?.grants.map(\.path) == [bedsPath], "a folder added in a project chat is added to the project")
        try check(store.conversations.first { $0.id == first }?.grants.isEmpty == true, "the chat itself keeps no copy of the project's folder")
        try check(store.grantConsentTick == ticks + 1, "adding a folder to the project turns the file tools on, as adding to a chat does")

        store.newConversation(inProject: project.id)
        guard let second = store.selectedID, second != first else { throw Failure(description: "Project folders: no second project chat") }
        try check(store.grants(for: second).contains { $0.path == bedsPath }, "a second chat in the project can use the folder without adding it again")
        try check(store.nativeGrantSource.grants(for: second).contains { $0.path == bedsPath }, "the second chat's tools reach the folder")

        store.grantFolder(inner)
        try check(store.project(project.id)?.grants.map(\.path) == [bedsPath] && store.grantError?.contains("already added") == true,
                  "a folder inside one the project already has isn't added twice: \(store.grantError ?? "")")
        store.grantFolder(beds)
        try check(store.project(project.id)?.grants.count == 1, "adding the same folder again changes nothing")

        store.newConversation()
        guard let outside = store.selectedID else { throw Failure(description: "Project folders: no chat outside the project") }
        store.grantFolder(loose)
        let loosePath = try FolderGrant.make(url: loose).path
        try check(store.conversations.first { $0.id == outside }?.grants.map(\.path) == [loosePath], "outside a project the folder is attached to the chat")
        try check(store.project(project.id)?.grants.map(\.path) == [bedsPath], "a chat outside the project doesn't add to the project")
        try check(!store.grants(for: second).contains { $0.path == loosePath }, "another chat's folder doesn't reach the project's chats")

        let shedGrant = try FolderGrant.make(url: shed)
        let before = store.grantConsentTick
        _ = store.saveProjectEdits(project.id, name: "Garden", instructions: "", grants: store.project(project.id)?.grants ?? [])
        try check(store.grantConsentTick == before, "saving the project without a new folder leaves the tools as they are")
        _ = store.saveProjectEdits(project.id, name: "Garden", instructions: "", grants: (store.project(project.id)?.grants ?? []) + [shedGrant])
        try check(store.grantConsentTick == before + 1, "adding a folder in the project sheet turns the file tools on too")

        let nestedBefore = store.grantConsentTick
        let bedsGrant = try FolderGrant.make(url: beds)
        let innerGrant = try FolderGrant.make(url: inner)
        let current = store.project(project.id)?.grants ?? []
        _ = store.saveProjectEdits(project.id, name: "Garden", instructions: "", grants: current + [innerGrant])
        try check(store.project(project.id)?.grants.map(\.path) == current.map(\.path) && store.grantConsentTick == nestedBefore,
                  "the project sheet doesn't keep a folder inside one the project already has, and turns nothing on for it")
        _ = store.saveProjectEdits(project.id, name: "Garden", instructions: "", grants: current.filter { $0.path != bedsGrant.path } + [innerGrant])
        let ticksAfterChild = store.grantConsentTick
        _ = store.saveProjectEdits(project.id, name: "Garden", instructions: "", grants: (store.project(project.id)?.grants ?? []) + [bedsGrant])
        try check(store.project(project.id)?.grants.contains { $0.path == bedsGrant.path } == true
                  && store.project(project.id)?.grants.contains { $0.path == innerGrant.path } == false
                  && store.grantConsentTick == ticksAfterChild + 1,
                  "adding the parent of a folder the project has keeps only the parent")

        let settings = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
        for id in [NativeFolderTools.toolID, NativeCommandTools.toolID] { settings.setNativeTool(id, enabled: false) }
        settings.enableFileTools()
        try check(settings.nativeSettings.enabledToolIDs.contains(NativeFolderTools.toolID)
                  && !settings.nativeSettings.enabledToolIDs.contains(NativeCommandTools.toolID),
                  "adding a folder turns the Files switch on and leaves Commands off")

        let switchedOn = ChatStore(nativeConfig: config, nativeTransport: ArtifactScriptTransport(), repository: try LocalChatRepository(inMemory: true),
                                   nativeEnabledToolIDs: [NativeFolderTools.toolID, NativeCommandTools.toolID],
                                   attachmentStore: NativeAttachmentStore(directory: artifacts), artifactPersistenceEnabled: false)
        switchedOn.ensureVeraThread()
        let narrowed = switchedOn.companionWorkerContext()?.localAccessNotes ?? ["missing context"]
        try check(!narrowed.contains(NativeFolderTools.filesOff) && !narrowed.contains(NativeFolderTools.commandsOff),
                  "with both switches on, handed-off work isn't told they're off just because it wasn't given those tools: \(narrowed)")

        func rulesItem(_ items: [ConversationTopBarMenuItem]) -> ConversationTopBarMenuItem? { items.first { $0.action == .rules } }
        let projectChat = store.conversations.first { $0.id == second }
        let projectChatWithFolder = store.conversations.first { $0.id == first }
        let looseChat = store.conversations.first { $0.id == outside }
        var bareChat = Conversation(id: "bare", title: "Bare", messages: [], updatedAt: Date())
        bareChat.grants = []
        for (chat, kind) in [(projectChat, "a project chat"), (projectChatWithFolder, "a project chat whose project has a folder"),
                             (looseChat, "a chat outside a project with a folder"), (bareChat, "a chat outside a project with no folder")] {
            let item = rulesItem(ConversationTopBarModel.chatMenu(chat, projects: store.projects, companionThread: false))
            try check(item?.title == "Rules for this chat", "\(kind) has Rules for this chat in its menu")
        }
        try check(rulesItem(ConversationTopBarModel.chatMenu(looseChat, projects: store.projects, companionThread: false, stricter: true))?.title
                  == "Stricter rules for this chat", "a chat with stricter rules says so in its menu")
        for paused in [false, true] {
            try check(rulesItem(ConversationTopBarModel.companionMenu(name: "Wren", profileOpen: false, paused: paused))?.title == "Rules for this chat",
                      "the companion's conversation has Rules for this chat in its menu")
        }
        store.ensureVeraThread()
        guard let companion = store.veraThreadID else { throw Failure(description: "Project folders: no companion conversation") }
        try check(store.conversations.first { $0.id == companion }?.grants.isEmpty == true,
                  "the companion's conversation has no folder here, and its menu item doesn't depend on one")
        print("  project folders OK (added in a project chat goes to the project, a second chat uses it, nested and repeated folders aren't added twice, a chat outside a project attaches its own, the tools turn on from the chat or the project sheet, every chat's menu has its rules, the companion's included)")
    }
}
