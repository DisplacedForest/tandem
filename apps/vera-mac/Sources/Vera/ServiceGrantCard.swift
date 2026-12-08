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

    private var choices: some View {
        let question = NativeServiceGrantCopy.which
        return HStack(alignment: .bottom, spacing: 8) {
            Spacer(minLength: 0)
            CardSplitButton(title: CardAnswers().declineTitle, kind: .secondary, enabled: onAnswer != nil, context: question, items: [],
                            onPrimary: { onAnswer?(.decline) }, onItem: { _ in })
            VStack(alignment: .trailing, spacing: 6) {
                ForEach(grant.candidates.indices, id: \.self) { index in
                    CardSplitButton(title: NativeServiceGrantCopy.choice(index, in: grant.candidates), kind: .secondary, enabled: onAnswer != nil,
                                    context: question, items: [], onPrimary: { onAnswer?(.choose(index)) }, onItem: { _ in })
                }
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
