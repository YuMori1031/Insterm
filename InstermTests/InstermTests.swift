//
//  InstermTests.swift
//  InstermTests
//
//  Created by Yusuke Mori on 2023/11/02.
//

import Foundation
import XCTest
@testable import Insterm

final class InstermTests: XCTestCase {
    // スクリプトが起動ごとに生成する接続先と専用鍵。実際のサーバーやユーザーの鍵は使わない。
    private struct SSHFixture: Decodable {
        let port: Int
        let username: String
        let key: Data
        let passphrase: String
        let fingerprint: String
    }

    func testSupportedPrivateKeyEnvelopesWithoutFileExtensions() throws {
        // 暗号処理は結合テストで扱い、ここではファイル読み込み時の形式判定だけを検証する。
        let formats = ["OPENSSH PRIVATE KEY", "RSA PRIVATE KEY", "EC PRIVATE KEY", "PRIVATE KEY", "ENCRYPTED PRIVATE KEY"]
        for format in formats {
            let data = Data("-----BEGIN \(format)-----\r\nZml4dHVyZQ==\r\n-----END \(format)-----\r\n".utf8)
            try withKeyFile(data) { url in
                XCTAssertEqual(try OpenSSHClientKey.read(from: url), data, format)
            }
        }
    }

    // 公開鍵や壊れたファイルを選んだ時点で、接続を始める前に形式エラーを返すことを確認する。
    func testRejectsPublicKeysAndMalformedPrivateKeyFiles() throws {
        let inputs = [
            Data("ssh-ed25519 Zml4dHVyZQ== test".utf8),
            Data("-----BEGIN OPENSSH PRIVATE KEY-----\nZml4dHVyZQ==\n-----END RSA PRIVATE KEY-----".utf8),
            Data([0xFF, 0xFE, 0xFD]),
            Data()
        ]
        for data in inputs {
            try withKeyFile(data) { url in
                XCTAssertThrowsError(try OpenSSHClientKey.read(from: url)) {
                    guard case OpenSSHClientKey.ImportError.unsupported = $0 else {
                        return XCTFail("Unexpected error: \($0)")
                    }
                }
            }
        }
    }

    // 同じ内容のファイルを境界サイズと1バイト超過で比較し、超過だけが拒否されることを確認する。
    func testPrivateKeyFileSizeLimit() throws {
        let header = "-----BEGIN OPENSSH PRIVATE KEY-----\n"
        let footer = "\n-----END OPENSSH PRIVATE KEY-----\n"
        let maxBody = 65_536 - header.utf8.count - footer.utf8.count
        let data = Data((header + String(repeating: "A", count: maxBody) + footer).utf8)

        try withKeyFile(data) { url in
            XCTAssertEqual(try OpenSSHClientKey.read(from: url).count, 65_536)
        }
        try withKeyFile(data + Data([0x0A])) { url in
            XCTAssertThrowsError(try OpenSSHClientKey.read(from: url)) {
                guard case OpenSSHClientKey.ImportError.unsupported = $0 else {
                    return XCTFail("Unexpected error: \($0)")
                }
            }
        }
    }

