import SwiftUI

struct MemoryView: View {
    @EnvironmentObject var store: ChatStore
    @EnvironmentObject var config: ConfigStore
    @State private var search = ""
    @State private var selectedGroup: NativeMemoryGroup?
    @State private var selectedBank: String?
    @State private var selectedProject: String?
    @State private var selectedCategory: NativeMemoryCategory?
    @State private var selectedStatus: NativeMemoryStatus? = .approved
    @State private var selectedExpiry = NativeMemoryExpiryFilter.all
    @State private var selected: NativeMemoryRecord?
    @State private var changeRequest = ""
    @State private var showClear = false
    @State private var showDomainRecord = false
    @State private var pendingRemoval: NativeMemoryRecord?
    @State private var upcoming: [String: [NativeDomainEntry]] = [:]
    @State private var upcomingSubjects: [NativeUpcomingSubject] = []
    @State private var openedUpcoming: NativeUpcomingSubject?
    @State private var unavailableSources: Set<String> = []

    private var visible: [NativeMemoryRecord] {
        let filter = NativeMemoryLibraryFilter(
            query: search, group: selectedGroup, bank: selectedBank,
            category: selectedCategory, status: selectedStatus, expiry: selectedExpiry, project: selectedProject)
        return store.memoryRecords.filter { filter.matches($0) }
    }

    private var selectedProjectName: String? {
        selectedProject.flatMap { store.project($0)?.name }
    }

    private var banks: [String] {
        Array(Set(store.memoryRecords.map(\.bank) + upcomingSubjects.map(\.scope))).sorted()
    }

