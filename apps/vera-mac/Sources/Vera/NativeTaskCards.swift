import SwiftUI
import MarkdownUI

struct NativeTaskCardView: View {
    let card: NativeTaskCardPresentation
    var statusTitle: String? = nil
    var stopTitle: String? = nil
    var onCancel: (() -> Void)? = nil
    var onRetry: (() -> Void)? = nil
    var onDecide: ((String) -> Void)? = nil
    var highlighted = false
    var companionThread = false
    var waiting = false
    var ranAt: Date? = nil
    var onOpen: (() -> Void)? = nil
    var stopFailed = false

    var heading: String {
        if card.waitsForModel == true { return card.statusTitle }
        return waiting ? NativeTaskCardPresentation.waitingTitle : statusTitle ?? card.statusTitle
    }
    var headingIcon: InterfaceIcon { waiting ? .scheduled : card.statusIcon }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if companionThread, let ranAt {
                ScheduledRunTimeLine(date: ranAt)
            }
            if !companionThread {
            VStack(alignment: .leading, spacing: 3) {
                Label { Text(heading) } icon: { InterfaceIconView(icon: headingIcon, size: InterfaceIconSize.small) }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                if let ranAt {
                    ScheduledRunTimeLine(date: ranAt)
                }
            }
            Text(card.title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            }
            if companionThread, card.milestone.isEmpty {
                Text(card.statusTitle).font(.system(size: ConversationMetrics.bodySize))
            }
            if let stop = card.stoppedStep {
                StoppedStepView(stop: stop, why: card.why)
            }
            if !card.milestone.isEmpty, card.stoppedStep == nil, companionThread || !Self.repeatsStatus(card.milestone, status: heading) {
                CompanionLineText(line: milestoneLine)
                    .font(.system(size: card.notStarted == true ? ConversationMetrics.bodySize : 12))
                    .foregroundStyle(card.notStarted == true ? Theme.textPrimary : Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if card.needsYou, card.stoppedStep == nil, let why = card.why {
                RefusalReasonLine(why: why)
            }
            if let answer = card.answer, showsAnswer {
                let resolved = CitationResolver.resolve(text: answer, sources: NativeResearchReportSafety.sources(card.sources),
                                                        allowRecovery: false)
                CitedText(resolved: resolved, style: .chat)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .safeReportContent()
                if !resolved.sources.isEmpty {
                    SourcesRow(sources: resolved.sources, numbered: false)
                }
            }
            if let details = card.details, !details.isEmpty, card.status == .needsInput {
                let block = Text(plainDetails ? CompanionPermissionText.savedDetails(details, service: card.service?.service) : details)
                    .font(.system(size: companionThread ? 13 : 11, design: plainDetails ? .default : .monospaced))
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                Group {
                    if details.count > 700 || details.split(separator: "\n").count > 10 {
                        ScrollView { block }.frame(height: 220)
                    } else {
                        block
                    }
                }
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.bg))
                .accessibilityLabel("Action details: " + (plainDetails ? CompanionPermissionText.savedDetails(details, service: card.service?.service) : details))
            }
            if let notice = card.notice, card.status == .needsInput {
                Text(notice)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.attention)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note = card.connectionNote.map(SavedWording.current) {
                Text(note)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textSecondary)
            }
            if stopFailed {
                Label { Text(ChatStore.workStopFailed) } icon: { InterfaceIconView(icon: .warning, size: InterfaceIconSize.small) }
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textSecondary)
            }
            if !card.sources.isEmpty, !(showsAnswer && card.answer != nil && card.status == .failed),
               [.stopped, .needsInput, .failed].contains(card.status) || (card.status == .completed && !card.isCompanion) {
                SourcesRow(sources: NativeResearchReportSafety.sources(card.sources), numbered: false)
            }
            if isApproval {
                CardAnswerRow(answers: (companionThread || card.isCompanion) && card.service != nil ? CardAnswers() : CardAnswers.task(choices: card.offeredChoices, covers: card.covers, neverTitle: card.neverTitle, service: card.service, arguments: card.arguments),
                              allowApprove: onDecide != nil, allowDecline: onDecide != nil,
                              onAllow: { answer(NativeCardChoiceKind.allowOnce.rawValue) },
                              onDecline: { answer(NativeCardChoiceKind.decline.rawValue) },
                              onItem: { answer($0) }, onConfirmed: { _, confirmed in answer(NativeCardChoices.confirmedWire(confirmed)) },
                              onPicked: { _, free in answer(NativeCardChoices.whenWire(free)) })
                    .id(card.details ?? card.id)
            } else if let question {
                if let decline = question.decline {
                    CardAnswerRow(answers: question.answers, defaultApproval: false, even: question.even,
                                  onAllow: { answer(question.allow) }, onDecline: { answer(decline) }, onItem: { answer($0) })
                } else {
                    Button(question.answers.allowTitle) { answer(question.allow) }
                        .buttonStyle(ConversationButtonStyle(kind: .secondary))
                        .accessibilityLabel("\(question.answers.allowTitle), answer for \(card.title)")
                }
            } else if card.canCancel {
                HStack(spacing: 8) {
                    if let onOpen {
                        Button(WorkDocument.openTitle, action: onOpen)
                            .buttonStyle(ConversationButtonStyle(kind: .secondary))
                    }
                    Button(stopTitle ?? card.stopTitle) { onCancel?() }.disabled(onCancel == nil)
                        .buttonStyle(ConversationButtonStyle(kind: .secondary))
                }
            }
            if let onOpen, opensAlone {
                Button(WorkDocument.openTitle, action: onOpen)
                    .buttonStyle(ConversationButtonStyle(kind: .secondary))
            }
        }
        .padding(14)
        .frame(maxWidth: 480, alignment: .leading)
        .background(companionThread ? Theme.assistantBubble : Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: companionThread ? ConversationMetrics.bubbleRadius : 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(highlighted ? Theme.sage : Theme.hairline, lineWidth: highlighted ? 2 : 1))
        .animation(.easeOut(duration: 0.3), value: highlighted)
    }

    static func repeatsStatus(_ line: String, status: String) -> Bool {
        func plain(_ text: String) -> String {
            var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.hasSuffix(".") { value.removeLast() }
            return value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        if plain(status) == plain(NativeTaskCardPresentation.Status.failed.title), plain(line) == plain(NativeTaskProjection.couldNotFinish) { return true }
        return plain(line) == plain(status)
    }

    private var showsAnswer: Bool {
        card.stoppedStep == nil && (card.status == .completed || (card.status == .failed && card.isCompanion))
    }

    private var plainDetails: Bool { companionThread || card.isCompanion || card.service != nil }

    private var milestoneLine: CompanionLine {
        if plainDetails, isApproval, let service = card.service {
            return .literal(CompanionPermissionText.question(service: service.service, action: service.tool, details: card.details))
        }
        let underHeading = companionThread ? card.milestone : Self.underHeading(card.milestone, card: card)
        if underHeading != card.milestone { return .literal(underHeading) }
        let spoken = Self.spokenMilestone(card.milestone, companionThread: companionThread)
        return spoken == card.milestone ? card.milestoneLine : .literal(spoken)
    }

    private var opensAlone: Bool {
        guard !isApproval, card.status != .completed, card.status != .needsInput, !card.canCancel else { return false }
        guard let question else { return true }
        return card.status == .stopping && question.decline == nil
    }

    private var question: CardQuestion? {
        CardQuestion.make(choices: card.offeredChoices, stop: card.canCancel && onCancel != nil ? (stopTitle ?? card.stopTitle) : nil,
                          answerable: canAnswer)
    }

    static let stoppedLead = "Stopped. "

    static let unfinishedLead = NativeTaskProjection.unfinishedWriting + " "

    static func underHeading(_ milestone: String, card: NativeTaskCardPresentation) -> String {
        guard card.isDocument else { return milestone }
        let lead = card.status == .stopped ? stoppedLead : card.status == .failed ? unfinishedLead : nil
        guard let lead, milestone.hasPrefix(lead) else { return milestone }
        let rest = String(milestone.dropFirst(lead.count))
        return rest.isEmpty ? milestone : rest
    }

    static func spokenMilestone(_ milestone: String, companionThread: Bool) -> String {
        companionThread ? SavedWording.spoken(milestone) : milestone
    }

    private var isApproval: Bool {
        card.status == .needsInput && card.offeredChoices.contains(NativeCardChoiceKind.allowOnce.rawValue)
            && card.offeredChoices.contains(NativeCardChoiceKind.decline.rawValue)
    }

    private func canAnswer(_ choice: String) -> Bool {
        onDecide != nil || (choice == "retry" && onRetry != nil)
    }

    private func answer(_ id: String) {
        switch CardQuestion.route(id) {
        case .stop: onCancel?()
        case .answer(let choice): if let onDecide { onDecide(choice) } else if choice == "retry" { onRetry?() }
        }
    }
}

