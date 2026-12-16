// Mirror mode: the live camera shown as the wallpaper behind the text, so the screen works as a
// mirror with words on it. Only iPhone, iPad and Mac have cameras the app can use; on other
// platforms this file adds nothing.
#if os(iOS) || os(macOS)
import SwiftUI
import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Observation
import QuartzCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - Model

/// The camera behind Mirror mode, shared by every view that shows it. There is only one camera
/// session for the whole app, as a device can only feed one picture to an app at a time, and
/// starting a session is slow (around half a second), so views share it instead of each
/// starting their own.
///
/// The session only runs while at least one `MirrorCameraView` is on screen and the app is in
/// front, so the camera (and its green light) is never on when nobody can see the mirror.
@MainActor @Observable final class MirrorCamera {
    static let shared = MirrorCamera()

    /// Which way the camera looks. "Front" faces the person holding the device, like a mirror.
    nonisolated enum Position: String, CaseIterable, Identifiable {
        case front, back

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .front: "Front"
            case .back: "Back"
            }
        }
    }

    /// Whether the app may use the camera.
    nonisolated enum Access {
        /// The person hasn't been asked yet.
        case notDetermined
        case granted
        /// Turned off in Settings (or not allowed by a parent or company profile).
        case denied
        /// This device has no camera at all.
        case unavailable
    }

    private(set) var access: Access

    /// The chosen camera. Kept between launches; changing it switches cameras straight away.
    var position: Position {
        didSet {
            guard position != oldValue else { return }
            UserDefaults.standard.set(position.rawValue, forKey: Keys.position)
            refreshDevice()
            sync()
        }
    }

    /// How far in the picture is zoomed, from 1 (the whole picture) to `maxZoom`. Kept between
    /// launches and applied straight away.
    var zoom: Double {
        didSet {
            let clamped = min(max(zoom, 1), maxZoom)
            if clamped != zoom {
                zoom = clamped // Comes back through here once more, now in range
                return
            }
            guard zoom != oldValue else { return }
            UserDefaults.standard.set(zoom, forKey: Keys.zoom)
            #if os(iOS)
            sync() // The Mac zooms the preview itself, so its camera needn't hear about it
            #endif
        }
    }

    /// The most `zoom` can be for the camera in use. iPhone and iPad zoom inside the camera, up
    /// to 10× (beyond that the picture is too soft to be worth it); the Mac's cameras can't zoom,
    /// so the picture is enlarged on screen instead, up to 4×.
    private(set) var maxZoom: Double

    /// True while the camera is delivering pictures.
    private(set) var isRunning = false

    /// True while the system has taken the camera away for a while, for example when another
    /// app uses it, or on iPad when the app shares the screen and can't use the camera there.
    private(set) var isInterrupted = false

    /// Whether there's a second camera to switch to. False on most Macs, which have only the
    /// built-in one, so the Front/Back choice can be hidden there.
    private(set) var hasBackCamera: Bool

    /// True when the camera couldn't be set up or failed again after one restart.
    private(set) var hasFailed = false

    /// The camera in use, or nil if there's none. The preview needs it to keep its picture upright.
    private(set) var currentDevice: AVCaptureDevice?

    /// Whether the picture is shown flipped left to right, as a mirror is. True for the camera
    /// facing the person; the other one shows the world the right way round.
    private(set) var isMirrored = true

    /// Goes up each time the camera has been set up anew, so previews know to redo settings that
    /// only stick once the camera is connected (the picture's mirroring and rotation).
    private(set) var configurationCount = 0

    /// Owns the capture session and does all the slow camera work away from the main thread.
    @ObservationIgnored let engine = CameraEngine()

    /// How many previews are on screen, through `start()` and `stop()`.
    @ObservationIgnored private var viewers = 0
    /// Turns the camera off a moment after the last preview goes, see `stop()`.
    @ObservationIgnored private var pendingStop: Task<Void, Never>?
    @ObservationIgnored private var appIsActive: Bool
    /// The camera is restarted once after an error; a second error in a row leaves it off.
    @ObservationIgnored private var hasRetriedAfterError = false
    /// How far a camera frame has to be turned (clockwise, in degrees) to be upright, as the
    /// on-screen preview is. Kept up to date by the preview; `snapshot()` uses it.
    @ObservationIgnored var captureRotationAngle: CGFloat = 0
    /// Turning frames into pictures for `snapshot()`. A CIContext is costly to make, so it's kept.
    @ObservationIgnored private lazy var imageContext = CIContext()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    #if os(macOS)
    private struct WeakWindow {
        weak var window: NSWindow?
    }
    /// The window hosting each mounted Mirror preview, so visibility checks track only windows
    /// actually showing the mirror (not Settings or About).
    @ObservationIgnored private var previewWindows: [ObjectIdentifier: WeakWindow] = [:]
    #endif

    private enum Keys {
        static let position = "mirrorCameraPosition"
        static let zoom = "mirrorCameraZoom"
    }

    private init() {
        let defaults = UserDefaults.standard
        let position = defaults.string(forKey: Keys.position).flatMap(Position.init(rawValue:)) ?? .front
        let cameras = Self.availableCameras()
        let device = Self.device(for: position, in: cameras)
        let maxZoom = device.map(CameraEngine.maxZoom(of:)) ?? 1
        self.position = position
        self.hasBackCamera = cameras.back != nil
        self.currentDevice = device
        self.isMirrored = device == nil || device === cameras.front
        self.maxZoom = maxZoom
        self.zoom = min(max(defaults.object(forKey: Keys.zoom) as? Double ?? 1, 1), maxZoom)
        self.access = Self.currentAccess(hasCamera: device != nil)
        #if os(iOS)
        appIsActive = UIApplication.shared.applicationState == .active
        #else
        appIsActive = false
        #endif
        observeNotifications()
    }

    // MARK: Permission

    /// Asks for camera permission only if not determined yet. Returns whether access is granted.
    /// Never call at launch: the question should come when the person picks Mirror, so they
    /// know why it's asked.
    func requestAccess() async -> Bool {
        refreshAccess()
        if access == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .video)
            refreshAccess()
            sync()
        }
        return access == .granted
    }

    /// Reads the permission again, as it can be changed in Settings while the app is open.
    /// Returns true if the permission status changed.
    @discardableResult
    private func refreshAccess() -> Bool {
        let latest = Self.currentAccess(hasCamera: currentDevice != nil)
        guard latest != access else { return false }
        access = latest
        return true
    }

    private static func currentAccess(hasCamera: Bool) -> Access {
        guard hasCamera else { return .unavailable }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return .granted
        case .notDetermined: return .notDetermined
        case .denied, .restricted: return .denied
        @unknown default: return .denied
        }
    }

    // MARK: Running

    /// Called by each preview as it appears. The camera runs while any preview is showing.
    func start() {
        pendingStop?.cancel()
        pendingStop = nil
        viewers += 1
        sync()
    }

    /// Called by each preview as it goes. When the last one goes the camera waits a moment
    /// before turning off: when one preview replaces another (opening the wallpaper picker,
    /// say) the old one goes just before the new one comes, and restarting the camera in
    /// between would flash the fallback for half a second.
    func stop() {
        viewers = max(0, viewers - 1)
        guard viewers == 0 else { return }
        pendingStop?.cancel()
        pendingStop = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.sync()
        }
    }

    /// Starts or stops the camera to match what's wanted now. Safe to call any number of times.
    private func sync() {
        guard viewers > 0, appIsActive, access == .granted, let currentDevice else {
            engine.halt()
            return
        }
        engine.run(CaptureDeviceBox(device: currentDevice), zoom: zoom) { [weak self] deviceID, maxZoom, succeeded in
            Task { @MainActor [weak self] in
                self?.didConfigure(deviceID: deviceID, maxZoom: maxZoom, succeeded: succeeded)
            }
        }
    }

    /// The camera has been set up (or failed to be). Its zoom limit is only known for sure now,
    /// as it depends on the picture size the session picked.
    private func didConfigure(deviceID: String, maxZoom: Double, succeeded: Bool) {
        guard deviceID == currentDevice?.uniqueID else { return } // Already switched to another
        hasFailed = !succeeded
        if self.maxZoom != maxZoom {
            self.maxZoom = maxZoom
            if zoom > maxZoom { zoom = maxZoom }
        }
        configurationCount += 1
    }

    /// Picks the camera for `position` again (cameras come and go on a Mac), falling back to
    /// the other one if the chosen one isn't there.
    private func refreshDevice() {
        let cameras = Self.availableCameras()
        let device = Self.device(for: position, in: cameras)
        hasBackCamera = cameras.back != nil
        isMirrored = device == nil || device === cameras.front
        if device?.uniqueID != currentDevice?.uniqueID {
            currentDevice = device
            let maxZoom = device.map(CameraEngine.maxZoom(of:)) ?? 1
            if self.maxZoom != maxZoom { self.maxZoom = maxZoom }
            if zoom > maxZoom { zoom = maxZoom }
        }
        refreshAccess()
    }

    // MARK: Finding cameras

    /// The cameras the app can show, by the role they play.
    private struct Cameras {
        var front: AVCaptureDevice?
        var back: AVCaptureDevice?
    }

    /// On iPhone and iPad, the ordinary (wide) lens on each side. On a Mac, "front" is the
    /// built-in FaceTime camera (or the system's default camera on a Mac without one), and
    /// "back" is another camera only when one is plugged in or an iPhone is offered as a
    /// Continuity Camera.
    private static func availableCameras() -> Cameras {
        #if os(iOS)
        return Cameras(
            front: AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
            back: AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        )
        #else
        let devices = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .continuityCamera, .external],
            mediaType: .video,
            position: .unspecified
        ).devices
        let front = devices.first { $0.deviceType == .builtInWideAngleCamera } ?? AVCaptureDevice.default(for: .video)
        let back = devices.first { $0.uniqueID != front?.uniqueID && $0.deviceType != .builtInWideAngleCamera }
        return Cameras(front: front, back: back)
        #endif
    }

    private static func device(for position: Position, in cameras: Cameras) -> AVCaptureDevice? {
        switch position {
        case .front: cameras.front ?? cameras.back
        case .back: cameras.back ?? cameras.front
        }
    }

    // MARK: Snapshot

    /// The latest camera frame as shown on screen, or nil if the camera hasn't delivered one.
    /// It's turned upright, flipped when the preview is mirrored, and on a Mac cropped to the
    /// zoom (iPhone and iPad zoom inside the camera, so their frames are zoomed already). It
    /// isn't cropped to the screen's shape. Used to put a still of the mirror in exported GIFs.
    ///
    /// The camera keeps only its newest frame, untouched, and the work of turning it into a
    /// picture is done here, only when asked, so the camera costs nothing extra while running.
    /// After the camera stops, the last frame it showed is still returned.
    func snapshot() -> CGImage? {
        guard let pixels = engine.frames.latest else { return nil }
        var image = CIImage(cvPixelBuffer: pixels)
        #if os(iOS)
        image = image.oriented(Self.orientation(clockwiseDegrees: captureRotationAngle))
        #endif
        if isMirrored {
            image = image.oriented(.upMirrored)
        }
        #if os(macOS)
        if zoom > 1 {
            let extent = image.extent
            let width = (extent.width / zoom).rounded()
            let height = (extent.height / zoom).rounded()
            image = image.cropped(to: CGRect(
                x: (extent.midX - width / 2).rounded(), y: (extent.midY - height / 2).rounded(),
                width: width, height: height
            ))
        }
        #endif
        return imageContext.createCGImage(image, from: image.extent)
    }

    /// The image orientation that turns a frame by the given angle (a multiple of 90°).
    private static func orientation(clockwiseDegrees: CGFloat) -> CGImagePropertyOrientation {
        let quarterTurns = (Int((clockwiseDegrees / 90).rounded()) % 4 + 4) % 4
        switch quarterTurns {
        case 1: return .right
        case 2: return .down
        case 3: return .left
        default: return .up
        }
    }

    // MARK: Notifications

    /// Follows the camera session, the app coming and going, and cameras being plugged in.
    private func observeNotifications() {
        let session = engine.session
        observe(AVCaptureSession.didStartRunningNotification, object: session) { camera in
            camera.isRunning = true
            camera.isInterrupted = false
            camera.hasRetriedAfterError = false
            camera.hasFailed = false
        }
        observe(AVCaptureSession.didStopRunningNotification, object: session) { camera in
            camera.isRunning = false
        }
        observe(AVCaptureSession.wasInterruptedNotification, object: session) { camera in
            camera.isInterrupted = true
        }
        observe(AVCaptureSession.interruptionEndedNotification, object: session) { camera in
            // The session carries on by itself once the camera is given back
            camera.isInterrupted = false
        }
        observe(AVCaptureSession.runtimeErrorNotification, object: session) { camera in
            // Often the system's media services restarting; one restart usually brings it back
            if camera.hasRetriedAfterError {
                camera.hasFailed = true
            } else {
                camera.hasRetriedAfterError = true
                camera.engine.recover()
            }
        }
        observe(AVCaptureDevice.wasConnectedNotification) { camera in
            camera.refreshDevice()
            camera.sync()
        }
        observe(AVCaptureDevice.wasDisconnectedNotification) { camera in
            camera.refreshDevice()
            camera.sync()
        }
        #if os(iOS)
        observe(UIApplication.didBecomeActiveNotification) { camera in
            camera.appIsActive = true
            camera.refreshAccess()
            camera.sync()
        }
        observe(UIApplication.willResignActiveNotification) { camera in
            camera.appIsActive = false
            camera.sync()
        }
        #else
        // A Mac app stays on screen while another app is in front, and the mirror may well be
        // full screen on a second display then, so the camera stays on only while at least one
        // window actually showing the Mirror preview is visible (not hidden, minimised to the Dock,
        // completely covered, or closed). Other windows like Settings don't keep the camera on.
        for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification,
                     NSApplication.didChangeOcclusionStateNotification,
                     NSWindow.didChangeOcclusionStateNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                     NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification] {
            observe(name) { camera in
                camera.refreshVisibility()
            }
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
            let closingWindow = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard let self else { return }
                if let closingWindow {
                    self.previewWindows = self.previewWindows.filter { $0.value.window != nil && $0.value.window !== closingWindow }
                }
                self.refreshVisibility()
            }
        })
        observe(NSApplication.didBecomeActiveNotification) { camera in
            let accessChanged = camera.refreshAccess()
            if !camera.refreshVisibility(), accessChanged {
                camera.sync()
            }
        }
        #endif
    }

    #if os(macOS)
    /// Records which window hosts a mounted Mirror preview view. Only re-syncs if the window
    /// or overall preview visibility actually changed, preventing retry loops on camera failure.
    func registerPreview(_ view: NSView, window: NSWindow?) {
        let key = ObjectIdentifier(view)
        guard previewWindows[key]?.window !== window else { return }
        if let window {
            previewWindows[key] = WeakWindow(window: window)
        } else {
            previewWindows[key] = nil
        }
        refreshVisibility()
    }

    /// Removes a dismantled Mirror preview view from visibility tracking.
    func unregisterPreview(_ view: NSView) {
        guard previewWindows.removeValue(forKey: ObjectIdentifier(view)) != nil else { return }
        refreshVisibility()
    }

    /// Updates `appIsActive` from currently visible Mirror preview windows and syncs only on change.
    /// Returns true if `sync()` was called.
    @discardableResult
    private func refreshVisibility() -> Bool {
        previewWindows = previewWindows.filter { $0.value.window != nil }
        let visible = previewCanBeSeen
        guard visible != appIsActive else { return false }
        appIsActive = visible
        sync()
        return true
    }

    /// Whether at least one window actually showing the Mirror preview can be seen now.
    private var previewCanBeSeen: Bool {
        guard !NSApp.isHidden, NSApp.occlusionState.contains(.visible) else { return false }
        return previewWindows.values.contains { box in
            guard let window = box.window else { return false }
            return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
        }
    }
    #endif

    /// Runs `handler` on the main thread each time `name` is posted.
    private func observe(
        _ name: Notification.Name,
        object: Any? = nil,
        _ handler: @escaping @MainActor @Sendable (MirrorCamera) -> Void
    ) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self { handler(self) }
            }
        })
    }
}

