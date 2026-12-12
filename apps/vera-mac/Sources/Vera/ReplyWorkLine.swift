import SwiftUI

struct ReplyWorkLine<Said: View>: View {
    let work: ReplyWork
    var icon: (String?) -> String? = { _ in nil }
    var startsOpen = false
    var stepsStartOpen = false
    var frozenNow: Date? = nil
    var onStop: (() -> Void)? = nil
    @ViewBuilder var said: (String) -> Said
    @State private var open: Bool?
    @State private var shown: [Int: Bool] = [:]

    private typealias Look = ScheduledRunLook
    private var isOpen: Bool { open ?? startsOpen }
    private func stepsOpen(_ id: Int) -> Bool { shown[id] ?? stepsStartOpen }

    private func chevron(_ down: Bool) -> some View {
        Image(systemName: down ? "chevron.down" : "chevron.right")
            .font(.system(size: Look.chevron, weight: .medium))
            .frame(width: Look.chevron, height: Look.chevron)
            .accessibilityHidden(true)
    }

    private func header(_ now: Date) -> some View {
        Button { open = !isOpen } label: {
            HStack(spacing: Look.chevronGap) {
                Text(ReplyWorkModel.header(work, now: now)).monospacedDigit()
                chevron(isOpen)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(ReplyWorkModel.header(work, now: now))
        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
        .accessibilityHint(isOpen ? "Hides what was done" : "Shows what was done")
    }

    private func summaryLabel(_ activities: [NativeToolActivity], text: String, open: Bool?) -> some View {
        HStack(spacing: 0) {
            if let lead = ReplyWorkModel.lead(activities, running: work.running) {
                ScheduledRunStepIcon(step: lead, icon: icon(lead.service), size: Look.summaryIcon)
                    .frame(width: Look.summaryText, alignment: .leading)
            }
            Text(text).lineLimit(1)
            if let open { chevron(open).padding(.leading, Look.chevronGap) }
        }
        .contentShape(Rectangle())
    }

    private func summary(_ id: Int, _ activities: [NativeToolActivity]) -> some View {
        let open = stepsOpen(id)
        let text = ReplyWorkModel.current(activities, running: work.running)
        return Button { shown[id] = !open } label: { summaryLabel(activities, text: text, open: open) }
            .buttonStyle(.plain)
            .accessibilityLabel(text)
            .accessibilityValue(open ? "Expanded" : "Collapsed")
            .accessibilityHint(open ? "Hides the steps" : "Shows the steps")
    }


    private func steps(_ activities: [NativeToolActivity]) -> some View {
        VStack(alignment: .leading, spacing: Look.stepGap) {
            ForEach(ReplyWorkModel.rows(activities)) { row in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 0) {
                        ScheduledRunStepIcon(step: row.step, icon: icon(row.step.service), size: Look.stepIcon)
                            .frame(width: Look.stepText - Look.stepLead, alignment: .leading)
                        Text(ReplyWorkModel.line(row)).lineLimit(1).truncationMode(.tail)
                    }
                    if let why = row.why {
                        RefusalReasonLine(why: why).padding(.leading, Look.stepText - Look.stepLead)
                    } else if let problem = row.problem {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            InterfaceIconView(icon: .warning, size: InterfaceIconSize.small)
                            Text(problem).fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(Theme.warmTextSecondary)
                        .padding(.leading, Look.stepText - Look.stepLead)
                    }
                }
                .accessibilityElement(children: .combine)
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

    private func body(_ now: Date) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                header(now)
                if work.running, let onStop {
                    Button("Stop", action: onStop).buttonStyle(.plain).underline()
                }
            }
            if isOpen {
                ForEach(work.parts) { part in
                    switch part {
                    case .said(_, let text):
                        said(text).padding(.top, Look.headerGap)
                    case .stretch(let id, let activities):
                        VStack(alignment: .leading, spacing: 0) {
                            summary(id, activities)
                            if stepsOpen(id) { steps(activities) }
                        }
                        .padding(.top, Look.headerGap)
                    }
                }
            } else if work.running, let current = work.stretches.last {
                summaryLabel(current, text: ReplyWorkModel.current(current, running: true), open: nil)
                    .accessibilityElement(children: .combine)
                    .padding(.top, Look.stepGap)
            }
        }
        .font(.system(size: Look.size))
        .foregroundStyle(Look.muted)
        .padding(.bottom, Look.after)
    }

    var body: some View {
        if work.running, frozenNow == nil {
            TimelineView(.periodic(from: work.began, by: 1)) { context in body(context.date) }
        } else {
            body(frozenNow ?? Date())
        }
    }
}

struct ReplyWorkSaid: View {
    let text: String
    var companionThread = false
    var sources: [PulseSource] = []

    static func resolved(_ text: String, sources: [PulseSource]) -> ResolvedCitations {
        ResolvedCitations(blocks: CitationResolver.blocks(text: text, sources: sources), sources: sources, recovered: false)
    }

    @ViewBuilder private var prose: some View {
        if sources.isEmpty {
            ProseMarkdown(text: text)
        } else {
            CitedText(resolved: ReplyWorkSaid.resolved(text, sources: sources), style: .chat, oncePerSite: true)
        }
    }

    var body: some View {
        if companionThread {
            prose
                .padding(.horizontal, ConversationMetrics.bubblePaddingH)
                .padding(.vertical, ConversationMetrics.bubblePaddingV)
                .background(Theme.assistantBubble)
                .clipShape(RoundedRectangle(cornerRadius: ConversationMetrics.bubbleRadius, style: .continuous))
        } else {
            prose
        }
    }
}
