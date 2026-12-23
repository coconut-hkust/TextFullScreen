import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct ContentView: View {
    @State private var text: String = ""
    @State private var isInputVisible: Bool = true
    /// Where the top of the input panel is on screen (in the window's coordinates), once laid out
    @State private var inputPanelTop: CGFloat?
    @FocusState private var isFocused: Bool
    /// True while text from another app is dragged over the window.
    @State private var isDropTargeted = false
    /// Text from a textfullscreen://show link, waiting for the person to say it may be shown.
    @State private var linkText: String?
    /// Set by Write Text, which empties the text box to start something new: that keeps the last
    /// text for Show Last Text, where clearing the box by hand forgets it.
    @State private var isStartingNewText = false
    /// Host: the request to join shown in the alert, if any.
    @State private var promptedJoinRequest: BannerSession.JoinRequest?
    #if os(macOS)
    @State private var isFullScreen: Bool = false
    /// The settings shown inside this window, as they are while it's full screen.
    @State private var isSettingsSheetShown = false
    @State private var hostWindow: NSWindow?
    @State private var windowHeight: CGFloat = 600
    #else
    @State private var isFullScreen: Bool = true // iPhone and iPad apps always fill the screen, so they get the full-screen look
    #endif
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.fontResolutionContext) private var fontContext
    #if !os(macOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif
    @State private var zoomAtPinchStart: Double?
    /// The Saved Settings sidebar on the right, opened by dragging or swiping to the left.
    @State private var isSavedSidebarShown = false
    /// How far a drag or trackpad swipe has moved the sidebar (negative to the left), while
    /// one is under way. The sidebar follows it, then settles open or shut when it's let go.
    @State private var sidebarDrag: CGFloat?
    /// For a touch or mouse drag: true once it's known to be sideways, false for up and down.
    @State private var isSidebarDragSideways: Bool?
    /// True while the sidebar springs open or shut after a drag or a button.
    @State private var isSidebarSettling = false
    #if os(macOS)
    @State private var swipeWatcher = TrackpadSwipeWatcher()
    #endif
    private var banner = BannerSession.shared
    /// Font and scrolling preferences, shared with the Settings window.
    private var settings = DisplaySettings()

    var body: some View {
        ZStack {
            // 1. Background Handling
            Group {
                if banner.isActive {
                    // Every screen of a banner shows the host's plain page, not its own wallpaper
                    (bannerScene?.pageIsDark ?? isDark) ? Color.black : Color.white
                } else if let background = settings.activeBackground {
                    // The chosen photo, color or gradient, in full screen and in a window alike
                    WallpaperBackgroundView(background: background) { plainBackground }
                } else {
                    plainBackground
                }
            }
            .edgesIgnoringSafeArea(.all)
            
            // 2. Main Content (The Large Text)
            GeometryReader { geometry in
                // On iPhone Duo half open like a laptop, the text keeps above the fold
                let textHeight = geometry.heightAboveFold
                ZStack {
                    if text.isEmpty && !banner.isActive {
                        // The placeholder, centered by its drawn letters (from the top of "T" to the
                        // bottom of "g"), so there's as much space above it as below. Centering a
                        // Text by its line boxes left it low, as they hold room above capitals and
                        // below the last baseline. It breaks onto two rows on a narrow screen.
                        FillingTextView(
                            text: geometry.size.width < textHeight ? "type\nsomething..." : "type something...",
                            font: .standard, // Always SF Pro, whatever typeface is chosen for the text
                            weight: .bold,
                            fill: 0.9,
                            color: placeholderColor,
                            maxFontSize: 80
                        )
                        .offset(y: textHeight < geometry.size.height ? 0 : -placeholderLift(in: geometry.frame(in: .global)))
                        .frame(width: geometry.size.width, height: textHeight)
                        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
                        #if !os(macOS)
                        // With nothing typed yet, a tap only puts the keyboard away
                        .contentShape(Rectangle())
                        .onTapGesture { isFocused = false }
                        #endif
                    } else if banner.isActive, let slice = banner.localSlice {
                        bannerSlice(slice)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .contentShape(Rectangle())
                            .onTapGesture(perform: toggleInputPanel)
                    } else if let scene = currentScene {
                        // The text, fitted or moving, with its effects and animations
                        SceneView(scene: scene)
                            .id(settings.scrollEnabled ? settings.scrollDirection : nil) // Start again from the edge when the direction changes
                            .frame(width: geometry.size.width, height: textHeight)
                            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
                            .contentShape(Rectangle())
                            .onTapGesture(perform: toggleInputPanel)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .contentShape(Rectangle())
                // Drag to the left to pull out Saved Settings, to the right to push them away
                .simultaneousGesture(sidebarDragGesture)
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                AppRouter.shared.displaySize = size
                banner.updateLocalScreen(points: size)
            }
            #if !os(macOS)
            // Measure from the very top of the screen (above the camera) to the very bottom (below
            // the home indicator), in either orientation, so the text fills the whole screen and the
            // placeholder sits in its true middle. The keyboard is still kept clear of.
            .ignoresSafeArea(.container)
            #endif
            // Light or Dark, as chosen in Settings (Automatic follows the system)
            .environment(\.colorScheme, textColorScheme)

            // 3. The Floating Glass Input Panel
            if isInputVisible, case .joined(let hostName) = banner.role {
                // A device showing someone else's banner has no text of its own to type
                VStack {
                    Spacer()
                    HStack(spacing: 12) {
                        Label("Showing \(hostName)'s banner", systemImage: "rectangle.split.3x1")
                            .lineLimit(1)
                        Button("Leave") { banner.leave() }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 40)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(2)
            } else if isInputVisible {
                VStack {
                    Spacer() // Push to bottom
                    
                    HStack(alignment: .center, spacing: 0) {
                        // Input Area
                        ZStack(alignment: .topLeading) {
                            if text.isEmpty && !isFocused {
                                Text("Write something...")
                                    .font(.system(size: 18, weight: .medium, design: .default))
                                    .foregroundColor(.secondary)
                                    .padding(.leading, 5)
                                    .padding(.top, textEditorInset)
                                    .offset(x: 0, y: 0)
                            }
                            
                            TextEditor(text: $text)
                                .focused($isFocused)
                                // Pasted Markdown becomes plain text, like dropped Markdown
                                .onChange(of: text) { oldText, newText in
                                    convertPastedMarkdown(from: oldText, to: newText)
                                }
                                .font(.system(size: 18, weight: .medium, design: .default))
                                .foregroundColor(.primary)
                                .scrollContentBackground(.hidden)
                                .frame(height: inputFrameHeight)
                        }
                        .padding(15)
                        .frame(maxWidth: .infinity, alignment: .leading) // Take the free width, keeping the buttons at the right edge

                        // Clear Button
                        if !text.isEmpty {
                            Button(action: {
                                withAnimation {
                                    text = ""
                                }
                            }) {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 20))
                                    .foregroundColor(.secondary)
                                    .padding(.vertical, 15)
                                    .padding(.trailing, 12)
                            }
                            .buttonStyle(PlainButtonStyle())
                        }

                        // Saved Settings sidebar
                        Button { sidebarSwipe(isSavedSidebarShown ? .trailing : .leading) } label: {
                            Image(systemName: "sidebar.right")
                                .font(.system(size: 19))
                                .foregroundColor(.secondary)
                                .padding(.vertical, 15)
                                .padding(.trailing, 12)
                        }
                        .buttonStyle(PlainButtonStyle())
                        .keyboardShortcut("s", modifiers: [.control, .command])
                        .help("Saved Settings (swipe or drag to the left)")
                        .accessibilityLabel("Saved Settings")

                        // Settings Button (font, scrolling)
                        SettingsButton(openInWindow: settingsInWindowAction) {
                            Image(systemName: "gearshape.fill")
                                .font(.system(size: 20))
                                .foregroundColor(.secondary)
                                .padding([.vertical, .trailing], 15)
                        }
                        .buttonStyle(PlainButtonStyle())
                        .help("Settings")
                    }
                    .background(
                        ZStack {
                            VisualEffectBlur(material: .popover, blendingMode: .withinWindow)
                            (isDark ? Color.black : Color.white).opacity(0.2)
                        }
                    )
                    .cornerRadius(20)
                    .overlay(
                        RoundedRectangle(cornerRadius: 20)
                            .stroke(Color.white.opacity(isDark ? 0.12 : 0.3), lineWidth: 1)
                    )
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { inputPanelTop = $0 }
                    .shadow(color: Color.black.opacity(0.15), radius: 15, x: 0, y: 10)
                    .padding(.bottom, 50)
                    .padding(.horizontal, 40)
                    .frame(maxWidth: 700)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(2)
            }

            // A short notice at the top, e.g. that a loaded slot's wallpaper had been removed
            if let notice = AppRouter.shared.notice {
                VStack {
                    Label(notice, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.regularMaterial, in: Capsule())
                        .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
                        .padding(.top, 24)
                        .onTapGesture { withAnimation { AppRouter.shared.notice = nil } }
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(4)
                .task(id: notice) {
                    try? await Task.sleep(for: .seconds(5))
                    withAnimation { AppRouter.shared.notice = nil }
                }
            }

            // While Saved Settings is open, a click or tap anywhere else only closes it: the text,
            // the text box and its buttons underneath don't get it. Dragging here still moves it.
            if isSavedSidebarShown && !isBannerMember {
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .onTapGesture { sidebarSwipe(.trailing) }
                    .simultaneousGesture(sidebarDragGesture)
                    .accessibilityLabel("Close Saved Settings")
                    .accessibilityAddTraits(.isButton)
                    .zIndex(2.5)
            }

            // 4. Saved Settings, down the right side with a gap above and below
            if (isSavedSidebarShown || sidebarDrag != nil) && !isBannerMember {
                HStack {
                    Spacer(minLength: 0)
                    SavedSettingsSidebar(text: text, screenSize: AppRouter.shared.displaySize,
                                         isMoving: sidebarDrag != nil || isSidebarSettling) {
                        sidebarSwipe(.trailing)
                    }
                    .simultaneousGesture(sidebarDragGesture)
                    // Follows the finger or the trackpad while it's being pulled out or pushed away
                    .offset(x: sidebarOffset)
                }
                .padding(sidebarInsets)
                #if os(macOS)
                // Measured from the window's edges, not from below the title bar, so the gap is
                // the same above as below and to the right. (iPhone and iPad keep clear of the
                // camera and the rounded corners.)
                .ignoresSafeArea(.container, edges: [.top, .bottom, .trailing])
                #endif
                .transition(.move(edge: .trailing).combined(with: .opacity))
                .zIndex(3)
            }
        }
        // Text (or a text file) dragged in from another app becomes the big text
        .dropDestination(for: DroppedText.self) { items, _ in
            receiveDrop(items)
        } isTargeted: { targeted in
            withAnimation(.easeOut(duration: 0.15)) { isDropTargeted = targeted }
        }
        .overlay {
            if isDropTargeted { dropHighlight }
        }
        // Joining someone's banner: the code to check against the host's screen, front and centre
        .overlay {
            if let status = banner.joinStatus {
                JoinCodeCard(status: status) { banner.cancelJoin() }
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: banner.joinStatus)
        .appAppearance(settings.appScheme)
        // Pinch to zoom the Mirror camera
        .simultaneousGesture(MagnifyGesture()
            .onChanged { value in
                #if os(iOS) || os(macOS)
                guard settings.activeBackground?.isCamera == true else { return }
                let camera = MirrorCamera.shared
                if zoomAtPinchStart == nil { zoomAtPinchStart = camera.zoom }
                camera.zoom = min(max((zoomAtPinchStart ?? 1) * value.magnification, 1), camera.maxZoom)
                #endif
            }
            .onEnded { _ in zoomAtPinchStart = nil })
        // Settings' Export as GIF draws what's shown here; joined devices are sent it too
        .onChange(of: currentScene, initial: true) { _, scene in
            AppRouter.shared.currentScene = scene
            // No scene (the text was cleared) goes out too, so the joined screens go blank
            if banner.role == .hosting {
                banner.publish(scene: scene.flatMap(bannerData))
            }
        }
        .onChange(of: banner.devices) {
            // Someone joined: send them the scene
            if banner.role == .hosting {
                banner.publish(scene: currentScene.flatMap(bannerData))
            }
        }
        // Shortcuts, controls, widgets and textfullscreen:// links
        .onChange(of: AppRouter.shared.pending, initial: true) { _, action in perform(action) }
        // Putting the text box away shows the text: kept for Spotlight and Siri to offer again
        .onChange(of: isInputVisible) { _, isVisible in if !isVisible { RecentTexts.record(text) } }
        .onChange(of: isInputVisible, initial: true) { _, shown in AppRouter.shared.isTextBoxShown = shown }
        // Kept for Show Last Text
        .onChange(of: text) { _, newText in
            if !newText.isEmpty {
                UserDefaults.standard.set(newText, forKey: AppRouter.lastTextKey)
                isStartingNewText = false
            } else if isStartingNewText {
                isStartingNewText = false
            } else {
                AppRouter.forgetLastText()
            }
            AppRouter.shared.currentText = newText
        }
        // Host: a device asking to join the banner, wherever the host is in the app. One at a
        // time; when the shown one is answered (here or in Settings) or gives up, the next follows.
        .onChange(of: banner.joinRequests, initial: true) { _, requests in
            if let shown = promptedJoinRequest, !requests.contains(shown) {
                promptedJoinRequest = nil
            }
            guard promptedJoinRequest == nil, let next = requests.first else { return }
            Task {
                // Give the alert just closed time to go before the next one comes
                try? await Task.sleep(for: .milliseconds(400))
                if promptedJoinRequest == nil, banner.joinRequests.contains(next) {
                    promptedJoinRequest = next
                }
            }
        }
        .alert(joinRequestTitle, isPresented: Binding(
            get: { promptedJoinRequest != nil },
            set: { if !$0 { promptedJoinRequest = nil } }
        ), presenting: promptedJoinRequest) { request in
            Button("Allow") { banner.allow(request) }
            Button("Decline for \(BannerSession.declineMinutes) Minutes", role: .destructive) { banner.declineForMinutes(request) }
            Button("Don't Allow", role: .cancel) { banner.deny(request) }
        } message: { request in
            Text("Allow it only if its screen shows the code \(request.code).")
        }
        .alert("Show text from a link?", isPresented: Binding(
            get: { linkText != nil },
            set: { if !$0 { linkText = nil } }
        ), presenting: linkText) { shown in
            Button("Show") { perform(.show(shown)) }
            Button("Cancel", role: .cancel) {}
        } message: { shown in
            let preview = shown.count > 200 ? String(shown.prefix(200)) + "…" : shown
            if banner.role == .hosting {
                Text("“\(preview)”\n\nIt will also be shown on every device joined to your banner.")
            } else {
                Text("“\(preview)”")
            }
        }
        // Joining someone else's banner puts the sidebar away (the host keeps it)
        .onChange(of: isBannerMember) { _, isMember in
            if isMember {
                isSavedSidebarShown = false
                sidebarDrag = nil
            }
        }
        #if os(macOS)
        .frame(minWidth: 800, minHeight: 600)
        // Style this view's own window. (NSApp.windows.first could be the Settings window.)
        .background(HostingWindowReader { window in
            window.isOpaque = false
            window.backgroundColor = .clear
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            DispatchQueue.main.async { hostWindow = window }

            // Initial check. A window brought back in full screen when the app reopens only becomes
            // full screen a moment later, and gets no "did enter" notice, so look again shortly after.
            for delay in [0.0, 0.5, 1.5] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak window] in
                    guard let window else { return }
                    let fullScreen = window.styleMask.contains(.fullScreen)
                    if fullScreen != isFullScreen { isFullScreen = fullScreen }
                }
            }
        })
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in
            withAnimation { isFullScreen = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in
            withAnimation { isFullScreen = false }
        }
        // A window the system brings back in full screen (when the app reopens) gets no "did enter"
        // notice, so check again whenever this window changes size or comes to the front.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResizeNotification)) { note in
            recheckFullScreen(note)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            recheckFullScreen(note)
        }
        // ⌘, while this window is full screen
        .onReceive(NotificationCenter.default.publisher(for: .showSettingsInWindow)) { note in
            if let window = note.object as? NSWindow, window === hostWindow {
                isSettingsSheetShown = true
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { windowHeight = $0 }
        // A two-finger swipe to the left on the trackpad shows Saved Settings; to the right hides them
        .onAppear {
            swipeWatcher.start(window: { hostWindow }) { travel in
                followSidebar(travel)
            } onEnd: { travel, predicted in
                settleSidebar(travel: travel, predicted: predicted)
            }
        }
        .onDisappear { swipeWatcher.stop() }
        .sheet(isPresented: $isSettingsSheetShown) {
            SettingsSheet(windowHeight: windowHeight)
        }
        #else
        #if os(iOS)
        // Popovers in the settings show as sheets only on a phone-sized window (see FittedSheet)
        .environment(\.popoversShowAsSheets, isCompactScreen)
        #endif
        // Use the whole screen: no status bar, and the home indicator fades when not in use
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        #endif
    }
    
    /// The text and every setting that decides how it's drawn.
    private var currentScene: TextScene? {
        guard !text.isEmpty else { return nil }
        let mode: SceneMode
        if settings.gradientMoves {
            mode = .flowing(direction: settings.scrollDirection, speed: settings.scrollSpeed, fill: settings.scrollSizeInUse)
        } else if settings.scrollEnabled {
            mode = .moving(direction: settings.scrollDirection, speed: settings.scrollSpeed,
                           sizeScale: settings.scrollSizeInUse, keepsRows: settings.panKeepsRows)
        } else {
            mode = .fitted(fill: Double(settings.fillPercent) / 100)
        }
        return TextScene(
            text: text, font: settings.font, weight: settings.weight,
            // A banner shows on the plain page on every screen, whatever this device's wallpaper is
            color: settings.textColor(in: textColorScheme, onPlainBackground: settings.activeBackground == nil || banner.isActive),
            gradient: settings.gradient, sharpEmoji: settings.sharpEmoji, mode: mode,
            effects: settings.effects, pageIsDark: isDark
        )
    }

    /// This screen's part of a banner shared with other devices: the host's text, laid out on one
    /// canvas as wide as all the screens together, moving on the host's clock.
    @ViewBuilder
    private func bannerSlice(_ slice: BannerSlice) -> some View {
        let perMillimetre = banner.localDevice.pointsPerMillimetre
        let scene = bannerScene
        ZStack {
            if let scene {
                SceneView(
                    scene: scene,
                    timing: .shared { date in
                        let time = banner.sharedTime(at: date)
                        return SceneFrame(effectTime: time * scene.effects.speed, motionTime: time * scene.motionSpeed)
                    },
                    viewport: SceneViewport(
                        canvasSize: CGSize(width: slice.canvasSize.width * perMillimetre, height: slice.canvasSize.height * perMillimetre),
                        origin: CGPoint(x: slice.origin.x * perMillimetre, y: slice.origin.y * perMillimetre)
                    )
                )
            }
            if banner.showsNumbers {
                Text("\(slice.index + 1)")
                    .font(.system(size: 220, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(40)
                    .background(Circle().fill(Color.accentColor))
                    .minimumScaleFactor(0.2)
            }
        }
    }

    /// Host: the scene as sent to joined devices, with this device's line spacing, so they size and
    /// move the text exactly as this one does (Mac and iOS measure the system font differently).
    private func bannerData(_ scene: TextScene) -> Data? {
        var scene = scene
        scene.lineMetrics = TextScene.LineMetrics(scene.font.font(size: 100, weight: scene.weight).resolve(in: fontContext).ctFont)
        return try? JSONEncoder().encode(scene)
    }

    /// The scene a banner shows: this device's own when hosting, otherwise the host's.
    private var bannerScene: TextScene? {
        banner.role == .hosting
            ? currentScene
            : banner.scene.flatMap { try? JSONDecoder().decode(TextScene.self, from: $0) }
    }

    /// Shows the Saved Settings sidebar for `.leading` (a move to the left), hides it for `.trailing`.
    private func sidebarSwipe(_ edge: HorizontalEdge?) {
        guard let edge, !isBannerMember else { return }
        let show = edge == .leading
        guard show != isSavedSidebarShown else { return }
        if show { isFocused = false } // Put the keyboard away, so the sidebar has room
        isSidebarSettling = true
        withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
            isSavedSidebarShown = show
        } completion: {
            isSidebarSettling = false
        }
    }

    /// A touch (or mouse) drag sideways, which the sidebar follows.
    private var sidebarDragGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                let move = value.translation
                if isSidebarDragSideways == nil { isSidebarDragSideways = abs(move.width) > abs(move.height) }
                if isSidebarDragSideways == true { followSidebar(move.width) }
            }
            .onEnded { value in
                if isSidebarDragSideways == true {
                    settleSidebar(travel: value.translation.width, predicted: value.predictedEndTranslation.width)
                }
                isSidebarDragSideways = nil
            }
    }

    /// True on a device that has joined someone else's banner: it shows the host's text and
    /// settings, so its own Saved Settings sidebar is put away. The host keeps it.
    private var isBannerMember: Bool {
        if case .joined = banner.role { return true }
        return false
    }

    /// How far the sidebar moves between open and fully out of sight.
    private var sidebarTravel: CGFloat {
        SavedSettingsSidebar.width(forScreen: AppRouter.shared.displaySize, isCompact: isCompactScreen)
            + sidebarInsets.trailing + 30 // its shadow
    }

    /// True on a phone-sized screen: compact in width or height, such as an iPhone, or iPhone Duo
    /// folded shut. iPad and iPhone Duo opened are regular both ways. Never on the Mac.
    private var isCompactScreen: Bool {
        #if os(macOS)
        false
        #else
        horizontalSizeClass == .compact || verticalSizeClass == .compact
        #endif
    }

    /// How far right of its open place the sidebar sits.
    private var sidebarOffset: CGFloat {
        let travel = sidebarTravel
        guard let drag = sidebarDrag else { return isSavedSidebarShown ? 0 : travel }
        let offset = isSavedSidebarShown ? drag : travel + drag
        // Past fully open it only gives a little, like a rubber band
        return offset < 0 ? offset / 6 : min(offset, travel)
    }

    /// Moves the sidebar with the finger or trackpad.
    private func followSidebar(_ travel: CGFloat) {
        guard !isBannerMember else { return }
        if sidebarDrag == nil, !isSavedSidebarShown {
            // Only a move to the left pulls it out
            guard travel < 0 else { return }
            isFocused = false // Put the keyboard away, so the sidebar has room
        }
        sidebarDrag = travel
    }

    /// Let go: open if it was pulled more than halfway (or flicked that way), shut otherwise.
    private func settleSidebar(travel: CGFloat, predicted: CGFloat) {
        guard sidebarDrag != nil else { return }
        let distance = sidebarTravel
        let opens = isSavedSidebarShown ? predicted < distance / 2 : -predicted > distance / 2
        let spring = Animation.spring(response: 0.38, dampingFraction: 0.86)
        if opens {
            isSidebarSettling = true
            withAnimation(spring) {
                isSavedSidebarShown = true
                sidebarDrag = nil
            } completion: {
                isSidebarSettling = false
            }
        } else {
            withAnimation(spring) {
                sidebarDrag = isSavedSidebarShown ? distance : -0.0
            } completion: {
                // Out of sight now, so it can go without a transition
                guard sidebarDrag != nil, (sidebarOffset - distance).magnitude < 1 else { return }
                isSavedSidebarShown = false
                sidebarDrag = nil
            }
        }
    }

    /// The space left above, below and to the right of the sidebar: the same on all three sides,
    /// 1% of the screen's shorter side (at least 8 points).
    private var sidebarInsets: EdgeInsets {
        let size = AppRouter.shared.displaySize
        let gap = max(min(size.width, size.height) * 0.01, 8)
        return EdgeInsets(top: gap, leading: 0, bottom: gap, trailing: gap)
    }

    private var joinRequestTitle: String {
        guard let request = promptedJoinRequest else { return "" }
        return "Let \(request.name) join your banner?"
    }

    /// Carries out an action from a shortcut, control, widget or link.
    private func perform(_ action: AppRouter.Action?) {
        guard let action else { return }
        AppRouter.shared.pending = nil
        withAnimation(.spring(response: 0.5, dampingFraction: 0.7)) {
            switch action {
            case .write:
                if !text.isEmpty { isStartingNewText = true }
                text = ""
                isInputVisible = true
                isFocused = true
            case .show(let shown):
                text = shown
                isInputVisible = false
                isFocused = false
            case .lastText:
                let last = UserDefaults.standard.string(forKey: AppRouter.lastTextKey) ?? ""
                text = last
                isInputVisible = last.isEmpty
                isFocused = last.isEmpty
            case .replaceText(let replacement):
                text = replacement
            case .showFromLink(let shown):
                linkText = shown
            case .hideTextBox:
                isInputVisible = false
                isFocused = false
            }
        }
    }

    /// The outline and hint shown while text is dragged over the window.
    private var dropHighlight: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 24)
                .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 4, dash: [14, 8]))
                .padding(14)
            Label("Drop to show this text", systemImage: "text.badge.plus")
                .font(.title3.weight(.semibold))
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    /// Puts dropped text in the text box, in place of what was there. Markdown is turned into
    /// plain text first when that's switched on in Settings.
    private func receiveDrop(_ items: [DroppedText]) -> Bool {
        let pieces = items.map { item in
            settings.dropConvertsMarkdown && (item.isMarkdownFile || MarkdownText.looksLikeMarkdown(item.text))
                ? MarkdownText.plainText(from: item.text)
                : item.text
        }
        let dropped = pieces.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !dropped.isEmpty else { return false }
        withAnimation(.spring(response: 0.5, dampingFraction: 0.7)) {
            text = dropped
            isInputVisible = true
        }
        return true
    }

    /// When a chunk of Markdown arrives in the text box at once (pasted, or dragged straight into
    /// the box), it's turned into plain text in place, if that's switched on in Settings. Typing
    /// adds one character at a time, so it's never touched.
    private func convertPastedMarkdown(from oldText: String, to newText: String) {
        guard settings.dropConvertsMarkdown, newText.count > oldText.count + 1 else { return }
        let old = Array(oldText), new = Array(newText)
        // The inserted part is what's left between the unchanged start and the unchanged end
        var prefix = 0
        while prefix < old.count, old[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < old.count - prefix, old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
        let inserted = String(new[prefix..<(new.count - suffix)])
        guard inserted.count > 1, MarkdownText.looksLikeMarkdown(inserted) else { return }
        let plain = MarkdownText.plainText(from: inserted)
        guard plain != inserted else { return }
        text = String(new[..<prefix]) + plain + String(new[(new.count - suffix)...])
    }

    /// White (black in Dark Mode) in full screen; see-through glass in a window.
    @ViewBuilder
    private var plainBackground: some View {
        if isFullScreen {
            isDark ? Color.black : Color.white
        } else {
            ZStack {
                // "Liquid Glass" Transparent Effect
                VisualEffectBlur(material: .hudWindow, blendingMode: .behindWindow)
                (isDark ? Color.black : Color.white).opacity(0.1)
            }
        }
    }

    #if os(macOS)
    private func recheckFullScreen(_ note: Notification) {
        guard let window = note.object as? NSWindow, window === hostWindow else { return }
        let fullScreen = window.styleMask.contains(.fullScreen)
        if fullScreen != isFullScreen { isFullScreen = fullScreen }
    }
    #endif

    /// How far to raise the placeholder from the middle of `area`. On an upright iPhone-sized
    /// screen (compact width) it's centered in the space between the top of the screen and the top
    /// of the input panel, so it doesn't look low above the panel. In landscape, with the panel
    /// hidden, and on wider screens (iPad, iPhone Duo opened, Mac), it stays in the middle.
    private func placeholderLift(in area: CGRect) -> CGFloat {
        #if os(iOS)
        guard horizontalSizeClass == .compact, area.height > area.width, isInputVisible,
              let panelTop = inputPanelTop, panelTop > area.minY, panelTop < area.maxY else { return 0 }
        return area.midY - (area.minY + panelTop) / 2
        #else
        0
        #endif
    }

    /// The system's secondary label color, faded, for the placeholder
    private var placeholderColor: Color {
        textColorScheme == .dark
            ? Color(red: 235 / 255, green: 235 / 255, blue: 245 / 255).opacity(0.6 * 0.3)
            : Color(red: 60 / 255, green: 60 / 255, blue: 67 / 255).opacity(0.6 * 0.3)
    }

    private var textColorScheme: ColorScheme {
        settings.appScheme.colorScheme ?? colorScheme
    }

    private var isDark: Bool { textColorScheme == .dark }

    /// The chosen text color; the default black turns white on the black Dark Mode page.
    private var textColor: Color {
        settings.textColor(in: textColorScheme, onPlainBackground: settings.activeBackground == nil).color
    }

    /// In full screen the settings open inside this window; otherwise in the Settings window.
    private var settingsInWindowAction: (() -> Void)? {
        #if os(macOS)
        let windowIsFullScreen = isFullScreen || hostWindow?.styleMask.contains(.fullScreen) == true
        return windowIsFullScreen ? { isSettingsSheetShown = true } : nil
        #else
        nil
        #endif
    }

    // Dynamic height calculation for the input box
    private var inputFrameHeight: CGFloat {
        let lineCount = text.filter { $0 == "\n" }.count + 1
        let insets = 2 * textEditorInset
        if lineCount == 1 { return 24 + insets }
        if lineCount == 2 { return 48 + insets }
        return 72 + insets // Max height for 3 lines
    }

    // Space the text editor leaves above (and below) its text
    private var textEditorInset: CGFloat {
        #if os(macOS)
        return 0
        #else
        return 8 // UIKit's text view leaves 8 points above and below the text
        #endif
    }

    // Tapping the big text shows or hides the input panel. On iPhone and iPad, while the keyboard
    // is up, the first tap only puts the keyboard away (an iPhone keyboard has no key for it), and
    // the next tap hides the panel.
    private func toggleInputPanel() {
        #if !os(macOS)
        if isFocused {
            isFocused = false
            return
        }
        #endif
        withAnimation(.spring(response: 0.5, dampingFraction: 0.7)) {
            isInputVisible.toggle()
        }
    }
}

