import CryptoKit
import Foundation
import CoreGraphics
import MultipeerConnectivity
import Observation
import Synchronization

// MARK: - Devices and Layout

/// One device taking part in a joined banner, as the devices tell each other about themselves.
nonisolated struct BannerDevice: Codable, Hashable, Identifiable, Sendable {
    /// Made fresh per banner session. The device's name can't be used, as two devices can share one.
    var id: String
    /// What people call the device, such as "Andy's iPhone", shown when ordering the row.
    var name: String
    /// The full-screen (or window) size in points, updated when the device turns or the window
    /// is resized.
    var screenPoints: CGSize
    /// How many points make up a millimetre on this screen, from `DeviceScreen`.
    var pointsPerMillimetre: Double

    /// The screen's real-world size, which is what lines the devices up: letters are drawn the same
    /// number of millimetres tall on every screen, however dense its pixels.
    var sizeInMillimetres: CGSize {
        guard pointsPerMillimetre > 0 else { return .zero }
        return CGSize(width: screenPoints.width / pointsPerMillimetre,
                      height: screenPoints.height / pointsPerMillimetre)
    }
}

/// Where one device's screen sits on the virtual canvas, all in millimetres.
///
/// The banner is drawn on one long canvas as wide as all the screens side by side; each device
/// shows only its own slice of it. The canvas is as tall as the shortest screen, so the text fits
/// on every device; a taller screen shows the canvas centred, with empty space above and below.
nonisolated struct BannerSlice: Hashable, Sendable {
    /// The whole virtual canvas: as wide as every screen plus the gaps between them, as tall as
    /// the shortest screen.
    var canvasSize: CGSize
    /// This screen's top-left corner on the canvas. y is negative when the screen is taller than
    /// the canvas, as the canvas is centred vertically on it.
    var origin: CGPoint
    /// This device's screen.
    var screenSize: CGSize
    /// The position from the left, starting at 0.
    var index: Int
    /// How many devices are in the row.
    var count: Int

    /// The slices of every device in `devices`, in the same left-to-right order.
    ///
    /// `gap` is empty canvas left between neighbouring screens, standing in for their bezels and
    /// the space between them, so text passing from one screen to the next seems to go behind.
    /// A device that hasn't reported its screen size yet takes no room and doesn't limit the height.
    static func layout(of devices: [BannerDevice], gap: Double) -> [BannerSlice] {
        let sizes = devices.map(\.sizeInMillimetres)
        let gap = max(0, gap)
        let heights = sizes.map(\.height).filter { $0 > 0 }
        let canvasHeight = heights.min() ?? 0
        let canvasWidth = sizes.map(\.width).reduce(0, +) + gap * Double(max(0, sizes.count - 1))
        let canvasSize = CGSize(width: canvasWidth, height: canvasHeight)

        var slices: [BannerSlice] = []
        var x = 0.0
        for (index, size) in sizes.enumerated() {
            let y = size.height > canvasHeight ? -(size.height - canvasHeight) / 2 : 0
            slices.append(BannerSlice(canvasSize: canvasSize, origin: CGPoint(x: x, y: y),
                                      screenSize: size, index: index, count: sizes.count))
            x += size.width + gap
        }
        return slices
    }
}

// MARK: - Messages

/// Everything the devices in a banner say to each other. Sent as a binary property list, which
/// carries the scene's bytes as they are, where JSON would make them a third bigger.
nonisolated enum BannerMessage: Codable, Sendable {
    /// Host to a member that has just connected: the host's 32-byte random nonce and, for a
    /// password-protected banner, its 32-byte CPace255 public point.
    case challenge(nonce: Data, pakePoint: Data?)
    /// Member to host, in answer: the member's 32-byte random nonce (committed to in its join
    /// request) and, for a password-protected banner, its 32-byte CPace255 public point and
    /// key-confirmation MAC.
    case reveal(nonce: Data, pakePoint: Data?, proof: Data?)
    /// Host to member: the host let this device in, carrying the host's real display name and,
    /// for a password-protected banner, the host's CPace255 key-confirmation MAC.
    case welcome(hostName: String, proof: Data?)
    /// Host to member: the host's owner said no.
    case denied
    /// Host to member: the password was wrong.
    case wrongPassword
    /// Host to member: the host's owner turned this device away for a few minutes.
    case deniedForNow
    /// Host to member: after too many failed attempts, the host isn't letting new devices in for now.
    case declining
    /// Member to host: this is me (sent only after authentication succeeds, and again when screen size changes).
    case hello(BannerDevice)
    /// Host to members: the row from left to right and the shared settings.
    case devices([BannerDevice], showsNumbers: Bool, gap: Double)
    /// Host to members: the renderer's current scene, opaque to the session, or nil when the host
    /// has no text, so the members' screens go blank too.
    case scene(Data?)
    /// Member to host, for clock sync: the member's clock when it sent this.
    case ping(id: UInt32, memberSent: Double)
    /// Host to member: the ping's details sent back, with the host's clock when it got the ping.
    case pong(id: UInt32, memberSent: Double, hostTime: Double)
    /// Host to members: the host ended the banner. Lets members tell that apart from a lost connection.
    case goodbye

    func encoded() -> Data? {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try? encoder.encode(self)
    }

    static func decoded(from data: Data) -> BannerMessage? {
        try? PropertyListDecoder().decode(BannerMessage.self, from: data)
    }
}

/// A member's initial request to join, sealed into its invitation after its public key.
/// Screen dimensions are never included here and are only sent in `.hello` after authentication.
/// In Join Code mode (user-initiated tap on a chosen host), `displayName` carries this device's
/// name so the host can tell multiple devices apart; in Password mode (automatic tag match),
/// `displayName` stays generic until CPace255 succeeds.
nonisolated private struct BannerJoinRequest: Codable, Sendable {
    /// Fresh per-join UUID, bound to this peer for the duration of the banner.
    var id: String
    /// Device name shown in the host's Join Code prompt (or generic kind in Password mode).
    var displayName: String
    /// 32-byte `BannerCrypto.commitment(to:)` of the member's random nonce.
    var commitment: Data

    func encoded() -> Data? {
        try? PropertyListEncoder().encode(self)
    }

    static func decoded(from data: Data) -> BannerJoinRequest? {
        try? PropertyListDecoder().decode(BannerJoinRequest.self, from: data)
    }
}

// MARK: - Session

/// Joins nearby iPhones, iPads and Macs into one long banner.
///
/// One device hosts: it advertises itself, isolates each incoming peer into its own dedicated
/// `MCSession` (star topology, so denied or timed-out peers are forcibly disconnected without
/// disturbing admitted members or sharing mesh state), keeps the left-to-right order of the row,
/// and sends out the scene to draw. The others browse, authenticate via a 6-digit commit-reveal
/// join code or CPace255 PAKE password, and then mirror the host's row, scene, and clock.
///
/// Uses MultipeerConnectivity, which finds devices over Wi-Fi, peer-to-peer Wi-Fi and Bluetooth
/// without needing them on the same network. Its callbacks arrive on background queues, so each
/// delegate method is nonisolated and hands its work to the main actor, where all state lives.
@MainActor
@Observable
final class BannerSession: NSObject {
    /// The one session of the app. With `-bannerAutoHost` or `-bannerAutoJoin` among the launch
    /// arguments of a debug build, it starts hosting or joining by itself, for testing without UI.
    static let shared: BannerSession = {
        let session = BannerSession()
        #if DEBUG
        session.startFromLaunchArguments()
        #endif
        return session
    }()

    nonisolated enum Role: Equatable, Sendable {
        case idle
        case hosting
        case browsing
        case joined(hostName: String)
    }

    /// A device found nearby that is hosting a banner.
    nonisolated struct NearbyHost: Identifiable, Hashable, Sendable {
        /// Local unique id bound to the advertising `MCPeerID`, so a spoofed advert copying
        /// another host's `advertID` can never overwrite or erase the real host.
        let id: UUID
        /// The per-session id in the host's advert, also used as the CPace255 salt/sid.
        let advertID: String
        /// The name in its advert ("Mac · KX" in Join Code mode; generic kind in Password mode).
        let name: String
        /// Joined with a password (CPace255) rather than by checking a code.
        let needsPassword: Bool
        /// Salted 16-byte banner name tag (Password mode only).
        let nameTag: Data?
    }

    /// Host: a device asking to join, waiting for the host's owner to let it in or not.
    nonisolated struct JoinRequest: Identifiable, Hashable, Sendable {
        /// The device's per-session id.
        let id: String
        let name: String
        /// The code the device asking shows too, such as "042 917".
        let code: String
    }

    /// Member: how far joining a host has got.
    nonisolated enum JoinStatus: Equatable, Sendable {
        /// Preparing cryptographic keys or connecting to the host.
        case connecting(hostName: String)
        /// Connected; waiting for the host's owner to check the code and let this device in.
        case waitingForApproval(hostName: String, code: String)
        /// Connected to a banner with a password; waiting for mutual CPace255 verification.
        case checkingPassword(hostName: String)
    }

