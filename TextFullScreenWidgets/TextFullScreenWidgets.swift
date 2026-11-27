import AppIntents
import SwiftUI
import WidgetKit

/// Everything the extension offers: two controls for the Lock Screen, Control Center and the
/// Action button, and a widget for the Lock Screen and Home Screen.
@main
struct TextFullScreenWidgets: WidgetBundle {
    var body: some Widget {
        WriteTextControl()
        ShowTextControl()
        WriteWidget()
    }
}

// MARK: - Controls

/// A control that opens the app ready to type.
struct WriteTextControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "fatpiggy121.TextFullScreen.WriteTextControl") {
            ControlWidgetButton(action: WriteTextIntent()) {
                Label("Write Text", systemImage: "character.cursor.ibeam")
            }
        }
        .displayName("Write Text")
        .description("Opens TextFullScreen ready to type.")
    }
}

/// What a person sets when adding the Show Text control: the message it shows.
struct ShowTextControlConfiguration: ControlConfigurationIntent {
    static let title: LocalizedStringResource = "Show Text"

    @Parameter(title: "Message", default: "")
    var message: String
}

/// A control that opens the app showing a message chosen when the control was added.
/// Without a message it opens the app ready to type, like Write Text.
struct ShowTextControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(
            kind: "fatpiggy121.TextFullScreen.ShowTextControl",
            intent: ShowTextControlConfiguration.self
        ) { configuration in
            ControlWidgetButton(action: ShowTextIntent(text: configuration.message)) {
                Label(Self.title(for: configuration.message), systemImage: "text.bubble")
            }
        }
        .displayName("Show Text")
        .description("Opens TextFullScreen showing your message.")
        .promptsForUserConfiguration()
    }

    /// The control's label: the message itself, so people can tell several apart.
    private static func title(for message: String) -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? String(localized: "Show Text") : trimmed
    }
}

// MARK: - Widget

/// The widget never changes, so its timeline is one entry that lasts forever.
struct WriteWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> WriteWidgetEntry { WriteWidgetEntry(date: .now) }

    func getSnapshot(in context: Context, completion: @escaping (WriteWidgetEntry) -> Void) {
        completion(WriteWidgetEntry(date: .now))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WriteWidgetEntry>) -> Void) {
        completion(Timeline(entries: [WriteWidgetEntry(date: .now)], policy: .never))
    }
}

/// The widget's only entry. It carries no data; the date is just what WidgetKit asks for.
struct WriteWidgetEntry: TimelineEntry {
    let date: Date
}

/// A Lock Screen and Home Screen widget that opens the app ready to type.
struct WriteWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "fatpiggy121.TextFullScreen.WriteWidget", provider: WriteWidgetProvider()) { _ in
            WriteWidgetView()
                .widgetURL(URL(string: "textfullscreen://write"))
        }
        .configurationDisplayName("Write Text")
        .description("Opens TextFullScreen ready to type.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .systemSmall])
    }
}

/// How the widget looks in each size. Kept plain so the system can tint it on the Lock Screen
/// and in tinted Home Screen styles.
struct WriteWidgetView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        content
            .containerBackground(for: .widget) {
                if family == .systemSmall {
                    Color(.systemBackground)
                } else {
                    Color.clear
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                mark(size: 30)
            }
            .accessibilityLabel("Write Text")
        case .accessoryRectangular:
            HStack(spacing: 8) {
                mark(size: 34)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Write")
                        .font(.headline)
                        .widgetAccentable()
                    Text("TextFullScreen")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        case .accessoryInline:
            Label("Write Text", systemImage: "character.cursor.ibeam")
        default:
            VStack(spacing: 4) {
                mark(size: 72)
                    .foregroundStyle(.tint)
                Text("Write")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The app's mark: a bold T, like the app icon.
    private func mark(size: CGFloat) -> some View {
        Text("T")
            .font(.system(size: size, weight: .black, design: .rounded))
            .widgetAccentable()
            .accessibilityHidden(true)
    }
}

#Preview(as: .systemSmall) {
    WriteWidget()
} timeline: {
    WriteWidgetEntry(date: .now)
}
