//
//  HostProfileModel.swift
//  Insterm
//
//  Created by Yusuke Mori on 2026/12/05.
//

import Foundation
import SwiftData

#if DEBUG
import CoreData
import OSLog
#endif

enum HostConnectionMethod: String, Codable, CaseIterable, Sendable {
    case ssh = "SSH", telnet = "Telnet"

    var port: Int { self == .telnet ? 23 : 22 }
}

enum SSHAuthenticationMethod: String, Codable, Hashable {
    case password, publicKey
}

// 接続先の比較とKeychainの照合で同じ境界を使う。ホスト名の大文字・小文字は区別しない。
// ユーザー名はサーバーによって区別されるため、入力された値をそのまま比較する。
struct SSHConnectionEndpoint: Codable, Equatable {
    let hostname: String
    let port: Int
    let username: String
    let authenticationMethod: SSHAuthenticationMethod
    // 旧Keychainレコードにこのキーがなくても、従来のSSH資格情報を復元できる。
    private let storedMethod: String?
    var method: HostConnectionMethod { storedMethod.flatMap(HostConnectionMethod.init(rawValue:)) ?? .ssh }

    init(hostname: String, port: Int, username: String, authenticationMethod: SSHAuthenticationMethod, method: HostConnectionMethod = .ssh) {
        self.hostname = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        self.port = port
        self.username = username
        self.authenticationMethod = authenticationMethod
        storedMethod = method.rawValue
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.hostname.caseInsensitiveCompare(rhs.hostname) == .orderedSame &&
        lhs.port == rhs.port && lhs.username == rhs.username &&
        lhs.authenticationMethod == rhs.authenticationMethod && lhs.method == rhs.method
    }

    static func validatedPort(_ value: String) -> Int? {
        if value.isEmpty { return 22 }
        guard let port = Int(value), (1...65535).contains(port) else { return nil }
        return port
    }
}

// CloudKitへ転送する値だけを定義する。非オプショナルの属性には初期値を設定し、
// CloudKitでサポートされない一意制約は使わない。認証情報とホスト鍵の信頼情報は含めない。
@Model
final class HostProfileModel {
    var id: UUID = UUID()
    var name: String = ""
    // 未割り当ての既存ホストは一覧直下に表示する。端末間ではフォルダのUUIDで所属を照合する。
    var folderID: UUID?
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

    init(name: String = "", endpoint: SSHConnectionEndpoint) {
        self.name = name
        updateEndpoint(endpoint)
    }

    var selectedIcon: HostIcon? {
        guard let value = platformOverrideName else { return nil }
        return HostIcon(rawValue: value) ?? HostPlatform(rawValue: value)?.icon
    }

    var displayIcon: HostIcon? {
        selectedIcon ?? platformName.flatMap(HostPlatform.init(rawValue:))?.icon
    }

    var endpoint: SSHConnectionEndpoint {
        SSHConnectionEndpoint(
            hostname: hostname, port: port, username: username,
            authenticationMethod: SSHAuthenticationMethod(rawValue: authenticationMethodName) ?? .password,
            method: HostConnectionMethod(rawValue: connectionMethodName) ?? .ssh
        )
    }

    func updateEndpoint(_ endpoint: SSHConnectionEndpoint) {
        if hostname.caseInsensitiveCompare(endpoint.hostname) != .orderedSame || port != endpoint.port {
            platformName = nil
        }
        hostname = endpoint.hostname
        port = endpoint.port
        username = endpoint.username
        authenticationMethodName = endpoint.authenticationMethod.rawValue
        connectionMethodName = endpoint.method.rawValue
    }
}

// ホストとは別のレコードにして、フォルダの名前変更や削除で接続情報を変更しない。
@Model
final class HostFolderModel {
    var id: UUID = UUID()
    var name: String = ""

    init(name: String) {
        self.name = name
    }

    func remove(from context: ModelContext) throws {
        // 所属の解除とフォルダの削除を同じ保存で確定する。
        let folderID = id
        let members = try context.fetch(FetchDescriptor<HostProfileModel>(
            predicate: #Predicate { $0.folderID == folderID }
        ))
        for host in members { host.folderID = nil }
        context.delete(self)
        try HostPersistence.save(context)
    }
}

enum HostPersistence {
    static let modelTypes: [any PersistentModel.Type] = [HostProfileModel.self, HostFolderModel.self]

    static let cloudContainerID = "iCloud.dev.yumori.Insterm"

    // 実運用はプライベートデータベースを明示する。プレビューとUIテストは別の一時ストアを使う。
    static func makeContainer(inMemory: Bool = false) throws -> ModelContainer {
        let configuration = ModelConfiguration(
            isStoredInMemoryOnly: inMemory,
            cloudKitDatabase: inMemory ? .none : .private(cloudContainerID)
        )
        #if DEBUG
        if !inMemory && ProcessInfo.processInfo.arguments.contains("-initialize-connections-cloudkit-schema") {
            try initializeDevelopmentSchema(at: configuration.url)
        }
        #endif
        return try ModelContainer(for: Schema(modelTypes), configurations: configuration)
    }

