//
//  KnownHostModel.swift
//  Insterm
//
//  Created by Yusuke Mori on 2026/12/07.
//

import Foundation

// SSHのサーバー鍵はログイン名に関係なく、ホスト名とポートごとに信頼する。
struct KnownHostModel: Identifiable, Hashable {
    let hostname: String
    let port: Int
    let fingerprint: String

    fileprivate static let prefix = "ssh.hostKey."

    var id: String { Self.storageKey(hostname: hostname, port: port) }

    // 従来どおりのキーを使うため、保存済みホストや単発接続で信頼した鍵もそのまま表示できる。
    static func storageKey(hostname: String, port: Int) -> String {
        "\(prefix)\(port).\(hostname.lowercased())"
    }

    static func fingerprint(for credentials: SSHSetupModel, defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: credentials.hostKeyID)
    }

    static func trust(_ fingerprint: String, for credentials: SSHSetupModel, defaults: UserDefaults = .standard) {
        defaults.set(fingerprint, forKey: credentials.hostKeyID)
    }

    static func entries(defaults: UserDefaults = .standard) -> [Self] {
        defaults.dictionaryRepresentation().compactMap { key, value in
            guard key.hasPrefix(prefix), let fingerprint = value as? String,
                  !fingerprint.isEmpty else { return nil }
            // 最初の区切りだけを使う。ドメイン名やIPv4アドレスのピリオドも接続先の一部。
            let endpoint = key.dropFirst(prefix.count).split(separator: ".", maxSplits: 1)
            guard endpoint.count == 2, let port = Int(endpoint[0]), (1...65535).contains(port) else { return nil }
            let entry = Self(hostname: String(endpoint[1]), port: port, fingerprint: fingerprint)
            return entry.id == key ? entry : nil
        }.sorted { lhs, rhs in
            lhs.hostname == rhs.hostname ? lhs.port < rhs.port : lhs.hostname.localizedStandardCompare(rhs.hostname) == .orderedAscending
        }
    }

    func revoke(defaults: UserDefaults = .standard) {
        // 表示中に信頼情報が変わった場合、確認した指紋とは別の記録を消さない。
        guard defaults.string(forKey: id) == fingerprint else { return }
        defaults.removeObject(forKey: id)
    }
}
