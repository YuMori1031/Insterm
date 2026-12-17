//
//  InstermTests.swift
//  InstermTests
//
//  Created by Yusuke Mori on 2023/11/02.
//

import Foundation
import Network
import SwiftData
import XCTest

import UIKit

@testable import Insterm

// フォルダ追加前の永続化属性とエンティティ名を再現する。既存ストアの移行検証にだけ使う。
private enum BeforeHostFolders {
    @Model
    final class HostProfileModel {
        var id: UUID = UUID()
        var name: String = ""
        var hostname: String = ""
        var port: Int = 22
        var username: String = ""
        var authenticationMethodName: String = SSHAuthenticationMethod.password.rawValue
        var inputEncodingName: String = TerminalEncoding.utf8.rawValue
        var outputEncodingName: String = TerminalEncoding.utf8.rawValue
        // ホストごとの作業再開設定。既存の保存データや新規ホストでは既定で無効にする。
        var usesTmux: Bool = false
        // 既存ホストは未設定をオフとして扱い、ログ本体はCloudKitに保存しない。
        var automaticallyRecordsLog: Bool?
        var connectionMethodName: String = HostConnectionMethod.ssh.rawValue
        var textSize: Double = 12
        var foregroundRGB: Int = 0xFFFFFF
        var backgroundRGB: Int = 0x000000
        var platformName: String?
        // 自動検出と明示的な指定を別々に保存する。再接続で利用者の選択を上書きしない。
        var platformOverrideName: String?
        init() {}
    }
}

final class InstermTests: XCTestCase {

    // フォルダだけを削除し、ホストの所属解除と接続設定の保持を保存し直したストアから確認する。
    @MainActor
    func testDeletingFolderKeepsHostsAtRoot() throws {
        let container = try HostPersistence.makeContainer(inMemory: true)
        let context = container.mainContext
        let folder = HostFolderModel(name: "Home")
        let otherFolder = HostFolderModel(name: "Work")
        let endpoint = SSHConnectionEndpoint(hostname: "example.test", port: 2222,
                                             username: "demo", authenticationMethod: .password)
        let host = HostProfileModel(name: "Home server", endpoint: endpoint)
        let otherHost = HostProfileModel(name: "Work server", endpoint: endpoint)
        let hostID = host.id
        host.folderID = folder.id
        otherHost.folderID = otherFolder.id
        host.textSize = 18
        context.insert(folder)
        context.insert(otherFolder)
        context.insert(host)
        context.insert(otherHost)
        try HostPersistence.save(context)

        try folder.remove(from: context)

        let reader = ModelContext(container)
        let hosts = try reader.fetch(FetchDescriptor<HostProfileModel>())
        let restored = try XCTUnwrap(hosts.first { $0.id == hostID })
        XCTAssertNil(restored.folderID)
        XCTAssertEqual(restored.endpoint, endpoint)
        XCTAssertEqual(restored.textSize, 18)
        XCTAssertEqual(hosts.first { $0.id == otherHost.id }?.folderID, otherFolder.id)
        XCTAssertEqual(try reader.fetch(FetchDescriptor<HostFolderModel>()).map(\.id), [otherFolder.id])
    }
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
            let oldContainer = try ModelContainer(for: BeforeHostFolders.HostProfileModel.self,
                                                  configurations: configuration)
            let profile = BeforeHostFolders.HostProfileModel()
            profile.name = "Test host"
            profile.hostname = endpoint.hostname
            profile.port = endpoint.port
            profile.username = endpoint.username
            profile.authenticationMethodName = endpoint.authenticationMethod.rawValue
            profile.connectionMethodName = endpoint.method.rawValue
            profile.textSize = preferences.textSize
            profile.foregroundRGB = preferences.foregroundRGB
            profile.backgroundRGB = preferences.backgroundRGB
            profile.inputEncodingName = preferences.inputEncodingName
            profile.outputEncodingName = preferences.outputEncodingName
            oldContainer.mainContext.insert(profile)
            try oldContainer.mainContext.save()
            recordID = profile.id
        }

        let reopened = try ModelContainer(for: Schema(HostPersistence.modelTypes), configurations: configuration)
        let profiles = try reopened.mainContext.fetch(FetchDescriptor<HostProfileModel>())
        XCTAssertEqual(profiles.count, 1)
        let profile = try XCTUnwrap(profiles.first)
        XCTAssertEqual(profile.id, recordID)
        XCTAssertNil(profile.folderID)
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
        let generatedKeys: [Data]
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

        // アプリの生成鍵をそのまま本番と同じlibssh2に渡し、両方で認証できることを確認する。
        if !requiresLegacy {
            XCTAssertEqual(fixture.generatedKeys.count, SSHKeyAlgorithm.allCases.count)
            for key in fixture.generatedKeys {
                // 生成した秘密鍵を暗号化しても、接続時に復号して同じ公開鍵で認証できる。
                let passphrase = "fixture-generated-key-passphrase"
                let protectedKey = try GeneratedSSHKeyProtection.seal(key, passphrase: passphrase)
                let configuration = SSHSetupModel(hostname: "127.0.0.1", port: fixture.port,
                                                  username: fixture.username,
                                                  authentication: .fileKey(protectedKey, passphrase: passphrase))
                let generatedConnection = try await SSHConnectionModel.connect(configuration)
                generatedConnection.disconnect()
            }
        }
    }
}

