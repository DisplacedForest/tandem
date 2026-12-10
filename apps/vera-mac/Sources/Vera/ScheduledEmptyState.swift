import SwiftUI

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
    static let iconSize: CGFloat = 38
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
    static let cardTitleSize: CGFloat = 15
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
        VStack(spacing: 0) {
            Image(systemName: AppSection.scheduled.icon)
                .font(.system(size: Look.iconSize, weight: .light))
                .foregroundStyle(Look.muted)
                .frame(height: Look.iconSize)
            Text(Self.title)
                .font(.system(size: Look.titleSize, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .padding(.top, Look.iconToTitle)
            CompanionNamedText(template: Self.line)
                .font(.system(size: Look.lineSize))
                .foregroundStyle(Look.muted)
                .multilineTextAlignment(.center)
                .padding(.top, Look.titleToLine)
            LazyVGrid(columns: [GridItem(.fixed(Look.cardWidth), spacing: Look.columnGap), GridItem(.fixed(Look.cardWidth))],
                      spacing: Look.rowGap) {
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
            .padding(.top, Look.lineToCards)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.conversationBackground)
    }

    private func start(_ suggestion: ScheduledSuggestion) {
        starting = suggestion.id
        DispatchQueue.main.async {
            store.startSuggestion(suggestion.sent)
            starting = nil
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
            VStack(alignment: .leading, spacing: 4) {
                Text(suggestion.title).font(.system(size: Look.cardTitleSize)).foregroundStyle(Theme.textPrimary)
                Text(starting ? ScheduledEmptyState.starting : suggestion.prompt).font(.system(size: Look.lineSize)).foregroundStyle(Look.muted)
                    .fixedSize(horizontal: false, vertical: true)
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