// MARK: - Capture engine

/// Hands a camera to the session queue. AVCaptureDevice isn't marked Sendable, but it's made
/// to be used from any thread, and the session queue only configures it and sets its zoom.
nonisolated struct CaptureDeviceBox: @unchecked Sendable {
    let device: AVCaptureDevice
}

/// Owns the capture session and runs it on a serial queue of its own: setting up, starting and
/// stopping a session each take a noticeable moment, which would stall the screen if done on
/// the main thread. AVCaptureSession isn't Sendable, so every use of it (apart from handing it
/// to preview layers, which is allowed from the main thread) goes through `queue`. That rule is
/// what makes the `@unchecked Sendable` safe.
nonisolated final class CameraEngine: @unchecked Sendable {
    let session = AVCaptureSession()
    /// The newest frame, for `MirrorCamera.snapshot()`.
    let frames = LatestFrame()

    private let queue = DispatchQueue(label: "TextFullScreen.MirrorCamera.session")
    /// Frames arrive on their own queue, so a slow frame never holds up starting or stopping.
    private let frameQueue = DispatchQueue(label: "TextFullScreen.MirrorCamera.frames")
    private let videoOutput = AVCaptureVideoDataOutput()
    // Only touched on `queue`:
    private var input: AVCaptureDeviceInput?
    private var wantsRunning = false

    /// The zoom limit for a camera; see `MirrorCamera.maxZoom`.
    static func maxZoom(of device: AVCaptureDevice) -> Double {
        #if os(iOS)
        max(1, min(Double(device.maxAvailableVideoZoomFactor), 10))
        #else
        4
        #endif
    }

    /// Makes sure the session shows `camera` at `zoom` and is running. When it has to switch
    /// cameras first, `configured` is told the camera's id, its zoom limit and whether it worked.
    func run(
        _ camera: CaptureDeviceBox,
        zoom: Double,
        configured: @escaping @Sendable (_ deviceID: String, _ maxZoom: Double, _ succeeded: Bool) -> Void
    ) {
        queue.async { [self] in
            wantsRunning = true
            let device = camera.device
            if input?.device.uniqueID != device.uniqueID {
                let succeeded = configure(device)
                configured(device.uniqueID, Self.maxZoom(of: device), succeeded)
                guard succeeded else { return }
            }
            #if os(iOS)
            applyZoom(zoom, to: device)
            #endif
            if !session.isRunning { session.startRunning() }
        }
    }

    /// Stops the session if it's running, and lets go of the last frame, so no picture of the
    /// person in front of the camera stays in memory once it's off.
    func halt() {
        queue.async { [self] in
            wantsRunning = false
            if session.isRunning { session.stopRunning() }
            // After any frame still on its way in
            frameQueue.async { [frames] in frames.clear() }
        }
    }

    /// Starts the session again after a runtime error, if it's still wanted.
    func recover() {
        queue.async { [self] in
            if wantsRunning && !session.isRunning { session.startRunning() }
        }
    }

    /// Connects `device` to the session in place of the current camera. Returns false if the
    /// camera can't be used (it may have just been unplugged, or be held by another app).
    private func configure(_ device: AVCaptureDevice) -> Bool {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        if let input {
            session.removeInput(input)
            self.input = nil
        }
        frames.clear() // A frame from the other camera would be the wrong way round
        guard let newInput = try? AVCaptureDeviceInput(device: device), session.canAddInput(newInput) else { return false }
        session.addInput(newInput)
        input = newInput

        // Full HD is plenty for a full-screen background; `.high` for cameras that can't do it
        if session.canSetSessionPreset(.hd1920x1080) {
            session.sessionPreset = .hd1920x1080
        } else if session.canSetSessionPreset(.high) {
            session.sessionPreset = .high
        }

        if !session.outputs.contains(videoOutput), session.canAddOutput(videoOutput) {
            videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.setSampleBufferDelegate(frames, queue: frameQueue)
            session.addOutput(videoOutput)
        }
        // Frames are kept as the camera sends them; `snapshot()` flips them only when asked
        if let connection = videoOutput.connection(with: .video), connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }

        #if os(iOS)
        // Lets the mirror keep going on iPad while the app shares the screen with another
        if session.isMultitaskingCameraAccessSupported, !session.isMultitaskingCameraAccessEnabled {
            session.isMultitaskingCameraAccessEnabled = true
        }
        #endif
        return true
    }

    #if os(iOS)
    private func applyZoom(_ zoom: Double, to device: AVCaptureDevice) {
        let factor = CGFloat(min(max(zoom, 1), Self.maxZoom(of: device)))
        guard device.videoZoomFactor != factor else { return }
        do {
            try device.lockForConfiguration()
            device.videoZoomFactor = max(factor, device.minAvailableVideoZoomFactor)
            device.unlockForConfiguration()
        } catch {
            // Another app holds the camera's settings; the zoom is applied the next time round
        }
    }
    #endif
}