extension InstermTests {
    // どちらの鍵も秘密部を暗号化し、正しいパスフレーズだけで既存の読み込み形式に戻せることを確認する。
    func testGeneratedKeysCanBeProtectedWithAnOptionalPassphrase() throws {
        let passphrase = "fixture-passphrase"
        for algorithm in SSHKeyAlgorithm.allCases {
            let pair = try algorithm.generate(passphrase: passphrase)
            XCTAssertFalse(String(decoding: pair.privateKey, as: UTF8.self).contains("-----BEGIN"))
            XCTAssertThrowsError(try GeneratedSSHKeyProtection.open(pair.privateKey, passphrase: "incorrect"))
            let unlocked = try GeneratedSSHKeyProtection.open(pair.privateKey, passphrase: passphrase)
            XCTAssertTrue(String(decoding: unlocked.data, as: UTF8.self).contains("PRIVATE KEY-----"))
            XCTAssertTrue(unlocked.passphrase.isEmpty)
        }
    }

    // 方式情報を持たない旧KeychainレコードはSSHとして扱い、Telnet用には使わない。
    func testLegacyConnectionEndpointDefaultsToSSH() throws {
        let legacy = Data(#"{"hostname":"lab.example","port":22,"username":"admin","authenticationMethod":"password"}"#.utf8)
        let endpoint = try JSONDecoder().decode(SSHConnectionEndpoint.self, from: legacy)
        XCTAssertEqual(endpoint.method, .ssh)
        XCTAssertNotEqual(endpoint, SSHConnectionEndpoint(hostname: "lab.example", port: 22,
                                                          username: "admin", authenticationMethod: .password, method: .telnet))
    }

    // TCPで分割された交渉を再現し、IAC命令が端末の本文に混ざらないことを確認する。
    func testTelnetNegotiationHandlesFragmentedCommands() {
        var client = TelnetNegotiationModel()
        XCTAssertEqual(client.receive(Data([65, 255])).text, [65])
        XCTAssertEqual(client.receive(Data([251, 1])).reply, [255, 253, 1])
        XCTAssertTrue(client.receive(Data([255, 251, 1])).reply.isEmpty)
        XCTAssertEqual(client.receive(Data([255, 253, 42])).reply, [255, 252, 42])
        XCTAssertEqual(client.receive(Data([255, 255, 66])).text, [255, 66])
        XCTAssertEqual(client.encode([13][...]), [13, 10])
        XCTAssertEqual(client.encode([255][...]), [255, 255])
        XCTAssertEqual(client.receive(Data([255, 253, 31])).reply,
                       [255, 251, 31, 255, 250, 31, 0, 80, 0, 24, 255, 240])
        XCTAssertEqual(client.resize(columns: 255, rows: 40),
                       [255, 250, 31, 0, 255, 255, 0, 40, 255, 240])
    }

    // TCP接続が準備できてから、交渉とログインプロンプトが端末向けストリームに届くことを確認する。
    @MainActor
    func testTelnetOpensTerminalOverLoopback() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let listening = expectation(description: "Telnet fixture ready")
        let negotiation = expectation(description: "Client accepted remote echo")
        listener.stateUpdateHandler = { state in
            if case .ready = state { listening.fulfill() }
        }
        listener.newConnectionHandler = { client in
            client.start(queue: .main)
            client.send(content: Data([255, 251, 1] + Array("login:".utf8)), completion: .contentProcessed { _ in })
            client.receive(minimumIncompleteLength: 3, maximumLength: 3) { bytes, _, _, _ in
                XCTAssertEqual(bytes, Data([255, 253, 1]))
                negotiation.fulfill()
                client.cancel()
            }
        }
        defer { listener.cancel() }
        listener.start(queue: .main)
        await fulfillment(of: [listening], timeout: 5)
        let port = try XCTUnwrap(listener.port)
        let config = SSHSetupModel(hostname: "127.0.0.1", port: Int(port.rawValue), username: "",
                                   authentication: .password(""), method: .telnet)
        let telnet = try await TelnetConnectionModel.connect(config)
        defer { telnet.disconnect() }
        let stream = try await telnet.openShell(columns: 80, rows: 24)
        var prompt: [UInt8] = []
        for try await bytes in stream { prompt += bytes }
        XCTAssertEqual(String(decoding: prompt, as: UTF8.self), "login:")
        await fulfillment(of: [negotiation], timeout: 5)
    }