    private var visibleUpcoming: [NativeUpcomingSubject] {
        let filter = NativeMemoryLibraryFilter(
            query: search, group: selectedGroup, bank: selectedBank,
            category: selectedCategory, status: selectedStatus, expiry: selectedExpiry, project: selectedProject)
        return upcomingSubjects.compactMap { subject in
            guard selectedProject == nil, filter.matches(subject) else { return nil }
            return NativeUpcomingSubject(entityID: subject.entityID, scope: subject.scope, label: subject.label,
                entries: filter.matchingEntries(subject), sources: subject.sources)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                statusCard
                controls
                changeComposer
                if !store.memoryProposals.isEmpty { reviewQueue }
                library
            }
            .frame(maxWidth: 940)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 30)
            .padding(.vertical, 24)
        }
        .background(Theme.bg)
        .sheet(item: $selected) { MemoryDetailView(memory: $0) }
        .sheet(item: $openedUpcoming) { NativeUpcomingSubjectView(subject: $0) }
        .sheet(isPresented: $showDomainRecord) { NativeDomainRecordView() }
        .confirmationDialog(
            MemoryScreenCopy.clearQuestion, isPresented: $showClear,
            titleVisibility: .visible
        ) {
            Button(MemoryScreenCopy.clearApproved, role: .destructive) { store.clearNativeMemory() }
            Button(MemoryScreenCopy.cancel, role: .cancel) {}
        } message: {
            Text(MemoryScreenCopy.clearMessage)
        }
        .memoryRemovalConfirmation($pendingRemoval)
        .task { store.loadMemoryLibrary(); loadLibraryState() }
        .onChange(of: store.memoryRecords) { _, _ in loadLibraryState() }
        .onChange(of: store.memoryLibraryRevision) { _, _ in loadLibraryState() }
    }

    private func loadLibraryState() {
        guard let repository = store.repository as? LocalChatRepository else { return }
        upcoming = (try? repository.upcomingDomainCare()) ?? [:]
        upcomingSubjects = (try? repository.upcomingOnlySubjects()) ?? []
        unavailableSources = (try? repository.memoriesWithUnavailableSources()) ?? []
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 5) {
                Text(MemoryScreenCopy.title).font(.system(size: 26, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Text(MemoryScreenCopy.subtitle)
                    .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            Button(MemoryScreenCopy.recordFromEvidence) { showDomainRecord = true }
                .disabled(!config.nativeSettings.memory.enabled)
                .accessibilityLabel(MemoryScreenCopy.recordFromEvidence)
                .accessibilityHint(MemoryScreenCopy.recordFromEvidenceHint)
        }
    }

    private var statusCard: some View {
        HStack(spacing: 12) {
            Image(systemName: statusIcon)
                .font(.system(size: 18, weight: .semibold)).foregroundStyle(statusColor)
                .frame(width: 34, height: 34).background(statusColor.opacity(0.12), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(store.memoryServiceState.label).font(.system(size: 13, weight: .semibold))
                if !statusDetail.isEmpty {
                    Text(statusDetail).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
                if let progress = store.memoryIndexingProgress {
                    Text(progress.label).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
                if let outcome = store.memoryGroomOutcome {
                    Text(outcome.label).font(.system(size: 11))
                        .foregroundStyle(outcome.error == nil ? Theme.textSecondary : .red)
                }
            }
            Spacer()
            SettingsSectionLink(MemoryScreenCopy.settings, tab: .memory)
                .accessibilityLabel(MemoryScreenCopy.settings)
                .accessibilityHint(MemoryScreenCopy.settingsHint)
        }
        .padding(14).background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline))
        .task { await store.probeMemoryEndpoint() }
    }

    private var statusIcon: String {
        switch store.memoryServiceState {
        case .ready: "checkmark.circle.fill"
        case .off: "pause.circle.fill"
        case .indexing: "arrow.triangle.2.circlepath"
        case .pendingReview, .maintenanceNeeded: "tray.full.fill"
        case .setupRequired: "gearshape.fill"
        case .unreachable, .retrievalUnavailable, .failed: "exclamationmark.triangle.fill"
        case .notice: "info.circle.fill"
        }
    }

    private var statusColor: Color {
        switch store.memoryServiceState {
        case .ready: .green
        case .pendingReview, .maintenanceNeeded: .orange
        case .unreachable, .retrievalUnavailable, .failed: .red
        case .notice: Theme.textSecondary
        default: Theme.accent
        }
    }

    private var statusDetail: String {
        MemoryScreenCopy.detail(store.memoryServiceState)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(MemoryScreenCopy.buildLibrary).font(.system(size: 16, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 12) {
                MemoryActionCard(
                    icon: "text.magnifyingglass",
                    title: config.nativeSettings.memory.searchPastChats ? MemoryScreenCopy.searchPastChatsAgain : MemoryScreenCopy.searchPastChats,
                    detail: MemoryScreenCopy.searchPastChatsDetail,
                    action: searchPastChats)
                MemoryActionCard(
                    icon: "sparkles",
                    title: config.nativeSettings.memory.generateFromChats ? MemoryScreenCopy.chatSuggestionsOn : MemoryScreenCopy.chatSuggestionsOff,
                    detail: MemoryScreenCopy.chatSuggestionsDetail,
                    action: { toggle(\.generateFromChats) })
            }
        }
    }

    private var changeComposer: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(MemoryScreenCopy.askToChange).font(.system(size: 16, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text(MemoryScreenCopy.composerHelper)
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            HStack(spacing: 10) {
                TextField(MemoryScreenCopy.composerPlaceholder, text: $changeRequest)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { submitChange() }
                    .accessibilityLabel(MemoryScreenCopy.composerLabel)
                    .accessibilityHint(MemoryScreenCopy.composerHint)
                Button(MemoryScreenCopy.addSuggestion) { submitChange() }
                    .disabled(changeRequest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel(MemoryScreenCopy.addSuggestion)
                    .accessibilityHint(MemoryScreenCopy.addSuggestionHint)
            }
        }
        .padding(16).background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline))
    }

    private var reviewQueue: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(MemoryScreenCopy.review).font(.system(size: 16, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("\(store.memoryProposals.count)")
                    .font(.system(size: 11, weight: .bold)).padding(.horizontal, 7).padding(.vertical, 2)
                    .background(.orange.opacity(0.16), in: Capsule())
                    .accessibilityLabel(MemoryScreenCopy.waiting(store.memoryProposals.count))
            }
            ForEach(store.memoryProposals) { proposal in
                MemoryProposalRow(proposal: proposal)
            }
        }
    }

    private var library: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(MemoryScreenCopy.library).font(.system(size: 16, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Menu {
                    Button(MemoryScreenCopy.clearApproved, role: .destructive) { showClear = true }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel(MemoryScreenCopy.moreLibraryActions)
            }
            HStack(spacing: 8) {
                TextField(MemoryScreenCopy.search, text: $search).textFieldStyle(.roundedBorder)
                    .accessibilityLabel(MemoryScreenCopy.search)
                Menu(selectedGroup?.rawValue ?? MemoryScreenCopy.group) {
                    Button(MemoryScreenCopy.allGroups) { selectedGroup = nil }
                    ForEach(NativeMemoryGroup.allCases) { group in
                        Button(group.rawValue) { selectedGroup = group }
                    }
                }
                .accessibilityLabel(MemoryScreenCopy.filterGroup)
                .accessibilityValue(selectedGroup?.rawValue ?? MemoryScreenCopy.allGroups)
                Menu(selectedBank ?? MemoryScreenCopy.bank) {
                    Button(MemoryScreenCopy.allBanks) { selectedBank = nil }
                    ForEach(banks, id: \.self) { bank in
                        Button(bank) { selectedBank = bank }
                    }
                }
                .accessibilityLabel(MemoryScreenCopy.filterBank)
                .accessibilityValue(selectedBank ?? MemoryScreenCopy.allBanks)
                if !store.projects.isEmpty {
                    Menu(selectedProjectName ?? MemoryScreenCopy.project) {
                        Button(MemoryScreenCopy.allProjects) { selectedProject = nil }
                        ForEach(store.projects) { project in
                            Button(project.name) { selectedProject = project.id }
                        }
                    }
                    .accessibilityLabel(MemoryScreenCopy.filterProject)
                    .accessibilityValue(selectedProjectName ?? MemoryScreenCopy.allProjects)
                }
                Menu(selectedCategory?.rawValue.capitalized ?? MemoryScreenCopy.category) {
                    Button(MemoryScreenCopy.allCategories) { selectedCategory = nil }
                    ForEach(NativeMemoryCategory.allCases) { category in
                        Button(category.rawValue.capitalized) { selectedCategory = category }
                    }
                }
                .accessibilityLabel(MemoryScreenCopy.filterCategory)
                .accessibilityValue(selectedCategory?.rawValue.capitalized ?? MemoryScreenCopy.allCategories)
                Menu(selectedStatus.map(MemoryScreenCopy.statusName) ?? MemoryScreenCopy.status) {
                    Button(MemoryScreenCopy.allStatuses) { selectedStatus = nil }
                    ForEach(MemoryScreenCopy.filterStatuses, id: \.self) { status in
                        Button(MemoryScreenCopy.statusName(status)) { selectedStatus = status }
                    }
                }
                .accessibilityLabel(MemoryScreenCopy.filterStatus)
                .accessibilityValue(selectedStatus.map(MemoryScreenCopy.statusName) ?? MemoryScreenCopy.allStatuses)
                Menu(selectedExpiry == .all ? MemoryScreenCopy.expiry : selectedExpiry.rawValue) {
                    ForEach(NativeMemoryExpiryFilter.allCases) { expiry in
                        Button(expiry.rawValue) { selectedExpiry = expiry }
                    }
                }
                .accessibilityLabel(MemoryScreenCopy.filterExpiry)
                .accessibilityValue(selectedExpiry.rawValue)
            }
            ForEach(NativeMemoryGroup.allCases) { group in
                let items = visible.filter { $0.libraryGroup == group }
                let planned = visibleUpcoming.filter { $0.libraryGroup == group }
                if selectedGroup == nil || selectedGroup == group {
                    MemoryGroupSection(group: group, items: items, upcoming: upcoming, upcomingSubjects: planned,
                        unavailableSources: unavailableSources, selected: $selected, pendingRemoval: $pendingRemoval,
                        openedUpcoming: $openedUpcoming)
                }
            }
        }
    }

    private func submitChange() {
        let request = changeRequest
        changeRequest = ""
        store.requestMemoryChange(request)
    }

    private func toggle(_ keyPath: WritableKeyPath<NativeMemorySettings, Bool>) {
        config.updateMemory { $0[keyPath: keyPath].toggle() }
        try? config.save()
        store.updateNativeMemory(
            settings: config.nativeSettings.memory,
            service: config.nativeMemoryService)
    }

    private func searchPastChats() {
        store.scanPastChatsIfAllowed()
    }

}

