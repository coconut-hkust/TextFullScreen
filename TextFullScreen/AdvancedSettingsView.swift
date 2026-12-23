import SwiftUI
import UniformTypeIdentifiers

/// The Advanced page of the settings: the wallpaper (photos, colors, gradients and the Mirror
/// camera), dropped text, text effects and animations, GIF export, shortcuts and joining devices.
/// A tab of the Settings window on the Mac and of the settings sheet on iPhone and iPad.
struct AdvancedSettingsView: View {
    private var settings = DisplaySettings()
    @State private var showsAllWallpapers = false
    @State private var isEffectPadShown = false
    /// Export: what was last picked for still and for moving text, and the file being made or saved.
    @AppStorage("exportFormat") private var stillFormat: StillImageFormat = .png
    @AppStorage("movingExportFormat") private var movingFormat: ExportFormat = .gif
    @AppStorage("gifSize") private var gifSize: GIFSize = .standard
    @AppStorage("gifFrameRate") private var gifFrameRate: ExportFrameRate = .gifStandard
    /// Nil until one is picked, for the fastest this device's screen can show.
    @AppStorage("videoFrameRate") private var videoFrameRate: ExportFrameRate?
    @AppStorage("videoCodec") private var videoCodec: VideoCodec = .standard
    @State private var exportProgress: Double?
    @State private var exportTask: Task<Void, Never>?
    @State private var exportResult: GIFMaker.Result?
    @State private var failedFormat: ExportFormat?
    /// Join Devices: the row being dragged, where the drag started, and each row's middle on screen.
    @State private var draggedDeviceID: BannerDevice.ID?
    @State private var dragStartMidY: CGFloat = 0
    @State private var deviceRowMidY: [BannerDevice.ID: CGFloat] = [:]
    private var banner = BannerSession.shared
    /// Join Devices: how devices get into a banner this device hosts, its name, and its password
    /// (kept in the Keychain).
    @AppStorage("bannerJoinMethod") private var joinMethod: BannerJoinMethod = .password
    @AppStorage("bannerName") private var bannerName = ""
    @AppStorage(BannerSession.customDeviceNameKey) private var customDeviceName = ""
    @State private var bannerPassword = ""
    @State private var didLoadPassword = false
    /// True only after the person actually edits the password field, so closing Settings after a
    /// denied/failed Keychain read never deletes the saved password.
    @State private var passwordDirty = false
    @State private var passwordStoreError: String?
    /// Shows the password as text, for checking what was typed. Hidden again each time
    /// Settings opens.
    @State private var showsPassword = false
    /// Which of the Device Name and Password fields is being typed in, so only the person's
    /// own edits clear an error, not the saved password filling the field in
    @FocusState private var editingAccount: AccountField?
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

            #if os(macOS)
            AgentSettingsSection()
            #endif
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

    /// The format picked: GIF or MP4 for text that moves or is animated, or else a still picture.
    private var exportFormat: ExportFormat {
        AppRouter.shared.currentScene?.isAnimated ?? settings.isAnimated ? movingFormat : ExportFormat(stillFormat)
    }

    private var exportSection: some View {
        Section {
            if exportFormat.still == nil {
                Picker("Format", selection: $movingFormat) {
                    ForEach(ExportFormat.moving) { format in
                        Text(format.displayName).tag(format)
                    }
                }
            } else {
                Picker("Format", selection: $stillFormat) {
                    ForEach(StillImageFormat.allCases) { format in
                        Text(format.displayName).tag(format)
                    }
                }
            }

            if exportFormat == .svg {
                // Shapes have no size in pixels
                LabeledContent("Size", value: "Any size")
            } else {
                Picker("Size", selection: $gifSize) {
                    ForEach(GIFSize.allCases) { size in
                        Text(size.displayName).tag(size)
                    }
                }
            }

            if exportFormat == .gif {
                frameRatePicker(ExportFrameRate.gifRates, selection: $gifFrameRate)
            } else if exportFormat == .mp4 {
                frameRatePicker(ExportFrameRate.videoRates,
                                selection: Binding { videoFrameRate ?? .videoStandard } set: { videoFrameRate = $0 })
                Picker("Codec", selection: $videoCodec) {
                    ForEach(VideoCodec.allCases) { codec in
                        Text(codec.displayName).tag(codec)
                    }
                }
            }

            if let exportProgress {
                HStack {
                    ProgressView(value: exportProgress)
                    Button("Cancel") { exportTask?.cancel() }
                }
            } else {
                Button {
                    export()
                } label: {
                    Label("Export as \(exportFormat.displayName)…", systemImage: "square.and.arrow.up")
                }
                .disabled(AppRouter.shared.currentScene == nil)
            }
        } header: {
            Text("Export")
        } footer: {
            descriptionText(exportDescription)
        }
        .alert(Text("The \(failedFormat?.displayName ?? "file") couldn't be made."),
               isPresented: Binding(get: { failedFormat != nil }, set: { if !$0 { failedFormat = nil } })) {
            Button("OK", role: .cancel) {}
        }
        #if os(macOS)
        .fileExporter(
            isPresented: Binding(get: { exportResult != nil }, set: { if !$0 { exportResult = nil } }),
            document: exportResult.map { ExportDocument(data: $0.data) },
            contentType: exportResult?.type ?? .gif,
            defaultFilename: exportResult?.name ?? "TextFullScreen"
        ) { _ in exportResult = nil }
        #endif
    }