    private(set) var role: Role = .idle
    /// The hosts found nearby, while browsing.
    private(set) var nearbyHosts: [NearbyHost] = []
    /// The row from left to right, this device included. The host keeps it; members mirror it.
    private(set) var devices: [BannerDevice] = []
    /// This device, as it's described to the others.
    private(set) var localDevice: BannerDevice
    /// A short message for the user when something went wrong, such as "Couldn't join Mac · KX."
    private(set) var lastError: String?

    /// Forgets the last error, for when the person has changed what caused it.
    func clearError() {
        lastError = nil
    }

    /// Host: devices asking to join, oldest first, each to be let in with `allow` or turned away
    /// with `deny`.
    private(set) var joinRequests: [JoinRequest] = []
    /// Host: the name shown for this banner ("Mac · KX" in Join Code mode, or the chosen banner name).
    private(set) var advertisedName = ""
    /// Member: while joining, how far it has got.
    private(set) var joinStatus: JoinStatus?
    /// Host: true when devices join with the banner's password, without being asked about.
    private(set) var usesPassword = false
    /// Browsing with a name and password: the banner being looked for, matched via its salted tag.
    private(set) var searchName: String?
    /// Host: after too many wrong passwords or rejected/stalled requests, every new device asking
    /// to join is rejected before connecting until this time.
    private(set) var declinesUntil: Date?

    /// Host: when on, all new join requests are rejected immediately while admitted devices stay.
    /// Kept permanently in UserDefaults until switched off.
    var pausesNewDevices: Bool {
        didSet {
            guard pausesNewDevices != oldValue else { return }
            UserDefaults.standard.set(pausesNewDevices, forKey: Self.pausesNewDevicesKey)
            if pausesNewDevices {
                if role == .hosting {
                    for peer in Array(pendingMembers.keys) {
                        send(.declining, to: [peer], reliably: true)
                        forget(peer, afterFlush: true)
                    }
                }
            } else if declinesUntil != nil {
                stopDeclining()
            }
        }
    }

    /// While true, every device shows its big position number, to help put them in order.
    /// Set by the host and sent to everyone.
    var showsNumbers = false {
        didSet {
            if role == .hosting, showsNumbers != oldValue { broadcastDevices() }
        }
    }

    /// Empty space left between neighbouring screens, in millimetres (0 to 30), so letters seem to
    /// pass behind the bezels. Set by the host and sent to everyone.
    var gapMillimetres = 0.0 {
        didSet {
            let clamped = min(max(gapMillimetres, 0), 30)
            if clamped != gapMillimetres { gapMillimetres = clamped; return }
            if role == .hosting, gapMillimetres != oldValue { broadcastDevices() }
        }
    }

    /// Members: the latest scene received from the host (nil until the first one arrives).
    /// Host: what it last published.
    private(set) var scene: Data?

    /// True while there's a banner to show: hosting with at least one member, or joined to a host.
    var isActive: Bool {
        switch role {
        case .hosting: return devices.count > 1
        case .joined: return true
        case .idle, .browsing: return false
        }
    }

    /// This device's slice of the canvas, or nil when not in a banner (or hosting alone).
    var localSlice: BannerSlice? {
        guard isActive, let index = devices.firstIndex(where: { $0.id == localDevice.id }) else { return nil }
        return BannerSlice.layout(of: devices, gap: gapMillimetres)[index]
    }

    // MARK: Connection state

    /// Made once per launch and reused, as MultipeerConnectivity advises: a new peer ID each time
    /// would look like a new device to the others. Anyone nearby can read it, so it's only the
    /// kind of device ("Mac", "iPhone"), not the owner's name for it.
    @ObservationIgnored private lazy var peerID = MCPeerID(displayName: DeviceScreen.kindName)
    /// Host: one dedicated `MCSession` per connected or pending peer (star topology), so any
    /// denied, banned, or timed-out peer can be disconnected immediately without affecting others.
    @ObservationIgnored private var peerSessions: [MCPeerID: MCSession] = [:]
    /// Member: the single `MCSession` used while joining or joined to `hostPeer`.
    @ObservationIgnored private var memberSession: MCSession?
    @ObservationIgnored private var advertiser: MCNearbyServiceAdvertiser?
    @ObservationIgnored private var browser: MCNearbyServiceBrowser?

    /// Browsing: local UUID ↔ advertising `MCPeerID`, preventing advert-ID collisions/hijacking.
    @ObservationIgnored private var hostPeers: [UUID: MCPeerID] = [:]
    @ObservationIgnored private var peerToHostID: [MCPeerID: UUID] = [:]
    /// Browsing: each nearby host's validated 32-byte public key, keyed by its local UUID.
    @ObservationIgnored private var hostKeys: [UUID: Data] = [:]
    /// Browsing (Password mode): host public keys that already failed auth this browse session,
    /// so a spoofed host can't trap `joinSearchedHost()` or `Try Again` in a loop.
    @ObservationIgnored private var failedHostKeys: Set<Data> = []

    /// Member: the host being joined or joined to.
    @ObservationIgnored private var hostPeer: MCPeerID?
    @ObservationIgnored private var hostName = ""
    /// Member: whether the host said goodbye, so its disconnecting isn't reported as a lost connection.
    @ObservationIgnored private var hostSaidGoodbye = false

    /// Host: the per-session device id behind each admitted member. Only these are sent the banner.
    @ObservationIgnored private var memberDevices: [MCPeerID: String] = [:]
    /// Host: a device that asked to join and is still completing the handshake / awaiting approval.
    private struct PendingMember {
        var deviceID: String
        var displayName: String
        var memberKey: Data
        var commitment: Data
        var hostNonce = BannerCrypto.randomNonce()
        /// Password mode: host's ephemeral CPace255 scalar and public point for this peer.
        var hostCpaceKey: BannerCrypto.KeyPair?
        var hostCpacePoint: Data?
        /// The member's 32-byte random nonce, once revealed.
        var memberNonce: Data?
        /// Worked out once the member has revealed its random nonce (Join Code mode).
        var code: String?
        /// Automatic eviction timer so stalled/unanswered pending peers cannot exhaust slots.
        var timeoutTask: Task<Void, Never>?
    }
    @ObservationIgnored private var pendingMembers: [MCPeerID: PendingMember] = [:]
    /// Host: the public keys of requests accepted under the current `keyPair`, bounded to prevent
    /// unbounded memory growth; hitting the cap rotates `keyPair` and clears this set.
    @ObservationIgnored private var seenMemberKeys: Set<Data> = []
    /// Host: the per-session advert id and precomputed CPace255 generator (Password mode).
    @ObservationIgnored private var hostAdvertID = ""
    @ObservationIgnored private var hostNameTag: Data?
    @ObservationIgnored private var cpaceGenerator: Data?
    /// Host: wrong passwords in a row. After `maxWrongPasswords`, new devices are rejected for
    /// `declineMinutes` minutes.
    @ObservationIgnored private var wrongPasswords = 0
    /// Host: timestamps of recent denied/invalid/timed-out join requests (rolling 60s window),
    /// defeating UUID/`MCPeerID` rotation spam against `Decline for 5 Minutes`.
    @ObservationIgnored private var recentRejections: [Date] = []
    @ObservationIgnored private var declineTask: Task<Void, Never>?
    /// Host: devices turned away for a few minutes, by device id and by peer, until when.
    @ObservationIgnored private var declinedDevices: [String: Date] = [:]
    @ObservationIgnored private var declinedPeers: [MCPeerID: Date] = [:]

    // MARK: Encryption (see BannerCrypto)

    /// Monotonic generation bumped on every `tearDown()`, invalidating in-flight async key prep.
    @ObservationIgnored private var sessionGeneration: UInt64 = 0
    /// Monotonic generation bumped on every join start/cancel, invalidating in-flight join key prep.
    @ObservationIgnored private var joinGeneration: UInt64 = 0
    @ObservationIgnored private var keyPrepTask: Task<Void, Never>?

    /// This device's outer X25519 key pair, rotated on every host start, join attempt, or key cap.
    @ObservationIgnored private var keyPair = BannerCrypto.KeyPair()
    private var publicKey: Data { keyPair.publicKey.rawRepresentation }

    /// Member: handshake values for the host currently being joined.
    @ObservationIgnored private var joiningHostKey: Data?
    @ObservationIgnored private var memberNonce: Data?
    @ObservationIgnored private var joiningHostNonce: Data?
    @ObservationIgnored private var joiningCpaceGenerator: Data?
    @ObservationIgnored private var expectedHostProof: Data?
    /// Browsing with a name and password: kept in memory only while actively searching; wiped on
    /// join completion, error, or stop.
    @ObservationIgnored private var searchPassword: String?
    @ObservationIgnored private var searchFailed = false

