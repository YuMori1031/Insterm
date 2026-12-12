//
//  InstermTests.swift
//  InstermTests
//
//  Created by Yusuke Mori on 2023/11/02.
//

import Foundation
import SwiftData
import XCTest

import UIKit

@testable import Insterm

final class InstermTests: XCTestCase {
    // 旧形式で保存された鍵を一覧に表示し、指定ポートの鍵だけが次回の再確認対象になるか検証する。
    func testKnownHostsReadsLegacyEntriesAndRevokesOnlySelectedPort() throws {
        let suite = "InstermTests.KnownHosts.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let host = SSHSetupModel(hostname: "Lab.Example", port: 22,
                                 username: "admin", authentication: .password("test"))
        let otherPort = SSHSetupModel(hostname: "lab.example", port: 2222,
                                      username: "operator", authentication: .password("test"))
        defaults.set("SHA256:legacy", forKey: "ssh.hostKey.22.lab.example")
        defaults.set("ignore", forKey: "ssh.hostKey.0.lab.example")
        defaults.set("keep", forKey: "unrelated")
        KnownHostModel.trust("SHA256:other", for: otherPort, defaults: defaults)

        let entries = KnownHostModel.entries(defaults: defaults)
        XCTAssertEqual(entries.map(\.hostname), ["lab.example", "lab.example"])
        XCTAssertEqual(entries.map(\.port), [22, 2222])
        let first = try XCTUnwrap(entries.first)
        XCTAssertEqual(first.fingerprint, KnownHostModel.fingerprint(for: host, defaults: defaults))
        first.revoke(defaults: defaults)