    #if DEBUG
    private enum SchemaInitializationError: Error {
        case invalidModel, storeNotLoaded
    }

    // 開発者が起動引数を設定したときだけCloudKitの開発スキーマを初期化する。
    // 同じストアをCore DataとSwiftDataから同時に開かないよう、初期化後にCore Data側を閉じる。
    private static func initializeDevelopmentSchema(at url: URL) throws {
        try autoreleasepool {
            guard let model = NSManagedObjectModel.makeManagedObjectModel(for: modelTypes) else {
                throw SchemaInitializationError.invalidModel
            }
            let description = NSPersistentStoreDescription(url: url)
            description.shouldAddStoreAsynchronously = false
            description.cloudKitContainerOptions = NSPersistentCloudKitContainerOptions(containerIdentifier: cloudContainerID)

            let container = NSPersistentCloudKitContainer(name: "InstermConnections", managedObjectModel: model)
            container.persistentStoreDescriptions = [description]
            container.loadPersistentStores { _, error in
                if let error {
                    Logger(subsystem: "dev.yumori.Insterm", category: "SavedConnections")
                        .error("Could not load the CloudKit development store: \(error.localizedDescription, privacy: .private)")
                }
            }
            let coordinator = container.persistentStoreCoordinator
            guard let store = coordinator.persistentStores.first else { throw SchemaInitializationError.storeNotLoaded }
            try container.initializeCloudKitSchema()
            try coordinator.remove(store)
        }
    }
    #endif

    // 登録・削除・端末設定の保存で共通化する。保存に失敗した変更を一覧に残さない。
    static func save(_ context: ModelContext) throws {
        do { try context.save() }
        catch {
            context.rollback()
            throw error
        }
    }
}

// SSH識別文字列にOS名が含まれる場合のみ判別する。OpenSSHという製品名だけではOSは分からない。
enum HostPlatform: String {
    case ubuntu, debian, fedora, archLinux, raspberryPi, linux, macOS, windows, bsd
    case routerOS, openWrt, cisco, junos, aristaEOS, edgeOS, vyos, fortiOS
    case router, networkSwitch, firewall, networkDevice

    init?(sshBanner: String) {
        let banner = sshBanner.lowercased()
        // 機器固有の文字列がOSの系統名と一緒に含まれる場合は、機器を優先する。
        let identifiers: [(HostPlatform, [String])] = [
            (.routerOS, ["mikrotik", "routeros"]), (.openWrt, ["openwrt"]),
            (.cisco, ["cisco", "nx-os"]), (.junos, ["junos", "juniper"]),
            (.aristaEOS, ["arista"]), (.edgeOS, ["edgeos", "ubnt"]), (.vyos, ["vyos"]),
            (.fortiOS, ["fortios", "fortigate"]), (.windows, ["windows"]),
            (.macOS, ["macos", "darwin"]), (.bsd, ["freebsd", "openbsd", "netbsd", "dragonfly"]),
            (.ubuntu, ["ubuntu"]), (.raspberryPi, ["raspbian", "raspberry pi"]),
            (.fedora, ["fedora"]), (.archLinux, ["archlinux", "arch linux"]),
            (.debian, ["debian"]), (.linux, ["linux"]),
        ]
        guard let match = identifiers.first(where: { $0.1.contains(where: banner.contains) }) else { return nil }
        self = match.0
    }

    // 古いOS・ベンダー名で保存された値も、機器の種類に変換して表示する。
    // Cisco・Junosの識別文字列では機器の役割が分からないので、汎用アイコンに任せる。
    var icon: HostIcon? {
        switch self {
        case .ubuntu, .debian, .fedora, .archLinux, .raspberryPi, .linux, .bsd: .server
        case .macOS, .windows: .pc
        case .router, .routerOS, .openWrt, .edgeOS, .vyos: .router
        case .networkSwitch, .aristaEOS: .networkSwitch
        case .firewall, .fortiOS: .firewall
        case .networkDevice, .cisco, .junos: nil
        }
    }
}

enum HostIcon: String, CaseIterable {
    case server, pc, router, networkSwitch, firewall

    var displayName: String {
        switch self {
        case .server: String(localized: "Server")
        case .pc: "PC"
        case .router: String(localized: "Router")
        case .networkSwitch: String(localized: "Network Switch")
        case .firewall: String(localized: "Firewall")
        }
    }

    var symbol: String {
        switch self {
        case .server: "server.rack"
        case .pc: "desktopcomputer"
        case .router: "wifi"
        case .networkSwitch: "point.3.connected.trianglepath.dotted"
        case .firewall: "shield"
        }
    }
}
