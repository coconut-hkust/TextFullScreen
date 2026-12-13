import CommonCrypto
import CryptoKit
import Foundation

/// End-to-end encryption for banner messages, done by the app itself rather than by
/// MultipeerConnectivity, whose own encryption (DTLS) kept dropping links between devices.
///
/// Each device makes a new Curve25519 key pair whenever it starts hosting or looking for banners.
/// The host puts its public key in its advert; a member sends its public key with its request to
/// join. From the two, host and member each work out the same secret (X25519) without it ever
/// being sent, and from that two keys (HKDF-SHA256): one for messages from host to member, one for
/// messages back. Every message between them, from the member's details in the join request
/// onwards, is sealed with ChaChaPoly, which rejects anything changed on the way or sealed with
/// another key.
///
/// Each sealed message carries a counter in its nonce, one count per channel, and a message whose
/// count isn't higher than the last one opened is dropped, so nothing recorded can be played back.
/// Messages are padded to a multiple of 512 bytes before sealing, so their size says little about
/// the text inside.
///
/// Anyone nearby can see a host's public key and swap in their own, so the keys alone don't prove
/// who is at the other end. That's what the join code is for: both devices show a six-digit code
/// worked out from everything each one saw while joining, and the host's owner only lets a device
/// in when the two codes match. A device in the middle would see different keys on each side, and
/// so make two different codes. Each side commits to a random number before seeing the other's,
/// so a device in the middle can't try keys until the codes happen to match.
///
/// A banner can use a password instead of codes. Host and member each turn the password into a key
/// (PBKDF2-SHA256, salted with the host's advert id), and each proves it has that key with a
/// keyed hash (HMAC-SHA256) over the same things the join code is made from. A device in the middle
/// sees different keys on each side, so it can't pass either proof on, and without the password it
/// can't make its own. The member proves itself first, and the host only answers with its own
/// proof once the member's is right, so a fake banner learns nothing it can check guesses against
/// by asking. (A fake banner that someone tries to join does get that device's proof, and could
/// guess at it offline; the slow key derivation makes that slow, and a long password makes it
/// hopeless.)
nonisolated enum BannerCrypto {
    typealias KeyPair = Curve25519.KeyAgreement.PrivateKey

    /// Length of a Curve25519 public key, which starts a join request.
    static let publicKeyLength = 32

    private static let salt = Data("TextFullScreen banner key 2".utf8)

    /// The two keys of a link between a host and one member, one for each direction.
    struct Keys: Sendable {
        let hostToMember: SymmetricKey
        let memberToHost: SymmetricKey
    }

    /// The keys shared by a host and one member. `theirs` is the other side's public key; both
    /// sides mix in both public keys in the same order, so they get the same keys.
    static func keys(mine: KeyPair, theirs: Data, hostKey: Data, memberKey: Data) -> Keys? {
        guard let their = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: theirs),
              let secret = try? mine.sharedSecretFromKeyAgreement(with: their) else { return nil }
        func derive(_ label: String) -> SymmetricKey {
            secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt,
                                           sharedInfo: Data(label.utf8) + hostKey + memberKey,
                                           outputByteCount: 32)
        }
        return Keys(hostToMember: derive("host to member"), memberToHost: derive("member to host"))
    }

    // MARK: Join code

    /// A new random number for the join code.
    static func randomNonce() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    /// What a member sends in place of its random number, until the host has sent its own.
    static func commitment(to nonce: Data) -> Data {
        Data(SHA256.hash(data: Data("TextFullScreen join commitment".utf8) + nonce))
    }

    /// The six-digit code both devices show, such as "042 917", from both public keys and both
    /// random numbers as this device saw them.
    static func joinCode(hostKey: Data, memberKey: Data, hostNonce: Data, memberNonce: Data) -> String {
        let digest = SHA256.hash(data: Data("TextFullScreen join code".utf8) + hostKey + memberKey + hostNonce + memberNonce)
        let value = digest.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % 1_000_000
        let digits = String(format: "%06llu", value)
        return "\(digits.prefix(3)) \(digits.suffix(3))"
    }

    // MARK: Password

    /// Rounds of PBKDF2: about a tenth of a second on a phone, once per banner or try to join.
    private static let passwordRounds: UInt32 = 200_000

    /// The key made from a banner's password. `salt` is the host's advert id, new each time it
    /// starts hosting, so nothing worked out for one banner helps with another.
    static func passwordKey(_ password: String, salt: String) -> SymmetricKey? {
        let password = Array(password.precomposedStringWithCanonicalMapping.utf8)
        let salt = Array("TextFullScreen banner password \(salt)".utf8)
        guard !password.isEmpty else { return nil }
        var key = [UInt8](repeating: 0, count: 32)
        let status = password.withUnsafeBufferPointer { password in
            password.withMemoryRebound(to: CChar.self) { password in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password.baseAddress, password.count,
                                     salt, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                                     passwordRounds, &key, key.count)
            }
        }
        guard status == kCCSuccess else { return nil }
        return SymmetricKey(data: key)
    }

    /// Which side a password proof comes from, so one side's proof can't be sent back as the other's.
    enum Side: String, Sendable {
        case host, member
    }

    /// Proof that `side` knows the password, tied to this one join.
    static func passwordProof(key: SymmetricKey, side: Side, hostKey: Data, memberKey: Data,
                              hostNonce: Data, memberNonce: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(
            for: proofInput(side: side, hostKey: hostKey, memberKey: memberKey, hostNonce: hostNonce, memberNonce: memberNonce),
            using: key))
    }

    /// Checks a proof from the other side, taking the same time whatever it holds.
    static func passwordProofIsValid(_ proof: Data, key: SymmetricKey, side: Side, hostKey: Data, memberKey: Data,
                                     hostNonce: Data, memberNonce: Data) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(
            proof,
            authenticating: proofInput(side: side, hostKey: hostKey, memberKey: memberKey, hostNonce: hostNonce, memberNonce: memberNonce),
            using: key)
    }

    private static func proofInput(side: Side, hostKey: Data, memberKey: Data, hostNonce: Data, memberNonce: Data) -> Data {
        Data("TextFullScreen password proof from \(side.rawValue)".utf8) + hostKey + memberKey + hostNonce + memberNonce
    }

    // MARK: Sealing

    /// Each channel counts its messages separately, as messages sent unreliably may arrive out of
    /// order with those sent reliably.
    enum Channel: UInt8, Sendable {
        /// The request to join, sealed into the invitation.
        case join = 1
        /// Messages sent reliably, which arrive in order.
        case reliable = 2
        /// Clock pings and their answers, sent unreliably.
        case unreliable = 3
    }

    /// One side of a link: the keys it seals and opens with, and the counts that keep messages
    /// from being played back.
    struct Link: Sendable {
        private let sealKey: SymmetricKey
        private let openKey: SymmetricKey
        private var sent: [Channel: UInt64] = [:]
        private var opened: [Channel: UInt64] = [:]
        /// Host: whether this member was let in, so its clock pings are answered.
        var isAdmitted = false

        init(keys: Keys, isHost: Bool) {
            sealKey = isHost ? keys.hostToMember : keys.memberToHost
            openKey = isHost ? keys.memberToHost : keys.hostToMember
        }

        /// `message`, padded and sealed with the next count on `channel`.
        mutating func seal(_ message: Data, on channel: Channel) -> Data? {
            let count = (sent[channel] ?? 0) + 1
            sent[channel] = count
            guard let nonce = try? ChaChaPoly.Nonce(data: BannerCrypto.nonce(channel: channel, count: count)) else { return nil }
            return try? ChaChaPoly.seal(BannerCrypto.padded(message), using: sealKey, nonce: nonce).combined
        }

        /// The original message and its channel, or nil if it was changed, sealed with another key,
        /// or already seen (or older than one already seen) on its channel.
        mutating func open(_ data: Data) -> (message: Data, channel: Channel)? {
            let data = Data(data)
            guard data.count >= 12 + 16,
                  data.prefix(3).allSatisfy({ $0 == 0 }),
                  let channel = Channel(rawValue: data[3]) else { return nil }
            let count = data[4..<12].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            guard count > (opened[channel] ?? 0),
                  let box = try? ChaChaPoly.SealedBox(combined: data),
                  let plain = try? ChaChaPoly.open(box, using: openKey),
                  let message = BannerCrypto.unpadded(plain) else { return nil }
            opened[channel] = count
            return (message, channel)
        }
    }

    /// The 12-byte nonce: three zero bytes, the channel, then the count, most significant byte first.
    private static func nonce(channel: Channel, count: UInt64) -> Data {
        var nonce = Data([0, 0, 0, channel.rawValue])
        withUnsafeBytes(of: count.bigEndian) { nonce.append(contentsOf: $0) }
        return nonce
    }

    // MARK: Padding

    private static let padBlock = 512

    /// The message's length (4 bytes), the message, then zeros up to a multiple of 512 bytes.
    private static func padded(_ message: Data) -> Data {
        var out = Data()
        withUnsafeBytes(of: UInt32(clamping: message.count).bigEndian) { out.append(contentsOf: $0) }
        out.append(message)
        let total = (out.count + padBlock - 1) / padBlock * padBlock
        out.append(Data(count: total - out.count))
        return out
    }

    private static func unpadded(_ data: Data) -> Data? {
        let data = Data(data)
        guard data.count >= 4 else { return nil }
        let length = Int(data.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        guard length <= data.count - 4 else { return nil }
        return data.subdata(in: 4..<(4 + length))
    }
}