#if os(macOS)
// MARK: - Hosting Window Access
/// Hands over the window this view is placed in, once it's in one.
struct HostingWindowReader: NSViewRepresentable {
    var onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> ReportingView {
        let view = ReportingView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: ReportingView, context: Context) {
        nsView.onWindow = onWindow
    }

    final class ReportingView: NSView {
        var onWindow: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow?(window) }
        }
    }
}
#endif

#if os(macOS)
// MARK: - Visual Effect Blur (The Glass Engine)
struct VisualEffectBlur: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let visualEffectView = NSVisualEffectView()
        visualEffectView.material = material
        visualEffectView.blendingMode = blendingMode
        visualEffectView.state = .active
        visualEffectView.isEmphasized = true
        return visualEffectView
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}
#else
// MARK: - Visual Effect Blur (iPhone and iPad)
/// The UIKit version of the glass. It takes the same material names as the Mac version, so the
/// views above work unchanged. UIKit can only blur what's inside the app itself, so the blending
/// mode makes no difference here.
struct VisualEffectBlur: UIViewRepresentable {
    enum Material { case hudWindow, popover }
    enum BlendingMode { case behindWindow, withinWindow }

    var material: Material
    var blendingMode: BlendingMode

    func makeUIView(context: Context) -> UIVisualEffectView {
        UIVisualEffectView(effect: blurEffect)
    }