        XCTAssertNil(KnownHostModel.fingerprint(for: host, defaults: defaults))
        XCTAssertEqual(KnownHostModel.fingerprint(for: otherPort, defaults: defaults), "SHA256:other")
        XCTAssertEqual(defaults.string(forKey: "unrelated"), "keep")
    }

    // SSHの製品名だけでOSを推測せず、特定できるOSと機器に応じたシンボルを使う。
    func testHostPlatformDistinguishesDistributionFromGenericSSHBanner() {
        let ubuntu = HostPlatform(sshBanner: "SSH-2.0-OpenSSH_9.6p1 Ubuntu-3ubuntu13")
        XCTAssertEqual(ubuntu, .ubuntu)
        XCTAssertEqual(ubuntu?.icon, .server)
        XCTAssertEqual(HostPlatform.macOS.icon, .pc)
        XCTAssertEqual(HostPlatform(sshBanner: "SSH-2.0-OpenSSH_9.2p1 Debian-2"), .debian)
        XCTAssertNil(HostPlatform(sshBanner: "SSH-2.0-OpenSSH_9.2p1"))
        XCTAssertEqual(HostPlatform(sshBanner: "SSH-2.0-OpenSSH Raspbian Debian")?.icon, .server)
        XCTAssertEqual(HostPlatform(sshBanner: "SSH-2.0-OpenSSH Fedora")?.icon, .server)
        XCTAssertEqual(HostPlatform(sshBanner: "SSH-2.0-ROSSSH MikroTik")?.icon, .router)
        XCTAssertNil(HostPlatform(sshBanner: "SSH-2.0-Cisco-1.25")?.icon)
        XCTAssertEqual(HostPlatform(sshBanner: "SSH-2.0-dropbear OpenWrt Linux")?.icon, .router)
        XCTAssertNil(HostPlatform(sshBanner: "SSH-2.0-dropbear"))
    }

    func testHostIconOverrideTakesPrecedenceOverDetectedPlatform() {
        let endpoint = SSHConnectionEndpoint(hostname: "example.invalid", port: 22,
                                             username: "admin", authenticationMethod: .password)
        let host = HostProfileModel(endpoint: endpoint)
        host.platformName = HostPlatform.debian.rawValue
        host.platformOverrideName = HostPlatform.networkSwitch.rawValue
        XCTAssertEqual(host.displayIcon, .networkSwitch)
        host.platformOverrideName = HostPlatform.macOS.rawValue
        XCTAssertEqual(host.selectedIcon, .pc)
        XCTAssertEqual(host.displayIcon, .pc)
        host.platformOverrideName = nil
        XCTAssertEqual(host.displayIcon, .server)
    }

    // 同期時も接続先の照合を行い、オン・オフを切り替えた後に旧項目が選ばれないことを確認する。
    func testPasswordCanMoveBetweenLocalAndSynchronizableKeychain() throws {
        let id = UUID()
        defer { try? HostCredentialModel.remove(id: id) }
        let endpoint = SSHConnectionEndpoint(hostname: "example.invalid", port: 22,
                                             username: "test", authenticationMethod: .password)
        let other = SSHConnectionEndpoint(hostname: "example.invalid", port: 2222,
                                          username: "test", authenticationMethod: .password)
        let credential = HostCredential(endpoint: endpoint, password: "test-only")
        try HostCredentialModel.save(credential, id: id)
        XCTAssertEqual(try HostCredentialModel.entry(id: id, endpoint: endpoint)?.syncs, false)

        try HostCredentialModel.save(credential, id: id, syncs: true, replacing: false)
        XCTAssertEqual(try HostCredentialModel.entry(id: id, endpoint: endpoint)?.syncs, true)
        XCTAssertNil(try HostCredentialModel.entry(id: id, endpoint: other))

        try HostCredentialModel.save(credential, id: id, syncs: false, replacing: true)
        XCTAssertEqual(try HostCredentialModel.entry(id: id, endpoint: endpoint)?.syncs, false)
        try HostCredentialModel.remove(id: id, syncs: false)
        XCTAssertNil(try HostCredentialModel.entry(id: id, endpoint: endpoint))
    }

    // 秘密鍵とパスフレーズを、同じIDのまままとめて同期可能な項目へ移す。
    func testPrivateKeyCanMoveToSynchronizableKeychain() throws {
        let id = UUID()
        defer { try? PrivateKeyModel.remove(id: id) }
        var key = PrivateKeyModel(summary: .init(id: id, name: "Sync test"),
                                  data: Data("test-only-key".utf8), passphrase: "test-only-passphrase")
        try key.save()
        XCTAssertEqual(try PrivateKeyModel.read(id: id)?.summary.syncs, false)

        key.summary.syncs = true
        try key.save(replacing: false)
        XCTAssertEqual(try PrivateKeyModel.list().filter { $0.id == id }.map(\.syncs), [true])
        let restored = try XCTUnwrap(PrivateKeyModel.read(id: id))
        XCTAssertEqual(restored.passphrase, key.passphrase)
        XCTAssertEqual(restored.data, key.data)

        key.summary.syncs = false
        try key.save(replacing: true)
        try PrivateKeyModel.remove(id: id, syncs: false)
        XCTAssertNil(try PrivateKeyModel.read(id: id))
    }

    // ホストから参照するIDは変えずに、名前とパスフレーズの更新を反映できることを確認する。
    func testPrivateKeyStoreRestoresAndUpdatesPassphrase() throws {
        let id = UUID()
        defer { try? PrivateKeyModel.remove(id: id) }
        let keyBytes = Data("not-a-real-private-key".utf8)
        var key = PrivateKeyModel(summary: .init(id: id, name: "Test Key"),
                                  data: keyBytes, passphrase: "test-passphrase")
        try key.save()
        let restored = try XCTUnwrap(PrivateKeyModel.read(id: id))
        XCTAssertEqual(restored.passphrase, "test-passphrase")
        XCTAssertEqual(restored.data, keyBytes)

        key.summary.name = "Renamed Test Key"
        key.passphrase = "updated-test-passphrase"
        try key.save()
        XCTAssertEqual(try PrivateKeyModel.list().first { $0.id == id }?.name, key.summary.name)
        XCTAssertEqual(try PrivateKeyModel.read(id: id)?.passphrase, "updated-test-passphrase")

        try PrivateKeyModel.remove(id: id)
        XCTAssertNil(try PrivateKeyModel.read(id: id))
        XCTAssertFalse(try PrivateKeyModel.list().contains { $0.id == id })
    }

    // プロセス起動後に作り直すのと同じく、同じディスク上のストアを別のコンテナで開く。
    @MainActor
    func testSavedSSHConnectionRestoresEndpointAndTerminalPreferencesFromDisk() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = ModelConfiguration(url: directory.appendingPathComponent("Connections.store"), cloudKitDatabase: .none)
        let endpoint = SSHConnectionEndpoint(hostname: "example.invalid", port: 2222, username: "test-user", authenticationMethod: .publicKey)
        var preferences = TerminalPreferences()
        preferences.textSize = 19
        preferences.foregroundRGB = 0x267FC1
        preferences.backgroundRGB = 0x091827
        preferences.inputEncodingName = TerminalEncoding.gb18030.rawValue
        preferences.outputEncodingName = TerminalEncoding.cp932.rawValue

        let recordID: UUID
        do {
            let container = try ModelContainer(for: HostProfileModel.self, configurations: configuration)
            let profile = HostProfileModel(name: "Test host", endpoint: endpoint)
            container.mainContext.insert(profile)
            // 同期された別の属性を上書きせず、変更した表示設定だけ保存する。
            preferences.applyChanges(since: TerminalPreferences(), to: profile)
            try HostPersistence.save(container.mainContext)
            recordID = profile.id
        }

        let reopened = try ModelContainer(for: HostProfileModel.self, configurations: configuration)
        let profiles = try reopened.mainContext.fetch(FetchDescriptor<HostProfileModel>())
        XCTAssertEqual(profiles.count, 1)
        let profile = try XCTUnwrap(profiles.first)
        XCTAssertEqual(profile.id, recordID)
        XCTAssertEqual(profile.name, "Test host")
        XCTAssertEqual(profile.endpoint, endpoint)
        let restored = TerminalPreferences(profile: profile)
        XCTAssertEqual(restored, preferences)
        XCTAssertEqual(TerminalPreferences.rgb(restored.terminalSettings.foreground), 0x267FC1)
        XCTAssertEqual(TerminalPreferences.rgb(restored.terminalSettings.background), 0x091827)
        XCTAssertEqual(restored.terminalSettings.inputEncoding, .gb18030)
        XCTAssertEqual(restored.terminalSettings.outputEncoding, .cp932)

        // 別端末で背景を更新したあと、現在のセッションの文字サイズ変更だけを書き戻す。
        profile.backgroundRGB = 0x3C3450
        var updatedSize = restored
        updatedSize.textSize = 20
        updatedSize.applyChanges(since: restored, to: profile)
        XCTAssertEqual(profile.backgroundRGB, 0x3C3450)
        XCTAssertEqual(profile.textSize, 20)
    }

    func testHostCredentialRequiresTheOriginalConnectionEndpoint() throws {
        let profileID = UUID()
        let endpoint = SSHConnectionEndpoint(hostname: "example.invalid", port: 22, username: "alice", authenticationMethod: .password)
        let credential = HostCredential(endpoint: endpoint, password: "test-only-secret")
        defer { try? HostCredentialModel.remove(id: profileID) }
        try HostCredentialModel.save(credential, id: profileID)
        XCTAssertEqual(try HostCredentialModel.read(id: profileID, endpoint: endpoint)?.password, "test-only-secret")

        // CloudKitで同じIDの接続先だけが変わる場合を再現する。
        let changes = [
            SSHConnectionEndpoint(hostname: "different.invalid", port: 22, username: "alice", authenticationMethod: .password),
            SSHConnectionEndpoint(hostname: "example.invalid", port: 2222, username: "alice", authenticationMethod: .password),
            SSHConnectionEndpoint(hostname: "example.invalid", port: 22, username: "bob", authenticationMethod: .password),
            SSHConnectionEndpoint(hostname: "example.invalid", port: 22, username: "alice", authenticationMethod: .publicKey),
        ]
        for endpoint in changes {
            XCTAssertNil(try HostCredentialModel.read(id: profileID, endpoint: endpoint))
        }
        try HostCredentialModel.remove(id: profileID)
        XCTAssertNil(try HostCredentialModel.read(id: profileID, endpoint: endpoint))
    }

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
        // 一覧の表示に加えて、配布用アプリに4件すべての本文がコピーされることを確かめる。
        for (name, notice) in [("libssh2", "Redistribution and use"), ("OpenSSL", "Apache License"),
                               ("GoogleMobileAds", "Apache License"), ("GoogleUserMessagingPlatform", "Apache License")] {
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
        let requiresLegacy = ProcessInfo.processInfo.environment["INSTERM_SSH_TEST_LEGACY"] == "1"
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
        // 旧式だけを提示するサーバーは現行方式だけでは認証へ進めない。以後は本番と同じ自動再試行で検証する。
        if requiresLegacy {
            do {
                let unexpected = try await SSHConnectionModel.connect(credentials, allowLegacyFallback: false)
                unexpected.disconnect()
                XCTFail("Legacy negotiation succeeded with fallback disabled.")
            } catch SSHSessionError.handshakeFailed {}
        }
        do {
            let unexpected = try await SSHConnectionModel.connect(credentials)
            unexpected.disconnect()
            XCTFail("An unverified host connected without approval.")
        } catch SSHSessionError.untrustedHost(let fingerprint) {
            // OpenSSHが求めた指紋との一致を確認する。アプリの計算結果だけで信頼を作らない。
            XCTAssertEqual(fingerprint, fixture.fingerprint)
        }

        // 同じ接続先に古い指紋が保存されている場合、初回の確認とは区別して拒否する。
        defaults.set("SHA256:previous-fixture-key", forKey: storageKey)
        do {
            let unexpected = try await SSHConnectionModel.connect(credentials)
            unexpected.disconnect()
            XCTFail("A host with a changed key was accepted.")
        } catch SSHSessionError.hostKeyChanged {}

        // ホストを信頼した後も、秘密鍵を復号できないパスフレーズでは認証できない。
        defaults.set(fixture.fingerprint, forKey: storageKey)
        do {
            let unexpected = try await SSHConnectionModel.connect(configuration(passphrase: "wrong-test-passphrase"))
            unexpected.disconnect()
            XCTFail("The encrypted key was accepted with a wrong passphrase.")
        } catch SSHSessionError.fileKeyAuthenticationFailed {}

        // 同じ鍵とサーバーで正しいパスフレーズが通ることまで確認し、接続障害による偽陽性を避ける。
        let connection = try await SSHConnectionModel.connect(credentials)
        defer { connection.disconnect() }
        let shell = try await connection.openShell(columns: 80, rows: 24)
        // 本番と同じチャネルに端末サイズの変更と入力を送り、サーバーが受け取った値を出力で照合する。
        connection.resize(columns: 101, rows: 31)
        connection.send(Array("insterm-test-input\n".utf8)[...])
        var output: [UInt8] = []

        var prototype = TerminalScreenModel(columns: 101, rows: 31)

        for try await chunk in shell {
            output.append(contentsOf: chunk)

            prototype.feed(chunk)

        }

        // 実際のSSH出力も受信単位のまま端末の画面モデルに渡す。
        let rendered = prototype.lines.map { $0.compactMap(\.text).joined() }.joined(separator: "\n")
        XCTAssertTrue(rendered.contains("INPUT:insterm-test-input"), rendered)

        let transcript = String(decoding: output, as: UTF8.self)
        XCTAssertTrue(transcript.contains("PTY:31 101"), transcript)
        XCTAssertTrue(transcript.contains("INPUT:insterm-test-input"), transcript)
    }
}

