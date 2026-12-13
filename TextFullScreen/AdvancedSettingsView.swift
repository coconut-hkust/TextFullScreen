import SwiftUI
import UniformTypeIdentifiers

/// The Advanced page of the settings: the wallpaper (photos, colors, gradients and the Mirror
/// camera), dropped text, text effects and animations, GIF export, shortcuts and joining devices.
/// A tab of the Settings window on the Mac and of the settings sheet on iPhone and iPad.
struct AdvancedSettingsView: View {
    private var settings = DisplaySettings()
    @State private var showsAllWallpapers = false
    @State private var isEffectPadShown = false
    @AppStorage("gifSize") private var gifSize: GIFSize = .medium
    @State private var gifProgress: Double?
    @State private var gifTask: Task<Void, Never>?
    @State private var gifResult: GIFMaker.Result?
    @State private var isGIFFailed = false
    private var banner = BannerSession.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Form {
            effectsSection

            animationSection

            wallpaperSection

            droppedTextSection

            exportSection

            joinDevicesSection

            shortcutsSection
        }
        .formStyle(.grouped)
        .appAppearance(settings.appScheme)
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

                #if os(iOS) || os(macOS)
                if settings.wallpaperID == WallpaperBackground.cameraID {
                    mirrorControls
                }
                #endif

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

    #if os(iOS) || os(macOS)
    /// Which camera Mirror uses, and how far it's zoomed in.
    @ViewBuilder
    private var mirrorControls: some View {
        let camera = MirrorCamera.shared
        if camera.hasBackCamera {
            Picker("Camera", selection: Binding(get: { camera.position }, set: { camera.position = $0 })) {
                ForEach(MirrorCamera.Position.allCases) { position in
                    Text(position.displayName).tag(position)
                }
            }
            .pickerStyle(.segmented)
        }
        titled("Zoom") {
            Slider(value: Binding(get: { camera.zoom }, set: { camera.zoom = $0 }), in: 1...max(camera.maxZoom, 1.01)) {
                Text("Zoom")
            } minimumValueLabel: {
                Image(systemName: "minus.magnifyingglass")
            } maximumValueLabel: {
                Image(systemName: "plus.magnifyingglass")
            }
        }
    }
    #endif

    // MARK: Effects and animations

    private var effectsSection: some View {
        Section {
            Picker("Effect", selection: settings.$textLook) {
                ForEach(TextLook.allCases) { look in
                    Text(look.displayName).tag(look)
                }
            }

            titled("Blinking") {
                Picker("Blinking", selection: settings.$textBlink) {
                    ForEach(TextBlink.allCases) { blink in
                        Text(blink.displayName).tag(blink)
                    }
                }
                .pickerStyle(.segmented)
                #if !os(macOS)
                .labelsHidden()
                #endif
            }

            if settings.textLook != .none {
                titled("Strength") {
                    Slider(value: settings.$effectStrength, in: 0...1) {
                        Text("Strength")
                    } minimumValueLabel: {
                        Image(systemName: "circle.dotted")
                    } maximumValueLabel: {
                        Image(systemName: "sun.max.fill")
                    }
                }

                LabeledContent("Color") {
                    HStack(spacing: 10) {
                        Toggle("Automatic", isOn: Binding(
                            get: { settings.effectColor == nil },
                            set: { settings.effectColor = $0 ? nil : settings.textColor(in: colorScheme, onPlainBackground: true) }
                        ))
                        .fixedSize()
                        if let color = settings.effectColor {
                            Button { isEffectPadShown.toggle() } label: {
                                RoundedRectangle(cornerRadius: 5)
                                    .fill(color.color)
                                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.secondary.opacity(0.5)))
                                    .frame(width: 44, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Choose the glow or shadow color")
                            .accessibilityLabel("Effect color, \(color.hex)")
                            .popover(isPresented: $isEffectPadShown, arrowEdge: .trailing) {
                                ColorPadView(target: .effect)
                                    .fittedSheetOnPhone()
                            }
                        }
                    }
                }
            }
        } header: {
            Text("Text Effects")
        } footer: {
            descriptionText(effectsFooter)
        }
    }