private struct MemoryActionCard: View {
    let icon: String
    let title: String
    let detail: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: icon).foregroundStyle(Theme.accent)
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                Text(detail).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 100, alignment: .topLeading)
            .padding(14).background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint(detail)
    }
}

struct NativeCareLineView: View {
    let line: NativeCareLine
    var size: CGFloat = 12
    var dateText: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: line.state.symbol).foregroundStyle(color).accessibilityHidden(true)
            Text(line.activity).font(.system(size: size))
            Text(dateText.map(MemoryScreenCopy.upcomingOn) ?? line.state.label)
                .font(.system(size: max(size - 1, 9), weight: .semibold)).foregroundStyle(color)
        }
        .accessibilityElement(children: .combine)
    }

    private var color: Color {
        switch line.state {
        case .completed: .green
        case .planned: Theme.accent
        case .uncertain: .orange
        case .recommended, .possible, .notOccurred: Theme.textSecondary
        }
    }
}

struct MemoryLineView: View {
    let text: String
    var size: CGFloat = 12
    var color: Color = Theme.textPrimary

    var body: some View {
        if let care = NativeCareLine.parse(text) {
            NativeCareLineView(line: care, size: size)
        } else {
            Text(text).font(.system(size: size)).foregroundStyle(color)
        }
    }
}

struct UpcomingCareView: View {
    let entry: NativeDomainEntry
    var size: CGFloat = 12

    var body: some View {
        if case .care(let activity, _) = entry.payload {
            NativeCareLineView(line: NativeCareLine(activity: activity, state: .planned), size: size,
                dateText: entry.occurredAt.formatted(date: .abbreviated, time: .omitted))
        }
    }
}

private struct MemoryRemovalConfirmation: ViewModifier {
    @EnvironmentObject var store: ChatStore
    @Binding var memory: NativeMemoryRecord?
    var onLeave: () -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            MemoryScreenCopy.deleteQuestion,
            isPresented: Binding(get: { memory != nil }, set: { if !$0 { memory = nil } }),
            titleVisibility: .visible, presenting: memory
        ) { item in
            if let source = item.sourceConversationID, store.conversations.contains(where: { $0.id == source }) {
                Button(MemoryScreenCopy.openSourceConversation) {
                    memory = nil
                    store.openMemorySource(item)
                    onLeave()
                }
            }
            Button(MemoryScreenCopy.delete, role: .destructive) {
                memory = nil
                store.deleteNativeMemory(item)
                onLeave()
            }
            Button(MemoryScreenCopy.cancel, role: .cancel) { memory = nil }
        } message: { _ in
            Text(MemoryScreenCopy.deleteMessage)
        }
    }
}

extension View {
    fileprivate func memoryRemovalConfirmation(_ memory: Binding<NativeMemoryRecord?>, onLeave: @escaping () -> Void = {}) -> some View {
        modifier(MemoryRemovalConfirmation(memory: memory, onLeave: onLeave))
    }
}

