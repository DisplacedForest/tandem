import Carbon.HIToolbox
import SwiftUI
import os

struct SettingsView: View {
    @EnvironmentObject var store: ChatStore
    @EnvironmentObject var config: ConfigStore
    var body: some View {
        let connected = config.veraAPIBase != nil
        TabView(selection: Binding(get: { SettingsTab.resolved(store.settingsTab, serverConnected: connected) },
                                   set: { store.settingsTab = $0 })) {
            ForEach(SettingsTab.visible(serverConnected: connected)) { tab in
                page(tab).tabItem { Label(tab.title, systemImage: tab.symbol) }.tag(tab)
            }
        }
        .frame(width: 860, height: 640)
        .onChange(of: connected) { _, now in
            store.settingsTab = SettingsTab.resolved(store.settingsTab, serverConnected: now)
        }
    }

    @ViewBuilder private func page(_ tab: SettingsTab) -> some View {
        switch tab {
        case .connection: ConnectionTab()
        case .model: ModelTab()
        case .persona: PersonaTab()
        case .memory: NativeMemorySettingsTab()
        case .knowledge: KnowledgeView()
        case .nativeTools: NativeToolsTab()
        case .rules: RulesSettingsTab()
        case .image: ImageTab()
        case .search: SearchTab()
        case .services: ServicesTab()
        case .plugins: PluginsView()
        case .identity: IdentityTab()
        case .about: AboutTab()
        }
    }
}

extension SettingsTab {
    static func visible(serverConnected: Bool) -> [SettingsTab] {
        allCases.filter { serverConnected || !($0 == .knowledge || $0 == .plugins) }
    }

    static func resolved(_ tab: SettingsTab, serverConnected: Bool) -> SettingsTab {
        visible(serverConnected: serverConnected).contains(tab) ? tab : .services
    }

    var title: String {
        switch self {
        case .connection: "Endpoints"
        case .model: "Model"
        case .persona: "Persona"
        case .memory: MemorySettingsCopy.tab
        case .knowledge: "Knowledge"
        case .nativeTools: "Tools"
        case .rules: "Rules"
        case .image: "Image"
        case .search: "Search"
        case .services: "Services"
        case .plugins: "Plugins"
        case .identity: "Identity"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .connection: "link"
        case .model: "cpu"
        case .persona: "text.quote"
        case .memory: "tray.full"
        case .knowledge: "books.vertical"
        case .nativeTools: "wrench.and.screwdriver"
        case .rules: "checklist"
        case .image: "photo"
        case .search: "magnifyingglass"
        case .services: "server.rack"
        case .plugins: "shippingbox"
        case .identity: "person"
        case .about: "info.circle"
        }
    }
}

// MARK: - Tabs

struct ConnectionTab: View {
    @EnvironmentObject var config: ConfigStore
    var body: some View {
        Form {
            Section {
                NativeEndpointEditor()
            } header: {
                HStack(spacing: 6) {
                    Text("Saved endpoints")
                    InfoTip(text: ModelSettingsCopy.endpointsTip)
                }
            }
            Section {
                Button("Resume setup guide") { config.beginOnboarding() }
            } header: {
                HStack(spacing: 6) {
                    Text("Setup guide")
                    InfoTip(text: ModelSettingsCopy.setupGuideTip)
                }
            }
            SaveSection()
        }
        .formStyle(.grouped)
    }
}

struct ModelTab: View {
    var body: some View {
        Form {
            Section("Choose a model") {
                NativeModelEditor()
            }
            Section {
                NativeCapabilityEditor()
            } header: {
                HStack(spacing: 6) {
                    Text("Capabilities")
                    InfoTip(text: ModelSettingsCopy.capabilitiesTip)
                }
            }
            Section {
                NativeVisionBridgeEditor()
            } header: {
                HStack(spacing: 6) {
                    Text("Vision bridge")
                    InfoTip(text: ModelSettingsCopy.visionBridgeTip)
                }
            }
            Section {
                NativeAdvancedControlsEditor()
            }
            SaveSection()
        }
        .formStyle(.grouped)
    }
}

struct PersonaTab: View {
    static let preferencesID = "preferences"
    @State private var preferencesFocus = 0

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                Section("Preferences") { PreferencesSettingsView(focusRequest: preferencesFocus) }
                    .id(Self.preferencesID)
                Section("Prompt library") {
                    PromptLibraryView(
                        reveal: { target in withAnimation { proxy.scrollTo(target, anchor: .top) } },
                        onEditPreferences: {
                            withAnimation { proxy.scrollTo(Self.preferencesID, anchor: .top) }
                            preferencesFocus += 1
                        })
                }
                SaveSection()
            }
            .formStyle(.grouped)
        }
    }
}

struct NativeToolsTab: View {
    var body: some View {
        Form {
            Section("Tools") { NativeToolEditor() }
            SaveSection()
        }
        .formStyle(.grouped)
    }
}

struct NativeEndpointEditor: View {
    @EnvironmentObject var config: ConfigStore
    var addsOnEntry = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if config.nativeSettings.profiles.isEmpty {
                Text(ModelSettingsCopy.noEndpoint)
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                Button("Add endpoint") { config.addNativeProfile() }
            } else {
                HStack(spacing: 10) {
                    Picker("Endpoint", selection: Binding(
                        get: { config.nativeSettings.activeProfileID ?? "" },
                        set: { config.selectProfile($0) })) {
                        ForEach(config.nativeSettings.profiles) { profile in
                            Text(profile.name).tag(profile.id)
                        }
                    }
                    Button("Add") { config.addNativeProfile() }
                }
                LabeledContent("Saved name") {
                    TextField("", text: config.activeProfileBinding(\.name),
                              prompt: Text(verbatim: ModelSettingsCopy.namePlaceholder))
                        .labelsHidden().accessibilityLabel("Saved name").textFieldStyle(.roundedBorder).frame(maxWidth: 360)
                }
                LabeledContent("Base URL") {
                    TextField("", text: config.activeProfileBinding(\.baseURL),
                              prompt: Text(verbatim: ModelSettingsCopy.baseURLPlaceholder))
                        .labelsHidden().accessibilityLabel("Base URL").textFieldStyle(.roundedBorder).autocorrectionDisabled().frame(maxWidth: 360)
                }
                LabeledContent("API key") {
                    SecureField("", text: config.apiKeyBinding(),
                                prompt: Text(verbatim: ModelSettingsCopy.optionalPlaceholder))
                        .labelsHidden().accessibilityLabel("API key").textFieldStyle(.roundedBorder).frame(maxWidth: 360)
                }
                if let error = config.credentialError {
                    Text(error).font(.system(size: 12)).foregroundStyle(.orange)
                }
                if let override = config.envOverride("model_base") {
                    Text("\(override) currently overrides this saved endpoint URL.")
                        .font(.system(size: 11)).foregroundStyle(.orange)
                }
            }
        }
        .onAppear {
            if addsOnEntry { config.addNativeProfileOnEntry() }
        }
    }
}

