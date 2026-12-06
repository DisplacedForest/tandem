import Foundation

@MainActor
final class NativeTaskConfiguration {
    let settings: () -> NativeChatSettings
    let savedTemplate: () -> String?
    let credential: (String) -> String?
    let generationOptions: NativeChatRequestOptions?
    let credentialSeconds: Double
    private let reads = NativeCredentialReads()

    init(settings: @escaping () -> NativeChatSettings,
         savedTemplate: @escaping () -> String? = { nil },
         generationOptions: NativeChatRequestOptions? = nil,
         credentialSeconds: Double = NativeTaskTransportLimits.configured.connectAndSend,
         credential: @escaping (String) -> String? = {
             AppLocations.credentialStore(allowsInteraction: false).value(for: $0)
         }) {
        self.generationOptions = generationOptions
        self.credentialSeconds = credentialSeconds
        self.settings = settings
        self.savedTemplate = savedTemplate
        self.credential = credential
    }

    func enroll(config: NativeChatConfig, limits: NativeTaskGenerationLimits? = nil,
                fixtureExecutionModel: String? = nil) throws -> NativeTaskProfileBinding {
        guard let profile = settings().activeProfile,
              let url = URL(string: profile.baseURL),
              let provider = try? NativeTaskEngineIdentity(url),
              provider == (try? NativeTaskEngineIdentity(config.baseURL)),
              profile.selectedModel == config.model, !profile.selectedModel.isEmpty else {
            throw NativeTaskError.invalidRequest("Choose a saved model profile before starting background research.")
        }
        let executionModel = fixtureExecutionModel ?? profile.selectedModel
        return NativeTaskProfileBinding(id: UUID().uuidString, profileID: profile.id,
            provider: provider, savedModel: profile.selectedModel,
            executionModel: executionModel,
            limits: try limits ?? NativeTaskGenerationLimits(),
            requiresCredential: config.apiKey?.isEmpty == false,
            reasoning: Self.reasoningOn(options(profileID: profile.id, model: executionModel)),
            outputLimit: Self.outputLimit(options(profileID: profile.id, model: executionModel)),
            contextTokens: NativeModelContext.shared.tokens(base: config.baseURL, model: executionModel)
                ?? options(profileID: profile.id, model: executionModel).contextCeiling)
    }

    nonisolated static func outputLimit(_ options: NativeChatRequestOptions) -> Int? {
        guard let entry = options.topLevel.first(where: { $0.key == "max_tokens" }) else { return nil }
        let number: Double
        switch entry.value {
        case .number(let value): number = value
        default: return nil
        }
        guard number.isFinite, number >= 1, number <= 1_000_000, let whole = Int(exactly: number) else { return nil }
        return whole
    }

    static func reasoningOn(_ options: NativeChatRequestOptions) -> Bool {
        guard let entry = options.topLevel.first(where: { $0.key == "reasoning" }),
              case .object(let values) = entry.value else { return false }
        if case .bool(let enabled) = values["enabled"] { return enabled }
        if case .string(let effort) = values["effort"] { return ["minimal", "low", "medium", "high"].contains(effort) }
        return false
    }

    private func options(profileID: String, model: String) -> NativeChatRequestOptions {
        let current = settings()
        let capability = current.resolveCapabilities(model: model).profile
        return generationOptions ?? NativeChatRequestOptions.resolve(
            overrides: current.parameterOverrides(profileID: profileID, model: model),
            profile: capability, savedTemplateKwargs: savedTemplate(), environmentTemplateKwargs: nil)
    }

    func matches(_ binding: NativeTaskProfileBinding) -> Bool {
        guard let profile = settings().profiles.first(where: { $0.id == binding.profileID }),
              let url = URL(string: profile.baseURL),
              (try? NativeTaskEngineIdentity(url)) == binding.provider else { return false }
        return profile.selectedModel == binding.savedModel
    }

    private func key(_ profileID: String) async -> NativeCredentialRead? {
        await reads.value(profileID, seconds: credentialSeconds, read: NativeCredentialCall(call: credential))
    }

    func isAvailable(_ binding: NativeTaskProfileBinding) async -> Bool {
        guard matches(binding) else { return false }
        guard binding.requiresCredential else { return true }
        return await key(binding.profileID)?.value?.isEmpty == false
    }

    func load(_ binding: NativeTaskProfileBinding) async throws -> NativeChatConfig {
        guard matches(binding) else { throw NativeTaskGenerationFailure(code: "profile_changed") }
        let read = await key(binding.profileID)
        guard matches(binding) else { throw NativeTaskGenerationFailure(code: "profile_changed") }
        let key = read?.value
        guard !binding.requiresCredential || key?.isEmpty == false else {
            throw NativeTaskGenerationFailure(code: "credential_unavailable")
        }
        let resolved = options(profileID: binding.profileID, model: binding.executionModel)
        return NativeChatConfig(baseURL: binding.provider.base, apiKey: key,
            model: binding.executionModel, chatTemplateKwargs: savedTemplate(), streaming: false, options: resolved)
    }
}

struct NativeCredentialRead: Sendable {
    let value: String?
}

struct NativeCredentialCall: @unchecked Sendable {
    let call: (String) -> String?
}

final class NativeCredentialReads: @unchecked Sendable {
    private let lock = NSLock()
    private var running: [String: Task<NativeCredentialRead, Never>] = [:]

    func value(_ id: String, seconds: Double, read: NativeCredentialCall) async -> NativeCredentialRead? {
        let task: Task<NativeCredentialRead, Never> = lock.withLock {
            if let current = running[id] { return current }
            let started = Task.detached { NativeCredentialRead(value: read.call(id)) }
            running[id] = started
            return started
        }
        Task.detached { [weak self] in
            _ = await task.value
            self?.finish(id, task)
        }
        return try? await NativeInferenceDeadline.run(seconds: seconds) { await task.value }
    }

    private func finish(_ id: String, _ task: Task<NativeCredentialRead, Never>) {
        lock.withLock { if running[id] == task { running[id] = nil } }
    }
}

final class NativeTaskEngineSelection: @unchecked Sendable {
    private let lock = NSLock()
    private var value: URL?

    init(_ value: URL?) { self.value = value }

    var base: URL? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ value: URL?) {
        lock.lock()
        defer { lock.unlock() }
        self.value = value
    }
}