private struct MemoryGroupSection: View {
    @EnvironmentObject var store: ChatStore
    let group: NativeMemoryGroup
    let items: [NativeMemoryRecord]
    let upcoming: [String: [NativeDomainEntry]]
    let upcomingSubjects: [NativeUpcomingSubject]
    let unavailableSources: Set<String>
    @Binding var selected: NativeMemoryRecord?
    @Binding var pendingRemoval: NativeMemoryRecord?
    @Binding var openedUpcoming: NativeUpcomingSubject?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(group.rawValue).font(.system(size: 14, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("\(items.count + upcomingSubjects.count)").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    .accessibilityLabel(MemoryScreenCopy.items(items.count + upcomingSubjects.count))
            }
            if items.isEmpty && upcomingSubjects.isEmpty {
                Text(MemoryScreenCopy.emptySection)
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    .padding(.vertical, 8)
            }
            if !items.isEmpty {
                VStack(spacing: 0) {
                    ForEach(items) { memory in
                        HStack(spacing: 12) {
                            Button { selected = memory } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(memory.title).font(.system(size: 13, weight: .semibold))
                                    MemoryLineView(text: memory.summary, color: Theme.textSecondary)
                                        .lineLimit(1)
                                    ForEach(upcoming[memory.id] ?? []) { entry in
                                        UpcomingCareView(entry: entry, size: 11)
                                    }
                                    if unavailableSources.contains(memory.id) {
                                        Text(MemoryScreenCopy.sourceGone)
                                            .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint(MemoryScreenCopy.opensDetails)
                            if memory.sensitiveConsent == true {
                                Image(systemName: "lock")
                                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                                    .accessibilityLabel(MemoryScreenCopy.sensitive)
                            }
                            Text(memory.updatedAt.formatted(date: .abbreviated, time: .omitted))
                                .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                                .accessibilityLabel(MemoryScreenCopy.updated(memory.updatedAt.formatted(date: .long, time: .omitted)))
                            Menu {
                                Button(MemoryScreenCopy.openDetails) { selected = memory }
                                Button(MemoryScreenCopy.delete, role: .destructive) { pendingRemoval = memory }
                            } label: {
                                Image(systemName: "ellipsis").foregroundStyle(Theme.textSecondary)
                            }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .accessibilityLabel(MemoryScreenCopy.moreActions(memory.title))
                        }
                        .padding(.horizontal, 14).padding(.vertical, 11)
                        if memory.id != items.last?.id { Divider().overlay(Theme.hairline) }
                    }
                }
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline))
            }
            ForEach(upcomingSubjects) { subject in
                Button { openedUpcoming = subject } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(subject.label).font(.system(size: 13, weight: .semibold))
                            Text(MemoryScreenCopy.upcoming).font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.accent)
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Theme.accent.opacity(0.12), in: Capsule())
                        }
                        ForEach(subject.entries) { entry in
                            UpcomingCareView(entry: entry, size: 11)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 11)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(MemoryScreenCopy.upcomingLabel(subject.label))
                .accessibilityHint(MemoryScreenCopy.upcomingHint)
            }
        }
    }
}

private struct NativeUpcomingSubjectView: View {
    @EnvironmentObject var store: ChatStore
    @Environment(\.dismiss) var dismiss
    let subject: NativeUpcomingSubject

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(subject.label).font(.system(size: 18, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(MemoryScreenCopy.done) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel(MemoryScreenCopy.done)
            }
            Text(MemoryScreenCopy.upcomingNote)
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(subject.entries) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            UpcomingCareView(entry: entry, size: 13)
                            if let source = subject.sources.first(where: { $0.id == entry.id }) {
                                Text(source.text).font(.system(size: 12)).textSelection(.enabled)
                                Button(MemoryScreenCopy.openSourceMessage) {
                                    store.openMemorySource(conversationID: source.source.conversationID, messageID: source.source.messageID)
                                    dismiss()
                                }
                                .accessibilityLabel(MemoryScreenCopy.openSourceMessage(for: String(source.text.prefix(60))))
                            } else {
                                Text(MemoryScreenCopy.sourceUnavailable).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(24).frame(width: 560, height: 380)
    }
}

private struct MemoryProposalRow: View {
    @EnvironmentObject var store: ChatStore
    let proposal: NativeMemoryProposal
    @State private var showReview = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: proposalIcon).foregroundStyle(.orange)
                .frame(width: 30, height: 30).background(.orange.opacity(0.12), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(MemoryScreenCopy.shownTitle(proposal)).font(.system(size: 13, weight: .semibold))
                MemoryLineView(text: MemoryScreenCopy.shownSummary(proposal), color: Theme.textSecondary)
                Text(proposal.displayLabel).font(.system(size: 10, weight: .semibold)).foregroundStyle(.orange)
            }
            .accessibilityElement(children: .combine)
            Spacer()
            Button(MemoryScreenCopy.dismiss) { store.dismissMemoryProposal(proposal) }
                .accessibilityLabel(MemoryScreenCopy.dismissSuggestion(MemoryScreenCopy.shownTitle(proposal)))
                .accessibilityHint(MemoryScreenCopy.dismissHint)
            Button(MemoryScreenCopy.review) { showReview = true }.buttonStyle(.borderedProminent)
                .accessibilityLabel(MemoryScreenCopy.reviewSuggestion(MemoryScreenCopy.shownTitle(proposal)))
        }
        .padding(14).background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline))
        .sheet(isPresented: $showReview) { MemoryProposalReviewView(proposal: proposal) }
    }

    private var proposalIcon: String {
        switch proposal.kind {
        case .create: "plus"
        case .update: "pencil"
        case .merge, .consolidate: "arrow.triangle.merge"
        case .suppress: "eye.slash"
        case .expire: "calendar.badge.clock"
        case .delete, .cleanup: "trash"
        }
    }
}

