//
//  ShellConnectionModel.swift
//  Insterm
//
//  Created by Yusuke Mori on 2026/12/03.
//

import CryptoKit
import Darwin
import Foundation
import CLibSSH2

// libssh2のセッションとソケットは専用キューで直列に扱う。UIのメインスレッドでは待機しない。
final class SSHConnectionModel: SSHSession, @unchecked Sendable {
    // libssh2の初期化はプロセス内で一度だけ行う。セッションやソケットは接続ごとに作る。
    private static let initialized = libssh2_init(0) == 0
    private let queue = DispatchQueue(label: "Insterm.SSHConnectionModel", qos: .userInitiated)
    // 専用キューがpollで待機中でも、呼び出し元からキャンセルを通知できるようフラグをロックで保護する。
    private let cancellation = NSLock()
    private var cancelled = false
    // ここから下の接続状態は専用キューで操作する。
    private var socketFD: Int32 = -1
    private var session: OpaquePointer?
    private var channel: OpaquePointer?
    private var sftp: OpaquePointer?
    private var readTimer: DispatchSourceTimer?
    private(set) var hostPlatform: HostPlatform?
    private var tmuxSessionID: UUID?
    private var output: AsyncThrowingStream<[UInt8], Error>.Continuation?

    // ホスト鍵はアプリで保存し、この接続試行で照合する指紋を読み取る。
    // 最初は現行方式だけで交渉する。再試行を無効にできるのは、テストで初回の拒否を確認するため。
    @MainActor
    static func connect(_ credentials: SSHSetupModel, allowLegacyFallback: Bool = true) async throws -> SSHConnectionModel {
        guard (1...65535).contains(credentials.port) else { throw SSHSessionError.invalidPort }
        let fingerprint = KnownHostModel.fingerprint(for: credentials)
        let connection = SSHConnectionModel()
        return try await withTaskCancellationHandler {
            try await connection.perform {
                do {
                    connection.tmuxSessionID = credentials.tmuxSessionID
                    do {
                        try connection.authenticate(credentials, fingerprint: fingerprint, allowsLegacyAlgorithms: false)
                    } catch is LegacyNegotiationCandidate {
                        guard allowLegacyFallback else { throw SSHSessionError.handshakeFailed(LIBSSH2_ERROR_KEX_FAILURE) }
                        // 失敗したセッションは再利用できない。接続先と指紋を変えず、新しいソケットで一度だけ試す。
                        connection.close()
                        try connection.checkActive()
                        try connection.authenticate(credentials, fingerprint: fingerprint, allowsLegacyAlgorithms: true)
                    }
                    return connection
                } catch {
                    connection.close()
                    throw error
                }
            }
        } onCancel: {
            connection.disconnect()
        }
    }

    // プレビューとUIテストだけは共通のダミーセッションを返す。
    @MainActor
    static func connectForInterface(_ credentials: SSHSetupModel) async throws -> any SSHSession {
        if credentials.method == .telnet { return try await TelnetConnectionModel.connect(credentials) }
        #if DEBUG
        // キャンバスから接続操作を試す場合は、入力検証を通過しても実ネットワークへ接続しない。
        let process = ProcessInfo.processInfo
        // UIテスト用の分岐はシミュレータ向けビルドだけに含める。
        #if targetEnvironment(simulator)
        if !credentials.opensFiles, credentials.method == .ssh, process.arguments.contains("-use-preview-ssh-for-ui-tests") {
            // 行の接続中表示と取り消しを、実サーバーの待ち時間に依存せず確認する。
            if process.arguments.contains("-delay-preview-ssh-for-ui-tests") {
                try await Task.sleep(for: .seconds(4))
            }
            return TerminalPreviewSession()
        }
        #endif
        if !credentials.opensFiles, credentials.method == .ssh, process.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" { return TerminalPreviewSession() }
        #endif
        let connection = try await SSHConnectionModel.connect(credentials)
        guard credentials.opensFiles else { return connection }
        do {
            // シェルやPTYを作る前にSFTPの受付を確認する。ファイル転送専用アカウントでも接続できる。
            try await connection.prepareFileTransfer()
            return connection
        } catch {
            connection.disconnect()
            throw error
        }
    }

