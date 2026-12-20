import Foundation
#if canImport(CommonCrypto)
import CommonCrypto
#else
import CryptoSwift
#endif

public enum ProtectedPresentation {
    public enum Failure: LocalizedError {
        case invalid, unsupported
        public var errorDescription: String? {
            switch self {
            case .invalid: String(localized: "Open.InvalidPassword", bundle: .engine)
            case .unsupported: String(localized: "Open.UnsupportedProtection", bundle: .engine)
            }
        }
    }

    public static func requiresPassword(_ data: Data) -> Bool {
        CompoundDocument.matches(data) && (try? CompoundDocument(data).streams["EncryptedPackage"]) != nil
    }

    public static func open(_ data: Data, password: String) throws -> Data {
        let streams = try CompoundDocument(data).streams
        guard let info = streams["EncryptionInfo"], info.starts(with: [4, 0, 4, 0]), info.count > 8,
              let payload = streams["EncryptedPackage"], payload.count >= 24 else { throw Failure.unsupported }
        let root = try XMLLite.parse(Data(info.dropFirst(8)))
        guard let format = root.firstChild(named: "keyData"), let integrity = root.firstChild(named: "dataIntegrity"),
              let encrypted = root.firstChild(named: "keyEncryptors")?.children.first(where: {
                  $0.attribute("uri") == "http://schemas.microsoft.com/office/2006/keyEncryptor/password"
              })?.firstChild(named: "encryptedKey"),
              let spins = encrypted.attribute("spinCount").flatMap(Int.init), (1...1_000_000).contains(spins),
              supported(format), supported(encrypted) else { throw Failure.unsupported }
        func supported(_ node: XMLElement) -> Bool {
            let required = ["cipherAlgorithm": "AES", "cipherChaining": "ChainingModeCBC", "keyBits": "256",
                            "blockSize": "16", "hashAlgorithm": "SHA512", "hashSize": "64"]
            return required.allSatisfy { node.attribute($0.key) == $0.value }
        }
        func field(_ node: XMLElement, _ name: String, _ length: Int) throws -> [UInt8] {
            guard let text = node.attribute(name), let bytes = Data(base64Encoded: text), bytes.count == length else { throw Failure.invalid }
            return Array(bytes)
        }
        func littleEndian(_ index: Int) -> [UInt8] { withUnsafeBytes(of: UInt32(index).littleEndian) { Array($0) } }
        func matches(_ a: [UInt8], _ b: [UInt8]) -> Bool {
            a.count == b.count && zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
        }
        let salt = try field(encrypted, "saltValue", 16)
        var digest = hash(salt + password.utf16.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8($0 >> 8)] })
        for i in 0..<spins { digest = hash(littleEndian(i) + digest) }
        func unlock(_ name: String, _ length: Int, _ block: [UInt8]) throws -> [UInt8] {
            try decrypt(field(encrypted, name, length), key: Array(hash(digest + block).prefix(32)), iv: salt)
        }
        let verifier = try unlock("encryptedVerifierHashInput", 16, [0xfe,0xa7,0xd2,0x76,0x3b,0x4b,0x9e,0x79])
        let expected = try unlock("encryptedVerifierHashValue", 64, [0xd7,0xaa,0x0f,0x6d,0x30,0x61,0x34,0x4e])
        guard matches(hash(verifier), expected) else { throw Failure.invalid }
        let key = try unlock("encryptedKeyValue", 32, [0x14,0x6e,0x0b,0xe7,0xab,0xac,0xd0,0xd6])
        let packageSalt = try field(format, "saltValue", 16)
        func iv(_ block: [UInt8]) -> [UInt8] { Array(hash(packageSalt + block).prefix(16)) }
        let macKey = try decrypt(field(integrity, "encryptedHmacKey", 64), key: key, iv: iv([0x5f,0xb2,0xad,0x01,0x0c,0xb9,0xe1,0xf6]))
        let mac = try decrypt(field(integrity, "encryptedHmacValue", 64), key: key, iv: iv([0xa0,0x67,0x7f,0x02,0xb2,0x2c,0x84,0x33]))
        guard try matches(authenticate(payload, key: macKey), mac) else { throw Failure.invalid }
        let length = payload.prefix(8).reversed().reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard length > 0, length <= UInt64(payload.count - 8), (Int(length) + 15) / 16 * 16 == payload.count - 8 else { throw Failure.invalid }
        var result = Data()
        for start in stride(from: 8, to: payload.count, by: 4096) {
            let end = min(start + 4096, payload.count)
            let plain = try decrypt(Array(payload[start..<end]), key: key, iv: iv(littleEndian((start - 8) / 4096)))
            result.append(contentsOf: plain.prefix(Int(length) - result.count))
        }
        return result
    }

    private static func hash(_ bytes: [UInt8]) -> [UInt8] {
        #if canImport(CommonCrypto)
        var digest = [UInt8](repeating: 0, count: 64)
        _ = CC_SHA512(bytes, CC_LONG(bytes.count), &digest)
        return digest
        #else
        return Digest.sha512(bytes)
        #endif
    }

    private static func authenticate(_ data: Data, key: [UInt8]) throws -> [UInt8] {
        #if canImport(CommonCrypto)
        var mac = [UInt8](repeating: 0, count: 64)
        data.withUnsafeBytes { CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA512), key, key.count, $0.baseAddress, data.count, &mac) }
        return mac
        #else
        return try HMAC(key: key, variant: .sha2(.sha512)).authenticate(Array(data))
        #endif
    }

    private static func decrypt(_ bytes: [UInt8], key: [UInt8], iv: [UInt8]) throws -> [UInt8] {
        #if canImport(CommonCrypto)
        var plain = [UInt8](repeating: 0, count: bytes.count)
        var length = 0
        let status = CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), 0, key, key.count, iv,
                             bytes, bytes.count, &plain, bytes.count, &length)
        guard status == kCCSuccess, length == bytes.count else { throw Failure.invalid }
        return plain
        #else
        return try AES(key: key, blockMode: CBC(iv: iv), padding: .noPadding).decrypt(bytes)
        #endif
    }
}
