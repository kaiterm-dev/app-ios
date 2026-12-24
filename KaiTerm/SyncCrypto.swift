import CommonCrypto
import CryptoKit
import Foundation
import KaiTermShared
import Security

extension Data {
    init(_ array: KotlinByteArray) {
        self.init((0..<Int(array.size)).map { UInt8(bitPattern: array.get(index: Int32($0))) })
    }

    var kotlinBytes: KotlinByteArray {
        let array = KotlinByteArray(size: Int32(count))
        for (index, byte) in enumerated() { array.set(index: Int32(index), value: Int8(bitPattern: byte)) }
        return array
    }
}

/// CryptoKit and CommonCrypto behind the shared sync cipher, so iOS reads and writes exactly the formats the other apps do.
final class AppleCryptoPlatform: NSObject, CryptoPlatform {
    func pbkdf2Sha256(password: KotlinByteArray, salt: KotlinByteArray, iterations: Int32) throws -> KotlinByteArray {
        let passwordBytes = Data(password), saltBytes = Data(salt)
        var key = Data(count: 32)
        let status = key.withUnsafeMutableBytes { keyBuffer in
            saltBytes.withUnsafeBytes { saltBuffer in
                passwordBytes.withUnsafeBytes { passwordBuffer in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), passwordBuffer.bindMemory(to: Int8.self).baseAddress, passwordBytes.count,
                                         saltBuffer.bindMemory(to: UInt8.self).baseAddress, saltBytes.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                                         UInt32(iterations), keyBuffer.bindMemory(to: UInt8.self).baseAddress, 32)
                }
            }
        }
        guard status == kCCSuccess else { throw SyncError.message("Could not derive the encryption key.") }
        return key.kotlinBytes
    }

    func aesGcmEncrypt(key: KotlinByteArray, iv: KotlinByteArray, plaintext: KotlinByteArray) throws -> KotlinByteArray {
        let sealed = try AES.GCM.seal(Data(plaintext), using: SymmetricKey(data: Data(key)), nonce: AES.GCM.Nonce(data: Data(iv)))
        return (sealed.ciphertext + sealed.tag).kotlinBytes
    }

    func aesGcmDecrypt(key: KotlinByteArray, iv: KotlinByteArray, ciphertextAndTag: KotlinByteArray) throws -> KotlinByteArray {
        let data = Data(ciphertextAndTag)
        guard data.count >= 16 else { throw SyncError.message("Encrypted data is malformed.") }
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: Data(iv)), ciphertext: data.prefix(data.count - 16), tag: data.suffix(16))
        return try AES.GCM.open(box, using: SymmetricKey(data: Data(key))).kotlinBytes
    }

    func randomBytes(count: Int32) throws -> KotlinByteArray {
        var data = Data(count: Int(count))
        let status = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, Int(count), $0.baseAddress!) }
        guard status == errSecSuccess else { throw SyncError.message("Could not create random data.") }
        return data.kotlinBytes
    }

    func sha256(data: KotlinByteArray) throws -> KotlinByteArray {
        Data(SHA256.hash(data: Data(data))).kotlinBytes
    }
}