    private var effectsFooter: String {
        let look: String = switch settings.textLook {
        case .none: "Glow, Neon, Shadow and Shadow Text change how the letters look. They work on emoji too."
        case .glow: "A soft halo around the letters, in their own colors unless you pick one."
        case .neon: "Letters lit from inside with a strong glow, like a neon sign. Looks best in Dark Mode or on a dark wallpaper."
        case .shadow: "A soft shadow below the letters."
        case .shadowText: "A solid stepped shadow, so the letters look cut from a thick block."
        }
        let blink: String = switch settings.textBlink {
        case .none: ""
        case .blink: " Blink switches the text off and on about once a second."
        case .flash: " Flash fills the screen with the text's color and cuts the letters out, twice a second at most three times, a safe rate for people sensitive to flashing light."
        }
        return look + blink
    }

    private var animationSection: some View {
        Section {
            Picker("Animation", selection: settings.$textAnimation) {
                ForEach(TextAnimation.allCases) { animation in
                    Text(animation.displayName).tag(animation)
                }
            }

            if settings.textAnimation != .none || settings.textBlink != .none {
                titled("Speed") {
                    Slider(value: Binding(get: { log2(settings.effectSpeed) }, set: { settings.effectSpeed = pow(2, $0) }),
                           in: log2(TextEffects.speedRange.lowerBound)...log2(TextEffects.speedRange.upperBound)) {
                        Text("Speed")
                    } minimumValueLabel: {
                        Image(systemName: "tortoise")
                    } maximumValueLabel: {
                        Image(systemName: "hare")
                    }
                }
            }
        } header: {
            Text("Animations")
        } footer: {
            descriptionText(animationFooter)
        }
    }

    private var animationFooter: String {
        switch settings.textAnimation {
        case .none: "Pulse, Wave, Bounce, Shake, Reflection and Rainbow Trail. They work with still and moving text, and with the effects above."
        case .pulse: "The text gently grows and shrinks, like a heartbeat."
        case .wave: "The letters rise and fall one after another."
        case .bounce: "The letters hop one after another."
        case .shake: "The text trembles."
        case .reflection: "A mirror image below the text ripples like water. The text gets smaller to make room for it."
        case .rainbowTrail: "Each word gets its own color (the gradient's, if one is on) and a trail of copies that shades into the next word's color. Moving text trails behind; still text trails down to the right."
        }
    }

    // MARK: Export

    private var exportSection: some View {
        Section {
            Picker("Size", selection: $gifSize) {
                ForEach(GIFSize.allCases) { size in
                    Text("\(size.displayName) (\(Int(size.pixels)) px)").tag(size)
                }
            }

            if let gifProgress {
                HStack {
                    ProgressView(value: gifProgress)
                    Button("Cancel") { gifTask?.cancel() }
                }
            } else {
                Button {
                    exportGIF()
                } label: {
                    Label("Export as GIF…", systemImage: "square.and.arrow.up")
                }
                .disabled(AppRouter.shared.currentScene == nil)
            }
        } header: {
            Text("Export")
        } footer: {
            descriptionText(AppRouter.shared.currentScene == nil
                ? "Type something first. Export as GIF saves the text as an animated picture you can send or post."
                : "Saves the text as it shows now, with its background, effects and movement, as an animated GIF that loops. Moving text makes one full trip across. A Mirror background is saved as a still picture.")
        }
        .alert("The GIF couldn't be made.", isPresented: $isGIFFailed) {
            Button("OK", role: .cancel) {}
        }
        #if os(macOS)
        .fileExporter(
            isPresented: Binding(get: { gifResult != nil }, set: { if !$0 { gifResult = nil } }),
            document: gifResult.map { GIFDocument(data: $0.data) },
            contentType: .gif,
            defaultFilename: gifResult?.name ?? "TextFullScreen"
        ) { _ in gifResult = nil }
        #endif
    }

