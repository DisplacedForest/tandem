import SwiftUI

enum ScheduleEditorTarget: Identifiable {
    case new
    case existing(NativeSchedule)

    var id: String {
        switch self {
        case .new: return "new"
        case .existing(let schedule): return schedule.id
        }
    }
}

enum ScheduleSheetMenu: String, Equatable {
    case kind, time, day, results, ends
}

struct ScheduleSheetMenuAnchor: PreferenceKey {
    static let defaultValue: [ScheduleSheetMenu: Anchor<CGRect>] = [:]
    static func reduce(value: inout [ScheduleSheetMenu: Anchor<CGRect>], nextValue: () -> [ScheduleSheetMenu: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

struct ScheduleSheetLook {
    static let width: CGFloat = 680
    static let radius: CGFloat = 28
    static let inset: CGFloat = 20
    static let boxWidth: CGFloat = 632
    static let boxRadius: CGFloat = 14
    static let row: CGFloat = 48
    static let promptHeight: CGFloat = 174
    static let gap: CGFloat = 16
    static let textSize: CGFloat = 14
    static let menuWidth: CGFloat = 181
    static let menuItem: CGFloat = 28.5
    static let fill = Color(light: "#FFFFFF", dark: "#2D2D2D")
    static let stroke = Color(light: "#D5D5D5", dark: "#3E3E3E")
    static let edge = Color(light: "#D5D5D5", dark: "#202020")
    static let primary = Color(light: "#202020", dark: "#FFFFFF")
    static let secondary = Color(light: "#606060", dark: "#B5B5B5")
    static let quiet = Color(light: "#7A7A7A", dark: "#969696")
    static let plainButton = Color(light: "#E7E7E7", dark: "#383737")
    static let mainButton = Color(light: "#202020", dark: "#FFFFFF")
    static let mainButtonOff = Color(light: "#A6A6A6", dark: "#818181")
    static let mainButtonText = Color(light: "#FFFFFF", dark: "#000000")
    static let menuFill = Color(light: "#FFFFFF", dark: "#2E2E2E")
    static let menuStroke = Color(light: "#D5D5D5", dark: "#4E4E4E")
    static let menuPicked = Color(light: "#E7E7E7", dark: "#3E3E3E")
}

struct ScheduleEditor: View {
    enum Repeat: String, CaseIterable, Identifiable {
        case hours, daily, weekdays, weekly, once
        var id: String { rawValue }
        var title: String {
            switch self {
            case .hours: return "Interval"
            case .daily: return "Daily"
            case .weekdays: return "Weekdays"
            case .weekly: return "Weekly"
            case .once: return "Once"
            }
        }
    }

    struct Rule: Equatable {
        var mode: Repeat = .daily
        var minute = 9 * 60
        var weekday = 2
        var hours = 1
        var onceAt = Date().addingTimeInterval(3600)

        init() {}

        init(_ cadence: NativeScheduleCadence, calendar: Calendar) {
            switch cadence {
            case .daily(let minute): mode = .daily; self.minute = minute
            case .weekdays(let minute): mode = .weekdays; self.minute = minute
            case .weekly(let day, let minute): mode = .weekly; weekday = day; self.minute = minute
            case .everyHours(let count): mode = .hours; hours = count
            case .once(let at):
                mode = .once
                onceAt = at
                let parts = calendar.dateComponents([.hour, .minute], from: at)
                minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            }
        }

        func cadence(calendar: Calendar) -> NativeScheduleCadence {
            switch mode {
            case .daily: return .daily(minuteOfDay: minute)
            case .weekdays: return .weekdays(minuteOfDay: minute)
            case .weekly: return .weekly(weekday: weekday, minuteOfDay: minute)
            case .hours: return .everyHours(hours)
            case .once: return .once(onceAt)
            }
        }

        mutating func setStart(_ minute: Int, calendar: Calendar) {
            self.minute = minute
            onceAt = calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: onceAt) ?? onceAt
        }

        mutating func setDay(_ day: Date, calendar: Calendar) {
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            var whole = DateComponents()
            whole.year = parts.year
            whole.month = parts.month
            whole.day = parts.day
            whole.hour = minute / 60
            whole.minute = minute % 60
            onceAt = calendar.date(from: whole) ?? onceAt
        }
    }

    let target: ScheduleEditorTarget
    let onSave: (NativeScheduleDraft) -> Void
    var opens: ScheduleSheetMenu?
    var showsRule = false
    @EnvironmentObject var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.renderSafe) private var renderSafe
    @State private var draft: NativeScheduleDraft
    @State private var loaded: NativeScheduleDraft
    @State private var rule: Rule
    @State private var ruleOpen = false
    @State private var menu: ScheduleSheetMenu?
    @State private var pickingDay = false
    @State private var pickingEnd = false
    @State private var problem: String?

    init(target: ScheduleEditorTarget, draft: NativeScheduleDraft = NativeScheduleDraft(), opens: ScheduleSheetMenu? = nil, showsRule: Bool = false,
         onSave: @escaping (NativeScheduleDraft) -> Void) {
        self.target = target
        self.onSave = onSave
        self.opens = opens
        self.showsRule = showsRule
        var first = draft
        if case .existing(let schedule) = target { first = NativeScheduleDraft(schedule) }
        _draft = State(initialValue: first)
        _loaded = State(initialValue: first)
        _rule = State(initialValue: Rule(first.cadence, calendar: Self.calendar(for: target)))
    }

    static let instructionLabel = "What to do"
    static let namePrompt = "Morning news check"

    static func calendar(for target: ScheduleEditorTarget) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        if case .existing(let schedule) = target { calendar.timeZone = schedule.timeZone } else { calendar.timeZone = .current }
        return calendar
    }

