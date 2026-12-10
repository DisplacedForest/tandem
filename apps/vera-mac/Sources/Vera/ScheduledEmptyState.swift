import SwiftUI
import AppKit

struct ScheduledSuggestion: Identifiable, Equatable, Sendable {
    let title: String
    let prompt: String
    let symbol: String
    var sends: String? = nil

    var sent: String { sends ?? prompt }

    var id: String { title }

    static let all: [ScheduledSuggestion] = [
        ScheduledSuggestion(title: "Find weekend reads", prompt: "Send me a great article to read every Saturday.", symbol: "book"),
        ScheduledSuggestion(title: "Price alerts", prompt: "Check prices daily and alert me when my item costs less.", symbol: "tag",
                            sends: "Check the price of the item I want every day and let me know when it drops. Include the old price, new price, and a link to the offer."),
        ScheduledSuggestion(title: "Find concerts", prompt: "Check weekly for new concerts that match my taste.", symbol: "ticket"),
        ScheduledSuggestion(title: "Plan my weekend", prompt: "Send me local weekend ideas every Thursday.", symbol: "party.popper"),
    ]
}

enum ScheduledEmptyLook {
    static let iconWidth: CGFloat = 41
    static let iconHeight: CGFloat = 39.5
    static let iconStroke: CGFloat = 3.25
    static let promptPitch: CGFloat = 20
    static let titleToPrompt: CGFloat = 25.5
    static var promptWidth: CGFloat { cardWidth - cardTextLead - cardTrailing }
    static let titleSize: CGFloat = 17.5
    static let lineSize: CGFloat = 14
    static let iconToTitle: CGFloat = 18.5
    static let titleToLine: CGFloat = 6.5
    static let lineToCards: CGFloat = 45.5
    static let cardWidth: CGFloat = 360
    static let cardHeight: CGFloat = 122
    static let columnGap: CGFloat = 21.5
    static let rowGap: CGFloat = 20
    static let cardRadius: CGFloat = 15
    static let cardIconSize: CGFloat = 20
    static let cardIconLead: CGFloat = 19
    static let cardTextLead: CGFloat = 54
    static let cardTitleSize: CGFloat = 16
    static let cardTrailing: CGFloat = 12
    static let dash: [CGFloat] = [3, 2]
    static let muted = Color(light: "#8B8B8B", dark: "#828282")
    static let border = Color(light: "#E6E6E6", dark: "#292929")
}

struct ScheduledEmptyState: View {
    @EnvironmentObject var store: ChatStore
    @Environment(\.renderSafe) private var renderSafe
    @State private var starting: String?
    private typealias Look = ScheduledEmptyLook
    static let title = "Schedule a task"
    static let starting = "Starting..."
    static let line = "{name} can take care of ongoing tasks so you don’t have to."

    var body: some View {
        ViewThatFits(in: .vertical) {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            ShotSafeScroll(renderSafe: renderSafe) {
                content.frame(maxWidth: .infinity).padding(.vertical, Look.lineToCards)
            }
        }
        .background(Theme.conversationBackground)
    }

    private var content: some View {
        VStack(spacing: 0) {
            ScheduledCalendarCheck()
                .stroke(Look.muted, style: StrokeStyle(lineWidth: Look.iconStroke, lineCap: .round, lineJoin: .round))
                .overlay { ScheduledCalendarBand().fill(Look.muted) }
                .frame(width: Look.iconWidth, height: Look.iconHeight)
            Text(Self.title)
                .font(.system(size: Look.titleSize, weight: .light))
                .foregroundStyle(Theme.textPrimary)
                .padding(.top, Look.iconToTitle)
            CompanionNamedText(template: Self.line)
                .font(.system(size: Look.lineSize))
                .foregroundStyle(Look.muted)
                .multilineTextAlignment(.center)
                .padding(.top, Look.titleToLine)
            ViewThatFits(in: .horizontal) {
                grid([GridItem(.fixed(Look.cardWidth), spacing: Look.columnGap), GridItem(.fixed(Look.cardWidth))])
                grid([GridItem(.fixed(Look.cardWidth))])
            }
            .padding(.top, Look.lineToCards)
        }
    }

