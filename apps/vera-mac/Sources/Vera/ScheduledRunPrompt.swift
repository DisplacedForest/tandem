import AppKit
import SwiftUI

struct ScheduledRunPrompt: View {
    let message: Message
    @State private var expanded = false
    @State private var measured: (width: CGFloat, folds: Bool)?
    @State private var now = Date()
    @State private var copies = CopyFeedback()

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

    @MainActor static func folds(_ text: String, rowWidth: CGFloat) -> Bool {
        lineCount(text, width: textWidth(row: rowWidth)) > foldedLines
    }

    private var folds: Bool { measured?.folds ?? Self.folds(message.text, rowWidth: Self.defaultRowWidth) }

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
                            let text = message.text
                            copies.copy(message.id) { .text(text) }
                        } label: {
                            InterfaceIconView(icon: copies.outcome(for: message.id) == .copied ? .tick : .copy, size: InterfaceIconSize.regular)
                                .foregroundStyle(Theme.warmTextSecondary)
                                .frame(width: 24, height: 20)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Copy message")
                    }
                    .copyFeedback(copies, id: message.id, placement: .before)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                guard measured?.width != width else { return }
                measured = (width, Self.folds(message.text, rowWidth: width))
            }
        }
        .padding(.top, 8)
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in now = Date() }
        .onAppear { now = Date() }
    }

    private var time: String {
        NativeScheduleClock.time(message.createdAt, calendar: .autoupdatingCurrent, locale: .autoupdatingCurrent)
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
        row.count > 1 ? "\(row.step.shown) \u{00B7} \(row.count) calls" : row.step.shown
    }

    static func lead(_ steps: [NativeRunStep]) -> NativeRunStep? {
        steps.first { $0.service != nil } ?? steps.first { !$0.isCommand } ?? steps.first
    }

    static func builtInIcon(_ tool: String) -> InterfaceIcon {
        switch tool {
        case NativeCommandTools.toolID: return .terminal
        case NativeWebTools.searchToolID: return .search
        case NativeWebTools.fetchToolID: return .link
        case NativeWebTools.researchToolID: return .research
        case NativeFolderTools.toolID: return .folder
        case NativeImageTools.toolID: return .image
        case "apple-reminders": return .reminders
        default: return .tool
        }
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
            let shown = name(step.tool) ?? step.line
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

enum ScheduledRunLook {
    static let size = ConversationMetrics.bodySize
    static let muted = Color(light: "#8B8B8B", dark: "#828282")
    static let rule = Color(light: "#E6E6E6", dark: "#292929")
    static let headerGap = (2.59 - 1.19) * size
    static let stepGap = (2.31 - 1.19) * size
    static let after = (2.79 - 1.19) * size - 8
    static let summaryIcon = 0.98 * size
    static let stepIcon = 0.91 * size
    static let summaryText = 1.68 * size
    static let stepLead = 1.75 * size
    static let stepText = 3.36 * size
    static let ruleLead = 0.52 * size
    static let chevron = 0.6 * size
    static let chevronGap = 0.45 * size
}

struct ScheduledRunStepIcon: View {
    let step: NativeRunStep
    let icon: String?
    let size: CGFloat

    var body: some View {
        Group {
            if step.service != nil, let icon {
                IntegrationsEntryIcon(name: icon, size: size)
            } else {
                InterfaceIconView(icon: step.service != nil ? .plugins : ScheduledRunSteps.builtInIcon(step.tool), size: size)
                    .foregroundStyle(ScheduledRunLook.muted)
            }
        }
        .frame(width: size, height: size)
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

    private typealias Look = ScheduledRunLook
    private var isOpen: Bool { open ?? startsOpen }
    private var isListOpen: Bool { listOpen ?? listStartsOpen }

    private func chevron(_ down: Bool) -> some View {
        Image(systemName: down ? "chevron.down" : "chevron.right")
            .font(.system(size: Look.chevron, weight: .medium))
            .frame(width: Look.chevron, height: Look.chevron)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if steps.isEmpty {
                Text(NativeScheduleClock.worked(seconds))
            } else {
                Button { open = !isOpen } label: {
                    HStack(spacing: Look.chevronGap) {
                        Text(NativeScheduleClock.worked(seconds))
                        chevron(isOpen)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if isOpen, let summary = ScheduledRunSteps.summary(steps), let lead = ScheduledRunSteps.lead(steps) {
                    Button { listOpen = !isListOpen } label: {
                        HStack(spacing: 0) {
                            ScheduledRunStepIcon(step: lead, icon: icon(lead.service), size: Look.summaryIcon)
                                .frame(width: Look.summaryText, alignment: .leading)
                            Text(summary).lineLimit(1)
                            chevron(isListOpen).padding(.leading, Look.chevronGap).opacity(isListOpen || hovering ? 1 : 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering = $0 }
                    .padding(.top, Look.headerGap)
                    if isListOpen {
                        VStack(alignment: .leading, spacing: Look.stepGap) {
                            ForEach(Array(ScheduledRunSteps.grouped(steps).enumerated()), id: \.offset) { _, row in
                                HStack(spacing: 0) {
                                    ScheduledRunStepIcon(step: row.step, icon: icon(row.step.service), size: Look.stepIcon)
                                        .frame(width: Look.stepText - Look.stepLead, alignment: .leading)
                                    Text(ScheduledRunSteps.line(row)).lineLimit(1).truncationMode(.tail)
                                }
                            }
                        }
                        .padding(.leading, Look.stepLead)
                        .overlay(alignment: .topLeading) {
                            Rectangle().fill(Look.rule).frame(width: 1)
                                .padding(.vertical, -2)
                                .padding(.leading, Look.ruleLead)
                        }
                        .padding(.top, Look.stepGap)
                    }
                }
            }
        }
        .font(.system(size: Look.size))
        .foregroundStyle(Look.muted)
        .padding(.bottom, Look.after)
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

private struct ScheduleChatKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var scheduleChat: Bool {
        get { self[ScheduleChatKey.self] }
        set { self[ScheduleChatKey.self] = newValue }
    }
}
