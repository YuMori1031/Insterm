//
//  ShellSetupModel.swift
//  Insterm
//
//  Created by Yusuke Mori on 2024/12/27.
//

import Foundation

// 設定画面の入力を接続ボタンを押した時点でまとめた値。
// 初回のホスト鍵確認後も、画面の入力欄を読み直さず、この値で同じ接続先と認証情報を使う。
struct SSHSetupModel: Sendable {
    let hostname: String
    let port: Int
    let username: String
    let authentication: Authentication
    // 有効化した保存済みホストのID。再接続してもサーバー上の同じtmuxセッションを指定できる。
    var tmuxSessionID: UUID?
    var method: HostConnectionMethod = .ssh
    // 同じSSH接続設定から、今回だけファイル転送を開始する。ホストの保存データには含めない。
    var opensFiles = false

    enum Authentication: Sendable {
        case password(String)
        case fileKey(Data, passphrase: String)
    }

    var endpoint: SSHConnectionEndpoint {
        let method: SSHAuthenticationMethod
        switch authentication {
        case .password: method = .password
        case .fileKey: method = .publicKey
        }
        return SSHConnectionEndpoint(hostname: hostname, port: port, username: username, authenticationMethod: method, method: self.method)
    }

    // 接続先をホスト名とポートの組で識別し、確認済みのホスト鍵を保存する。
    var hostKeyID: String { KnownHostModel.storageKey(hostname: hostname, port: port) }
}

// 読み込みサイズと形式を確認し、秘密鍵の解析と復号はSSHライブラリに任せる。
enum OpenSSHClientKey {
    enum ImportError: LocalizedError {
        case unsupported, unreadable

        var errorDescription: String? {
            switch self {
            case .unsupported: return String(localized: "Choose a private key in OpenSSH or PEM format.")
            case .unreadable: return String(localized: "The private key file could not be read.")
            }
        }
    }

    static func read(from url: URL) throws -> Data {
        // ファイルプロバイダのアクセス権は読み込み中だけ保持する。呼び出し元には内容だけを渡す。
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let data: Data
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            data = try file.read(upToCount: 65_537) ?? Data()
        } catch {
            throw ImportError.unreadable
        }
        // 拡張子の付いていない鍵も選べるよう、ファイル名ではなく秘密鍵のヘッダーとフッターで判定する。
        let keyFormats = ["OPENSSH PRIVATE KEY", "RSA PRIVATE KEY", "EC PRIVATE KEY", "PRIVATE KEY", "ENCRYPTED PRIVATE KEY"]
        guard data.count <= 65_536, let text = String(data: data, encoding: .utf8) else {
            throw ImportError.unsupported
        }
        let lines = text.split(whereSeparator: \.isNewline)
        guard keyFormats.contains(where: {
            lines.first == "-----BEGIN \($0)-----" && lines.last == "-----END \($0)-----"
        }) else {
            throw ImportError.unsupported
        }
        return data
    }
}

// 接続の段階に応じて画面に伝えるエラー。
// 未確認のホスト鍵だけは確認ダイアログを出すため、表示する指紋も持たせる。
enum SSHSessionError: LocalizedError {
    case invalidPort, authorizationFailed, hostKeyChanged, disconnected, timedOut
    case tcpConnectionTimedOut, handshakeTimedOut
    case handshakeFailed(Int32), channelReadFailed(Int32), remoteShellClosed
    case untrustedHost(String), ptyRejected, shellRejected, fileKeyAuthenticationFailed

    var errorDescription: String? {
        switch self {
        case .invalidPort: return String(localized: "Enter a port between 1 and 65535.")
        case .fileKeyAuthenticationFailed: return String(localized: "Public key authentication failed. Check the key and passphrase.")
        case .authorizationFailed: return String(localized: "Authentication with host failed.")
        case .hostKeyChanged: return String(localized: "The server host key has changed.")
        case .disconnected: return String(localized: "The SSH connection closed.")
        case .tcpConnectionTimedOut:
            return String(localized: "The connection to the server timed out. Check your network and the server address and port.")
        case .handshakeTimedOut:
            return String(localized: "The server was reached, but SSH key exchange timed out.")
        case .handshakeFailed(let code):
            return String(localized: "SSH negotiation failed before authentication (code \(Int(code))).")
        case .channelReadFailed(let code):
            return String(localized: "The SSH channel stopped receiving data (code \(Int(code))).")
        case .remoteShellClosed:
            return String(localized: "The remote shell ended after authentication.")
        case .timedOut: return String(localized: "The SSH request timed out.")
        case .untrustedHost: return String(localized: "Verify the server host key before connecting.")
        case .ptyRejected: return String(localized: "The server rejected the PTY request.")
        case .shellRejected: return String(localized: "The server rejected the shell request.")
        }
    }
}

// 端末画面が認証方式に関係なく、対話シェルを同じ操作で扱うためのインターフェース。
protocol SSHSession: Sendable {
    @MainActor func openShell(columns: Int, rows: Int) async throws -> AsyncThrowingStream<[UInt8], Error>
    @MainActor func send(_ bytes: ArraySlice<UInt8>)
    @MainActor func resize(columns: Int, rows: Int)
    @MainActor func disconnect()
}
