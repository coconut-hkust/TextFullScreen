import Foundation
import CoreGraphics
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// The real-world size of this device's screen, and the name people know the device by.
///
/// Join Devices draws letters the same size in millimetres on every screen in the row, so each
/// device has to know how many of its points make up a millimetre. A Mac can ask its display for
/// its size; an iPhone or iPad can't, so it looks up its pixel density by model.
nonisolated struct DeviceScreen {
    /// A typical density to fall back on when the real one can't be found: 127 points per inch.
    static let fallbackPointsPerMillimetre = 127.0 / 25.4

    /// How many points of the main screen make up one millimetre.
    ///
    /// Mac: the display's size in millimetres (`CGDisplayScreenSize`) against its width in points,
    /// so a scaled ("looks like") resolution is taken into account. Falls back to 127 points per
    /// inch when the display doesn't report a believable size, as some projectors and TVs don't.
    ///
    /// iPhone and iPad: there's no public way to ask, so it's the pixels per inch of the model and
    /// the screen in use (from `pixelsPerInch(forModel:screenPixels:)`, or a guess by device kind
    /// and scale) divided by how many pixels make up a point, then by 25.4 millimetres per inch.
    @MainActor static var pointsPerMillimetre: Double {
        #if os(macOS)
        return macPointsPerMillimetre ?? fallbackPointsPerMillimetre
        #elseif os(iOS)
        return iOSPointsPerMillimetre
        #else
        // visionOS windows float in space, so a screen size has no meaning there
        return fallbackPointsPerMillimetre
        #endif
    }

    /// The name of this device as its owner set it, such as "Andy's iPhone", shown to the other
    /// devices in the row. On iPhone and iPad it can be just "iPhone" or "iPad", as apps no longer
    /// get the owner's name without a special entitlement; that's still clear enough to pick from.
    @MainActor static var deviceName: String {
        if let cachedName { return cachedName }
        #if os(macOS)
        // Host can take a moment to find the name, so it's looked up only once
        let name = Host.current().localizedName ?? "Mac"
        #elseif canImport(UIKit)
        let name = UIDevice.current.name
        #else
        let name = "Device"
        #endif
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        cachedName = trimmed.isEmpty ? "Device" : trimmed
        return cachedName ?? "Device"
    }

    @MainActor private static var cachedName: String?

    /// What kind of device this is, such as "Mac", "iPhone" or "iPad", without the owner's name.
    /// Used wherever anyone nearby can read it, such as a banner's advert, where the device name
    /// (often its owner's name, such as "Andy's MacBook Pro") would give away who's there.
    @MainActor static var kindName: String {
        #if os(macOS)
        return "Mac"
        #elseif canImport(UIKit)
        let model = UIDevice.current.model.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.isEmpty ? "Device" : model
        #else
        return "Device"
        #endif
    }

    // MARK: Mac

    #if os(macOS)
    /// The main screen's points per millimetre, or nil when its display reports no believable size.
    @MainActor private static var macPointsPerMillimetre: Double? {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return nil }
        // Ask about the same display NSScreen.main is on (the one with the key window), which
        // isn't always CGMainDisplayID (the one with the menu bar)
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        let displayID = number.map { CGDirectDisplayID($0.uint32Value) } ?? CGMainDisplayID()
        let millimetres = CGDisplayScreenSize(displayID)
        guard millimetres.width > 0, screen.frame.width > 0 else { return nil }
        let pointsPerMillimetre = Double(screen.frame.width / millimetres.width)
        // 1–20 points per mm is roughly 25–500 points per inch; outside that the report is wrong
        return (1...20).contains(pointsPerMillimetre) ? pointsPerMillimetre : nil
    }
    #endif

    // MARK: iPhone and iPad

    #if os(iOS)
    /// The screen's points per millimetre: its pixels per inch, over pixels per point, over 25.4.
    ///
    /// Read from the screen the app is showing on right now, so it stays right on a device with
    /// more than one screen, such as iPhone Duo, whose small outer screen and large inner one
    /// each take over when it's folded or unfolded. Join Devices asks again whenever the app's
    /// size changes, which it does on every fold.
    @MainActor private static var iOSPointsPerMillimetre: Double {
        guard let scene = currentWindowScene else {
            // No window yet: assume a typical modern device until the screen size is next updated.
            // With no scene there's no trait collection to ask, so the device's own kind is used.
            return UIDevice.current.userInterfaceIdiom == .pad ? 264.0 / 2 / 25.4 : 460.0 / 3 / 25.4
        }
        let screen = scene.screen
        // The kind of device the window is showing as, from its own traits rather than the device's
        let isPad = scene.traitCollection.userInterfaceIdiom == .pad
        // nativeBounds is always portrait, in pixels; bounds turns with the device. Comparing the
        // short sides gives the same scale either way. On the Plus models before the iPhone X it's
        // about 2.61, not 3, as their drawing is shrunk to fit the panel.
        let shortSidePoints = min(screen.bounds.width, screen.bounds.height)
        let shortSidePixels = min(screen.nativeBounds.width, screen.nativeBounds.height)
        let nativeScale = shortSidePoints > 0 ? Double(shortSidePixels / shortSidePoints) : Double(screen.nativeScale)
        guard nativeScale > 0 else { return fallbackPointsPerMillimetre }

        let ppi = pixelsPerInch(forModel: modelIdentifier, screenPixels: screen.nativeBounds.size)
            ?? guessedPixelsPerInch(isPad: isPad, nativeScale: nativeScale, pointSize: screen.bounds.size)
        return ppi / nativeScale / 25.4
    }

    /// The app's frontmost window scene, whose screen is the one the app is showing on.
    /// UIScreen.main is deprecated, and on a device with two screens it can be the wrong one.
    @MainActor private static var currentWindowScene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive }
            ?? scenes.first { $0.activationState == .foregroundInactive }
            ?? scenes.first
    }

    /// The best guess for a model missing from the table, such as one newer than this app.
    /// iPhones drawing at 3× have used about 460 ppi since the iPhone 12, and at 2× 326 ppi;
    /// iPads have 264 ppi, except the iPad mini (326 ppi), whose screen is 744 × 1133 points.
    private static func guessedPixelsPerInch(isPad: Bool, nativeScale: Double, pointSize: CGSize) -> Double {
        if isPad {
            let isMiniSize = min(pointSize.width, pointSize.height) == 744 && max(pointSize.width, pointSize.height) == 1133
            return isMiniSize ? 326 : 264
        }
        return nativeScale >= 2.9 ? 460 : 326
    }
    #endif

    /// The hardware model, such as "iPhone17,3". In the simulator the hardware is the Mac, so the
    /// simulated model's identifier is read from the environment instead.
    static var modelIdentifier: String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"], !simulated.isEmpty {
            return simulated
        }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    /// The screen's pixels per inch for an iPhone or iPad model identifier, or nil when the model
    /// isn't known. Covers the iPhone 8 and X through the iPhone 17 family and Air, iPhone Duo, and
    /// every iPad: iPads are 264 ppi apart from the iPad mini at 326.
    ///
    /// `screenPixels` is the size of the screen being shown on (`nativeBounds`), for a model with
    /// more than one screen, each of which can have its own density.
    static func pixelsPerInch(forModel model: String, screenPixels: CGSize = .zero) -> Double? {
        if let screens = multiScreenPixelsPerInch[model] {
            let key = ScreenPixels(screenPixels)
            // A screen the table doesn't know, such as an external display mirrored, takes the first
            return screens.first { $0.screen == key }?.ppi ?? screens.first?.ppi
        }
        if let ppi = iPhonePixelsPerInch[model] { return ppi }
        if model.hasPrefix("iPad") {
            return iPadMiniModels.contains(model) ? 326 : 264
        }
        return nil
    }

    /// Pixels per inch by iPhone model identifier.
    private static let iPhonePixelsPerInch: [String: Double] = [
        // iPhone 8, 8 Plus, X
        "iPhone10,1": 326, "iPhone10,4": 326,
        "iPhone10,2": 401, "iPhone10,5": 401,
        "iPhone10,3": 458, "iPhone10,6": 458,
        // iPhone XS, XS Max, XR
        "iPhone11,2": 458, "iPhone11,4": 458, "iPhone11,6": 458,
        "iPhone11,8": 326,
        // iPhone 11, 11 Pro, 11 Pro Max, SE (2nd generation)
        "iPhone12,1": 326, "iPhone12,3": 458, "iPhone12,5": 458, "iPhone12,8": 326,
        // iPhone 12 mini, 12, 12 Pro, 12 Pro Max
        "iPhone13,1": 476, "iPhone13,2": 460, "iPhone13,3": 460, "iPhone13,4": 458,
        // iPhone 13 Pro, 13 Pro Max, 13 mini, 13, SE (3rd generation), 14, 14 Plus
        "iPhone14,2": 460, "iPhone14,3": 458, "iPhone14,4": 476, "iPhone14,5": 460,
        "iPhone14,6": 326, "iPhone14,7": 460, "iPhone14,8": 458,
        // iPhone 14 Pro, 14 Pro Max, 15, 15 Plus
        "iPhone15,2": 460, "iPhone15,3": 460, "iPhone15,4": 460, "iPhone15,5": 460,
        // iPhone 15 Pro, 15 Pro Max
        "iPhone16,1": 460, "iPhone16,2": 460,
        // iPhone 16 Pro, 16 Pro Max, 16, 16 Plus, 16e
        "iPhone17,1": 460, "iPhone17,2": 460, "iPhone17,3": 460, "iPhone17,4": 460, "iPhone17,5": 460,
        // iPhone 17 Pro, 17 Pro Max, 17, Air
        "iPhone18,1": 460, "iPhone18,2": 460, "iPhone18,3": 460, "iPhone18,4": 460,
    ]

    /// A screen's size in pixels, short side first, so it matches whichever way the device is held.
    private struct ScreenPixels: Equatable {
        var short: Int
        var long: Int

        init(short: Int, long: Int) {
            self.short = short
            self.long = long
        }

        init(_ size: CGSize) {
            short = Int(min(size.width, size.height).rounded())
            long = Int(max(size.width, size.height).rounded())
        }
    }

    /// Pixels per inch for each screen of a model with more than one, by the screen's size in pixels.
    private static let multiScreenPixelsPerInch: [String: [(screen: ScreenPixels, ppi: Double)]] = [
        // iPhone Duo: the outer screen, then the inner one
        "iPhone19,4": [
            (ScreenPixels(short: 1398, long: 2034), 460),
            (ScreenPixels(short: 2007, long: 2853), 460),
        ],
    ]

    /// Every iPad mini with a Retina screen, from the mini 2 to the mini with A17 Pro.
    private static let iPadMiniModels: Set<String> = [
        "iPad4,4", "iPad4,5", "iPad4,6",    // mini 2
        "iPad4,7", "iPad4,8", "iPad4,9",    // mini 3
        "iPad5,1", "iPad5,2",               // mini 4
        "iPad11,1", "iPad11,2",             // mini 5
        "iPad14,1", "iPad14,2",             // mini 6
        "iPad16,1", "iPad16,2",             // mini (A17 Pro)
    ]
}
