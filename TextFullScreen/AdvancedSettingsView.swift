import SwiftUI

/// The Advanced page of the settings: the wallpaper (photos, colors, gradients and the Mirror
/// camera), dropped text, text effects and animations, GIF export, shortcuts and joining devices.
/// A tab of the Settings window on the Mac; a page opened from the Advanced row on iPhone and iPad.
struct AdvancedSettingsView: View {
    private var settings = DisplaySettings()
    @State private var showsAllWallpapers = false
    @Environment(\.closeSettings) private var closeSettings

    var body: some View {
        Form {
            wallpaperSection

            droppedTextSection
        }
        .formStyle(.grouped)
        .appAppearance(settings.appScheme)
        #if !os(macOS)
        .toolbar {
            if let closeSettings {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: closeSettings)
                }
            }
        }
        #endif
    }

    /// A section's explanation, shown only while Show descriptions is on.
    @ViewBuilder
    private func descriptionText(_ text: String) -> some View {
        if settings.showsDescriptions {
            Text(text)
        }
    }

    // MARK: Wallpaper

    /// The Wallpaper switch, and below it while it's on: Add Photo… and the photos added so far.
    private var wallpaperSection: some View {
        Section {
            Toggle("Wallpaper", isOn: settings.$wallpaperEnabled)

            if settings.wallpaperEnabled {
                WallpaperPicker(showsAll: $showsAllWallpapers)

                if settings.wallpaperID == WallpaperBackground.gradientID {
                    Picker("Direction", selection: settings.$wallpaperGradientDirection) {
                        ForEach(GradientDirection.allCases) { direction in
                            Text(direction.displayName)
                                .accessibilityLabel(direction.accessibilityName)
                                .tag(direction)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }
        } header: {
            HStack {
                Text("Wallpaper")
                Spacer()
                let count = settings.wallpapers.count + settings.wallpaperFills.count
                if settings.wallpaperEnabled && count > 3 {
                    Button(showsAllWallpapers ? "Show Less" : "Show All (\(count))") {
                        withAnimation(.easeInOut(duration: 0.2)) { showsAllWallpapers.toggle() }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .textCase(nil)
                }
            }
        } footer: {
            descriptionText(wallpaperFooter)
        }
    }

    private var wallpaperFooter: String {
        guard settings.wallpaperEnabled else { return "Shows a photo, a color or a gradient behind the text, in place of the plain background." }
        #if os(macOS)
        return "Click a tile to use it; Color and Gradient open their pads, and right-clicking either one saves it as a tile of its own or downloads it as a picture the size of your screen. Right-click a photo to crop and zoom it again, or any saved tile to remove it. To add a photo, click Add Photo… or drop a picture on it."
        #else
        return "Tap a tile to use it; Color and Gradient open their pads, and touching and holding either one saves it as a tile of its own or downloads it as a picture the size of your screen. Touch and hold a photo to crop and zoom it again, or any saved tile to remove it."
        #endif
    }

    // MARK: Dropped text

    /// What happens to text dragged onto the main window from another app.
    private var droppedTextSection: some View {
        Section {
            Toggle("Convert Markdown to plain text", isOn: settings.$dropConvertsMarkdown)
        } header: {
            Text("Dropped Text")
        } footer: {
            descriptionText(settings.dropConvertsMarkdown
                 ? "Drag selected text or a text file from another app onto the big text to show it. Markdown that's dropped or pasted (a .md file, or text with # headings, **bold**, [links] and the like) loses its formatting symbols and shows as plain words. Code and escaped symbols are kept."
                 : "Drag selected text or a text file from another app onto the big text to show it. Dropped or pasted Markdown is shown exactly as written, symbols and all.")
        }
    }
}

#Preview {
    AdvancedSettingsView()
}
