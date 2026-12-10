import SwiftUI

enum ScheduledSidebarLook {
    static let titleSize: CGFloat = 17.5
    static let rowSize: CGFloat = 14
    static let lineSize: CGFloat = 12
    static let textInset: CGFloat = 16
    static let boxInset: CGFloat = 7.5
    static let boxTrailing: CGFloat = 8
    static let titleTop: CGFloat = 8.5
    static let titleToNew: CGFloat = 16
    static let newToSection: CGFloat = 19
    static let sectionToRows: CGFloat = 15.5
    static let lineGap: CGFloat = 4.8
    static let boxPadding: CGFloat = 2
    static let rowGap: CGFloat = 9
    static let rowsToSection: CGFloat = 26
    static let foldedToSection: CGFloat = 29.5
    static let plusSize: CGFloat = 16
    static let plusLead: CGFloat = 16
    static let newTextLead: CGFloat = 39
    static let radius: CGFloat = 5
    static let filterGap: CGFloat = 13
    static let filterLines: [CGFloat] = [13, 9, 5]
    static let filterLineGap: CGFloat = 4
    static let filterStroke: CGFloat = 1.25
    static let name = Color(light: "#494949", dark: "#C3C3C3")
    static let muted = Color(light: "#878787", dark: "#868686")
    static let selection = Color(light: "#DEDEDE", dark: "#303030")

    static func symbol(_ control: NativeScheduleControl) -> String {
        switch control {
        case .pause: return "pause.circle"
        case .resume, .resumeAssistant: return "play.circle"
        case .runNow: return "arrow.clockwise"
        case .edit: return "pencil"
        }
    }
}

struct ScheduledSidebar: View {
    @EnvironmentObject var store: ChatStore
    @Environment(\.renderSafe) private var renderSafe
    @State private var editing: ScheduleEditorTarget?
    @State private var confirmingDelete: NativeSchedule?
    @State private var folded: Set<ScheduledSection> = Set(ScheduledSection.allCases.filter(\.startsFolded))
    @State private var searching = false
    @State private var search = ""
    @State private var status: ScheduledStatus = .all
    @State private var sort: ScheduledSort = .standard
    @FocusState private var searchFocused: Bool
    var now = Date()

    private typealias Look = ScheduledSidebarLook
    static let newTitle = "New task"
    static let filterHeading = "Filter by"
    static let statusTitle = "Status"
    static let sortTitle = "Sort by"
    static let deleteLine = "This will permanently delete the scheduled task and stop future runs"
    static let deleteButton = "Delete scheduled task"