extension InstermTests {
    func testPrototypeTerminalDecodesFragmentedUTF8AndColorSequences() {
        var screen = TerminalScreenModel(columns: 8, rows: 2)
        let bytes = Array("\u{1B}[31m日A".utf8)
        // SSHの受信境界が、制御列や日本語のUTF-8の途中に来ても同じ結果になる。
        for byte in bytes { screen.feed([byte]) }
        XCTAssertEqual(screen.lines[0][0].text, "日")
        XCTAssertNil(screen.lines[0][1].text)
        XCTAssertEqual(screen.lines[0][2].text, "A")
        XCTAssertEqual(screen.lines[0][0].style.foreground, .indexed(1))
        XCTAssertEqual(screen.cursor.column, 3)
    }

    func testPrototypeTerminalUpdatesLinesAndRestoresPrimaryScreen() {
        var screen = TerminalScreenModel(columns: 8, rows: 3)
        screen.feed("prompt\r\nstatus".utf8)
        // カーソル位置指定と行末消去で、同じ行を短い内容に更新する。
        screen.feed("\u{1B}[2;1HOK\u{1B}[K".utf8)
        XCTAssertEqual(screen.lines[1].compactMap(\.text).joined(), "OK      ")

        screen.feed("\u{1B}[?1049hfull".utf8)
        XCTAssertTrue(screen.usesAlternateScreen)
        XCTAssertEqual(screen.lines[0].compactMap(\.text).joined(), "full    ")
        screen.resize(columns: 10, rows: 4)
        screen.feed("\u{1B}[?1049l".utf8)
        XCTAssertFalse(screen.usesAlternateScreen)
        XCTAssertEqual(screen.lines[0].compactMap(\.text).joined(), "prompt    ")
        XCTAssertEqual(screen.lines[1].compactMap(\.text).joined(), "OK        ")
    }

