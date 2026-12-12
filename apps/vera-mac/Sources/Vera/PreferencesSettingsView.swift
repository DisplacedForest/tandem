import SwiftUI

struct PreferencesSettingsView: View {
    @EnvironmentObject var store: ChatStore
    @State private var rows: [NativePreference] = []
    @State private var draft = ""
    @State private var editingID: String?
    @State private var editingText = ""
    @State private var problem: String?
    @FocusState private var addFocused: Bool
    var focusRequest = 0

    var body: some View {
        if let preferences = store.nativePreferenceStore {
            VStack(alignment: .leading, spacing: 8) {
                CompanionNamedText(template: "{name} follows these everywhere. You can also just say one in chat.")
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                ForEach(rows) { row in
                    if editingID == row.id {
                        HStack(spacing: 8) {
                            TextField("Preference", text: $editingText)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { save(row, preferences) }
                            Button("Save") { save(row, preferences) }
                                .disabled(editingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            Button("Cancel") { editingID = nil }
                        }
                    } else {
                        HStack(spacing: 8) {
                            Text(row.statement).font(.system(size: 12)).textSelection(.enabled)
                            Spacer()
                            Button("Edit") {
                                editingID = row.id
                                editingText = row.statement
                            }
                            Button("Remove", role: .destructive) { remove(row, preferences) }
                        }
                    }
                }
                if rows.count >= NativePreferenceStore.maximumActive {
                    Text(NativePreferenceStoreError(reason: .full).localizedDescription)
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                } else {
                    HStack(spacing: 8) {
                        TextField("", text: $draft, prompt: Text("Add a preference"))
                            .labelsHidden()
                            .accessibilityLabel("Add a preference")
                            .textFieldStyle(.roundedBorder)
                            .focused($addFocused)
                            .onSubmit { add(preferences) }
                        Button("Add") { add(preferences) }
                            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                if let problem {
                    Text(problem).font(.system(size: 11)).foregroundStyle(.orange)
                }
            }
            .onAppear { reload(preferences) }
            .onChange(of: store.preferencesRevision) { reload(preferences) }
            .onChange(of: focusRequest) { addFocused = true }
        } else {
            Label { Text("Local storage is unavailable, so preferences cannot be edited.") } icon: { InterfaceIconView(icon: .warning, size: InterfaceIconSize.small) }
                .font(.system(size: 12)).foregroundStyle(.orange)
        }
    }

    private func reload(_ preferences: NativePreferenceStore) {
        do {
            rows = try preferences.active()
            problem = nil
        } catch {
            problem = "Preferences couldn't load."
        }
    }

    private func add(_ preferences: NativePreferenceStore) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        do {
            try preferences.add(statement: text, recognize: true)
            draft = ""
            reload(preferences)
        } catch let error as NativePreferenceStoreError {
            problem = error.localizedDescription
        } catch {
            problem = "That preference couldn't save."
        }
    }

    private func save(_ row: NativePreference, _ preferences: NativePreferenceStore) {
        do {
            try preferences.updateStatement(id: row.id, statement: editingText)
            editingID = nil
            reload(preferences)
        } catch let error as NativePreferenceStoreError {
            problem = error.localizedDescription
        } catch {
            problem = "That change couldn't save."
        }
    }

    private func remove(_ row: NativePreference, _ preferences: NativePreferenceStore) {
        do {
            try preferences.remove(id: row.id)
            if editingID == row.id { editingID = nil }
            reload(preferences)
        } catch {
            problem = "That preference couldn't be removed."
        }
    }
}
