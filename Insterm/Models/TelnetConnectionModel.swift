//
//  TelnetConnectionModel.swift
//  Insterm
//
//  Created by Yusuke Mori on 2026/12/13.
//

import Foundation
import Network

// TCPの受信境界をまたぐIAC命令を保持し、端末に渡す文字とサーバーへの応答を分ける。
struct TelnetNegotiationModel {
    private enum State { case text, command, option(UInt8), suboption, escaped }
    private var state = State.text
    private var suboption: [UInt8] = []
    private var localOptions: Set<UInt8> = []
    private var remoteOptions: Set<UInt8> = []
    private var columns = 80
    private var rows = 24

    mutating func receive(_ bytes: Data) -> (text: [UInt8], reply: [UInt8]) {
        var text: [UInt8] = [], reply: [UInt8] = []
        for byte in bytes {
            switch state {
            case .text:
                if byte == 255 { state = .command } else { text.append(byte) }
            case .command:
                switch byte {
                case 255: text.append(byte); state = .text
                case 251...254: state = .option(byte)
                case 250: suboption.removeAll(keepingCapacity: true); state = .suboption
                default: state = .text
                }
            case .option(let command):
                reply += negotiate(command, byte)
                state = .text
            case .suboption:
                if byte == 255 { state = .escaped }
                else if suboption.count < 64 { suboption.append(byte) }
            case .escaped:
                if byte == 240 {
                    // TERMINAL-TYPE SENDを受けたときだけ、VT互換の端末タイプを返す。
                    if localOptions.contains(24), suboption == [24, 1] {
                        reply += subnegotiation(24, [0] + Array("XTERM".utf8))
                    }
                    state = .text
                } else {
                    if byte == 255, suboption.count < 64 { suboption.append(byte) }
                    state = .suboption
                }
            }
        }
        return (text, reply)
    }

    private mutating func negotiate(_ command: UInt8, _ option: UInt8) -> [UInt8] {
        switch command {
        case 253: // DO: クライアント側が実装するオプションにだけ応じる。
            guard [0, 3, 24, 31].contains(option) else { return [255, 252, option] }
            guard localOptions.insert(option).inserted else { return [] }
            return [255, 251, option] + (option == 31 ? windowSize() : [])
        case 254: // DONT
            return localOptions.remove(option) == nil ? [] : [255, 252, option]
        case 251: // WILL: サーバー側のエコーとバイナリ転送を受け入れる。
            guard [0, 1, 3].contains(option) else { return [255, 254, option] }
            return remoteOptions.insert(option).inserted ? [255, 253, option] : []
        default: // WONT
            return remoteOptions.remove(option) == nil ? [] : [255, 254, option]
        }
    }

    mutating func resize(columns: Int, rows: Int) -> [UInt8] {
        self.columns = columns
        self.rows = rows
        return localOptions.contains(31) ? windowSize() : []
    }

    func encode(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        // 端末が送る単独CRはNVTの改行へ変換し、データ中のIACは二重にする。
        if bytes.elementsEqual([13]), !localOptions.contains(0) { return [13, 10] }
        return bytes.flatMap { $0 == 255 ? [255, 255] : [$0] }
    }

    private func windowSize() -> [UInt8] {
        let w = UInt16(clamping: columns), h = UInt16(clamping: rows)
        return subnegotiation(31, [UInt8(w >> 8), UInt8(truncatingIfNeeded: w),
                                   UInt8(h >> 8), UInt8(truncatingIfNeeded: h)])
    }

    private func subnegotiation(_ option: UInt8, _ payload: [UInt8]) -> [UInt8] {
        [255, 250, option] + payload.flatMap { $0 == 255 ? [255, 255] : [$0] } + [255, 240]
    }
}

// SSHと同じ端末インターフェースを使い、Telnet固有の交渉は画面から隠す。
@MainActor
final class TelnetConnectionModel: SSHSession {
    private let connection: NWConnection
    private var negotiation = TelnetNegotiationModel()
    private var output: AsyncThrowingStream<[UInt8], Error>.Continuation?
    private var readiness: AsyncThrowingStream<Void, Error>.Continuation?

    private init(hostname: String, port: NWEndpoint.Port) {
        connection = NWConnection(host: NWEndpoint.Host(hostname), port: port, using: .tcp)
    }

    static func connect(_ settings: SSHSetupModel) async throws -> TelnetConnectionModel {
        guard (1...65535).contains(settings.port), let port = NWEndpoint.Port(rawValue: UInt16(settings.port)) else {
            throw SSHSessionError.invalidPort
        }
        let session = TelnetConnectionModel(hostname: settings.hostname, port: port)
        let (ready, continuation) = AsyncThrowingStream<Void, Error>.makeStream()
        session.readiness = continuation
        session.connection.stateUpdateHandler = { [weak session] state in
            Task { @MainActor in
                guard let session else { return }
                switch state {
                case .ready:
                    session.readiness?.yield(())
                    session.readiness?.finish()
                    session.readiness = nil
                case .failed(let error): session.finish(error)
                case .cancelled: session.finish()
                default: break
                }
            }
        }
        let timeout = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            session.finish(SSHSessionError.tcpConnectionTimedOut)
        }
        defer { timeout.cancel() }
        session.connection.start(queue: .main)
        do {
            var iterator = ready.makeAsyncIterator()
            guard try await iterator.next() != nil else { throw CancellationError() }
            try Task.checkCancellation()
            return session
        } catch {
            session.disconnect()
            throw error
        }
    }

    func openShell(columns: Int, rows: Int) async throws -> AsyncThrowingStream<[UInt8], Error> {
        let (stream, continuation) = AsyncThrowingStream<[UInt8], Error>.makeStream()
        output = continuation
        resize(columns: columns, rows: rows)
        receive()
        return stream
    }

    func send(_ bytes: ArraySlice<UInt8>) { write(negotiation.encode(bytes)) }

    func resize(columns: Int, rows: Int) { write(negotiation.resize(columns: columns, rows: rows)) }

    func disconnect() { finish() }

    private func finish(_ error: Error? = nil) {
        readiness?.finish(throwing: error)
        readiness = nil
        output?.finish(throwing: error)
        output = nil
        connection.cancel()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 32_768) { [weak self] bytes, _, complete, error in
            Task { @MainActor in
                guard let self, self.output != nil else { return }
                if let bytes {
                    let result = self.negotiation.receive(bytes)
                    self.write(result.reply)
                    if !result.text.isEmpty { self.output?.yield(result.text) }
                }
                if complete || error != nil { self.finish(error) } else { self.receive() }
            }
        }
    }

    private func write(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        connection.send(content: Data(bytes), completion: .contentProcessed { [weak self] error in
            if let error { Task { @MainActor in self?.finish(error) } }
        })
    }
}
