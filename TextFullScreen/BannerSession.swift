import CryptoKit
import Foundation
import CoreGraphics
import MultipeerConnectivity
import Observation
import Synchronization

// MARK: - Devices and Layout

/// One device taking part in a joined banner, as the devices tell each other about themselves.
nonisolated struct BannerDevice: Codable, Hashable, Identifiable, Sendable {
    /// Made fresh each launch. The device's name can't be used, as two devices can share one.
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
    /// Host to a member that has just connected: the host's random number for the join code.
    case challenge(nonce: Data)
    /// Member to host, in answer: the member's own random number, committed to in its request, and
    /// for a banner with a password, proof that this device knows it.
    case reveal(nonce: Data, proof: Data?)
    /// Host to member: the host's owner let this device in, or it gave the right password; then
    /// with the host's own proof that it knows the password too.
    case welcome(hostName: String, proof: Data?)
    /// Host to member: the host's owner said no.
    case denied
    /// Host to member: the password was wrong.
    case wrongPassword
    /// Host to member: the host's owner turned this device away for a few minutes.
    case deniedForNow
    /// Host to member: after too many wrong passwords, the host isn't letting new devices in for now.
    case declining
    /// Member to host: this is me (sent on joining, and again when my screen size changes).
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

/// A member's request to join, sealed into its invitation after its public key.
nonisolated private struct BannerJoinRequest: Codable, Sendable {
    var device: BannerDevice
    /// `BannerCrypto.commitment(to:)` of the member's random number for the join code.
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
/// One device hosts: it advertises itself, takes in the devices its owner lets join, keeps the
/// left-to-right order of the row and sends out the scene to draw. The others browse, the user
/// picks a host, and once the host's owner has checked the join code and let them in, they mirror
/// the host's row and scene and keep their clocks in step with the host's, so moving text crosses
/// from screen to screen at the same moment everywhere.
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
        /// The id in the host's advert, new each time it starts hosting.
        let id: String
        /// The name in its advert: the kind of device and a short tag, such as "Mac · KX", or the
        /// banner's name when it has a password.
        let name: String
        /// Joined with a password rather than by checking a code.
        let needsPassword: Bool
    }

    /// Host: a device asking to join, waiting for the host's owner to let it in or not.
    nonisolated struct JoinRequest: Identifiable, Hashable, Sendable {
        /// The device's id.
        let id: String
        let name: String
        /// The code the device asking shows too, such as "042 917".
        let code: String
    }

    /// Member: how far joining a host has got.
    nonisolated enum JoinStatus: Equatable, Sendable {
        /// Asked to join; connecting.
        case connecting(hostName: String)
        /// Connected; waiting for the host's owner to check the code and let this device in.
        case waitingForApproval(hostName: String, code: String)
        /// Connected to a banner with a password; waiting for the host to check it.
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

    /// Forgets the last error, for when the person has changed what caused it
    func clearError() {
        lastError = nil
    }
    /// Host: devices asking to join, oldest first, each to be let in with `allow` or turned away
    /// with `deny`.
    private(set) var joinRequests: [JoinRequest] = []
    /// Host: the name nearby devices see this banner by, such as "Mac · KX".
    private(set) var advertisedName = ""
    /// Member: while joining, how far it has got.
    private(set) var joinStatus: JoinStatus?
    /// Host: true when devices join with the banner's password, without being asked about.
    private(set) var usesPassword = false
    /// Browsing with a name and password: the banner being looked for, joined as soon as it's found.
    private(set) var searchName: String?
    /// Host: after `maxWrongPasswords` wrong passwords in a row, every device asking to join is
    /// turned away until this time.
    private(set) var declinesUntil: Date?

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
    @ObservationIgnored private var session: MCSession?
    @ObservationIgnored private var advertiser: MCNearbyServiceAdvertiser?
    @ObservationIgnored private var browser: MCNearbyServiceBrowser?

    /// Browsing: the peer behind each nearby host's id, needed to invite it.
    @ObservationIgnored private var hostPeers: [String: MCPeerID] = [:]
    /// Member: the host being joined or joined to.
    @ObservationIgnored private var hostPeer: MCPeerID?
    @ObservationIgnored private var hostName = ""
    /// Member: whether the host said goodbye, so its disconnecting isn't reported as a lost connection.
    @ObservationIgnored private var hostSaidGoodbye = false

    /// Host: the device id behind each member let into the row. Only these are sent the banner.
    @ObservationIgnored private var memberDevices: [MCPeerID: String] = [:]
    /// Host: a device that asked to join and is still waiting to be let in.
    private struct PendingMember {
        var device: BannerDevice
        var memberKey: Data
        var commitment: Data
        var hostNonce = BannerCrypto.randomNonce()
        /// The member's random number, once revealed.
        var memberNonce: Data?
        /// Worked out once the member has revealed its random number.
        var code: String?
        /// Turned away by the host's owner a few minutes ago; told so as soon as it connects.
        var isDeclined = false
    }
    @ObservationIgnored private var pendingMembers: [MCPeerID: PendingMember] = [:]
    /// Host: the public keys of every request taken this time hosting, so none can be sent again.
    @ObservationIgnored private var seenMemberKeys: Set<Data> = []
    /// Host: the key made from the banner's password, when it has one.
    @ObservationIgnored private var passwordKey: SymmetricKey?
    /// Host: wrong passwords in a row. After `maxWrongPasswords`, new devices are turned away for
    /// a while, so the password can't be guessed by trying one after another.
    @ObservationIgnored private var wrongPasswords = 0
    @ObservationIgnored private var declineTask: Task<Void, Never>?
    /// Host: devices turned away for a few minutes, by device id and by peer, until when.
    @ObservationIgnored private var declinedDevices: [String: Date] = [:]
    @ObservationIgnored private var declinedPeers: [MCPeerID: Date] = [:]

    // MARK: Encryption (see BannerCrypto)

    /// This device's key pair, new each time it starts hosting or looking for banners.
    @ObservationIgnored private var keyPair = BannerCrypto.KeyPair()
    private var publicKey: Data { keyPair.publicKey.rawRepresentation }
    /// Browsing: each nearby host's public key, from its advert.
    @ObservationIgnored private var hostKeys: [String: Data] = [:]
    /// Member: the host's public key and this device's random number, for the join code.
    @ObservationIgnored private var joiningHostKey: Data?
    @ObservationIgnored private var memberNonce: Data?
    /// Member: the host's random number, and the key made from the password typed, for a banner
    /// with a password.
    @ObservationIgnored private var joiningHostNonce: Data?
    @ObservationIgnored private var joiningPasswordKey: SymmetricKey?
    /// Browsing with a name and password: the password, and whether joining has failed (so it isn't
    /// tried again by itself with the same wrong password).
    @ObservationIgnored private var searchPassword: String?
    @ObservationIgnored private var searchFailed = false

    /// The links to each peer and the session they belong to. Locked rather than on the main
    /// actor, as messages are opened (and clock pings answered) on MultipeerConnectivity's own queue.
    nonisolated private struct LinkTable {
        var session: ObjectIdentifier?
        var links: [MCPeerID: BannerCrypto.Link] = [:]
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

    /// MultipeerConnectivity's name for the service: "tfs-banner", declared in Info.plist as
    /// `_tfs-banner._tcp` and `_tfs-banner._udp`.
    nonisolated static let serviceType = "tfs-banner"
    /// Put in the advert, so a device running an older version can say so rather than fail to join.
    private static let protocolVersion = "3"
    /// A banner's name is kept short, as the advert it's in has little room.
    static let maxBannerNameLength = 30
    /// MultipeerConnectivity allows 8 peers in a session, the host included.
    private static let maxMembers = 7
    /// How long a device is turned away for by the host's owner, and new devices after wrong passwords.
    static let declineMinutes = 5
    private static let maxWrongPasswords = 5

    private override init() {
        localDevice = BannerDevice(id: UUID().uuidString,
                                   name: DeviceScreen.deviceName,
                                   screenPoints: .zero,
                                   pointsPerMillimetre: DeviceScreen.pointsPerMillimetre)
        super.init()
    }

    // MARK: - Starting and Leaving

    /// Starts a banner with this device as its host, at the left end of the row.
    ///
    /// With a `password`, nearby devices see the banner by `name`, and a device that gives the
    /// password joins by itself. Without one, each device asking shows a code and the host's owner
    /// lets it in.
    func startHosting(name: String? = nil, password: String? = nil) {
        tearDown()
        lastError = nil
        role = .hosting
        devices = [localDevice]
        keyPair = BannerCrypto.KeyPair()
        replaceSession()

        let advertID = UUID().uuidString
        passwordKey = password.flatMap { BannerCrypto.passwordKey($0, salt: advertID) }
        usesPassword = passwordKey != nil
        let name = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        advertisedName = usesPassword && !name.isEmpty
            ? String(name.prefix(Self.maxBannerNameLength))
            : "\(DeviceScreen.kindName) · \(Self.randomTag())"

        // Only what nearby devices need to find and pick this banner: a new id each time, not
        // this device's own, and its kind with a tag (or the name given), not the owner's name for it
        let advertiser = MCNearbyServiceAdvertiser(
            peer: peerID,
            discoveryInfo: ["id": advertID, "name": advertisedName,
                            "key": publicKey.base64EncodedString(), "v": Self.protocolVersion,
                            "auth": usesPassword ? "password" : "code"],
            serviceType: Self.serviceType)
        advertiser.delegate = self
        advertiser.startAdvertisingPeer()
        self.advertiser = advertiser
    }

    /// Looks for nearby hosts, listed in `nearbyHosts`, so the user can pick one to `join`. With a
    /// `name` and `password`, it looks for the banner with that name instead, and joins it by itself.
    func startBrowsing(name: String? = nil, password: String? = nil) {
        tearDown()
        lastError = nil
        role = .browsing
        let name = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty, let password, !password.isEmpty {
            searchName = name
            searchPassword = password
        }
        keyPair = BannerCrypto.KeyPair()
        replaceSession()

        let browser = MCNearbyServiceBrowser(peer: peerID, serviceType: Self.serviceType)
        browser.delegate = self
        browser.startBrowsingForPeers()
        self.browser = browser
    }

    /// Asks a nearby host to let this device join. Once connected, both devices show the same
    /// join code (`joinStatus`) and the host's owner decides; the role becomes `.joined` once let
    /// in. If that fails, it stays `.browsing` and `lastError` says so.
    /// A banner with a password needs it given here.
    func join(_ host: NearbyHost, password: String? = nil) {
        guard role == .browsing, let peer = hostPeers[host.id] else { return }
        if hostPeer != nil {
            // Changed mind while joining another host: start again on a new session
            abandonJoin(error: nil)
        }
        guard let session else { return }
        var passwordKey: SymmetricKey?
        if host.needsPassword {
            guard let password, let key = BannerCrypto.passwordKey(password, salt: host.id) else {
                lastError = "Enter the password for \(host.name)."
                return
            }
            passwordKey = key
        }
        // A new key pair for each try, as a host takes each public key only once
        keyPair = BannerCrypto.KeyPair()
        // The request to join is this device's public key, then its details and its commitment to
        // a random number, sealed with the key it now shares with the host, so the host can read
        // them before letting it in
        let nonce = BannerCrypto.randomNonce()
        guard let hostKey = hostKeys[host.id],
              let keys = BannerCrypto.keys(mine: keyPair, theirs: hostKey, hostKey: hostKey, memberKey: publicKey),
              let request = BannerJoinRequest(device: localDevice, commitment: BannerCrypto.commitment(to: nonce)).encoded() else {
            lastError = "Couldn't join \(host.name). Update TextFullScreen on every device to the same version."
            return
        }
        var link = BannerCrypto.Link(keys: keys, isHost: false)
        guard let sealed = link.seal(request, on: .join) else { return }
        linkTable.withLock { $0.links[peer] = link }

        lastError = nil
        hostPeer = peer
        hostName = host.name
        hostSaidGoodbye = false
        joiningHostKey = hostKey
        memberNonce = nonce
        joiningHostNonce = nil
        joiningPasswordKey = passwordKey
        joinStatus = .connecting(hostName: host.name)
        browser?.invitePeer(peer, to: session, withContext: publicKey + sealed, timeout: 20)
    }

    /// Member: stops joining the host asked, and goes on looking.
    func cancelJoin() {
        guard role == .browsing, hostPeer != nil else { return }
        searchFailed = searchName != nil
        abandonJoin(error: nil)
    }

    /// Browsing with a name and password: tries joining that banner again, after it failed.
    func tryAgain() {
        guard role == .browsing, searchName != nil else { return }
        lastError = nil
        searchFailed = false
        joinSearchedHost()
    }

    /// Browsing with a name and password: joins the banner with that name, once it's nearby.
    private func joinSearchedHost() {
        guard role == .browsing, hostPeer == nil, !searchFailed, let searchName, let searchPassword,
              let host = nearbyHosts.first(where: {
                  $0.needsPassword && $0.name.compare(searchName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
              }) else { return }
        join(host, password: searchPassword)
    }

    /// The host ends the banner for everyone; a member leaves it. Either way this device goes back
    /// to `.idle`.
    func leave() {
        if role == .hosting, let session {
            let peers = Array(memberDevices.keys) + Array(pendingMembers.keys)
            if !peers.isEmpty {
                // Say goodbye first, and give it a moment to go out before hanging up
                send(.goodbye, to: peers, reliably: true)
                self.session = nil
                Task {
                    try? await Task.sleep(for: .milliseconds(500))
                    session.disconnect()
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
              let peer = pendingMembers.first(where: { $0.value.device.id == request.id && $0.value.code != nil })?.key else { return }
        admit(peer)
    }

    /// Host: turns away a device asking to join. It's sent nothing more, and leaves.
    func deny(_ request: JoinRequest) {
        guard role == .hosting,
              let peer = pendingMembers.first(where: { $0.value.device.id == request.id })?.key else { return }
        send(.denied, to: [peer], reliably: true)
        forget(peer)
    }

    /// Host: turns away a device asking to join, and any request from it in the next
    /// `declineMinutes` minutes, without asking again.
    func declineForMinutes(_ request: JoinRequest) {
        guard role == .hosting,
              let peer = pendingMembers.first(where: { $0.value.device.id == request.id })?.key else { return }
        let until = Date().addingTimeInterval(Double(Self.declineMinutes) * 60)
        declinedDevices[request.id] = until
        declinedPeers[peer] = until
        send(.deniedForNow, to: [peer], reliably: true)
        forget(peer)
    }

    /// Host: whether a device asking to join was turned away a few minutes ago.
    private func isDeclined(_ peer: MCPeerID, deviceID: String) -> Bool {
        let now = Date()
        declinedDevices = declinedDevices.filter { $0.value > now }
        declinedPeers = declinedPeers.filter { $0.value > now }
        return declinedDevices[deviceID] != nil || declinedPeers[peer] != nil
    }

    /// Host: turns away every device asking to join now or in the next `declineMinutes` minutes,
    /// after too many wrong passwords. Devices already in the banner stay.
    private func declineNewDevices() {
        guard role == .hosting else { return }
        let until = Date().addingTimeInterval(Double(Self.declineMinutes) * 60)
        declinesUntil = until
        for peer in Array(pendingMembers.keys) {
            send(.declining, to: [peer], reliably: true)
            forget(peer)
        }
        declineTask?.cancel()
        declineTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(until.timeIntervalSinceNow))
            guard !Task.isCancelled, let self, self.declinesUntil == until else { return }
            self.declinesUntil = nil
            self.wrongPasswords = 0
        }
    }

    /// Host: lets devices ask to join again.
    func stopDeclining() {
        declineTask?.cancel()
        declineTask = nil
        declinesUntil = nil
        wrongPasswords = 0
    }

    private var isDeclining: Bool {
        declinesUntil.map { $0 > Date() } ?? false
    }

    /// Host: puts a device that asked to join into the row, at the right end, and sends it the banner.
    private func admit(_ peer: MCPeerID) {
        guard let pending = pendingMembers.removeValue(forKey: peer) else { return }
        linkTable.withLock { $0.links[peer]?.isAdmitted = true }
        memberDevices[peer] = pending.device.id
        upsert(pending.device)
        refreshJoinRequests()
        // With a password, prove this is the banner the member meant: one that knows it too
        let proof = passwordKey.flatMap { key in
            pending.memberNonce.map {
                BannerCrypto.passwordProof(key: key, side: .host, hostKey: publicKey, memberKey: pending.memberKey,
                                           hostNonce: pending.hostNonce, memberNonce: $0)
            }
        }
        send(.welcome(hostName: localDevice.name, proof: proof), to: [peer], reliably: true)
        broadcastDevices()
        sendScene(to: [peer])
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

    /// Starts a new session in place of the current one, which is hung up, with no links.
    private func replaceSession() {
        let old = session
        let new = makeSession()
        session = new
        linkTable.withLock { $0 = LinkTable(session: ObjectIdentifier(new)) }
        old?.disconnect()
    }

    private func send(_ message: BannerMessage, to peers: [MCPeerID], reliably: Bool) {
        guard let session, !peers.isEmpty, let data = message.encoded() else { return }
        // Each peer has its own keys and counts, so each gets its own sealed copy
        let channel: BannerCrypto.Channel = reliably ? .reliable : .unreliable
        let sealed = linkTable.withLock { table in
            peers.map { table.links[$0]?.seal(data, on: channel) }
        }
        for (peer, sealed) in zip(peers, sealed) {
            guard let sealed else { continue }
            try? session.send(sealed, toPeers: [peer], with: reliably ? .reliable : .unreliable)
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
        case .challenge(let hostNonce):
            // Member: the host has connected; show the code and send the random number it's made from
            guard role == .browsing, peer == hostPeer, case .connecting = joinStatus,
                  let joiningHostKey, let memberNonce else { return }
            joiningHostNonce = hostNonce
            var proof: Data?
            if let joiningPasswordKey {
                proof = BannerCrypto.passwordProof(key: joiningPasswordKey, side: .member, hostKey: joiningHostKey,
                                                   memberKey: publicKey, hostNonce: hostNonce, memberNonce: memberNonce)
                joinStatus = .checkingPassword(hostName: hostName)
            } else {
                let code = BannerCrypto.joinCode(hostKey: joiningHostKey, memberKey: publicKey,
                                                 hostNonce: hostNonce, memberNonce: memberNonce)
                joinStatus = .waitingForApproval(hostName: hostName, code: code)
            }
            send(.reveal(nonce: memberNonce, proof: proof), to: [peer], reliably: true)

        case .reveal(let memberNonce, let proof):
            // Host: the member's random number must be the one it committed to before seeing ours
            guard role == .hosting, var pending = pendingMembers[peer], pending.code == nil else { return }
            guard BannerCrypto.commitment(to: memberNonce) == pending.commitment else {
                forget(peer)
                return
            }
            guard !isDeclining else {
                send(.declining, to: [peer], reliably: true)
                forget(peer)
                return
            }
            pending.memberNonce = memberNonce
            pending.code = BannerCrypto.joinCode(hostKey: publicKey, memberKey: pending.memberKey,
                                                 hostNonce: pending.hostNonce, memberNonce: memberNonce)
            pendingMembers[peer] = pending
            if let passwordKey {
                // A banner with a password: the right one lets the device in, without asking
                guard let proof, BannerCrypto.passwordProofIsValid(
                    proof, key: passwordKey, side: .member, hostKey: publicKey, memberKey: pending.memberKey,
                    hostNonce: pending.hostNonce, memberNonce: memberNonce) else {
                    send(.wrongPassword, to: [peer], reliably: true)
                    forget(peer)
                    wrongPasswords += 1
                    if wrongPasswords >= Self.maxWrongPasswords { declineNewDevices() }
                    return
                }
                wrongPasswords = 0
                admit(peer)
                return
            }
            refreshJoinRequests()
            if allowsEveryone, let request = joinRequests.first(where: { $0.id == pending.device.id }) {
                allow(request)
            }

        case .welcome(let realName, let proof):
            guard role == .browsing, peer == hostPeer, joinStatus != nil, !isConnectingStatus else { return }
            if let joiningPasswordKey {
                // Only a banner that knows the password can prove it; anything else may be a fake
                guard let proof, let joiningHostKey, let joiningHostNonce, let memberNonce,
                      BannerCrypto.passwordProofIsValid(proof, key: joiningPasswordKey, side: .host,
                                                        hostKey: joiningHostKey, memberKey: publicKey,
                                                        hostNonce: joiningHostNonce, memberNonce: memberNonce) else {
                    abandonJoin(error: "\(hostName) couldn't show it knows the password, so this device didn't join.")
                    return
                }
            }
            hostName = realName.isEmpty ? hostName : realName
            role = .joined(hostName: hostName)
            joinStatus = nil
            browser?.stopBrowsingForPeers()
            browser = nil
            nearbyHosts = []
            hostPeers = [:]
            hostKeys = [:]
            devices = [localDevice]
            send(.hello(localDevice), to: [peer], reliably: true)
            startClockSync()

        case .denied:
            guard role == .browsing, peer == hostPeer else { return }
            abandonJoin(error: "\(hostName) didn't let this device join.")

        case .wrongPassword:
            guard role == .browsing, peer == hostPeer else { return }
            abandonJoin(error: "Wrong password for \(hostName).")

        case .deniedForNow:
            guard role == .browsing, peer == hostPeer else { return }
            abandonJoin(error: "\(hostName) declined this device. Try again in \(Self.declineMinutes) minutes.")

        case .declining:
            guard role == .browsing, peer == hostPeer else { return }
            abandonJoin(error: "\(hostName) isn't letting devices join right now. Try again in a few minutes.")

        case .hello(let device):
            // Host: only from a member let in, and only about itself
            guard role == .hosting, let id = memberDevices[peer], device.id == id else { return }
            upsert(device)
            broadcastDevices()

        case .devices(let list, let showsNumbers, let gap):
            guard case .joined = role, peer == hostPeer else { return }
            devices = list
            // Not hosting, so setting these doesn't send them anywhere
            self.showsNumbers = showsNumbers
            self.gapMillimetres = gap
            if let mine = list.first(where: { $0.id == localDevice.id }), mine != localDevice {
                // The host has an older size for this device; tell it the current one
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

    /// Host: puts a member in the row, or updates it if it's there already. Newcomers go on the right.
    private func upsert(_ device: BannerDevice) {
        if let index = devices.firstIndex(where: { $0.id == device.id }) {
            devices[index] = device
        } else {
            devices.append(device)
        }
    }

    /// Host: drops a member or a device asking to join, with its link, so nothing more is sent to
    /// or taken from it.
    private func forget(_ peer: MCPeerID) {
        linkTable.withLock { $0.links[peer] = nil }
        if pendingMembers.removeValue(forKey: peer) != nil {
            refreshJoinRequests()
        }
        if let id = memberDevices.removeValue(forKey: peer) {
            devices.removeAll { $0.id == id }
            broadcastDevices()
        }
    }

    /// Member: still connecting, before the host has said anything.
    private var isConnectingStatus: Bool {
        if case .connecting = joinStatus { return true }
        return false
    }

    private func refreshJoinRequests() {
        // With a password nobody is asked about: devices are let in or turned away by it
        guard passwordKey == nil else { joinRequests = []; return }
        let ready = pendingMembers.values.compactMap { pending in
            pending.code.map { JoinRequest(id: pending.device.id, name: pending.device.name, code: $0) }
        }
        // Keep the order they came in; newcomers go last
        var requests = joinRequests.filter { old in ready.contains { $0.id == old.id } }
        requests += ready.filter { new in !requests.contains { $0.id == new.id } }
        joinRequests = requests
    }

    private func peerChanged(_ peer: MCPeerID, to state: MCSessionState) {
        switch role {
        case .hosting:
            switch state {
            case .connected:
                // Ask a newcomer for the join code; it's sent the banner only once let in
                if let pending = pendingMembers[peer], pending.code == nil {
                    if pending.isDeclined {
                        send(.deniedForNow, to: [peer], reliably: true)
                        forget(peer)
                    } else if isDeclining {
                        send(.declining, to: [peer], reliably: true)
                        forget(peer)
                    } else {
                        send(.challenge(nonce: pending.hostNonce), to: [peer], reliably: true)
                    }
                }
            case .notConnected:
                forget(peer)
            case .connecting:
                break
            @unknown default:
                break
            }

        case .browsing:
            guard peer == hostPeer, state == .notConnected else { return }
            abandonJoin(error: "Couldn't join \(hostName).")

        case .joined:
            if peer == hostPeer, state == .notConnected {
                endMembership(error: hostSaidGoodbye ? "The banner ended." : "Lost connection to \(hostName).")
            }

        case .idle:
            break
        }
    }

    /// Host: decides on an invitation. The request must be sealed properly (the member's public
    /// key, then its details), new, and from a device id not already in use; the device is then
    /// connected but sent nothing of the banner until the host's owner lets it in.
    private func shouldAccept(_ peer: MCPeerID, context: Data?) -> MCSession? {
        guard role == .hosting, let session, let context, context.count > BannerCrypto.publicKeyLength,
              memberDevices.count + pendingMembers.count < Self.maxMembers,
              memberDevices[peer] == nil, pendingMembers[peer] == nil else { return nil }
        let memberKey = Data(context.prefix(BannerCrypto.publicKeyLength))
        guard !seenMemberKeys.contains(memberKey),
              let keys = BannerCrypto.keys(mine: keyPair, theirs: memberKey, hostKey: publicKey, memberKey: memberKey) else { return nil }
        var link = BannerCrypto.Link(keys: keys, isHost: true)
        guard let opened = link.open(Data(context.dropFirst(BannerCrypto.publicKeyLength))),
              opened.channel == .join,
              let request = BannerJoinRequest.decoded(from: opened.message) else { return nil }
        // A device can't pass itself off as this one or as another already here
        let id = request.device.id
        guard id != localDevice.id, !devices.contains(where: { $0.id == id }),
              !pendingMembers.values.contains(where: { $0.device.id == id }) else { return nil }
        // Turned away a few minutes ago: connect only to say so (see peerChanged)
        let declined = isDeclined(peer, deviceID: id)
        seenMemberKeys.insert(memberKey)
        linkTable.withLock { $0.links[peer] = link }
        pendingMembers[peer] = PendingMember(device: request.device, memberKey: memberKey,
                                             commitment: request.commitment, isDeclined: declined)
        return session
    }

    private func foundHost(_ peer: MCPeerID, info: [String: String]?) {
        guard role == .browsing, let id = info?["id"] else { return }
        let host = NearbyHost(id: id, name: info?["name"] ?? peer.displayName, needsPassword: info?["auth"] == "password")
        hostPeers[id] = peer
        // A host running another version can't be joined; join(_:) says to update
        hostKeys[id] = info?["v"] == Self.protocolVersion ? info?["key"].flatMap { Data(base64Encoded: $0) } : nil
        if let index = nearbyHosts.firstIndex(where: { $0.id == id }) {
            nearbyHosts[index] = host
        } else {
            nearbyHosts.append(host)
        }
        if joinsFirstHost, hostPeer == nil {
            joinsFirstHost = false
            join(host, password: debugPassword)
        }
        joinSearchedHost()
    }

    private func lostHost(_ peer: MCPeerID) {
        guard role == .browsing else { return }
        let ids = hostPeers.filter { $0.value == peer }.map(\.key)
        for id in ids {
            hostPeers[id] = nil
            hostKeys[id] = nil
        }
        nearbyHosts.removeAll { ids.contains($0.id) }
    }

    /// Member: gives up joining the current host and keeps looking, on a new session.
    private func abandonJoin(error: String?) {
        replaceSession()
        hostPeer = nil
        joiningHostKey = nil
        memberNonce = nil
        joiningHostNonce = nil
        joiningPasswordKey = nil
        joinStatus = nil
        if let error {
            lastError = error
            if searchName != nil { searchFailed = true }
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
        advertiser?.stopAdvertisingPeer()
        advertiser = nil
        browser?.stopBrowsingForPeers()
        browser = nil
        session?.disconnect()
        session = nil
        linkTable.withLock { $0 = LinkTable() }

        sceneSendTask?.cancel()
        sceneSendTask = nil
        pingTask?.cancel()
        pingTask = nil

        hostPeers = [:]
        hostKeys = [:]
        hostPeer = nil
        hostName = ""
        joiningHostKey = nil
        memberNonce = nil
        joiningHostNonce = nil
        joiningPasswordKey = nil
        searchName = nil
        searchPassword = nil
        searchFailed = false
        joinStatus = nil
        memberDevices = [:]
        pendingMembers = [:]
        seenMemberKeys = []
        passwordKey = nil
        usesPassword = false
        wrongPasswords = 0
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

    // MARK: - Debug

    #if DEBUG
    /// `-bannerAutoHost` starts hosting and lets every device in without asking; `-bannerAutoJoin`
    /// browses and joins the first host found.
    private func startFromLaunchArguments() {
        let arguments = ProcessInfo.processInfo.arguments
        // -bannerPassword X: host with a password, or join with it
        let password = arguments.firstIndex(of: "-bannerPassword").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        debugPassword = password
        if arguments.contains("-bannerAutoHost") {
            allowsEveryone = password == nil
            startHosting(name: password == nil ? nil : "Test Banner", password: password)
        } else if arguments.contains("-bannerAutoJoin") {
            joinsFirstHost = true
            startBrowsing()
        }
    }
    #endif
}

// MARK: - MultipeerConnectivity Delegates

extension BannerSession: MCSessionDelegate {
    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        Task { @MainActor in
            // Ignore news from a session already replaced or ended
            guard session === self.session else { return }
            self.peerChanged(peerID, to: state)
        }
    }

    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        let received = Date().timeIntervalSinceReferenceDate
        let sessionID = ObjectIdentifier(session)
        // Anything from another session, not sealed with this peer's key, or seen before is dropped
        let opened = linkTable.withLock { table -> (message: Data, isAdmitted: Bool)? in
            guard table.session == sessionID, var link = table.links[peerID],
                  let opened = link.open(data), opened.channel != .join else { return nil }
            table.links[peerID] = link
            return (opened.message, link.isAdmitted)
        }
        guard let opened, let message = BannerMessage.decoded(from: opened.message) else { return }
        if case .ping(let id, let memberSent) = message {
            // Host: answer a member let in at once, here, so the host's time isn't held up waiting
            // for the main actor. Only the host marks a link as let in.
            guard opened.isAdmitted,
                  let reply = BannerMessage.pong(id: id, memberSent: memberSent, hostTime: received).encoded() else { return }
            let sealed = linkTable.withLock { table -> Data? in
                guard table.session == sessionID else { return nil }
                return table.links[peerID]?.seal(reply, on: .unreliable)
            }
            if let sealed { try? session.send(sealed, toPeers: [peerID], with: .unreliable) }
            return
        }
        Task { @MainActor in
            guard session === self.session else { return }
            self.handle(message, from: peerID, receivedAt: received)
        }
    }

    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}

    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}

    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}

    /// Without a security identity there's no certificate to check; who's who is settled by the
    /// join code instead (see BannerCrypto).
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
