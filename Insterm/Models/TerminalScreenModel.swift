//
//  TerminalScreenModel.swift
//  Insterm
//
//  Created by Yusuke Mori on 2026/12/04.
//

import CoreFoundation
import Foundation

// 選択した接続先の文字コードを、送信側と受信側で同じ変換規則に対応付ける。
enum TerminalEncoding: String, CaseIterable, Identifiable {
    case utf8 = "UTF-8"
    case shiftJIS = "Shift_JIS"
    case eucJP = "EUC-JP"
    case cp932 = "CP932"
    case gb18030 = "GB18030"
    case big5 = "Big5"
    case cp949 = "CP949"
    case eucKR = "EUC-KR"
    case windows1250 = "Windows-1250"
    case windows1251 = "Windows-1251"
    case windows1252 = "Windows-1252"
    case windows1255 = "Windows-1255"
    case windows1256 = "Windows-1256"

    var id: String { rawValue }

    var foundationEncoding: String.Encoding {
        switch self {
        case .utf8: .utf8
        case .shiftJIS: .shiftJIS
        case .eucJP: .japaneseEUC
        case .cp932: Self.foundation(.dosJapanese)
        case .gb18030: Self.foundation(.GB_18030_2000)
        case .big5: Self.foundation(.big5)
        case .cp949: Self.foundation(.dosKorean)
        case .eucKR: Self.foundation(.EUC_KR)
        case .windows1250: .windowsCP1250
        case .windows1251: .windowsCP1251
        case .windows1252: .windowsCP1252
        case .windows1255: Self.foundation(.windowsHebrew)
        case .windows1256: Self.foundation(.windowsArabic)
        }
    }

    private static func foundation(_ encoding: CFStringEncodings) -> String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(encoding.rawValue)))
    }

    // 先頭バイトが何バイトの文字を始めるかを決める。GB18030は第2バイトを見て4バイトへ延長する。
    fileprivate func initialByteCount(_ byte: UInt8) -> Int {
        switch self {
        case .shiftJIS, .cp932:
            return (0x81...0x9F).contains(byte) || (0xE0...0xFC).contains(byte) ? 2 : 1
        case .eucJP:
            return byte == 0x8F ? 3 : ((0xA1...0xFE).contains(byte) || byte == 0x8E ? 2 : 1)
        case .gb18030, .big5, .cp949:
            return (0x81...0xFE).contains(byte) ? 2 : 1
        case .eucKR:
            return (0xA1...0xFE).contains(byte) ? 2 : 1
        case .utf8, .windows1250, .windows1251, .windows1252, .windows1255, .windows1256:
            return 1
        }
    }

    // 不正な継続バイトを取り込まない。直後のエスケープや改行は、次の処理で端末制御として渡す。
    fileprivate func acceptsContinuation(_ byte: UInt8, after prefix: [UInt8]) -> Bool {
        switch self {
        case .shiftJIS, .cp932:
            (0x40...0xFC).contains(byte) && byte != 0x7F
        case .eucJP:
            prefix.first == 0x8E ? (0xA1...0xDF).contains(byte) : (0xA1...0xFE).contains(byte)
        case .gb18030:
            switch prefix.count {
            case 1: (0x30...0x39).contains(byte) || ((0x40...0xFE).contains(byte) && byte != 0x7F)
            case 2: (0x81...0xFE).contains(byte)
            case 3: (0x30...0x39).contains(byte)
            default: false
            }
        case .big5:
            (0x40...0x7E).contains(byte) || (0xA1...0xFE).contains(byte)
        case .cp949:
            (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) || (0x81...0xFE).contains(byte)
        case .eucKR:
            (0xA1...0xFE).contains(byte)
        case .utf8, .windows1250, .windows1251, .windows1252, .windows1255, .windows1256:
            false
        }
    }
}

// SSHは文字の途中で受信を分割できる。非UTF-8だけ受信側で文字単位に復元し、画面モデルにUTF-8を渡す。
struct TerminalOutputDecoder {
    var encoding: TerminalEncoding = .utf8 {
        didSet {
            if oldValue != encoding { pending.removeAll(keepingCapacity: true) }
        }
    }

    private var pending: [UInt8] = []
    private var expected = 0

    mutating func decode(_ bytes: [UInt8]) -> [UInt8] {
        if encoding == .utf8 { return bytes }
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)