    // 保存した資格情報を本番と同じ経路で読み、TCP上でプロンプトの順番と送信内容を照合する。
    @MainActor
    func testSavedTelnetCredentialsLogInOverLoopback() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let listening = expectation(description: "Telnet login fixture ready")
        listener.stateUpdateHandler = { state in
            if case .ready = state { listening.fulfill() }
        }
        listener.newConnectionHandler = { client in
            client.start(queue: .main)
            client.send(content: Data("fixture log".utf8), completion: .contentProcessed { _ in
                client.send(content: Data("in: ".utf8), completion: .contentProcessed { _ in })
            })
            let username = Data("fixture-user\r\n".utf8)
            client.receive(minimumIncompleteLength: username.count, maximumLength: username.count) { bytes, _, _, _ in
                XCTAssertEqual(bytes, username)
                client.send(content: Data("\r\nPassword: ".utf8), completion: .contentProcessed { _ in })
                let password = Data("fixture-password\r\n".utf8)
                client.receive(minimumIncompleteLength: password.count, maximumLength: password.count) { bytes, _, _, _ in
                    XCTAssertEqual(bytes, password)
                    client.send(content: Data("\r\nfixture$ ".utf8), isComplete: true, completion: .contentProcessed { _ in
                        client.cancel()
                    })
                }
            }
        }
        listener.start(queue: .main)
        defer { listener.cancel() }
        await fulfillment(of: [listening], timeout: 5)