    // 認証済みセッションにチャネルを作り、端末の初期サイズでPTYを確保してからシェルを起動する。
    func openShell(columns: Int, rows: Int) async throws -> AsyncThrowingStream<[UInt8], Error> {
        try await withTaskCancellationHandler {
            try await perform {
                do {
                    guard let session = self.session else { throw SSHSessionError.disconnected }
                    let deadline = DispatchTime.now() + .seconds(15)
                    while self.channel == nil {
                        try self.checkActive()
                        self.channel = libssh2_channel_open_ex(session, "session", 7, 2 * 1024 * 1024, 32_768, nil, 0)
                        if self.channel == nil {
                            guard libssh2_session_last_errno(session) == LIBSSH2_ERROR_EAGAIN else {
                                throw SSHSessionError.shellRejected
                            }
                            try self.waitForSocket(session, until: deadline)
                        }
                    }
                    guard let channel = self.channel else { throw SSHSessionError.disconnected }
                    try self.retry(session, until: deadline, error: { _ in .ptyRejected }) {
                        libssh2_channel_request_pty_ex(channel, "xterm", 5, nil, 0, Int32(columns), Int32(rows), 0, 0)
                    }
                    try self.retry(session, until: deadline, error: { _ in .shellRejected }) {
                        if let id = self.tmuxSessionID {
                            // UUIDは端末内で生成した識別子。任意のホスト名や入力をコマンドへ連結しない。
                            // 同じ名前のtmuxがあれば再接続する。起動できない場合は通常のログインシェルへ進む。
                            let command = #" /bin/sh -c 'if command -v tmux >/dev/null 2>&1; then tmux new-session -A -s insterm-\#(id.uuidString.lowercased()); code=$?; [ "$code" -eq 0 ] && exit 0; fi; printf "%s\n" "Insterm: tmux unavailable, opening a regular shell."; exec "${SHELL:-/bin/sh}" -l' "#
                            return libssh2_channel_process_startup(channel, "exec", 4, command, UInt32(command.utf8.count))
                        }
                        return libssh2_channel_process_startup(channel, "shell", 5, nil, 0)
                    }
                    // シェル起動直後の出力も受け取れるよう、ストリームを保持してから読み取りを開始する。
                    let (stream, output) = AsyncThrowingStream<[UInt8], Error>.makeStream()
                    self.output = output
                    self.startReading()
                    return stream
                } catch {
                    self.close()
                    throw error
                }
            }
        } onCancel: {
            disconnect()
        }
    }

    // 端末から受け取ったUTF-8断片や制御コードをバイト列のままSSHチャネルへ渡す。
    func send(_ bytes: ArraySlice<UInt8>) {
        let data = Data(bytes)
        queue.async {
            guard let session = self.session, let channel = self.channel else { return }
            let deadline = DispatchTime.now() + .seconds(5)
            do {
                try data.withUnsafeBytes { buffer in
                    guard let start = buffer.bindMemory(to: CChar.self).baseAddress else { return }
                    var offset = 0
                    while offset < buffer.count {
                        try self.checkActive()
                        let written = libssh2_channel_write_ex(channel, 0, start + offset, buffer.count - offset)
                        // 部分書き込みを考慮して、まだ送信できていない先頭位置から再開する。
                        if written > 0 {
                            offset += written
                        } else if written == Int(LIBSSH2_ERROR_EAGAIN) {
                            try self.waitForSocket(session, until: deadline)
                        } else {
                            throw SSHSessionError.disconnected
                        }
                    }
                }
            } catch {
                self.close(error)
            }
        }
    }

    // 実際に使っている端末の列数と行数をリモートPTYに伝える。レイアウト途中のゼロサイズは送信対象から外す。
    func resize(columns: Int, rows: Int) {
        guard columns > 0, rows > 0 else { return }
        queue.async {
            guard let session = self.session, let channel = self.channel else { return }
            do {
                try self.retry(session, until: .now() + .seconds(2), error: { _ in .ptyRejected }) {
                    libssh2_channel_request_pty_size_ex(channel, Int32(columns), Int32(rows), 0, 0)
                }
            } catch {
                // PTYサイズ変更を受け付けないサーバーでも、開いている端末は維持する。
            }
        }
    }

