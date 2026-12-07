import AppKit
import SwiftUI

struct NativeCommandRunCard: View {
    let run: NativeCommandRun
    @State private var expanded: Bool
    @Environment(\.renderSafe) private var renderSafe

    init(run: NativeCommandRun) {
        self.run = run
        let lines = run.stdout.split(separator: "\n", omittingEmptySubsequences: false).count
            + run.stderr.split(separator: "\n", omittingEmptySubsequences: false).count
        _expanded = State(initialValue: run.hasOutput && lines <= 20)
    }

    var icon: InterfaceIcon {
        switch run.outcome {
        case .ran: return run.exitCode == 0 ? .terminal : .warning
        case .timedOut: return .timedOut
        case .canceled: return .stopped
        case .declined: return .declined
        case .refused: return .refused
        }
    }

    private var tint: Color {
        switch run.outcome {
        case .ran: return run.exitCode == 0 ? Theme.accent : Color.orange
        case .refused: return run.why == nil ? Color.orange : Theme.textSecondary
        case .timedOut, .canceled: return Color.orange
        case .declined: return Theme.textSecondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                InterfaceIconView(icon: icon, size: InterfaceIconSize.regular).foregroundStyle(tint).frame(width: 18).padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(run.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Text(run.command).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.textPrimary)
                        .lineLimit(3).textSelection(.enabled)
                    if run.outcome == .refused, let why = run.why {
                        Text(run.directory.isEmpty ? RefusalCopy.label(why) : "In \(run.directoryName). \(RefusalCopy.label(why))")
                            .font(.system(size: 11)).foregroundStyle(Theme.textSecondary).lineLimit(2)
                        RefusalReasonLine(why: why)
                    } else {
                        Text(run.directory.isEmpty ? run.statusLine : "In \(run.directoryName). \(run.statusLine)")
                            .font(.system(size: 11)).foregroundStyle(Theme.textSecondary).lineLimit(2)
                    }
                    if let decision = run.decisionLine {
                        Text(decision).font(.system(size: 11)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if run.hasOutput {
                    if renderSafe {
                        Text(expanded ? "Hide output" : "Show output").font(.system(size: 11)).foregroundStyle(Theme.accent)
                    } else {
                        Button(expanded ? "Hide output" : "Show output") { expanded.toggle() }
                            .buttonStyle(.borderless).font(.system(size: 11))
                    }
                }
            }
            .padding(12)
            if expanded && run.hasOutput {
                Rectangle().fill(Theme.hairline).frame(height: 1)
                ShotSafeScroll(renderSafe: renderSafe, axis: [.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 8) {
                        if !run.stdout.isEmpty {
                            NativeCommandOutputBlock(text: run.stdout, truncated: run.stdoutTruncated)
                        }
                        if !run.stderr.isEmpty {
                            if !run.stdout.isEmpty {
                                Text("Errors").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                            }
                            NativeCommandOutputBlock(text: run.stderr, truncated: run.stderrTruncated)
                        }
                    }
                    .padding(12)
                }
                .frame(maxHeight: renderSafe ? nil : 320)
            }
        }
        .frame(maxWidth: 560, alignment: .leading)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
    }
}

struct RefusalReasonLine: View {
    let why: NativeRuleWhy
    @EnvironmentObject private var store: ChatStore
    @Environment(\.renderSafe) private var renderSafe

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            CompanionLineText(line: RefusalCopy.line(why, places: store.rulePlaces(for: why.rule.map { [$0.record] } ?? [])))
                .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if RefusalCopy.offersRules(why) {
                if renderSafe {
                    Text(RefusalCopy.changeInRules).font(.system(size: 11)).foregroundStyle(Theme.accent)
                } else {
                    SettingsSectionLink(RefusalCopy.changeInRules, tab: .rules).buttonStyle(.borderless).font(.system(size: 11))
                }
            }
        }
    }
}

struct NativeCommandOutputBlock: View {
    let text: String
    let truncated: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text.trimmingCharacters(in: .newlines))
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.textPrimary)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if truncated {
                Text(NativeCommandRun.truncationMarker).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            }
        }
    }
}

struct ConversationRulesButton: View {
    @EnvironmentObject private var store: ChatStore
    @State private var open = false

    static func besideChips(inProject: Bool, saved: Bool) -> Bool {
        !inProject && saved
    }

    static func label(stricter: Bool, allowedHere: Bool) -> String {
        stricter ? "Stricter rules for this chat" : allowedHere ? "Rules for this chat" : "Rules"
    }

