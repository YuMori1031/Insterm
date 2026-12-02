import CryptoKit
import Foundation
import NIOCore
import NIOSSH
import NIOTransportServices

// 設定画面の入力を接続ボタンを押した時点でまとめた値。
// 初回のホスト鍵確認後も、画面の入力欄を読み直さず、この値で同じ接続先と認証情報を使う。
struct SSHSetupModel: Sendable {
    let hostname: String
    let port: Int
    let username: String
    let password: String

    // 接続先をホスト名とポートの組で識別し、確認済みのホスト鍵を保存する。
    var hostKeyID: String { "ssh.hostKey.\(port).\(hostname.lowercased())" }
}

// 接続の段階に応じて画面に伝えるエラー。
// 未確認のホスト鍵だけは確認ダイアログを出すため、表示する指紋も持たせる。
enum SSHSessionError: LocalizedError {
    case invalidPort, authorizationFailed, hostKeyChanged, disconnected, timedOut
    case untrustedHost(String), ptyRejected, shellRejected

    var errorDescription: String? {
        switch self {
        case .invalidPort: return String(localized: "Enter a port between 1 and 65535.")
        case .authorizationFailed: return String(localized: "Authentication with host failed.")
        case .hostKeyChanged: return String(localized: "The server host key has changed.")
        case .disconnected: return String(localized: "The SSH connection closed.")
        case .timedOut: return String(localized: "The SSH request timed out.")
        case .untrustedHost: return String(localized: "Verify the server host key before connecting.")
        case .ptyRejected: return String(localized: "The server rejected the PTY request.")
        case .shellRejected: return String(localized: "The server rejected the shell request.")
        }
    }
}

// 画面から使うSSH接続の窓口。TCP接続と、対話シェルを載せるSSH子チャネルを保持する。
// 接続の参照と切断済みフラグはメインアクターで管理し、NIOSSHのハンドラーはNIOのイベントループで動かす。
@MainActor
final class SSHConnection {
    // 接続ごとにイベントループを作らず、アプリ内で共有する。
    // このグループは1ループなので、接続前に作る認証のPromiseと接続先チャネルが同じループを使う。
    private static let group = NIOTSEventLoopGroup(loopCount: 1)
    private let transport: Channel
    private var shell: Channel?
    private var closed = false

    private init(transport: Channel) {
        self.transport = transport
    }