        let port = try XCTUnwrap(listener.port)
        let id = UUID()
        let endpoint = SSHConnectionEndpoint(hostname: "127.0.0.1", port: Int(port.rawValue), username: "fixture-user",
                                            authenticationMethod: .password, method: .telnet)
        defer { try? HostCredentialModel.remove(id: id) }
        try HostCredentialModel.save(HostCredential(endpoint: endpoint, password: "fixture-password"), id: id)
        let credentials = try HostCredentialModel.connectionCredentials(id: id, endpoint: endpoint)
        let telnet = try await TelnetConnectionModel.connect(credentials)
        let timeout = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            telnet.disconnect()
        }
        defer { timeout.cancel(); telnet.disconnect() }
        let stream = try await telnet.openShell(columns: 80, rows: 24)
        var output: [UInt8] = []
        for try await bytes in stream { output += bytes }
        XCTAssertTrue(String(decoding: output, as: UTF8.self).contains("fixture$ "))
    }

    func testTelnetLoginDoesNotRepeatOrSendPasswordBeforeUsername() throws {
        let settings = SSHSetupModel(hostname: "example.invalid", port: 23, username: "user",
                                     authentication: .password("secret"), method: .telnet)
        var login = try XCTUnwrap(TelnetLoginModel(settings: settings))
        XCTAssertTrue(login.receive(Array("Welcome. Contact support about your password:".utf8)).reply.isEmpty)
        XCTAssertEqual(login.receive(Array("\r\nUsername: ".utf8)).reply, Array("user\r\n".utf8))
        let retry = login.receive(Array("login: ".utf8))
        XCTAssertTrue(retry.reply.isEmpty)
        XCTAssertTrue(retry.finished)

        var unexpected = try XCTUnwrap(TelnetLoginModel(settings: settings))
        let passwordFirst = unexpected.receive(Array("Password: ".utf8))
        XCTAssertTrue(passwordFirst.reply.isEmpty)
        XCTAssertTrue(passwordFirst.finished)

        // パスワードだけを要求する機器向けに、ユーザー名が空の場合だけ最初のPasswordに応じる。
        let passwordOnly = SSHSetupModel(hostname: "example.invalid", port: 23, username: "",
                                         authentication: .password("secret"), method: .telnet)
        var loginWithoutUsername = try XCTUnwrap(TelnetLoginModel(settings: passwordOnly))
        let passwordReply = loginWithoutUsername.receive(Array("Password: ".utf8))
        XCTAssertEqual(passwordReply.reply, Array("secret\r\n".utf8))
        XCTAssertTrue(passwordReply.finished)
    }

    @MainActor
    func testSFTPListsAndTransfersFiles() async throws {
        guard ProcessInfo.processInfo.environment["INSTERM_SFTP_TEST"] == "1",
              let json = ProcessInfo.processInfo.environment["INSTERM_SSH_TEST_FIXTURE"] else {
            throw XCTSkip("Run Scripts/test-ssh-regression.sh with --sftp.")
        }
        let fixture = try JSONDecoder().decode(SSHFixture.self, from: Data(json.utf8))
        let config = SSHSetupModel(hostname: "127.0.0.1", port: fixture.port, username: fixture.username,
                                   authentication: .fileKey(fixture.key, passphrase: fixture.passphrase), opensFiles: true)
        let defaults = UserDefaults.standard
        let previous = defaults.string(forKey: config.hostKeyID)
        defaults.set(fixture.fingerprint, forKey: config.hostKeyID)
        defer { defaults.set(previous, forKey: config.hostKeyID) }

        var stage = "authenticate"
        do {
            let connection = try await SSHConnectionModel.connect(config)
            defer { connection.disconnect() }
            stage = "list"
            let files = try await connection.listFiles(at: ".")
            XCTAssertTrue(files.contains { $0.name == "sftp-example.txt" && $0.isRegularFile })
            let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: folder) }

            // 64 KiBを越えるバイナリを往復させ、文字列変換や分割書き込みで壊れないことを確認する。
            let data = Data((0..<150_000).map { UInt8(truncatingIfNeeded: $0) })
            let upload = folder.appending(path: "upload.bin")
            let download = folder.appending(path: "download.bin")
            stage = "prepare local data"
            try data.write(to: upload)
            stage = "upload"
            try await connection.uploadFile(from: upload, to: "./upload.bin")
            do {
                try await connection.uploadFile(from: upload, to: "./upload.bin")
                XCTFail("An existing remote file was overwritten.")
            } catch SSHConnectionModel.FileTransferError.refused {}
            stage = "download"
            try await connection.downloadFile(at: "./upload.bin", to: download)
            XCTAssertEqual(try Data(contentsOf: download), data)
        } catch {
            XCTFail("SFTP \(stage): \(String(reflecting: error))")
        }
    }
}