    private var stricter: Bool { !store.selectedConversationRules.isEmpty }
    private var allowedHere: Bool { !store.approvedCommandRecords(for: store.selectedID).isEmpty }
    private var tightened: Bool { stricter || allowedHere }

    var body: some View {
        Button {
            open.toggle()
        } label: {
            HStack(spacing: 5) {
                InterfaceIconView(icon: .rules, size: InterfaceIconSize.small)
                Text(Self.label(stricter: stricter, allowedHere: allowedHere)).font(.system(size: 12, weight: .medium))
            }
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(Capsule().fill(Theme.surface))
            .overlay(Capsule().stroke(tightened ? Theme.accent.opacity(0.6) : Theme.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help("Make this chat stricter, or take back a command you allowed here")
        .popover(isPresented: $open, arrowEdge: .top) {
            ConversationRulesEditor().environmentObject(store)
        }
    }
}

struct ConversationRulesEditor: View {
    static let stricter = "A chat can be stricter than your settings, never looser. A specific thing you chose to always allow still runs."

    @EnvironmentObject private var store: ChatStore
    var conversationID: String? = nil
    var embedded = false
    var draft: Binding<[NativeActionClass: NativeRuleChoice]>? = nil
    var revokedPrefixes: Binding<Set<String>>? = nil
    @State private var revision = 0

    private var rules: NativeConversationRules {
        conversationID.map { store.conversationRules(for: $0) } ?? store.selectedConversationRules
    }

    private var shownPrefixes: [NativeRuleRecord] {
        _ = revision
        let approved = store.approvedCommandRecords(for: conversationID ?? store.selectedID)
        guard let revokedPrefixes else { return approved }
        return approved.filter { !revokedPrefixes.wrappedValue.contains($0.id) }
    }

    private func revoke(_ record: NativeRuleRecord) {
        if let revokedPrefixes {
            revokedPrefixes.wrappedValue.insert(record.id)
        } else {
            store.revokeRuleRecord(id: record.id)
            revision += 1
        }
    }

    private func choices(for action: NativeActionClass) -> [NativeRuleChoice] {
        let base = store.nativeRules.choice(for: action)
        return NativeRuleChoice.allCases.filter { $0.strictness >= base.strictness }
    }

    private func binding(for action: NativeActionClass) -> Binding<NativeRuleChoice> {
        if let draft {
            return Binding(
                get: { NativeRuleChoice.stricter(store.nativeRules.choice(for: action), draft.wrappedValue[action] ?? .act) },
                set: { draft.wrappedValue[action] = $0 })
        }
        return Binding(
            get: { NativeRuleChoice.stricter(store.nativeRules.choice(for: action), rules.choices[action] ?? .act) },
            set: { store.tightenConversationRule($0, for: action, conversationID: conversationID) })
    }

    var body: some View {
        if embedded {
            content
        } else {
            content.padding(14).frame(width: 360)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !embedded {
                HStack(spacing: 6) {
                    Text("Stricter rules for this chat").font(.system(size: 13, weight: .semibold))
                    InfoTip(text: Self.stricter)
                }
            }
            ForEach(NativeActionClass.configurable, id: \.self) { action in
                VStack(alignment: .leading, spacing: 3) {
                    Text(action.title).font(.system(size: 12))
                    Menu {
                        ForEach(choices(for: action), id: \.self) { choice in
                            Button(choice.title) { binding(for: action).wrappedValue = choice }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(binding(for: action).wrappedValue.title).font(.system(size: 12))
                            Spacer(minLength: 6)
                            InterfaceIconView(icon: .choose, size: InterfaceIconSize.mark).foregroundStyle(Theme.textSecondary)
                        }
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.surface))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
                        .contentShape(Rectangle())
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(action.title)
                    .accessibilityValue(binding(for: action).wrappedValue.title)
                }
            }
            if !shownPrefixes.isEmpty {
                Rectangle().fill(Theme.hairline).frame(height: 1)
                Text("Commands you allowed here").font(.system(size: 12, weight: .medium))
                ForEach(shownPrefixes, id: \.id) { record in
                    let prefix = record.target?.value ?? ""
                    HStack(spacing: 8) {
                        Text(prefix).font(.system(size: 11, design: .monospaced))
                        Spacer(minLength: 8)
                        Button {
                            revoke(record)
                        } label: {
                            InterfaceIconView(icon: .close, size: InterfaceIconSize.mark)
                        }
                        .buttonStyle(.plain).foregroundStyle(Theme.textSecondary)
                        .help("Ask again before commands that start with \(prefix)")
                        .accessibilityLabel("Stop allowing \(prefix)")
                    }
                }
            }
        }
    }
}
