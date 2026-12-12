import AppKit
import Foundation

@MainActor
final class CopyFeedbackRecorder {
    var accepts = true
    var log: [String] = []
    var texts: [String] = []
    var images: [NSImage] = []
    var announced: [String] = []
    var scheduled: [(delay: Duration, run: @MainActor @Sendable () -> Void)] = []
    var shownDuringWrite: [CopyOutcome?] = []
    weak var feedback: CopyFeedback?
    var watched = AnyHashable("")

    func make() -> CopyFeedback {
        let clipboard = CopyClipboard(
            writeText: { [unowned self] text in
                self.log.append("write")
                self.shownDuringWrite.append(self.feedback?.outcome(for: self.watched))
                self.texts.append(text)
                return self.accepts
            },
            writeImage: { [unowned self] image in
                self.log.append("write")
                self.shownDuringWrite.append(self.feedback?.outcome(for: self.watched))
                self.images.append(image)
                return self.accepts
            })
        let made = CopyFeedback(
            clipboard: clipboard,
            schedule: { [unowned self] delay, run in self.scheduled.append((delay, run)) },
            announce: { [unowned self] line in self.announced.append(line) })
        feedback = made
        return made
    }

    var writes: Int { texts.count + images.count }
}

@MainActor
extension SelfTest {
    static func runCopyFeedback() throws {
        let require = NativeTaskFixture.require
        try copyFeedbackWords(require)
        try copyFeedbackReply(require)
        try copyFeedbackRefused(require)
        try copyFeedbackMissing(require)
        try copyFeedbackScope(require)
        try copyFeedbackTimer(require)
        try copyFeedbackLibrary(require)
    }

    private static func copyFeedbackWords(_ require: (Bool, String) throws -> Void) throws {
        try require(CopyOutcome.copied.text == "Copied", "Success reads Copied")
        try require(CopyOutcome.failed(reason: nil).text == "Couldn't copy", "A failure without a reason reads Couldn't copy")
        try require(CopyOutcome.failed(reason: CopyOutcome.unreadableFile).text == "Couldn't copy. The file couldn't be read.",
                    "A failure with a reason names it after the short line")
        try require(CopyOutcome.copied.lasts == .seconds(2), "Copied stays for two seconds")
        try require(!CopyOutcome.shownStrings.contains { $0.contains("\u{2014}") }, "No shown line carries a long dash")
    }

    private static func copyFeedbackReply(_ require: (Bool, String) throws -> Void) throws {
        let recorder = CopyFeedbackRecorder()
        let feedback = recorder.make()
        let reply = Message(role: .assistant, text: "The reading room upstairs is the quietest.")
        recorder.watched = reply.id
        try require(feedback.outcome(for: reply.id) == nil, "Nothing shows before a copy")
        let outcome = MessageActions.copy(reply, feedback: feedback)
        try require(outcome == .copied, "An accepted write reports Copied")
        try require(recorder.texts == [MessageActions.copiedText(reply)], "The reply copy writes exactly the text it wrote before")
        try require(recorder.shownDuringWrite == [nil], "Copied is not shown until the clipboard accepts the write")
        try require(feedback.outcome(for: reply.id) == .copied, "Copied shows on the copied reply")
        try require(recorder.announced == ["Copied"], "The outcome is announced once")
        try require(recorder.scheduled.count == 1 && recorder.scheduled[0].delay == .seconds(2), "One two second timer is set")
        let mine = Message(role: .user, text: "Which room is quietest?")
        MessageActions.copy(mine, feedback: feedback)
        try require(recorder.texts.last == mine.text, "A person's own message copies its text")
    }

    private static func copyFeedbackRefused(_ require: (Bool, String) throws -> Void) throws {
        let recorder = CopyFeedbackRecorder()
        recorder.accepts = false
        let feedback = recorder.make()
        let id = UUID()
        let outcome = feedback.copy(id) { .text("Plan for Saturday") }
        try require(outcome == .failed(reason: nil), "A refused write is a failure")
        try require(feedback.outcome(for: id) == .failed(reason: nil), "The failure shows on the control")
        try require(feedback.outcome(for: id) != .copied, "A refused write never claims Copied")
        try require(recorder.announced == ["Couldn't copy"], "The failure is announced once")
        try require(recorder.texts == ["Plan for Saturday"], "The write was attempted with the prepared text")
    }

    private static func copyFeedbackMissing(_ require: (Bool, String) throws -> Void) throws {
        let recorder = CopyFeedbackRecorder()
        let feedback = recorder.make()
        let id = "missing-version"
        let outcome = feedback.copy(id) { .unavailable(CopyOutcome.unreadableFile) }
        try require(outcome == .failed(reason: CopyOutcome.unreadableFile), "A missing source fails with its reason")
        try require(recorder.writes == 0 && recorder.log.isEmpty, "A missing source writes nothing and leaves the clipboard alone")
        try require(recorder.announced == ["Couldn't copy. The file couldn't be read."], "The reason is announced")
        try require(feedback.outcome(for: id) != .copied, "A missing source never claims Copied")
    }