    /// Per-session link entry locked for access from MultipeerConnectivity's receive queue.
    /// `MCPeerID` is immutable and only touched inside `linkTable`'s mutex.
    nonisolated private struct LinkEntry: @unchecked Sendable {
        var peer: MCPeerID
        var link: BannerCrypto.Link
    }
    nonisolated private struct LinkTable: Sendable {
        var entries: [ObjectIdentifier: LinkEntry] = [:]
    }
    nonisolated private let linkTable = Mutex(LinkTable())

    /// Debug: join the first host found, for `-bannerAutoJoin`, and let everyone in, for
    /// `-bannerAutoHost`.
    @ObservationIgnored private var joinsFirstHost = false
    @ObservationIgnored private var allowsEveryone = false
    @ObservationIgnored private var debugPassword: String?

    // MARK: Scene sending

    /// The host sends the scene at most this often; anything published in between waits, and only
    /// the latest is sent.
    private static let sceneInterval = 1.0 / 15
    @ObservationIgnored private var lastSceneSend = Date.distantPast
    @ObservationIgnored private var sceneSendTask: Task<Void, Never>?

    // MARK: Clock sync

    /// Member: what to add to this device's clock to get the host's, in seconds.
    /// Ignored by observation, as it changes slightly with every ping and views redraw every frame anyway.
    @ObservationIgnored private var clockOffset: Double?
    /// Member: the latest measurements, newest last; the one with the shortest round trip wins.
    @ObservationIgnored private var clockSamples: [(roundTrip: Double, offset: Double)] = []
    @ObservationIgnored private var pingTask: Task<Void, Never>?
    @ObservationIgnored private var nextPingID: UInt32 = 0

    private static let maxClockSamples = 16
    /// The most the clock offset moves in one update, so text doesn't visibly jump...
    private static let maxClockSlew = 0.002
    /// ...unless the new measurement is this far off, when it's clearly a real change.
    private static let clockJumpThreshold = 0.05

    /// UserDefaults key for this device's optional custom Join Devices name (especially useful on
    /// iPhone and iPad, where iOS hides the owner-assigned device name from apps).
    nonisolated static let customDeviceNameKey = "bannerDeviceName"
    /// UserDefaults key for the permanent "Pause New Devices" setting.
    nonisolated static let pausesNewDevicesKey = "bannerPausesNewDevices"
    /// MultipeerConnectivity's name for the service: "tfs-banner", declared in Info.plist as
    /// `_tfs-banner._tcp` and `_tfs-banner._udp`.
    nonisolated static let serviceType = "tfs-banner"
    /// Put in the advert, so a device running an older version can say so rather than fail to join.
    private static let protocolVersion = "4"
    /// A banner's name is kept short, as Settings and alerts display it.
    static let maxBannerNameLength = 30
    /// Maximum members allowed in one banner.
    private static let maxMembers = 7
    /// Maximum seen member keys kept per host key pair before rotating `keyPair`.
    private static let maxSeenMemberKeys = 512
    /// How long a pending peer has to connect and reveal its nonce before automatic eviction.
    private static let revealTimeoutSeconds: Double = 15
    /// How long an unanswered Join Code request waits for host approval before automatic eviction.
    private static let approvalTimeoutSeconds: Double = 90
    /// How long a device is turned away for by the host's owner, or new devices after bursts/wrong passwords.
    static let declineMinutes = 5
    private static let maxWrongPasswords = 5
    private static let maxBurstRejections = 5
    private static let burstWindowSeconds: TimeInterval = 60

    private override init() {
        pausesNewDevices = UserDefaults.standard.bool(forKey: Self.pausesNewDevicesKey)
        let customName = UserDefaults.standard.string(forKey: Self.customDeviceNameKey) ?? ""
        localDevice = BannerDevice(id: UUID().uuidString,
                                   name: Self.effectiveLocalDeviceName(custom: customName),
                                   screenPoints: .zero,
                                   pointsPerMillimetre: DeviceScreen.pointsPerMillimetre)
        super.init()
    }

