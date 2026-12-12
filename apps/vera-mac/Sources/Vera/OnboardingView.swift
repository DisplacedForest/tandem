import SwiftUI

struct OnboardingSheet: View {
    @EnvironmentObject var config: ConfigStore
    @EnvironmentObject var store: ChatStore
    @State private var step = 0
    @State private var loaded = false
    @State private var error: String?

    static let steps = ["Endpoint", "Model", "Memory"]
    private let steps = OnboardingSheet.steps

    static func startingStep(saved: Int) -> Int {
        min(max(saved, 0), steps.count - 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                VeraMark(size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Set up Tandem").font(.system(size: 20, weight: .semibold))
                    Text("Connect a model. Memory is optional and can be set up later in Settings.")
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                }
            }

            HStack(spacing: 8) {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, title in
                    HStack(spacing: 5) {
                        if index < step {
                            InterfaceIconView(icon: .done, size: InterfaceIconSize.mark)
                        } else {
                            Text("\(index + 1)")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(Theme.surface)
                                .frame(width: InterfaceIconSize.mark, height: InterfaceIconSize.mark)
                                .background(Circle().fill(index <= step ? Theme.accent : Theme.textSecondary))
                        }
                        Text(title)
                    }
                    .font(.system(size: 11, weight: index == step ? .semibold : .regular))
                    .foregroundStyle(index <= step ? Theme.accent : Theme.textSecondary)
                    if index < steps.count - 1 { Divider().frame(width: 18, height: 1) }
                }
            }

            ScrollView {
                Group {
                    switch step {
                    case 0:
                        IdentityOnboardingEditor()
                        Divider().padding(.vertical, 6)
                        NativeEndpointEditor(addsOnEntry: true)
                        Text(ModelSettingsCopy.setupNote)
                            .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    case 1: NativeModelEditor()
                    default: NativeMemoryOnboardingEditor()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Theme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }

            if let error {
                Label { Text(error) } icon: { InterfaceIconView(icon: .failed, size: InterfaceIconSize.small) }
                    .font(.system(size: 12)).foregroundStyle(.red)
            }

            HStack {
                Button("Skip for now") { config.skipOnboarding() }
                    .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                Spacer()
                if step > 0 { Button("Back") { move(to: step - 1) } }
                Button(step == steps.count - 1 ? "Finish" : "Continue") { advance() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 620, height: 620)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            step = Self.startingStep(saved: config.nativeSettings.onboardingStep)
            if config.nativeSettings.onboardingState != .inProgress {
                config.updateOnboarding(step: step)
            }
        }
    }

    private func advance() {
        error = nil
        switch step {
        case 0:
            guard let profile = config.activeNativeProfile,
                  let url = URL(string: profile.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
                  url.scheme == "http" || url.scheme == "https",
                  url.lastPathComponent == "v1" else {
                error = "Enter an HTTP or HTTPS model endpoint ending in /v1."
                return
            }
        case 1:
            guard config.activeNativeProfile?.selectedModel.isEmpty == false else {
                error = "Choose one of the discovered model identifiers."
                return
            }
        default:
            finish()
            return
        }
        move(to: step + 1)
    }

    private func move(to value: Int) {
        config.discardUntouchedEntryProfile()
        step = value
        config.updateOnboarding(step: value)
    }

    private func finish() {
        do { try config.save() } catch let saveError {
            error = "Tandem could not save these settings: \(saveError.localizedDescription)"
            return
        }
        guard let resolved = config.nativeResolved else {
            error = "Choose a valid endpoint and model before finishing."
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
        config.completeOnboarding()
    }
}

struct NativeMemoryOnboardingEditor: View {
    @EnvironmentObject var config: ConfigStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Turn on local memory", isOn: config.memoryBoolBinding(\.enabled))
            Text("Memory is optional and starts off after upgrade. Approved facts stay on this Mac. Suggestions, corrections, merges, and deletion all require your review.")
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            if config.nativeSettings.memory.enabled {
                Text("Memory has its own endpoint so switching chat models never moves it. Leave it empty to search approved memory locally.")
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                MemoryEndpointEditor()
                DiscoveredModelPicker(title: "Embeddings model",
                                      models: config.nativeSettings.memoryEndpoint.discoveredModels,
                                      selection: config.memoryStringBinding(\.embeddingsModel))
                DiscoveredModelPicker(title: "Extraction model",
                                      models: config.nativeSettings.memoryEndpoint.discoveredModels,
                                      selection: config.memoryStringBinding(\.extractionModel))
                Toggle("Generate reviewable suggestions from completed chats", isOn: config.memoryBoolBinding(\.generateFromChats))
                Text("Episodic facts need an absolute expiry date and stop being recalled when they expire. A daily groom removes them after that date passes, with every removal recorded in the audit trail.")
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            }
        }
    }
}

struct IdentityOnboardingEditor: View {
    @EnvironmentObject var config: ConfigStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Tandem is the app. The assistant inside it is yours to name.")
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            LabeledContent("Assistant's name") {
                TextField("Name", text: config.binding("assistant_name"))
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 240)
            }
            LabeledContent("Your name") {
                TextField("Optional", text: config.binding("owner_name"))
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 240)
            }
        }
    }
}