struct NativeModelEditor: View {
    @EnvironmentObject var config: ConfigStore
    @State private var discovery: ModelDiscoveryState = .idle

    private var profile: NativeEndpointProfile? { config.activeNativeProfile }
    private var models: [String] {
        switch discovery {
        case .models(let values): return values
        default: return profile?.discoveredModels ?? []
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let profile {
                Text("Endpoint: \(profile.name)")
                    .font(.system(size: 12, weight: .medium))
                Button(discovery == .loading ? ModelSettingsCopy.looking : "Refresh model list") { discover() }
                    .disabled(discovery == .loading)
                    .help(discovery == .idle && !models.isEmpty ? ModelSettingsCopy.savedListHelp : "")
                discoveryMessage
                if !profile.selectedModel.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Selected model").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.textSecondary)
                        Text(config.nativeResolved?.model ?? profile.selectedModel).font(.system(.body, design: .monospaced))
                        Text(config.envOverride("model").map { "\($0) selects the active model. Change that environment value to use the saved choice." }
                            ?? profile.selectionBasis?.explanation
                            ?? "Choose a model below.")
                            .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                        if !profile.discoveredModels.isEmpty,
                           !profile.discoveredModels.contains(profile.selectedModel) {
                            Text("This saved selection was not in the latest model list. It stays selected until you choose another model.")
                                .font(.system(size: 11)).foregroundStyle(.orange)
                        }
                    }
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surface).clipShape(RoundedRectangle(cornerRadius: 8))
                }
                if models.isEmpty {
                    Text("No cached models. Refresh to ask this endpoint for its model list.")
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                } else {
                    VStack(spacing: 0) {
                        ForEach(models, id: \.self) { model in
                            Button { config.selectNativeModel(model) } label: {
                                HStack {
                                    Image(systemName: profile.selectedModel == model ? "checkmark.circle.fill" : "circle")
                                    Text(model).font(.system(.body, design: .monospaced))
                                    Spacer()
                                }
                                .contentShape(Rectangle()).padding(.vertical, 7)
                            }
                            .buttonStyle(.plain)
                            if model != models.last { Divider() }
                        }
                    }
                }
            } else {
                Text(ModelSettingsCopy.endpointFirst)
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
        }
    }

    @ViewBuilder private var discoveryMessage: some View {
        if let text = ModelSettingsCopy.discoveryMessage(discovery) {
            switch discovery {
            case .idle:
                EmptyView()
            case .loading:
                HStack { ProgressView().controlSize(.small); Text(verbatim: text) }
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            case .models:
                Label(text, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12)).foregroundStyle(.green)
            case .empty:
                Label(text, systemImage: "tray")
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            case .noUsableModels:
                Label(text, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 12)).foregroundStyle(.orange)
            case .authenticationFailed:
                Label(text, systemImage: "lock.trianglebadge.exclamationmark")
                    .font(.system(size: 12)).foregroundStyle(.red)
            case .networkFailed:
                Label(text, systemImage: "network.slash")
                    .font(.system(size: 12)).foregroundStyle(.red)
            case .malformed:
                Label(text, systemImage: "doc.badge.ellipsis")
                    .font(.system(size: 12)).foregroundStyle(.red)
            case .failed:
                Label(text, systemImage: "xmark.circle.fill")
                    .font(.system(size: 12)).foregroundStyle(.red)
            }
        }
    }

    private func discover() {
        guard profile != nil else { return }
        discovery = .loading
        Task {
            do {
                let active = config.nativeDiscoveryConfiguration
                let values = try await ConnectionTest.models(base: active.baseURL, apiKey: active.apiKey)
                config.cacheDiscoveredModels(values)
                discovery = values.isEmpty ? .empty : .models(values)
                try? config.save()
            } catch {
                discovery = ModelDiscoveryState.classify(error)
            }
        }
    }
}

struct NativeCapabilityEditor: View {
    @EnvironmentObject var config: ConfigStore

    private var model: String {
        config.nativeResolved?.model
            ?? config.activeNativeProfile?.selectedModel.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? ""
    }
    private var resolution: ModelCapabilityCatalog.Resolution {
        config.nativeSettings.resolveCapabilities(model: model)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.isEmpty {
                Text(ModelSettingsCopy.chooseModel)
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            } else {
                if resolution.source == .override {
                    Button("Use defaults") { config.clearCapabilityOverride(model: model) }
                }
                Toggle("Accepts image input", isOn: capabilityBinding(\.acceptsImages))
                if resolution.profile.acceptsImages {
                    Stepper(
                        "Images per request: \(resolution.profile.maxImagesPerRequest)",
                        value: Binding(
                            get: { resolution.profile.maxImagesPerRequest },
                            set: { value in
                                config.updateCapability(model: model) { $0.maxImagesPerRequest = value }
                            }),
                        in: 1...16)
                }
                Toggle(ModelSettingsCopy.usesTools, isOn: capabilityBinding(\.supportsTools))
                Toggle("Supports streaming replies", isOn: capabilityBinding(\.supportsStreaming))
                Toggle("Supports reasoning controls", isOn: capabilityBinding(\.supportsReasoning))
            }
        }
    }

    private func capabilityBinding(_ keyPath: WritableKeyPath<ModelCapabilityProfile, Bool>) -> Binding<Bool> {
        Binding(
            get: { resolution.profile[keyPath: keyPath] },
            set: { value in
                config.updateCapability(model: model) { profile in
                    profile[keyPath: keyPath] = value
                    if keyPath == \.acceptsImages, value, profile.maxImagesPerRequest < 1 {
                        profile.maxImagesPerRequest = ModelCapabilityProfile.vision.maxImagesPerRequest
                    }
                }
            })
    }
}

struct NativeVisionBridgeEditor: View {
    @EnvironmentObject var config: ConfigStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LabeledContent("Base URL") {
                TextField("", text: config.visionBridgeBinding(\.baseURL),
                          prompt: Text(verbatim: ModelSettingsCopy.visionBaseURLPlaceholder))
                    .labelsHidden().accessibilityLabel("Base URL").textFieldStyle(.roundedBorder).autocorrectionDisabled().frame(maxWidth: 360)
            }
            LabeledContent("Model") {
                TextField("", text: config.visionBridgeBinding(\.model),
                          prompt: Text(verbatim: ModelSettingsCopy.visionModelPlaceholder))
                    .labelsHidden().accessibilityLabel("Model").textFieldStyle(.roundedBorder).autocorrectionDisabled().frame(maxWidth: 360)
            }
            LabeledContent("API key") {
                SecureField("", text: $config.visionBridgeAPIKey,
                            prompt: Text(verbatim: ModelSettingsCopy.optionalPlaceholder))
                    .labelsHidden().accessibilityLabel("API key").textFieldStyle(.roundedBorder).frame(maxWidth: 360)
            }
            if let error = config.credentialError {
                Text(error).font(.system(size: 12)).foregroundStyle(.orange)
            }
            if config.nativeSettings.visionBridge.isConfigured {
                Label("The bridge is configured. Unsupported attachments are described here, with disclosure on every bridged turn.",
                      systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12)).foregroundStyle(.green)
            }
        }
    }
}

