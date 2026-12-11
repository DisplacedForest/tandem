import Foundation

struct VeraAPIClient: Sendable {
    let base: URL
    var model: String = ""

    static func effectiveBase(mode: String?, remote: String?, port: Int) -> URL? {
        let trimmedRemote = remote?.trimmingCharacters(in: .whitespaces)
        let hasRemote = (trimmedRemote?.isEmpty == false)
        let resolved = mode ?? (hasRemote ? "remote" : "off")
        switch resolved {
        case "local": return URL(string: "http://127.0.0.1:\(port)")
        case "off": return nil
        default: return hasRemote ? URL(string: trimmedRemote!) : nil
        }
    }

    static func resolvedBase() -> URL? {
        let env = ProcessInfo.processInfo.environment
        let file = ConfigFile.read()
        let remote = env["VERA_API_BASE"] ?? file["vera_api_base"] as? String
        let port = (file["engine_port"] as? Int)
            ?? Int((file["engine_port"] as? String)?.trimmingCharacters(in: .whitespaces) ?? "")
            ?? 8089
        return effectiveBase(mode: file["engine_mode"] as? String, remote: remote, port: port)
    }

    static func resolved(model: String = "") -> VeraAPIClient? {
        resolvedBase().map { VeraAPIClient(base: $0, model: model) }
    }
}