    // 先にキャンセルを通知してソケット待ちを抜けさせ、解放はlibssh2を操作する専用キューで行う。
    nonisolated func disconnect() {
        cancellation.withLock { cancelled = true }
        queue.async { self.close() }
    }

    // libssh2のKEX_FAILUREは理由を一意に示さない。サーバーのSSH識別文字列を受信済みで、
    // 鍵交換方式が未合意の段階だけを互換再試行の候補にする。
    private struct LegacyNegotiationCandidate: Error {}

    private func authenticate(_ credentials: SSHSetupModel, fingerprint: String?, allowsLegacyAlgorithms: Bool) throws {
        guard Self.initialized else { throw SSHSessionError.disconnected }
        let deadline = DispatchTime.now() + .seconds(15)
        // 同じタイムアウトでも、TCP接続とSSHの鍵交換では確認する箇所が異なる。
        do {
            try dial(host: credentials.hostname, port: credentials.port, until: deadline)
        } catch SSHSessionError.timedOut {
            throw SSHSessionError.tcpConnectionTimedOut
        }
        guard let session = libssh2_session_init_ex(nil, nil, nil, nil) else { throw SSHSessionError.disconnected }
        self.session = session
        libssh2_session_set_blocking(session, 0)
        try configureAlgorithms(for: session, allowsLegacyAlgorithms: allowsLegacyAlgorithms)
        do {
            // 握手の失敗を切断と区別し、方式の食い違いを調べるためにlibssh2の結果を保持する。
            try retry(session, until: deadline, error: { .handshakeFailed($0) }) {
                libssh2_session_handshake(session, socketFD)
            }
        // タイムアウトや合意後の署名検証失敗は、そのまま呼び出し元へ返す。
        } catch SSHSessionError.timedOut {
            throw SSHSessionError.handshakeTimedOut
        } catch SSHSessionError.handshakeFailed(let code)
            where !allowsLegacyAlgorithms && code == LIBSSH2_ERROR_KEX_FAILURE
                && libssh2_session_banner_get(session) != nil
                && libssh2_session_methods(session, LIBSSH2_METHOD_KEX) == nil {
            throw LegacyNegotiationCandidate()
        }

        // 保存済みのOpenSSH形式の指紋を引き継ぐ。ホスト鍵の確認が終わるまでユーザー認証を始めない。
        var length = 0
        guard let hostKey = libssh2_session_hostkey(session, &length, nil), length > 0 else {
            throw SSHSessionError.disconnected
        }
        let hash = Data(SHA256.hash(data: Data(bytes: hostKey, count: length)))
            .base64EncodedString().replacingOccurrences(of: "=", with: "")
        let actual = "SHA256:\(hash)"
        guard let fingerprint else { throw SSHSessionError.untrustedHost(actual) }
        guard fingerprint == actual else { throw SSHSessionError.hostKeyChanged }
        let authenticationDeadline = DispatchTime.now() + .seconds(15)
        // 画面で選んだ認証方式だけを使用する。秘密鍵はローカルで署名に使い、接続先へは送らない。
        switch credentials.authentication {
        case .password(let password):
            try retry(session, until: authenticationDeadline, error: { _ in .authorizationFailed }) {
                libssh2_userauth_password_ex(session, credentials.username, UInt32(credentials.username.utf8.count),
                                             password, UInt32(password.utf8.count), nil)
            }
        case .fileKey(let key, let passphrase):
            let unlocked: (data: Data, passphrase: String)
            do {
                unlocked = try GeneratedSSHKeyProtection.open(key, passphrase: passphrase)
            } catch {
                throw SSHSessionError.fileKeyAuthenticationFailed
            }
            try unlocked.data.withUnsafeBytes { bytes in
                try retry(session, until: authenticationDeadline, error: { _ in .fileKeyAuthenticationFailed }) {
                    libssh2_userauth_publickey_frommemory(session, credentials.username, credentials.username.utf8.count,
                        nil, 0, bytes.bindMemory(to: CChar.self).baseAddress, bytes.count, unlocked.passphrase)
                }
            }
        }
        try checkActive()
        // ホスト鍵を照合し認証に成功した識別情報から、判別できる場合だけOSを記録する。
        hostPlatform = libssh2_session_banner_get(session)
            .flatMap { HostPlatform(sshBanner: String(cString: $0)) }
    }