struct NativeDisplayBlocksView: View {
    let blocks: [NativeDisplayBlock]
    var companionThread = false
    var engineConfigured = true
    var connectedTaskIDs: Set<String>? = nil
    var onCancel: ((String) -> Void)? = nil
    var onRetry: ((String) -> Void)? = nil
    var onDecide: ((String, String) -> Void)? = nil
    var highlightedTaskID: String? = nil
    var onRuleOffer: ((String, RuleOfferAnswer, ServiceAllowConfirmed?) -> Void)? = nil
    var ranAt: (String) -> Date? = { _ in nil }
    var onOpenDocument: ((String) -> Void)? = nil
    var canOpenDocument: (String) -> Bool = { _ in true }
    var onOpenArtifact: ((NativeResearchArtifact) -> Void)? = nil
    var stopFailed: Set<String> = []
    @State private var openReport: NativeResearchArtifact?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks) { block in
                switch block {
                case .taskCard(let card):
                    let shown = Self.displayed(card, connected: connected(card))
                    NativeTaskCardView(
                        card: shown.card,
                        onCancel: connected(card) || shown.card.canCancel ? onCancel.map { action in { action(card.id) } } : nil,
                        onRetry: connected(card) ? onRetry.map { action in { action(card.id) } } : nil,
                        onDecide: connected(card) ? onDecide.map { action in { action(card.id, $0) } } : nil,
                        highlighted: highlightedTaskID == card.id,
                        companionThread: companionThread && !Self.documentCard(shown.card), waiting: shown.waiting, ranAt: ranAt(card.id),
                        onOpen: shown.card.isDocument && (shown.card.canCancel || (shown.card.status != .completed && canOpenDocument(card.id))) ? onOpenDocument.map { action in { action(card.id) } } : nil,
                        stopFailed: stopFailed.contains(card.id))
                case .link(let link):
                    if let destination = link.destination {
                        Link(destination: destination) {
                            Label { Text(link.title) } icon: { InterfaceIconView(icon: .link, size: InterfaceIconSize.regular) }
                                .font(.system(size: 13, weight: .medium))
                                .lineLimit(2)
                        }
                        .foregroundStyle(Theme.accent)
                    } else {
                        Text(link.title).font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                    }
                case .fileChange(let change):
                    NativeFileChangeCard(change: change)
                case .commandRun(let run):
                    NativeCommandRunCard(run: run)
                case .ruleOffer(let offer):
                    RuleOfferCard(offer: offer, onAnswer: onRuleOffer.map { action in { action(block.id, $0, $1) } })
                case .artifact(let artifact):
                    Button {
                        if let onOpenArtifact, artifact.isDocument { onOpenArtifact(artifact) } else { openReport = artifact }
                    } label: {
                        ConversationResultRow(title: artifact.title, action: artifact.openTitle)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .sheet(item: $openReport) { NativeResearchReportView(artifact: $0) }
    }

    static func documentCard(_ card: NativeTaskCardPresentation) -> Bool {
        card.isDocument && [.preparing, .queued, .working, .stopping, .stopped].contains(card.status)
    }

    private func connected(_ card: NativeTaskCardPresentation) -> Bool {
        engineConfigured && (connectedTaskIDs?.contains(card.id) ?? true)
    }

    static func displayed(_ card: NativeTaskCardPresentation, connected: Bool) -> (card: NativeTaskCardPresentation, waiting: Bool) {
        let underWay = card.notStarted != true && [.preparing, .queued, .working, .stopping, .needsInput].contains(card.status)
        guard !connected else {
            guard underWay, let note = card.connectionNote.map(SavedWording.current),
                  NativeTaskProjection.reconnectingNotes.contains(note) else { return (card, false) }
            var noted = card
            noted.canCancel = false
            noted.canRetry = false
            noted.choices = []
            noted.connectionNote = unconfirmedLine(card)
            return (noted, true)
        }
        var saved = card
        saved.canCancel = card.notStarted == true && card.canCancel
        saved.canRetry = false
        saved.choices = []
        saved.connectionNote = underWay ? unconfirmedLine(card) : nil
        return (saved, underWay)
    }

    static func unconfirmedLine(_ card: NativeTaskCardPresentation) -> String {
        card.status == .stopping ? NativeTaskCardPresentation.stoppingBlockedLine : NativeTaskCardPresentation.waitingLine
    }
}

struct NativeResearchReportView: View {
    let artifact: NativeResearchArtifact
    @Environment(\.dismiss) private var dismiss

    var resolved: ResolvedCitations {
        CitationResolver.resolve(text: artifact.report,
                                 sources: artifact.sources.isEmpty ? [] : NativeResearchReportSafety.sources(artifact.sources),
                                 allowRecovery: false)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(artifact.title).font(.system(size: 17, weight: .semibold)).lineLimit(2)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(20)
            Divider()
            ScrollView {
                let resolved = self.resolved
                VStack(alignment: .leading, spacing: 18) {
                    CitedText(resolved: resolved, style: .document)
                    if !resolved.sources.isEmpty {
                        SourcesRow(sources: resolved.sources, numbered: false)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 560, idealWidth: 700, minHeight: 420, idealHeight: 640)
        .background(Theme.bg)
        .safeReportContent()
    }
}

extension View {
    func safeReportContent() -> some View {
        markdownImageProvider(NativeResearchImageProvider())
            .markdownInlineImageProvider(NativeResearchInlineImageProvider())
            .environment(\.openURL, OpenURLAction { url in
                NativeResearchReportSafety.destination(url.absoluteString) == nil ? .discarded : .systemAction
            })
    }
}

struct NativeArtifactMarkdown: View, Equatable {
    let text: String
    private static let theme = MarkdownUI.Theme.basic
        .text { ForegroundColor(Theme.textPrimary); FontSize(14) }
        .code { FontFamilyVariant(.monospaced); BackgroundColor(Theme.surface) }
        .link { ForegroundColor(Theme.accent) }

    var content: MarkdownContent { MarkdownContent(MarkdownRepair.apply(text)) }

    var body: some View {
        Markdown(content)
            .markdownTheme(Self.theme)
            .textSelection(.enabled)
    }
}

extension NativeTaskCardPresentation {
    var milestoneLine: CompanionLine {
        CompanionSavedText.line(milestone, appWritten: isCompanion && status == .needsInput)
    }
}

struct ScheduledRunTimeLine: View {
    let date: Date
    @State private var now = Date()

    var body: some View {
        Text(NativeScheduleClock.ranLine(date, now: now, calendar: .autoupdatingCurrent, locale: .autoupdatingCurrent))
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in now = Date() }
            .onAppear { now = Date() }
            .font(.system(size: 11))
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
