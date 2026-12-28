import CryptoKit
import CommonCrypto
import Foundation

public struct SyncCryptoEnvelope: Codable, Equatable, Sendable {
    public var format: String
    public var kdf: String
    public var iterations: Int
    public var salt: String
    public var nonce: String
    public var ciphertext: String
    public var tag: String

    public init(format: String = SyncCryptoEnvelope.formatName, kdf: String = "pbkdf2-hmac-sha256",
                iterations: Int = SyncCrypto.defaultIterations, salt: String, nonce: String,
                ciphertext: String, tag: String) {
        self.format = format; self.kdf = kdf; self.iterations = iterations
        self.salt = salt; self.nonce = nonce; self.ciphertext = ciphertext; self.tag = tag
    }

    public static let formatName = "sbmbsync-aes256gcm-v1"
}

public enum SyncCryptoError: Error, Equatable, Sendable {
    case randomGenerationFailed(OSStatus)
}

public enum SyncCrypto {
    public static let defaultIterations = 100_000
    static let minAcceptableIterations = 1_000
    static let maxAcceptableIterations = 5_000_000

    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func encrypt(_ plaintext: Data, passphrase: String) throws -> Data {
        guard !passphrase.isEmpty else { throw CloudSyncError.missingPassphrase }
        let salt = try randomBytes(16); let nonceBytes = try randomBytes(12)
        let key = try deriveKey(passphrase: passphrase, salt: salt, iterations: defaultIterations)
        let sealed = try AES.GCM.seal(plaintext, using: SymmetricKey(data: key), nonce: AES.GCM.Nonce(data: nonceBytes))
        guard let tagData = sealed.tag as Data? else { throw CloudSyncError.decryptionFailed }
        let envelope = SyncCryptoEnvelope(
            salt: salt.base64EncodedString(), nonce: nonceBytes.base64EncodedString(),
            ciphertext: sealed.ciphertext.base64EncodedString(), tag: tagData.base64EncodedString())
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        return try enc.encode(envelope)
    }

    public static func decrypt(_ envelopeData: Data, passphrase: String) throws -> Data {
        guard !passphrase.isEmpty else { throw CloudSyncError.missingPassphrase }
        let envelope: SyncCryptoEnvelope
        do { envelope = try JSONDecoder().decode(SyncCryptoEnvelope.self, from: envelopeData) }
        catch { throw CloudSyncError.decryptionFailed }
        guard envelope.format == SyncCryptoEnvelope.formatName,
              envelope.kdf == "pbkdf2-hmac-sha256",
              envelope.iterations >= minAcceptableIterations,
              envelope.iterations <= maxAcceptableIterations else {
            throw CloudSyncError.decryptionFailed
        }
        guard let salt = Data(base64Encoded: envelope.salt),
              let nonceData = Data(base64Encoded: envelope.nonce),
              let ct = Data(base64Encoded: envelope.ciphertext),
              let tag = Data(base64Encoded: envelope.tag),
              nonceData.count == 12, tag.count == 16 else { throw CloudSyncError.decryptionFailed }
        let key = try deriveKey(passphrase: passphrase, salt: salt, iterations: envelope.iterations)
        do {
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonceData), ciphertext: ct, tag: tag)
            return try AES.GCM.open(box, using: SymmetricKey(data: key))
        } catch {
            throw CloudSyncError.decryptionFailed
        }
    }

    static func randomBytes(_ count: Int, generator: ((Int, UnsafeMutableRawPointer) -> OSStatus)? = nil) throws -> Data {
        guard count > 0 else { return Data() }
        var bytes = [UInt8](repeating: 0, count: count)
        let status = bytes.withUnsafeMutableBytes { buffer in
            if let generator { return generator(count, buffer.baseAddress!) }
            return SecRandomCopyBytes(kSecRandomDefault, count, buffer.baseAddress!)
        }
        guard status == errSecSuccess else { throw SyncCryptoError.randomGenerationFailed(status) }
        return Data(bytes)
    }

    private static func deriveKey(passphrase: String, salt: Data, iterations: Int) throws -> Data {
        guard let pwData = passphrase.data(using: .utf8) else { throw CloudSyncError.missingPassphrase }
        var derived = [UInt8](repeating: 0, count: 32)
        let status = salt.withUnsafeBytes { saltPtr in
            pwData.withUnsafeBytes { pwPtr in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2), pwPtr.baseAddress!.assumingMemoryBound(to: CChar.self), pwData.count,
                    saltPtr.baseAddress!.assumingMemoryBound(to: UInt8.self), salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations), &derived, derived.count)
            }
        }
        guard status == kCCSuccess else { throw CloudSyncError.decryptionFailed }
        return Data(derived)
    }
}