enum ModelSettingsCopy {
    static let endpointsTip = "API keys are kept in your Mac keychain. The address is the one your model server gives for its OpenAI-compatible API, usually ending in /v1."
    static let capabilitiesTip = "These describe what the chosen model can do. Tandem doesn't check them for you."
    static let visionBridgeTip = "If the chosen model can't read images, Tandem can send them to a second model that can and pass its description along. Without one, Tandem asks before sending a message without its attachment."
    static let setupGuideTip = "You can run the guide again at any time. Your saved endpoints, prompt, tools and chat history stay in place."
    static let setupNote = "API keys are saved in your Mac keychain. Use the OpenAI-compatible API root ending in /v1."
    static let namePlaceholder = "Home model server"
    static let baseURLPlaceholder = "https://model-host.example/v1"
    static let visionBaseURLPlaceholder = "https://vision-host.example/v1"
    static let visionModelPlaceholder = "Model name"
    static let optionalPlaceholder = "Optional"
    static let savedWithoutModel = "Saved. Add a model server and choose a model to start chatting."
    static let savedListHelp = "This is the list from the last time it loaded."
    static let loading = "Loading models…"
    static let noEndpoint = "Add a model server to begin."
    static let endpointFirst = "Add a model server first."
    static let chooseModel = "Choose a model to see what it can do."
    static let looking = "Looking for models…"
    static let usesTools = "Can use tools"
    static let empty = "The endpoint returned an empty model list. Check the server, then retry."
    static let noUsableModels = "The server listed models, but none of them can be used."
    static let authenticationFailed = "Authentication failed. Check the API key, save it, then retry."
    static let networkFailed = "Tandem could not reach the endpoint. Check its URL and network connection, then retry."
    static let malformed = "The endpoint returned a model response Tandem could not read."

    static var fixedStrings: [String] {
        [endpointsTip, capabilitiesTip, visionBridgeTip, setupGuideTip, setupNote, namePlaceholder, baseURLPlaceholder, visionBaseURLPlaceholder,
         visionModelPlaceholder, optionalPlaceholder, savedWithoutModel, savedListHelp, loading, noEndpoint, endpointFirst,
         chooseModel, looking, usesTools, empty, noUsableModels,
         authenticationFailed, networkFailed, malformed]
    }

    static func loaded(_ count: Int) -> String {
        "Loaded \(count) model\(count == 1 ? "" : "s")"
    }

    static func discoveryMessage(_ state: ModelDiscoveryState) -> String? {
        switch state {
        case .idle: return nil
        case .loading: return loading
        case .models(let values): return loaded(values.count)
        case .empty: return empty
        case .noUsableModels: return noUsableModels
        case .authenticationFailed: return authenticationFailed
        case .networkFailed: return networkFailed
        case .malformed: return malformed
        case .failed(let message): return message
        }
    }
}

enum SettingsToolsCopy {
    static let empty = "No tools are available."
    static let services = "Connected services are managed under Integrations."
    static let openIntegrations = "Open Integrations"
    static let openSearch = "Open Search"
    static let openImage = "Open Image"

    static var fixedStrings: [String] {
        [empty, services, openIntegrations, openSearch, openImage]
    }

    static let fieldTypes = "string, boolean, integer or number"

    static func failureLine(_ failure: NativeToolDeclarationFailure) -> String {
        failureLine(file: failure.file, problem: failure.problem)
    }

    static func failureLine(file: String, problem: NativeToolDeclarationProblem) -> String {
        "\((file as NSString).lastPathComponent) wasn't loaded. " + fix(problem)
    }

    static func fix(_ problem: NativeToolDeclarationProblem) -> String {
        switch problem {
        case .unreadable: return "Tandem couldn't open it. Check that the file can be read, then save it again."
        case .notJSON: return "Tandem couldn't read what's in it. Check its brackets, commas and quotes, then save."
        case .missing(let key): return "It needs a \"\(key)\". Add one and save."
        case .badName: return "The name can only use plain letters, numbers and _, and must start with a letter. Rename it and save."
        case .badParameters: return "Its \"parameters\" must say \"type\": \"object\" and list its fields under \"properties\". Fix it and save."
        case .badField(let field): return "The field \"\(field)\" needs a \"type\" of \(fieldTypes). Fix it and save."
        case .unsupportedType(let field, let type): return "The field \"\(field)\" is \"\(type)\", which Tandem can't check. Use \(fieldTypes), then save."
        case .unsupportedKeyword(let keyword): return "It uses \"\(keyword)\", which Tandem can't check. Remove it and save."
        case .badValue(let field, let keyword): return "The \"\(keyword)\" on the field \"\(field)\" isn't a value Tandem can use. Fix it and save."
        case .badRequired: return "Its \"required\" must list only fields that are under \"properties\". Fix it and save."
        case .repeatedRequired: return "A field is listed twice as required. Remove the repeat and save."
        case .badEndpoint: return "Its \"endpoint\" must be an http or https address, or a path on your Tandem server. Fix it and save."
        case .badMethod: return "Its \"method\" must be \"GET\" or \"POST\". Fix it and save."
        case .badConfirmation: return "Its \"confirmation\" must be \"none\" or \"required\". Fix it and save."
        case .badTimeout: return "Its \"timeout_s\" must be a number from 1 to 300. Fix it and save."
        case .badEnabled: return "Its \"enabled\" must be true or false. Fix it and save."
        case .badJSONFields: return "Its \"json_fields\" must map each text field to its own request field, and only works with \"POST\". Fix it and save."
        case .badSendsTo: return "Its \"sends_to\" must list text fields once each, and only works with \"POST\". Fix it and save."
        case .duplicateName(let name): return "Another file already uses the name \"\(name)\". Rename one of them and save."
        case .reservedName(let name): return "The name \"\(name)\" belongs to a tool built into Tandem. Rename it and save."
        case .other: return "Check the file and save it again."
        }
    }

    static func tab(for toolID: String) -> SettingsTab? {
        switch toolID {
        case NativeWebTools.searchToolID: return .search
        case NativeImageTools.toolID: return .image
        default: return nil
        }
    }

    static func buttonTitle(for toolID: String) -> String? {
        switch tab(for: toolID) {
        case .search: return openSearch
        case .image: return openImage
        default: return nil
        }
    }

    static func listed(
        declarations: [NativeToolDeclaration], serverConnected: Bool,
        imageConfigured: Bool, searchConfigured: Bool
    ) -> [NativeChatToolDescriptor] {
        let hidden = Set(declarations.filter { $0.needsAPIBase && !serverConnected }.map(\.id))
        return NativeChatToolCatalog.tools(
            veraAPIConfigured: serverConnected, imageConfigured: imageConfigured,
            searchConfigured: searchConfigured, declarations: declarations)
            .filter { !hidden.contains($0.id) }
    }
}

struct NativeToolEditor: View {
    @EnvironmentObject var config: ConfigStore
    @EnvironmentObject var store: ChatStore