    private func exportGIF() {
        guard let scene = AppRouter.shared.currentScene else { return }
        let background = settings.activeBackground
        let pageColor: Color = scene.pageIsDark ? .black : .white
        var screen = AppRouter.shared.displaySize
        if screen.width < 1 || screen.height < 1 { screen = CGSize(width: 1280, height: 800) }
        let size = gifSize
        gifProgress = 0
        gifTask = Task {
            let result = await GIFMaker.make(scene: scene, background: background, pageColor: pageColor,
                                             screen: screen, size: size) { gifProgress = $0 }
            gifProgress = nil
            if Task.isCancelled { return }
            guard let result else { isGIFFailed = true; return }
            #if os(macOS)
            gifResult = result
            #elseif os(iOS)
            presentGIFShareSheet(result) {}
            #endif
        }
    }

    // MARK: Join devices

    /// Host: moves the device at `index` one place left (-1) or right (+1) along the banner.
    private func moveDevice(at index: Int, by step: Int) {
        let target = index + step
        guard banner.devices.indices.contains(index), banner.devices.indices.contains(target) else { return }
        withAnimation {
            // onMove's offset counts the row's own place, so one to the right is index + 2
            banner.moveDevice(fromOffsets: IndexSet(integer: index), toOffset: step > 0 ? index + 2 : target)
        }
    }