    // ファイルがない場合は、形式エラーとは別の読み込みエラーを出す。
    func testMissingPrivateKeyReportsUnreadable() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertThrowsError(try OpenSSHClientKey.read(from: url)) {
            guard case OpenSSHClientKey.ImportError.unreadable = $0 else {
                return XCTFail("Unexpected error: \($0)")
            }
        }
    }

    // 同じサーバーはユーザー名やホスト名の大文字・小文字で別扱いせず、ポート違いは区別する。
    func testHostKeyStorageUsesHostnameAndPort() {
        func keyID(hostname: String, port: Int, username: String) -> String {
            SSHSetupModel(hostname: hostname, port: port, username: username, authentication: .password("")).hostKeyID
        }
        let original = keyID(hostname: "ssh.example.invalid", port: 22, username: "alice")
        XCTAssertEqual(original, keyID(hostname: "SSH.EXAMPLE.INVALID", port: 22, username: "bob"))
        XCTAssertNotEqual(original, keyID(hostname: "ssh.example.invalid", port: 2222, username: "alice"))
        XCTAssertNotEqual(original, keyID(hostname: "other.example.invalid", port: 22, username: "alice"))
    }

    func testTerminalTextSizeClampsAtBothLimits() {
        // ピンチとサイズメニューが共用する制限。範囲内のサイズは維持し、範囲外だけを補正する。
        XCTAssertEqual(TerminalTextSize.clamped(1), 10)
        XCTAssertEqual(TerminalTextSize.clamped(22), 22)
        XCTAssertEqual(TerminalTextSize.clamped(80), 40)
        XCTAssertEqual(TerminalTextSize.clamped(TerminalTextSize.standard), TerminalTextSize.standard)
    }

    func testBundledLocalNetworkPermissionAndSSHNotices() throws {
        // 実際に組み立てたアプリを調べ、設定とライセンスが配布物に含まれることを確認する。
        let usage = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "NSLocalNetworkUsageDescription") as? String)
        XCTAssertFalse(usage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        // アプリ情報のライブラリ画面と同じ場所に、2つの公式ライセンスが別ファイルで入っていることを確かめる。
        for (name, notice) in [("libssh2", "Redistribution and use"), ("OpenSSL", "Apache License")] {
            let url = try XCTUnwrap(Bundle.main.url(forResource: "LICENSE", withExtension: nil, subdirectory: "Licenses/\(name)"))
            let text = try String(contentsOf: url, encoding: .utf8)
            XCTAssertTrue(text.contains(notice), "Missing license text: \(name)")
        }
    }

    // 拡張子のない一時ファイルを各ケースに渡し、成功・失敗にかかわらず片付ける。
    private func withKeyFile(_ data: Data, perform: (URL) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        try perform(url)
    }

    @MainActor
    func testRSAAuthenticationAndHostKeyVerification() async throws {
        // 通常のテスト実行では外部サーバーに接続しない。専用スクリプトが一時鍵と接続先を渡す。
        guard let fixtureJSON = ProcessInfo.processInfo.environment["INSTERM_SSH_TEST_FIXTURE"] else {
            throw XCTSkip("Run Scripts/test-ssh-regression.sh to start the local SSH server.")
        }
        let fixture = try JSONDecoder().decode(SSHFixture.self, from: Data(fixtureJSON.utf8))
        func configuration(passphrase: String) -> SSHSetupModel {
            SSHSetupModel(hostname: "127.0.0.1", port: fixture.port, username: fixture.username,
                          authentication: .fileKey(fixture.key, passphrase: passphrase))
        }
        let credentials = configuration(passphrase: fixture.passphrase)
        let defaults = UserDefaults.standard
        let storageKey = credentials.hostKeyID
        let previousFingerprint = defaults.string(forKey: storageKey)
        defer { defaults.set(previousFingerprint, forKey: storageKey) }

        // 初回接続では、未承認の鍵で認証を続けずサーバーの指紋を返す。
        defaults.removeObject(forKey: storageKey)
        do {
            let unexpected = try await SSHConnection.connect(credentials)
            unexpected.disconnect()
            XCTFail("An unverified host connected without approval.")
        } catch SSHSessionError.untrustedHost(let fingerprint) {
            // OpenSSHが求めた指紋との一致を確認する。アプリの計算結果だけで信頼を作らない。
            XCTAssertEqual(fingerprint, fixture.fingerprint)
        }

        // 同じ接続先に古い指紋が保存されている場合、初回の確認とは区別して拒否する。
        defaults.set("SHA256:previous-fixture-key", forKey: storageKey)
        do {
            let unexpected = try await SSHConnection.connect(credentials)
            unexpected.disconnect()
            XCTFail("A host with a changed key was accepted.")
        } catch SSHSessionError.hostKeyChanged {}

        // ホストを信頼した後も、秘密鍵を復号できないパスフレーズでは認証できない。
        defaults.set(fixture.fingerprint, forKey: storageKey)
        do {
            let unexpected = try await SSHConnection.connect(configuration(passphrase: "wrong-test-passphrase"))
            unexpected.disconnect()
            XCTFail("The encrypted key was accepted with a wrong passphrase.")
        } catch SSHSessionError.fileKeyAuthenticationFailed {}

        // 同じ鍵とサーバーで正しいパスフレーズが通ることまで確認し、接続障害による偽陽性を避ける。
        let connection = try await SSHConnection.connect(credentials)
        defer { connection.disconnect() }
        let shell = try await connection.openShell(columns: 80, rows: 24)
        // 本番と同じチャネルに端末サイズの変更と入力を送り、サーバーが受け取った値を出力で照合する。
        connection.resize(columns: 101, rows: 31)
        connection.send(Array("insterm-test-input\n".utf8)[...])
        var output: [UInt8] = []
        for try await chunk in shell {
            output.append(contentsOf: chunk)
        }
        let transcript = String(decoding: output, as: UTF8.self)
        XCTAssertTrue(transcript.contains("PTY:31 101"), transcript)
        XCTAssertTrue(transcript.contains("INPUT:insterm-test-input"), transcript)
    }
}
