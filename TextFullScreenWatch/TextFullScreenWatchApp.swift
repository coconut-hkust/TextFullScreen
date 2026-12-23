import SwiftUI

/// TextFullScreen on Apple Watch: type, scribble or dictate a few words or an emoji, and show it as
/// big as the screen allows, looking the way it does on the iPhone.
@main
struct TextFullScreenWatchApp: App {
    init() {
        WatchSessionReceiver.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            WatchEditorView()
        }
    }
}

/// The first screen: a text field, a few quick emoji, moving text on or off, and recent texts.
struct WatchEditorView: View {
    @Bindable private var store = WatchStore.shared
    @State private var draft = ""

    private let emojiColumns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 4)

    var body: some View {
        // Swapped in place rather than presented, so no close button sits on top of the text
        if let shown = store.shown {
            WatchFullScreenView(text: shown)
                .id(shown) // New text starts moving from the edge
        } else {
            editor
        }
    }

    private var editor: some View {
        NavigationStack {
            List {
                Section {
                    // A standard text field, so the watch's keyboard, Scribble and dictation all
                    // work, and the iPhone offers to type for it
                    TextField("Type something", text: $draft)
                        .submitLabel(.go)
                        .onSubmit(showDraft)
                    if !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button(action: showDraft) {
                            Label("Show", systemImage: "arrow.up.left.and.arrow.down.right")
                        }
                        .foregroundStyle(.tint)
                    }
                }

                Section("Quick") {
                    LazyVGrid(columns: emojiColumns, spacing: 4) {
                        ForEach(WatchStore.quickEmoji, id: \.self) { emoji in
                            Button { store.show(emoji) } label: {
                                Text(verbatim: emoji)
                                    .font(.title3)
                                    .frame(maxWidth: .infinity, minHeight: 36)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Show \(emoji)")
                        }
                    }
                    .listRowBackground(Color.clear)
                }

                Section {
                    Toggle("Moving Text", isOn: $store.look.moves)
                } footer: {
                    Text("Turn the Digital Crown to change the size, or the speed of moving text. Tap the text to go back.")
                }

                if !store.recents.isEmpty {
                    Section("Recent") {
                        ForEach(store.recents, id: \.self) { text in
                            Button { store.show(text) } label: {
                                Text(verbatim: text)
                                    .lineLimit(2)
                            }
                        }
                        .onDelete { store.removeRecents(at: $0) }
                    }
                }
            }
            .navigationTitle("TextFullScreen")
        }
    }

    private func showDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        store.show(text)
        draft = ""
    }
}

#Preview {
    WatchEditorView()
}