    private var joinDevicesSection: some View {
        Section {
            switch banner.role {
            case .idle:
                Button { banner.startHosting() } label: {
                    Label("Start a Banner", systemImage: "rectangle.split.3x1")
                }
                Button { banner.startBrowsing() } label: {
                    Label("Join a Banner…", systemImage: "rectangle.badge.plus")
                }
            case .browsing:
                if banner.nearbyHosts.isEmpty {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Looking for banners nearby…").foregroundStyle(.secondary)
                    }
                    LocalNetworkHint()
                }
                ForEach(banner.nearbyHosts) { host in
                    Button { banner.join(host) } label: {
                        Label("Join \(host.name)", systemImage: "rectangle.badge.plus")
                    }
                }
                Button("Stop Looking", role: .cancel) { banner.leave() }
            case .hosting:
                ForEach(Array(banner.devices.enumerated()), id: \.element.id) { index, device in
                    let name = device.id == banner.localDevice.id ? "\(device.name) (this device)" : device.name
                    HStack {
                        Label {
                            Text(name)
                        } icon: {
                            Text("\(index + 1)").font(.headline.monospacedDigit())
                        }
                        Spacer()
                        // The row runs from left (1) to right: move a device one screen along
                        if banner.devices.count > 1 {
                            Button { moveDevice(at: index, by: -1) } label: {
                                Image(systemName: "arrow.left.circle.fill").font(.title3)
                            }
                            .disabled(index == 0)
                            .help("Move \(device.name) one place to the left")
                            .accessibilityLabel("Move \(device.name) Left")
                            Button { moveDevice(at: index, by: 1) } label: {
                                Image(systemName: "arrow.right.circle.fill").font(.title3)
                            }
                            .disabled(index == banner.devices.count - 1)
                            .help("Move \(device.name) one place to the right")
                            .accessibilityLabel("Move \(device.name) Right")
                        }
                    }
                    .buttonStyle(.borderless)
                }
                .onMove { banner.moveDevice(fromOffsets: $0, toOffset: $1) }
                if banner.devices.count < 2 {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Waiting for other devices to join…").foregroundStyle(.secondary)
                    }
                    LocalNetworkHint()
                }
                Toggle("Show Numbers on Screens", isOn: Binding(get: { banner.showsNumbers }, set: { banner.showsNumbers = $0 }))
                titled("Gap Between Screens") {
                    Slider(value: Binding(get: { banner.gapMillimetres }, set: { banner.gapMillimetres = $0 }), in: 0...30) {
                        Text("Gap Between Screens")
                    } minimumValueLabel: {
                        Text("0")
                    } maximumValueLabel: {
                        Text("3 cm")
                    }
                }
                Button("End Banner", role: .destructive) { banner.leave() }
            case .joined(let hostName):
                if let slice = banner.localSlice {
                    LabeledContent("Showing", value: "\(hostName)'s banner")
                    LabeledContent("Position", value: "\(slice.index + 1) of \(slice.count)")
                }
                Button("Leave Banner", role: .destructive) { banner.leave() }
            }
            if let error = banner.lastError {
                Text(error).foregroundStyle(.red)
            }
        } header: {
            Text("Join Devices")
        } footer: {
            descriptionText(joinFooter)
        }
    }

    private var joinFooter: String {
        switch banner.role {
        case .hosting:
            #if os(macOS)
            let reorder = "Put the devices in the order they stand in, left to right, with the arrows or by dragging them."
            #else
            let reorder = "Put the devices in the order they stand in, left to right, with the arrows, or touch and hold one and drag it."
            #endif
            return "Put the screens side by side in a row. \(reorder) Show Numbers puts each one's place on its screen. Your text, look and movement run across all of them, with letters the same real size on each. Add a gap to let letters pass behind the bezels."
        default:
            return "Line up several iPhones, iPads and Macs to show one long banner. Start a banner on one, then choose Join a Banner on the others. They find each other nearby, without the internet."
        }
    }

    // MARK: Shortcuts

    private var shortcutsSection: some View {
        Section {
            #if os(iOS)
            shortcutRow("Lock Screen and Control Center", systemImage: "lock.iphone",
                        "Customize the Lock Screen or Control Center, tap Add a Control, then choose Write Text, or Show Text with your message.")
            shortcutRow("Home Screen", systemImage: "apps.iphone",
                        "Touch and hold the app icon for Write Text and Show Last Text, or add the TextFullScreen widget.")
            shortcutRow("Action Button", systemImage: "button.horizontal.top.press",
                        "In Settings, choose Action Button, then Shortcut, and pick a TextFullScreen action.")
            #endif
            shortcutRow("Siri, Spotlight and Shortcuts", systemImage: "magnifyingglass",
                        "Say \"Write in TextFullScreen\", or search for Write Text, Show Text or Show Last Text. In the Shortcuts app you can add them to the Home Screen.")
        } header: {
            Text("Shortcuts")
        } footer: {
            descriptionText("Open the app straight from outside: ready to type, or showing a message full screen.")
        }
    }

    private func shortcutRow(_ title: String, systemImage: String, _ detail: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: systemImage)
        }
    }

    /// A slider row with its name showing: beside it on the Mac, above it on iPhone and iPad.
    @ViewBuilder
    private func titled<Content: View>(_ title: LocalizedStringKey, @ViewBuilder slider: () -> Content) -> some View {
        #if os(macOS)
        slider()
        #else
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
            slider()
        }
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

/// Shown when nothing has turned up after a few seconds: the usual reason is that Local Network
/// access is off for the app on one of the devices, which blocks finding and being found.
private struct LocalNetworkHint: View {
    @State private var isShown = false

    var body: some View {
        Group {
            if isShown {
                Text(Self.message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .task {
            try? await Task.sleep(for: .seconds(6))
            withAnimation { isShown = true }
        }
    }

    private static var message: String {
        #if os(macOS)
        "Nothing yet? Every device needs Local Network access for TextFullScreen. On a Mac, turn it on in System Settings › Privacy & Security › Local Network; on iPhone and iPad, in Settings › Privacy & Security › Local Network. All devices also need this same version of the app."
        #else
        "Nothing yet? Every device needs Local Network access for TextFullScreen. On iPhone and iPad, turn it on in Settings › Privacy & Security › Local Network; on a Mac, in System Settings › Privacy & Security › Local Network. All devices also need this same version of the app."
        #endif
    }
}
