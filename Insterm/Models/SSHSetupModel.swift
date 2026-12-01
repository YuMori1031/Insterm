import CryptoKit
import Foundation
import NIOCore
import NIOSSH
import NIOTransportServices

struct SSHSetupModel: Sendable {
    let hostname: String
    let port: Int
    let username: String
    let password: String

    var hostKeyID: String { "ssh.hostKey.\(port).\(hostname.lowercased())" }
}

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

@MainActor
final class SSHConnection {
    private static let group = NIOTSEventLoopGroup(loopCount: 1)
    private let transport: Channel
    private var shell: Channel?
    private var closed = false

    private init(transport: Channel) {
        self.transport = transport
    }

    static func connect(_ credentials: SSHSetupModel) async throws -> SSHConnection {
        let hostKey = UserDefaults.standard.string(forKey: credentials.hostKeyID)
        let authentication = group.next().makePromise(of: Void.self)
        let client = SSHAuthentication(credentials: credentials, trustedFingerprint: hostKey, result: authentication)
        let channel = try await NIOTSConnectionBootstrap(group: group)
            .connectTimeout(.seconds(15))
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
                authentication.fail(error)
                throw error
            }
            .get()
        do {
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

    func openShell(columns: Int, rows: Int) async throws -> AsyncThrowingStream<[UInt8], Error> {
        guard !closed else { throw SSHSessionError.disconnected }
        let (stream, output) = AsyncThrowingStream<[UInt8], Error>.makeStream()
        let ready = transport.eventLoop.makePromise(of: Void.self)
        let channel = try await transport.eventLoop.flatSubmit { [transport] in
            do {
                let ssh = try transport.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
                let opened = transport.eventLoop.makePromise(of: Channel.self)
                ssh.createChannel(opened, channelType: .session) { channel, _ in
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
                ready.fail(error)
                throw error
            }.get()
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
        let data = SSHChannelData(type: .channel, data: .byteBuffer(ByteBuffer(bytes: bytes)))
        shell.writeAndFlush(data, promise: nil)
    }

    func resize(columns: Int, rows: Int) {
        guard columns > 0, rows > 0 else { return }
        shell?.triggerUserOutboundEvent(SSHChannelRequestEvent.WindowChangeRequest(
            terminalCharacterWidth: columns, terminalRowHeight: rows,
            terminalPixelWidth: 0, terminalPixelHeight: 0
        ), promise: nil)
    }

    func disconnect() {
        guard !closed else { return }
        closed = true
        shell?.close(promise: nil)
        shell = nil
        transport.close(promise: nil)
    }
}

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
        guard let credentials, availableMethods.contains(.password) else {
            finish(.failure(SSHSessionError.authorizationFailed))
            nextChallengePromise.succeed(nil)
            return
        }
        self.credentials = nil
        nextChallengePromise.succeed(.init(
            username: credentials.username, serviceName: "ssh-connection",
            offer: .password(.init(password: credentials.password))
        ))
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let encodedKey = String(openSSHPublicKey: hostKey).split(separator: " ", maxSplits: 1)
        guard encodedKey.count == 2, let key = Data(base64Encoded: String(encodedKey[1])) else {
            finish(.failure(SSHSessionError.hostKeyChanged))
            validationCompletePromise.fail(SSHSessionError.hostKeyChanged)
            return
        }
        let hash = Data(SHA256.hash(data: key)).base64EncodedString().replacingOccurrences(of: "=", with: "")
        let fingerprint = "SHA256:\(hash)"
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
        timeout = context.eventLoop.scheduleTask(in: .seconds(30)) { [self] in
            finish(.failure(SSHSessionError.timedOut))
            channel.close(promise: nil)
        }
        context.fireChannelActive()
    }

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

    private func finish(_ outcome: Result<Void, Error>) {
        credentials = nil
        timeout?.cancel()
        timeout = nil
        let promise = result
        result = nil
        promise?.completeWith(outcome)
    }
}

private final class SSHShellHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData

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
            case .pty:
                phase = .shell
                context.triggerUserOutboundEvent(SSHChannelRequestEvent.ShellRequest(wantReply: true), promise: nil)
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
        case ChannelEvent.inputClosed:
            finish()
            context.close(promise: nil)
        default:
            context.fireUserInboundEventTriggered(event)
        }
    }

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

    private func finish(_ error: Error? = nil) {
        timeout?.cancel()
        timeout = nil
        ready?.fail(error ?? SSHSessionError.disconnected)
        ready = nil
        output.finish(throwing: error)
    }
}