    private func frameRatePicker(_ rates: [ExportFrameRate], selection: Binding<ExportFrameRate>) -> some View {
        Picker("Frame rate", selection: selection) {
            ForEach(rates) { rate in
                Text(rate.displayName).tag(rate)
            }
        }
    }

    private var exportDescription: String {
        guard AppRouter.shared.currentScene != nil else {
            return "Type something first. Export saves the text as a picture you can send or post."
        }
        switch exportFormat {
        case .gif:
            return "Saves the text as it shows now, with its background, effects and movement, as an animated GIF that loops. Moving text makes one full trip across. A higher frame rate looks smoother but makes a bigger file. MP4 can go above 50 fps.\(gifSize.isBig ? " At this size a GIF can be very big and take minutes." : "") Turn off moving, blinking and animations to save a still picture instead. A Mirror background is saved as a still picture."
        case .mp4:
            return "Saves the text as it shows now, with its background, effects and movement, as a video. Moving text makes one full trip across. A higher frame rate looks smoother on screens that can show it. H.265 makes smaller files, and H.264 plays on more devices. Turn off moving, blinking and animations to save a still picture instead. A Mirror background is saved as a still picture."
        case .png, .jpeg:
            return "Saves the text as it shows now, with its background and effects, as a still picture. \(exportFormat == .png ? "PNG keeps every detail sharp." : "JPEG makes a smaller file.")"
        case .svg:
            return "Saves the text as shapes that stay sharp at any size, for design apps and the web. Emoji and photos are kept as pictures inside it."
        }
    }

    private func export() {
        guard let scene = AppRouter.shared.currentScene else { return }
        let background = settings.activeBackground
        let pageColor: Color = scene.pageIsDark ? .black : .white
        var screen = AppRouter.shared.displaySize
        if screen.width < 1 || screen.height < 1 { screen = CGSize(width: 1280, height: 800) }
        let size = gifSize
        let format = exportFormat
        let frameRate = format == .mp4 ? videoFrameRate ?? .videoStandard : gifFrameRate
        let codec = videoCodec
        exportProgress = 0
        exportTask = Task {
            let result: GIFMaker.Result?
            if let still = format.still {
                result = await StillImageMaker.make(scene: scene, background: background, pageColor: pageColor,
                                                    screen: screen, size: size, format: still)
            } else if format == .mp4 {
                result = await VideoMaker.make(scene: scene, background: background, pageColor: pageColor, screen: screen,
                                               size: size, frameRate: frameRate, codec: codec) { exportProgress = $0 }
            } else {
                result = await GIFMaker.make(scene: scene, background: background, pageColor: pageColor,
                                             screen: screen, size: size, frameRate: frameRate) { exportProgress = $0 }
            }
            exportProgress = nil
            if Task.isCancelled { return }
            guard let result else { failedFormat = format; return }
            #if os(macOS)
            exportResult = result
            #elseif os(iOS)
            presentExportShareSheet(result) {}
            #endif
        }
    }

    // MARK: Join devices

    /// Host: moves the device at `index` one place up (-1) or down (+1) the list.
    private func moveDevice(at index: Int, by step: Int) {
        let target = index + step
        guard banner.devices.indices.contains(index), banner.devices.indices.contains(target) else { return }
        withAnimation(.snappy(duration: 0.2)) {
            // onMove's offset counts the row's own place, so one down is index + 2
            banner.moveDevice(fromOffsets: IndexSet(integer: index), toOffset: step > 0 ? index + 2 : target)
        }
    }

