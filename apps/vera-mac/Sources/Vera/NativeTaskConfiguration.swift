import Foundation

@MainActor
final class NativeTaskConfiguration {
    let settings: () -> NativeChatSettings
    let savedTemplate: () -> String?
    let credential: (String) -> String?
    let generationOptions: NativeChatRequestOptions?
    let credentialSeconds: Double
    let reads = NativeCredentialReads()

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

    func unavailableCode(_ binding: NativeTaskProfileBinding) -> String {
        matches(binding) ? "credential_unavailable" : "profile_changed"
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
        guard let read else { throw NativeTaskGenerationFailure(code: "credential_unavailable") }
        let key = read.value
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
    private struct Waiter {
        let resume: CheckedContinuation<NativeCredentialRead?, Never>
        var timer: Task<Void, Never>?
    }

    private let lock = NSLock()
    private var waiting: [String: [UUID: Waiter]] = [:]
    private var reading: Set<String> = []
    private var canceled: [String: Set<UUID>] = [:]

    func isReading(_ id: String) -> Bool { lock.withLock { reading.contains(id) } }

    var outstanding: Int { lock.withLock { reading.count } }
    var waiters: Int { lock.withLock { waiting.values.reduce(0) { $0 + $1.count } } }

    func value(_ id: String, seconds: Double, read: NativeCredentialCall) async -> NativeCredentialRead? {
        let token = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (resume: CheckedContinuation<NativeCredentialRead?, Never>) in
                let joined: Bool? = lock.withLock {
                    if canceled[id]?.remove(token) != nil { return nil }
                    waiting[id, default: [:]][token] = Waiter(resume: resume, timer: nil)
                    return reading.insert(id).inserted
                }
                guard let starts = joined else {
                    resume.resume(returning: nil)
                    return
                }
                if starts {
                    DispatchQueue.global(qos: .utility).async { [self] in
                        deliver(id, NativeCredentialRead(value: read.call(id)))
                    }
                }
                let timer = Task.detached { [weak self] in
                    try? await Task.sleep(for: .seconds(max(0, seconds)))
                    self?.expire(id, token)
                }
                let kept: Bool = lock.withLock {
                    guard waiting[id]?[token] != nil else { return false }
                    waiting[id]?[token]?.timer = timer
                    return true
                }
                if !kept { timer.cancel() }
            }
        } onCancel: {
            cancel(id, token)
        }
    }

    private func deliver(_ id: String, _ value: NativeCredentialRead) {
        let done: [Waiter] = lock.withLock {
            reading.remove(id)
            canceled[id] = nil
            let all = waiting.removeValue(forKey: id).map { Array($0.values) } ?? []
            return all
        }
        for waiter in done {
            waiter.timer?.cancel()
            waiter.resume.resume(returning: value)
        }
    }

    private func cancel(_ id: String, _ token: UUID) {
        let present: Bool = lock.withLock {
            if waiting[id]?[token] != nil { return true }
            canceled[id, default: []].insert(token)
            return false
        }
        if present { expire(id, token) }
    }

    private func expire(_ id: String, _ token: UUID) {
        let gone: Waiter? = lock.withLock {
            let waiter = waiting[id]?.removeValue(forKey: token)
            if waiting[id]?.isEmpty == true { waiting[id] = nil }
            return waiter
        }
        gone?.timer?.cancel()
        gone?.resume.resume(returning: nil)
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
