//
//  SSHKeyModel.swift
//  Insterm
//
//  Created by Yusuke Mori on 2026/12/15.
//

import CommonCrypto
import CryptoKit
import Foundation
import Security

// OSの鍵生成APIを使い、SSHに渡すファイル形式と公開鍵の1行だけをここで組み立てる。
// 秘密鍵は一時ファイルへ書き出さず、生成したバイト列を既存のKeychain保存処理に渡す。
enum SSHKeyAlgorithm: String, CaseIterable, Identifiable, Sendable {
    case ed25519 = "Ed25519"
    case rsa = "RSA 3072"
    var id: Self { self }

    private enum GenerationError: LocalizedError {
        case invalidKey
        var errorDescription: String? { String(localized: "Could Not Generate SSH Key") }
    }

    func generate(passphrase: String = "") throws -> (privateKey: Data, publicKey: String) {
        let pair: (Data, String)
        switch self {
        case .ed25519: pair = Self.generateEd25519()
        case .rsa: pair = try Self.generateRSA()
        }
        return (try GeneratedSSHKeyProtection.seal(pair.0, passphrase: passphrase), pair.1)
    }

    private static func generateEd25519() -> (Data, String) {
        let key = Curve25519.Signing.PrivateKey()
        let publicBytes = key.publicKey.rawRepresentation
        let algorithm = Data("ssh-ed25519".utf8)
        let publicBlob = field(algorithm) + field(publicBytes)

        // OpenSSH形式では同じ検査値を2回置き、Ed25519の秘密部には32バイトのseedと公開鍵を連結する。
        let check = number(UInt32.random(in: .min ... .max))
        var privateBlob = check + check + publicBlob + field(key.rawRepresentation + publicBytes) + field(Data())
        for byte in 1...(8 - privateBlob.count % 8) { privateBlob.append(UInt8(byte)) }

        let format = Data("openssh-key-v1".utf8) + Data([0])
        let none = field(Data("none".utf8))
        let blob = format + none + none + field(Data()) + number(1) + field(publicBlob) + field(privateBlob)
        return (pem(blob, label: "OPENSSH PRIVATE KEY"), "ssh-ed25519 " + publicBlob.base64EncodedString())
    }

    private static func generateRSA() throws -> (Data, String) {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 3072
        ]
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, nil),
              let privateBytes = SecKeyCopyExternalRepresentation(key, nil) as Data?,
              let publicKey = SecKeyCopyPublicKey(key),
              let publicBytes = SecKeyCopyExternalRepresentation(publicKey, nil) as Data?
        else { throw GenerationError.invalidKey }

        // Securityが返すRSA公開鍵はPKCS#1のDERで、順序は法・公開指数。
        // SSHの公開鍵形式は逆順で、DERの符号用ゼロを含む整数表現をそのまま使える。
        let bytes = Array(publicBytes)
        var index = 0
        _ = try derLength(in: bytes, at: &index, tag: 0x30)
        let modulus = try derInteger(in: bytes, at: &index)
        let exponent = try derInteger(in: bytes, at: &index)
        let blob = field(Data("ssh-rsa".utf8)) + field(exponent) + field(modulus)
        return (pem(privateBytes, label: "RSA PRIVATE KEY"), "ssh-rsa " + blob.base64EncodedString())
    }

    private static func derLength(in bytes: [UInt8], at index: inout Int, tag: UInt8) throws -> Int {
        guard index + 2 <= bytes.count, bytes[index] == tag else { throw GenerationError.invalidKey }
        let first = Int(bytes[index + 1])
        index += 2
        if first < 128 { return first }
        let width = first - 128
        guard (1...4).contains(width), index + width <= bytes.count else { throw GenerationError.invalidKey }
        let length = bytes[index..<(index + width)].reduce(0) { ($0 << 8) | Int($1) }
        index += width
        return length
    }

    private static func derInteger(in bytes: [UInt8], at index: inout Int) throws -> Data {
        let length = try derLength(in: bytes, at: &index, tag: 0x02)
        guard length > 0, length <= bytes.count - index else { throw GenerationError.invalidKey }
        defer { index += length }
        return Data(bytes[index..<(index + length)])
    }

    private static func number(_ value: UInt32) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }

    private static func field(_ data: Data) -> Data { number(UInt32(data.count)) + data }

    private static func pem(_ data: Data, label: String) -> Data {
        let encoded = data.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return Data("-----BEGIN \(label)-----\n\(encoded)\n-----END \(label)-----\n".utf8)
    }
}

// 生成した鍵の保存形式。SSHで使う既存の鍵データを丸ごと暗号化し、接続時にメモリ上だけで復号する。
// 形式の先頭にバージョンを置き、ランダムなsaltとAES-GCMのnonce・暗号文・認証タグを保存する。
enum GeneratedSSHKeyProtection {
    private static let marker = Data("Insterm-Encrypted-SSH-Key-v1\0".utf8)
    private static let saltLength = 16

    private enum KeyProtectionError: Error { case invalidData, keyDerivationFailed }

    static func seal(_ data: Data, passphrase: String) throws -> Data {
        guard !passphrase.isEmpty else { return data }
        var random = SystemRandomNumberGenerator()
        let salt = Data((0..<saltLength).map { _ in UInt8.random(in: .min ... .max, using: &random) })
        let header = marker + salt
        let key = try deriveKey(passphrase: passphrase, salt: salt)
        let box = try AES.GCM.seal(data, using: key, authenticating: header)
        guard let combined = box.combined else { throw KeyProtectionError.invalidData }
        return header + combined
    }

    // 従来の生成鍵や外部から読み込んだ鍵は、既存のlibssh2の読み込み処理にそのまま渡す。
    static func open(_ data: Data, passphrase: String) throws -> (data: Data, passphrase: String) {
        guard data.starts(with: marker) else { return (data, passphrase) }
        let headerLength = marker.count + saltLength
        guard data.count > headerLength, !passphrase.isEmpty else { throw KeyProtectionError.invalidData }
        let header = data.prefix(headerLength)
        let salt = header.suffix(saltLength)
        let key = try deriveKey(passphrase: passphrase, salt: Data(salt))
        let box = try AES.GCM.SealedBox(combined: data.dropFirst(headerLength))
        return (try AES.GCM.open(box, using: key, authenticating: header), "")
    }

    private static func deriveKey(passphrase: String, salt: Data) throws -> SymmetricKey {
        let password = Array(passphrase.utf8)
        var derived = [UInt8](repeating: 0, count: 32)
        let length = derived.count
        let status = salt.withUnsafeBytes { saltBytes in
            password.withUnsafeBytes { passwordBytes in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                     passwordBytes.bindMemory(to: Int8.self).baseAddress, password.count,
                                     saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &derived, length)
            }
        }
        guard status == kCCSuccess else { throw KeyProtectionError.keyDerivationFailed }
        return SymmetricKey(data: derived)
    }
}