    // 既定ではSHA-1やCBCを候補に含めない。明示的な互換設定では必要な2方式だけを末尾に追加する。
    // ユーザーのRSA鍵署名はlibssh2の優先リストでSHA-2を選ぶ。これはlibssh2の互換経路を禁止する設定ではない。
    // 暗号とMACはクライアント→サーバー、サーバー→クライアントの両方向に同じ制限をかける。
    private func configureAlgorithms(for session: OpaquePointer, allowsLegacyAlgorithms: Bool) throws {
        var hostKeys = "ssh-ed25519,ecdsa-sha2-nistp384,ecdsa-sha2-nistp256,ecdsa-sha2-nistp521,rsa-sha2-512,rsa-sha2-256"
        let signatures = "rsa-sha2-512,rsa-sha2-256,ssh-ed25519,ecdsa-sha2-nistp256,ecdsa-sha2-nistp384,ecdsa-sha2-nistp521"
        var keyExchange = "curve25519-sha256,curve25519-sha256@libssh.org,ecdh-sha2-nistp256,ecdh-sha2-nistp384,ecdh-sha2-nistp521,diffie-hellman-group14-sha256"
        // 末尾に追加して同じサーバーが現行方式も提示する場合の優先順位を維持する。暗号とMACの候補は共通。
        if allowsLegacyAlgorithms {
            hostKeys += ",ssh-rsa"
            keyExchange += ",diffie-hellman-group14-sha1"
        }
        let ciphers = "aes256-gcm@openssh.com,aes128-gcm@openssh.com,aes256-ctr,aes192-ctr,aes128-ctr"
        let messageAuthentication = "hmac-sha2-512-etm@openssh.com,hmac-sha2-256-etm@openssh.com,hmac-sha2-512,hmac-sha2-256"
        let methods: [(Int32, String)] = [
            (LIBSSH2_METHOD_HOSTKEY, hostKeys), (LIBSSH2_METHOD_SIGN_ALGO, signatures),
            (LIBSSH2_METHOD_KEX, keyExchange),
            (LIBSSH2_METHOD_CRYPT_CS, ciphers), (LIBSSH2_METHOD_CRYPT_SC, ciphers),
            (LIBSSH2_METHOD_MAC_CS, messageAuthentication), (LIBSSH2_METHOD_MAC_SC, messageAuthentication)
        ]
        for (method, algorithms) in methods {
            guard libssh2_session_method_pref(session, method, algorithms) == 0 else {
                throw SSHSessionError.disconnected
            }
        }
    }

