import AppKit
import SwiftUI

@MainActor
enum SavedRunShotSelftest {
    struct Failure: Error, CustomStringConvertible { let description: String }

    static func check(_ value: Bool, _ message: String) throws {
        if !value { throw Failure(description: "Saved run pictures: " + message) }
    }

    struct Fixture {
        let file: URL
        let conversationID: String
        let messageIDs: [UUID]
        let documentID: UUID
    }

    static let outline: [[String: Any]] = [
        ["heading": "Beds", "instructions": ""], ["heading": "Calendar", "instructions": ""], ["heading": "Watering", "instructions": ""],
    ]

    static func fixture(in folder: URL, named name: String) throws -> (fixture: Fixture, repository: LocalChatRepository) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(name)
        let repository = try LocalChatRepository(url: file, artifactDirectory: folder.appendingPathComponent("artifacts", isDirectory: true),
                                                 projectsDirectory: folder.appendingPathComponent("projects", isDirectory: true))
        let conversationID = UUID().uuidString
        let work = try NativeTaskDeliverySelftest.work(repository, workerType: "document", title: "Planting plan", conversationID: conversationID)
        let running = try NativeTaskDeliverySelftest.snapshot(work.reference, remote: work.remote, state: "running",
                                                              checkpoint: ["phase": "draft", "outline": outline,
                                                                           "drafts": ["Bed one has lettuce.", "Sow in March."]])
        _ = try NativeTaskDeliverySelftest.save(repository, work, running)
        let ids = try repository.messages(conversationID: conversationID).map(\.id)
        return (Fixture(file: file, conversationID: conversationID, messageIDs: ids, documentID: work.reference.id), repository)
    }

    static func bytes(_ file: URL) -> [String: Data] {
        var found: [String: Data] = [:]
        for suffix in AppLocations.databaseSiblingSuffixes {
            let path = file.path + suffix
            if let data = FileManager.default.contents(atPath: path) { found[suffix] = data }
        }
        return found
    }

    static func run() async throws {
        let folder = (AppLocations.headlessRoot ?? AppLocations.scratchParent(ProcessInfo.processInfo.environment))
            .appendingPathComponent("tandem-saved-run-selftest-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            NativeToolEvalKeptStore.choose([])
            try? FileManager.default.removeItem(at: folder)
        }
        let built = try fixture(in: folder, named: "run.sqlite")
        let saved = built.fixture
        try built.repository.database.close()
        let before = bytes(saved.file)
        try check(before[""]?.isEmpty == false, "the fixture file was written")
        try picture(saved, folder: folder)
        try check(bytes(saved.file) == before, "drawing a saved run leaves the original file's bytes unchanged")
        try refusals(saved, folder: folder)
        try kept(saved, folder: folder)
        try check(bytes(saved.file) == before, "the original file's bytes are still unchanged after every check")
        try library(folder: folder)
        try keptLibrary(folder: folder)
        print("  saved run pictures OK (a saved conversation is drawn from a copy with its messages and its document open beside it, the original file is unchanged, the pane stays closed when asked, the companion and list views read the same file, the Library view records owed documents in its copy and lists them, the app's real settings and data folders are refused by path and through links, a missing file is refused, and a kept run can be drawn)")
    }

    static func keptLibrary(folder: URL) throws {
        let place = folder.appendingPathComponent("kept-library-run", isDirectory: true)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let repository = try LocalChatRepository(url: place.appendingPathComponent("eval.sqlite"),
                                                 artifactDirectory: place.appendingPathComponent("artifacts", isDirectory: true),
                                                 projectsDirectory: place.appendingPathComponent("projects", isDirectory: true))
        defer { try? repository.database.close() }
        let work = try NativeTaskDeliverySelftest.work(repository, workerType: "document", title: "Winter reading plan")
        _ = try NativeTaskDeliverySelftest.save(repository, work, try NativeTaskDeliverySelftest.snapshot(
            work.reference, remote: work.remote, state: "completed",
            result: ["kind": "document_report", "query": work.reference.request.objective, "report": "# Winter reading plan\n\nWeek one.", "sources": []]))
        _ = try repository.deliverTaskMessages(id: work.reference.id)
        guard let delivered = try repository.artifactVersion(sourceKey: ChatStore.taskArtifactSourceKey(work.remote)) else {
            throw Failure(description: "Saved run pictures: the fixture document reached the Library")
        }
        let revisedText = "# Winter reading plan\n\nWeek one, then week two."
        let revision = try repository.recordArtifact(ArtifactDraft(
            kind: .document, title: "Winter reading plan", conversationID: work.conversationID, originTitle: "Reading rooms",
            messageID: nil, sourceKey: "canvas:revise:0:plan", data: Data(revisedText.utf8), mime: "text/markdown", fileExtension: "md"),
            revising: delivered.artifactID)
        let keepFolder = folder.appendingPathComponent("kept-library", isDirectory: true)
        try FileManager.default.createDirectory(at: keepFolder, withIntermediateDirectories: true)
        guard let kept = NativeToolEvalKeptStore.keep(repository, case: "library-revise", run: 1, in: keepFolder) else {
            throw Failure(description: "Saved run pictures: the run with a revised document was kept")
        }
        let files = NativeToolEvalKeptStore.filesFolder(kept)
        let saved = Set((try? FileManager.default.contentsOfDirectory(atPath: files.path)) ?? [])
        try check(files.lastPathComponent == "library-revise-run-1" && saved == [delivered.fileName, revision.fileName],
                  "a kept run keeps its Library files beside it, under the same name: \(saved.sorted())")
        try Data("not part of the run".utf8).write(to: files.appendingPathComponent("stray.md"))
        let before = bytes(kept)
        let chat = try SavedRunShot.prepare(SavedRunShot.Request(view: SavedRunShot.chat, stores: [kept.path], conversation: nil, pane: true))
        defer { try? FileManager.default.removeItem(at: chat.scratch) }
        let copied = Set((try? FileManager.default.contentsOfDirectory(atPath: chat.scratch.appendingPathComponent("attachments").path)) ?? [])
        try check(copied == [delivered.fileName, revision.fileName], "only the files the saved Library lists are copied: \(copied.sorted())")
        try check(chat.store.openWorkDocument?.referenceID == work.reference.id && chat.store.shownWorkDocument?.text == revisedText,
                  "the pane opened from the chat card shows the Library's current version: \(chat.store.shownWorkDocument?.text ?? "none")")
        let shelf = try SavedRunShot.prepare(SavedRunShot.Request(view: SavedRunShot.library, stores: [kept.path], conversation: nil, pane: false))
        defer { try? FileManager.default.removeItem(at: shelf.scratch) }
        let shown = shelf.store.artifactRecords
        let versions = shown.first.map { shelf.store.artifactVersions($0.id) } ?? []
        try check(shown.count == 1 && versions.count == 2 && versions.last.flatMap(shelf.store.artifactText) == revisedText
                  && versions.first.flatMap(shelf.store.artifactText) == "# Winter reading plan\n\nWeek one.",
                  "the Library picture opens the entry with both versions readable")
        try check(SavedRunShot.png(chat, scheme: .light)?.isEmpty == false && SavedRunShot.png(shelf, scheme: .light)?.isEmpty == false,
                  "both pictures can be drawn")
        try check(bytes(kept) == before, "drawing a kept run leaves it unchanged")
        let locked = files.appendingPathComponent(revision.fileName)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path) }
        for view in [SavedRunShot.chat, SavedRunShot.library] {
            do {
                let drawn = try SavedRunShot.prepare(SavedRunShot.Request(view: view, stores: [kept.path], conversation: nil, pane: true))
                try? FileManager.default.removeItem(at: drawn.scratch)
                throw Failure(description: "Saved run pictures: \(view) was drawn with a Library file it couldn't read")
            } catch let refused as SavedRunShot.Refused {
                try check(refused.description.contains("couldn't be read, so no picture was drawn"), "a Library file that can't be read refuses the picture: \(refused.description)")
            }
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path)
        let bare = try fixture(in: folder.appendingPathComponent("kept-bare", isDirectory: true), named: "eval.sqlite")
        defer { try? bare.repository.database.close() }
        guard let plain = NativeToolEvalKeptStore.keep(bare.repository, case: "no-library", run: 1, in: keepFolder) else {
            throw Failure(description: "Saved run pictures: a run with no Library files was kept")
        }
        try check(AppLocations.fileType(NativeToolEvalKeptStore.filesFolder(plain).path) == nil, "a run with no Library files keeps no folder")
        let drawn = try SavedRunShot.prepare(SavedRunShot.Request(view: SavedRunShot.chat, stores: [plain.path], conversation: nil, pane: true))
        defer { try? FileManager.default.removeItem(at: drawn.scratch) }
        try check(drawn.store.selected?.messages.map(\.id) == bare.fixture.messageIDs, "a kept run without a files folder draws as before")
    }

    static func library(folder: URL) throws {
        let place = folder.appendingPathComponent("library", isDirectory: true)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let file = place.appendingPathComponent("library.sqlite")
        let repository = try LocalChatRepository(url: file, artifactDirectory: place.appendingPathComponent("artifacts", isDirectory: true),
                                                 projectsDirectory: place.appendingPathComponent("projects", isDirectory: true))
        let stopped = try NativeTaskDeliverySelftest.work(repository, workerType: "document", title: "Planting plan")
        _ = try NativeTaskDeliverySelftest.save(repository, stopped, try NativeTaskDeliverySelftest.snapshot(
            stopped.reference, remote: stopped.remote, state: "canceled",
            checkpoint: ["phase": "draft", "outline": outline, "drafts": ["Bed one has lettuce.", "Sow in March."]], canceled: true))
        let finished = try NativeTaskDeliverySelftest.work(repository, workerType: "document", title: "Winter reading plan",
                                                           conversationID: stopped.conversationID)
        _ = try NativeTaskDeliverySelftest.save(repository, finished, try NativeTaskDeliverySelftest.snapshot(
            finished.reference, remote: finished.remote, state: "completed",
            result: ["kind": "document_report", "query": finished.reference.request.objective, "report": "# Winter reading plan\n\nWeek one.", "sources": []]))
        try repository.database.close()
        let before = bytes(file)
        try check(SavedRunShot.views.contains(SavedRunShot.library), "the Library view is one of the saved views")
        let request = try SavedRunShot.request(view: SavedRunShot.library, arguments: ["--store", file.path])
        let prepared = try SavedRunShot.prepare(request)
        defer { try? FileManager.default.removeItem(at: prepared.scratch) }
        let store = prepared.store
        let records = store.artifactRecords
        try check(store.section == .artifacts && Set(records.map(\.title)) == ["Planting plan", "Winter reading plan"],
                  "the Library picture lists the stopped and the finished document once each: \(records.map(\.title))")
        let planting = records.first { $0.title == "Planting plan" }.flatMap { store.artifactVersions($0.id).last }.flatMap(store.artifactText)
        try check(planting?.contains("Sow in March.") == true && planting?.contains("## Watering") == false,
                  "the stopped document holds the sections it wrote")
        let opened = ArtifactLibrarySelection().resolved(in: records, companionName: store.companionName, companionThreadID: store.veraThreadID)
        try check(opened?.id == records.first?.id, "the newest entry is the one shown open")
        guard let png = SavedRunShot.png(prepared, scheme: .dark), !png.isEmpty else {
            throw Failure(description: "Saved run pictures: the Library picture could not be drawn")
        }
        try check(bytes(file) == before, "drawing the Library leaves the saved file unchanged")
        let again = try SavedRunShot.prepare(request)
        defer { try? FileManager.default.removeItem(at: again.scratch) }
        try check(again.store.artifactRecords.count == 2, "drawing it again from a fresh copy gives the same list")
        do {
            _ = try SavedRunShot.request(view: SavedRunShot.library, arguments: ["--store", place.appendingPathComponent("missing.sqlite").path])
            throw Failure(description: "Saved run pictures: a missing file was drawn as a Library")
        } catch is SavedRunShot.Refused {}
    }

    static func picture(_ saved: Fixture, folder: URL) throws {
        let request = SavedRunShot.Request(view: SavedRunShot.chat, stores: [saved.file.path], conversation: nil, pane: true)
        let prepared = try SavedRunShot.prepare(request)
        defer { try? FileManager.default.removeItem(at: prepared.scratch) }
        let store = prepared.store
        try check(store.selectedID == saved.conversationID && store.section == .chat, "the saved conversation is the one shown")
        try check(store.selected?.messages.map(\.id) == saved.messageIDs, "the picture holds the saved messages in order")
        try check(store.openWorkDocument?.referenceID == saved.documentID, "the document being written is open in the pane")
        let shown = store.shownWorkDocument
        try check(shown?.finished == false && shown?.text.contains("Bed one has lettuce.") == true, "the pane shows the saved sections")
        guard let png = SavedRunShot.png(prepared, scheme: .light) else { throw Failure(description: "Saved run pictures: the picture could not be drawn") }
        let target = folder.appendingPathComponent("saved-chat.png")
        try png.write(to: target)
        let written = (try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int) ?? 0
        try check(written > 0, "the picture file exists and is not empty")
        let drawn = try SavedRunShot.picture(request, appearance: "dark")
        try check(!drawn.isEmpty, "the full drawing path returns a picture")

        let closed = try SavedRunShot.prepare(SavedRunShot.Request(view: SavedRunShot.chat, stores: [saved.file.path], conversation: saved.conversationID, pane: false))
        defer { try? FileManager.default.removeItem(at: closed.scratch) }
        try check(closed.store.openWorkDocument == nil && closed.store.selectedID == saved.conversationID, "the pane stays closed when asked")

        try check(closed.shown?.map(\.id) == saved.messageIDs && prepared.shown?.map(\.id) == saved.messageIDs,
                  "the picture draws the saved messages and nothing from the built-in example chat, with the pane open or closed")
        let bare = try SavedRunShot.prepare(SavedRunShot.Request(view: SavedRunShot.companion, stores: [saved.file.path], conversation: nil, pane: false))
        defer { try? FileManager.default.removeItem(at: bare.scratch) }
        try check(bare.shown?.map(\.id) == saved.messageIDs, "the companion picture with the pane closed draws only the saved messages")

        let companion = try SavedRunShot.prepare(SavedRunShot.Request(view: SavedRunShot.companion, stores: [saved.file.path], conversation: nil, pane: true))
        defer { try? FileManager.default.removeItem(at: companion.scratch) }
        try check(companion.store.veraThreadID == saved.conversationID && companion.store.section == .vera
                  && companion.store.selected?.messages.map(\.id) == saved.messageIDs, "the companion view shows the saved conversation as the companion's")

        do {
            _ = try SavedRunShot.prepare(SavedRunShot.Request(view: SavedRunShot.chat, stores: [saved.file.path], conversation: "missing", pane: true))
            throw Failure(description: "Saved run pictures: a conversation that isn't saved was drawn")
        } catch is SavedRunShot.Refused {}
    }

    static func refusals(_ saved: Fixture, folder: URL) throws {
        guard let home = AppLocations.accountHome else { throw Failure(description: "Saved run pictures: the account's home folder is unknown") }
        let config = AppLocations.realConfigFolder(home: home)
        let data = AppLocations.dataFolder(home: home)
        for path in [config.appendingPathComponent(AppLocations.databaseName).path, config.appendingPathComponent("kept.sqlite").path,
                     config.path, data.appendingPathComponent("kept.sqlite").path, data.path] {
            try check(SavedRunShot.refusal(path) == .realData, "a file in the real settings or data folder is refused: \(path)")
        }
        let manager = FileManager.default
        let linkedFolder = folder.appendingPathComponent("linked-settings")
        try manager.createSymbolicLink(atPath: linkedFolder.path, withDestinationPath: config.path)
        try check(SavedRunShot.refusal(linkedFolder.appendingPathComponent(AppLocations.databaseName).path) == .realData,
                  "a path through a link to the real settings folder is refused")
        let linkedData = folder.appendingPathComponent("linked-data")
        try manager.createSymbolicLink(atPath: linkedData.path, withDestinationPath: data.path)
        try check(SavedRunShot.refusal(linkedData.appendingPathComponent("kept.sqlite").path) == .realData,
                  "a path through a link to the real data folder is refused")
        let linkedFile = folder.appendingPathComponent("linked.sqlite")
        try manager.createSymbolicLink(atPath: linkedFile.path, withDestinationPath: config.appendingPathComponent(AppLocations.databaseName).path)
        try check(SavedRunShot.refusal(linkedFile.path) == .realData, "a file link to the real database is refused")
        try check(SavedRunShot.refusal(folder.appendingPathComponent("missing.sqlite").path) == .notAFile, "a missing file is refused")
        try check(SavedRunShot.refusal(folder.path) == .notAFile, "a folder is refused")
        try check(SavedRunShot.refusal("") == .notAFile, "an empty path is refused")
        let goodLink = folder.appendingPathComponent("good-link.sqlite")
        try manager.createSymbolicLink(atPath: goodLink.path, withDestinationPath: saved.file.path)
        try check(SavedRunShot.refusal(goodLink.path) == nil && SavedRunShot.refusal(saved.file.path) == nil, "a saved file and a link to it are accepted")
        for arguments in [["--shot", "x.png"], ["--store", ""], ["--store", saved.file.path + ":" + linkedFile.path],
                          ["--store", folder.appendingPathComponent("missing.sqlite").path]] {
            do {
                _ = try SavedRunShot.request(view: SavedRunShot.chat, arguments: arguments)
                throw Failure(description: "Saved run pictures: these arguments were accepted: \(arguments)")
            } catch let refused as SavedRunShot.Refused {
                try check(!refused.description.isEmpty && refused.code != 0, "a refusal is a sentence with a failing exit")
            }
        }
        let elsewhere = home.appendingPathComponent("Downloads", isDirectory: true)
        try check(SavedRunShot.refusal(elsewhere.appendingPathComponent("missing-run.sqlite").path) == .notAFile
                  && !NativeToolEvalKeptStore.refuses(elsewhere.appendingPathComponent("kept-runs", isDirectory: true)),
                  "a place in the home folder outside the app's settings and data is not treated as real data")
        let scratchStorage = folder.appendingPathComponent("scratch-settings", isDirectory: true)
        try manager.createDirectory(at: scratchStorage, withIntermediateDirectories: true)
        let scratchDatabase = scratchStorage.appendingPathComponent(AppLocations.databaseName)
        try manager.copyItem(at: saved.file, to: scratchDatabase)
        try check(SavedRunShot.refusal(scratchDatabase.path) == nil, "a database a scratch run of the app wrote is accepted")
        let hardLink = folder.appendingPathComponent("same-file.png")
        try manager.linkItem(at: saved.file, to: hardLink)
        for output in [saved.file.path, saved.file.path + "-wal", goodLink.path, hardLink.path,
                       folder.appendingPathComponent("second/../run.sqlite").path] {
            try check(SavedRunShot.replaces(output: output, store: saved.file.path), "a picture is never written over the saved file: \(output)")
        }
        try manager.removeItem(at: hardLink)
        let nested = folder.appendingPathComponent("nested/child", isDirectory: true)
        try manager.createDirectory(at: nested, withIntermediateDirectories: true)
        let inner = nested.deletingLastPathComponent().appendingPathComponent("run.sqlite")
        try manager.copyItem(at: saved.file, to: inner)
        let jump = folder.appendingPathComponent("jump")
        try manager.createSymbolicLink(atPath: jump.path, withDestinationPath: nested.path)
        let around = jump.path + "/../run.sqlite"
        try check(SavedRunShot.replaces(output: around, store: inner.path) && !SavedRunShot.replaces(output: around, store: saved.file.path),
                  "a picture path that goes through a link and back up is judged by where the file would really be written")
        try check(SavedRunShot.destination(around).map { SavedRunShot.identity($0) == SavedRunShot.identity(inner.path) } == true,
                  "the picture is written to the same place that was checked")
        try check(SavedRunShot.replaces(output: folder.appendingPathComponent("no-such-folder/picture.png").path, store: saved.file.path),
                  "a picture in a folder that doesn't exist is refused")
        let throughLink = try SavedRunShot.request(view: SavedRunShot.chat, arguments: ["--store", around])
        try check(throughLink.stores.first.map { SavedRunShot.identity($0) == SavedRunShot.identity(inner.path) } == true,
                  "a saved file named through a link and back up is the one that's read")
        try check(SavedRunShot.replaces(output: inner.path, store: around) && !SavedRunShot.replaces(output: inner.path, store: saved.file.path),
                  "the saved file is judged by where its path really leads")
        let configured = AppLocations.resolve(environment: [AppLocations.settingName: scratchStorage.path], home: home,
                                              applicationSupport: folder.appendingPathComponent("support", isDirectory: true), headlessRoot: nil)
        let exported = folder.appendingPathComponent("exported.sqlite")
        try manager.linkItem(at: scratchDatabase, to: exported)
        try check(SavedRunShot.refusal(exported.path, locations: configured, headless: nil) == .realData,
                  "a second name for the database the app is set to use is refused")
        try check(SavedRunShot.refusal(exported.path) == nil, "the same file is accepted when the app isn't set to use it")
        try check(SavedRunShot.refusesPicture(scratchDatabase.path, locations: configured, headless: nil)
                  && SavedRunShot.refusesPicture(scratchStorage.appendingPathComponent("picture.png").path, locations: configured, headless: nil)
                  && SavedRunShot.refusesPicture(exported.path, locations: configured, headless: nil),
                  "a picture is never written into the folder the app is set to use, or over a second name for its database")
        try check(SavedRunShot.refusesPicture(config.appendingPathComponent("picture.png").path)
                  && SavedRunShot.refusesPicture(linkedFolder.appendingPathComponent("picture.png").path)
                  && !SavedRunShot.refusesPicture(folder.appendingPathComponent("picture.png").path),
                  "a picture is never written into the real settings folder, and a scratch place is fine")
        let sidecar = folder.appendingPathComponent("sidecar.sqlite")
        try manager.copyItem(at: saved.file, to: sidecar)
        try Data("x".utf8).write(to: URL(fileURLWithPath: scratchDatabase.path + "-wal"))
        try manager.linkItem(atPath: scratchDatabase.path + "-wal", toPath: sidecar.path + "-wal")
        try check(SavedRunShot.refusal(sidecar.path, locations: configured, headless: nil) == .realData,
                  "a saved file whose side file is a second name for the app's own is refused")
        try manager.removeItem(atPath: sidecar.path + "-wal")
        try manager.removeItem(atPath: scratchDatabase.path + "-wal")
        try check(!SavedRunShot.replaces(output: folder.appendingPathComponent("picture.png").path, store: saved.file.path),
                  "a picture beside the saved file is fine")
        do {
            _ = try SavedRunShot.request(view: SavedRunShot.chat, arguments: ["--store", saved.file.path], output: goodLink.path)
            throw Failure(description: "Saved run pictures: a picture aimed at the saved file was accepted")
        } catch is SavedRunShot.Refused {}
        let accepted = try SavedRunShot.request(view: SavedRunShot.list, arguments: ["--store", saved.file.path + ":" + goodLink.path, "--no-pane"])
        try check(accepted.stores.count == 2 && !accepted.pane && accepted.conversation == nil, "several saved files are read from one argument")
        try check(!accepted.downloads, "the download list stays closed unless asked for")
        let listed = try SavedRunShot.request(view: SavedRunShot.chat, arguments: ["--store", saved.file.path, SavedRunShot.downloadsFlag])
        try check(listed.downloads && listed.pane, "the download list flag is accepted and lands on the request")
    }

    static func kept(_ saved: Fixture, folder: URL) throws {
        guard let home = AppLocations.accountHome else { throw Failure(description: "Saved run pictures: the account's home folder is unknown") }
        let config = AppLocations.realConfigFolder(home: home)
        let data = AppLocations.dataFolder(home: home)
        for refused in [config, config.appendingPathComponent("kept"), data, data.appendingPathComponent("kept"),
                        folder.appendingPathComponent("linked-settings").appendingPathComponent("kept")] {
            try check(NativeToolEvalKeptStore.refuses(refused), "a folder to keep runs in is refused inside real settings or data: \(refused.path)")
        }
        try check(NativeToolEvalKeptStore.choose(["--tool-eval-live", NativeToolEvalKeptStore.flag, config.appendingPathComponent("kept").path]) != nil
                  && NativeToolEvalKeptStore.folder == nil, "asking to keep runs in the real settings folder is refused before anything runs")
        try check(NativeToolEvalKeptStore.choose(["--tool-eval-live", NativeToolEvalKeptStore.flag]) != nil, "keeping runs needs a folder")
        let keepFolder = folder.appendingPathComponent("kept", isDirectory: true)
        try check(NativeToolEvalKeptStore.choose(["--tool-eval-live", NativeToolEvalKeptStore.flag, keepFolder.path]) == nil
                  && NativeToolEvalKeptStore.folder?.path == keepFolder.standardizedFileURL.path, "a separate folder is accepted")
        try check(NativeToolEvalKeptStore.choose(["--tool-eval-live"]) == nil && NativeToolEvalKeptStore.folder == nil,
                  "without the argument nothing is kept")
        let second = try fixture(in: folder.appendingPathComponent("second", isDirectory: true), named: "eval.sqlite")
        defer { try? second.repository.database.close() }
        try check(NativeToolEvalKeptStore.keep(second.repository, case: "document-pane", run: 1) == nil, "nothing is kept when no folder was chosen")
        guard let first = NativeToolEvalKeptStore.keep(second.repository, case: "document-pane", run: 1, in: keepFolder),
              let again = NativeToolEvalKeptStore.keep(second.repository, case: "document-pane", run: 1, in: keepFolder) else {
            throw Failure(description: "Saved run pictures: a run could not be kept")
        }
        try check(first.lastPathComponent == "document-pane-run-1.sqlite" && again.lastPathComponent == "document-pane-run-1-2.sqlite",
                  "each kept run gets its own readable file name: \(first.lastPathComponent) \(again.lastPathComponent)")
        try check(NativeToolEvalKeptStore.keep(second.repository, case: "document-pane", run: 1, in: config.appendingPathComponent("kept")) == nil,
                  "a run is never kept inside the real settings folder")
        let drawn = try SavedRunShot.prepare(SavedRunShot.Request(view: SavedRunShot.chat, stores: [first.path], conversation: nil, pane: true))
        defer { try? FileManager.default.removeItem(at: drawn.scratch) }
        try check(drawn.store.selected?.messages.map(\.id) == second.fixture.messageIDs && drawn.store.openWorkDocument?.referenceID == second.fixture.documentID,
                  "a kept run can be drawn with its messages and document")
        let listed = try SavedRunShot.prepare(SavedRunShot.Request(view: SavedRunShot.list, stores: [saved.file.path, first.path], conversation: nil, pane: true))
        defer { try? FileManager.default.removeItem(at: listed.scratch) }
        try check(Set(listed.store.nativeTaskReferences.map(\.id)) == [saved.documentID, second.fixture.documentID],
                  "the list shows work from every saved file")
        try check(SavedRunShot.png(listed, scheme: .dark)?.isEmpty == false, "the list can be drawn")
    }
}