/// Keeps the newest camera frame as it comes, for `MirrorCamera.snapshot()`. It only swaps a
/// reference per frame, so a running camera costs nothing for it. Frames arrive on the frame
/// queue and are read on the main thread, so the frame is behind a lock.
nonisolated final class LatestFrame: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: CVPixelBuffer?

    var latest: CVPixelBuffer? {
        lock.withLock { buffer }
    }

    func clear() {
        lock.withLock { buffer = nil }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lock.withLock { buffer = pixels }
    }
}

// MARK: - View

/// The live camera, filling whatever frame it's given (cropping rather than leaving bars), for
/// use as the wallpaper behind the text. When there's no picture to show it shows a quiet dark
/// fill with a small symbol and one line saying why, kept faint as big text goes on top.
struct MirrorCameraView: View {
    private let camera = MirrorCamera.shared

    init() {}

    var body: some View {
        ZStack {
            fallback
            if camera.access == .granted {
                CameraPreview(
                    camera: camera,
                    device: camera.currentDevice,
                    configurationCount: camera.configurationCount,
                    isRunning: camera.isRunning,
                    isMirrored: camera.isMirrored,
                    zoom: camera.zoom
                )
                .opacity(showsPicture ? 1 : 0)
                .animation(.easeInOut(duration: 0.25), value: showsPicture)
            }
        }
        .clipped()
        .accessibilityElement()
        .accessibilityLabel("Camera mirror")
        .onAppear { camera.start() }
        .onDisappear { camera.stop() }
    }