        for byte in bytes {
            if !pending.isEmpty {
                if encoding.acceptsContinuation(byte, after: pending) {
                    if encoding == .gb18030 && pending.count == 1 && (0x30...0x39).contains(byte) {
                        expected = 4
                    }
                    pending.append(byte)
                    if pending.count == expected {
                        output.append(contentsOf: decodedCharacter(pending).utf8)
                        pending.removeAll(keepingCapacity: true)
                    }
                    continue
                }

                output.append(contentsOf: "�".utf8)
                pending.removeAll(keepingCapacity: true)
            }

            // これらの文字コードでは、文字の途中でないASCIIをシェルの制御バイトごと保つ。
            if byte < 0x80 {
                output.append(byte)
            } else {
                expected = encoding.initialByteCount(byte)
                if expected > 1 {
                    pending.append(byte)
                } else {
                    output.append(contentsOf: decodedCharacter([byte]).utf8)
                }
            }
        }
        return output
    }

    private func decodedCharacter(_ bytes: [UInt8]) -> String {
        String(bytes: bytes, encoding: encoding.foundationEncoding) ?? "�"
    }
}

// SSHの受信単位に依存しない画面モデル。UIKitから切り離して、セル単位で検証する。
struct TerminalScreenModel {
    // nilの色は表示設定に従う。リモートが指定したパレット色とRGB値は、その指定のまま保持する。
    enum Color: Equatable {
        case indexed(Int)
        case rgb(UInt8, UInt8, UInt8)
    }

    struct Style: Equatable {
        var foreground: Color?
        var background: Color?
        var bold = false
        var inverse = false
    }

    struct Cell: Equatable {
        // 幅2の文字の2番目のセルはnil。描画時に追加の文字を置かない。
        var text: String? = " "
        var style = Style()
    }

    private struct Buffer {
        var lines: [[Cell]]
        var row = 0
        var column = 0
        var savedRow = 0
        var savedColumn = 0
        var top = 0
        var bottom: Int
        var wraps = false

        init(columns: Int, rows: Int) {
            lines = Array(repeating: Array(repeating: Cell(), count: columns), count: rows)
            bottom = rows - 1
        }
    }

    // 制御列の途中も保存する。SSHの次の受信で続きを読めるよう、パーサーの状態は受信ごとに初期化しない。
    private enum ParseState {
        case text, escape, escapeIntermediate, csi, discardCSI, discardString, discardStringEscape
    }

    private(set) var columns: Int
    private(set) var rows: Int
    private var buffer: Buffer
    // Vimなどの全画面表示中だけ通常画面を退避する。終了時はカーソルも同じ位置に復元する。
    private var primary: Buffer?
    private var style = Style()
    private var state = ParseState.text
    private var parameters: [UInt8] = []
    private var utf8: [UInt8] = []
    private var expectedUTF8Length = 0
    private(set) var history: [[Cell]] = []
    private(set) var cursorVisible = true
    private(set) var applicationCursorKeys = false
    private(set) var bracketedPaste = false
    private(set) var responses: [UInt8] = []

    var lines: [[Cell]] { buffer.lines }
    var cursor: (row: Int, column: Int) { (buffer.row, buffer.column) }
    var usesAlternateScreen: Bool { primary != nil }

    init(columns: Int, rows: Int) {
        self.columns = max(1, columns)
        self.rows = max(1, rows)
        buffer = Buffer(columns: self.columns, rows: self.rows)
    }

    mutating func resize(columns: Int, rows: Int) {
        let width = max(1, columns)
        let height = max(1, rows)
        guard width != self.columns || height != self.rows else { return }
        // 試作では既存行を折り返し直さず、共通部分だけを残す。退避中の通常画面も新しいサイズにそろえる。
        // キーボード表示などで縦が狭まったときは、通常画面のプロンプトを残して上の行を履歴へ移す。
        let normalScreen = primary ?? buffer
        let removedRows = max(0, normalScreen.row - height + 1)
        if removedRows > 0 {
            history.append(contentsOf: normalScreen.lines.prefix(removedRows))
            if history.count > 300 { history.removeFirst(history.count - 300) }
        }

        func resized(_ old: Buffer, removingTopRows: Int) -> Buffer {
            var result = Buffer(columns: width, rows: height)
            for (row, cells) in old.lines.dropFirst(removingTopRows).prefix(height).enumerated() {
                let count = min(width, cells.count)
                result.lines[row].replaceSubrange(0..<count, with: cells.prefix(count))
                if count < cells.count, cells[count].text == nil {
                    result.lines[row][count - 1] = Cell()
                }
            }
            result.row = min(max(0, old.row - removingTopRows), height - 1)
            result.column = min(old.column, width - 1)
            result.savedRow = min(max(0, old.savedRow - removingTopRows), height - 1)
            result.savedColumn = min(old.savedColumn, width - 1)
            return result
        }
        buffer = resized(buffer, removingTopRows: primary == nil ? removedRows : 0)
        primary = primary.map { resized($0, removingTopRows: removedRows) }
        self.columns = width
        self.rows = height
    }