    /// Drag a row up or down by its handle: it swaps places as the pointer passes the middle
    /// of the row above or below, so the list is always in the order it will be dropped in.
    private func deviceDrag(_ device: BannerDevice) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                if draggedDeviceID != device.id {
                    draggedDeviceID = device.id
                    dragStartMidY = deviceRowMidY[device.id] ?? value.startLocation.y
                }
                guard let index = banner.devices.firstIndex(where: { $0.id == device.id }) else { return }
                let pointer = dragStartMidY + value.translation.height
                if index + 1 < banner.devices.count,
                   let below = deviceRowMidY[banner.devices[index + 1].id], pointer > below {
                    moveDevice(at: index, by: 1)
                } else if index > 0,
                          let above = deviceRowMidY[banner.devices[index - 1].id], pointer < above {
                    moveDevice(at: index, by: -1)
                }
            }
            .onEnded { _ in draggedDeviceID = nil }
    }

    /// The password, hidden or shown, with an eye button to switch between the two
    @ViewBuilder
    private var passwordField: some View {
        let field = Group {
            if showsPassword {
                TextField("Password", text: $bannerPassword, prompt: Text("Password"))
            } else {
                SecureField("Password", text: $bannerPassword, prompt: Text("Password"))
            }
        }
        .exactTextEntry()
        .focused($editingAccount, equals: .password)
        let toggle = Button {
            showsPassword.toggle()
        } label: {
            Image(systemName: showsPassword ? "eye.slash" : "eye")
                .foregroundStyle(.secondary)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(showsPassword ? "Hide Password" : "Show Password")
        .help(showsPassword ? "Hide Password" : "Show Password")
        #if os(macOS)
        LabeledContent("Password") {
            HStack(spacing: 6) {
                field.labelsHidden()
                toggle
            }
        }
        #else
        HStack {
            field
            toggle
        }
        #endif
    }

    private var joinDevicesSection: some View {
        Section {
            switch banner.role {
            case .idle:
                TextField("This Device", text: $customDeviceName, prompt: Text(DeviceScreen.deviceName))
                    .exactTextEntry()
                    .onChange(of: customDeviceName) {
                        if customDeviceName.count > BannerSession.maxBannerNameLength {
                            customDeviceName = String(customDeviceName.prefix(BannerSession.maxBannerNameLength))
                        }
                        banner.updateLocalDeviceName(customDeviceName)
                    }
                Picker("Connect With", selection: $joinMethod) {
                    Text("Password").tag(BannerJoinMethod.password)
                    Text("Join Code").tag(BannerJoinMethod.code)
                }
                if joinMethod == .password {
                    TextField("Banner Name", text: $bannerName, prompt: Text("Banner Name"))
                        .exactTextEntry()
                        .focused($editingAccount, equals: .name)
                        .onChange(of: bannerName) {
                            if editingAccount != nil { banner.clearError() }
                            if bannerName.count > BannerSession.maxBannerNameLength {
                                bannerName = String(bannerName.prefix(BannerSession.maxBannerNameLength))
                            }
                        }
                    passwordField
                        .onChange(of: bannerPassword) {
                            if editingAccount == .password {
                                banner.clearError()
                                passwordDirty = true
                                passwordStoreError = nil
                            }
                        }
                        .task(id: bannerPassword) {
                            // Only save what the person typed, not the saved password filling in
                            guard passwordDirty else { return }
                            try? await Task.sleep(for: .milliseconds(600))
                            guard !Task.isCancelled, passwordDirty else { return }
                            flushPasswordToKeychain()
                        }
                    if !bannerPassword.isEmpty && bannerPassword.count < BannerCrypto.minPasswordLength {
                        Text("Use at least \(BannerCrypto.minPasswordLength) characters.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let passwordStoreError {
                        Text(passwordStoreError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                Toggle("Pause New Devices", isOn: Binding(get: { banner.pausesNewDevices }, set: { banner.pausesNewDevices = $0 }))
                Button {
                    if joinMethod == .password {
                        if passwordDirty { flushPasswordToKeychain() }
                        banner.startHosting(name: bannerName, password: bannerPassword)
                    } else {
                        banner.startHosting()
                    }
                } label: {
                    Label("Start a Banner", systemImage: "rectangle.split.3x1")
                }
                .disabled(joinMethod == .password && !passwordCredentialsValid)
                Button {
                    if joinMethod == .password {
                        if passwordDirty { flushPasswordToKeychain() }
                        banner.startBrowsing(name: bannerName, password: bannerPassword)
                    } else {
                        banner.startBrowsing()
                    }
                } label: {
                    Label("Join a Banner…", systemImage: "rectangle.badge.plus")
                }
                .disabled(joinMethod == .password && !passwordCredentialsValid)
            case .browsing:
                switch banner.joinStatus {
                case .connecting(let hostName):
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Asking \(hostName)…").foregroundStyle(.secondary)
                    }
                    Button("Cancel", role: .cancel) { banner.cancelJoin() }
                case .waitingForApproval(let hostName, let code):
                    LabeledContent("Join Code") {
                        Text(code)
                            .font(.title2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                    }
                    Text("Check that \(hostName) shows the same code, then let this device in there.")
                        .foregroundStyle(.secondary)
                    Button("Cancel", role: .cancel) { banner.cancelJoin() }
                case .checkingPassword(let hostName):
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Checking the password with \(hostName)…").foregroundStyle(.secondary)
                    }
                    Button("Cancel", role: .cancel) { banner.cancelJoin() }
                case nil where banner.searchName != nil:
                    // Joining with a name and password: the banner with that name is joined by itself
                    if banner.lastError == nil {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("Looking for \(banner.searchName ?? "")…").foregroundStyle(.secondary)
                        }
                        LocalNetworkHint()
                    } else {
                        Button("Try Again") { banner.tryAgain(password: bannerPassword) }
                    }
                    Button("Stop Looking", role: .cancel) { banner.leave() }
                case nil:
                    if banner.nearbyHosts.filter({ !$0.needsPassword }).isEmpty {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("Looking for banners nearby…").foregroundStyle(.secondary)
                        }
                        LocalNetworkHint()
                    }
                    // Banners with a password are joined by name and password instead (see above)
                    ForEach(banner.nearbyHosts.filter { !$0.needsPassword }) { host in
                        Button { banner.join(host) } label: {
                            Label("Join \(host.name)", systemImage: "rectangle.badge.plus")
                        }
                    }
                    Button("Stop Looking", role: .cancel) { banner.leave() }
                }
            case .hosting:
                LabeledContent(banner.usesPassword ? "Banner Name" : "Seen Nearby As", value: banner.advertisedName)
                if banner.usesPassword {
                    Label("Devices that give the password join by themselves.", systemImage: "lock.fill")
                        .foregroundStyle(.secondary)
                }
                Toggle("Pause New Devices", isOn: Binding(get: { banner.pausesNewDevices }, set: { banner.pausesNewDevices = $0 }))
                if !banner.pausesNewDevices, let until = banner.declinesUntil, until > .now {
                    // After too many wrong passwords or repeated denials
                    LabeledContent("Declining New Devices") {
                        Text(timerInterval: Date.now...until, countsDown: true)
                            .monospacedDigit()
                    }
                    Button("Stop Declining") { banner.stopDeclining() }
                }
                ForEach(banner.joinRequests) { request in
                    JoinRequestRow(request: request)
                }
                ForEach(Array(banner.devices.enumerated()), id: \.element.id) { index, device in
                    let name = device.id == banner.localDevice.id ? "\(device.name) (this device)" : device.name
                    HStack {
                        Label {
                            Text(name)
                        } icon: {
                            Text("\(index + 1)").font(.headline.monospacedDigit())
                        }
                        Spacer()
                        // The list runs top (1, leftmost screen) to bottom: drag a row to reorder
                        if banner.devices.count > 1 {
                            Image(systemName: "line.3.horizontal")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(draggedDeviceID == device.id ? Color.accentColor : .secondary)
                                .frame(width: 44, height: 30)
                                .contentShape(.rect)
                                #if os(macOS)
                                .pointerStyle(draggedDeviceID == device.id ? .grabActive : .grabIdle)
                                #endif
                                .help("Drag to move \(device.name) up or down")
                                .gesture(deviceDrag(device))
                                .accessibilityHidden(true)
                        }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).midY } action: {
                        deviceRowMidY[device.id] = $0
                    }
                    .scaleEffect(draggedDeviceID == device.id ? 1.03 : 1)
                    .opacity(draggedDeviceID == nil || draggedDeviceID == device.id ? 1 : 0.6)
                    .animation(.snappy(duration: 0.2), value: draggedDeviceID)
                    .accessibilityElement(children: .combine)
                    .accessibilityAction(named: "Move Up") { moveDevice(at: index, by: -1) }
                    .accessibilityAction(named: "Move Down") { moveDevice(at: index, by: 1) }
                }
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
        // Load the saved password only when Password mode is selected, avoiding Keychain reads
        // (and macOS Keychain prompts) for people using Join Code. Save only when edited.
        .task(id: joinMethod) {
            guard joinMethod == .password else {
                bannerPassword = ""
                didLoadPassword = false
                passwordDirty = false
                passwordStoreError = nil
                return
            }
            guard !didLoadPassword else { return }
            switch BannerPasswordStore.load() {
            case .found(let saved):
                bannerPassword = saved
                didLoadPassword = true
                passwordStoreError = nil
            case .notFound:
                didLoadPassword = true
                passwordStoreError = nil
            case .failed:
                passwordStoreError = "Couldn't read the saved password from the Keychain."
            }
        }
        .onDisappear {
            if passwordDirty { flushPasswordToKeychain() }
        }
    }

    private var passwordCredentialsValid: Bool {
        !bannerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && bannerPassword.count >= BannerCrypto.minPasswordLength
    }

    private func flushPasswordToKeychain() {
        passwordDirty = false
        if BannerPasswordStore.save(bannerPassword) {
            passwordStoreError = nil
        } else {
            passwordStoreError = "Couldn't save the password to the Keychain."
        }
    }

    private var joinFooter: String {
        switch banner.role {
        case .hosting:
            let reorder = "Put the devices in the order they stand in, from left (top of the list) to right: drag a device up or down by its handle."
            let joining = banner.usesPassword
                ? "Devices that give the password join by themselves; after 5 wrong passwords in a row, new devices are declined for \(BannerSession.declineMinutes) minutes."
                : "Devices that ask to join wait until you let them in: allow one only if it shows the same code."
            return "\(joining) Decline for \(BannerSession.declineMinutes) Minutes turns a device away and ignores it for that long. Put the screens side by side in a row. \(reorder) Show Numbers puts each one's place on its screen. Your text, look and movement run across all of them, with letters the same real size on each. Add a gap to let letters pass behind the bezels."
        default:
            return "Line up several iPhones, iPads and Macs to show one long banner. This Device is the name shown to other devices (useful on iPhone and iPad, where apps can't read the device's name from Settings). With Join Code, let each device in on the host after checking its code. With Password, enter the same banner name and password (at least 6 characters) on every device: the host uses them, and the others match the banner privately and join by themselves. Turn on Pause New Devices to stop new devices from joining while keeping devices already in the banner."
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

/// Host: a device asking to join the banner, with its code and the buttons to let it in or not.
struct JoinRequestRow: View {
    let request: BannerSession.JoinRequest
    private var banner = BannerSession.shared

    init(request: BannerSession.JoinRequest) {
        self.request = request
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("\(request.name) wants to join", systemImage: "person.badge.clock")
                .font(.headline)
            HStack(alignment: .firstTextBaseline) {
                Text("Code")
                    .foregroundStyle(.secondary)
                Text(request.code)
                    .font(.title2.monospacedDigit().weight(.semibold))
            }
            Text("Allow it only if its screen shows the same code.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Button("Allow") { banner.allow(request) }
                    .buttonStyle(.borderedProminent)
                Button("Don't Allow", role: .destructive) { banner.deny(request) }
                    .buttonStyle(.bordered)
            }
            Button("Decline for \(BannerSession.declineMinutes) Minutes", role: .destructive) { banner.declineForMinutes(request) }
                .buttonStyle(.borderless)
                .font(.callout)
        }
        .padding(.vertical, 4)
    }
}

/// How devices get into a banner this device hosts.
enum BannerJoinMethod: String {
    /// Devices that give the banner's password join by themselves. The default.
    case password
    /// Each device shows a code; the host's owner checks it matches and lets the device in.
    case code
}

private extension View {
    /// Keeps what's typed exactly as typed: on iPhone and iPad the keyboard would otherwise
    /// capitalize the first letter, so the same password typed on a Mac wouldn't match.
    func exactTextEntry() -> some View {
        #if os(iOS)
        self.textInputAutocapitalization(.never).autocorrectionDisabled()
        #else
        self.autocorrectionDisabled()
        #endif
    }
}

private enum AccountField: Hashable {
    case name, password
}
