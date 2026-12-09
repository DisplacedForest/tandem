import AppKit
import SwiftUI

struct ScheduledRunPrompt: View {
    let message: Message
    @State private var expanded = false
    @State private var rowWidth: CGFloat?
    @State private var now = Date()

    static let label = "Sent by scheduled task"
    static let showMore = "Show more"
    static let foldedLines = 2
    static let sideSpace: CGFloat = 60

    static var defaultRowWidth: CGFloat { ConversationMetrics.columnWidth - 56 }

    static func draws(_ message: Message, companionThread: Bool) -> Bool {
        message.role == .user && message.contentType == .runOrigin && !companionThread
    }

    static func textWidth(row: CGFloat) -> CGFloat {
        max(1, row - sideSpace - 2 * ConversationMetrics.bubblePaddingH)
    }

    static func lineCount(_ text: String, width: CGFloat) -> Int {
        let storage = NSTextStorage(string: text, attributes: [.font: NSFont.systemFont(ofSize: ConversationMetrics.bodySize)])
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        var lines = 0
        var index = 0
        let glyphs = layout.numberOfGlyphs
        while index < glyphs {
            var range = NSRange()
            layout.lineFragmentRect(forGlyphAt: index, effectiveRange: &range)
            index = NSMaxRange(range)
            lines += 1
        }
        if text.hasSuffix("\n") { lines += 1 }
        return lines
    }

    static func folds(_ text: String, rowWidth: CGFloat) -> Bool {
        lineCount(text, width: textWidth(row: rowWidth)) > foldedLines
    }

    private var folds: Bool { Self.folds(message.text, rowWidth: rowWidth ?? Self.defaultRowWidth) }

    var body: some View {
        VStack(spacing: 14) {
            Text(NativeScheduleClock.divider(message.createdAt, now: now, calendar: .autoupdatingCurrent, locale: .autoupdatingCurrent))
                .font(.system(size: ConversationMetrics.metaSize))
                .foregroundStyle(Theme.warmTextSecondary)
                .frame(maxWidth: .infinity)
            HStack(alignment: .top, spacing: 0) {
                Spacer(minLength: Self.sideSpace)
                VStack(alignment: .trailing, spacing: 6) {
                    Label { Text(Self.label) } icon: { InterfaceIconView(icon: .scheduled, size: InterfaceIconSize.small) }
                        .font(.system(size: ConversationMetrics.metaSize))
                        .foregroundStyle(Theme.warmTextSecondary)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(message.text)
                            .font(.system(size: ConversationMetrics.bodySize))
                            .foregroundStyle(Theme.warmTextPrimary)
                            .textSelection(.enabled)
                            .lineLimit(expanded || !folds ? nil : Self.foldedLines)
                            .fixedSize(horizontal: false, vertical: true)
                        if folds && !expanded {
                            Button { expanded = true } label: {
                                HStack(spacing: 4) {
                                    Text(Self.showMore)
                                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                                }
                                .font(.system(size: ConversationMetrics.bodySize, weight: .medium))
                                .foregroundStyle(Theme.warmTextPrimary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, ConversationMetrics.bubblePaddingH)
                    .padding(.vertical, ConversationMetrics.bubblePaddingV)
                    .background(Theme.userBubble)
                    .clipShape(RoundedRectangle(cornerRadius: ConversationMetrics.bubbleRadius, style: .continuous))
                    HStack(spacing: 10) {
                        Text(time)
                            .font(.system(size: ConversationMetrics.metaSize))
                            .foregroundStyle(Theme.warmTextSecondary)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(message.text, forType: .string)
                        } label: {
                            InterfaceIconView(icon: .copy, size: InterfaceIconSize.regular)
                                .foregroundStyle(Theme.warmTextSecondary)
                                .frame(width: 24, height: 20)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Copy message")
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
        }
        .padding(.top, 8)
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in now = Date() }
        .onAppear { now = Date() }
    }

    private var time: String {
        NativeScheduleClock.divider(message.createdAt, now: now, calendar: .autoupdatingCurrent, locale: .autoupdatingCurrent)
    }
}

enum ScheduledRunHeader: Equatable {
    case ran(Date)
    case worked(TimeInterval)
    case none

    static func kind(companionThread: Bool, ranAt: Date?, worked: TimeInterval?) -> ScheduledRunHeader {
        if companionThread { return ranAt.map(ScheduledRunHeader.ran) ?? .none }
        return worked.map(ScheduledRunHeader.worked) ?? .none
    }
}

struct ScheduledRunWorkedLine: View {
    let seconds: TimeInterval

    var body: some View {
        Text(NativeScheduleClock.worked(seconds))
            .font(.system(size: ConversationMetrics.metaSize))
            .foregroundStyle(Theme.warmTextSecondary)
    }
}
