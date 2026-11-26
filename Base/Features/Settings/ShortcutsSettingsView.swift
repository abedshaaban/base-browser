import SwiftUI

/// Settings → Shortcuts: every command with its keyboard shortcut. Click one and press new keys to change it.
struct ShortcutsSettingsView: View {
    @AppStorage(DefaultsKey.keyboardShortcuts) private var savedShortcuts = ""
    @State private var recorder = ShortcutRecorder()
    @State private var search = ""

    var body: some View {
        let map = ShortcutMap(encoded: savedShortcuts)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search commands or keys", text: $search)
                        .textFieldStyle(.plain)
                }
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))

                Button("Restore Defaults") { recorder.resetAll() }
                    .disabled(!map.hasChanges)
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 4)

            Form {
                ForEach(ShortcutAction.Category.allCases) { category in
                    let actions = Self.matching(search, in: category, map: map)
                    if !actions.isEmpty {
                        Section(category.title) {
                            ForEach(actions) { ShortcutRow(action: $0, map: map, recorder: recorder) }
                        }
                    }
                }
                Section {} footer: {
                    Text("Click a shortcut and press the new keys. Delete removes the shortcut, Esc cancels. "
                        + "⌘1–9 always switch tabs and ⌃1–9 always switch spaces.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        }
        .onDisappear { recorder.stop() }
    }

    /// Commands in `category` whose name or current shortcut contains the search text ("zoom", "⌘T", "tab").
    static func matching(_ search: String, in category: ShortcutAction.Category, map: ShortcutMap) -> [ShortcutAction] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        return ShortcutAction.allCases.filter { action in
            guard action.category == category else { return false }
            if query.isEmpty { return true }
            return action.title.lowercased().contains(query) || (map[action]?.display.lowercased().contains(query) ?? false)
        }
    }
}

private struct ShortcutRow: View {
    let action: ShortcutAction
    let map: ShortcutMap
    let recorder: ShortcutRecorder

    private var isRecording: Bool { recorder.recording == action }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(action.title)
                Spacer(minLength: 12)
                if map.isCustomised(action) {
                    Button { recorder.reset(action) } label: { Image(systemName: "arrow.uturn.backward") }
                        .buttonStyle(.borderless)
                        .help("Restore the default (\(action.defaultShortcut?.display ?? "none"))")
                }
                Button { recorder.toggle(action) } label: {
                    Text(isRecording ? "Press keys…" : map[action]?.display ?? "None")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(isRecording ? AnyShapeStyle(.white) : map[action] == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                        .frame(minWidth: 92)
                        .padding(.vertical, 3)
                        .padding(.horizontal, 6)
                        .background(
                            isRecording ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary.opacity(0.8)),
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                }
                .buttonStyle(.plain)
                .help("Click, then press the new shortcut")
                .accessibilityLabel("\(action.title) shortcut")
                .accessibilityValue(isRecording ? "Recording" : map[action]?.display ?? "None")
            }
            if isRecording, let message = recorder.message {
                Text(message).font(.caption).foregroundStyle(.red)
            }
            if let conflict = recorder.conflict, conflict.action == action {
                HStack(spacing: 8) {
                    Text("\(conflict.shortcut.display) is already used by “\(conflict.owner.title)”.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer(minLength: 8)
                    Button("Cancel") { recorder.cancelConflict() }
                    Button("Replace") { recorder.replaceConflict() }
                }
                .controlSize(.small)
            }
        }
    }
}