    // 受信データは文字や行の区切りと一致しない。到着順のバイト列を同じパーサーに渡す。
    mutating func feed(_ bytes: some Sequence<UInt8>) {
        for byte in bytes { consume(byte) }
    }

    // アプリからのカーソル位置照会などに対する応答。返却と同時に空にして、同じ応答を二重に送らない。
    mutating func takeResponses() -> [UInt8] {
        defer { responses.removeAll(keepingCapacity: true) }
        return responses
    }

    private mutating func consume(_ byte: UInt8) {
        switch state {
        case .text: consumeText(byte)
        case .escape:
            state = .text
            switch byte {
            case 0x5B:
                parameters.removeAll(keepingCapacity: true)
                state = .csi
            case 0x5D, 0x50, 0x5E, 0x5F: state = .discardString
            case 0x20...0x2F: state = .escapeIntermediate
            case 0x37: saveCursor()
            case 0x38: move(row: buffer.savedRow, column: buffer.savedColumn)
            case 0x44: lineFeed()
            case 0x45: move(row: buffer.row, column: 0); lineFeed()
            case 0x4D:
                if buffer.row == buffer.top { scroll(down: true, count: 1) }
                else { move(row: buffer.row - 1, column: buffer.column) }
            default: break
            }
        case .escapeIntermediate:
            if !(0x20...0x2F).contains(byte) { state = .text }
        case .csi:
            if (0x40...0x7E).contains(byte) {
                applyCSI(byte)
                state = .text
            } else if byte == 0x1B {
                state = .escape
            } else if parameters.count < 64 {
                parameters.append(byte)
            } else {
                // 長すぎる制御列は引数を捨て、終端までは端末の文字としても表示しない。
                state = .discardCSI
            }
        case .discardCSI:
            if (0x40...0x7E).contains(byte) { state = .text }
            if byte == 0x1B { state = .escape }
        case .discardString:
            // OSC/DCSのタイトル・リンク・クリップボードなどは試作では実行しない。
            if byte == 0x07 { state = .text }
            if byte == 0x1B { state = .discardStringEscape }
        case .discardStringEscape:
            state = byte == 0x5C ? .text : .discardString
        }
    }

    // UTF-8の継続バイトを集め、通常の文字と改行・復帰・タブを区別する。
    // 不完全な文字の直後に制御バイトが来た場合は、欠けた文字だけ置換し、制御バイトは通常どおり処理する。
    private mutating func consumeText(_ byte: UInt8) {
        if !utf8.isEmpty {
            if (0x80...0xBF).contains(byte) {
                utf8.append(byte)
                if utf8.count == expectedUTF8Length {
                    for scalar in String(decoding: utf8, as: UTF8.self).unicodeScalars { put(scalar) }
                    utf8.removeAll(keepingCapacity: true)
                }
                return
            }
            utf8.removeAll(keepingCapacity: true)
            put("\u{FFFD}")
        }
        switch byte {
        case 0x1B: state = .escape
        case 0x08: move(row: buffer.row, column: buffer.column - 1)
        case 0x09: move(row: buffer.row, column: (buffer.column / 8 + 1) * 8)
        case 0x0A...0x0C: lineFeed()
        case 0x0D: move(row: buffer.row, column: 0)
        case 0x20...0x7E: put(Unicode.Scalar(byte))
        case 0xC2...0xDF: utf8 = [byte]; expectedUTF8Length = 2
        case 0xE0...0xEF: utf8 = [byte]; expectedUTF8Length = 3
        case 0xF0...0xF4: utf8 = [byte]; expectedUTF8Length = 4
        case 0x80...0xFF: put("\u{FFFD}")
        default: break
        }
    }