    private var showsPicture: Bool {
        camera.isRunning && !camera.isInterrupted
    }

    /// What shows under the picture, and in its place while there's none.
    private var fallback: some View {
        let (symbol, caption): (String, String?) = switch camera.access {
        case .unavailable: ("video.slash", "Camera unavailable")
        case .denied: ("video.slash", "Allow camera access in Settings to use Mirror")
        case .notDetermined: ("camera", "Allow camera access to use Mirror")
        case .granted:
            if camera.isInterrupted || camera.hasFailed {
                ("video.slash", "Camera unavailable")
            } else {
                ("camera", nil) // Starting up: no words, as it's only a moment
            }
        }
        return ZStack {
            Color(white: 0.08)
            VStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.title2)
                if let caption {
                    Text(caption)
                        .font(.footnote)
                }
            }
            .foregroundStyle(.white.opacity(0.4))
            .multilineTextAlignment(.center)
            .padding()
        }
    }
}

/// Opens the camera permission in Settings (System Settings on a Mac), for when it was turned off.
func openCameraPrivacySettings() {
    #if os(iOS)
    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
    UIApplication.shared.open(url)
    #else
    guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") else { return }
    NSWorkspace.shared.open(url)
    #endif
}

// MARK: - Preview layer

#if os(iOS)
/// Shows the session through an AVCaptureVideoPreviewLayer, which draws the camera's frames
/// straight to the screen without the app touching them. The values passed in are only there so
/// that SwiftUI calls `updateUIView` when they change.
private struct CameraPreview: UIViewRepresentable {
    let camera: MirrorCamera
    let device: AVCaptureDevice?
    let configurationCount: Int
    let isRunning: Bool
    let isMirrored: Bool
    let zoom: Double

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = camera.engine.session
        view.previewLayer.videoGravity = .resizeAspectFill
        view.onCaptureAngle = { [weak camera] angle in camera?.captureRotationAngle = angle }
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {
        view.follow(device)
        view.applyRotation() // The preview's connection may only just exist
    }

