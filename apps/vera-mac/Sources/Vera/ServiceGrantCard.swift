import SwiftUI

struct ServiceGrantCard: View {
    let grant: NativeServiceGrant
    var onAnswer: ((NativeServiceGrantAnswer) -> Void)? = nil

    static func line(_ grant: NativeServiceGrant) -> String? {
        switch grant.state {
        case .saved: return grant.saved.map(NativeServiceGrantCopy.savedLine)
        case .declined: return NativeServiceGrantCopy.declined
        case .stale: return NativeServiceGrantCopy.stale
        case .waiting:
            guard let candidate = grant.current, NativeServiceGrantCopy.question(candidate) != nil else { return NativeServiceGrantCopy.stale }
            return nil
        case .choosing: return grant.candidates.count > 1 ? nil : NativeServiceGrantCopy.stale
        }
    }

    var body: some View {
        if let text = Self.line(grant) {
            Text(verbatim: text).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if grant.state == .choosing {
            card(question: NativeServiceGrantCopy.which) { choices }
        } else if let candidate = grant.current, let question = NativeServiceGrantCopy.question(candidate) {
            card(question: question) {
                CardAnswerRow(answers: CardAnswers(), defaultApproval: false, allowApprove: onAnswer != nil, allowDecline: onAnswer != nil,
                              context: question,
                              onAllow: { onAnswer?(.allow) }, onDecline: { onAnswer?(.decline) }, onItem: { _ in })
            }
        }
    }

    enum Choices: Equatable {
        case pair([String])
        case menu([CardMenuItem])
    }

    static let chooseTitle = "Choose"

    static func choices(_ grant: NativeServiceGrant) -> Choices {
        let labels = grant.candidates.indices.map { NativeServiceGrantCopy.choice($0, in: grant.candidates) }
        guard labels.count > 2 else { return .pair(labels) }
        return .menu(labels.enumerated().map { CardMenuItem(id: String($0.offset), title: $0.element) })
    }

    private func pick(_ index: Int, _ title: String, wide: Bool) -> some View {
        Button { onAnswer?(.choose(index)) } label: {
            Text(verbatim: title).lineLimit(1).frame(maxWidth: wide ? .infinity : nil)
        }
        .buttonStyle(ConversationButtonStyle(kind: .secondary))
        .disabled(onAnswer == nil)
        .accessibilityLabel(CardSplitButton.spoken(title, context: NativeServiceGrantCopy.which))
    }

    @ViewBuilder private var choices: some View {
        let question = NativeServiceGrantCopy.which
        switch Self.choices(grant) {
        case .pair(let labels):
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    ForEach(labels.indices, id: \.self) { index in pick(index, labels[index], wide: false).fixedSize() }
                }
                VStack(spacing: 8) {
                    ForEach(labels.indices, id: \.self) { index in pick(index, labels[index], wide: true) }
                }
            }
        case .menu(let items):
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                CardSplitButton(title: CardAnswers().declineTitle, kind: .secondary, enabled: onAnswer != nil, context: question, items: [],
                                onPrimary: { onAnswer?(.decline) }, onItem: { _ in })
                Menu {
                    ForEach(items) { item in
                        Button(item.title) { if let index = Int(item.id) { onAnswer?(.choose(index)) } }
                            .accessibilityLabel(CardSplitButton.spoken(item.title, context: question))
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(Self.chooseTitle).font(.system(size: 12, weight: .semibold))
                        InterfaceIconView(icon: .expand, size: InterfaceIconSize.mark).accessibilityHidden(true)
                    }
                    .foregroundStyle(Theme.onSage)
                    .padding(.horizontal, 14).frame(height: CardSplitButton.height)
                    .background(Capsule().fill(Theme.sage))
                    .clipShape(Capsule())
                }
                .menuStyle(.button)
                .buttonStyle(CardSegmentStyle())
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(onAnswer == nil)
                .opacity(onAnswer == nil ? 0.45 : 1)
                .accessibilityLabel(CardSplitButton.spoken(Self.chooseTitle, context: question))
            }
        }
    }

    private func card(question: String, @ViewBuilder answers: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                InterfaceIconView(icon: .needsYou, size: InterfaceIconSize.row).foregroundStyle(Theme.sage)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Theme.sage.opacity(0.16)))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: question)
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.warmTextPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text(verbatim: NativeServiceGrantCopy.saidLine(grant)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .font(.system(size: 12)).foregroundStyle(Theme.warmTextPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.conversationBackground))
                    if grant.failed {
                        Text(NativeCardChoices.notSaved)
                            .font(.system(size: ConversationMetrics.metaSize)).foregroundStyle(Theme.warmTextSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
            }
            answers()
        }
        .padding(14)
        .frame(maxWidth: 560, alignment: .leading)
        .background(Theme.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: ConversationMetrics.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: ConversationMetrics.cardRadius, style: .continuous)
            .stroke(Theme.cardStroke, lineWidth: 1))
    }
}