struct MemoryProposalReviewView: View {
    @EnvironmentObject var store: ChatStore
    @Environment(\.dismiss) var dismiss
    let proposal: NativeMemoryProposal
    @State private var details: String
    @State private var reviewError: String?
    @State private var projected: [String]?
    @State private var awaitingNotice: String?

    init(proposal: NativeMemoryProposal) {
        self.proposal = proposal
        _details = State(initialValue: Self.initialDetails(proposal))
    }

    static func initialDetails(_ proposal: NativeMemoryProposal) -> String {
        proposal.details.joined(separator: "\n")
    }

    private var targets: [NativeMemoryRecord] {
        proposal.targetIDs.compactMap { id in store.memoryRecords.first { $0.id == id } }
    }

    private var domainCurrent: NativeMemoryRecord? {
        guard let domain = proposal.domain else { return nil }
        return store.memoryRecords.first {
            $0.domainEntityID == domain.entry.entityID && $0.bank == domain.entry.scope && $0.status == .approved
        }
    }

    private var affected: [NativeMemoryRecord] {
        proposal.domain == nil ? targets : (domainCurrent.map { [$0] } ?? [])
    }

    private var before: [NativeMemoryRecord] {
        if proposal.domain != nil { return affected }
        return [.update, .merge].contains(proposal.kind) ? targets : []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(MemoryScreenCopy.shownTitle(proposal)).font(.system(size: 18, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(proposal.displayLabel)
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(.orange)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(.orange.opacity(0.12), in: Capsule())
                Spacer()
                Button(MemoryScreenCopy.close) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel(MemoryScreenCopy.closeReview)
                    .accessibilityHint(MemoryScreenCopy.closeReviewHint)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    MemoryLineView(text: MemoryScreenCopy.shownSummary(proposal), size: 13, color: Theme.textSecondary)
                    if !affected.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(affected.count == 1 ? MemoryScreenCopy.affectsOne : MemoryScreenCopy.affectsMany)
                                .font(.system(size: 12, weight: .semibold))
                            ForEach(affected) { record in
                                Label(record.title, systemImage: "tray.full")
                                    .font(.system(size: 12))
                            }
                        }
                    }
                    if !before.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(MemoryScreenCopy.before).font(.system(size: 12, weight: .semibold))
                            ForEach(before) { record in
                                VStack(alignment: .leading, spacing: 4) {
                                    if before.count > 1 {
                                        Text(record.title).font(.system(size: 12, weight: .semibold))
                                    }
                                    if proposal.domain == nil {
                                        MemoryLineView(text: record.summary, size: 12, color: Theme.textSecondary)
                                    }
                                    ForEach(Array(record.details.enumerated()), id: \.offset) { _, line in
                                        MemoryLineView(text: line, size: 12)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10).background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                    if let domain = proposal.domain {
                        Text(MemoryScreenCopy.after).font(.system(size: 12, weight: .semibold))
                        VStack(alignment: .leading, spacing: 4) {
                            if let projected, !projected.isEmpty {
                                ForEach(Array(projected.enumerated()), id: \.offset) { _, line in
                                    MemoryLineView(text: line, size: 13).textSelection(.enabled)
                                }
                            } else if projected != nil {
                                Text(domain.entry.occurredAt > Date()
                                     ? MemoryScreenCopy.takesEffect(domain.entry.occurredAt.formatted(date: .long, time: .shortened))
                                     : MemoryScreenCopy.nothingCurrent)
                                    .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10).background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                        if let awaitingNotice {
                            Text(awaitingNotice).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        }
                        Text(MemoryScreenCopy.evidenceAdded).font(.system(size: 12, weight: .semibold))
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(proposal.details.enumerated()), id: \.offset) { _, line in
                                MemoryLineView(text: line, size: 12, color: Theme.textSecondary).textSelection(.enabled)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10).background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                    } else {
                        Text(before.isEmpty ? MemoryScreenCopy.suggestedDetails : MemoryScreenCopy.after).font(.system(size: 12, weight: .semibold))
                        TextEditor(text: $details).font(.system(size: 13)).frame(minHeight: 160)
                            .padding(6).background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                            .accessibilityLabel(MemoryScreenCopy.suggestedDetails)
                            .accessibilityHint(MemoryScreenCopy.suggestedDetailsHint)
                    }
                }
            }
            if let reviewError { Text(reviewError).font(.system(size: 12)).foregroundStyle(.red) }
            HStack {
                if let source = proposal.sourceConversationID {
                    Button(MemoryScreenCopy.openSourceConversation) {
                        store.openMemorySource(conversationID: source, messageID: proposal.sourceMessageID)
                        dismiss()
                    }
                    .accessibilityLabel(MemoryScreenCopy.openSourceConversation)
                } else {
                    Text(MemoryScreenCopy.requestedInMemory)
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Button(MemoryScreenCopy.dismiss) { store.dismissMemoryProposal(proposal); dismiss() }
                    .accessibilityLabel(MemoryScreenCopy.dismissSuggestion)
                    .accessibilityHint(MemoryScreenCopy.dismissHint)
                Button(proposal.domain == nil ? MemoryScreenCopy.approve : MemoryScreenCopy.acceptRecord) {
                    if store.acceptMemoryProposal(proposal,
                        editedDetails: proposal.domain == nil ? details.split(whereSeparator: \.isNewline).map(String.init) : nil) {
                        dismiss()
                    } else if case .failed(let reason) = store.memoryServiceState { reviewError = reason }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(proposal.domain == nil ? nil : .defaultAction)
                .accessibilityLabel(proposal.domain == nil ? MemoryScreenCopy.approve : MemoryScreenCopy.acceptRecord)
                .accessibilityHint(MemoryScreenCopy.approveHint)
            }
        }
        .padding(24).frame(width: 640, height: 600)
        .task {
            guard proposal.domain != nil, let repository = store.repository as? LocalChatRepository else { return }
            let preview = repository.domainReviewPreview(proposal)
            projected = preview.after
            awaitingNotice = preview.notice
            if let error = preview.error { reviewError = error }
        }
    }
}

struct MemoryDetailView: View {
    @EnvironmentObject var store: ChatStore
    @Environment(\.dismiss) var dismiss
    let memory: NativeMemoryRecord
    let citedRevision: Int?
    var trace: NativeMemoryRetrievalTrace? = nil
    @State private var title: String
    @State private var summary: String
    @State private var details: String
    @State private var pendingRemoval: NativeMemoryRecord?
    @State private var evidence: [NativeMemoryEvidence] = []
    @State private var evidenceError: String?
    @State private var saveError: String?
    @State private var upcoming: [NativeDomainEntry] = []
    @State private var correcting = false