    // CSIは最後の1バイトで命令の種類が決まる。カーソル移動・消去・色・端末モードをここで反映する。
    private mutating func applyCSI(_ final: UInt8) {
        let raw = String(decoding: parameters, as: UTF8.self)
        let privateMode = raw.first == "?"
        let body = privateMode ? raw.dropFirst() : raw[...]
        guard body.allSatisfy({ $0 == ";" || $0.isASCII && $0.isNumber }) else { return }
        let values = body.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
        func value(_ index: Int, fallback: Int = 1) -> Int {
            guard values.indices.contains(index), values[index] > 0 else { return fallback }
            return min(values[index], 10_000)
        }

        if privateMode {
            guard final == 0x68 || final == 0x6C else { return }
            let enabled = final == 0x68
            for mode in values {
                switch mode {
                case 1: applicationCursorKeys = enabled
                case 25: cursorVisible = enabled
                case 47, 1047, 1049: setAlternateScreen(enabled)
                case 2004: bracketedPaste = enabled
                default: break
                }
            }
            return
        }

        let step = value(0)
        let mode = value(0, fallback: 0)
        switch final {
        case 0x41: move(row: buffer.row - step, column: buffer.column)
        case 0x42, 0x65: move(row: buffer.row + step, column: buffer.column)
        case 0x43, 0x61: move(row: buffer.row, column: buffer.column + step)
        case 0x44: move(row: buffer.row, column: buffer.column - step)
        case 0x45: move(row: buffer.row + step, column: 0)
        case 0x46: move(row: buffer.row - step, column: 0)
        case 0x47, 0x60: move(row: buffer.row, column: step - 1)
        case 0x48, 0x66: move(row: step - 1, column: value(1) - 1)
        case 0x64: move(row: step - 1, column: buffer.column)
        case 0x4A: eraseDisplay(mode)
        case 0x4B:
            switch mode {
            case 0: erase(row: buffer.row, from: buffer.column, to: columns - 1)
            case 1: erase(row: buffer.row, from: 0, to: buffer.column)
            case 2: erase(row: buffer.row, from: 0, to: columns - 1)
            default: break
            }
        case 0x53: scroll(down: false, count: step)
        case 0x54: scroll(down: true, count: step)
        case 0x58: erase(row: buffer.row, from: buffer.column, to: min(columns - 1, buffer.column + step - 1))
        case 0x63: responses.append(contentsOf: "\u{1B}[?1;2c".utf8)
        case 0x6D: setStyle(values)
        case 0x6E:
            if mode == 5 { responses.append(contentsOf: "\u{1B}[0n".utf8) }
            if mode == 6 { responses.append(contentsOf: "\u{1B}[\(buffer.row + 1);\(buffer.column + 1)R".utf8) }
        case 0x72:
            let top = step - 1
            let bottom = value(1, fallback: rows) - 1
            guard top < bottom, bottom < rows else { return }
            buffer.top = top
            buffer.bottom = bottom
            move(row: 0, column: 0)
        case 0x73: saveCursor()
        case 0x75: move(row: buffer.savedRow, column: buffer.savedColumn)
        default: break
        }
    }

    // SGRは以後に書き込むセルの装飾を変える。描画済みセルの色をさかのぼって変更しない。
    private mutating func setStyle(_ values: [Int]) {
        let codes = values.isEmpty ? [0] : values
        var index = 0
        while index < codes.count {
            let code = codes[index]
            index += 1
            switch code {
            case 0: style = Style()
            case 1: style.bold = true
            case 7: style.inverse = true
            case 22: style.bold = false
            case 27: style.inverse = false
            case 30...37: style.foreground = .indexed(code - 30)
            case 40...47: style.background = .indexed(code - 40)
            case 90...97: style.foreground = .indexed(code - 90 + 8)
            case 100...107: style.background = .indexed(code - 100 + 8)
            case 39: style.foreground = nil
            case 49: style.background = nil
            case 38, 48:
                guard index < codes.count else { return }
                let color: Color
                switch codes[index] {
                case 5 where index + 1 < codes.count:
                    color = .indexed(Int(UInt8(clamping: codes[index + 1])))
                    index += 2
                case 2 where index + 3 < codes.count:
                    color = .rgb(UInt8(clamping: codes[index + 1]), UInt8(clamping: codes[index + 2]),
                                 UInt8(clamping: codes[index + 3]))
                    index += 4
                default: return
                }
                if code == 38 { style.foreground = color }
                else { style.background = color }
            default: break
            }
        }
    }

