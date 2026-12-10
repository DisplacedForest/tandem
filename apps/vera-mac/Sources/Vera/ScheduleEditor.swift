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
    case kind, time, day, results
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
    static let cardRow: CGFloat = 47
    static let promptHeight: CGFloat = 174
    static let newPromptHeight: CGFloat = 122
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
    static let mainButtonText = Color(light: "#FFFFFF", dark: "#222222")
    static let menuFill = Color(light: "#FFFFFF", dark: "#2E2E2E")
    static let menuStroke = Color(light: "#D5D5D5", dark: "#4E4E4E")
    static let menuPicked = Color(light: "#E7E7E7", dark: "#3E3E3E")
}

struct ScheduleEditor: View {
    enum Repeat: String, CaseIterable, Identifiable {
        case hours, daily, weekdays, weekly
        var id: String { rawValue }
        var title: String {
            switch self {
            case .hours: return "Interval"
            case .daily: return "Daily"
            case .weekdays: return "Weekdays"
            case .weekly: return "Weekly"
            }
        }
    }

    struct Rule: Equatable {
        var mode: Repeat = .daily
        var repeats = true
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
                repeats = false
                onceAt = at
                let parts = calendar.dateComponents([.hour, .minute], from: at)
                minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            }
        }

        func cadence() -> NativeScheduleCadence {
            guard repeats else { return .once(onceAt) }
            switch mode {
            case .daily: return .daily(minuteOfDay: minute)
            case .weekdays: return .weekdays(minuteOfDay: minute)
            case .weekly: return .weekly(weekday: weekday, minuteOfDay: minute)
            case .hours: return .everyHours(hours)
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
    @EnvironmentObject var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.renderSafe) private var renderSafe
    @State private var draft: NativeScheduleDraft
    @State private var loaded: NativeScheduleDraft
    @State private var rule: Rule
    @State private var menu: ScheduleSheetMenu?
    @State private var pickingDay = false
    @State private var problem: String?

    init(target: ScheduleEditorTarget, draft: NativeScheduleDraft = NativeScheduleDraft(), opens: ScheduleSheetMenu? = nil,
         onSave: @escaping (NativeScheduleDraft) -> Void) {
        self.target = target
        self.onSave = onSave
        self.opens = opens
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

    static func title(new: Bool) -> String { new ? "Schedule a task" : "Edit task" }
    static let promptPlaceholder = "Instructions..."
    static let switchLabel = "Repeat task"

    static func promptHeight(_ text: String) -> CGFloat {
        let width = ScheduleSheetLook.boxWidth - 43
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3
        let bounds = NSAttributedString(string: text.isEmpty ? " " : text, attributes: [.font: NSFont.systemFont(ofSize: ScheduleSheetLook.textSize), .paragraphStyle: style])
            .boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return min(max(ceil(bounds.height) + 36, ScheduleSheetLook.newPromptHeight), ScheduleSheetLook.promptHeight)
    }

    static func name(from instruction: String) -> String {
        let first = instruction.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        var kept = ""
        var scalars = 0
        for character in first {
            scalars += character.unicodeScalars.count
            if scalars > 120 { break }
            kept.append(character)
        }
        return kept.trimmingCharacters(in: .whitespaces)
    }

    static func changed(_ draft: NativeScheduleDraft, from loaded: NativeScheduleDraft) -> Bool { draft != loaded }

    static func times(including minute: Int) -> [Int] {
        Array(Set(stride(from: 0, to: 24 * 60, by: 15)).union([minute])).sorted()
    }

    static func timeText(_ minute: Int, zone: TimeZone, on day: Date?) -> String {
        let short = day.flatMap { zone.abbreviation(for: $0) } ?? zone.localizedName(for: .shortGeneric, locale: Locale(identifier: "en_US")) ?? ""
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
        value.cadence = rule.cadence()
        if isNew {
            value.title = Self.name(from: draft.instruction)
            value.namesItself = true
        }
        return value
    }

    static func allowsSave(new: Bool, current: NativeScheduleDraft, loaded: NativeScheduleDraft) -> Bool {
        new ? !current.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty : changed(current, from: loaded)
    }

    static func showsSwitch(new: Bool, loaded: NativeScheduleDraft) -> Bool {
        if case .once = loaded.cadence, !new { return true }
        return false
    }

    static func placement(row: CGRect, count: Int, sheet: CGFloat) -> (y: CGFloat, rows: Int) {
        let below = row.maxY + 1.5
        let wanted = min(count, ScheduleSheetDropdown.most)
        func fits(_ room: CGFloat) -> Int { max(0, Int((room - 9) / ScheduleSheetLook.menuItem)) }
        let under = fits(sheet - 8 - below)
        let over = fits(row.minY - 1.5 - 8)
        if under >= wanted { return (below, wanted) }
        if over >= wanted { return (row.minY - 1.5 - ScheduleSheetDropdown.height(wanted), wanted) }
        if under >= over { return (below, max(1, under)) }
        return (row.minY - 1.5 - ScheduleSheetDropdown.height(max(1, over)), max(1, over))
    }

    private var canSave: Bool { Self.allowsSave(new: isNew, current: current, loaded: loaded) }
    private var openMenu: ScheduleSheetMenu? { renderSafe ? opens : menu }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            VStack(alignment: .leading, spacing: ScheduleSheetLook.gap) {
                if !isNew { nameBox }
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
                    let rect = proxy[anchor]
                    let placed = Self.placement(row: rect, count: items.count, sheet: proxy.size.height)
                    Color.clear.contentShape(Rectangle()).onTapGesture { menu = nil }
                    ScheduleSheetDropdown(items: items, rows: placed.rows, pick: { index in
                        pick(open, index)
                        menu = nil
                    })
                    .offset(x: rect.maxX - 22.5 - ScheduleSheetLook.menuWidth, y: placed.y)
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
            Button { if menu != nil { menu = nil } else { dismiss() } } label: {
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
        let height = Self.promptHeight(draft.instruction)
        return box {
            Group {
                if renderSafe {
                    Text(draft.instruction.isEmpty && isNew ? Self.promptPlaceholder : draft.instruction).lineSpacing(3)
                        .foregroundStyle(draft.instruction.isEmpty ? ScheduleSheetLook.quiet : ScheduleSheetLook.primary)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(.leading, 19).padding(.trailing, 24)
                } else {
                    TextEditor(text: $draft.instruction).lineSpacing(3).scrollContentBackground(.hidden)
                        .foregroundStyle(ScheduleSheetLook.primary)
                        .padding(.leading, 14).padding(.trailing, 19).accessibilityLabel(Self.instructionLabel)
                        .overlay(alignment: .topLeading) {
                            if draft.instruction.isEmpty && isNew {
                                Text(Self.promptPlaceholder).foregroundStyle(ScheduleSheetLook.quiet).padding(.leading, 19).allowsHitTesting(false)
                            }
                        }
                }
            }
            .font(.system(size: ScheduleSheetLook.textSize))
            .padding(.top, 18)
            .frame(height: height - 14, alignment: .top)
            .clipped()
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.86),
                                         .init(color: .black.opacity(height < ScheduleSheetLook.promptHeight ? 1 : 0.35), location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            .frame(height: height, alignment: .top)
        }
    }

    private func line() -> some View {
        Rectangle().fill(ScheduleSheetLook.stroke).frame(height: 1).padding(.horizontal, 17)
    }

    private func value(_ text: String, sets label: String, color: Color = ScheduleSheetLook.secondary, opens choice: ScheduleSheetMenu) -> some View {
        Button { menu = menu == choice ? nil : choice } label: {
            HStack(spacing: 13) {
                Text(text).font(.system(size: ScheduleSheetLook.textSize)).foregroundStyle(color)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(color)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label + ", " + text)
    }

    private func row<Trailing: View>(_ label: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 0) {
            Text(label).font(.system(size: ScheduleSheetLook.textSize)).foregroundStyle(ScheduleSheetLook.primary)
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.leading, 21)
        .padding(.trailing, 25.5)
        .frame(height: ScheduleSheetLook.cardRow)
    }

    private var timeChoices: [Int] { Self.times(including: rule.minute) }

    private func menuItems(_ open: ScheduleSheetMenu) -> [(String, Bool)] {
        switch open {
        case .kind: return Repeat.allCases.map { ($0.title, $0 == rule.mode) }
        case .time: return timeChoices.map { (NativeScheduleCadence.clock($0), $0 == rule.minute) }
        case .day: return (1...7).map { (NativeScheduleCadence.weekdayName($0), $0 == rule.weekday) }
        case .results: return [(store.companion.leading, draft.owner == .dot), ("Its own chat", draft.owner == .conversation)]
        }
    }

    private func pick(_ open: ScheduleSheetMenu, _ index: Int) {
        switch open {
        case .kind:
            rule.mode = Repeat.allCases[index]
        case .time: rule.setStart(timeChoices[index], calendar: calendar)
        case .day: rule.weekday = index + 1
        case .results: draft.owner = index == 0 ? .dot : .conversation
        }
    }

    private var showsSwitch: Bool { Self.showsSwitch(new: isNew, loaded: loaded) }

    private var ruleBox: some View {
        box {
            VStack(spacing: 0) {
                if showsSwitch {
                    row(Self.switchLabel) { ScheduleSheetSwitch(isOn: $rule.repeats).accessibilityLabel(Self.switchLabel) }
                    line()
                }
                if rule.repeats {
                    row("Repeat") { value(rule.mode.title, sets: "Repeat", opens: .kind) }
                        .anchorPreference(key: ScheduleSheetMenuAnchor.self, value: .bounds) { [.kind: $0] }
                    line()
                    kindRows
                } else {
                    onceRows
                }
            }
            .padding(.top, 1)
            .padding(.bottom, 2)
        }
    }

    private func dayButton(_ day: Date, picking: Binding<Bool>, label: String, set: @escaping (Date) -> Void) -> some View {
        Button { picking.wrappedValue = true } label: {
            HStack(spacing: 13) {
                Text(NativeScheduleClock.formatter("yMMMd", calendar: calendar, locale: .current).string(from: day))
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }
            .font(.system(size: ScheduleSheetLook.textSize)).foregroundStyle(ScheduleSheetLook.secondary).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: picking, arrowEdge: .bottom) {
            DatePicker(label, selection: Binding(get: { day }, set: set), in: Date()..., displayedComponents: .date)
                .datePickerStyle(.graphical).labelsHidden().environment(\.calendar, calendar).padding(10)
        }
    }

    @ViewBuilder private var onceRows: some View {
        row("Date") { dayButton(rule.onceAt, picking: $pickingDay, label: "Date") { rule.setDay($0, calendar: calendar) } }
        line()
        timeRow("Start time", on: rule.onceAt)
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
                    Text("hours").foregroundStyle(ScheduleSheetLook.secondary)
                }
                .font(.system(size: ScheduleSheetLook.textSize)).foregroundStyle(ScheduleSheetLook.primary)
            }
        case .daily, .weekdays:
            timeRow("Time")
        case .weekly:
            row("On") { value(NativeScheduleCadence.weekdayName(rule.weekday), sets: "On", opens: .day) }
                .anchorPreference(key: ScheduleSheetMenuAnchor.self, value: .bounds) { [.day: $0] }
            line()
            timeRow("Time")
        }
    }

    private func timeRow(_ label: String, on day: Date? = nil) -> some View {
        row(label) { value(Self.timeText(rule.minute, zone: calendar.timeZone, on: day), sets: label, opens: .time) }
            .anchorPreference(key: ScheduleSheetMenuAnchor.self, value: .bounds) { [.time: $0] }
    }

    private var resultsBox: some View {
        box {
            row("Results go to") { value(draft.owner == .dot ? store.companion.leading : "Its own chat", sets: "Results go to", opens: .results) }
                .anchorPreference(key: ScheduleSheetMenuAnchor.self, value: .bounds) { [.results: $0] }
        }
    }

    private func pill(_ title: String, fill: Color, text: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: ScheduleSheetLook.textSize)).foregroundStyle(text)
                .padding(.horizontal, 17.5).frame(height: 36).background(fill).clipShape(Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var buttons: some View {
        HStack(spacing: 12) {
            Spacer(minLength: 0)
            if let existing {
                pill(existing.enabled ? "Pause" : "Resume", fill: ScheduleSheetLook.plainButton, text: ScheduleSheetLook.primary) {
                    if Self.changed(current, from: loaded), !commit() { return }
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

    private func commit() -> Bool {
        let saving = current
        do {
            _ = try NativeSchedule(owner: saving.owner, workerType: saving.workerType, title: saving.title,
                                   instruction: saving.instruction, cadence: saving.cadence, timeZone: calendar.timeZone)
        } catch {
            problem = error.localizedDescription
            return false
        }
        if case .once(let at) = saving.cadence, at <= Date(), saving.cadence != loaded.cadence {
            problem = "Pick a time that is still ahead."
            return false
        }
        onSave(saving)
        return true
    }

    private func save() {
        guard canSave, commit() else { return }
        dismiss()
    }
}

struct ScheduleSheetSwitch: View {
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            Capsule().fill(isOn ? Color(light: "#3C8248", dark: "#4A8A4F") : Color(light: "#C8C8C8", dark: "#4A4A4A"))
                .frame(width: 33, height: 22)
                .overlay(alignment: isOn ? .trailing : .leading) { Circle().fill(Color.white).frame(width: 18, height: 18).padding(2) }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

struct ScheduleSheetDropdown: View {
    let items: [(String, Bool)]
    var rows = ScheduleSheetDropdown.most
    let pick: (Int) -> Void
    @Environment(\.renderSafe) private var renderSafe
    @State private var hovered: Int?
    static let most = 9

    static func height(_ count: Int) -> CGFloat { CGFloat(min(count, most)) * ScheduleSheetLook.menuItem + 9 }

    private var shown: Range<Int> {
        guard renderSafe, items.count > rows else { return items.indices }
        let chosen = items.firstIndex { $0.1 } ?? 0
        let first = min(max(chosen - rows / 2, 0), items.count - rows)
        return first..<(first + rows)
    }

    private var list: some View {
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
                    .background(hovered == index ? ScheduleSheetLook.menuPicked : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(items[index].1 ? .isSelected : [])
                .onHover { inside in hovered = inside ? index : (hovered == index ? nil : hovered) }
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 4.5)
    }

    var body: some View {
        Group {
            if renderSafe || items.count <= rows {
                list
            } else {
                ScrollViewReader { proxy in
                    ScrollView { list }
                        .frame(height: Self.height(rows))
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
