import Foundation

@MainActor
enum NativeToolEvalKeptStore {
    static let flag = "--keep-store"
    private(set) static var folder: URL?

    static func refuses(_ folder: URL, home: URL? = AppLocations.accountHome, locations: AppLocations = AppLocations.current,
                        headless: URL? = AppLocations.headlessRoot) -> Bool {
        SavedRunShot.touchesRealData(NativeToolEvalFiles.absolute(folder), home: home)
            || NativeToolEvalFiles.refusesOutput(folder, locations: locations, headless: headless)
            || NativeToolEvalFiles.holdsAppStorage(folder)
    }

    @discardableResult
    static func choose(_ arguments: [String]) -> String? {
        guard arguments.contains(flag) else {
            folder = nil
            return nil
        }
        guard let raw = NativeToolEval.value(flag, in: arguments), !raw.isEmpty, !raw.hasPrefix("--") else {
            return "\(flag) takes a folder to keep each run's conversations in."
        }
        let chosen = NativeToolEvalFiles.absolute(URL(fileURLWithPath: raw, isDirectory: true))
        guard !refuses(chosen) else {
            return "\(flag) was given \(chosen.path), which is beside or inside the app's real settings or data. Pass a separate folder."
        }
        do { try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true) } catch {
            return "\(flag) was given \(chosen.path), and that folder couldn't be made."
        }
        folder = chosen
        return nil
    }

    static func fileName(case id: String, run: Int) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let plain = String(id.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
        return "\(plain.isEmpty ? "case" : plain)-run-\(run)"
    }

    static func available(in folder: URL, case id: String, run: Int) -> URL {
        let base = fileName(case: id, run: run)
        var candidate = folder.appendingPathComponent(base + ".sqlite")
        var step = 2
        while AppLocations.fileType(candidate.path) != nil {
            candidate = folder.appendingPathComponent("\(base)-\(step).sqlite")
            step += 1
        }
        return candidate
    }

    @discardableResult
    static func keep(_ repository: LocalChatRepository, case id: String, run: Int, in chosen: URL? = folder) -> URL? {
        guard let chosen else { return nil }
        guard !refuses(chosen) else {
            print("tool-eval: the conversations of \(id) run \(run) were not kept, because \(chosen.path) is beside or inside the app's real settings or data.")
            return nil
        }
        let target = available(in: chosen, case: id, run: run)
        do {
            try repository.database.vacuum(into: target.path)
            print("tool-eval: kept the conversations of \(id) run \(run) in \(target.path)")
            return target
        } catch {
            print("tool-eval: the conversations of \(id) run \(run) could not be kept in \(chosen.path).")
            return nil
        }
    }
}