    // 結合文字は直前のセルに追加し、全角文字は表示本体と継続セルの2列を使う。
    // 右端では次の文字が来るまで改行を保留し、直後のカーソル移動や復帰が効くようにする。
    private mutating func put(_ scalar: Unicode.Scalar) {
        let category = scalar.properties.generalCategory
        if category == .nonspacingMark || category == .enclosingMark {
            var column = buffer.wraps ? buffer.column : buffer.column - 1
            if column > 0, buffer.lines[buffer.row][column].text == nil { column -= 1 }
            if column >= 0 { buffer.lines[buffer.row][column].text?.append(contentsOf: String(scalar)) }
            return
        }
        let width = Self.isWide(scalar) && columns > 1 ? 2 : 1
        if buffer.wraps || buffer.column + width > columns {
            move(row: buffer.row, column: 0)
            lineFeed()
        }
        erase(row: buffer.row, from: buffer.column, to: buffer.column + width - 1)
        buffer.lines[buffer.row][buffer.column] = Cell(text: String(scalar), style: style)
        if width == 2 { buffer.lines[buffer.row][buffer.column + 1] = Cell(text: nil, style: style) }
        buffer.wraps = buffer.column + width == columns
        buffer.column = min(columns - 1, buffer.column + width)
    }

    // 試作ではCJK・全角文字と絵文字の基本幅を扱う。曖昧幅と複合絵文字は互換性評価に残す。
    private static func isWide(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF,
             0xFE10...0xFE19, 0xFE30...0xFE6F, 0xFF01...0xFF60, 0xFFE0...0xFFE6, 0x20000...0x3FFFD:
            return true
        default: return scalar.properties.isEmojiPresentation
        }
    }

    private mutating func move(row: Int, column: Int) {
        buffer.row = min(max(row, 0), rows - 1)
        buffer.column = min(max(column, 0), columns - 1)
        buffer.wraps = false
    }

    private mutating func saveCursor() {
        buffer.savedRow = buffer.row
        buffer.savedColumn = buffer.column
    }

    private mutating func lineFeed() {
        buffer.wraps = false
        if buffer.row == buffer.bottom { scroll(down: false, count: 1) }
        else { buffer.row = min(rows - 1, buffer.row + 1) }
    }

    // 指定された上下マージンの範囲で行を送る。履歴に保存するのは通常画面全体から押し出された行だけ。
    private mutating func scroll(down: Bool, count: Int) {
        for _ in 0..<min(count, buffer.bottom - buffer.top + 1) {
            let empty = Array(repeating: Cell(), count: columns)
            if down {
                buffer.lines.remove(at: buffer.bottom)
                buffer.lines.insert(empty, at: buffer.top)
            } else {
                let line = buffer.lines.remove(at: buffer.top)
                buffer.lines.insert(empty, at: buffer.bottom)
                if primary == nil, buffer.top == 0, buffer.bottom == rows - 1 {
                    history.append(line)
                    if history.count > 300 { history.removeFirst() }
                }
            }
        }
    }

    // 全角文字の片側だけが消去範囲に入った場合は、もう片側も消して継続セルを残さない。
    private mutating func erase(row: Int, from: Int, to: Int) {
        var start = from
        var end = to
        if start > 0, buffer.lines[row][start].text == nil { start -= 1 }
        if end + 1 < columns, buffer.lines[row][end + 1].text == nil { end += 1 }
        let blank = Cell(text: " ", style: style)
        buffer.lines[row].replaceSubrange(start...end, with: repeatElement(blank, count: end - start + 1))
    }

    private mutating func eraseDisplay(_ mode: Int) {
        for row in 0..<rows {
            switch mode {
            case 0 where row >= buffer.row:
                erase(row: row, from: row == buffer.row ? buffer.column : 0, to: columns - 1)
            case 1 where row <= buffer.row:
                erase(row: row, from: 0, to: row == buffer.row ? buffer.column : columns - 1)
            case 2: erase(row: row, from: 0, to: columns - 1)
            default: break
            }
        }
        if mode == 3 { history.removeAll(keepingCapacity: true) }
    }

    // 全画面アプリが画面を切り替える間は、通常シェルの内容と履歴を保持して復帰に備える。
    private mutating func setAlternateScreen(_ enabled: Bool) {
        if enabled, primary == nil {
            primary = buffer
            buffer = Buffer(columns: columns, rows: rows)
        } else if !enabled, let primary {
            buffer = primary
            self.primary = nil
        }
    }
}