    // 名前解決が返したIPv4・IPv6の候補に順番に接続し、失敗した候補のソケットは閉じる。
    private func dial(host: String, port: Int, until deadline: DispatchTime) throws {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &result) == 0, let first = result else {
            throw SSHSessionError.disconnected
        }
        defer { freeaddrinfo(first) }
        var next: UnsafeMutablePointer<addrinfo>? = first
        while let entry = next {
            try checkActive()
            let address = entry.pointee
            next = address.ai_next
            socketFD = socket(address.ai_family, address.ai_socktype, address.ai_protocol)
            guard socketFD >= 0 else { continue }
            // 非ブロッキングに設定し、切断済みソケットへの書き込みはSIGPIPEによるアプリ終了を避ける。
            var noSignal: Int32 = 1
            let flags = fcntl(socketFD, F_GETFL)
            guard flags >= 0, fcntl(socketFD, F_SETFL, flags | O_NONBLOCK) == 0,
                  setsockopt(socketFD, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
                closeSocket()
                continue
            }
            if Darwin.connect(socketFD, address.ai_addr, address.ai_addrlen) == 0 { return }
            if errno == EINPROGRESS {
                try pollSocket(events: Int16(POLLOUT), until: deadline)
                // ソケットが書き込み可能になっても接続失敗の場合があるので、SO_ERRORで結果を確認する。
                var code: Int32 = 0
                var length = socklen_t(MemoryLayout<Int32>.size)
                if getsockopt(socketFD, SOL_SOCKET, SO_ERROR, &code, &length) == 0, code == 0 { return }
            }
            closeSocket()
        }
        throw SSHSessionError.disconnected
    }

    // EAGAINは処理の継続にネットワーク待ちが必要という意味。成功か失敗が確定するまで同じ操作を再開する。
    private func retry(_ session: OpaquePointer, until deadline: DispatchTime, error: (Int32) -> SSHSessionError, _ operation: () -> Int32) throws {
        while true {
            try checkActive()
            let result = operation()
            if result == 0 { return }
            guard result == LIBSSH2_ERROR_EAGAIN else { throw error(result) }
            try waitForSocket(session, until: deadline)
        }
    }

    // 非ブロッキングのlibssh2が必要としている方向に従い、ソケットの読み取り・書き込み可能状態を待つ。
    private func waitForSocket(_ session: OpaquePointer, until deadline: DispatchTime) throws {
        let directions = libssh2_session_block_directions(session)
        var events: Int16 = 0
        if directions & LIBSSH2_SESSION_BLOCK_INBOUND != 0 { events |= Int16(POLLIN) }
        if directions & LIBSSH2_SESSION_BLOCK_OUTBOUND != 0 { events |= Int16(POLLOUT) }
        try pollSocket(events: events == 0 ? Int16(POLLIN | POLLOUT) : events, until: deadline)
    }

    // 短い間隔でpollから復帰し、ソケットに変化がなくてもキャンセルと期限を確認する。
    private func pollSocket(events: Int16, until deadline: DispatchTime) throws {
        while DispatchTime.now() < deadline {
            try checkActive()
            var descriptor = pollfd(fd: socketFD, events: events, revents: 0)
            let result = poll(&descriptor, 1, 50)
            if result > 0 { return }
            if result < 0, errno != EINTR { throw SSHSessionError.disconnected }
        }
        throw SSHSessionError.timedOut
    }

    private func checkActive() throws {
        if cancellation.withLock({ cancelled }) { throw CancellationError() }
    }

    // キュー上の同期処理が返した値やエラーを、呼び出し元がawaitできる形で受け渡す。
    private func perform<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: operation)) }
        }
    }

    // 待機する読み取りループでキューを占有せず、短い周期で受信を確認して送信やサイズ変更と交互に処理する。
    private func startReading() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(20))
        timer.setEventHandler { [weak self] in self?.readOutput() }
        readTimer = timer
        timer.resume()
    }

    private func readOutput() {
        guard let channel else { return }
        var buffer = [CChar](repeating: 0, count: 16_384)
        // 受信が続いていても、同じキューの入力や切断を処理できるよう1回の読み込みに上限を設ける。
        var reachedReadLimit = false
        // SSHの通常データと拡張データ（標準エラー）を、同じ端末表示用ストリームに流す。
        for stream: Int32 in [0, 1] {
            for index in 0..<8 {
                let count = libssh2_channel_read_ex(channel, stream, &buffer, buffer.count)
                if count > 0 {
                    output?.yield(buffer.prefix(count).map { UInt8(bitPattern: $0) })
                    reachedReadLimit = reachedReadLimit || index == 7
                } else if count == 0 || count == Int(LIBSSH2_ERROR_EAGAIN) {
                    break
                } else {
                    // 認証前の握手エラーと切り分けられるよう、受信失敗ではlibssh2のコードを表示用に渡す。
                    close(SSHSessionError.channelReadFailed(Int32(count)))
                    return
                }
            }
        }
        // 読み込み上限に達したときは未処理の出力があり得るため、EOFの判定を次の周期に回す。
        if !reachedReadLimit, libssh2_channel_eof(channel) == 1 { close() }
    }

    private func closeSocket() {
        if socketFD >= 0 {
            Darwin.close(socketFD)
            socketFD = -1
        }
    }

    // 通常終了と通信エラーをストリームで区別し、タイマー・チャネル・セッション・ソケットを順に片付ける。
    private func close(_ error: Error? = nil) {
        readTimer?.cancel()
        readTimer = nil
        output?.finish(throwing: error)
        output = nil
        // 先にソケットを停止してからライブラリのリソースを解放し、切断をネットワーク待ちにしない。
        if socketFD >= 0 { shutdown(socketFD, SHUT_RDWR) }
        if let session { libssh2_session_set_blocking(session, 1) }
        if let sftp { libssh2_sftp_shutdown(sftp) }
        sftp = nil
        if let channel { libssh2_channel_free(channel) }
        channel = nil
        if let session { libssh2_session_free(session) }
        session = nil
        closeSocket()
    }
}

