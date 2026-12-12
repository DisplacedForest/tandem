import Foundation

enum NativeTaskWaiting {
    static let line = "Waiting for the model. It will carry on by itself."
    static let title = "Waiting"

    static func waits(_ cause: NativeTaskExecutorUnavailable.Cause?, profileSaved: Bool?) -> Bool {
        profileSaved ?? (cause == .waitRanOut)
    }

    static func waits(_ checkpoint: NativeTaskCheckpoint, profile: NativeTaskProfileBinding?) -> Bool {
        guard checkpoint.nativeUnavailable != nil else { return false }
        let saved = profile.flatMap { binding in NativeSavedProfiles.current.map { $0.holds(binding) } }
        return waits(checkpoint.nativeWait, profileSaved: saved)
    }

    static func parkNote(_ unavailable: NativeTaskExecutorUnavailable, otherwise: String) -> String {
        waits(unavailable.cause, profileSaved: nil) ? line : otherwise
    }
}

struct NativeSavedProfiles: Sendable {
    let profiles: [NativeEndpointProfile]

    @TaskLocal static var scoped: NativeSavedProfiles?
    private static let followed = NativeSavedProfilesBox()

    static var current: NativeSavedProfiles? { scoped ?? followed.value }

    static func follow(_ profiles: [NativeEndpointProfile]) {
        followed.set(NativeSavedProfiles(profiles: profiles))
    }

    func holds(_ binding: NativeTaskProfileBinding) -> Bool {
        Self.matches(profiles, binding)
    }

    static func matches(_ profiles: [NativeEndpointProfile], _ binding: NativeTaskProfileBinding) -> Bool {
        guard let profile = profiles.first(where: { $0.id == binding.profileID }),
              let url = URL(string: profile.baseURL),
              (try? NativeTaskEngineIdentity(url)) == binding.provider else { return false }
        return profile.selectedModel == binding.savedModel
    }
}

final class NativeSavedProfilesBox: @unchecked Sendable {
    private let lock = NSLock()
    private var saved: NativeSavedProfiles?

    var value: NativeSavedProfiles? { lock.withLock { saved } }

    func set(_ next: NativeSavedProfiles) { lock.withLock { saved = next } }
}
