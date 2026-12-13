import CryptoKit
import Foundation

/// End-to-end encryption for banner messages, done by the app itself rather than by
/// MultipeerConnectivity, whose own encryption (DTLS) kept dropping links between devices.
///
/// Each device makes a new Curve25519 key pair whenever it starts hosting or looking for banners.
/// The host puts its public key in its advert; a member sends its public key with its request to
/// join. From the two, host and member each work out the same secret key (X25519, then HKDF-SHA256)
/// without it ever being sent. Every message between them, from the member's details in the join
/// request onwards, is sealed with ChaChaPoly under that key, which also rejects anything changed
/// on the way or sealed with a different key.
nonisolated enum BannerCrypto {
    typealias KeyPair = Curve25519.KeyAgreement.PrivateKey

    /// Length of a Curve25519 public key, which starts a join request.
    static let publicKeyLength = 32

    private static let salt = Data("TextFullScreen banner key 1".utf8)

    /// The secret key shared by a host and one member. `theirs` is the other side's public key;
    /// both sides mix in both public keys in the same order, so they get the same key.
    static func sharedKey(mine: KeyPair, theirs: Data, hostKey: Data, memberKey: Data) -> SymmetricKey? {
        guard let their = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: theirs),
              let secret = try? mine.sharedSecretFromKeyAgreement(with: their) else { return nil }
        return secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt,
                                              sharedInfo: hostKey + memberKey, outputByteCount: 32)
    }

    /// Encrypts and seals `data`, with a new random nonce each time.
    static func seal(_ data: Data, with key: SymmetricKey) -> Data? {
        try? ChaChaPoly.seal(data, using: key).combined
    }

    /// The original data, or nil if it was changed or sealed with another key.
    static func open(_ data: Data, with key: SymmetricKey) -> Data? {
        guard let box = try? ChaChaPoly.SealedBox(combined: data) else { return nil }
        return try? ChaChaPoly.open(box, using: key)
    }
}
