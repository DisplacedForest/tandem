import SwiftUI

struct ChatContextReading: Equatable {
    enum Kind: Int, CaseIterable, Sendable {
        case messages, results, tools, instructions, rules, reply, free

        var name: String {
            switch self {
            case .messages: "Messages"
            case .results: "Tool results"
            case .tools: "Tools"
            case .instructions: "Instructions"
            case .rules: "Your rules"
            case .reply: "Kept for the reply"
            case .free: "Free"
            }
        }

        var color: Color {
            switch self {
            case .messages: Color(light: "#3D6FB6", dark: "#7FA8E0")
            case .results: Color(light: "#8A5BB5", dark: "#B596DB")
            case .tools: Color(light: "#B5722A", dark: "#E0A766")
            case .instructions: Color(light: "#2F8F86", dark: "#74C7BE")
            case .rules: Color(light: "#B5485A", dark: "#E08C9A")
            case .reply: Color(light: "#8A8A8A", dark: "#8F8F8F")
            case .free: Color(light: "#D5D5D5", dark: "#444444")
            }
        }
    }

    struct Row: Equatable, Identifiable {
        let kind: Kind
        let tokens: Int
        let share: Double?
        var id: Int { kind.rawValue }
        var shown: Int { ChatContextReading.rounded(tokens) }
    }

    struct Choice: Equatable, Identifiable {
        let tokens: Int?
        let label: String
        var id: Int { tokens ?? 0 }
    }

    static let steps = [8_000, 16_000, 32_000, 64_000, 128_000]
    static let ringShare = 0.5
    static let soonShare = 0.9
    static let title = "Context"
    static let pickerTitle = "Compact at"
    static let pickerLine = "Lower keeps the conversation shorter. Older messages are summarized sooner."
    static let soonLine = "Compacts soon"
    static let compactNow = "Compact now"
    static let unknownLine = "This model's server doesn't say how much it can hold."

    let usedTokens: Int
    let totalTokens: Int?
    let percent: Int?
    let fill: Double
    let showsRing: Bool
    let soon: Bool
    let rows: [Row]
    let choices: [Choice]
    let chosen: Int?

    static func tokens(bytes: Int) -> Int {
        max(0, bytes) / NativeResourcePolicy.charactersPerToken
    }

    static func rounded(_ tokens: Int) -> Int {
        tokens < 100 ? tokens : (tokens + 50) / 100 * 100
    }

    static func amount(_ tokens: Int) -> String {
        rounded(tokens).formatted(.number.grouping(.automatic))
    }

    static let counted: Set<Kind> = [.messages, .results, .tools, .instructions, .rules]

    var shownUsed: Int { rows.filter { Self.counted.contains($0.kind) }.reduce(0) { $0 + $1.shown } }

    static func share(_ value: Double) -> String {
        let percent = value * 100
        return percent > 0 && percent < 1 ? "Under 1%" : "\(Int(percent.rounded()))%"
    }

    init(_ budget: NativeChatBudget, chosen: Int?) {
        let picked = chosen.flatMap { $0 > 0 ? $0 : nil }
        let used = Self.tokens(bytes: budget.used)
        let total = budget.windowTokens
        usedTokens = used
        totalTokens = total
        percent = total.map { $0 > 0 ? min(100, Int((Double(used) / Double($0) * 100).rounded())) : 0 }
        let point = budget.compactRoom ?? NativeChatBudget.bytes(tokens: NativeChatBudget.compactMostTokens)
        fill = point > 0 ? min(1, Double(budget.used) / Double(point)) : 0
        showsRing = fill >= Self.ringShare
        soon = budget.compactRoom != nil && fill >= Self.soonShare
        self.chosen = picked

        var parts: [(Kind, Int)] = [
            (.messages, Self.tokens(bytes: budget.history + budget.latest)),
            (.results, Self.tokens(bytes: budget.results)),
            (.tools, Self.tokens(bytes: budget.tools)),
            (.instructions, Self.tokens(bytes: budget.system)),
            (.rules, Self.tokens(bytes: budget.rules)),
        ]
        parts.sort { $0.1 > $1.1 }
        if let total, let reply = budget.replyTokens {
            let kept = min(reply, total)
            parts.append((.reply, kept))
            parts.append((.free, max(0, total - kept - used)))
        }
        rows = parts.filter { $0.1 > 0 }.map { kind, tokens in
            Row(kind: kind, tokens: tokens, share: total.flatMap { $0 > 0 ? Double(tokens) / Double($0) : nil })
        }

        let automatic: Int? = budget.room.map { room in
            min(NativeChatBudget.compactDefault(room: room, fixed: budget.system + budget.rules + budget.tools), total ?? Int.max)
        }
        var offered = Self.steps.filter { step in total.map { step <= $0 } ?? true }
        if let picked, !offered.contains(picked) { offered = (offered + [picked]).sorted() }
        choices = [Choice(tokens: nil, label: automatic.map { "Automatic (\(Self.amount($0)))" } ?? "Automatic")]
            + offered.map { step in
                let plain = step.formatted(.number.grouping(.automatic))
                guard step == picked, let applies = budget.compactRoom.map(Self.tokens(bytes:)), applies < step else { return Choice(tokens: step, label: plain) }
                return Choice(tokens: step, label: "\(plain) (\(applies.formatted(.number.grouping(.automatic))) with this model)")
            }
    }

