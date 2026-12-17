//
//  HostCredentialModel.swift
//  Insterm
//
//  Created by Yusuke Mori on 2026/12/05.
//

import Foundation
import Security

// レコードのIDで見つけた後、保存時の接続先と照合する。CloudKitでホスト、ポート、
// ユーザー名または認証方式が変わっても、以前の認証情報を新しい接続先には渡さない。
struct HostCredential: Codable {
    let endpoint: SSHConnectionEndpoint
    var password: String?
    var privateKey: Data?
    var privateKeyName: String?
    var privateKeyID: UUID?

    func matches(_ current: SSHConnectionEndpoint) -> Bool { endpoint == current }
}

enum HostCredentialModel {
    private static let service = "dev.yumori.Insterm.saved-ssh-credential"

    struct StorageError: LocalizedError {
        var errorDescription: String? { String(localized: "The saved credential could not be accessed.") }
    }

    static func read(id: UUID, endpoint: SSHConnectionEndpoint) throws -> HostCredential? {
        try entry(id: id, endpoint: endpoint)?.credential
    }

    // 既存の端末専用の認証情報を優先する。同じIDでも照合先が違う項目は候補にしない。
    static func entry(id: UUID, endpoint: SSHConnectionEndpoint) throws -> (credential: HostCredential, syncs: Bool)? {
        for syncs in [false, true] {
            guard let data = try readData(query(id, syncs: syncs)) else { continue }
            let credential = try JSONDecoder().decode(HostCredential.self, from: data)
            if credential.matches(endpoint) { return (credential, syncs) }
        }
        return nil
    }

    // 保存した接続先と一致する認証情報だけを取り出す。この端末にない場合は通信を始めない。
    @MainActor
    static func connectionCredentials(id: UUID, endpoint: SSHConnectionEndpoint, usesTmux: Bool = false) throws -> SSHSetupModel {
        if endpoint.method == .telnet {
            // Telnetの自動入力は、同じ接続先に対してこの端末で保存された資格情報だけを使う。
            let entry = try entry(id: id, endpoint: endpoint)
            let password = entry?.syncs == false ? entry?.credential.password ?? "" : ""
            return SSHSetupModel(hostname: endpoint.hostname, port: endpoint.port, username: endpoint.username,
                                 authentication: .password(password), method: .telnet)
        }
        let credential = try read(id: id, endpoint: endpoint)
        let authentication: SSHSetupModel.Authentication
        switch endpoint.authenticationMethod {
        case .password:
            guard let password = credential?.password else { throw MissingCredential.password }
            authentication = .password(password)
        case .publicKey:
            if let keyID = credential?.privateKeyID, let key = try PrivateKeyModel.read(id: keyID) {
                authentication = .fileKey(key.data, passphrase: key.passphrase)
            } else if let legacyKey = credential?.privateKey {
                // 鍵一覧の導入前にホストごとに保存した鍵も利用する。
                authentication = .fileKey(legacyKey, passphrase: "")
            } else {
                throw MissingCredential.privateKey
            }
        }
        return SSHSetupModel(hostname: endpoint.hostname, port: endpoint.port,
                             username: endpoint.username, authentication: authentication, tmuxSessionID: usesTmux && endpoint.method == .ssh ? id : nil, method: endpoint.method)
    }

    enum MissingCredential: LocalizedError {
        case password, privateKey

        var errorDescription: String? {
            switch self {
            case .password: String(localized: "No password is saved on this device. Save one in Edit Host.")
            case .privateKey: String(localized: "No private key is available on this device. Select one in Edit Host.")
            }
        }
    }