    static func dismantleUIView(_ view: PreviewView, coordinator: ()) {
        view.previewLayer.session = nil
    }

    /// A view whose own layer is the preview layer, so it always fills the view, rotations included.
    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

        // The layer class is set just above, so this cast can't fail
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

        /// Told how far camera frames must turn to be upright, for snapshots.
        var onCaptureAngle: ((CGFloat) -> Void)?

        /// Works out which way is up for the camera and this preview, as the device turns.
        private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
        private var followedDeviceID: String?
        private var observations: [NSKeyValueObservation] = []

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false // Taps go to the text on top
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        /// Keeps the picture upright for `device`. A rotation coordinator belongs to one camera
        /// (each sits at its own angle in the device), so a new one is made when cameras change.
        func follow(_ device: AVCaptureDevice?) {
            guard device?.uniqueID != followedDeviceID else { return }
            followedDeviceID = device?.uniqueID
            observations = []
            rotationCoordinator = nil
            guard let device else { return }
            let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
            rotationCoordinator = coordinator
            // The coordinator reports changes on the main thread
            observations = [
                coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.applyRotation() }
                },
                coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]) { [weak self] coordinator, _ in
                    MainActor.assumeIsolated {
                        self?.onCaptureAngle?(coordinator.videoRotationAngleForHorizonLevelCapture)
                    }
                },
            ]
        }

        /// Turns the preview to the coordinator's latest angle.
        func applyRotation() {
            guard let rotationCoordinator, let connection = previewLayer.connection else { return }
            let angle = rotationCoordinator.videoRotationAngleForHorizonLevelPreview
            if connection.videoRotationAngle != angle, connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
        }
    }
}
#else
/// Shows the session through an AVCaptureVideoPreviewLayer, which draws the camera's frames
/// straight to the screen without the app touching them. Mac cameras can't zoom, so the layer is
/// made `zoom` times bigger than the view around its centre, with the view cutting off the rest.
/// The values passed in are only there so that SwiftUI calls `updateNSView` when they change.
private struct CameraPreview: NSViewRepresentable {
    let camera: MirrorCamera
    let device: AVCaptureDevice?
    let configurationCount: Int
    let isRunning: Bool
    let isMirrored: Bool
    let zoom: Double

