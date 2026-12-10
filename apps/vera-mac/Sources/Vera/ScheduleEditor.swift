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

struct ScheduleEditor: View {
    enum Repeat: String, CaseIterable, Identifiable {
        case daily, weekdays, weekly, hours, once
        var id: String { rawValue }
        var title: String {
            switch self {
            case .daily: return "Every day"
            case .weekdays: return "Weekdays"
            case .weekly: return "Weekly"
            case .hours: return "Every few hours"
            case .once: return "Once"
            }
        }
    }

    let target: ScheduleEditorTarget
    let onSave: (NativeScheduleDraft) -> Void
    @EnvironmentObject var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.renderSafe) private var renderSafe
    @State private var draft: NativeScheduleDraft
    @State private var repeatMode: Repeat = .daily
    @State private var time = Date()
    @State private var weekday = 2
    @State private var hours = 6
    @State private var onceAt = Date().addingTimeInterval(3600)
    @State private var problem: String?

    init(target: ScheduleEditorTarget, draft: NativeScheduleDraft = NativeScheduleDraft(), onSave: @escaping (NativeScheduleDraft) -> Void) {
        self.target = target
        self.onSave = onSave
        _draft = State(initialValue: draft)
    }

    static let instructionLabel = "What to do"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(isNew ? "New schedule" : "Edit schedule").font(.system(size: 17, weight: .semibold)).padding(.bottom, 14)
            Form {
                if renderSafe {
                    LabeledContent("Name") { Text(draft.title) }
                } else {
                    TextField("Name", text: $draft.title, prompt: Text("Morning news check"))
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(Self.instructionLabel)
                    instructionField
                        .font(.system(size: 13))
                        .frame(minHeight: 90)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .background(Theme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.hairline, lineWidth: 1))
                }
                Picker("Results go to", selection: $draft.owner) {
                    Text(store.companion.leading).tag(NativeScheduleOwner.dot)
                    Text("Its own chat").tag(NativeScheduleOwner.conversation)
                }
                Picker("Repeat", selection: $repeatMode) {
                    ForEach(Repeat.allCases) { Text($0.title).tag($0) }
                }
                switch repeatMode {
                case .daily, .weekdays:
                    if renderSafe {
                        LabeledContent("Time") { Text(time.formatted(date: .omitted, time: .shortened)) }
                    } else {
                        DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                    }
                case .weekly:
                    Picker("Day", selection: $weekday) {
                        ForEach(1...7, id: \.self) { Text(NativeScheduleCadence.weekdayName($0)).tag($0) }
                    }
                    DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                case .hours:
                    Stepper("Every \(hours) \(hours == 1 ? "hour" : "hours")", value: $hours, in: 1...NativeScheduleCadence.maximumHours)
                case .once:
                    DatePicker("When", selection: $onceAt, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                }
            }
            .formStyle(.columns)
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(Theme.textSecondary).padding(.top, 10)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Create" : "Save") { save() }.keyboardShortcut(.defaultAction)
            }
            .padding(.top, 16)
        }
        .padding(22)
        .frame(width: 480)
        .onAppear(perform: load)
    }

    @ViewBuilder private var instructionField: some View {
        if renderSafe {
            Text(draft.instruction).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            TextEditor(text: $draft.instruction)
        }
    }

    private var isNew: Bool {
        if case .new = target { return true }
        return false
    }

    private func load() {
        guard case .existing(let schedule) = target else { return }
        draft = NativeScheduleDraft(schedule)
        switch schedule.cadence {
        case .daily(let minute): repeatMode = .daily; time = Self.date(minute: minute)
        case .weekdays(let minute): repeatMode = .weekdays; time = Self.date(minute: minute)
        case .weekly(let day, let minute): repeatMode = .weekly; weekday = day; time = Self.date(minute: minute)
        case .everyHours(let count): repeatMode = .hours; hours = count
        case .once(let at): repeatMode = .once; onceAt = at
        }
    }

    private static func date(minute: Int) -> Date {
        Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: Date()) ?? Date()
    }

    private var minuteOfDay: Int {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    private func save() {
        switch repeatMode {
        case .daily: draft.cadence = .daily(minuteOfDay: minuteOfDay)
        case .weekdays: draft.cadence = .weekdays(minuteOfDay: minuteOfDay)
        case .weekly: draft.cadence = .weekly(weekday: weekday, minuteOfDay: minuteOfDay)
        case .hours: draft.cadence = .everyHours(hours)
        case .once: draft.cadence = .once(onceAt)
        }
        do {
            _ = try NativeSchedule(owner: draft.owner, workerType: draft.workerType, title: draft.title,
                                   instruction: draft.instruction, cadence: draft.cadence, timeZone: .current)
        } catch {
            problem = error.localizedDescription
            return
        }
        if case .once(let at) = draft.cadence, at <= Date() {
            problem = "Pick a time that is still ahead."
            return
        }
        onSave(draft)
        dismiss()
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
