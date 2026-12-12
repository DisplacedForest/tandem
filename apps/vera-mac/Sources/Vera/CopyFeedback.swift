import AppKit
import SwiftUI

enum CopyOutcome: Equatable, Sendable {
    case copied
    case failed(reason: String?)

    static let copiedText = "Copied"
    static let failedText = "Couldn't copy"
    static let unreadableFile = "The file couldn't be read."
    static let unreadableImage = "The image couldn't be read."

    static var shownStrings: [String] {
        [copiedText, failedText, CopyOutcome.failed(reason: unreadableFile).text, CopyOutcome.failed(reason: unreadableImage).text]
    }

    var text: String {
        switch self {
        case .copied: Self.copiedText
        case .failed(let reason): reason.map { Self.failedText + ". " + $0 } ?? Self.failedText
        }
    }

    var lasts: Duration {
        switch self {
        case .copied: .seconds(2)
        case .failed: .seconds(2)
        }
    }
}

enum CopySource {
    case text(String)
    case image(NSImage)
    case unavailable(String?)
}

struct CopyClipboard {
    let writeText: @MainActor (String) -> Bool
    let writeImage: @MainActor (NSImage) -> Bool

    @MainActor static var system: CopyClipboard {
        CopyClipboard(
            writeText: { text in
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                return pasteboard.setString(text, forType: .string)
            },
            writeImage: { image in
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                return pasteboard.writeObjects([image])
            })
    }
}

@MainActor
@Observable
final class CopyFeedback {
    struct Entry: Equatable {
        let outcome: CopyOutcome
        let token: Int
    }

    typealias Schedule = @MainActor (Duration, @escaping @MainActor @Sendable () -> Void) -> Void
    typealias Announce = @MainActor (String) -> Void

    private(set) var shown: [AnyHashable: Entry] = [:]
    @ObservationIgnored private var issued = 0
    private let clipboard: CopyClipboard
    private let schedule: Schedule
    private let announce: Announce

    init(clipboard: CopyClipboard? = nil, schedule: Schedule? = nil, announce: Announce? = nil) {
        self.clipboard = clipboard ?? .system
        self.schedule = schedule ?? Self.later
        self.announce = announce ?? Self.post
    }

    static func later(_ delay: Duration, _ run: @escaping @MainActor @Sendable () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: delay)
            run()
        }
    }

    static func post(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
    }

    @discardableResult
    func copy(_ id: AnyHashable, _ prepare: () -> CopySource) -> CopyOutcome {
        let outcome: CopyOutcome
        switch prepare() {
        case .unavailable(let reason):
            outcome = .failed(reason: reason)
        case .text(let text):
            outcome = clipboard.writeText(text) ? .copied : .failed(reason: nil)
        case .image(let image):
            outcome = clipboard.writeImage(image) ? .copied : .failed(reason: nil)
        }
        show(outcome, for: id)
        announce(outcome.text)
        return outcome
    }

    func outcome(for id: AnyHashable) -> CopyOutcome? { shown[id]?.outcome }

    func clear() {
        if !shown.isEmpty { shown = [:] }
    }

    func clear(except id: AnyHashable) {
        guard shown.keys.contains(where: { $0 != id }) else { return }
        shown = shown.filter { $0.key == id }
    }

    func expire(_ token: Int) {
        guard let key = shown.first(where: { $0.value.token == token })?.key else { return }
        shown[key] = nil
    }

    private func show(_ outcome: CopyOutcome, for id: AnyHashable) {
        issued += 1
        let token = issued
        shown[id] = Entry(outcome: outcome, token: token)
        schedule(outcome.lasts) { [weak self] in self?.expire(token) }
    }
}

enum CopyFeedbackPlacement: Equatable {
    case before
    case after
    case corner(trailing: Bool)
}

struct CopyFeedbackBadge: View {
    let outcome: CopyOutcome

    var body: some View {
        Text(outcome.text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(outcome == .copied ? Theme.textSecondary : Theme.attention)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(Theme.surface))
            .overlay(Capsule().stroke(Theme.cardStroke, lineWidth: 1))
    }
}

struct CopyFeedbackMark: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let feedback: CopyFeedback
    let id: AnyHashable
    let placement: CopyFeedbackPlacement

    func body(content: Content) -> some View {
        let outcome = feedback.outcome(for: id)
        content
            .overlay(alignment: alignment) {
                if let outcome {
                    placed(CopyFeedbackBadge(outcome: outcome)).transition(reduceMotion ? .identity : .opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: outcome)
    }

    private var alignment: Alignment {
        switch placement {
        case .before, .after: .topLeading
        case .corner(let trailing): trailing ? .bottomTrailing : .bottomLeading
        }
    }

    @ViewBuilder
    private func placed(_ badge: CopyFeedbackBadge) -> some View {
        let gap: CGFloat = 8
        switch placement {
        case .before:
            GeometryReader { control in
                badge.frame(width: 0, height: control.size.height, alignment: .trailing).offset(x: -gap)
            }
        case .after:
            GeometryReader { control in
                badge.frame(width: 0, height: control.size.height, alignment: .leading).offset(x: control.size.width + gap)
            }
        case .corner(let trailing):
            badge.padding(trailing ? .trailing : .leading, 12).offset(y: MessageActionsMetrics.markOverhang)
        }
    }
}

extension View {
    func copyFeedback(_ feedback: CopyFeedback, id: AnyHashable, placement: CopyFeedbackPlacement) -> some View {
        modifier(CopyFeedbackMark(feedback: feedback, id: id, placement: placement))
    }
}
