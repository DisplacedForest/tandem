import Foundation

@MainActor
enum FolderSwitchSelftest {
    struct Failure: Error, CustomStringConvertible { let description: String }

    static func check(_ value: Bool, _ message: String) throws {
        if !value { throw Failure(description: "Folder switches: " + message) }
    }

    static func run() throws {
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent("folder-switches-\(UUID().uuidString)", isDirectory: true)
        let artifacts = base.appendingPathComponent("artifacts", isDirectory: true)
        let projects = base.appendingPathComponent("projects", isDirectory: true)
        let folders = ["Picked", "Dropped", "Project picked", "Project sheet", "Project editor", "Kept"].map {
            base.appendingPathComponent($0, isDirectory: true)
        }
        for folder in [artifacts, projects] + folders { try manager.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? manager.removeItem(at: base) }
        let repository = try LocalChatRepository(inMemory: true, artifactDirectory: artifacts, projectsDirectory: projects)
        let model = NativeChatConfig(baseURL: URL(string: "https://model.example/v1")!, apiKey: nil, model: "local-model", chatTemplateKwargs: nil)
        let store = ChatStore(nativeConfig: model, nativeTransport: ArtifactScriptTransport(), repository: repository,
                              attachmentStore: NativeAttachmentStore(directory: artifacts), artifactPersistenceEnabled: false)
        let settings = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })

        func adding(_ path: String, commandsOn: Bool = false, _ add: () throws -> Void) throws {
            settings.setNativeTool(NativeFolderTools.toolID, enabled: false)
            settings.setNativeTool(NativeCommandTools.toolID, enabled: commandsOn)
            let before = store.grantConsentTick
            try add()
            try check(store.grantConsentTick != before, "\(path) counts as adding a folder")
            if store.grantConsentTick != before { settings.enableFileTools() }
            let on = settings.nativeSettings.enabledToolIDs
            try check(on.contains(NativeFolderTools.toolID), "\(path) turns the Files switch on")
            try check(on.contains(NativeCommandTools.toolID) == commandsOn,
                      commandsOn ? "\(path) leaves Commands on for someone who had it on" : "\(path) leaves the Commands switch off")
        }

        store.newConversation()
        try adding("adding a folder from the composer or the @ picker") { store.grantFolder(folders[0]) }
        try adding("dropping a folder on the composer") { store.addFiles([folders[1]]) }
        guard let garden = store.createProject(name: "Garden") else { throw Failure(description: "Folder switches: no project") }
        store.newConversation(inProject: garden.id)
        try adding("adding a folder in a project chat") { store.grantFolder(folders[2]) }
        try adding("adding a folder in the project sheet") {
            let current = store.project(garden.id)?.grants ?? []
            _ = store.saveProjectEdits(garden.id, name: "Garden", instructions: "", grants: current + [try FolderGrant.make(url: folders[3])])
        }
        try adding("adding a folder in the project editor") { store.addProjectFolder(garden.id, url: folders[4]) }
        try adding("adding a folder", commandsOn: true) { store.grantFolder(folders[5]) }
        print("  folder switches OK (every way of adding a folder turns Files on and leaves Commands as it was)")
    }
}