    func testPrototypeTerminalScrollsAndAnswersCursorQueries() {
        var screen = TerminalScreenModel(columns: 8, rows: 2)
        screen.feed("first\r\nsecond\r\nthird\u{1B}[6n".utf8)
        XCTAssertEqual(screen.history.first?.compactMap(\.text).joined(), "first   ")
        XCTAssertEqual(screen.lines[0].compactMap(\.text).joined(), "second  ")
        XCTAssertEqual(screen.lines[1].compactMap(\.text).joined(), "third   ")
        XCTAssertEqual(String(decoding: screen.takeResponses(), as: UTF8.self), "\u{1B}[2;6R")
        XCTAssertTrue(screen.takeResponses().isEmpty)
    }

    func testPrototypeTerminalIgnoresUnsupportedControlStrings() {
        var screen = TerminalScreenModel(columns: 16, rows: 2)
        // OSCを途中で分け、本文や終端が画面へ漏れないことを確認する。
        screen.feed("A\u{1B}]0;ignored".utf8)
        screen.feed("\u{1B}\\B".utf8)
        screen.feed(("\u{1B}[" + String(repeating: "1", count: 90) + "mC").utf8)
        XCTAssertEqual(screen.lines[0].compactMap(\.text).joined(), "ABC             ")
    }