    private var catalog: [NativeChatToolDescriptor] {
        SettingsToolsCopy.listed(
            declarations: config.capabilityTools.declarations,
            serverConnected: config.veraAPIBase != nil,
            imageConfigured: config.imageBase != nil,
            searchConfigured: config.searchBase != nil)
    }
    private var failures: [NativeToolDeclarationFailure] { config.capabilityTools.failures }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if catalog.isEmpty {
                Label(SettingsToolsCopy.empty, systemImage: "wrench.and.screwdriver")
                    .font(.system(size: 12, weight: .medium))
            }
            ForEach(catalog) { tool in
                if tool.available {
                    Toggle(isOn: Binding(
                        get: { config.nativeSettings.enabledToolIDs.contains(tool.id) },
                        set: { config.setNativeTool(tool.id, enabled: $0) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tool.name)
                            if !tool.summary.isEmpty {
                                Text(tool.summary).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                            }
                        }
                    }
                    if config.nativeSettings.enabledToolIDs.contains(tool.id), let access = store.toolAccess(tool.id) {
                        NativeToolAccessRow(access: access)
                    }
                } else {
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tool.name)
                            Text(tool.setup).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                        }
                        Spacer()
                        if let tab = SettingsToolsCopy.tab(for: tool.id), let title = SettingsToolsCopy.buttonTitle(for: tool.id) {
                            Button(title) { store.settingsTab = tab }
                        }
                    }
                }
            }
            ForEach(failures) { failure in
                Text(SettingsToolsCopy.failureLine(failure))
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            }
            HStack(spacing: 10) {
                Text(SettingsToolsCopy.services)
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                Button(SettingsToolsCopy.openIntegrations) {
                    store.section = .integrations
                    NSApp.keyWindow?.performClose(nil)
                }
            }
        }
    }
}

enum MemorySettingsCopy {
    static let tab = "Memory"
    static let useMemory = "Use memory in chats"
    static let useMemoryTip = "Memory is kept on this Mac. Only items you've approved are used, and anything suggested waits for you to review it."
    static let searchPastChats = "Search past chats"
    static let searchPastChatsTip = "Lets Tandem look through finished chats on this Mac to suggest things to remember. Chats aren't copied into memory."
    static let suggest = "Suggest memories from finished chats"
    static let suggestTip = "Suggestions show up on the Memory page for you to review. Nothing is remembered until you accept it."
    static let sensitive = "Sensitive information"
    static let endpointTip = "The OpenAI-compatible endpoint that serves your embeddings, extraction and rerank models. Switching chat profiles never changes it."
    static let test = "Test memory endpoint"
    static let baseURL = "Base URL"
    static let apiKey = "API key"
    static let optional = "Optional"
    static let addressExample = "http://my-memory-host:11434/v1"
    static let notSaved = "This change applies now, but it couldn't be saved for the next launch."
    static let scanNeedsSwitch = "Turn on Search past chats in Settings to scan."
    static let statusPrefix = "Memory endpoint status"
    static let needsAddress = "Enter an HTTP or HTTPS memory endpoint ending in /v1."
    static let noModels = "Reachable, but it lists no models."

    static func found(_ count: Int) -> String {
        "Found \(count) model\(count == 1 ? "" : "s")."
    }
    static let models = "Memory models"
    static let modelsTip = "Suggesting memories and finding them by meaning send the current message and your saved memories to the memory endpoint above, never to the chat endpoint."
    static let embeddings = "Embeddings model"
    static let embeddingsTip = "Optional. Lets memory be found by meaning, not only by matching words. Without one, memory is searched by words on this Mac."
    static let extraction = "Extraction model"
    static let extractionTip = "Needed for suggestions. It reads a finished chat, or what you type on the Memory page, and drafts memories for you to review."
    static let rerank = "Rerank model"
    static let rerankTip = "Optional. Puts the most relevant memories first."
    static let scope = "Recall scope"
    static let bank = "Memory bank"
    static let banks = [("all", "All banks"), ("personal", "Personal"), ("work", "Work"), ("family", "Family"), ("projects", "Projects")]
    static let local = "Local memory"
    static let endpoint = "Memory endpoint"
    static let save = "Save"
    static let saved = "Saved"

    static var fixed: [String] {
        [tab, useMemory, useMemoryTip, searchPastChats, searchPastChatsTip, suggest, suggestTip, sensitive, endpointTip, test, modelsTip,
         embeddings, embeddingsTip, extraction, extractionTip, rerank, rerankTip, bank, save, saved, local, endpoint, models, scope,
         baseURL, apiKey, optional, addressExample, notSaved, scanNeedsSwitch, statusPrefix, needsAddress, noModels, found(1), found(3)]
            + banks.map(\.1)
    }
}

struct MemoryEndpointEditor: View {
    @EnvironmentObject var config: ConfigStore
    @EnvironmentObject var store: ChatStore
    @State private var testing = false
    @State private var testResult: String?

    var body: some View {
        HStack(spacing: 6) {
            TextField(MemorySettingsCopy.baseURL, text: config.memoryEndpointBinding(\.baseURL), prompt: Text(MemorySettingsCopy.addressExample))
                .autocorrectionDisabled()
            if let env = config.memoryEndpointEnvironmentOverride {
                InfoTip(text: "Set by \(env) in the environment. The environment value wins; change it there.")
            } else {
                InfoTip(text: MemorySettingsCopy.endpointTip)
            }
        }
        SecureField(MemorySettingsCopy.apiKey, text: $config.memoryEndpointAPIKey, prompt: Text(MemorySettingsCopy.optional))
        if let credentialError = config.credentialError {
            Text(credentialError).font(.system(size: 11)).foregroundStyle(.orange)
        }
        HStack(spacing: 10) {
            Button(MemorySettingsCopy.test) { test() }.disabled(testing)
            if testing { ProgressView().controlSize(.small) }
            if let testResult {
                Text(testResult).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 0)
        }
        Text(statusLine)
            .font(.system(size: 11))
            .foregroundStyle(statusColor)
            .accessibilityLabel("\(MemorySettingsCopy.statusPrefix): \(statusLine)")
            .task { await store.probeMemoryEndpoint() }
        if let progress = store.memoryIndexingProgress {
            HStack(spacing: 8) {
                ProgressView(value: Double(progress.completed), total: Double(max(progress.total, 1)))
                    .progressViewStyle(.linear).frame(width: 160)
                Text(progress.label).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            }
        }
    }

    private var statusLine: String {
        if !config.nativeSettings.memoryEndpoint.isConfigured && config.memoryEndpointEnvironmentOverride == nil {
            return NativeMemoryEndpointStatus.notConfigured.label
        }
        return store.memoryEndpointStatus.label
    }

    private var statusColor: Color {
        switch store.memoryEndpointStatus {
        case .unreachable: .orange
        case .connected: .green
        default: Theme.textSecondary
        }
    }