    func updateUIView(_ uiView: UIVisualEffectView, context: Context) {
        uiView.effect = blurEffect
    }

    private var blurEffect: UIBlurEffect {
        switch material {
        case .hudWindow: UIBlurEffect(style: .systemThinMaterial)
        case .popover: UIBlurEffect(style: .systemMaterial)
        }
    }
}
#endif

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView()
    }
}

/// Shown on a device joining a banner: while it connects, then the six-digit code that the host
/// shows too. The person checks the two match before letting this device in on the host.
private struct JoinCodeCard: View {
    let status: BannerSession.JoinStatus
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            switch status {
            case .connecting(let hostName):
                ProgressView()
                Text("Asking \(hostName)…")
                    .font(.headline)
            case .waitingForApproval(let hostName, let code):
                Text("Join Code")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(code)
                    .font(.system(size: 56, weight: .bold, design: .rounded).monospacedDigit())
                    .accessibilityLabel(code.filter(\.isNumber).map { String($0) }.joined(separator: " "))
                Text("Check that \(hostName) shows the same code, then let this device in there.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            case .checkingPassword(let hostName):
                ProgressView()
                Text("Checking the password with \(hostName)…")
                    .font(.headline)
                    .multilineTextAlignment(.center)
            }
            Button("Cancel", role: .cancel, action: cancel)
                .buttonStyle(.bordered)
        }
        .padding(28)
        .frame(maxWidth: 340)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28))
        .shadow(color: .black.opacity(0.15), radius: 20, y: 8)
        .padding(24)
    }
}