    static func title(new: Bool) -> String { new ? "New schedule" : "Edit task" }

    static func changed(_ draft: NativeScheduleDraft, from loaded: NativeScheduleDraft) -> Bool { draft != loaded }

    static func ruleLine(_ cadence: NativeScheduleCadence, now: Date, calendar: Calendar, locale: Locale) -> String {
        if let line = ScheduledList.repeats(cadence) { return line }
        guard case .once(let at) = cadence else { return "" }
        return ScheduledList.when(at, once: true, now: now, calendar: calendar, locale: locale)
    }

    static func times(including minute: Int) -> [Int] {
        Array(Set(stride(from: 0, to: 24 * 60, by: 15)).union([minute])).sorted()
    }

    static func timeText(_ minute: Int, zone: TimeZone) -> String {
        let short = zone.localizedName(for: .shortGeneric, locale: Locale(identifier: "en_US")) ?? ""
        return short.isEmpty ? NativeScheduleCadence.clock(minute) : NativeScheduleCadence.clock(minute) + " " + short
    }

    private var isNew: Bool {
        if case .new = target { return true }
        return false
    }

    private var existing: NativeSchedule? {
        if case .existing(let schedule) = target { return schedule }
        return nil
    }

    private var calendar: Calendar { Self.calendar(for: target) }

    private var current: NativeScheduleDraft {
        var value = draft
        value.cadence = rule.cadence(calendar: calendar)
        if rule.mode == .once { value.endsAt = nil }
        return value
    }