    private func test() {
        testing = true
        testResult = nil
        Task {
            defer { testing = false }
            config.loadMemoryCredentialIfNeeded(retry: true)
            guard let resolved = config.memoryEndpointResolved else {
                testResult = MemorySettingsCopy.needsAddress
                return
            }
            do {
                let models = try await ConnectionTest.models(base: resolved.baseURL.absoluteString, apiKey: resolved.apiKey ?? "")
                config.cacheMemoryModels(models)
                try config.save()
                store.updateNativeMemory(settings: config.nativeSettings.memory, service: config.nativeMemoryService)
                _ = await store.probeMemoryEndpoint()
                testResult = models.isEmpty ? MemorySettingsCopy.noModels : MemorySettingsCopy.found(models.count)
            } catch {
                testResult = error.localizedDescription
                _ = await store.probeMemoryEndpoint()
            }
        }
    }
}

struct NativeMemorySettingsTab: View {
    @EnvironmentObject var config: ConfigStore
    @EnvironmentObject var store: ChatStore
    @State private var saved = false

    private func live<Value>(_ keyPath: WritableKeyPath<NativeMemorySettings, Value>) -> Binding<Value> {
        let binding = config.liveMemoryBinding(keyPath, store: store)
        return Binding(get: { binding.wrappedValue }, set: { value in
            saved = false
            binding.wrappedValue = value
        })
    }

    private func tipped(_ title: String, _ tip: String) -> some View {
        HStack(spacing: 6) {
            Text(title)
            InfoTip(text: tip)
        }
    }