    // TCP接続、ホスト鍵の照合、ユーザー認証を順に進める。
    // 認証成功を受け取ってから接続を画面へ返す。PTYとシェルは、端末画面が初期サイズを用意してから開く。
    static func connect(_ credentials: SSHSetupModel) async throws -> SSHConnection {
        let hostKey = UserDefaults.standard.string(forKey: credentials.hostKeyID)
        // TCP接続の完了とは別に、SSHのユーザー認証が完了するまで待つ。
        let authentication = group.next().makePromise(of: Void.self)
        let client = SSHAuthentication(credentials: credentials, trustedFingerprint: hostKey, result: authentication)
        // TCP接続が成立するまでは、画面を取り消してもこの待機が接続タイムアウトまで続く場合がある。
        let channel = try await NIOTSConnectionBootstrap(group: group)
            .connectTimeout(.seconds(15))
            // 通信を開始する前に、SSHプロトコル処理と、認証結果を待機側に伝えるハンドラーをこの順で登録する。
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let pipeline = channel.pipeline.syncOperations
                    try pipeline.addHandler(NIOSSHHandler(
                        role: .client(.init(userAuthDelegate: client, serverAuthDelegate: client)),
                        allocator: channel.allocator,
                        inboundChildChannelInitializer: nil
                    ))
                    try pipeline.addHandler(client)
                }
            }
            .connect(host: credentials.hostname, port: credentials.port)
            .flatMapErrorThrowing { error in
                // TCP接続に失敗して認証ハンドラーが呼ばれない場合も、待機中の処理を完了させる。
                authentication.fail(error)
                throw error
            }
            .get()
        do {
            // 認証待ちの間に画面側のタスクが取り消されたら、TCPチャネルを閉じる。
            // タスクのキャンセルだけではNIOのFutureの完了を待つ処理が自動で解除されないため。
            try await withTaskCancellationHandler {
                try await authentication.futureResult.get()
            } onCancel: {
                channel.close(promise: nil)
            }
            try Task.checkCancellation()
            return SSHConnection(transport: channel)
        } catch {
            channel.close(promise: nil)
            throw error
        }
    }

    // 認証済みの親接続に子チャネルを開き、初期の列数・行数でPTYと対話シェルを要求する。
    // 子チャネル作成とシェル開始の応答は別で待つ。受信ストリームは先に用意するので、開始直後の出力も受け取れる。
    func openShell(columns: Int, rows: Int) async throws -> AsyncThrowingStream<[UInt8], Error> {
        guard !closed else { throw SSHSessionError.disconnected }
        let (stream, output) = AsyncThrowingStream<[UInt8], Error>.makeStream()
        let ready = transport.eventLoop.makePromise(of: Void.self)
        // NIOSSHのチャネル生成は、親チャネルを所有するイベントループ上で行う。
        let channel = transport.eventLoop.flatSubmit { [transport] in
            do {
                let ssh = try transport.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
                let opened = transport.eventLoop.makePromise(of: Channel.self)
                ssh.createChannel(opened, channelType: .session) { channel, _ in
                    // サーバーからのEOFを受け取り、残りの端末出力を処理できるようにする。
                    channel.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).flatMap {
                        channel.pipeline.addHandler(SSHShellHandler(columns: columns, rows: rows, ready: ready, output: output))
                    }
                }
                return opened.futureResult
            } catch {
                return transport.eventLoop.makeFailedFuture(error)
            }
        }
        do {
            let openedChannel = try await channel.flatMapErrorThrowing { error in
                // 子チャネルを作れない場合も、シェル起動の待機をエラーで完了させる。
                ready.fail(error)
                throw error
            }.get()
            // チャネルが開いただけでは入力できないため、シェル開始の成功応答まで待ってから送信先を公開する。
            try await ready.futureResult.get()
            try Task.checkCancellation()
            guard !closed else { throw SSHSessionError.disconnected }
            shell = openedChannel
            return stream
        } catch {
            disconnect()
            throw error
        }
    }

    func send(_ bytes: ArraySlice<UInt8>) {
        guard let shell else { return }
        // 端末の制御コードやUTF-8の断片を保持するため、文字列に変換せず送る。
        let data = SSHChannelData(type: .channel, data: .byteBuffer(ByteBuffer(bytes: bytes)))
        shell.writeAndFlush(data, promise: nil)
    }

    // SwiftTermで計算した列数と行数を、開いているリモートPTYに通知する。
    // レイアウト途中の0サイズは送らない。シェルが準備中の場合は、端末ビューが最新サイズを開始直後に送り直す。
    func resize(columns: Int, rows: Int) {
        guard columns > 0, rows > 0 else { return }
        shell?.triggerUserOutboundEvent(SSHChannelRequestEvent.WindowChangeRequest(
            terminalCharacterWidth: columns, terminalRowHeight: rows,
            terminalPixelWidth: 0, terminalPixelHeight: 0
        ), promise: nil)
    }

    // 画面を閉じる処理と受信終了の処理が両方ここを呼ぶ。
    // 二重に閉じないようフラグを先に立て、シェル用の子チャネルとTCPの親チャネルを閉じる。
    func disconnect() {
        guard !closed else { return }
        closed = true
        shell?.close(promise: nil)
        shell = nil
        transport.close(promise: nil)
    }
}

// SSHのホスト鍵照合とパスワード認証を担当し、最終結果を connect() に返す。
// 認証情報、タイマー、Promiseはすべて接続先のイベントループ上で更新する。
private final class SSHAuthentication: ChannelInboundHandler, NIOSSHClientUserAuthenticationDelegate,
    NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    typealias InboundIn = ByteBuffer

    private var credentials: SSHSetupModel?
    private let trustedFingerprint: String?
    private var result: EventLoopPromise<Void>?
    private var timeout: Scheduled<Void>?

    init(credentials: SSHSetupModel, trustedFingerprint: String?, result: EventLoopPromise<Void>) {
        self.credentials = credentials
        self.trustedFingerprint = trustedFingerprint
        self.result = result
    }

    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                                nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        // サーバーがパスワード認証を提示したときだけ認証情報を送る。
        // 一度使用したあと、拒否されたあと、または方式が利用できないときは、追加の認証候補を返さない。
        guard let credentials, availableMethods.contains(.password) else {
            finish(.failure(SSHSessionError.authorizationFailed))
            nextChallengePromise.succeed(nil)
            return
        }
        // パスワードの提示は一度に限定し、認証失敗時に同じ値を再送しない。
        self.credentials = nil
        nextChallengePromise.succeed(.init(
            username: credentials.username, serviceName: "ssh-connection",
            offer: .password(.init(password: credentials.password))
        ))
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        // OpenSSHと同じ形式で、ホスト公開鍵のSHA-256フィンガープリントを求める。
        let encodedKey = String(openSSHPublicKey: hostKey).split(separator: " ", maxSplits: 1)
        guard encodedKey.count == 2, let key = Data(base64Encoded: String(encodedKey[1])) else {
            finish(.failure(SSHSessionError.hostKeyChanged))
            validationCompletePromise.fail(SSHSessionError.hostKeyChanged)
            return
        }
        let hash = Data(SHA256.hash(data: key)).base64EncodedString().replacingOccurrences(of: "=", with: "")
        let fingerprint = "SHA256:\(hash)"
        // 未確認の鍵は画面での確認を求め、保存済みの鍵と異なる場合は接続を拒否する。
        guard trustedFingerprint == fingerprint else {
            let error: SSHSessionError = trustedFingerprint == nil ? .untrustedHost(fingerprint) : .hostKeyChanged
            finish(.failure(error))
            validationCompletePromise.fail(error)
            return
        }
        validationCompletePromise.succeed(())
    }

    func channelActive(context: ChannelHandlerContext) {
        let channel = context.channel
        // TCP接続後、鍵交換や認証の応答が途絶えた場合は接続を閉じる。
        timeout = context.eventLoop.scheduleTask(in: .seconds(30)) { [self] in
            finish(.failure(SSHSessionError.timedOut))
            channel.close(promise: nil)
        }
        context.fireChannelActive()
    }

    // SSHサーバーがユーザー認証を受理したイベントで、画面側の接続待ちを解く。
    // ほかのハンドラーもイベントを扱えるよう、認証成功を含めて後段へ流す。
    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is UserAuthSuccessEvent { finish(.success(())) }
        context.fireUserInboundEventTriggered(event)
    }

    func channelInactive(context: ChannelHandlerContext) {
        finish(.failure(SSHSessionError.disconnected))
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        finish(.failure(error))
        context.close(promise: nil)
    }

    // 認証成功・切断・タイムアウトのどれが先に届いても、待機中のPromiseを一度だけ完了させる。
    // 完了時は、再送に使える認証情報と認証用タイマーも破棄する。
    private func finish(_ outcome: Result<Void, Error>) {
        credentials = nil
        timeout?.cancel()
        timeout = nil
        let promise = result
        result = nil
        promise?.completeWith(outcome)
    }
}