    // キーボードが画面を狭めても入力中のプロンプトを残し、押し出された行は読み返せるよう履歴に移す。
    func testTerminalShrinkingKeepsPromptAndScrollback() {
        var screen = TerminalScreenModel(columns: 20, rows: 4)
        screen.feed("first\r\nsecond\r\nthird\r\n$ command".utf8)

        screen.resize(columns: 20, rows: 2)

        XCTAssertEqual(screen.cursor.row, 1)
        XCTAssertEqual(screen.cursor.column, 9)
        XCTAssertTrue(screen.lines[1].compactMap(\.text).joined().hasPrefix("$ command"))
        XCTAssertEqual(screen.history.map { $0.compactMap(\.text).joined().trimmingCharacters(in: .whitespaces) },
                       ["first", "second"])
    }

    // 1バイトずつ受信しても日本語を壊さず、接続中の設定切替後に未完データが混ざらないことを確かめる。
    func testTerminalOutputEncodingPreservesSplitCharactersAndControlBytes() throws {
        for encoding in [TerminalEncoding.shiftJIS, .eucJP] {
            var decoder = TerminalOutputDecoder()
            decoder.encoding = encoding
            // SSHが1バイトずつ分けて届けても、日本語とANSI制御コードを元の順序で復元する。
            let text = "\u{1B}[31m日本語\r\n"
            let encoded = try XCTUnwrap(text.data(using: encoding.foundationEncoding))
            let decoded = encoded.flatMap { decoder.decode([$0]) }
            XCTAssertEqual(String(decoding: decoded, as: UTF8.self), text)

            let partial = try XCTUnwrap("日".data(using: encoding.foundationEncoding)?.first)
            XCTAssertTrue(decoder.decode([partial]).isEmpty)
            decoder.encoding = .utf8
            XCTAssertEqual(decoder.decode(Array("新".utf8)), Array("新".utf8))
        }
    }