    var body: some View {
        Form {
            Section(MemorySettingsCopy.local) {
                if let notice = store.memorySettingsNotice {
                    Label(notice, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
                Toggle(isOn: live(\.enabled)) { tipped(MemorySettingsCopy.useMemory, MemorySettingsCopy.useMemoryTip) }
                Toggle(isOn: live(\.searchPastChats)) { tipped(MemorySettingsCopy.searchPastChats, MemorySettingsCopy.searchPastChatsTip) }
                Toggle(isOn: live(\.generateFromChats)) { tipped(MemorySettingsCopy.suggest, MemorySettingsCopy.suggestTip) }
                Picker(selection: live(\.sensitiveHandling)) {
                    ForEach(NativeMemorySensitiveHandling.allCases, id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                } label: {
                    tipped(MemorySettingsCopy.sensitive, config.nativeSettings.memory.sensitiveHandling.caption)
                }
            }
            Section(MemorySettingsCopy.endpoint) {
                MemoryEndpointEditor()
            }
            Section {
                DiscoveredModelPicker(title: MemorySettingsCopy.embeddings,
                                      models: config.nativeSettings.memoryEndpoint.discoveredModels,
                                      selection: config.memoryStringBinding(\.embeddingsModel), tip: MemorySettingsCopy.embeddingsTip)
                if let status = store.memoryVectorStatus, !status.model.isEmpty {
                    Label(status.label, systemImage: status.complete ? "checkmark.circle" : "arrow.triangle.2.circlepath")
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
                DiscoveredModelPicker(title: MemorySettingsCopy.extraction,
                                      models: config.nativeSettings.memoryEndpoint.discoveredModels,
                                      selection: config.memoryStringBinding(\.extractionModel), tip: MemorySettingsCopy.extractionTip)
                DiscoveredModelPicker(title: MemorySettingsCopy.rerank,
                                      models: config.nativeSettings.memoryEndpoint.discoveredModels,
                                      selection: config.memoryEndpointBinding(\.rerankModel), tip: MemorySettingsCopy.rerankTip)
            } header: {
                tipped(MemorySettingsCopy.models, MemorySettingsCopy.modelsTip)
            }
            Section(MemorySettingsCopy.scope) {
                Picker(MemorySettingsCopy.bank, selection: config.memoryStringBinding(\.bankScope)) {
                    ForEach(MemorySettingsCopy.banks, id: \.0) { bank in
                        Text(bank.1).tag(bank.0)
                    }
                }
            }
            Section {
                HStack {
                    Text(saved ? MemorySettingsCopy.saved : (store.memoryIndexingProgress?.label ?? store.memoryServiceState.label))
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Button(MemorySettingsCopy.save) {
                        do {
                            try config.save()
                            store.updateNativeMemory(
                                settings: config.nativeSettings.memory,
                                service: config.nativeMemoryService)
                            store.memorySettingsNotice = nil
                            saved = true
                        } catch {
                            saved = false
                        }
                    }
                    .keyboardShortcut("s", modifiers: .command)
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct ImageTab: View {
    @EnvironmentObject var config: ConfigStore
    @EnvironmentObject var store: ChatStore
    @State private var status: String?

    var body: some View {
        Form {
            Section("Image generation") {
                ConfigField(label: "ComfyUI URL", key: NativeImageTools.configKey, placeholder: "http://my-comfyui-host:8188",
                            tip: "The ComfyUI server that renders images. Leave it empty to turn image generation off.")
                InlineTest(title: "Test ComfyUI") {
                    try await ConnectionTest.http(base: config[NativeImageTools.configKey], path: "system_stats", label: "ComfyUI")
                }
                Text("Images render with the Qwen Image 2.1 graph that ships with the app. The server needs that model's diffusion, text encoder and VAE files installed.")
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
            Section {
                HStack(spacing: 10) {
                    if let status {
                        Text(status).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    Button("Save") { save() }.keyboardShortcut("s", modifiers: .command)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func save() {
        let configured = NativeImageTools.base(from: config[NativeImageTools.configKey]) != nil
        if configured, !config.nativeSettings.enabledToolIDs.contains(NativeImageTools.toolID) {
            config.setNativeTool(NativeImageTools.toolID, enabled: true)
        }
        do { try config.save() } catch {
            status = ServicesSettingsCopy.saveFailure(error)
            return
        }
        store.updateNativeToolConsent(config.nativeSettings.enabledToolIDs)
        status = configured ? "Saved. Ask for an image in any chat." : "Saved. Image generation is off."
    }
}

struct SearchTab: View {
    static let savedOn = "Saved. Ask to search the web or start research in any chat."
    static let pagesNote = "Searches run from this Mac against your own search server. Research also reads the pages it finds."

    @EnvironmentObject var config: ConfigStore
    @EnvironmentObject var store: ChatStore
    @State private var status: String?

    init(status: String? = nil) {
        _status = State(initialValue: status)
    }

    var body: some View {
        Form {
            Section("Web search") {
                ConfigField(label: "SearXNG URL", key: NativeWebSearch.configKey, placeholder: "http://my-search-host:8088",
                            tip: "The SearXNG instance that answers web searches. Leave it empty to turn web search and research off.")
                InlineTest(title: "Test search") {
                    try await ConnectionTest.search(base: config[NativeWebSearch.configKey])
                }
                Text(Self.pagesNote)
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
            Section {
                HStack(spacing: 10) {
                    if let status {
                        Text(status).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    Button("Save") { save() }.keyboardShortcut("s", modifiers: .command)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func save() {
        let configured = NativeWebSearch.base(from: config[NativeWebSearch.configKey]) != nil
        if configured {
            for id in [NativeWebTools.searchToolID, NativeWebTools.fetchToolID, NativeWebTools.researchToolID]
                where !config.nativeSettings.enabledToolIDs.contains(id) {
                config.setNativeTool(id, enabled: true)
            }
        }
        do { try config.save() } catch {
            status = ServicesSettingsCopy.saveFailure(error)
            return
        }
        store.updateNativeToolConsent(config.nativeSettings.enabledToolIDs)
        status = configured ? Self.savedOn : "Saved. Web search is off."
    }
}

struct ServicesTab: View {
    var body: some View {
        Form {
            EngineSection()
            SaveSection()
        }
        .formStyle(.grouped)
    }
}

enum ServicesSettingsCopy {
    static let section = "Engine"
    static let runs = "Runs"
    static let remote = "Remote URL"
    static let onThisMac = "On this Mac"
    static let offMode = "Off"
    static let baseURL = "Base URL"
    static let baseURLExample = "http://my-api-host:8089"
    static let server = "your Tandem server"
    static let test = "Test your Tandem server"
    static let off = "Your Tandem server is turned off. Pulse, veins and the ambient features stay unset until it's on."
    static let version = "Version"
    static let notInstalled = "Not installed"
    static let status = "Status"
    static let running = "Running"
    static let stopped = "Stopped"
    static let data = "Data"
    static let log = "Log"
    static let showInFinder = "Show in Finder"
    static let port = "Port"
    static let portExample = "8089"
    static let portTip = "The loopback port the engine binds. Change it only if 8089 is taken."
    static let start = "Start"
    static let starting = "Starting\u{2026}"
    static let stop = "Stop"
    static let address = "Address"
    static let finding = "Finding the release\u{2026}"
    static let downloading = "Downloading\u{2026}"
    static let verifying = "Verifying checksum\u{2026}"
    static let installing = "Installing\u{2026}"
    static let launching = "Starting the engine\u{2026}"
    static let removeFiles = "Remove engine files"
    static let deleteData = "Delete data"
    static let deleteQuestion = "Delete the engine's data directory?"
    static let deleteWarning = "This permanently removes Tandem's data on this Mac (Pulse history, memory, veins). This can't be undone."
    static let cancel = "Cancel"
    static let startFailed = EngineFailure.startFailed
    static let stopFailed = EngineFailure.stopFailed
    static let removeFailed = EngineFailure.removeFailed
    static let deleteFailed = EngineFailure.deleteFailed
    static let saveFailed = "Tandem couldn't save your settings. Check that its settings folder can be changed."

    static func saveFailure(_ error: Error) -> String {
        Logger(subsystem: Bundle.main.bundleIdentifier ?? "app", category: "settings").error("\(error.localizedDescription, privacy: .public)")
        return saveFailed
    }

    static var fixed: [String] {
        [section, runs, remote, onThisMac, offMode, baseURL, baseURLExample, server, test, off, version, notInstalled, status, running, stopped,
         data, log, showInFinder, port, portExample, portTip, start, starting, stop, address, finding, downloading, verifying, installing,
         launching, removeFiles, deleteData, deleteQuestion, deleteWarning, cancel, startFailed, stopFailed, removeFailed,
         deleteFailed, saveFailed]
    }
}

struct EngineSection: View {
    @EnvironmentObject var config: ConfigStore
    @EnvironmentObject var engine: EngineManager

    private var mode: EngineMode {
        if let m = EngineMode(rawValue: config["engine_mode"]) { return m }
        return config["vera_api_base"].isEmpty ? .off : .remote
    }

    private var modeBinding: Binding<EngineMode> {
        Binding(get: { mode }, set: { new in
            Task {
                await engine.apply(mode: new)
                config["engine_mode"] = engine.currentMode.rawValue
            }
        })
    }

    var body: some View {
        Section(ServicesSettingsCopy.section) {
            Picker(ServicesSettingsCopy.runs, selection: modeBinding) {
                Text(ServicesSettingsCopy.remote).tag(EngineMode.remote)
                Text(ServicesSettingsCopy.onThisMac).tag(EngineMode.local)
                Text(ServicesSettingsCopy.offMode).tag(EngineMode.off)
            }
            .pickerStyle(.segmented)

            switch mode {
            case .remote: remoteBody
            case .local: localBody
            case .off: offBody
            }
            if mode != .local, let message = phaseMessage {
                HStack {
                    if engine.busy { ProgressView().controlSize(.small) }
                    Text(message).font(.system(size: 12)).foregroundStyle(phaseColor)
                }
            }
        }
    }

    private var remoteBody: some View {
        Group {
            ConfigField(label: ServicesSettingsCopy.baseURL, key: "vera_api_base", placeholder: ServicesSettingsCopy.baseURLExample)
            InlineTest(title: ServicesSettingsCopy.test) {
                try await ConnectionTest.http(base: config["vera_api_base"],
                                              path: "health/services", label: ServicesSettingsCopy.server)
            }
        }
    }

    private var offBody: some View {
        Text(ServicesSettingsCopy.off)
            .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
    }

    @ViewBuilder private var localBody: some View {
        LabeledContent(ServicesSettingsCopy.version, value: engine.installedVersion ?? ServicesSettingsCopy.notInstalled)
        LabeledContent(ServicesSettingsCopy.status, value: engine.running ? ServicesSettingsCopy.running : ServicesSettingsCopy.stopped)
        LabeledContent(ServicesSettingsCopy.address) {
            Text(verbatim: EngineSection.localAddress(port: engine.port)).textSelection(.enabled)
        }
        HStack(spacing: 6) {
            TextField(ServicesSettingsCopy.port, text: config.binding("engine_port"), prompt: Text(ServicesSettingsCopy.portExample))
                .autocorrectionDisabled().frame(width: 120)
            InfoTip(text: ServicesSettingsCopy.portTip)
            Spacer(minLength: 0)
        }
        HStack(spacing: 10) {
            if engine.running {
                Button(ServicesSettingsCopy.stop) { Task { await engine.stopEngine() } }.disabled(engine.busy)
            } else {
                Button(engine.busy ? ServicesSettingsCopy.starting : ServicesSettingsCopy.start) { Task { await engine.startEngine() } }
                    .disabled(engine.busy)
            }
            if engine.busy { ProgressView().controlSize(.small) }
            if let msg = phaseMessage {
                Text(msg).font(.system(size: 12)).foregroundStyle(phaseColor)
            }
            Spacer(minLength: 0)
        }
        if let detail = engine.runDetail {
            Label(detail, systemImage: "exclamationmark.triangle")
                .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
        }
        LabeledContent(ServicesSettingsCopy.data) {
            Button(ServicesSettingsCopy.showInFinder) { EngineSection.reveal(engine.dataURL) }
        }
        LabeledContent(ServicesSettingsCopy.log) {
            Button(ServicesSettingsCopy.showInFinder) { EngineSection.reveal(engine.logURL) }
        }
        MaintenanceControls()
    }

    static func localAddress(port: Int) -> String {
        "http://127.0.0.1:" + String(port)
    }

    static func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([nearestExisting(url) { FileManager.default.fileExists(atPath: $0) }])
    }

    static func nearestExisting(_ url: URL, exists: (String) -> Bool) -> URL {
        var current = url.standardizedFileURL
        while !exists(current.path) {
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent.path == current.path || current.path == "/" { return current }
            current = parent
        }
        return current
    }

    private var phaseMessage: String? {
        switch engine.phase {
        case .idle, .healthy: return nil
        case .resolving: return ServicesSettingsCopy.finding
        case .downloading: return ServicesSettingsCopy.downloading
        case .verifying: return ServicesSettingsCopy.verifying
        case .unpacking: return ServicesSettingsCopy.installing
        case .launching: return ServicesSettingsCopy.launching
        case .failed(let m): return m
        }
    }

    private var phaseColor: Color {
        if case .failed = engine.phase { return .red }
        return Theme.textSecondary
    }
}

private struct MaintenanceControls: View {
    @EnvironmentObject var engine: EngineManager
    @State private var confirmDelete = false

    var body: some View {
        HStack(spacing: 10) {
            Button(ServicesSettingsCopy.removeFiles) { engine.removeEngineFiles() }.disabled(engine.busy)
            Button(ServicesSettingsCopy.deleteData, role: .destructive) { confirmDelete = true }
            Spacer(minLength: 0)
        }
        .confirmationDialog(ServicesSettingsCopy.deleteQuestion, isPresented: $confirmDelete) {
            Button(ServicesSettingsCopy.deleteData, role: .destructive) { engine.deleteData() }
            Button(ServicesSettingsCopy.cancel, role: .cancel) {}
        } message: {
            Text(ServicesSettingsCopy.deleteWarning)
        }
    }
}

enum IdentitySettingsCopy {
    static let section = "Identity"
    static let companionName = "Companion's name"
    static let namePlaceholder = "Name"
    static let companionNameTip = "What your companion is called in chat and in the work it does for you."
    static let yourName = "Your name"
    static let yourNamePlaceholder = "What your companion calls you"
    static let yourNameTip = "Drives the greeting and the sidebar chip. Leave empty for a nameless greeting."
    static let companion = "Companion"
    static let changeAppearance = "Change appearance"
    static let appearance = "Appearance"
    static let system = "System"
    static let light = "Light"
    static let dark = "Dark"
    static let menuBar = "Menu bar"
    static let keepRunning = "Keep running in the menu bar"
    static let keepRunningTip = "Closing the window leaves Tandem in the menu bar so scheduled work keeps running. It turns on by itself once you create a schedule."
    static let quickAsk = "Quick ask"
    static let shortcut = "Shortcut"
    static let resetShortcut = "Reset to default"

    static var fixed: [String] {
        [section, companionName, namePlaceholder, companionNameTip, yourName, yourNamePlaceholder, yourNameTip, companion, changeAppearance,
         appearance, system, light, dark, menuBar, keepRunning, keepRunningTip, quickAsk, shortcut, resetShortcut]
    }
}

struct IdentityTab: View {
    @EnvironmentObject var config: ConfigStore
    @EnvironmentObject var store: ChatStore
    @State private var changingAppearance = false
    @EnvironmentObject var companion: CompanionCoordinator
    var body: some View {
        Form {
            Section(IdentitySettingsCopy.section) {
                ConfigField(label: IdentitySettingsCopy.companionName, key: "assistant_name", placeholder: IdentitySettingsCopy.namePlaceholder,
                            tip: IdentitySettingsCopy.companionNameTip)
                ConfigField(label: IdentitySettingsCopy.yourName, key: "owner_name", placeholder: IdentitySettingsCopy.yourNamePlaceholder,
                            tip: IdentitySettingsCopy.yourNameTip)
            }
            Section(IdentitySettingsCopy.companion) {
                HStack(spacing: 14) {
                    CompanionAvatar(size: 36)
                    Text("\(config.companionAppearance.shape.displayName) in \(config.companionAppearance.color.displayName)")
                    Spacer()
                    Button(IdentitySettingsCopy.changeAppearance) { changingAppearance = true }
                }
            }
            Section(IdentitySettingsCopy.appearance) {
                Picker(IdentitySettingsCopy.appearance, selection: config.binding("appearance")) {
                    Text(IdentitySettingsCopy.system).tag("")
                    Text(IdentitySettingsCopy.light).tag("light")
                    Text(IdentitySettingsCopy.dark).tag("dark")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel(IdentitySettingsCopy.appearance)
            }
            Section(IdentitySettingsCopy.menuBar) {
                Toggle(IdentitySettingsCopy.keepRunning, isOn: Binding(
                    get: { store.keepsRunningInMenuBar },
                    set: { value in
                        config.setMenuBarKeepRunning(value)
                        store.menuBarPreference = value
                        try? config.save()
                    }))
                .help(IdentitySettingsCopy.keepRunningTip)
            }
            Section(IdentitySettingsCopy.quickAsk) {
                LabeledContent(IdentitySettingsCopy.shortcut) {
                    HStack(spacing: 10) {
                        CompanionShortcutRecorder()
                        Button(IdentitySettingsCopy.resetShortcut) { apply(nil) }
                            .disabled(config.companionShortcut == .default)
                    }
                }
                if let problem = config.companionShortcutProblem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
            }
            SaveSection()
        }
        .formStyle(.grouped)
        .sheet(isPresented: $changingAppearance) {
            CompanionAppearancePicker(config: config, store: ConfigCompanionAppearanceStore(config: config), chat: store)
        }
    }

    private func apply(_ shortcut: CompanionShortcut?) {
        companion.apply(shortcut)
    }
}

struct CompanionShortcutRecorder: View {
    @EnvironmentObject var config: ConfigStore
    @EnvironmentObject var companion: CompanionCoordinator
    @State private var recording = false
    @State private var rejected = false
    @State private var monitor: Any?
    @State private var resignObserver: NSObjectProtocol?
    @State private var host = RecorderWindowBox()

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Button(action: toggle) {
                Text(recording ? "Press a shortcut" : config.companionShortcut.symbols)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(recording ? Theme.accent : Theme.textPrimary)
                    .frame(minWidth: 96)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(Theme.surface))
                    .overlay(Capsule().strokeBorder(recording ? Theme.accent : Theme.hairline, lineWidth: 1))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Press it from any app to open a small message box over the companion thread. Escape hides it.")
            .accessibilityLabel("Quick ask shortcut")
            .accessibilityValue(recording ? "Press a shortcut" : config.companionShortcut.displayName)
            .accessibilityHint("Click, then press the keys you want.")
            if recording && rejected {
                Text("Use at least one of Control, Option or Command with a key.")
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            }
        }
        .background(WorkflowCanvasWindowReader { [host] window in host.window = window })
        .onDisappear(perform: stop)
    }

    private func toggle() {
        recording ? stop() : start()
    }

    private func start() {
        stop()
        guard let window = host.window ?? NSApp.keyWindow else { return }
        host.window = window
        recording = true
        rejected = false
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main
        ) { _ in
            MainActor.assumeIsolated { stop() }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window] event in
            guard let window, event.window === window else { return event }
            if event.keyCode == UInt16(kVK_Escape) && event.modifierFlags.intersection([.control, .option, .shift, .command]).isEmpty {
                stop()
                return nil
            }
            guard let shortcut = CompanionShortcut(event: event) else {
                rejected = true
                return nil
            }
            companion.apply(shortcut)
            stop()
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        recording = false
        rejected = false
    }
}

@MainActor
private final class RecorderWindowBox {
    weak var window: NSWindow?
}

enum AboutSettingsCopy {
    static let app = "Tandem"
    static let appRow = "App"
    static let versions = "Versions"
    static let server = "Tandem server"
    static let unavailable = "N/A"
    static let versionsDiffer = "App and server minor versions differ. Update the older side when convenient."
    static let updates = "Updates"
    static let selfBuilt = "Built from source. Update with git pull."
    static let checking = "Checking\u{2026}"
    static let check = "Check for Updates"
    static let project = "Project"

    static func version(_ value: String) -> String { "Version \(value)" }
    static func install(_ tag: String) -> String { "Install \(tag)" }

    static var fixed: [String] {
        [app, appRow, versions, server, unavailable, versionsDiffer, updates, selfBuilt, checking, check, project, version("1.0.0"), install("v1.0.0"), UpdateError.checkFailed, UpdateError.installFailed]
    }
}

struct AboutTab: View {
    @EnvironmentObject var config: ConfigStore
    @EnvironmentObject var updates: UpdateChecker
    @State private var serverVersion: String?

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    LiveTandemLogo(size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(AboutSettingsCopy.app).font(.system(size: 17, weight: .semibold))
                        Text(AboutSettingsCopy.version(AppVersion.current))
                            .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 4)
            }
            Section(AboutSettingsCopy.versions) {
                LabeledContent(AboutSettingsCopy.appRow, value: AppVersion.current)
                LabeledContent(AboutSettingsCopy.server, value: serverVersion ?? AboutSettingsCopy.unavailable)
                if let server = serverVersion,
                   Semver.minor(server) != Semver.minor(AppVersion.current) {
                    Label(AboutSettingsCopy.versionsDiffer, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
            }
            Section(AboutSettingsCopy.updates) {
                if AppVersion.isSelfBuilt {
                    Text(AboutSettingsCopy.selfBuilt)
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                } else {
                    HStack(spacing: 10) {
                        Button(updates.checking ? AboutSettingsCopy.checking : AboutSettingsCopy.check) {
                            Task { await updates.check(manual: true) }
                        }
                        .disabled(updates.checking)
                        if let release = updates.available {
                            Button(AboutSettingsCopy.install(release.tag_name)) { Task { await updates.install() } }
                                .disabled(updates.installing)
                        }
                        if let result = updates.lastResult {
                            Text(result).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
            Section(AboutSettingsCopy.project) {
                Button("github.com/\(UpdateChecker.repo)") {
                    openExternal("https://github.com/\(UpdateChecker.repo)")
                }
                .buttonStyle(.link)
            }
        }
        .formStyle(.grouped)
        .task { await loadServerVersion() }
    }

    private func loadServerVersion() async {
        let base = config["vera_api_base"].trimmingCharacters(in: .whitespaces)
        guard !base.isEmpty, let url = URL(string: "\(base)/version") else { return }
        if let (data, _) = try? await URLSession.shared.data(from: url),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            serverVersion = obj["version"] as? String
        }
    }
}

// MARK: - Building blocks

/// One editable config.json field. Env-overridden keys stay editable (edits land in the
/// file as usual) but an InfoTip explains that the environment value wins at resolution.
private struct ConfigField: View {
    @EnvironmentObject var config: ConfigStore
    let label: String
    let key: String
    var secure = false
    var placeholder = ""
    var tip = ""

    var body: some View {
        HStack(spacing: 6) {
            if secure {
                SecureField(label, text: config.binding(key), prompt: Text(placeholder))
            } else {
                TextField(label, text: config.binding(key), prompt: Text(placeholder))
                    .autocorrectionDisabled()
            }
            if let env = config.envOverride(key) {
                InfoTip(text: "Set by \(env) in the environment. The environment value wins; change it there.")
            } else if !tip.isEmpty {
                InfoTip(text: tip)
            }
        }
    }
}

/// A test button with its result inline (never a silent pass/fail).
private struct InlineTest: View {
    let title: String
    let run: () async throws -> String
    private enum Phase: Equatable { case idle, running, ok(String), fail(String) }
    @State private var phase: Phase = .idle

    var body: some View {
        HStack(spacing: 10) {
            Button(title) {
                phase = .running
                Task {
                    do { phase = .ok(try await run()) }
                    catch { phase = .fail(error.localizedDescription) }
                }
            }
            .disabled(phase == .running)
            switch phase {
            case .idle: EmptyView()
            case .running: ProgressView().controlSize(.small)
            case .ok(let m):
                Label(m, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12)).foregroundStyle(.green)
            case .fail(let m):
                Label(m, systemImage: "xmark.circle.fill")
                    .font(.system(size: 12)).foregroundStyle(.red)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct SaveSection: View {
    @EnvironmentObject var config: ConfigStore
    @EnvironmentObject var store: ChatStore
    @State private var status: String?

    var body: some View {
        Section {
            HStack(spacing: 10) {
                if let status {
                    Text(status).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Button("Save") { save() }.keyboardShortcut("s", modifiers: .command)
            }
        }
    }

    private func save() {
        do { try config.save() } catch {
            status = ServicesSettingsCopy.saveFailure(error)
            return
        }
        guard let resolved = config.nativeResolved else {
            store.reloadCapabilityTools(config.capabilityTools.declarations)
            status = ModelSettingsCopy.savedWithoutModel
            return
        }
        store.adoptNative(
            resolved,
            systemPrompt: config.nativeSettings.systemPrompt,
            activePersonaID: config.nativeSettings.activePersonaID,
            ownerName: config.ownerName,
            companion: CompanionSubject(config.suppliedAssistantName),
            enabledToolIDs: config.nativeSettings.enabledToolIDs,
            capabilityOverrides: config.nativeSettings.capabilityOverrides,
            visionBridge: config.visionBridgeResolved,
            memorySettings: config.nativeSettings.memory,
            memoryService: config.nativeMemoryService,
            rules: config.nativeSettings.rules,
            capabilityDeclarations: config.capabilityTools.declarations)
        status = "Saved"
    }
}

struct NativeToolAccessRow: View {
    let access: NativeToolAccess
    @State private var refresh = 0

    var body: some View {
        let state = access.state()
        Group {
            if let status = access.status(state) {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                    Text(status.line).font(.system(size: 12))
                    Spacer()
                    Button(status.action) {
                        if state == .notAsked {
                            Task {
                                _ = await access.request()
                                refresh += 1
                            }
                        } else if let pane = access.settingsPane {
                            NSWorkspace.shared.open(pane)
                        }
                    }
                }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.surface).clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .id(refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh += 1 }
    }
}