    var usedLine: String {
        let used = shownUsed.formatted(.number.grouping(.automatic))
        guard let totalTokens else { return "About \(used) tokens used" }
        return "About \(used) of \(totalTokens.formatted(.number.grouping(.automatic))) tokens"
    }

    var percentLine: String? { percent.map { "\($0)% used" } }

    var ringLabel: String {
        "Conversation is \(Int((fill * 100).rounded())) percent of the way to compacting"
    }

    var chosenLabel: String {
        choices.first { $0.tokens == chosen }?.label ?? choices[0].label
    }
}

struct ChatContextRing: View {
    let reading: ChatContextReading

    var body: some View {
        ZStack {
            Circle().stroke(Theme.hairline, lineWidth: 3)
            Circle().trim(from: 0, to: reading.fill)
                .stroke(reading.soon ? Theme.textPrimary : Theme.textSecondary, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 18, height: 18)
        .frame(width: ComposerControlGlyph.sendSize, height: ComposerControlGlyph.sendSize)
        .contentShape(Rectangle())
    }
}

struct ChatContextControl: View {
    let reading: ChatContextReading
    var status: (text: String, working: Bool)? = nil
    var busy = false
    let onChoose: (Int?) -> Void
    let onCompact: () -> Void
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: { ChatContextRing(reading: reading) }
            .buttonStyle(.plain)
            .keyboardShortcut("k", modifiers: [.command, .shift])
            .help(reading.soon ? ChatContextReading.soonLine : ChatContextReading.title)
            .accessibilityLabel(reading.ringLabel)
            .popover(isPresented: $showing, arrowEdge: .top) {
                ChatContextPanel(reading: reading, status: status, busy: busy, onChoose: onChoose, onCompact: onCompact)
            }
    }
}

struct ChatContextPanel: View {
    let reading: ChatContextReading
    var still = false
    var status: (text: String, working: Bool)? = nil
    var busy = false
    let onChoose: (Int?) -> Void
    let onCompact: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(ChatContextReading.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textPrimary)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    if let percent = reading.percentLine {
                        Text(percent).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textPrimary)
                    }
                    Spacer(minLength: 12)
                    Text(reading.usedLine).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                }
                if reading.totalTokens != nil {
                    bar
                } else {
                    Text(ChatContextReading.unknownLine).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(ChatContextReading.pickerTitle).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.textPrimary)
                    Spacer(minLength: 12)
                    picker
                }
                Text(ChatContextReading.pickerLine).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Rectangle().fill(Theme.hairline).frame(height: 1)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(reading.rows) { row in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 2).fill(row.kind.color).frame(width: 9, height: 9)
                        Text(row.kind.name).font(.system(size: 12)).foregroundStyle(Theme.textPrimary)
                        Spacer(minLength: 12)
                        Text(row.shown.formatted(.number.grouping(.automatic))).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.textSecondary)
                        if let share = row.share {
                            Text(ChatContextReading.share(share)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.textSecondary)
                                .frame(width: 58, alignment: .trailing)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            Rectangle().fill(Theme.hairline).frame(height: 1)
            HStack(spacing: 8) {
                if let status {
                    Text(status.text).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                } else if reading.soon {
                    Text(ChatContextReading.soonLine).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.textPrimary)
                }
                Spacer(minLength: 12)
                Button(action: onCompact) {
                    Text(ChatContextReading.compactNow).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.textPrimary)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.surfaceHover))
                }
                .buttonStyle(.plain)
                .disabled(busy || status?.working == true)
                .opacity(busy || status?.working == true ? 0.5 : 1)
            }
        }
        .padding(14)
        .frame(width: 320, alignment: .leading)
    }

    private var bar: some View {
        GeometryReader { proxy in
            HStack(spacing: 1) {
                ForEach(reading.rows) { row in
                    Rectangle().fill(row.kind.color).frame(width: max(1, proxy.size.width * (row.share ?? 0) - 1))
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: 6)
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }

    @ViewBuilder private var picker: some View {
        if still {
            HStack(spacing: 4) {
                Text(reading.chosenLabel).font(.system(size: 12)).foregroundStyle(Theme.textPrimary)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.textSecondary)
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.surfaceHover))
        } else {
            Picker(ChatContextReading.pickerTitle, selection: Binding(get: { reading.chosen ?? 0 }, set: { onChoose($0 == 0 ? nil : $0) })) {
                ForEach(reading.choices) { choice in
                    Text(choice.label).tag(choice.tokens ?? 0)
                }
            }
            .labelsHidden().pickerStyle(.menu).fixedSize()
        }
    }
}