    private func grid(_ columns: [GridItem]) -> some View {
        LazyVGrid(columns: columns, spacing: Look.rowGap) {
            ForEach(ScheduledSuggestion.all) { suggestion in
                if renderSafe {
                    ScheduledSuggestionCard(suggestion: suggestion)
                } else {
                    Button { start(suggestion) } label: {
                        ScheduledSuggestionCard(suggestion: suggestion, starting: starting == suggestion.id)
                    }
                    .buttonStyle(.plain)
                    .disabled(starting != nil)
                }
            }
        }
    }

    private func start(_ suggestion: ScheduledSuggestion) {
        withAnimation {
            starting = suggestion.id
        } completion: {
            starting = nil
            guard store.section == .scheduled, store.selectedScheduleID == nil, store.suggestionChatID == nil else { return }
            store.startSuggestion(suggestion.sent)
        }
    }
}

struct ScheduledSuggestionCard: View {
    private typealias Look = ScheduledEmptyLook
    let suggestion: ScheduledSuggestion
    var starting = false

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            Group {
                if starting {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: suggestion.symbol)
                        .font(.system(size: Look.cardIconSize * 0.8))
                        .foregroundStyle(Look.muted)
                }
            }
                .frame(width: Look.cardIconSize, height: Look.cardIconSize)
                .padding(.leading, Look.cardIconLead)
                .frame(width: Look.cardTextLead, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                Text(suggestion.title).font(.system(size: Look.cardTitleSize)).foregroundStyle(Theme.textPrimary)
                    .frame(height: Look.titleToPrompt, alignment: .topLeading)
                ForEach(Array(ScheduledLines.greedy(starting ? ScheduledEmptyState.starting : suggestion.prompt,
                                                    size: Look.lineSize, width: Look.promptWidth).enumerated()), id: \.offset) { _, line in
                    Text(line).font(.system(size: Look.lineSize)).foregroundStyle(Look.muted).lineLimit(1)
                        .frame(height: Look.promptPitch, alignment: .topLeading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, Look.cardTrailing)
        }
        .frame(width: Look.cardWidth, height: Look.cardHeight)
        .overlay(RoundedRectangle(cornerRadius: Look.cardRadius, style: .continuous)
            .strokeBorder(Look.border, style: StrokeStyle(lineWidth: 1, dash: Look.dash)))
        .contentShape(RoundedRectangle(cornerRadius: Look.cardRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

enum ScheduledLines {
    @MainActor private static var cache: [String: [String]] = [:]

    @MainActor static func greedy(_ text: String, size: CGFloat, width: CGFloat) -> [String] {
        let key = "\(size)|\(width)|\(text)"
        if let known = cache[key] { return known }
        let font = NSFont.systemFont(ofSize: size)
        var lines: [String] = []
        var current = ""
        for word in text.split(separator: " ", omittingEmptySubsequences: true).map(String.init) {
            let trial = current.isEmpty ? word : current + " " + word
            if current.isEmpty || (trial as NSString).size(withAttributes: [.font: font]).width <= width {
                current = trial
            } else {
                lines.append(current)
                current = word
            }
        }
        if !current.isEmpty { lines.append(current) }
        cache[key] = lines
        return lines
    }
}

struct ScheduledCalendarCheck: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 41, sy = rect.height / 39.5
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy) }
        var path = Path()
        path.addRoundedRect(in: CGRect(origin: p(3.9, 5.4), size: CGSize(width: 33.2 * sx, height: 31.7 * sy)),
                            cornerSize: CGSize(width: 4.4 * sx, height: 4.4 * sy), style: .continuous)
        path.move(to: p(12.75, 2.6)); path.addLine(to: p(12.75, 10.4))
        path.move(to: p(28.75, 2.6)); path.addLine(to: p(28.75, 10.4))
        path.move(to: p(12.75, 22.75)); path.addLine(to: p(18, 28)); path.addLine(to: p(25.5, 16))
        return path
    }
}

struct ScheduledCalendarBand: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 41, sy = rect.height / 39.5
        return Path(CGRect(x: rect.minX + 3.9 * sx, y: rect.minY + 5.4 * sy, width: 33.2 * sx, height: 2.2 * sy))
    }
}