    // バイト列の期待値はFoundationから作らず、送信側が誤ったコードページへ変換しても検出する。
    func testTerminalLegacyEncodingsRoundTripFixedBytes() throws {
        let samples: [(TerminalEncoding, String, [UInt8])] = [
            (.cp932, "①", [0x87, 0x40]),
            (.gb18030, "中文😀", [0xD6, 0xD0, 0xCE, 0xC4, 0x94, 0x39, 0xFC, 0x36]),
            (.big5, "繁體", [0xC1, 0x63, 0xC5, 0xE9]),
            (.cp949, "똠", [0x8C, 0x63]),
            (.eucKR, "한글", [0xC7, 0xD1, 0xB1, 0xDB]),
            (.windows1250, "Łódź", [0xA3, 0xF3, 0x64, 0x9F]),
            (.windows1251, "Привет", [0xCF, 0xF0, 0xE8, 0xE2, 0xE5, 0xF2]),
            (.windows1252, "café €", [0x63, 0x61, 0x66, 0xE9, 0x20, 0x80]),
            (.windows1255, "שלום", [0xF9, 0xEC, 0xE5, 0xED]),
            (.windows1256, "مرحبا", [0xE3, 0xD1, 0xCD, 0xC8, 0xC7]),
        ]
        let setColor = "\u{1B}[31m"
        let moveCursor = "\u{1B}[2C"
        for (encoding, text, bytes) in samples {
            let outbound = try XCTUnwrap(text.data(using: encoding.foundationEncoding), encoding.rawValue)
            XCTAssertEqual(Array(outbound), bytes, encoding.rawValue)

            // SSHが最大限細かく分割した場合も、文字と制御の順序を読めることを確認する。
            var decoder = TerminalOutputDecoder()
            decoder.encoding = encoding
            let inbound = Array(setColor.utf8) + bytes + Array(moveCursor.utf8)
            let decoded = inbound.flatMap { decoder.decode([$0]) }
            XCTAssertEqual(String(decoding: decoded, as: UTF8.self), setColor + text + moveCursor, encoding.rawValue)
        }
    }

    // 途切れたGB18030の直後にESCが来ても、制御シーケンスを置換文字の一部として捨てない。
    func testTerminalLegacyDecoderKeepsControlAfterInvalidSequence() {
        var decoder = TerminalOutputDecoder()
        decoder.encoding = .gb18030
        XCTAssertTrue(decoder.decode([0x94, 0x39, 0xFC]).isEmpty)
        XCTAssertEqual(decoder.decode(Array("\u{1B}[0mA".utf8)), Array("�\u{1B}[0mA".utf8))
    }

