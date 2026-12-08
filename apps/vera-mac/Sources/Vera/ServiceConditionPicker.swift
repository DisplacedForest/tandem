import SwiftUI

struct ServiceConditionPicker: Equatable, Hashable, Sendable {
    struct Line: Equatable, Hashable, Identifiable, Sendable {
        let key: String
        let name: String
        let value: String
        var ticked = true

        var id: String { key }
        var text: String { ticked ? "\(name) is \(value)" : "Any \(name)" }
    }

    let heading: String
    private(set) var lines: [Line]

    init?(service: NativeServiceTool, arguments: [String: NativeJSONValue]) {
        guard service.fits, !arguments.isEmpty, NativeCardChoices.readsOneWay(arguments) else { return nil }
        heading = "Always allow \(service.quotedTool) in \(service.service) when"
        lines = NativeCompanionWorker.shownOrder(Array(arguments.keys)).compactMap { key -> Line? in
            arguments[key].map { Line(key: key, name: RuleRows.argumentName(key), value: RuleRows.shownValue($0)) }
        }
    }

    static func chat(_ subject: NativeCardSubject) -> ServiceConditionPicker? {
        guard let service = subject.service, let call = NativeCardChoices.call(subject) else { return nil }
        return ServiceConditionPicker(service: service, arguments: call.arguments)
    }

    static func task(_ service: NativeServiceTool, arguments: String?) -> ServiceConditionPicker? {
        guard let arguments, let data = arguments.data(using: .utf8),
              let object = try? NativeJSONValue.piRead(data).piObject else { return nil }
        return ServiceConditionPicker(service: service, arguments: object)
    }

    var free: [String] { lines.filter { !$0.ticked }.map(\.key) }

    func locked(_ key: String) -> Bool {
        lines.filter(\.ticked).count == 1 && lines.contains { $0.key == key && $0.ticked }
    }

    mutating func toggle(_ key: String) {
        guard !locked(key), let index = lines.firstIndex(where: { $0.key == key }) else { return }
        lines[index].ticked.toggle()
    }
}

struct ServiceConditionPickerSheet: View {
    static let lockedHint = "At least one stays ticked"

    @State private var picker: ServiceConditionPicker
    let onAllow: ([String]) -> Void
    let onCancel: () -> Void
    @Environment(\.renderSafe) private var renderSafe

    init(picker: ServiceConditionPicker, onAllow: @escaping ([String]) -> Void, onCancel: @escaping () -> Void) {
        _picker = State(initialValue: picker)
        self.onAllow = onAllow
        self.onCancel = onCancel
    }

    private func row(_ line: ServiceConditionPicker.Line) -> some View {
        Button { picker.toggle(line.key) } label: {
            HStack(alignment: .top, spacing: 10) {
                InterfaceIconView(icon: line.ticked ? .checkboxOn : .checkboxOff, size: InterfaceIconSize.regular)
                    .foregroundStyle(line.ticked ? Theme.accent : Theme.textSecondary)
                    .padding(.top, 1)
                Text(verbatim: line.text).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(line.ticked ? Theme.accent.opacity(0.12) : Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(line.ticked ? Theme.accent.opacity(0.5) : Color.clear, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(line.text)
        .accessibilityAddTraits(line.ticked ? .isSelected : [])
        .accessibilityHint(picker.locked(line.key) ? Self.lockedHint : "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: picker.heading)
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.warmTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
            ShotSafeScroll(renderSafe: renderSafe) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(picker.lines) { line in row(line) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: renderSafe ? nil : 280)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(ServiceAllowConfirm.cancel, action: onCancel)
                    .buttonStyle(ConversationButtonStyle(kind: .secondary)).keyboardShortcut(.cancelAction)
                Button(ServiceAllowConfirm.allow) { onAllow(picker.free) }
                    .buttonStyle(ConversationButtonStyle(kind: .primary))
            }
        }
        .padding(20)
        .frame(width: 440, alignment: .leading)
        .background(Theme.cardFill)
    }
}