    private var canSave: Bool { isNew || Self.changed(current, from: loaded) }
    private var openMenu: ScheduleSheetMenu? { renderSafe ? opens : menu }
    private var rowsOpen: Bool { renderSafe ? showsRule : ruleOpen }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            VStack(alignment: .leading, spacing: ScheduleSheetLook.gap) {
                nameBox
                promptBox
                ruleBox
                resultsBox
            }
            .frame(width: ScheduleSheetLook.boxWidth, alignment: .leading)
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(ScheduleSheetLook.secondary).padding(.top, 10)
            }
            buttons
        }
        .padding(.leading, ScheduleSheetLook.inset)
        .frame(width: ScheduleSheetLook.width, alignment: .leading)
        .background(ScheduleSheetLook.fill)
        .overlayPreferenceValue(ScheduleSheetMenuAnchor.self) { anchors in
            GeometryReader { proxy in
                if let open = openMenu, let anchor = anchors[open] {
                    let items = menuItems(open)
                    let height = ScheduleSheetDropdown.height(items.count)
                    let rect = proxy[anchor]
                    let below = rect.maxY + 1.5
                    Color.clear.contentShape(Rectangle()).onTapGesture { menu = nil }
                    ScheduleSheetDropdown(items: items, pick: { index in
                        pick(open, index)
                        menu = nil
                    })
                    .offset(x: rect.maxX - 22.5 - ScheduleSheetLook.menuWidth, y: below + height <= proxy.size.height - 8 ? below : rect.minY - 1.5 - height)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: ScheduleSheetLook.radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: ScheduleSheetLook.radius, style: .continuous).stroke(ScheduleSheetLook.edge, lineWidth: 0.5))
        .presentationCornerRadius(ScheduleSheetLook.radius)
        .presentationBackground(.clear)
    }

    private var header: some View {
        HStack(spacing: 0) {
            Text(Self.title(new: isNew)).font(.system(size: 15.5, weight: .semibold)).foregroundStyle(ScheduleSheetLook.primary)
            Spacer(minLength: 0)
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(ScheduleSheetLook.quiet)
                    .frame(width: 24, height: 24).contentShape(Rectangle()).offset(y: -1)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Close")
        }
        .padding(.trailing, 18)
        .frame(height: 66)
    }

    private func box<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(width: ScheduleSheetLook.boxWidth, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: ScheduleSheetLook.boxRadius, style: .continuous).strokeBorder(ScheduleSheetLook.stroke, lineWidth: 1))
    }

    private var nameBox: some View {
        box {
            Group {
                if renderSafe {
                    Text(draft.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    TextField("", text: $draft.title, prompt: Text(Self.namePrompt)).textFieldStyle(.plain).accessibilityLabel("Name")
                }
            }
            .font(.system(size: ScheduleSheetLook.textSize))
            .foregroundStyle(ScheduleSheetLook.primary)
            .padding(.horizontal, 21)
            .frame(height: ScheduleSheetLook.row)
        }
    }

    private var promptBox: some View {
        box {
            Group {
                if renderSafe {
                    Text(draft.instruction).lineSpacing(3).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(.leading, 19).padding(.trailing, 24)
                } else {
                    TextEditor(text: $draft.instruction).lineSpacing(3).scrollContentBackground(.hidden)
                        .padding(.leading, 14).padding(.trailing, 19).accessibilityLabel(Self.instructionLabel)
                }
            }
            .font(.system(size: ScheduleSheetLook.textSize))
            .foregroundStyle(ScheduleSheetLook.primary)
            .padding(.top, 18)
            .frame(height: ScheduleSheetLook.promptHeight - 14, alignment: .top)
            .clipped()
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.86), .init(color: .black.opacity(0.35), location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            .frame(height: ScheduleSheetLook.promptHeight, alignment: .top)
        }
    }

    private func line() -> some View {
        Rectangle().fill(ScheduleSheetLook.stroke).frame(height: 1).padding(.horizontal, 17)
    }

    private func value(_ text: String, color: Color = ScheduleSheetLook.primary, opens choice: ScheduleSheetMenu) -> some View {
        Button { menu = menu == choice ? nil : choice } label: {
            HStack(spacing: 13) {
                Text(text).font(.system(size: ScheduleSheetLook.textSize)).foregroundStyle(color)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(color)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func row<Trailing: View>(_ label: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 0) {
            Text(label).font(.system(size: ScheduleSheetLook.textSize)).foregroundStyle(ScheduleSheetLook.primary)
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.leading, 21)
        .padding(.trailing, 25.5)
        .frame(height: ScheduleSheetLook.row)
    }

    private var timeChoices: [Int] { Self.times(including: rule.minute) }

    private func menuItems(_ open: ScheduleSheetMenu) -> [(String, Bool)] {
        switch open {
        case .kind: return Repeat.allCases.map { ($0.title, $0 == rule.mode) }
        case .time: return timeChoices.map { (NativeScheduleCadence.clock($0), $0 == rule.minute) }
        case .day: return (1...7).map { (NativeScheduleCadence.weekdayName($0), $0 == rule.weekday) }
        case .results: return [(store.companion.leading, draft.owner == .dot), ("Its own chat", draft.owner == .conversation)]
        case .ends: return [("Never", draft.endsAt == nil), ("On date", draft.endsAt != nil)]
        }
    }

    static func firstEnd(from now: Date, calendar: Calendar) -> Date {
        calendar.startOfDay(for: calendar.date(byAdding: .month, value: 1, to: now) ?? now)
    }

    private func pick(_ open: ScheduleSheetMenu, _ index: Int) {
        switch open {
        case .kind:
            let picked = Repeat.allCases[index]
            if picked != rule.mode {
                rule.mode = picked
                ruleOpen = true
            }
        case .time: rule.setStart(timeChoices[index], calendar: calendar)
        case .day: rule.weekday = index + 1
        case .results: draft.owner = index == 0 ? .dot : .conversation
        case .ends:
            if index == 0 { draft.endsAt = nil } else if draft.endsAt == nil { draft.endsAt = Self.firstEnd(from: Date(), calendar: calendar) }
        }
    }

    private var ruleBox: some View {
        box {
            VStack(spacing: 0) {
                row("Repeat") { value(rule.mode.title, color: ScheduleSheetLook.secondary, opens: .kind) }
                    .padding(.top, 1.5)
                    .frame(height: ScheduleSheetLook.row)
                    .anchorPreference(key: ScheduleSheetMenuAnchor.self, value: .bounds) { [.kind: $0] }
                line()
                if rowsOpen { ruleRows } else { summaryRow }
            }
            .padding(.bottom, 1)
        }
    }

    private var summaryRow: some View {
        HStack(spacing: 0) {
            Text(Self.ruleLine(rule.cadence(calendar: calendar), now: Date(), calendar: calendar, locale: .current))
                .font(.system(size: ScheduleSheetLook.textSize)).foregroundStyle(ScheduleSheetLook.primary)
            Spacer(minLength: 8)
            Button { ruleOpen = true } label: {
                Text("Edit rule").font(.system(size: ScheduleSheetLook.textSize)).foregroundStyle(ScheduleSheetLook.quiet).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 21)
        .padding(.trailing, 28)
        .frame(height: ScheduleSheetLook.row)
    }

    private func dayButton(_ day: Date, picking: Binding<Bool>, label: String, set: @escaping (Date) -> Void) -> some View {
        Button { picking.wrappedValue = true } label: {
            HStack(spacing: 13) {
                Text(NativeScheduleClock.formatter("yMMMd", calendar: calendar, locale: .current).string(from: day))
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }
            .font(.system(size: ScheduleSheetLook.textSize)).foregroundStyle(ScheduleSheetLook.primary).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: picking, arrowEdge: .bottom) {
            DatePicker(label, selection: Binding(get: { day }, set: set), in: Date()..., displayedComponents: .date)
                .datePickerStyle(.graphical).labelsHidden().environment(\.calendar, calendar).padding(10)
        }
    }

    @ViewBuilder private var endRows: some View {
        line()
        row("End repeat") { value(draft.endsAt == nil ? "Never" : "On date", opens: .ends) }
            .anchorPreference(key: ScheduleSheetMenuAnchor.self, value: .bounds) { [.ends: $0] }
        if let end = draft.endsAt {
            line()
            row("Date") { dayButton(end, picking: $pickingEnd, label: "Date") { draft.endsAt = calendar.startOfDay(for: $0) } }
        }
    }

    @ViewBuilder private var ruleRows: some View {
        kindRows
        if rule.mode != .once { endRows }
    }

    @ViewBuilder private var kindRows: some View {
        switch rule.mode {
        case .hours:
            row("Every") {
                HStack(spacing: 6) {
                    if renderSafe {
                        Text(String(rule.hours))
                    } else {
                        TextField("", value: Binding(get: { rule.hours }, set: { rule.hours = min(max($0, 1), NativeScheduleCadence.maximumHours) }), format: .number)
                            .textFieldStyle(.plain).multilineTextAlignment(.trailing).frame(width: 34).accessibilityLabel("Every")
                    }
                    Text("hours")
                }
                .font(.system(size: ScheduleSheetLook.textSize)).foregroundStyle(ScheduleSheetLook.primary)
            }
        case .daily, .weekdays:
            timeRow("Time")
        case .weekly:
            row("On") { value(NativeScheduleCadence.weekdayName(rule.weekday), opens: .day) }
                .anchorPreference(key: ScheduleSheetMenuAnchor.self, value: .bounds) { [.day: $0] }
            line()
            timeRow("Time")
        case .once:
            row("Date") { dayButton(rule.onceAt, picking: $pickingDay, label: "Date") { rule.setDay($0, calendar: calendar) } }
            line()
            timeRow("Start time")
        }
    }

    private func timeRow(_ label: String) -> some View {
        row(label) { value(Self.timeText(rule.minute, zone: calendar.timeZone), opens: .time) }
            .anchorPreference(key: ScheduleSheetMenuAnchor.self, value: .bounds) { [.time: $0] }
    }

    private var resultsBox: some View {
        box {
            row("Results go to") { value(draft.owner == .dot ? store.companion.leading : "Its own chat", opens: .results) }
                .anchorPreference(key: ScheduleSheetMenuAnchor.self, value: .bounds) { [.results: $0] }
        }
    }

    private func pill(_ title: String, fill: Color, text: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: ScheduleSheetLook.textSize, weight: .medium)).foregroundStyle(text)
                .padding(.horizontal, 17.5).frame(height: 36).background(fill).clipShape(Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var buttons: some View {
        HStack(spacing: 12) {
            Spacer(minLength: 0)
            if let existing {
                pill(existing.enabled ? "Pause" : "Resume", fill: ScheduleSheetLook.plainButton, text: ScheduleSheetLook.primary) {
                    store.setSchedule(existing.id, enabled: !existing.enabled)
                    dismiss()
                }
            } else {
                pill("Cancel", fill: ScheduleSheetLook.plainButton, text: ScheduleSheetLook.primary) { dismiss() }
            }
            pill(isNew ? "Create" : "Save", fill: canSave ? ScheduleSheetLook.mainButton : ScheduleSheetLook.mainButtonOff, text: ScheduleSheetLook.mainButtonText) { save() }
                .allowsHitTesting(canSave)
                .accessibilityAddTraits(canSave ? [] : .isStaticText)
                .keyboardShortcut(.defaultAction)
        }
        .padding(.top, 21)
        .padding(.bottom, 20.5)
        .padding(.trailing, 20.5)
    }

    private func save() {
        guard canSave else { return }
        let saving = current
        do {
            _ = try NativeSchedule(owner: saving.owner, workerType: saving.workerType, title: saving.title,
                                   instruction: saving.instruction, cadence: saving.cadence, timeZone: .current)
        } catch {
            problem = error.localizedDescription
            return
        }
        if case .once(let at) = saving.cadence, at <= Date(), isNew || saving.cadence != loaded.cadence {
            problem = "Pick a time that is still ahead."
            return
        }
        onSave(saving)
        dismiss()
    }
}

struct ScheduleSheetDropdown: View {
    let items: [(String, Bool)]
    let pick: (Int) -> Void
    @Environment(\.renderSafe) private var renderSafe
    static let most = 9

    static func height(_ count: Int) -> CGFloat { CGFloat(min(count, most)) * ScheduleSheetLook.menuItem + 9 }

    private var shown: Range<Int> {
        guard renderSafe, items.count > Self.most else { return items.indices }
        let chosen = items.firstIndex { $0.1 } ?? 0
        let first = min(max(chosen - Self.most / 2, 0), items.count - Self.most)
        return first..<(first + Self.most)
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(Array(shown), id: \.self) { index in
                Button { pick(index) } label: {
                    HStack(spacing: 0) {
                        Text(items[index].0).font(.system(size: ScheduleSheetLook.textSize)).foregroundStyle(ScheduleSheetLook.primary)
                        Spacer(minLength: 8)
                        if items[index].1 {
                            Image(systemName: "checkmark").font(.system(size: 11, weight: .regular)).foregroundStyle(ScheduleSheetLook.primary)
                        }
                    }
                    .padding(.leading, 8.5)
                    .padding(.trailing, 8)
                    .frame(height: ScheduleSheetLook.menuItem)
                    .background(items[index].1 ? ScheduleSheetLook.menuPicked : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 4.5)
    }

    var body: some View {
        Group {
            if renderSafe || items.count <= Self.most {
                rows
            } else {
                ScrollViewReader { proxy in
                    ScrollView { rows }
                        .frame(height: Self.height(items.count))
                        .onAppear { if let chosen = items.firstIndex(where: { $0.1 }) { proxy.scrollTo(chosen, anchor: .center) } }
                }
            }
        }
        .frame(width: ScheduleSheetLook.menuWidth)
        .background(ScheduleSheetLook.menuFill)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(ScheduleSheetLook.menuStroke, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
    }
}

struct ShotSafeScroll<Content: View>: View {
    let renderSafe: Bool
    var axis: Axis.Set = .vertical
    @ViewBuilder let content: () -> Content

    var body: some View {
        if renderSafe {
            VStack(spacing: 0) { content() }.frame(maxWidth: .infinity, maxHeight: axis == .vertical ? .infinity : nil, alignment: .topLeading)
        } else {
            ScrollView(axis, showsIndicators: axis.contains(.horizontal)) { content() }
        }
    }
}
