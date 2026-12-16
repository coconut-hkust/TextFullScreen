import CommonCrypto
import CryptoKit
import Foundation

/// End-to-end encryption and authentication for banner messages, done by the app itself rather
/// than by MultipeerConnectivity, whose own encryption (DTLS) kept dropping links between devices.
///
/// Each device makes a new Curve25519 key pair whenever it starts hosting or joins a banner.
/// The host puts its public key in its advert; a member sends its public key with its request to
/// join. From the two, host and member each work out the same secret (X25519) without it ever
/// being sent, and from that two keys (HKDF-SHA256): one for messages from host to member, one for
/// messages back. Every message between them, from the join request onwards, is sealed with
/// ChaChaPoly, which rejects anything changed on the way or sealed with another key.
///
/// Each sealed message carries a counter in its nonce, one count per channel, and a message whose
/// count isn't higher than the last one opened is dropped, so nothing recorded can be played back.
/// Messages are padded to a multiple of 512 bytes before sealing, so their size says little about
/// the text inside.
///
/// Anyone nearby can see a host's public key and swap in their own, so the keys alone don't prove
/// who is at the other end. Two authentication modes close that gap:
/// - **Join code:** both devices show a six-digit code worked out from everything each one saw
///   while joining, and the host's owner only lets a device in when the two codes match. Each side
///   commits to a 32-byte random nonce before seeing the other's, so a device in the middle can't
///   grind keys or nonces until the codes match.
/// - **Password (CPace255 PAKE):** host and member map the password (stretched with PBKDF2-SHA256
///   and salted with the host's per-session advert id) to a Curve25519 generator via Elligator 2
///   (`draft-irtf-cfrg-cpace`), run an ephemeral X25519 exchange on that generator, and confirm
///   mutual knowledge of the resulting secret bound to both outer public keys and both nonces.
///   Unlike HMAC-of-PBKDF2, neither a spoofed host nor an active man-in-the-middle gets an offline
///   dictionary-attack oracle: each guess requires an online handshake.
nonisolated enum BannerCrypto {
    typealias KeyPair = Curve25519.KeyAgreement.PrivateKey

    /// Length of a Curve25519 public key (32 bytes).
    static let publicKeyLength = 32
    /// Length of each handshake random nonce (32 bytes).
    static let nonceLength = 32
    /// Length of a SHA-256 commitment to a nonce (32 bytes).
    static let commitmentLength = 32
    /// Length of a CPace255 key-confirmation MAC (32 bytes).
    static let confirmationLength = 32
    /// Length of a salted password-banner name match tag in Bonjour discovery info (16 bytes).
    static let bannerNameTagLength = 16
    /// Minimum password length for Password mode.
    static let minPasswordLength = 6

    private static let salt = Data("TextFullScreen banner key 4".utf8)

    /// The two keys of a link between a host and one member, one for each direction.
    struct Keys: Sendable {
        let hostToMember: SymmetricKey
        let memberToHost: SymmetricKey
    }

    /// The keys shared by a host and one member. `theirs` is the other side's public key; both
    /// sides mix in both public keys in the same order, so they get the same keys.
    static func keys(mine: KeyPair, theirs: Data, hostKey: Data, memberKey: Data) -> Keys? {
        guard theirs.count == publicKeyLength,
              hostKey.count == publicKeyLength,
              memberKey.count == publicKeyLength,
              let their = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: theirs),
              let secret = try? mine.sharedSecretFromKeyAgreement(with: their) else { return nil }
        func derive(_ label: String) -> SymmetricKey {
            secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt,
                                           sharedInfo: Data(label.utf8) + hostKey + memberKey,
                                           outputByteCount: 32)
        }
        return Keys(hostToMember: derive("host to member"), memberToHost: derive("member to host"))
    }

    // MARK: Join code

    /// A new 32-byte random nonce for the join handshake.
    static func randomNonce() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    /// What a member sends in place of its random nonce until the host has sent its own.
    static func commitment(to nonce: Data) -> Data? {
        guard nonce.count == nonceLength else { return nil }
        return Data(SHA256.hash(data: Data("TextFullScreen join commitment 4".utf8) + nonce))
    }

    /// The six-digit code both devices show, such as "042 917", from both public keys and both
    /// 32-byte random nonces as this device saw them. Returns nil if any input has the wrong length.
    static func joinCode(hostKey: Data, memberKey: Data, hostNonce: Data, memberNonce: Data) -> String? {
        guard hostKey.count == publicKeyLength,
              memberKey.count == publicKeyLength,
              hostNonce.count == nonceLength,
              memberNonce.count == nonceLength else { return nil }
        let digest = SHA256.hash(data: Data("TextFullScreen join code 4".utf8) + hostKey + memberKey + hostNonce + memberNonce)
        let value = digest.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % 1_000_000
        let digits = String(format: "%06llu", value)
        return "\(digits.prefix(3)) \(digits.suffix(3))"
    }

    // MARK: Password banner name tag

    /// A salted 16-byte tag advertised in place of the plaintext banner name in Password mode, so
    /// passersby don't see custom banner names while joining devices knowing the name can match it.
    static func bannerNameTag(name: String, advertID: String) -> Data {
        let normalized = name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let keyMaterial = SHA256.hash(data: Data("TextFullScreen banner name tag 4\0".utf8) + Data(normalized.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(advertID.utf8), using: SymmetricKey(data: keyMaterial))
        return Data(mac.prefix(bannerNameTagLength))
    }

    /// Constant-time check that an advert's `tag` matches `name` for `advertID`.
    static func bannerNameMatches(tag: Data, name: String, advertID: String) -> Bool {
        guard tag.count == bannerNameTagLength else { return false }
        return constantTimeEqual(tag, bannerNameTag(name: name, advertID: advertID))
    }

    // MARK: Password (CPace255 PAKE)

    /// Rounds of PBKDF2-HMAC-SHA256 used to stretch the password before CPace255 generator mapping.
    private static let passwordRounds: UInt32 = 200_000

    /// Derives the 32-byte Curve25519 generator point for a password-protected banner using
    /// PBKDF2-SHA256 followed by RFC `draft-irtf-cfrg-cpace` `CPace255` (`calculate_generator`).
    /// Run off the main actor; PBKDF2 takes ~100 ms.
    static func cpaceGenerator(password: String, advertID: String) -> Data? {
        guard password.count >= minPasswordLength else { return nil }
        guard let prs = stretchedPassword(password, salt: advertID) else { return nil }
        let ci = Data("TextFullScreen banner v4".utf8)
        let sid = Data(advertID.utf8)
        let generator = cpace255CalculateGenerator(prs: prs, ci: ci, sid: sid)
        guard generator.count == publicKeyLength, generator.contains(where: { $0 != 0 }) else { return nil }
        return generator
    }

    /// Computes a CPace255 ephemeral public point `scalar * generator` via CryptoKit X25519.
    static func cpacePublicPoint(scalar: KeyPair, generator: Data) -> Data? {
        guard generator.count == publicKeyLength,
              let genPub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: generator),
              let point = try? scalar.sharedSecretFromKeyAgreement(with: genPub) else { return nil }
        return point.withUnsafeBytes { Data($0) }
    }

    /// Computes the CPace255 shared secret `scalar * peerPoint` via CryptoKit X25519, rejecting
    /// low-order and all-zero points automatically.
    static func cpaceSharedSecret(scalar: KeyPair, peerPoint: Data) -> SharedSecret? {
        guard peerPoint.count == publicKeyLength,
              let peerPub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: peerPoint) else { return nil }
        return try? scalar.sharedSecretFromKeyAgreement(with: peerPub)
    }

    /// Mutual key-confirmation MACs derived from the CPace255 shared secret and bound to every
    /// handshake value (`hostKey`, `memberKey`, `hostNonce`, `memberNonce`, `hostPoint`, `memberPoint`).
    static func pakeConfirmations(
        sharedSecret: SharedSecret,
        hostKey: Data,
        memberKey: Data,
        hostNonce: Data,
        memberNonce: Data,
        hostPoint: Data,
        memberPoint: Data
    ) -> (host: Data, member: Data)? {
        guard hostKey.count == publicKeyLength,
              memberKey.count == publicKeyLength,
              hostNonce.count == nonceLength,
              memberNonce.count == nonceLength,
              hostPoint.count == publicKeyLength,
              memberPoint.count == publicKeyLength else { return nil }
        let transcript = hostKey + memberKey + hostNonce + memberNonce + hostPoint + memberPoint
        let confirmKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data("TextFullScreen CPace255 confirm 4".utf8),
            sharedInfo: transcript,
            outputByteCount: 32
        )
        let hostMAC = Data(HMAC<SHA256>.authenticationCode(for: Data("host".utf8), using: confirmKey))
        let memberMAC = Data(HMAC<SHA256>.authenticationCode(for: Data("member".utf8), using: confirmKey))
        return (host: hostMAC, member: memberMAC)
    }

    /// Constant-time equality comparison for fixed-length MACs and tags.
    static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(lhs, rhs) { diff |= a ^ b }
        return diff == 0
    }

    private static func stretchedPassword(_ password: String, salt: String) -> Data? {
        let passwordBytes = Array(password.precomposedStringWithCanonicalMapping.utf8)
        let saltBytes = Array("TextFullScreen banner password 4 \(salt)".utf8)
        guard !passwordBytes.isEmpty else { return nil }
        var derived = [UInt8](repeating: 0, count: 32)
        let status = passwordBytes.withUnsafeBufferPointer { pw in
            pw.withMemoryRebound(to: CChar.self) { cChars in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    cChars.baseAddress, cChars.count,
                    saltBytes, saltBytes.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    passwordRounds,
                    &derived, derived.count
                )
            }
        }
        guard status == kCCSuccess else { return nil }
        return Data(derived)
    }

    /// RFC `draft-irtf-cfrg-cpace` `calculate_generator` for `CPace255` (SHA-512 + Elligator 2).
    static func cpace255CalculateGenerator(prs: Data, ci: Data, sid: Data) -> Data {
        let dsi = Data("CPace255".utf8)
        let sInBytes = 128 // SHA-512 input block size
        let lenPrefix = lvCat([dsi, prs]).count
        let zpadLen = max(0, sInBytes - 1 - lenPrefix)
        let zpad = Data(count: zpadLen)
        let genStr = lvCat([dsi, prs, zpad, ci, sid])
        let hash = Data(SHA512.hash(data: genStr).prefix(32))
        return Field25519.elligator2(hash)
    }

    /// Length-value concatenation using ULEB128 length prefixes per `draft-irtf-cfrg-cpace`.
    private static func lvCat(_ parts: [Data]) -> Data {
        var out = Data()
        for part in parts {
            var n = part.count
            repeat {
                var byte = UInt8(n & 0x7F)
                n >>= 7
                if n != 0 { byte |= 0x80 }
                out.append(byte)
            } while n != 0
            out.append(part)
        }
        return out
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

    // MARK: Constant-time GF(2^255 - 19) Elligator 2 (CPace255)

    /// Constant-time field arithmetic over GF(2^255 - 19) using 16 signed 64-bit limbs (radix 2^16),
    /// used solely to map a 32-byte hash to a Curve25519 Montgomery u-coordinate via Elligator 2.
    enum Field25519 {
        private static let curveA: Int64 = 486662

        private static func carry(_ o: inout [Int64]) {
            for i in 0..<16 {
                o[i] += 1 << 16
                let c = o[i] >> 16
                o[(i + 1) & 15] += (c - 1) * (i == 15 ? 38 : 1)
                o[i] -= c << 16
            }
        }

        private static func cswap(_ p: inout [Int64], _ q: inout [Int64], _ b: Int64) {
            let mask = ~((b & 1) &- 1)
            for i in 0..<16 {
                let t = mask & (p[i] ^ q[i])
                p[i] ^= t
                q[i] ^= t
            }
        }

        private static func add(_ a: [Int64], _ b: [Int64]) -> [Int64] {
            var o = [Int64](repeating: 0, count: 16)
            for i in 0..<16 { o[i] = a[i] + b[i] }
            return o
        }

        private static func sub(_ a: [Int64], _ b: [Int64]) -> [Int64] {
            var o = [Int64](repeating: 0, count: 16)
            for i in 0..<16 { o[i] = a[i] - b[i] }
            return o
        }

        private static func mul(_ a: [Int64], _ b: [Int64]) -> [Int64] {
            var t = [Int64](repeating: 0, count: 31)
            for i in 0..<16 {
                for j in 0..<16 {
                    t[i + j] += a[i] * b[j]
                }
            }
            for i in 0..<15 { t[i] += 38 * t[i + 16] }
            var o = Array(t[0..<16])
            carry(&o)
            carry(&o)
            return o
        }

        private static func sq(_ a: [Int64]) -> [Int64] {
            mul(a, a)
        }

        /// Modular inverse: a^(p - 2) mod p, where p - 2 = 2^255 - 21.
        private static func inv(_ i: [Int64]) -> [Int64] {
            var c = i
            for a in stride(from: 253, through: 0, by: -1) {
                c = sq(c)
                if a != 2 && a != 4 { c = mul(c, i) }
            }
            return c
        }

        /// Legendre symbol: a^((p - 1) / 2) mod p, where (p - 1) / 2 = 2^254 - 10.
        private static func legendre(_ i: [Int64]) -> [Int64] {
            var c = i
            for a in stride(from: 252, through: 0, by: -1) {
                c = sq(c)
                if a != 3 && a != 0 { c = mul(c, i) }
            }
            return c
        }

        private static func unpack(_ bytes: Data) -> [Int64] {
            let bytes = Data(bytes)
            var o = [Int64](repeating: 0, count: 16)
            for i in 0..<16 {
                o[i] = Int64(bytes[2 * i]) + (Int64(bytes[2 * i + 1]) << 8)
            }
            o[15] &= 0x7FFF
            return o
        }

        private static func pack(_ n: [Int64]) -> Data {
            var t = n
            carry(&t)
            carry(&t)
            carry(&t)
            var m = [Int64](repeating: 0, count: 16)
            for _ in 0..<2 {
                m[0] = t[0] - 0xFFED
                for i in 1..<15 {
                    m[i] = t[i] - 0xFFFF - ((m[i - 1] >> 16) & 1)
                    m[i - 1] &= 0xFFFF
                }
                m[15] = t[15] - 0x7FFF - ((m[14] >> 16) & 1)
                let b = (m[15] >> 16) & 1
                m[14] &= 0xFFFF
                cswap(&t, &m, 1 - b)
            }
            var out = Data(count: 32)
            for i in 0..<16 {
                out[2 * i] = UInt8(t[i] & 0xFF)
                out[2 * i + 1] = UInt8((t[i] >> 8) & 0xFF)
            }
            return out
        }

        private static func fromInt(_ value: Int64) -> [Int64] {
            var o = [Int64](repeating: 0, count: 16)
            o[0] = value
            carry(&o)
            carry(&o)
            return o
        }

        /// Constant-time Elligator 2 map (Z = 2, A = 486662) from 32 uniform bytes to a
        /// Curve25519 Montgomery u-coordinate (32 little-endian bytes).
        static func elligator2(_ uniform32: Data) -> Data {
            precondition(uniform32.count == 32)
            let r = unpack(uniform32)
            let one = fromInt(1)
            let two = fromInt(2)
            let a = fromInt(curveA)
            let negA = sub([Int64](repeating: 0, count: 16), a)

            // d = 1 + 2*r^2 (never zero in GF(2^255 - 19) since -1/2 is non-square)
            let d = add(one, mul(two, sq(r)))
            var v = mul(negA, inv(d))
            let v2 = sq(v)
            let rhs = add(add(mul(v2, v), mul(a, v2)), v)
            let eBytes = pack(legendre(rhs))

            // Non-square iff e == p - 1 (0xec, 0xff * 30, 0x7f)
            var diff: UInt8 = eBytes[0] ^ 0xEC
            for i in 1..<31 { diff |= eBytes[i] ^ 0xFF }
            diff |= eBytes[31] ^ 0x7F
            let isNonSquare: Int64 = (Int64(diff) &- 1) >> 63 & 1
            var alt = sub(negA, v)
            cswap(&v, &alt, isNonSquare)
            return pack(v)
        }
    }
}
