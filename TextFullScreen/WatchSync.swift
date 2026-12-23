#if os(iOS) && canImport(WatchConnectivity)
import SwiftUI
import UIKit
import WatchConnectivity

/// Keeps the Apple Watch app showing text the way the iPhone does: the look (font, colors,
/// gradient, page, moving, effects) goes to the watch whenever the settings change, and Send to
/// Watch sends the text on screen so the watch shows it full screen straight away.
@MainActor
@Observable
final class WatchSync: NSObject {
    static let shared = WatchSync()

    /// True when an Apple Watch is paired with this iPhone.
    private(set) var isPaired = false
    /// True when the TextFullScreen watch app is installed on the paired watch.
    private(set) var isWatchAppInstalled = false
    /// What happened to the last Send to Watch, for a short line under the button.
    private(set) var sendStatus: String?

    /// The look the watch was last given, so unchanged settings aren't sent again.
    @ObservationIgnored private var lastLook: WatchLook?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var pendingLookUpdate: Task<Void, Never>?

    /// False on iPad, which can't have an Apple Watch paired.
    static var isSupported: Bool { WCSession.isSupported() }

    /// Starts talking to the watch. Safe to call more than once.
    func activate() {
        guard WCSession.isSupported(), observers.isEmpty else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
        // Every settings change lands in UserDefaults; coming back to the app picks up a switch
        // between Light and Dark Mode. The look is sent once things settle.
        observers = [UserDefaults.didChangeNotification, UIApplication.didBecomeActiveNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in WatchSync.shared.scheduleLookUpdate() }
            }
        }
    }

    /// True when Send to Watch can work: a paired watch with the app on it.
    var canSend: Bool { isPaired && isWatchAppInstalled }

    /// Sends `text` with the current look; the watch shows it full screen. Delivered at once while
    /// the watch app is open, otherwise when it next opens.
    func send(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            sendStatus = "Type something first."
            return
        }
        let session = WCSession.default
        guard session.activationState == .activated, canSend else {
            sendStatus = "Your Apple Watch isn't connected."
            return
        }
        let payload = WatchPayload(look: Self.currentLook(), text: trimmed)
        if session.isReachable {
            session.sendMessage(payload.message, replyHandler: nil) { @Sendable _ in
                // Not delivered after all: queue it for when the watch app opens
                Task { @MainActor in
                    WCSession.default.transferUserInfo(payload.message)
                    WatchSync.shared.sendStatus = "It'll show when you open TextFullScreen on your watch."
                }
            }
            sendStatus = "Sent to your Apple Watch."
        } else {
            session.transferUserInfo(payload.message)
            sendStatus = "It'll show when you open TextFullScreen on your watch."
        }
        // Later launches start from this look too
        try? session.updateApplicationContext(WatchPayload(look: payload.look).message)
        lastLook = payload.look
    }

    // MARK: Keeping the look in sync

    /// Sends the look after a short pause, so dragging a slider sends it once, not every step.
    private func scheduleLookUpdate() {
        pendingLookUpdate?.cancel()
        pendingLookUpdate = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            sendLookIfChanged()
        }
    }

    private func sendLookIfChanged() {
        let session = WCSession.default
        guard session.activationState == .activated, canSend else { return }
        let look = Self.currentLook()
        guard look != lastLook else { return }
        do {
            try session.updateApplicationContext(WatchPayload(look: look).message)
            lastLook = look
        } catch {
            // Tried again on the next change
        }
    }

    fileprivate func refresh() {
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        let couldSend = canSend
        isPaired = session.isPaired
        isWatchAppInstalled = session.isWatchAppInstalled
        if lastLook == nil {
            // The look sent before the app was last closed. Sending it again would undo a size or
            // speed set with the watch's Digital Crown.
            lastLook = WatchPayload(message: session.applicationContext)?.look
        } else if canSend && !couldSend {
            lastLook = nil // The watch app was just installed: it has no look yet
        }
        sendLookIfChanged()
    }

    // MARK: The look, worked out for the watch

    /// The settings as the watch draws them, with every color and gradient worked out.
    static func currentLook() -> WatchLook {
        let settings = DisplaySettings()
        let scheme = settings.appScheme.colorScheme ?? systemColorScheme
        let isDark = scheme == .dark
        var look = WatchLook()

        switch settings.font {
        case .system(let typeface):
            look.fontDesign = switch typeface {
            case .sfPro: .default
            case .sfProRounded: .rounded
            case .newYork: .serif
            case .sfMono: .monospaced
            }
        case .family(let name):
            look.fontFamily = name
        }
        look.weight = WatchLook.Weight(rawValue: settings.weight.rawValue) ?? .black

        // The page: a color or gradient wallpaper comes along; photos and the camera stay on the
        // iPhone, so the watch shows the plain page instead
        var onPlainPage = true
        look.backgroundColor = isDark ? .black : .white
        switch settings.activeBackground {
        case .color(let color):
            look.backgroundColor = watchColor(color)
            onPlainPage = false
        case .gradient(let gradient):
            look.backgroundGradient = gradient.layers.map(watchLayer)
            look.backgroundColor = watchColor(gradient.colors.first ?? .black)
            onPlainPage = false
        default:
            break
        }
        let textColor = settings.textColor(in: scheme, onPlainBackground: onPlainPage)
        look.textColor = watchColor(textColor)

        if let gradient = settings.gradient {
            let style: WatchTextGradient.Style = switch gradient.style {
            case .whole: .whole
            case .perCharacter: .perCharacter
            case .perWord: .perWord
            }
            look.gradient = WatchTextGradient(
                style: style,
                colors: gradient.colors.map(watchColor),
                layers: gradient.layers.map(watchLayer),
                followsText: gradient.anchor == .text,
                repeats: gradient.repeats,
                shadesBetween: gradient.shadesBetween,
                alpha: gradient.alpha
            )
        }

        // A gradient flowing through still text stays still on the watch
        look.moves = settings.scrollEnabled && !settings.gradientMoves
        look.fill = settings.scrollEnabled ? settings.scrollSizeInUse : Double(settings.fillPercent) / 100
        look.direction = switch settings.scrollDirection {
        case .left: .left
        case .right: .right
        case .up: .up
        case .down: .down
        }
        look.keepsRows = settings.panKeepsRows
        look.speed = settings.scrollSpeed

        let effects = settings.effects
        let strength = min(max(effects.strength, 0), 1)
        let base = settings.gradient?.colors.first ?? textColor
        switch effects.look {
        case .none:
            break
        case .glow:
            let color = effects.color ?? (base.luminance < 0.2 ? TextColor(hex: "#FFC83D") ?? base : base)
            look.effect = WatchTextEffect(kind: .glow, color: watchColor(color), strength: strength)
        case .neon:
            let color = effects.color ?? (base.luminance < 0.2 ? TextColor(hex: "#FF2D95") ?? base : base)
            look.effect = WatchTextEffect(kind: .neon, color: watchColor(color), strength: strength)
        case .shadow, .shadowText:
            let color = effects.color ?? ((onPlainPage ? isDark : look.backgroundColor.luminance < 0.4)
                ? TextColor(red: 1, green: 1, blue: 1, opacity: 0.35)
                : TextColor(red: 0, green: 0, blue: 0, opacity: 0.45))
            look.effect = WatchTextEffect(kind: .shadow, color: watchColor(color), strength: strength)
        }
        look.blinks = effects.blink != .none
        return look
    }

    /// Light or Dark, as the iPhone is set now.
    private static var systemColorScheme: ColorScheme {
        let scene = UIApplication.shared.connectedScenes.first { $0 is UIWindowScene } as? UIWindowScene
        return scene?.traitCollection.userInterfaceStyle == .dark ? .dark : .light
    }

    private static func watchColor(_ color: TextColor) -> WatchColor {
        WatchColor(red: color.red, green: color.green, blue: color.blue, opacity: color.opacity)
    }

    private static func watchLayer(_ layer: GradientLayer) -> WatchGradientLayer {
        WatchGradientLayer(
            stops: layer.stops.map { .init(color: watchColor($0.color), location: $0.location) },
            startX: layer.start.x, startY: layer.start.y, endX: layer.end.x, endY: layer.end.y
        )
    }
}

extension WatchSync: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Task { @MainActor in WatchSync.shared.refresh() }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in WatchSync.shared.refresh() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        // Switched to another watch: start again with it
        WCSession.default.activate()
    }
}

// MARK: - Settings

/// Settings ▸ Advanced ▸ Apple Watch: Send to Watch, or how to get the watch app.
struct WatchSettingsSection: View {
    private var watch = WatchSync.shared
    private var settings = DisplaySettings()

    var body: some View {
        Section {
            if watch.canSend {
                Button {
                    watch.send(text: AppRouter.shared.currentText)
                } label: {
                    Label("Send to Watch", systemImage: "applewatch")
                }
                .disabled(AppRouter.shared.currentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let status = watch.sendStatus {
                    Text(status)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if watch.isPaired {
                Label("Install TextFullScreen on your Apple Watch from the Watch app on this iPhone.", systemImage: "applewatch")
                    .foregroundStyle(.secondary)
            } else {
                Label("Pair an Apple Watch to show text on your wrist.", systemImage: "applewatch.slash")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Apple Watch")
        } footer: {
            if settings.showsDescriptions {
                Text("Your watch shows text with the same font, colors and moving text as here. Type on the watch, or here and tap Send to Watch.")
            }
        }
    }
}
#endif
