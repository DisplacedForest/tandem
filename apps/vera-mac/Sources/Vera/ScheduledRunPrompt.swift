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

    @MainActor private static var measured: [String: Bool] = [:]

    @MainActor static func folds(_ text: String, rowWidth: CGFloat) -> Bool {
        let key = "\(Int(rowWidth.rounded()))|\(text)"
        if let known = measured[key] { return known }
        let folded = lineCount(text, width: textWidth(row: rowWidth)) > foldedLines
        measured[key] = folded
        return folded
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

struct ScheduledRunStepRow: Equatable {
    let step: NativeRunStep
    let count: Int
}

enum ScheduledRunSteps {
    static func grouped(_ steps: [NativeRunStep]) -> [ScheduledRunStepRow] {
        var rows: [ScheduledRunStepRow] = []
        for step in steps {
            if let last = rows.last, last.step == step {
                rows[rows.count - 1] = ScheduledRunStepRow(step: step, count: last.count + 1)
            } else {
                rows.append(ScheduledRunStepRow(step: step, count: 1))
            }
        }
        return rows
    }

    static func line(_ row: ScheduledRunStepRow) -> String {
        row.count > 1 ? "\(row.step.line) \u{00B7} \(row.count) calls" : row.step.line
    }

    static func listed(_ names: [String]) -> String {
        guard let last = names.last else { return "" }
        guard names.count > 1 else { return last }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }

    static func toolName(_ id: String) -> String? {
        NativeChatToolCatalog.tools.first { $0.id == id }?.name
    }

    static func summary(_ steps: [NativeRunStep], name: (String) -> String? = toolName) -> String? {
        guard !steps.isEmpty else { return nil }
        var services: [String] = []
        var tools: [String] = []
        var commands = false
        for step in steps {
            if step.isCommand {
                commands = true
                continue
            }
            if let service = step.service {
                if !services.contains(service) { services.append(service) }
                continue
            }
            let shown = name(step.tool) ?? String(step.line.split(separator: ":", maxSplits: 1).first ?? Substring(step.line))
            let lowered = shown.prefix(1).lowercased() + shown.dropFirst()
            if !tools.contains(lowered) { tools.append(lowered) }
        }
        var parts = tools
        if !services.isEmpty {
            let named = listed(services) + (services.count == 1 ? " integration" : " integrations")
            parts.append(tools.isEmpty ? named : "the " + named)
        }
        guard !parts.isEmpty else { return "Ran commands" }
        return "Used " + listed(parts) + (commands ? ", ran commands" : "")
    }
}

struct ScheduledRunStepIcon: View {
    let icon: String?
    var command = false

    var body: some View {
        Group {
            if command {
                InterfaceIconView(icon: .terminal, size: InterfaceIconSize.small)
                    .foregroundStyle(Theme.warmTextSecondary)
                    .frame(width: 16, height: 16)
            } else if let icon {
                IntegrationsEntryIcon(name: icon, size: 16)
            } else {
                InterfaceIconView(icon: .done, size: InterfaceIconSize.small)
                    .foregroundStyle(Theme.warmTextSecondary)
                    .frame(width: 16, height: 16)
            }
        }
    }
}

struct ScheduledRunWorkedLine: View {
    let seconds: TimeInterval
    var steps: [NativeRunStep] = []
    var icon: (String?) -> String? = { _ in nil }
    var startsOpen = false
    var listStartsOpen = false
    @State private var open: Bool?
    @State private var listOpen: Bool?
    @State private var hovering = false

    private var isOpen: Bool { open ?? startsOpen }
    private var isListOpen: Bool { listOpen ?? listStartsOpen }

    private var worked: some View {
        Text(NativeScheduleClock.worked(seconds))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if steps.isEmpty {
                worked
            } else {
                Button { open = !isOpen } label: {
                    HStack(spacing: 6) {
                        worked
                        Image(systemName: isOpen ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if isOpen, let summary = ScheduledRunSteps.summary(steps) {
                    Button { listOpen = !isListOpen } label: {
                        HStack(spacing: 8) {
                            ScheduledRunStepIcon(icon: icon(steps.first?.service), command: steps.first?.isCommand == true)
                            Text(summary)
                            if isListOpen || hovering {
                                Image(systemName: isListOpen ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold))
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering = $0 }
                    if isListOpen {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(ScheduledRunSteps.grouped(steps).enumerated()), id: \.offset) { _, row in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    ScheduledRunStepIcon(icon: icon(row.step.service), command: row.step.isCommand)
                                    Text(ScheduledRunSteps.line(row)).lineLimit(1).truncationMode(.tail)
                                }
                            }
                        }
                        .padding(.leading, 14)
                        .overlay(alignment: .leading) { Rectangle().fill(Theme.hairline).frame(width: 1) }
                        .padding(.leading, 7)
                    }
                }
            }
        }
        .font(.system(size: ConversationMetrics.metaSize))
        .foregroundStyle(Theme.warmTextSecondary)
    }
}

private struct ScheduledStepsShownKey: EnvironmentKey {
    static let defaultValue = 0
}

extension EnvironmentValues {
    var scheduledStepsShown: Int {
        get { self[ScheduledStepsShownKey.self] }
        set { self[ScheduledStepsShownKey.self] = newValue }
    }
}