    private static func copyFeedbackScope(_ require: (Bool, String) throws -> Void) throws {
        let recorder = CopyFeedbackRecorder()
        let feedback = recorder.make()
        let first = UUID()
        let second = UUID()
        feedback.copy(first) { .text("First") }
        try require(feedback.outcome(for: first) == .copied, "The copied item shows Copied")
        try require(feedback.outcome(for: second) == nil, "Another item shows nothing")
        feedback.copy(second) { .text("Second") }
        feedback.clear(except: second)
        try require(feedback.outcome(for: first) == nil && feedback.outcome(for: second) == .copied,
                    "Changing the shown item drops feedback for the others")
        feedback.clear()
        try require(feedback.shown.isEmpty, "Closing the surface drops all feedback")
    }

    private static func copyFeedbackTimer(_ require: (Bool, String) throws -> Void) throws {
        let recorder = CopyFeedbackRecorder()
        let feedback = recorder.make()
        let id = UUID()
        feedback.copy(id) { .text("Once") }
        recorder.scheduled[0].run()
        try require(feedback.outcome(for: id) == nil, "Copied clears after the delay")
        feedback.copy(id) { .text("Again") }
        feedback.copy(id) { .text("And again") }
        try require(recorder.scheduled.count == 3, "Each copy sets its own timer")
        recorder.scheduled[1].run()
        try require(feedback.outcome(for: id) == .copied, "An older timer cannot dismiss a newer result")
        recorder.scheduled[2].run()
        try require(feedback.outcome(for: id) == nil, "The newest timer clears it")
        recorder.accepts = false
        feedback.copy(id) { .text("Refused") }
        recorder.accepts = true
        feedback.copy(id) { .text("Accepted") }
        recorder.scheduled[3].run()
        try require(feedback.outcome(for: id) == .copied, "A later success replaces an earlier failure and keeps its own timer")
    }

    private static func copyFeedbackLibrary(_ require: (Bool, String) throws -> Void) throws {
        let sources = [PulseSource(n: 1, title: "Source", url: "https://example.com")]
        let document = ArtifactVersion(
            id: "document-1", artifactID: "document", ordinal: 1, sourceKey: "document", fileName: "notes.md",
            mime: "text/markdown", byteSize: 0, contentHash: "", messageID: nil,
            details: ArtifactDetails(sources: sources), createdAt: Date())
        let body = "The garden plan holds [1]."
        let recorder = CopyFeedbackRecorder()
        let feedback = recorder.make()
        recorder.watched = document.id
        var order: [String] = []
        feedback.copy(document.id) {
            order.append("prepare")
            return ArtifactCopy.source(kind: .document, version: document, data: { _ in nil }, text: { _ in body })
        }
        try require(recorder.texts == [CitationResolver.exportText(body, sources: sources)],
                    "A Library document copies the same export text as before")
        try require(order == ["prepare"] && recorder.log == ["write"] && recorder.shownDuringWrite == [nil],
                    "The source is read before the write and Copied waits for it")

        var change = document
        change.id = "change-1"
        change.details = ArtifactDetails(filePath: "/tmp/plan.txt", changeKind: .edited, sources: sources)
        feedback.copy(change.id) {
            ArtifactCopy.source(kind: .fileChange, version: change, data: { _ in nil }, text: { _ in body })
        }
        try require(recorder.texts.last == body, "A file change copies its text unchanged")

        let picture = NSImage(size: NSSize(width: 4, height: 3), flipped: false) { rect in
            NSColor.systemGreen.setFill()
            rect.fill()
            return true
        }
        guard let png = picture.pngData else { throw NativeTaskFixture.Failure.assertion("The sample picture has no bytes") }
        var image = document
        image.id = "image-1"
        let imageOutcome = feedback.copy(image.id) {
            ArtifactCopy.source(kind: .image, version: image, data: { _ in png }, text: { _ in nil })
        }
        try require(imageOutcome == .copied && recorder.images.count == 1, "An image copies as one image object")
        try require(recorder.images.first?.size == NSImage(data: png)?.size, "The image written is the saved picture")

        let before = recorder.writes
        let missing = feedback.copy(image.id) {
            ArtifactCopy.source(kind: .image, version: image, data: { _ in nil }, text: { _ in nil })
        }
        try require(missing == .failed(reason: CopyOutcome.unreadableFile) && recorder.writes == before,
                    "An unreadable file fails with its reason and writes nothing")
        let broken = feedback.copy(image.id) {
            ArtifactCopy.source(kind: .image, version: image, data: { _ in Data("not a picture".utf8) }, text: { _ in nil })
        }
        try require(broken == .failed(reason: CopyOutcome.unreadableImage) && recorder.writes == before,
                    "Bytes that are not a picture fail with their reason and write nothing")
        let unreadable = feedback.copy(document.id) {
            ArtifactCopy.source(kind: .document, version: document, data: { _ in nil }, text: { _ in nil })
        }
        try require(unreadable == .failed(reason: CopyOutcome.unreadableFile) && recorder.writes == before,
                    "An unreadable document fails with its reason and writes nothing")
    }
}
