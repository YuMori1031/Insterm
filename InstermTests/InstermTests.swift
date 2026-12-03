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
    private struct SSHFixture: Decodable {
        let port: Int
        let username: String
        let key: Data
        let passphrase: String
        let fingerprint: String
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

        defaults.removeObject(forKey: storageKey)
        do {
            let unexpected = try await SSHConnection.connect(credentials)
            unexpected.disconnect()
            XCTFail("An unverified host connected without approval.")
        } catch SSHSessionError.untrustedHost(let fingerprint) {
            // OpenSSHが求めた指紋との一致を確認する。アプリの計算結果だけで信頼を作らない。
            XCTAssertEqual(fingerprint, fixture.fingerprint)
        }

        defaults.set("SHA256:previous-fixture-key", forKey: storageKey)
        do {
            let unexpected = try await SSHConnection.connect(credentials)
            unexpected.disconnect()
            XCTFail("A host with a changed key was accepted.")
        } catch SSHSessionError.hostKeyChanged {}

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
        var output: [UInt8] = []
        for try await chunk in shell {
            output.append(contentsOf: chunk)
        }
        XCTAssertTrue(String(decoding: output, as: UTF8.self).contains("insterm-ssh-regression-ok"))
    }
}