    @MainActor
    func testPrototypeSurfaceRendersAndSendsTerminalInput() async throws {
        let session = PrototypeTerminalSession()
        let surface = NativeTerminalSurface(connection: session)
        surface.frame = CGRect(x: 0, y: 0, width: 320, height: 240)
        surface.layoutIfNeeded()
        defer { surface.stop() }

        surface.start { error in
            if let error { XCTFail(error.localizedDescription) }
        }
        await fulfillment(of: [session.started], timeout: 5)
        // UIKitの入力・削除をSSHに送る。改行はリモート端末のReturnとしてCRにする。
        surface.insertText("pwd\n")
        surface.deleteBackward()
        XCTAssertEqual(session.sent, Array("pwd\r\u{7F}".utf8))
        XCTAssertNotNil(session.dimensions)

        // 同じセッションの出力が、実際のUIKit表示まで届くことを確認する。
        session.output?.yield(Array("native terminal ready".utf8))
        let textView = try XCTUnwrap(surface.subviews.compactMap { $0 as? UITextView }.first)
        let deadline = ContinuousClock.now + .seconds(3)
        while textView.text?.contains("native terminal ready") != true, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(textView.text?.contains("native terminal ready") == true)

        // マウス選択の範囲だけがハイライトされ、Command+Cで同じ文字列がコピーされることを確認する。
        let selected = (textView.text as NSString).range(of: "terminal")
        guard selected.location != NSNotFound else {
            XCTFail("The selected test output did not render.")
            return
        }
        let originalColor = textView.textStorage.attribute(.backgroundColor, at: selected.location, effectiveRange: nil) as? UIColor
        surface.setPointerSelection(selected)
        XCTAssertEqual(textView.textStorage.attribute(.backgroundColor, at: selected.location, effectiveRange: nil) as? UIColor,
                       UIColor.systemBlue)
        let clipboard = UIPasteboard.general
        let previousClipboardItems = clipboard.items
        defer { clipboard.items = previousClipboardItems }
        let inputForCopy = try XCTUnwrap(surface.subviews.compactMap { $0 as? UITextField }.first)
        let copy = try XCTUnwrap(inputForCopy.keyCommands?.last { $0.input == "c" && $0.modifierFlags == .command })
        XCTAssertTrue(UIApplication.shared.sendAction(try XCTUnwrap(copy.action), to: inputForCopy, from: copy, for: nil))
        XCTAssertEqual(clipboard.string, "terminal")
        // 指の長押しに対応する座標からも、同じ単語を選んでコピーできる。
        let wordMiddle = try XCTUnwrap(textView.position(from: textView.beginningOfDocument,
                                                        offset: selected.location + 3))
        let caret = textView.caretRect(for: wordMiddle)
        surface.selectWord(at: CGPoint(x: caret.midX, y: caret.midY))
        surface.copyPointerSelection()
        XCTAssertEqual(clipboard.string, "terminal")
        // 開始・終了のハンドルを動かす処理で、選択範囲が広がり、その後に縮まる。
        surface.moveSelectionBoundary(to: selected.location - 7, movesStart: true)
        surface.copyPointerSelection()
        XCTAssertEqual(clipboard.string, "native terminal")
        surface.moveSelectionBoundary(to: selected.location - 1, movesStart: false)
        surface.copyPointerSelection()
        XCTAssertEqual(clipboard.string, "native")
        surface.setPointerSelection(nil)
        XCTAssertEqual(textView.textStorage.attribute(.backgroundColor, at: selected.location, effectiveRange: nil) as? UIColor,
                       originalColor)


        // 画面を超える改行の後も、スクロールの末尾に追従して入力位置が表示範囲に残る。
        session.output?.yield(Array((String(repeating: "\r\n", count: 80) + "end of scrollback").utf8))
        let scrollDeadline = ContinuousClock.now + .seconds(3)
        while !textView.text.contains("end of scrollback"), ContinuousClock.now < scrollDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(textView.text.contains("end of scrollback"))
        XCTAssertGreaterThan(textView.contentOffset.y, 0)
        XCTAssertGreaterThanOrEqual(textView.contentOffset.y + textView.bounds.height, textView.contentSize.height - 1)

        // サーバーから応答がない状態で、通常入力・Return・削除のいずれも履歴から直ちに復帰する。
        let inputField = try XCTUnwrap(surface.subviews.compactMap { $0 as? UITextField }.first)
        let inputActions: [() -> Void] = [
            { surface.insertText("a") },
            { _ = surface.textFieldShouldReturn(inputField) },
            { surface.deleteBackward() }
        ]
        let expectedOffset = textView.contentOffset.y
        for action in inputActions {
            textView.setContentOffset(.zero, animated: false)
            XCTAssertEqual(textView.contentOffset.y, 0)
            action()
            XCTAssertEqual(textView.contentOffset.y, expectedOffset, accuracy: 1)
        }

        // 特殊キーを通常のボタン操作として発火させ、SSHへ渡すバイト列と修飾キーの1回限りの動作を検証する。
        func buttons(in view: UIView) -> [UIButton] {
            view.subviews.flatMap { child in
                if let button = child as? UIButton { return [button] }
                return buttons(in: child)
            }
        }
        func press(_ title: String) throws {
            let button = try XCTUnwrap(buttons(in: surface).first { $0.configuration?.title == title })
            button.sendActions(for: .touchUpInside)
        }
        let startOfKeys = session.sent.count
        // 物理Tabのキーコマンドがフォーカス移動より優先され、画面上のTabと同じバイトを送る。
        let hardwareTab = try XCTUnwrap(inputField.keyCommands?.last { $0.input == "\t" })
        XCTAssertTrue(hardwareTab.wantsPriorityOverSystemBehavior)
        XCTAssertTrue(UIApplication.shared.sendAction(try XCTUnwrap(hardwareTab.action), to: inputField, from: hardwareTab, for: nil))
        try press("Tab")
        try press("|")
        try press("Ctrl")
        surface.insertText("c")
        surface.insertText("x")
        try press("Alt")
        surface.insertText("b")
        surface.insertText("y")
        try press("^]")
        try press("^S")
        try press("^Z")
        XCTAssertEqual(Array(session.sent.dropFirst(startOfKeys)), [0x09, 0x09, 0x7C, 0x03, 0x78, 0x1B, 0x62, 0x79, 0x1D, 0x13, 0x1A])

        // 同じ接続の描画済みテキストと、変更後の送受信に新設定が反映される。
        var settings = TerminalSettings()
        settings.foreground = .red
        settings.background = .blue
        settings.inputEncoding = .shiftJIS
        settings.outputEncoding = .eucJP
        surface.applySettings(settings)
        surface.insertText("日")
        let encodedInput = try XCTUnwrap("日".data(using: .shiftJIS))
        XCTAssertEqual(Array(session.sent.suffix(encodedInput.count)), Array(encodedInput))

        // 送信先の文字コードで表現できない入力は、別の文字へ置き換えてコマンドとして送らない。
        var rejectedInput = false
        surface.didRejectInput = { rejectedInput = true }
        let beforeRejectedInput = session.sent
        surface.insertText("😀")
        XCTAssertTrue(rejectedInput)
        XCTAssertEqual(session.sent, beforeRejectedInput)
        let encodedOutput = try XCTUnwrap("\r\n確認".data(using: .japaneseEUC))
        session.output?.yield(Array(encodedOutput))
        let settingsDeadline = ContinuousClock.now + .seconds(3)
        while !textView.text.contains("確認"), ContinuousClock.now < settingsDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(textView.text.contains("確認"))
        XCTAssertEqual(textView.backgroundColor, UIColor(settings.background))
        let earlierOutput = (textView.text as NSString).range(of: "end of scrollback")
        if earlierOutput.location != NSNotFound {
            XCTAssertEqual(textView.attributedText.attribute(.foregroundColor, at: earlierOutput.location,
                                                             effectiveRange: nil) as? UIColor, UIColor(settings.foreground))
        } else {
            XCTFail("The existing terminal output should remain visible in the scrollback.")
        }
    }
}

// XCTestではソケットやサーバーを起動せず、端末ビューとSSHSessionの境界だけを検証する。
@MainActor
private final class PrototypeTerminalSession: SSHSession {
    let started = XCTestExpectation(description: "Native terminal opened its shell")
    var output: AsyncThrowingStream<[UInt8], Error>.Continuation?
    var sent: [UInt8] = []
    var dimensions: (Int, Int)?

    func openShell(columns: Int, rows: Int) async throws -> AsyncThrowingStream<[UInt8], Error> {
        dimensions = (columns, rows)
        let (stream, continuation) = AsyncThrowingStream<[UInt8], Error>.makeStream()
        output = continuation
        started.fulfill()
        return stream
    }

    func send(_ bytes: ArraySlice<UInt8>) { sent.append(contentsOf: bytes) }
    func resize(columns: Int, rows: Int) { dimensions = (columns, rows) }
    func disconnect() { output?.finish() }
}
