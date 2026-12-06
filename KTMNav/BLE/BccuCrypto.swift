import Foundation
import CommonCrypto
import CryptoKit

/// BCCU session crypto, ported byte-exactly from the Android reference
/// (`ble/BccuCrypto.kt`). All buffers are `[UInt8]` to avoid `Data` slice-index pitfalls.
enum BccuCrypto {

    enum CryptoError: Error { case badLength, ccError(Int32) }

    static func randomBytes(_ n: Int) -> [UInt8] {
        var g = SystemRandomNumberGenerator()
        return (0..<n).map { _ in UInt8.random(in: 0...255, using: &g) }
    }

    /// Raw AES-128-CBC, no padding. `input.count` must be a multiple of 16.
    static func aes(_ input: [UInt8], key: [UInt8], iv: [UInt8], encrypt: Bool) throws -> [UInt8] {
        guard input.count % kCCBlockSizeAES128 == 0, key.count == 16, iv.count == 16 else {
            throw CryptoError.badLength
        }
        var out = [UInt8](repeating: 0, count: input.count + kCCBlockSizeAES128)
        let outCapacity = out.count
        var moved = 0
        let status = CCCrypt(
            CCOperation(encrypt ? kCCEncrypt : kCCDecrypt),
            CCAlgorithm(kCCAlgorithmAES),
            CCOptions(0), // CBC, no padding
            key, key.count,
            iv,
            input, input.count,
            &out, outCapacity,
            &moved
        )
        guard status == kCCSuccess else { throw CryptoError.ccError(status) }
        return Array(out.prefix(moved))
    }

    // MARK: Data-plane framing: [16 random][payload][random fill][padLen]

    static func frame(_ data: [UInt8]) -> [UInt8] {
        let padLen = 16 - (data.count % 16)
        let total = data.count + 16 + padLen
        var out = randomBytes(16) + data
        let fillLen = total - 1 - out.count
        if fillLen > 0 { out += randomBytes(fillLen) }
        out.append(UInt8(padLen))
        return out
    }

    static func unframe(_ data: [UInt8]) -> [UInt8] {
        guard data.count > 16, let last = data.last else { return [] }
        let body = Array(data[16...])
        let end = max(body.count - Int(last), 0)
        return Array(body.prefix(end))
    }

    static func encryptData(_ payload: [UInt8], key: [UInt8], iv: [UInt8]) throws -> [UInt8] {
        try aes(frame(payload), key: key, iv: iv, encrypt: true)
    }

    static func decryptData(_ message: [UInt8], key: [UInt8], iv: [UInt8]) throws -> [UInt8] {
        unframe(try aes(message, key: key, iv: iv, encrypt: false))
    }

    // MARK: Handshake

    /// 16-byte control message: random, byte[2]=0xFF marker, byte[4]=command, byte[6]=0x01 version.
    static func controlMessage(_ command: UInt8) -> [UInt8] {
        var m = randomBytes(16)
        m[2] = 0xFF
        m[4] = command
        m[6] = 0x01
        return m
    }

    /// Mix bike nonce m1 and our nonce m2 into the temporary IV + secret.
    static func tempIvAndSecret(m1: [UInt8], m2: [UInt8]) -> (iv: [UInt8], secret: [UInt8]) {
        var iv = [UInt8](repeating: 0, count: 16)
        var secret = [UInt8](repeating: 0, count: 16)
        for i in 0..<8 {
            iv[i] = m1[8 + i]
            iv[8 + i] = m2[i]
            secret[i] = m2[8 + i]
            secret[8 + i] = m1[i]
        }
        return (iv, secret)
    }

    /// Bytes [8,16) of the decrypted challenge mirrored into a 16-byte palindrome.
    static func mirrored(_ challenge: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 16)
        for i in 0..<8 {
            out[i] = challenge[8 + i]
            out[15 - i] = challenge[8 + i]
        }
        return out
    }

    /// 16 rotating session keys: 4 cyclic rotations of (challenge, mirrored, tempIv, tempSecret),
    /// each concatenated, SHA-512'd and split into 4 x 16 bytes.
    static func deriveSessionKeys(challenge: [UInt8], mirrored: [UInt8], tempIv: [UInt8], tempSecret: [UInt8]) -> [[UInt8]] {
        let base = [Array(challenge.prefix(16)), mirrored, tempIv, tempSecret]
        var keys: [[UInt8]] = []
        for rot in 0..<4 {
            var buf: [UInt8] = []
            for slot in 0..<4 { buf += base[(slot + rot) % 4] }
            let digest = Array(SHA512.hash(data: buf))
            for chunk in 0..<4 { keys.append(Array(digest[(chunk * 16)..<(chunk * 16 + 16)])) }
        }
        return keys
    }

    static func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined(separator: " ") }
}