    fileprivate static func readData(_ query: [String: Any]) throws -> Data? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw StorageError() }
        return data
    }

    static func save(_ credential: HostCredential, id: UUID, syncs: Bool = false,
                     replacing previousScope: Bool? = nil) throws {
        try saveData(JSONEncoder().encode(credential), query: query(id, syncs: syncs))
        // 新しい保存が成功してから、現在の端末で使っていた旧スコープを取り除く。
        if let previousScope, previousScope != syncs {
            try remove(id: id, syncs: previousScope)
        }
    }

    fileprivate static func saveData(_ data: Data, query lookup: [String: Any], label: String? = nil) throws {
        var values: [String: Any] = [kSecValueData as String: data]
        values[kSecAttrLabel as String] = label
        let updated = SecItemUpdate(lookup as CFDictionary, values as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw StorageError() }

        var item = lookup.merging(values) { _, value in value }
        let syncs = lookup[kSecAttrSynchronizable as String] as? Bool == true
        item[kSecAttrAccessible as String] = syncs
            ? kSecAttrAccessibleWhenUnlocked : kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            // 同期とローカル更新が重なって項目が先に届いた場合は、同じスコープで更新する。
            guard SecItemUpdate(lookup as CFDictionary, values as CFDictionary) == errSecSuccess else {
                throw StorageError()
            }
        } else if status != errSecSuccess {
            throw StorageError()
        }
    }

    static func remove(id: UUID, syncs: Bool? = nil) throws {
        try removeItems(syncs: syncs) { query(id, syncs: $0) }
    }

    // 同期範囲を指定しなければ、端末内と同期可能な項目を順に削除する。
    fileprivate static func removeItems(syncs: Bool?, query: (Bool) -> [String: Any]) throws {
        for scope in syncs.map({ [$0] }) ?? [false, true] {
            try removeItem(query(scope))
        }
    }

    fileprivate static func removeItem(_ query: [String: Any]) throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw StorageError() }
    }

    private static func query(_ id: UUID, syncs: Bool) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString,
            kSecAttrSynchronizable as String: syncs,
        ]
    }
}

// ホストには鍵のIDだけを紐付ける。鍵を更新すれば、そのIDを使うすべてのホストに反映される。
struct PrivateKeyModel: Codable {
    struct Summary: Codable, Identifiable {
        var id = UUID()
        var name: String
        var syncs: Bool? = nil
    }

    var summary: Summary
    var data: Data
    var passphrase: String
    // 旧レコードは公開鍵を持たない。生成済みの鍵だけ公開鍵のコピーを提供する。
    var publicKey: String? = nil

    private static let serviceQuery: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "dev.yumori.Insterm.private-key",
    ]

    // 一覧ではKeychainの属性だけを取得し、秘密鍵とパスフレーズは必要な項目だけ読み込む。
    static func list() throws -> [Summary] {
        var query = serviceQuery
        query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else {
            throw HostCredentialModel.StorageError()
        }
        var summaries: [UUID: Summary] = [:]
        for item in items {
            guard let account = item[kSecAttrAccount as String] as? String,
                  let id = UUID(uuidString: account),
                  let name = item[kSecAttrLabel as String] as? String else { continue }
            let syncs = item[kSecAttrSynchronizable as String] as? Bool == true
            // 移行途中に同じIDが両方に存在しても、読み出し順と同じく端末内の項目を優先する。
            if summaries[id] == nil || !syncs { summaries[id] = Summary(id: id, name: name, syncs: syncs) }
        }
        return summaries.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func read(id: UUID) throws -> Self? {
        for syncs in [false, true] {
            guard let data = try HostCredentialModel.readData(query(id, syncs: syncs)) else { continue }
            var key = try JSONDecoder().decode(Self.self, from: data)
            key.summary.syncs = syncs
            return key
        }
        return nil
    }

    func save(replacing previousScope: Bool? = nil) throws {
        let syncs = summary.syncs == true
        // 名前・鍵・パスフレーズを一緒に更新し、新規保存に成功するまで既存の鍵を保持する。
        try HostCredentialModel.saveData(JSONEncoder().encode(self), query: Self.query(summary.id, syncs: syncs), label: summary.name)
        if let previousScope, previousScope != syncs {
            try HostCredentialModel.removeItem(Self.query(summary.id, syncs: previousScope))
        }
    }

    static func remove(id: UUID, syncs: Bool? = nil) throws {
        try HostCredentialModel.removeItems(syncs: syncs) { query(id, syncs: $0) }
    }

    private static func query(_ id: UUID, syncs: Bool) -> [String: Any] {
        var query = serviceQuery
        query[kSecAttrAccount as String] = id.uuidString
        query[kSecAttrSynchronizable as String] = syncs
        return query
    }
}