    /// Resolves the display name for this device: the user's optional custom name when set,
    /// otherwise the system device name ("Andy's MacBook Pro", "iPhone", etc.).
    static func effectiveLocalDeviceName(custom: String) -> String {
        let trimmed = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return sanitizedName(DeviceScreen.deviceName, fallback: DeviceScreen.kindName, maxLength: maxBannerNameLength)
        }
        return sanitizedName(trimmed, fallback: DeviceScreen.deviceName, maxLength: maxBannerNameLength)
    }

    /// Updates this device's display name (and pushes it to the row if currently in a banner).
    func updateLocalDeviceName(_ custom: String) {
        let resolved = Self.effectiveLocalDeviceName(custom: custom)
        guard resolved != localDevice.name else { return }
        localDevice.name = resolved
        if let index = devices.firstIndex(where: { $0.id == localDevice.id }) {
            devices[index] = localDevice
        }
        switch role {
        case .hosting:
            broadcastDevices()
        case .joined:
            if let hostPeer { send(.hello(localDevice), to: [hostPeer], reliably: true) }
        case .idle, .browsing:
            break
        }
    }

    // MARK: - Starting and Leaving

    /// Starts a banner with this device as its host, at the left end of the row.
    ///
    /// With a `password`, nearby devices match the banner via a salted tag of `name` (never
    /// broadcasting `name` in plaintext) and authenticate via CPace255 PAKE. Without one, each
    /// device asking shows a 6-digit join code and the host's owner decides.
    func startHosting(name: String? = nil, password: String? = nil) {
        tearDown()
        lastError = nil

        let trimmedName = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let password {
            guard !trimmedName.isEmpty else {
                lastError = "Enter a banner name."
                return
            }
            guard password.count >= BannerCrypto.minPasswordLength else {
                lastError = "Use a password of at least \(BannerCrypto.minPasswordLength) characters."
                return
            }
        }

        // Rotate per-session device id so sessions aren't linkable across restarts
        localDevice.id = UUID().uuidString
        role = .hosting
        devices = [localDevice]
        keyPair = BannerCrypto.KeyPair()

        let advertID = UUID().uuidString
        hostAdvertID = advertID

        if let password {
            usesPassword = true
            let safeName = Self.sanitizedName(trimmedName, fallback: DeviceScreen.kindName, maxLength: Self.maxBannerNameLength)
            advertisedName = safeName
            hostNameTag = BannerCrypto.bannerNameTag(name: safeName, advertID: advertID)
            let gen = sessionGeneration
            // Derive the CPace255 generator off the main actor so PBKDF2 never stalls the UI
            keyPrepTask = Task { [weak self] in
                let generator = await Task.detached(priority: .userInitiated) {
                    BannerCrypto.cpaceGenerator(password: password, advertID: advertID)
                }.value
                guard !Task.isCancelled, let self, self.sessionGeneration == gen, self.role == .hosting else { return }
                guard let generator else {
                    self.tearDown()
                    self.role = .idle
                    self.lastError = "Couldn't start the banner."
                    return
                }
                self.cpaceGenerator = generator
                self.startAdvertising()
            }
        } else {
            usesPassword = false
            hostNameTag = nil
            cpaceGenerator = nil
            advertisedName = "\(DeviceScreen.kindName) · \(Self.randomTag())"
            startAdvertising()
        }
    }

    /// Starts (or restarts after key rotation) the Bonjour advertiser for the current host session.
    private func startAdvertising() {
        advertiser?.stopAdvertisingPeer()
        var info: [String: String] = [
            "id": hostAdvertID,
            "key": publicKey.base64EncodedString(),
            "v": Self.protocolVersion,
            "auth": usesPassword ? "password" : "code",
        ]
        if let hostNameTag {
            // Password mode: publish only a salted match tag, not the plaintext banner name
            info["nameTag"] = hostNameTag.base64EncodedString()
        } else {
            info["name"] = advertisedName
        }
        let advertiser = MCNearbyServiceAdvertiser(peer: peerID, discoveryInfo: info, serviceType: Self.serviceType)
        advertiser.delegate = self
        advertiser.startAdvertisingPeer()
        self.advertiser = advertiser
    }

    /// Looks for nearby hosts, listed in `nearbyHosts`, so the user can pick one to `join`. With a
    /// `name` and `password`, it looks for the banner whose salted tag matches `name` and
    /// authenticates via CPace255 PAKE.
    func startBrowsing(name: String? = nil, password: String? = nil) {
        tearDown()
        lastError = nil

        let trimmedName = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty || password != nil {
            guard !trimmedName.isEmpty else {
                lastError = "Enter the banner name."
                return
            }
            guard let password, password.count >= BannerCrypto.minPasswordLength else {
                lastError = "Enter a password of at least \(BannerCrypto.minPasswordLength) characters."
                return
            }
            searchName = trimmedName
            searchPassword = password
        }

        role = .browsing
        keyPair = BannerCrypto.KeyPair()
        replaceMemberSession()

        let browser = MCNearbyServiceBrowser(peer: peerID, serviceType: Self.serviceType)
        browser.delegate = self
        browser.startBrowsingForPeers()
        self.browser = browser
    }

    /// Asks a nearby host to let this device join. Once connected, either both devices show the
    /// same 6-digit join code (`joinStatus`) and the host's owner decides, or CPace255 PAKE
    /// mutually verifies the password. Only after authentication does this device send its real
    /// device name and screen metrics.
    func join(_ host: NearbyHost, password: String? = nil, displayName: String? = nil) {
        guard role == .browsing, let peer = hostPeers[host.id] else { return }
        if hostPeer != nil || joinStatus != nil {
            abandonJoin(error: nil)
        }
        let targetName = Self.sanitizedName(displayName ?? host.name, fallback: "Banner", maxLength: Self.maxBannerNameLength)
        guard let hostKey = hostKeys[host.id], hostKey.count == BannerCrypto.publicKeyLength else {
            lastError = "Couldn't join \(targetName). Update TextFullScreen on every device to the same version."
            return
        }
        if host.needsPassword {
            guard let password, password.count >= BannerCrypto.minPasswordLength else {
                lastError = "Enter a password of at least \(BannerCrypto.minPasswordLength) characters."
                return
            }
            lastError = nil
            hostName = targetName
            joinStatus = .connecting(hostName: targetName)
            joinGeneration &+= 1
            let expectedJoinGen = joinGeneration
            let expectedSessionGen = sessionGeneration
            // Compute the CPace255 generator off the main actor so PBKDF2 never stalls the UI
            keyPrepTask?.cancel()
            keyPrepTask = Task { [weak self] in
                let generator = await Task.detached(priority: .userInitiated) {
                    BannerCrypto.cpaceGenerator(password: password, advertID: host.advertID)
                }.value
                guard !Task.isCancelled, let self,
                      self.sessionGeneration == expectedSessionGen,
                      self.joinGeneration == expectedJoinGen,
                      self.role == .browsing else { return }
                guard let generator else {
                    self.abandonJoin(error: "Couldn't join \(targetName).")
                    return
                }
                self.sendJoinInvitation(to: host, peer: peer, hostKey: hostKey, targetName: targetName, cpaceGenerator: generator)
            }
        } else {
            sendJoinInvitation(to: host, peer: peer, hostKey: hostKey, targetName: targetName, cpaceGenerator: nil)
        }
    }

    private func sendJoinInvitation(to host: NearbyHost, peer: MCPeerID, hostKey: Data, targetName: String, cpaceGenerator: Data?) {
        guard role == .browsing, let session = memberSession else { return }
        // Fresh ephemeral key pair and per-session device id on every join attempt
        keyPair = BannerCrypto.KeyPair()
        localDevice.id = UUID().uuidString
        let nonce = BannerCrypto.randomNonce()
        guard let commitment = BannerCrypto.commitment(to: nonce),
              let keys = BannerCrypto.keys(mine: keyPair, theirs: hostKey, hostKey: hostKey, memberKey: publicKey),
              // In Join Code mode (explicit user tap), include our display name so the host can
              // tell devices apart; in Password mode (automatic match), keep it generic until
              // CPace255 proves the host knows the password
              let request = BannerJoinRequest(
                  id: localDevice.id,
                  displayName: cpaceGenerator == nil ? localDevice.name : DeviceScreen.kindName,
                  commitment: commitment
              ).encoded() else {
            abandonJoin(error: "Couldn't join \(targetName). Update TextFullScreen on every device to the same version.")
            return
        }
        var link = BannerCrypto.Link(keys: keys, isHost: false)
        guard let sealed = link.seal(request, on: .join) else {
            abandonJoin(error: "Couldn't join \(targetName).")
            return
        }
        let sessionID = ObjectIdentifier(session)
        linkTable.withLock { $0.entries[sessionID] = LinkEntry(peer: peer, link: link) }

        lastError = nil
        hostPeer = peer
        hostName = targetName
        hostSaidGoodbye = false
        joiningHostKey = hostKey
        memberNonce = nonce
        joiningHostNonce = nil
        joiningCpaceGenerator = cpaceGenerator
        expectedHostProof = nil
        joinStatus = .connecting(hostName: targetName)
        browser?.invitePeer(peer, to: session, withContext: publicKey + sealed, timeout: 20)
    }

    /// Member: stops joining the host asked, and goes on looking.
    func cancelJoin() {
        guard role == .browsing, hostPeer != nil || joinStatus != nil else { return }
        searchFailed = searchName != nil
        if searchFailed { searchPassword = nil }
        abandonJoin(error: nil)
    }

    /// Browsing with a name and password: tries joining that banner again, after it failed.
    func tryAgain(password: String? = nil) {
        guard role == .browsing, searchName != nil else { return }
        if let password, !password.isEmpty {
            guard password.count >= BannerCrypto.minPasswordLength else {
                lastError = "Enter a password of at least \(BannerCrypto.minPasswordLength) characters."
                return
            }
            searchPassword = password
        }
        guard searchPassword != nil else { return }
        lastError = nil
        searchFailed = false
        failedHostKeys = []
        joinSearchedHost()
    }

    /// Browsing with a name and password: joins the next unfailed banner whose salted tag matches
    /// `searchName`.
    private func joinSearchedHost() {
        guard role == .browsing, hostPeer == nil, joinStatus == nil, !searchFailed,
              let searchName, let searchPassword else { return }
        guard let host = nearbyHosts.first(where: { host in
            guard host.needsPassword,
                  let tag = host.nameTag,
                  let key = hostKeys[host.id],
                  !failedHostKeys.contains(key) else { return false }
            return BannerCrypto.bannerNameMatches(tag: tag, name: searchName, advertID: host.advertID)
        }) else { return }
        join(host, password: searchPassword, displayName: searchName)
    }

    /// The host ends the banner for everyone; a member leaves it. Either way this device goes back
    /// to `.idle`.
    func leave() {
        if role == .hosting {
            let peers = Array(memberDevices.keys) + Array(pendingMembers.keys)
            if !peers.isEmpty {
                // Say goodbye first, and give it a moment to go out before hanging up
                send(.goodbye, to: peers, reliably: true)
                let closingSessions = Array(peerSessions.values)
                peerSessions = [:]
                Task {
                    try? await Task.sleep(for: .milliseconds(500))
                    for session in closingSessions { session.disconnect() }
                }
            }
        }
        tearDown()
        role = .idle
    }

    // MARK: - Host Controls

    /// Host: lets a device asking to join into the row, at the right end.
    func allow(_ request: JoinRequest) {
        guard role == .hosting,
              let peer = pendingMembers.first(where: { $0.value.deviceID == request.id && $0.value.code != nil })?.key else { return }
        admit(peer, proof: nil)
    }

    /// Host: turns away a device asking to join. It's sent nothing more and disconnected.
    func deny(_ request: JoinRequest) {
        guard role == .hosting,
              let peer = pendingMembers.first(where: { $0.value.deviceID == request.id })?.key else { return }
        send(.denied, to: [peer], reliably: true)
        forget(peer, afterFlush: true)
        recordHostRejection()
    }

    /// Host: turns away a device asking to join, and rejects future invites from it for
    /// `declineMinutes` minutes before they even connect.
    func declineForMinutes(_ request: JoinRequest) {
        guard role == .hosting,
              let peer = pendingMembers.first(where: { $0.value.deviceID == request.id })?.key else { return }
        let until = Date().addingTimeInterval(Double(Self.declineMinutes) * 60)
        declinedDevices[request.id] = until
        declinedPeers[peer] = until
        send(.deniedForNow, to: [peer], reliably: true)
        forget(peer, afterFlush: true)
        recordHostRejection()
    }

    /// Host: whether a device asking to join was turned away a few minutes ago.
    private func isDeclined(_ peer: MCPeerID, deviceID: String) -> Bool {
        let now = Date()
        declinedDevices = declinedDevices.filter { $0.value > now }
        declinedPeers = declinedPeers.filter { $0.value > now }
        return declinedDevices[deviceID] != nil || declinedPeers[peer] != nil
    }

    /// Host: tracks denied/invalid/timed-out attempts in a 60-second window so rotating UUIDs or
    /// `MCPeerID`s cannot spam the host with alerts.
    private func recordHostRejection() {
        guard role == .hosting, !isDeclining else { return }
        let now = Date()
        let cutoff = now.addingTimeInterval(-Self.burstWindowSeconds)
        recentRejections.removeAll { $0 < cutoff }
        recentRejections.append(now)
        if recentRejections.count >= Self.maxBurstRejections {
            declineNewDevices()
        }
    }

    /// Host: turns away every device asking to join now or in the next `declineMinutes` minutes.
    /// Devices already in the banner stay.
    private func declineNewDevices() {
        guard role == .hosting else { return }
        let until = Date().addingTimeInterval(Double(Self.declineMinutes) * 60)
        declinesUntil = until
        recentRejections = []
        for peer in Array(pendingMembers.keys) {
            send(.declining, to: [peer], reliably: true)
            forget(peer, afterFlush: true)
        }
        declineTask?.cancel()
        declineTask = Task { [weak self] in
            let delay = max(0, until.timeIntervalSinceNow)
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.declinesUntil == until else { return }
            self.declinesUntil = nil
            self.wrongPasswords = 0
            self.recentRejections = []
        }
    }

    /// Host: lets devices ask to join again.
    func stopDeclining() {
        declineTask?.cancel()
        declineTask = nil
        declinesUntil = nil
        wrongPasswords = 0
        recentRejections = []
    }

    private var isDeclining: Bool {
        pausesNewDevices || (declinesUntil.map { $0 > Date() } ?? false)
    }

    /// Host: puts a device that asked to join into the row, at the right end, and sends it the banner.
    private func admit(_ peer: MCPeerID, proof: Data?) {
        guard let pending = pendingMembers.removeValue(forKey: peer),
              let peerSession = peerSessions[peer] else { return }
        pending.timeoutTask?.cancel()
        let sessionID = ObjectIdentifier(peerSession)
        linkTable.withLock { $0.entries[sessionID]?.link.isAdmitted = true }
        memberDevices[peer] = pending.deviceID
        let placeholder = BannerDevice(id: pending.deviceID, name: pending.displayName,
                                       screenPoints: .zero, pointsPerMillimetre: 0)
        upsert(placeholder)
        refreshJoinRequests()
        send(.welcome(hostName: Self.sanitizedName(localDevice.name, fallback: DeviceScreen.kindName), proof: proof),
             to: [peer], reliably: true)
        broadcastDevices()
        sendScene(to: [peer])
    }

    /// Host: schedules an eviction timer for a pending peer so silent or unanswered invites never
    /// consume slots indefinitely.
    private func schedulePendingTimeout(for peer: MCPeerID, seconds: Double, countsAsAbuse: Bool) {
        pendingMembers[peer]?.timeoutTask?.cancel()
        let gen = sessionGeneration
        pendingMembers[peer]?.timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self,
                  self.sessionGeneration == gen,
                  self.role == .hosting,
                  self.pendingMembers[peer] != nil else { return }
            self.forget(peer, afterFlush: false)
            if countsAsAbuse { self.recordHostRejection() }
        }
    }

    /// Host: moves devices in the row, as from a list's onMove, and tells everyone the new order.
    func moveDevice(fromOffsets source: IndexSet, toOffset destination: Int) {
        guard role == .hosting else { return }
        let valid = IndexSet(source.filter { devices.indices.contains($0) })
        guard !valid.isEmpty else { return }
        let moving = valid.map { devices[$0] }
        var rest = devices.enumerated().filter { !valid.contains($0.offset) }.map(\.element)
        let insertAt = destination - valid.count(in: 0..<min(max(destination, 0), devices.count))
        rest.insert(contentsOf: moving, at: min(max(insertAt, 0), rest.count))
        guard rest != devices else { return }
        devices = rest
        broadcastDevices()
    }

    /// Call whenever this device's screen or window changes size. The density is looked up again
    /// too, as a Mac window may have moved to another display.
    func updateLocalScreen(points: CGSize) {
        var updated = localDevice
        updated.screenPoints = points
        updated.pointsPerMillimetre = DeviceScreen.pointsPerMillimetre
        guard updated != localDevice else { return }
        localDevice = updated
        if let index = devices.firstIndex(where: { $0.id == updated.id }) {
            devices[index] = updated
        }
        switch role {
        case .hosting:
            broadcastDevices()
        case .joined:
            if let hostPeer { send(.hello(updated), to: [hostPeer], reliably: true) }
        case .idle, .browsing:
            break
        }
    }

    // MARK: - Scene and Time

    /// Host: hands over the current scene (opaque data from the renderer), or nil when there's no
    /// text. It's sent to every member now, and to anyone who joins later. Sent at most 15 times a
    /// second; when calls come faster, the latest scene goes out at the next chance.
    func publish(scene: Data?) {
        guard role == .hosting else { return }
        self.scene = scene
        guard sceneSendTask == nil else { return }  // Already waiting to send; it'll take this one
        let wait = Self.sceneInterval - Date().timeIntervalSince(lastSceneSend)
        if wait <= 0 {
            sendScene()
        } else {
            sceneSendTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                guard let self, !Task.isCancelled else { return }
                self.sceneSendTask = nil
                self.sendScene()
            }
        }
    }

    /// The host's clock, in seconds, at this device's `date`. Every device draws moving text from
    /// this, so it moves in step everywhere. The host uses its own clock; members add the offset
    /// measured by clock sync.
    func sharedTime(at date: Date) -> Double {
        let local = date.timeIntervalSinceReferenceDate
        if case .joined = role { return local + (clockOffset ?? 0) }
        return local
    }

    // MARK: - Sending

    /// MultipeerConnectivity's own encryption (DTLS) is off: it kept breaking links between
    /// iPhones, iPads and Macs a moment after they connected ("Bad Record MAC", then the link was
    /// closed), especially with a device on both Wi-Fi and a USB cable. Every message is encrypted
    /// by the app instead (see BannerCrypto). Every device must use the same setting.
    private func makeSession() -> MCSession {
        let session = MCSession(peer: peerID, securityIdentity: nil, encryptionPreference: .none)
        session.delegate = self
        return session
    }

    /// Member: starts a fresh session in place of the current one, hanging up the old one.
    private func replaceMemberSession() {
        let old = memberSession
        if let old {
            let oldID = ObjectIdentifier(old)
            linkTable.withLock { $0.entries[oldID] = nil }
        }
        memberSession = makeSession()
        old?.disconnect()
    }

    private func send(_ message: BannerMessage, to peers: [MCPeerID], reliably: Bool) {
        guard !peers.isEmpty, let data = message.encoded() else { return }
        let channel: BannerCrypto.Channel = reliably ? .reliable : .unreliable
        let mode: MCSessionSendDataMode = reliably ? .reliable : .unreliable

        for peer in peers {
            let targetSession: MCSession? = switch role {
            case .hosting: peerSessions[peer]
            case .browsing, .joined: peer == hostPeer ? memberSession : nil
            case .idle: nil
            }
            guard let targetSession else { continue }
            let sessionID = ObjectIdentifier(targetSession)
            let sealed = linkTable.withLock { table -> Data? in
                guard var entry = table.entries[sessionID], entry.peer == peer else { return nil }
                let out = entry.link.seal(data, on: channel)
                table.entries[sessionID] = entry
                return out
            }
            if let sealed {
                try? targetSession.send(sealed, toPeers: [peer], with: mode)
            }
        }
    }

    /// Host: the members let into the row.
    private var admittedPeers: [MCPeerID] { Array(memberDevices.keys) }

    /// Host: sends the row and shared settings to every member.
    private func broadcastDevices(to peers: [MCPeerID]? = nil) {
        guard role == .hosting else { return }
        send(.devices(devices, showsNumbers: showsNumbers, gap: gapMillimetres),
             to: peers ?? admittedPeers, reliably: true)
    }

    /// Host: sends the latest scene to every member (or just `peers`, for a newcomer).
    private func sendScene(to peers: [MCPeerID]? = nil) {
        guard role == .hosting else { return }
        if peers == nil { lastSceneSend = Date() }
        send(.scene(scene), to: peers ?? admittedPeers, reliably: true)
    }

    // MARK: - Receiving

    private func handle(_ message: BannerMessage, from peer: MCPeerID, receivedAt received: Double) {
        switch message {
        case .challenge(let hostNonce, let hostPakePoint):
            // Member: validate exact 32-byte nonce before computing code or CPace255 confirmation
            guard role == .browsing, peer == hostPeer, case .connecting = joinStatus,
                  let joiningHostKey, let memberNonce else { return }
            guard hostNonce.count == BannerCrypto.nonceLength else {
                handleJoinFailure(error: "Couldn't join \(hostName).", markHostFailed: true)
                return
            }
            joiningHostNonce = hostNonce
            if let generator = joiningCpaceGenerator {
                // Password mode: run CPace255 PAKE and send our public point + confirmation MAC
                let memberScalar = BannerCrypto.KeyPair()
                guard let hostPakePoint, hostPakePoint.count == BannerCrypto.publicKeyLength,
                      let memberPakePoint = BannerCrypto.cpacePublicPoint(scalar: memberScalar, generator: generator),
                      let pakeSecret = BannerCrypto.cpaceSharedSecret(scalar: memberScalar, peerPoint: hostPakePoint),
                      let confirms = BannerCrypto.pakeConfirmations(
                          sharedSecret: pakeSecret,
                          hostKey: joiningHostKey, memberKey: publicKey,
                          hostNonce: hostNonce, memberNonce: memberNonce,
                          hostPoint: hostPakePoint, memberPoint: memberPakePoint) else {
                    handleJoinFailure(error: "Couldn't join \(hostName).", markHostFailed: true)
                    return
                }
                expectedHostProof = confirms.host
                joinStatus = .checkingPassword(hostName: hostName)
                send(.reveal(nonce: memberNonce, pakePoint: memberPakePoint, proof: confirms.member),
                     to: [peer], reliably: true)
            } else {
                // Join Code mode
                guard let code = BannerCrypto.joinCode(hostKey: joiningHostKey, memberKey: publicKey,
                                                       hostNonce: hostNonce, memberNonce: memberNonce) else {
                    abandonJoin(error: "Couldn't join \(hostName).")
                    return
                }
                joinStatus = .waitingForApproval(hostName: hostName, code: code)
                send(.reveal(nonce: memberNonce, pakePoint: nil, proof: nil), to: [peer], reliably: true)
            }

        case .reveal(let memberNonce, let memberPakePoint, let proof):
            // Host: validate 32-byte nonce matches prior commitment
            guard role == .hosting, var pending = pendingMembers[peer], pending.code == nil, pending.memberNonce == nil else { return }
            guard memberNonce.count == BannerCrypto.nonceLength,
                  let expectedCommit = BannerCrypto.commitment(to: memberNonce),
                  BannerCrypto.constantTimeEqual(expectedCommit, pending.commitment) else {
                forget(peer, afterFlush: false)
                recordHostRejection()
                return
            }
            guard !isDeclining else {
                send(.declining, to: [peer], reliably: true)
                forget(peer, afterFlush: true)
                return
            }
            pending.memberNonce = memberNonce

            if usesPassword {
                // Password mode: verify member's CPace255 confirmation MAC
                guard let hostCpaceKey = pending.hostCpaceKey,
                      let hostCpacePoint = pending.hostCpacePoint,
                      let memberPakePoint, memberPakePoint.count == BannerCrypto.publicKeyLength,
                      let proof, proof.count == BannerCrypto.confirmationLength,
                      let pakeSecret = BannerCrypto.cpaceSharedSecret(scalar: hostCpaceKey, peerPoint: memberPakePoint),
                      let confirms = BannerCrypto.pakeConfirmations(
                          sharedSecret: pakeSecret,
                          hostKey: publicKey, memberKey: pending.memberKey,
                          hostNonce: pending.hostNonce, memberNonce: memberNonce,
                          hostPoint: hostCpacePoint, memberPoint: memberPakePoint),
                      BannerCrypto.constantTimeEqual(proof, confirms.member) else {
                    send(.wrongPassword, to: [peer], reliably: true)
                    forget(peer, afterFlush: true)
                    wrongPasswords += 1
                    if wrongPasswords >= Self.maxWrongPasswords { declineNewDevices() }
                    return
                }
                wrongPasswords = 0
                pendingMembers[peer] = pending
                admit(peer, proof: confirms.host)
                return
            }

            // Join Code mode: compute 6-digit code and await host approval (90s timeout)
            guard let code = BannerCrypto.joinCode(hostKey: publicKey, memberKey: pending.memberKey,
                                                   hostNonce: pending.hostNonce, memberNonce: memberNonce) else {
                forget(peer, afterFlush: false)
                return
            }
            pending.code = code
            pendingMembers[peer] = pending
            schedulePendingTimeout(for: peer, seconds: Self.approvalTimeoutSeconds, countsAsAbuse: false)
            refreshJoinRequests()
            if allowsEveryone, let request = joinRequests.first(where: { $0.id == pending.deviceID }) {
                allow(request)
            }

        case .welcome(let realName, let proof):
            guard role == .browsing, peer == hostPeer, joinStatus != nil, !isConnectingStatus else { return }
            if joiningCpaceGenerator != nil {
                // Only a banner knowing the password can produce the matching CPace255 host MAC
                guard let proof, let expectedHostProof,
                      proof.count == BannerCrypto.confirmationLength,
                      BannerCrypto.constantTimeEqual(proof, expectedHostProof) else {
                    handleJoinFailure(error: "\(hostName) couldn't show it knows the password, so this device didn't join.",
                                      markHostFailed: true)
                    return
                }
            }
            let safeHostName = Self.sanitizedName(realName, fallback: hostName)
            hostName = safeHostName
            role = .joined(hostName: safeHostName)
            joinStatus = nil
            // Wipe ephemeral handshake secrets and plaintext password now that we're authenticated
            joiningHostKey = nil
            memberNonce = nil
            joiningHostNonce = nil
            joiningCpaceGenerator = nil
            expectedHostProof = nil
            searchName = nil
            searchPassword = nil
            searchFailed = false
            failedHostKeys = []

            browser?.stopBrowsingForPeers()
            browser = nil
            nearbyHosts = []
            hostPeers = [:]
            peerToHostID = [:]
            hostKeys = [:]
            devices = [localDevice]
            // Now that the host is authenticated, share our real device name and screen metrics
            send(.hello(localDevice), to: [peer], reliably: true)
            startClockSync()

        case .denied:
            guard role == .browsing, peer == hostPeer else { return }
            abandonJoin(error: "\(hostName) didn't let this device join.")

        case .wrongPassword:
            guard role == .browsing, peer == hostPeer else { return }
            handleJoinFailure(error: "Wrong password for \(hostName).", markHostFailed: true)

        case .deniedForNow:
            guard role == .browsing, peer == hostPeer else { return }
            abandonJoin(error: "\(hostName) declined this device. Try again in \(Self.declineMinutes) minutes.")

        case .declining:
            guard role == .browsing, peer == hostPeer else { return }
            handleJoinFailure(error: "\(hostName) isn't letting devices join right now. Try again in a few minutes.",
                              markHostFailed: true)

        case .hello(var device):
            // Host: only from an admitted member, bound to its assigned session id, with sanitized name
            guard role == .hosting, let id = memberDevices[peer], device.id == id else { return }
            guard device.screenPoints.width.isFinite, device.screenPoints.height.isFinite,
                  device.screenPoints.width >= 0, device.screenPoints.height >= 0,
                  device.pointsPerMillimetre.isFinite, device.pointsPerMillimetre >= 0 else { return }
            device.name = Self.sanitizedName(device.name, fallback: "Device")
            upsert(device)
            broadcastDevices()

        case .devices(let list, let showsNumbers, let gap):
            guard case .joined = role, peer == hostPeer else { return }
            devices = list.map { dev in
                var sanitized = dev
                sanitized.name = Self.sanitizedName(dev.name, fallback: "Device")
                return sanitized
            }
            // Not hosting, so setting these doesn't send them anywhere
            self.showsNumbers = showsNumbers
            self.gapMillimetres = gap
            if let mine = devices.first(where: { $0.id == localDevice.id }), mine != localDevice {
                // The host has an older size or placeholder name for this device; send the current one
                send(.hello(localDevice), to: [peer], reliably: true)
            }

        case .scene(let data):
            guard case .joined = role, peer == hostPeer else { return }
            scene = data

        case .pong(_, let memberSent, let hostTime):
            guard case .joined = role, peer == hostPeer else { return }
            addClockSample(memberSent: memberSent, hostTime: hostTime, received: received)

        case .goodbye:
            guard peer == hostPeer else { return }
            if role == .browsing {
                abandonJoin(error: "The banner ended.")
            } else {
                hostSaidGoodbye = true
                endMembership(error: "The banner ended.")
            }

        case .ping:
            break  // Answered straight away on the receiving queue, for an accurate time
        }
    }

    /// Member: handles a failed join attempt; in Password mode, skips any spoofed/failed host and
    /// automatically tries another matching nearby host if one exists.
    private func handleJoinFailure(error: String, markHostFailed: Bool) {
        if markHostFailed, let key = joiningHostKey {
            failedHostKeys.insert(key)
        }
        let hasMoreMatches: Bool = {
            guard searchName != nil, searchPassword != nil, let searchName else { return false }
            return nearbyHosts.contains { host in
                guard host.needsPassword, let tag = host.nameTag, let key = hostKeys[host.id],
                      !failedHostKeys.contains(key) else { return false }
                return BannerCrypto.bannerNameMatches(tag: tag, name: searchName, advertID: host.advertID)
            }
        }()
        if hasMoreMatches {
            abandonJoin(error: nil)
            joinSearchedHost()
        } else {
            abandonJoin(error: error)
        }
    }

    /// Host: puts a member in the row, or updates it if it's there already. Newcomers go on the right.
    private func upsert(_ device: BannerDevice) {
        if let index = devices.firstIndex(where: { $0.id == device.id }) {
            devices[index] = device
        } else {
            devices.append(device)
        }
    }

    /// Host: drops a member or pending peer, removes its crypto link immediately, and disconnects
    /// its dedicated `MCSession` (optionally after a short flush delay for a rejection message).
    private func forget(_ peer: MCPeerID, afterFlush: Bool) {
        let removedSession = peerSessions.removeValue(forKey: peer)
        if let removedSession {
            let sessionID = ObjectIdentifier(removedSession)
            linkTable.withLock { $0.entries[sessionID] = nil }
        }
        if let pending = pendingMembers.removeValue(forKey: peer) {
            pending.timeoutTask?.cancel()
            refreshJoinRequests()
        }
        if let id = memberDevices.removeValue(forKey: peer) {
            devices.removeAll { $0.id == id }
            broadcastDevices()
        }
        if let removedSession {
            if afterFlush {
                Task {
                    try? await Task.sleep(for: .milliseconds(250))
                    removedSession.disconnect()
                }
            } else {
                removedSession.disconnect()
            }
        }
    }

    /// Member: still connecting, before the host has said anything.
    private var isConnectingStatus: Bool {
        if case .connecting = joinStatus { return true }
        return false
    }

    private func refreshJoinRequests() {
        // With a password nobody is asked about: devices are let in or turned away by CPace255
        guard !usesPassword else { joinRequests = []; return }
        let ready = pendingMembers.values.compactMap { pending in
            pending.code.map { JoinRequest(id: pending.deviceID, name: pending.displayName, code: $0) }
        }
        // Keep the order they came in; newcomers go last
        var requests = joinRequests.filter { old in ready.contains { $0.id == old.id } }
        requests += ready.filter { new in !requests.contains { $0.id == new.id } }
        joinRequests = requests
    }

    private func peerChanged(_ peer: MCPeerID, to state: MCSessionState, in session: MCSession) {
        switch role {
        case .hosting:
            guard peerSessions[peer] === session else { return }
            switch state {
            case .connected:
                if var pending = pendingMembers[peer], pending.code == nil, pending.memberNonce == nil {
                    guard !isDeclining else {
                        send(.declining, to: [peer], reliably: true)
                        forget(peer, afterFlush: true)
                        return
                    }
                    var hostPoint: Data?
                    if usesPassword {
                        guard let generator = cpaceGenerator else {
                            forget(peer, afterFlush: false)
                            return
                        }
                        let scalar = BannerCrypto.KeyPair()
                        guard let point = BannerCrypto.cpacePublicPoint(scalar: scalar, generator: generator) else {
                            forget(peer, afterFlush: false)
                            return
                        }
                        pending.hostCpaceKey = scalar
                        pending.hostCpacePoint = point
                        pendingMembers[peer] = pending
                        hostPoint = point
                    }
                    send(.challenge(nonce: pending.hostNonce, pakePoint: hostPoint), to: [peer], reliably: true)
                }
            case .notConnected:
                forget(peer, afterFlush: false)
            case .connecting:
                break
            @unknown default:
                break
            }

        case .browsing:
            guard session === memberSession, peer == hostPeer, state == .notConnected else { return }
            handleJoinFailure(error: "Couldn't join \(hostName).", markHostFailed: searchName != nil)

        case .joined:
            guard session === memberSession, peer == hostPeer, state == .notConnected else { return }
            endMembership(error: hostSaidGoodbye ? "The banner ended." : "Lost connection to \(hostName).")

        case .idle:
            break
        }
    }

    /// Host: decides on an invitation BEFORE accepting it into an `MCSession`.
    /// Rejects locked-out, declined, malformed, replayed, or over-capacity requests immediately.
    private func shouldAccept(_ peer: MCPeerID, context: Data?) -> MCSession? {
        guard role == .hosting, !isDeclining,
              let context, context.count > BannerCrypto.publicKeyLength,
              memberDevices.count + pendingMembers.count < Self.maxMembers,
              memberDevices[peer] == nil, pendingMembers[peer] == nil,
              peerSessions[peer] == nil else { return nil }
        if usesPassword, cpaceGenerator == nil { return nil }

        let memberKey = Data(context.prefix(BannerCrypto.publicKeyLength))
        guard !seenMemberKeys.contains(memberKey),
              let keys = BannerCrypto.keys(mine: keyPair, theirs: memberKey, hostKey: publicKey, memberKey: memberKey) else { return nil }
        var link = BannerCrypto.Link(keys: keys, isHost: true)
        guard let opened = link.open(Data(context.dropFirst(BannerCrypto.publicKeyLength))),
              opened.channel == .join,
              let request = BannerJoinRequest.decoded(from: opened.message),
              request.commitment.count == BannerCrypto.commitmentLength else { return nil }

        // Reject colliding ids and declined devices/peers BEFORE connecting
        let id = request.id
        guard !id.isEmpty, id.count <= 64,
              id != localDevice.id,
              !devices.contains(where: { $0.id == id }),
              !pendingMembers.values.contains(where: { $0.deviceID == id }),
              !isDeclined(peer, deviceID: id) else { return nil }

        // Keep `seenMemberKeys` bounded by rotating `keyPair` if the cap is reached
        if seenMemberKeys.count >= Self.maxSeenMemberKeys {
            keyPair = BannerCrypto.KeyPair()
            seenMemberKeys.removeAll()
            startAdvertising()
        }
        seenMemberKeys.insert(memberKey)

        // Isolate this peer in its own dedicated MCSession (star topology)
        let peerSession = makeSession()
        peerSessions[peer] = peerSession
        let sessionID = ObjectIdentifier(peerSession)
        linkTable.withLock { $0.entries[sessionID] = LinkEntry(peer: peer, link: link) }

        let safeName = Self.sanitizedName(request.displayName, fallback: "Device")
        pendingMembers[peer] = PendingMember(deviceID: id, displayName: safeName,
                                             memberKey: memberKey, commitment: request.commitment)
        schedulePendingTimeout(for: peer, seconds: Self.revealTimeoutSeconds, countsAsAbuse: true)
        return peerSession
    }

    private func foundHost(_ peer: MCPeerID, info: [String: String]?) {
        guard role == .browsing, let advertID = info?["id"], !advertID.isEmpty, advertID.count <= 64 else { return }
        let localID = peerToHostID[peer] ?? UUID()
        peerToHostID[peer] = localID
        hostPeers[localID] = peer

        let needsPassword = info?["auth"] == "password"
        let nameTag = info?["nameTag"].flatMap { Data(base64Encoded: $0) }
        let rawName = needsPassword
            ? DeviceScreen.kindName
            : Self.sanitizedName(info?["name"] ?? peer.displayName, fallback: "Banner", maxLength: Self.maxBannerNameLength)
        let host = NearbyHost(id: localID, advertID: advertID, name: rawName,
                              needsPassword: needsPassword, nameTag: nameTag)

        // A host running another protocol version or malformed key can't be joined
        if info?["v"] == Self.protocolVersion,
           let decodedKey = info?["key"].flatMap({ Data(base64Encoded: $0) }),
           decodedKey.count == BannerCrypto.publicKeyLength {
            hostKeys[localID] = decodedKey
        } else {
            hostKeys[localID] = nil
        }

        if let index = nearbyHosts.firstIndex(where: { $0.id == localID }) {
            nearbyHosts[index] = host
        } else {
            nearbyHosts.append(host)
        }
        if joinsFirstHost, hostPeer == nil, joinStatus == nil, !host.needsPassword {
            joinsFirstHost = false
            join(host)
        }
        joinSearchedHost()
    }

    private func lostHost(_ peer: MCPeerID) {
        guard role == .browsing, let localID = peerToHostID.removeValue(forKey: peer) else { return }
        hostPeers[localID] = nil
        hostKeys[localID] = nil
        nearbyHosts.removeAll { $0.id == localID }
    }

    /// Member: gives up joining the current host and keeps looking, on a fresh session.
    private func abandonJoin(error: String?) {
        joinGeneration &+= 1
        keyPrepTask?.cancel()
        keyPrepTask = nil
        replaceMemberSession()
        hostPeer = nil
        joiningHostKey = nil
        memberNonce = nil
        joiningHostNonce = nil
        joiningCpaceGenerator = nil
        expectedHostProof = nil
        joinStatus = nil
        if let error {
            lastError = error
            if searchName != nil {
                searchFailed = true
                // Don't leave the plaintext password sitting in memory while idle on an error screen
                searchPassword = nil
            }
        }
    }

    /// Member: the host is gone, so go back to idle with a message saying why.
    private func endMembership(error: String) {
        tearDown()
        role = .idle
        lastError = error
    }

    /// Stops everything and forgets the banner, leaving `role` and `lastError` to the caller.
    private func tearDown() {
        sessionGeneration &+= 1
        joinGeneration &+= 1
        keyPrepTask?.cancel()
        keyPrepTask = nil

        advertiser?.stopAdvertisingPeer()
        advertiser = nil
        browser?.stopBrowsingForPeers()
        browser = nil

        for pending in pendingMembers.values { pending.timeoutTask?.cancel() }
        for session in peerSessions.values { session.disconnect() }
        peerSessions = [:]
        memberSession?.disconnect()
        memberSession = nil
        linkTable.withLock { $0 = LinkTable() }

        sceneSendTask?.cancel()
        sceneSendTask = nil
        pingTask?.cancel()
        pingTask = nil

        hostPeers = [:]
        peerToHostID = [:]
        hostKeys = [:]
        failedHostKeys = []
        hostPeer = nil
        hostName = ""
        joiningHostKey = nil
        memberNonce = nil
        joiningHostNonce = nil
        joiningCpaceGenerator = nil
        expectedHostProof = nil
        searchName = nil
        searchPassword = nil
        searchFailed = false
        joinStatus = nil
        memberDevices = [:]
        pendingMembers = [:]
        seenMemberKeys = []
        hostAdvertID = ""
        hostNameTag = nil
        cpaceGenerator = nil
        usesPassword = false
        wrongPasswords = 0
        recentRejections = []
        declineTask?.cancel()
        declineTask = nil
        declinesUntil = nil
        declinedDevices = [:]
        declinedPeers = [:]
        joinRequests = []
        advertisedName = ""
        nearbyHosts = []
        devices = []
        scene = nil
        clockOffset = nil
        clockSamples = []
        lastSceneSend = .distantPast
    }

    // MARK: - Clock Sync

    /// Member: pings the host every quarter second for the first 3 seconds, to settle quickly,
    /// then every 2 seconds to follow any drift.
    private func startClockSync() {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            let start = Date()
            while !Task.isCancelled {
                guard let self, case .joined = self.role, let hostPeer = self.hostPeer else { return }
                self.nextPingID &+= 1
                self.send(.ping(id: self.nextPingID, memberSent: Date().timeIntervalSinceReferenceDate),
                          to: [hostPeer], reliably: false)
                let interval = Date().timeIntervalSince(start) < 3 ? 0.25 : 2.0
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    /// Member: works out the host's clock from one ping's round trip. The host read its clock
    /// somewhere during the trip; taking it as halfway is most accurate when the trip is short,
    /// so the shortest of the recent trips is trusted.
    private func addClockSample(memberSent: Double, hostTime: Double, received: Double) {
        let roundTrip = received - memberSent
        guard roundTrip >= 0, roundTrip < 1 else { return }  // A stale or impossible reply
        clockSamples.append((roundTrip, hostTime + roundTrip / 2 - received))
        if clockSamples.count > Self.maxClockSamples { clockSamples.removeFirst() }
        guard let best = clockSamples.min(by: { $0.roundTrip < $1.roundTrip })?.offset else { return }

        guard let current = clockOffset else { clockOffset = best; return }
        let change = best - current
        if abs(change) > Self.clockJumpThreshold {
            clockOffset = best
        } else {
            clockOffset = current + min(max(change, -Self.maxClockSlew), Self.maxClockSlew)
        }
    }

    // MARK: - Names

    /// Two letters that tell this banner apart from another nearby, such as "KX". Letters easily
    /// mistaken for numbers (I, O) are left out.
    private static func randomTag() -> String {
        let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")
        return String((0..<2).map { _ in letters.randomElement()! })
    }

    /// Strips newlines, control characters, and Unicode bidirectional override characters from
    /// peer-supplied display strings, collapses whitespace, and caps length so alerts and device
    /// lists cannot be spoofed or disrupted.
    nonisolated static func sanitizedName(_ raw: String, fallback: String, maxLength: Int = 40) -> String {
        var cleaned = ""
        cleaned.reserveCapacity(min(raw.count, maxLength))
        var lastWasSpace = true
        for scalar in raw.unicodeScalars {
            let v = scalar.value
            // Drop Unicode bidi controls (LRE/RLE/PDF/RLO/LRO/LRI/RLI/FSI/PDI/LRM/RLM/ALM)
            if v == 0x061C || v == 0x200E || v == 0x200F
                || (0x202A...0x202E).contains(v)
                || (0x2066...0x2069).contains(v) {
                continue
            }
            if CharacterSet.newlines.contains(scalar) || scalar == "\t" || CharacterSet.whitespaces.contains(scalar) {
                if !lastWasSpace {
                    cleaned.append(" ")
                    lastWasSpace = true
                }
                continue
            }
            if CharacterSet.controlCharacters.contains(scalar) {
                continue
            }
            cleaned.unicodeScalars.append(scalar)
            lastWasSpace = false
            if cleaned.count >= maxLength { break }
        }
        let trimmed = cleaned.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? fallback : String(trimmed.prefix(maxLength))
    }

    // MARK: - Debug

    #if DEBUG
    /// `-bannerAutoHost` starts hosting and lets every device in without asking; `-bannerAutoJoin`
    /// browses and joins the first host found.
    private func startFromLaunchArguments() {
        let arguments = ProcessInfo.processInfo.arguments
        // -bannerPassword X: host with a password, or join with it (at least 6 characters)
        let password = arguments.firstIndex(of: "-bannerPassword").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        debugPassword = password
        if arguments.contains("-bannerAutoHost") {
            allowsEveryone = password == nil
            startHosting(name: password == nil ? nil : "Test Banner", password: password)
        } else if arguments.contains("-bannerAutoJoin") {
            if let password {
                startBrowsing(name: "Test Banner", password: password)
            } else {
                joinsFirstHost = true
                startBrowsing()
            }
        }
    }
    #endif
}

// MARK: - MultipeerConnectivity Delegates

extension BannerSession: MCSessionDelegate {
    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        Task { @MainActor in
            self.peerChanged(peerID, to: state, in: session)
        }
    }

    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        let received = Date().timeIntervalSinceReferenceDate
        let sessionID = ObjectIdentifier(session)
        // Anything from an unknown/closed session, wrong peer, wrong key, or replayed counter is dropped
        let opened = linkTable.withLock { table -> (message: Data, isAdmitted: Bool)? in
            guard var entry = table.entries[sessionID], entry.peer == peerID,
                  let opened = entry.link.open(data), opened.channel != .join else { return nil }
            table.entries[sessionID] = entry
            return (opened.message, entry.link.isAdmitted)
        }
        guard let opened, let message = BannerMessage.decoded(from: opened.message) else { return }
        if case .ping(let id, let memberSent) = message {
            // Host: answer an admitted member immediately on the receive queue for accurate clock sync
            guard opened.isAdmitted,
                  let reply = BannerMessage.pong(id: id, memberSent: memberSent, hostTime: received).encoded() else { return }
            let sealed = linkTable.withLock { table -> Data? in
                guard var entry = table.entries[sessionID], entry.peer == peerID, entry.link.isAdmitted else { return nil }
                let out = entry.link.seal(reply, on: .unreliable)
                table.entries[sessionID] = entry
                return out
            }
            if let sealed { try? session.send(sealed, toPeers: [peerID], with: .unreliable) }
            return
        }
        Task { @MainActor in
            let isCurrent: Bool = switch self.role {
            case .hosting: self.peerSessions[peerID] === session
            case .browsing, .joined: session === self.memberSession
            case .idle: false
            }
            guard isCurrent else { return }
            self.handle(message, from: peerID, receivedAt: received)
        }
    }

    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}

    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}

    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}

    /// Without a security identity there's no certificate to check; authentication is performed
    /// by the join code or CPace255 PAKE (see BannerCrypto).
    nonisolated func session(_ session: MCSession, didReceiveCertificate certificate: [Any]?, fromPeer peerID: MCPeerID, certificateHandler: @escaping (Bool) -> Void) {
        certificateHandler(true)
    }
}

extension BannerSession: MCNearbyServiceAdvertiserDelegate {
    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID, withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        Task { @MainActor in
            let session = advertiser === self.advertiser ? self.shouldAccept(peerID, context: context) : nil
            invitationHandler(session != nil, session)
        }
    }

    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        Task { @MainActor in
            guard advertiser === self.advertiser else { return }
            self.lastError = "Couldn't show this device to others nearby."
        }
    }
}

extension BannerSession: MCNearbyServiceBrowserDelegate {
    nonisolated func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        Task { @MainActor in
            guard browser === self.browser else { return }
            self.foundHost(peerID, info: info)
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        Task { @MainActor in
            guard browser === self.browser else { return }
            self.lostHost(peerID)
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        Task { @MainActor in
            guard browser === self.browser else { return }
            self.lastError = "Couldn't look for devices nearby."
        }
    }
}