    static func deleteTitle(_ name: String) -> String { "Delete \(name)?" }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if searching { searchField.padding(.top, 8) }
            newTask.padding(.top, Look.titleToNew)
            if renderSafe {
                sections(now)
                Spacer(minLength: 0)
            } else {
                TimelineView(.everyMinute) { context in
                    ScrollView { sections(context.date) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(item: $editing) { target in
            ScheduleEditor(target: target) { draft in
                switch target {
                case .new:
                    if let created = store.createAndStart(draft), created.owner != .dot { store.openSchedule(created.id) }
                case .existing(let schedule):
                    store.updateSchedule(schedule.id, with: draft)
                }
            }
            .environmentObject(store)
        }
        .alert(confirmingDelete.map { Self.deleteTitle($0.title) } ?? "",
               isPresented: Binding(get: { confirmingDelete != nil }, set: { if !$0 { confirmingDelete = nil } }),
               presenting: confirmingDelete) { schedule in
            Button("Cancel", role: .cancel) {}
            Button(Self.deleteButton, role: .destructive) {
                store.deleteSchedule(schedule.id)
                if store.selectedScheduleID == schedule.id { store.selectedScheduleID = nil }
            }
        } message: { _ in
            Text(Self.deleteLine)
        }
        .onAppear { store.reloadSchedules() }
        .onChange(of: status) { _, chosen in folded = chosen.unfolding(folded) }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Text("Scheduled").font(.system(size: Look.titleSize, weight: .medium)).foregroundStyle(Theme.textPrimary)
            Spacer(minLength: 8)
            filter
            Button { toggleSearch() } label: {
                InterfaceIconView(icon: .search, size: InterfaceIconSize.regular)
                    .foregroundStyle(Look.muted)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SidebarRowStyle(selected: searching))
            .help("Search").accessibilityLabel("Search")
        }
        .padding(.leading, Look.textInset).padding(.trailing, Look.textInset - 6)
        .padding(.top, Look.titleTop)
    }

    @ViewBuilder private var filter: some View {
        let glyph = ScheduledFilterGlyph().offset(y: 0.5).frame(width: 24, height: 24).contentShape(Rectangle())
        if renderSafe {
            glyph.padding(.trailing, Look.filterGap)
        } else {
            Menu {
                Section(Self.filterHeading) {
                    Picker(Self.statusTitle, selection: $status) {
                        ForEach(ScheduledStatus.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                }
                Divider()
                Picker(Self.sortTitle, selection: $sort) {
                    ForEach(ScheduledSort.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
            } label: { glyph }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 24, height: 24)
            .padding(.trailing, Look.filterGap)
            .help(Self.filterHeading).accessibilityLabel(Self.filterHeading)
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            InterfaceIconView(icon: .search, size: InterfaceIconSize.small).foregroundStyle(Theme.textSecondary)
            TextField("Search", text: $search).textFieldStyle(.plain).font(.system(size: SidebarMetrics.labelSize))
                .focused($searchFocused)
                .onExitCommand { search = ""; searching = false; searchFocused = false }
        }
        .modifier(SidebarFieldChrome())
        .padding(.horizontal, Look.boxInset)
    }

    private var newTask: some View {
        Button { editing = .new } label: {
            HStack(spacing: 0) {
                InterfaceIconView(icon: .add, size: Look.plusSize)
                    .foregroundStyle(Look.name)
                    .frame(width: Look.newTextLead - Look.plusLead, alignment: .leading)
                Text(Self.newTitle).font(.system(size: Look.rowSize)).foregroundStyle(Look.name)
                Spacer(minLength: 0)
            }
            .padding(.leading, Look.plusLead - Look.boxInset)
            .padding(.vertical, Look.boxPadding)
            .contentShape(Rectangle())
        }
        .buttonStyle(SidebarRowStyle())
        .padding(.leading, Look.boxInset).padding(.trailing, Look.boxTrailing)
        .keyboardShortcut("n", modifiers: [.command, .shift])
    }

    private func sections(_ now: Date) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            let shown = ScheduledSection.allCases.filter { status.shows($0) && !ScheduledList.rows(store.schedules, in: $0, search: search, now: now).isEmpty }
            ForEach(Array(shown.enumerated()), id: \.element) { index, section in
                let rows = ScheduledList.rows(store.schedules, in: section, search: search, now: now, sort: sort)
                let previousFolded = index > 0 && folded.contains(shown[index - 1])
                sectionHeader(section)
                    .padding(.top, index == 0 ? Look.newToSection : (previousFolded ? Look.foldedToSection : Look.rowsToSection))
                if !folded.contains(section) {
                    VStack(alignment: .leading, spacing: Look.rowGap) {
                        ForEach(rows) { schedule in row(schedule, now: now) }
                    }
                    .padding(.top, Look.sectionToRows)
                }
            }
            ForEach([store.scheduleError, store.scheduleNotice].compactMap { $0 }, id: \.self) { line in
                Text(line).font(.system(size: Look.lineSize)).foregroundStyle(Look.muted)
                    .padding(.horizontal, Look.textInset).padding(.top, Look.rowGap)
            }
        }
        .padding(.bottom, 16)
    }

    private func sectionHeader(_ section: ScheduledSection) -> some View {
        Button {
            if folded.contains(section) { folded.remove(section) } else { folded.insert(section) }
        } label: {
            HStack(spacing: 6) {
                Text(section.title).font(.system(size: Look.rowSize))
                if section.startsFolded || folded.contains(section) {
                    Image(systemName: folded.contains(section) ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                }
            }
            .foregroundStyle(Look.muted)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.leading, Look.textInset)
        .accessibilityAddTraits(.isHeader)
    }

    private func row(_ schedule: NativeSchedule, now: Date) -> some View {
        let held = NativeScheduleControls.pausedNote(schedule, assistantPaused: store.isDotPaused)
            .map { CompanionLine.named($0).plain(name: store.companionName) }
        return ScheduledSidebarRow(schedule: schedule, line: ScheduledList.line(schedule, now: now, held: held),
                            selected: store.selectedScheduleID == schedule.id,
                            open: { schedule.owner == .dot ? store.openCompanionSchedule(schedule.id) : store.openSchedule(schedule.id) },
                            menu: { actions(schedule) })
            .padding(.leading, Look.boxInset).padding(.trailing, Look.boxTrailing)
    }

    @ViewBuilder
    private func actions(_ schedule: NativeSchedule) -> some View {
        ForEach(NativeScheduleControls.controls(for: schedule, assistantPaused: store.isDotPaused), id: \.self) { control in
            Button {
                switch control {
                case .runNow: store.runScheduleNow(schedule.id)
                case .pause: store.setSchedule(schedule.id, enabled: false)
                case .resume: store.setSchedule(schedule.id, enabled: true)
                case .resumeAssistant: store.setDotState(.active)
                case .edit: editing = .existing(schedule)
                }
            } label: {
                Label { CompanionNamedText(template: NativeScheduleControls.title(control)) } icon: {
                    Image(systemName: ScheduledSidebarLook.symbol(control))
                }
            }
        }
        Button(role: .destructive) { confirmingDelete = schedule } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    private func toggleSearch() {
        searching.toggle()
        if searching { searchFocused = true } else { search = "" }
    }
}

struct ScheduledSidebarRow<Actions: View>: View {
    @Environment(\.renderSafe) private var renderSafe
    let schedule: NativeSchedule
    let line: String
    let selected: Bool
    let open: () -> Void
    @ViewBuilder let menu: () -> Actions
    @State private var hovering = false

    private typealias Look = ScheduledSidebarLook

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Look.radius, style: .continuous)
        Button(action: open) {
            VStack(alignment: .leading, spacing: Look.lineGap) {
                Text(schedule.title).font(.system(size: Look.rowSize))
                    .foregroundStyle(selected ? Theme.textPrimary : Look.name)
                    .lineLimit(1).truncationMode(.tail)
                if !line.isEmpty {
                    Text(line).font(.system(size: Look.lineSize)).foregroundStyle(Look.muted)
                        .lineLimit(1).truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, Look.textInset - Look.boxInset)
            .padding(.trailing, hovering && !renderSafe ? 30 : 4)
            .padding(.vertical, Look.boxPadding)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .background(shape.fill(selected ? Look.selection : hovering ? Theme.surfaceHover : .clear))
        .overlay(alignment: .trailing) {
            if hovering && !renderSafe {
                Menu { menu() } label: {
                    Image(systemName: "ellipsis").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textPrimary)
                        .frame(width: 24, height: 24)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 24)
                .padding(.trailing, 6)
                .accessibilityLabel("Actions for \(schedule.title)")
            }
        }
        .onHover { hovering = $0 }
        .contextMenu { menu() }
        .accessibilityElement(children: .combine)
        .accessibilityActions { menu() }
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

struct ScheduledMain: View {
    @EnvironmentObject var store: ChatStore

    var body: some View {
        content
            .onAppear { sync() }
            .onChange(of: store.selectedScheduleChat?.id) { sync() }
    }

    private func sync() {
        guard let id = store.selectedScheduleID, let chat = store.selectedScheduleChat, store.selectedID != chat.id else { return }
        store.openSchedule(id)
    }

    enum Shown: Equatable {
        case chat(Conversation)
        case titleOnly(String)
        case empty
    }

    static func shown(_ store: ChatStore) -> Shown {
        if let chat = store.shownScheduleChat ?? store.suggestionChat { return .chat(chat) }
        if let schedule = store.selectedSchedule, schedule.owner != .dot { return .titleOnly(schedule.title) }
        return .empty
    }

    @ViewBuilder private var content: some View {
        switch Self.shown(store) {
        case .chat(let chat):
            VStack(spacing: 0) {
                ConversationTopBar(conversation: chat)
                ChatPane(companion: false)
            }
        case .titleOnly(let title):
            VStack(spacing: 0) {
                ScheduledTitleBar(title: title)
                Spacer(minLength: 0)
            }
        case .empty:
            ScheduledEmptyState()
        }
    }
}

struct ScheduledTitleBar: View {
    @Environment(\.conversationSidebar) private var sidebar
    let title: String

    private var leadingClearance: CGFloat {
        guard let sidebar else { return 0 }
        return WindowStripMetrics.titleClearance(sidebarWide: !sidebar.collapsed, fullScreen: sidebar.fullScreen)
    }

    var body: some View {
        HStack(spacing: ConversationTopBarMetrics.gap) {
            Color.clear.frame(width: max(0, leadingClearance - ConversationTopBarMetrics.edge), height: ConversationTopBarMetrics.height)
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.warmTextPrimary)
                .lineLimit(1).truncationMode(.tail)
                .frame(height: ConversationTopBarMetrics.height)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, ConversationTopBarMetrics.edge)
        .padding(.top, ConversationTopBarMetrics.top)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.conversationBackground)
    }
}

struct ScheduledFilterGlyph: View {
    private typealias Look = ScheduledSidebarLook

    var body: some View {
        VStack(spacing: Look.filterLineGap - Look.filterStroke) {
            ForEach(Array(Look.filterLines.enumerated()), id: \.offset) { _, width in
                Capsule().fill(Look.muted).frame(width: width, height: Look.filterStroke)
            }
        }
        .accessibilityHidden(true)
    }
}