    init(memory: NativeMemoryRecord, citedRevision: Int? = nil, trace: NativeMemoryRetrievalTrace? = nil) {
        self.memory = memory
        self.citedRevision = citedRevision
        self.trace = trace
        _title = State(initialValue: memory.title)
        _summary = State(initialValue: memory.summary)
        _details = State(initialValue: memory.details.joined(separator: "\n"))
    }

    private var durability: String {
        guard let expiry = memory.expiry else { return MemoryScreenCopy.keptUntilRemoved }
        let date = expiry.formatted(date: .long, time: .omitted)
        return expiry > Date() ? MemoryScreenCopy.expiresOn(date) : MemoryScreenCopy.expiredOn(date)
    }

    private var correction: NativeDomainRecordPrefill {
        NativeDomainRecordPrefill(memoryID: memory.id, replaces: NativeDomainRecordPrefill.latest(evidence.first?.domainSources ?? []))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(MemoryScreenCopy.detailTitle).font(.system(size: 18, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(MemoryScreenCopy.cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel(MemoryScreenCopy.cancel)
                    .accessibilityHint(MemoryScreenCopy.cancelHint)
            }
            if let citedRevision, evidence.first?.revision != citedRevision, !evidence.isEmpty {
                Text(MemoryScreenCopy.changedSinceAnswer)
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
            Label(durability, systemImage: memory.expiry == nil ? "infinity" : "calendar.badge.clock")
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            if let project = memory.projectID.flatMap({ store.project($0) }) {
                Label(MemoryScreenCopy.fromProject(project.name), systemImage: AppSection.projects.icon)
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
            if memory.sensitiveConsent == true {
                Label(MemoryScreenCopy.sensitive, systemImage: "lock")
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
            if let trace, !trace.entry(for: memory.id).isEmpty {
                MemoryRecallTraceView(trace: trace, memoryID: memory.id)
            }
            TextField(MemoryScreenCopy.name, text: $title).textFieldStyle(.roundedBorder).disabled(memory.domainEntityID != nil)
                .accessibilityLabel(MemoryScreenCopy.name)
            TextField(MemoryScreenCopy.summary, text: $summary).textFieldStyle(.roundedBorder).disabled(memory.domainEntityID != nil)
                .accessibilityLabel(MemoryScreenCopy.summary)
            Text(MemoryScreenCopy.details).font(.system(size: 12, weight: .semibold))
            if memory.domainEntityID != nil {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(memory.details.enumerated()), id: \.offset) { _, line in
                            MemoryLineView(text: line, size: 13)
                        }
                        ForEach(upcoming) { entry in
                            UpcomingCareView(entry: entry, size: 13)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                }
                .frame(minHeight: 120)
                .padding(8).background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                Text(MemoryScreenCopy.calculated)
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            } else {
                TextEditor(text: $details).font(.system(size: 13)).frame(minHeight: 180)
                    .padding(6).background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel(MemoryScreenCopy.details)
                    .accessibilityHint(MemoryScreenCopy.detailsHint)
            }
            if let saveError {
                Text(saveError).font(.system(size: 12)).foregroundStyle(.red)
            }
            if let evidenceError {
                Text(evidenceError).font(.system(size: 12)).foregroundStyle(.red)
            }
            if !evidence.isEmpty {
                DisclosureGroup(MemoryScreenCopy.sourcesAndChanges) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(Array(evidence.enumerated()), id: \.element.id) { index, item in
                                evidenceRow(item, current: index == 0)
                            }
                        }
                    }.frame(maxHeight: 150)
                }
                .accessibilityLabel(MemoryScreenCopy.sourcesAndChanges)
            }
            HStack {
                if memory.sourceConversationID != nil {
                    Button(MemoryScreenCopy.openSourceConversation) {
                        store.openMemorySource(memory)
                        dismiss()
                    }
                    .accessibilityLabel(MemoryScreenCopy.openSourceConversation)
                } else {
                    Text(MemoryScreenCopy.createdInMemory)
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Button(MemoryScreenCopy.delete, role: .destructive) { pendingRemoval = memory }
                    .accessibilityLabel(MemoryScreenCopy.deleteMemory)
                    .accessibilityHint(MemoryScreenCopy.deleteHint)
                if memory.domainEntityID != nil {
                    Button(MemoryScreenCopy.correct) { correcting = true }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(evidence.isEmpty)
                        .accessibilityLabel(MemoryScreenCopy.correct)
                        .accessibilityHint(MemoryScreenCopy.correctHint)
                } else {
                    Button(MemoryScreenCopy.save) {
                        if store.editNativeMemory(
                            memory, title: title, summary: summary,
                            details: details.split(whereSeparator: \.isNewline).map(String.init)) {
                            dismiss()
                        } else if case .failed(let detail) = store.memoryServiceState {
                            saveError = detail
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityLabel(MemoryScreenCopy.saveChanges)
                }
            }
        }
        .padding(24).frame(width: 620, height: 660)
        .task {
            do { evidence = try store.memoryEvidence(memory.id) }
            catch {
                ChatStore.logMemoryProblem(error, "memory_sources_failed")
                evidenceError = MemoryScreenCopy.sourcesFailed
            }
            if memory.domainEntityID != nil, let repository = store.repository as? LocalChatRepository {
                upcoming = ((try? repository.upcomingDomainCare()) ?? [:])[memory.id] ?? []
            }
        }
        .sheet(isPresented: $correcting) { NativeDomainRecordView(prefill: correction) }
        .memoryRemovalConfirmation($pendingRemoval) { dismiss() }
    }

    private func evidenceRow(_ item: NativeMemoryEvidence, current: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(current ? MemoryScreenCopy.current : MemoryScreenCopy.earlierVersion)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(current ? Theme.accent : Theme.textSecondary)
                Text(item.record.updatedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                if item.revision == citedRevision {
                    Text(MemoryScreenCopy.usedInAnswer).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.accent)
                }
            }
            .accessibilityElement(children: .combine)
            MemoryLineView(text: item.record.summary, size: 12).fontWeight(.medium)
            ForEach(item.domainSources) { source in
                VStack(alignment: .leading, spacing: 3) {
                    if source.superseded {
                        Label(source.supersededAt.map { MemoryScreenCopy.supersededOn($0.formatted(date: .abbreviated, time: .shortened)) } ?? MemoryScreenCopy.superseded,
                              systemImage: "arrow.uturn.backward")
                            .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    }
                    Text(source.text).font(.system(size: 12)).textSelection(.enabled)
                        .foregroundStyle(source.superseded ? Theme.textSecondary : Theme.textPrimary)
                    Button(MemoryScreenCopy.openSourceConversation) {
                        store.openMemorySource(conversationID: source.source.conversationID, messageID: source.source.messageID)
                        dismiss()
                    }
                        .accessibilityLabel(MemoryScreenCopy.openSourceConversation(for: String(source.text.prefix(60))))
                }
            }
            if item.domainSources.isEmpty {
                if let text = item.sourceText {
                    Text(text).font(.system(size: 12)).textSelection(.enabled)
                    if let conversation = item.record.sourceConversationID {
                        Button(MemoryScreenCopy.openSourceMessage) {
                            store.openMemorySource(conversationID: conversation, messageID: item.record.sourceMessageID, expectedText: text)
                            dismiss()
                        }
                        .accessibilityLabel(current ? MemoryScreenCopy.openSourceMessage : MemoryScreenCopy.openSourceMessageEarlier)
                    }
                } else {
                    Text(item.record.sourceConversationID == nil ? MemoryScreenCopy.savedInMemory : MemoryScreenCopy.sourceUnavailable)
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
            }
        }
    }
}

struct NativeMemoryShotSurface: View {
    let variant: String
    private let rows = NativeMemoryRecord.shotLibrary

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack { VeraMark(size: 20); Text("Tandem").font(.system(size: 15, weight: .semibold)) }
                Label("Pulse", systemImage: "newspaper")
                Label("Memory", systemImage: "tray.full").foregroundStyle(Theme.accent)
                Divider().overlay(Theme.hairline)
                Text("CHATS").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.textSecondary)
                Text("New chat").font(.system(size: 12))
                Spacer()
            }
            .padding(18).frame(width: 238).frame(maxHeight: .infinity, alignment: .topLeading)
            .background(Theme.sidebar)
            Rectangle().fill(Theme.hairline).frame(width: 1)
            ZStack {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Memory").font(.system(size: 25, weight: .bold))
                            Text("A local, reviewable library of what Tandem may remember about you.")
                                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        }
                        Spacer()
                        Text("\(rows.count) approved").font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(Theme.surface, in: Capsule())
                    }
                    stateCard
                    if variant == "memory-change" { changeCard }
                    if ["memory-review", "memory-duplicate", "memory-expiry"].contains(variant) { proposalCard }
                    library
                    Spacer()
                }
                .padding(26)
                .blur(radius: overlayVariant ? 1.5 : 0)
                if overlayVariant { Color.black.opacity(0.34) }
                overlay
            }
            .background(Theme.bg)
        }
        .foregroundStyle(Theme.textPrimary)
    }

    private var stateCard: some View {
        let state: (String, String, String, Color) = switch variant {
        case "memory-off": ("Memory is off", "While Memory is off, Tandem doesn't learn new memories or use them in chat.", "pause.circle.fill", Theme.accent)
        case "memory-setup": ("Set up memory suggestions", "Choose a model in Memory settings so Tandem can suggest memories. The ones you approved work without it.", "gearshape.fill", Theme.accent)
        case "memory-unavailable": ("Memory recall is unavailable", "The memory endpoint could not be reached. Chat still works.", "exclamationmark.triangle.fill", .red)
        default: ("Ready", "Tandem only uses memories you approved.", "checkmark.circle.fill", .green)
        }
        return HStack(spacing: 10) {
            Image(systemName: state.2).foregroundStyle(state.3)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.0).font(.system(size: 12, weight: .semibold))
                Text(state.1).font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            Text("Memory settings").font(.system(size: 11)).foregroundStyle(Theme.accent)
        }
        .padding(12).background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.hairline))
    }

    private var changeCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Ask Memory to change").font(.system(size: 13, weight: .semibold))
            HStack {
                Text("Remember that I prefer morning meetings")
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.bg, in: RoundedRectangle(cornerRadius: 6))
                Text("Create proposal").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.accent)
            }
            Text("This request becomes a reviewable proposal. It does not write approved memory.")
                .font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
        }
        .padding(12).background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
    }

    private var proposalCard: some View {
        let content: (String, String, String) = switch variant {
        case "memory-duplicate": ("Review similar memory", "A similar response preference already exists.", "Merge")
        case "memory-expiry": ("Conference plan expired", "This episodic item stopped appearing in recall on Aug 1, 2026.", "Delete")
        default: ("Meeting preference", "Prefers morning meetings when possible.", "Accept")
        }
        return HStack {
            Image(systemName: "tray.full.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(content.0).font(.system(size: 12, weight: .semibold))
                Text(content.1).font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            Text("Dismiss").font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
            Text(content.2).font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.accent)
        }
        .padding(12).background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.orange.opacity(0.35)))
    }

    private var library: some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(NativeMemoryGroup.allCases) { group in
                VStack(alignment: .leading, spacing: 7) {
                    Text(group.rawValue).font(.system(size: 13, weight: .semibold))
                    ForEach(rows.filter { $0.libraryGroup == group }) { memory in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(memory.title).font(.system(size: 11, weight: .semibold))
                            MemoryLineView(text: memory.summary, size: 10, color: Theme.textSecondary)
                                .lineLimit(2)
                            ForEach(Array(memory.details.dropFirst().enumerated()), id: \.offset) { _, line in
                                MemoryLineView(text: line, size: 10, color: Theme.textSecondary).lineLimit(1)
                            }
                            Text(memory.updatedAt.formatted(date: .abbreviated, time: .omitted))
                                .font(.system(size: 9)).foregroundStyle(Theme.textSecondary)
                        }
                        .padding(10).frame(maxWidth: .infinity, minHeight: 82, alignment: .topLeading)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.hairline))
                    }
                }.frame(maxWidth: .infinity)
            }
        }
    }

    private var overlayVariant: Bool {
        ["memory-detail", "memory-clear"].contains(variant)
    }

    @ViewBuilder private var overlay: some View {
        switch variant {
        case "memory-detail":
            VStack(alignment: .leading, spacing: 14) {
                HStack { Text("Response style").font(.system(size: 18, weight: .semibold)); Spacer(); Text("Done").foregroundStyle(Theme.accent) }
                Text("Prefers direct practical answers").font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                Label("Kept until removed", systemImage: "infinity").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                Text("Details").font(.system(size: 11, weight: .semibold))
                Text("Prefers direct practical answers with clear tradeoffs")
                    .font(.system(size: 12)).padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.bg, in: RoundedRectangle(cornerRadius: 8))
                HStack { Text("Open source conversation").font(.system(size: 10)).foregroundStyle(Theme.accent); Spacer(); Text("Delete").foregroundStyle(.red); Text("Save").foregroundStyle(Theme.accent) }
            }.padding(22).frame(width: 560).background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
        case "memory-clear":
            VStack(alignment: .leading, spacing: 14) {
                Text("Clear all approved memory?").font(.system(size: 18, weight: .semibold))
                Text("This removes approved memory from later chat requests. Conversation history is not changed.")
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                HStack { Spacer(); Text("Cancel"); Text("Clear approved memory").foregroundStyle(.red) }
            }.padding(22).frame(width: 500).background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
        default: EmptyView()
        }
    }
}

struct MemoryRecallTraceView: View {
    let trace: NativeMemoryRetrievalTrace
    let memoryID: String
    @State private var expanded = false

    private var lines: [String] {
        trace.entry(for: memoryID).map { entry in
            "\(entry.source): rank \(entry.rank), score \(String(format: "%.3f", entry.score))"
        } + [trace.rerankNote]
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.textSecondary)
                }
            }
            .padding(.top, 4)
        } label: {
            Label(MemoryScreenCopy.whyUsed, systemImage: "magnifyingglass")
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
        }
    }
}