// SFTPはSSHの認証済みセッションに専用チャネルを開く。ファイル操作も同じキューで直列に実行する。
extension SSHConnectionModel {
    struct RemoteFile: Identifiable, Sendable {
        let name: String
        let isDirectory: Bool
        let isRegularFile: Bool
        var id: String { name }
    }

    enum FileTransferError: LocalizedError {
        case subsystemUnavailable, refused, invalidName

        var errorDescription: String? {
            switch self {
            case .subsystemUnavailable: return String(localized: "Could not start SFTP. Check whether the server allows file transfer for this account.")
            case .refused: return String(localized: "The server could not complete the SFTP operation.")
            case .invalidName: return String(localized: "The file name cannot be used for this transfer.")
            }
        }
    }

    private func prepareFileTransfer() async throws {
        try await withTaskCancellationHandler {
            try await perform {
                guard let session = self.session else { throw SSHSessionError.disconnected }
                _ = try self.openSFTP(session)
            }
        } onCancel: {
            self.disconnect()
        }
    }

    func listFiles(at path: String) async throws -> [RemoteFile] {
        try await perform {
            try self.withRemoteFile(path, flags: 0, kind: LIBSSH2_SFTP_OPENDIR) { handle, session in
                var files: [RemoteFile] = []
                var buffer = [CChar](repeating: 0, count: 4096)
                while true {
                    var attributes = LIBSSH2_SFTP_ATTRIBUTES()
                    let count = try self.fileOperation(session) {
                        buffer.withUnsafeMutableBufferPointer { storage in
                            Int(libssh2_sftp_readdir_ex(handle, storage.baseAddress, storage.count, nil, 0, &attributes))
                        }
                    }
                    guard count != 0 else { return files }
                    // 親フォルダへの移動は画面で扱う。サーバーから届いた名前を無条件にパスへ連結しない。
                    guard let name = String(bytes: buffer.prefix(count).map({ UInt8(bitPattern: $0) }), encoding: .utf8),
                          Self.isSafeFileName(name) else { continue }
                    let kind = attributes.permissions & UInt(LIBSSH2_SFTP_S_IFMT)
                    files.append(RemoteFile(name: name, isDirectory: kind == UInt(LIBSSH2_SFTP_S_IFDIR),
                                            isRegularFile: kind == UInt(LIBSSH2_SFTP_S_IFREG) || kind == 0))
                }
            }
        }
    }

    func downloadFile(at path: String, to local: URL) async throws {
        try await perform {
            guard FileManager.default.createFile(atPath: local.path, contents: nil) else { throw FileTransferError.refused }
            do {
                let file = try FileHandle(forWritingTo: local)
                defer { try? file.close() }
                try self.withRemoteFile(path, flags: UInt(LIBSSH2_FXF_READ), kind: LIBSSH2_SFTP_OPENFILE) { handle, session in
                    var bytes = [CChar](repeating: 0, count: 64 * 1024)
                    while true {
                        let count = try bytes.withUnsafeMutableBufferPointer { buffer in
                            try self.fileOperation(session) { libssh2_sftp_read(handle, buffer.baseAddress, buffer.count) }
                        }
                        if count == 0 { break }
                        try file.write(contentsOf: Data(bytes.prefix(count).map { UInt8(bitPattern: $0) }))
                    }
                }
            } catch {
                try? FileManager.default.removeItem(at: local)
                throw error
            }
        }
    }