// 対話シェルの子チャネルでPTY要求から受信終了までを扱う。
// NIOのイベントループで受信したバイトをストリームへ流し、端末ビューがメインアクターで順に描画する。
private final class SSHShellHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData

    // SSHの成功応答にはどの要求に対するものかを示す情報がないため、
    // PTYとシェルの要求を一つずつ送り、この状態で次の応答の意味を判断する。
    private enum Phase { case pty, shell, running }
    private var phase = Phase.pty
    private let columns: Int
    private let rows: Int
    private var ready: EventLoopPromise<Void>?
    private let output: AsyncThrowingStream<[UInt8], Error>.Continuation
    private var timeout: Scheduled<Void>?

    init(columns: Int, rows: Int, ready: EventLoopPromise<Void>,
         output: AsyncThrowingStream<[UInt8], Error>.Continuation) {
        self.columns = columns
        self.rows = rows
        self.ready = ready
        self.output = output
    }

    func channelActive(context: ChannelHandlerContext) {
        let channel = context.channel
        timeout = context.eventLoop.scheduleTask(in: .seconds(15)) { [self] in
            finish(SSHSessionError.timedOut)
            channel.close(promise: nil)
        }
        // 初期サイズを指定して xterm の疑似端末を要求する。応答が来なければ起動用タイマーで子チャネルを閉じる。
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.PseudoTerminalRequest(
            wantReply: true, term: "xterm", terminalCharacterWidth: columns, terminalRowHeight: rows,
            terminalPixelWidth: 0, terminalPixelHeight: 0, terminalModes: .init([:])
        ), promise: nil)
        context.fireChannelActive()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case is ChannelSuccessEvent:
            switch phase {
            // PTYの確保が成功してから、対話シェルを要求する。
            case .pty:
                phase = .shell
                context.triggerUserOutboundEvent(SSHChannelRequestEvent.ShellRequest(wantReply: true), promise: nil)
            // シェル要求の受理を確認したら起動用タイマーを止め、openShell() がストリームを返せる状態にする。
            case .shell:
                phase = .running
                timeout?.cancel()
                timeout = nil
                ready?.succeed(())
                ready = nil
            case .running: break
            }
        case is ChannelFailureEvent:
            finish(phase == .pty ? SSHSessionError.ptyRejected : SSHSessionError.shellRejected)
            context.close(promise: nil)
        // リモートからEOFが届いたら受信ストリームを終え、子チャネルを閉じる。
        // ビュー側は受信ループを抜けたときに親接続も閉じる。
        case ChannelEvent.inputClosed:
            finish()
            context.close(promise: nil)
        default:
            context.fireUserInboundEventTriggered(event)
        }
    }

    // 標準出力と標準エラーは対話端末に届いた順に流す。
    // チャネルのバイトバッファから読み取り可能な範囲だけを取り出す。
    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        if case .byteBuffer(let buffer) = unwrapInboundIn(data).data {
            output.yield(Array(buffer.readableBytesView))
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        finish()
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        finish(error)
        context.close(promise: nil)
    }

    // 準備中なら起動の待機を失敗で解除し、すでに起動済みなら出力ストリームを終了させる。
    // 受信側には通常の終了と通信エラーを区別して伝える。
    private func finish(_ error: Error? = nil) {
        timeout?.cancel()
        timeout = nil
        ready?.fail(error ?? SSHSessionError.disconnected)
        ready = nil
        output.finish(throwing: error)
    }
}
