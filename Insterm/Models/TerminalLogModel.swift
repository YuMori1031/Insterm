//
//  TerminalLogModel.swift
//  Insterm
//
//  Created by Yusuke Mori on 2026/12/15.
//

import Foundation
import Observation

// 受信した文字列から装飾や端末制御を外す。ESCで始まる命令は受信チャンクをまたぐことがある。
struct TerminalLogTextFilter {
    private enum State { case text, escape, intermediate, csi, controlString, stringEscape }
    private var state = State.text

    mutating func consume(_ bytes: [UInt8]) -> Data {
        var result = Data()
        result.reserveCapacity(bytes.count)
        for byte in bytes {
            switch state {
            case .text:
                if byte == 0x1b { state = .escape }
                else if byte == 0x09 || byte == 0x0a || byte >= 0x20 && byte != 0x7f {
                    result.append(byte)
                }
            case .escape:
                switch byte {
                case 0x5b: state = .csi
                case 0x5d, 0x50, 0x58, 0x5e, 0x5f: state = .controlString
                case 0x20...0x2f: state = .intermediate
                default: state = .text
                }
            case .intermediate:
                if byte >= 0x30 { state = .text }
            case .csi:
                if (0x40...0x7e).contains(byte) { state = .text }
            case .controlString:
                if byte == 0x07 { state = .text }
                else if byte == 0x1b { state = .stringEscape }
            case .stringEscape:
                state = byte == 0x5c ? .text : .controlString
            }
        }
        return result
    }
}

// ログは画面の生存期間ではなく接続に紐付ける。保持中の末尾をメモリに、明示的な記録だけをファイルに置く。
@MainActor @Observable
final class TerminalLogModel {
    private static var activeFiles: Set<URL> = []
    private static let historyLimit = 512 * 1024
    private var history = Data()
    private var filter = TerminalLogTextFilter()
    private var recording: FileHandle?
    private(set) var recordingURL: URL?
    private(set) var errorMessage: String?
    private(set) var wasTruncated = false

    var hasOutput: Bool { !history.isEmpty }
    var isRecording: Bool { recordingURL != nil }

    var snapshot: Data {
        // リングの先頭がUTF-8の継続バイトに当たった場合だけ、次の文字の境界まで進める。
        let firstCharacter = history.firstIndex { ($0 & 0xc0) != 0x80 } ?? history.endIndex
        return Data(String(decoding: history[firstCharacter...], as: UTF8.self).utf8)
    }

    func append(_ decodedBytes: [UInt8]) {
        let contents = filter.consume(decodedBytes)
        guard !contents.isEmpty else { return }
        history.append(contents)
        let excess = history.count - Self.historyLimit
        if excess > 0 {
            history.removeFirst(excess)
            wasTruncated = true
        }
        do { try recording?.write(contentsOf: contents) }
        catch { stop(); errorMessage = error.localizedDescription }
    }

    func start(title: String) {
        guard recording == nil else { return }
        errorMessage = nil
        do {
            let url = try Self.saveLog(Data(), title: title)
            do {
                recording = try FileHandle(forWritingTo: url)
                recordingURL = url
                Self.activeFiles.insert(url)
            } catch {
                try? FileManager.default.removeItem(at: url)
                throw error
            }
        } catch { errorMessage = error.localizedDescription }
    }

    func stop() {
        let handle = recording
        recording = nil
        if let recordingURL { Self.activeFiles.remove(recordingURL) }
        recordingURL = nil
        do { try handle?.close() }
        catch { errorMessage = error.localizedDescription }
    }

    // 手動記録と書き出し時の控えを、同じ一覧・ファイル保護設定で扱う。
    @discardableResult
    static func saveLog(_ contents: Data, title: String) throws -> URL {
        let safeTitle = title.unicodeScalars.map {
            CharacterSet.alphanumerics.contains($0) ? String($0) : "-"
        }.joined().prefix(40)
        // Keep filenames sortable and use the time zone configured on this device.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy-MM-dd'T'HH-mm-ss"
        let date = formatter.string(from: Date())
        let filename = "\(date)-\(safeTitle)-\(UUID().uuidString.prefix(8)).txt"
        let url = try directory().appendingPathComponent(filename)
        // 初回ロック解除後にアクセスできる保護で、ロック中の手動・自動記録にも対応する。
        try contents.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return url
    }

    // 一覧や共有が同じファイルを参照できるよう、表示用テキストだけでなくファイル自体を移動する。
    static func renameLog(_ file: URL, to proposedName: String) throws {
        let input = proposedName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = input.lowercased().hasSuffix(".txt") ? String(input.dropLast(4)) : input
        guard !name.isEmpty, !name.hasPrefix("."),
              !name.contains("/"), !name.contains(":"),
              name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw RenameError.invalidName
        }
        let renamed = file.deletingLastPathComponent().appendingPathComponent(name).appendingPathExtension("txt")
        guard renamed != file else { return }
        // moveItemは同名の既存ログを上書きせず、ファイルが残った状態でエラーを返す。
        try FileManager.default.moveItem(at: file, to: renamed)
    }

    private enum RenameError: LocalizedError {
        case invalidName

        var errorDescription: String? { String(localized: "Enter a valid log file name.") }
    }

    static func savedLogs() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory(), includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .filter { $0.pathExtension == "txt" && !activeFiles.contains($0) }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    private static func directory() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                              appropriateFor: nil, create: true)
        var directory = base.appendingPathComponent("TerminalLogs", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var properties = URLResourceValues()
        properties.isExcludedFromBackup = true
        try directory.setResourceValues(properties)
        return directory
    }
}