    func uploadFile(from local: URL, to path: String) async throws {
        try await perform {
            let accessed = local.startAccessingSecurityScopedResource()
            defer { if accessed { local.stopAccessingSecurityScopedResource() } }
            let file = try FileHandle(forReadingFrom: local)
            defer { try? file.close() }
            // 既存ファイルは上書きしない。転送は固定サイズのバッファで行う。
            let flags = UInt(LIBSSH2_FXF_WRITE | LIBSSH2_FXF_CREAT | LIBSSH2_FXF_EXCL)
            var created = false
            do {
                try self.withRemoteFile(path, flags: flags, kind: LIBSSH2_SFTP_OPENFILE) { handle, session in
                    created = true
                    while let data = try file.read(upToCount: 64 * 1024), !data.isEmpty {
                        try data.withUnsafeBytes { buffer in
                            guard let start = buffer.bindMemory(to: CChar.self).baseAddress else { return }
                            var offset = 0
                            while offset < buffer.count {
                                let count = try self.fileOperation(session) {
                                    libssh2_sftp_write(handle, start + offset, buffer.count - offset)
                                }
                                guard count > 0 else { throw FileTransferError.refused }
                                offset += count
                            }
                        }
                    }
                }
            } catch {
                // サーバーに書き始めた場合だけ、不完全なファイルを可能な範囲で片付ける。
                if created, let session = self.session, let sftp = self.sftp {
                    _ = try? self.fileOperation(session) {
                        Int(libssh2_sftp_unlink_ex(sftp, path, UInt32(path.utf8.count)))
                    }
                }
                throw error
            }
        }
    }

    static func isSafeFileName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." &&
            !name.contains("/") && !name.utf8.contains(0)
    }

    private func withRemoteFile<T>(_ path: String, flags: UInt, kind: Int32,
                                   _ operation: (OpaquePointer, OpaquePointer) throws -> T) throws -> T {
        guard let session else { throw SSHSessionError.disconnected }
        let subsystem = try openSFTP(session)
        let deadline = DispatchTime.now() + .seconds(15)
        var handle: OpaquePointer?
        while handle == nil {
            try checkActive()
            handle = libssh2_sftp_open_ex(subsystem, path, UInt32(path.utf8.count), flags, 0o600, kind)
            if handle == nil {
                guard libssh2_session_last_errno(session) == LIBSSH2_ERROR_EAGAIN else { throw FileTransferError.refused }
                try waitForSocket(session, until: deadline)
            }
        }
        guard let handle else { throw FileTransferError.refused }
        let result = Result { try operation(handle, session) }
        do {
            _ = try fileOperation(session) { Int(libssh2_sftp_close_handle(handle)) }
        } catch {
            // ハンドルを閉じられない接続は破棄し、再利用時に途中の要求が残らないようにする。
            close()
            throw error
        }
        return try result.get()
    }

    private func openSFTP(_ session: OpaquePointer) throws -> OpaquePointer {
        if let sftp { return sftp }
        let deadline = DispatchTime.now() + .seconds(15)
        while true {
            try checkActive()
            if let subsystem = libssh2_sftp_init(session) {
                sftp = subsystem
                return subsystem
            }
            guard libssh2_session_last_errno(session) == LIBSSH2_ERROR_EAGAIN else { throw FileTransferError.subsystemUnavailable }
            try waitForSocket(session, until: deadline)
        }
    }

    private func fileOperation(_ session: OpaquePointer, _ operation: () -> Int) throws -> Int {
        let deadline = DispatchTime.now() + .seconds(15)
        while true {
            try checkActive()
            let result = operation()
            if result >= 0 { return result }
            guard result == Int(LIBSSH2_ERROR_EAGAIN) else { throw FileTransferError.refused }
            try waitForSocket(session, until: deadline)
        }
    }
}