    func makeNSView(context: Context) -> PreviewView {
        PreviewView(camera: camera)
    }

    func updateNSView(_ view: PreviewView, context: Context) {
        view.zoom = CGFloat(zoom)
        view.applyMirroring(isMirrored)
    }

    static func dismantleNSView(_ view: PreviewView, coordinator: ()) {
        view.previewLayer.session = nil
        view.camera?.unregisterPreview(view)
    }

    final class PreviewView: NSView {
        let previewLayer: AVCaptureVideoPreviewLayer
        weak var camera: MirrorCamera?

        var zoom: CGFloat = 1 {
            didSet { if zoom != oldValue { needsLayout = true } }
        }

        init(camera: MirrorCamera) {
            self.camera = camera
            previewLayer = AVCaptureVideoPreviewLayer(session: camera.engine.session)
            super.init(frame: .zero)
            wantsLayer = true
            layer?.masksToBounds = true
            previewLayer.videoGravity = .resizeAspectFill
            layer?.addSublayer(previewLayer)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            camera?.registerPreview(self, window: window)
        }

        override func layout() {
            super.layout()
            let width = bounds.width * zoom
            let height = bounds.height * zoom
            // Without this the layer would glide to each new size, lagging behind the window
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            previewLayer.frame = CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
            CATransaction.commit()
        }

        /// Clicks go to the text on top.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// Flips the picture like a mirror for the camera facing the person. The Mac doesn't do
        /// this by itself, and the setting only sticks once the camera is connected, so it's
        /// set again each time the camera is set up.
        func applyMirroring(_ mirrored: Bool) {
            guard let connection = previewLayer.connection, connection.isVideoMirroringSupported else { return }
            connection.automaticallyAdjustsVideoMirroring = false
            if connection.isVideoMirrored != mirrored { connection.isVideoMirrored = mirrored }
        }
    }
}
#endif

#if DEBUG
#Preview("Mirror") {
    MirrorCameraView()
        .overlay {
            Text("Hello")
                .font(.system(size: 120, weight: .bold))
                .foregroundStyle(.white)
        }
}
#endif

#endif
