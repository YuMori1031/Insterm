//
//  SSHTerminalView.swift
//  Insterm
//
//  Created by Yusuke Mori on 2024/01/09.
//

import UIKit
import SwiftUI

// セッション内だけで使用する。既定値は12ポイント。
enum TerminalTextSize {
    static let standard: CGFloat = 12
    static let limits: ClosedRange<CGFloat> = 10...40

    static func clamped(_ size: CGFloat) -> CGFloat {
        min(max(size, limits.lowerBound), limits.upperBound)
    }
}

// SSHサーバーのシェルやアプリが使う文字コードに合わせる。接続の認証方式やPTYのTERMとは独立した設定。
enum TerminalEncoding: String, CaseIterable, Identifiable {
    case utf8 = "UTF-8"
    case shiftJIS = "Shift_JIS"
    case eucJP = "EUC-JP"

    var id: String { rawValue }

    var foundationEncoding: String.Encoding {
        switch self {
        case .utf8: .utf8
        case .shiftJIS: .shiftJIS
        case .eucJP: .japaneseEUC
        }
    }
}

// SSHは文字の途中でも受信を分割する。レガシー文字コードだけ、この層で文字単位にUTF-8へ変換する。
// ASCIIのエスケープシーケンスはそのまま流し、UTF-8の分割処理はそれぞれの端末描画に任せる。
struct TerminalOutputDecoder {
    var encoding: TerminalEncoding = .utf8 {
        didSet {
            if oldValue != encoding {
                pending.removeAll()
                expected = 0
            }
        }
    }
    private var pending: [UInt8] = []
    private var expected = 0

    // Shift_JISとEUC-JPでは先頭バイトで必要な長さが決まる。途中の受信は保持し、揃った文字から描画側へ渡す。
    mutating func decode(_ bytes: [UInt8]) -> [UInt8] {
        if encoding == .utf8 { return bytes }
        var output: [UInt8] = []
        for byte in bytes {
            if !pending.isEmpty {
                let isContinuation: Bool
                switch encoding {
                case .shiftJIS: isContinuation = (0x40...0xFC).contains(byte) && byte != 0x7F
                case .eucJP:
                    isContinuation = pending.first == 0x8E ? (0xA1...0xDF).contains(byte) : (0xA1...0xFE).contains(byte)
                case .utf8: isContinuation = false
                }
                if isContinuation {
                    pending.append(byte)
                    if pending.count == expected {
                        output.append(contentsOf: (String(bytes: pending, encoding: encoding.foundationEncoding) ?? "�").utf8)
                        pending.removeAll(keepingCapacity: true)
                    }
                    continue
                }
                output.append(contentsOf: "�".utf8)
                pending.removeAll(keepingCapacity: true)
            }
            if byte < 0x80 {
                output.append(byte)
                continue
            }
            switch encoding {
            case .shiftJIS:
                expected = (0x81...0x9F).contains(byte) || (0xE0...0xFC).contains(byte) ? 2 : 1
            case .eucJP:
                expected = byte == 0x8F ? 3 : ((0xA1...0xFE).contains(byte) || byte == 0x8E ? 2 : 1)
            case .utf8: expected = 1
            }
            if expected > 1 {
                pending.append(byte)
            } else {
                output.append(contentsOf: (String(bytes: [byte], encoding: encoding.foundationEncoding) ?? "�").utf8)
            }
        }
        return output
    }
}

// 接続画面が保持する一時設定。同じSSH接続のまま接続中に見た目と文字コードを更新する。
struct TerminalSettings {
    var foreground = SwiftUI.Color.white
    var background = SwiftUI.Color.black
    var inputEncoding = TerminalEncoding.utf8
    var outputEncoding = TerminalEncoding.utf8
}

// 接続済みホストの名前と端末を表示するSwiftUI画面。
// リモートの終了やシェル起動の失敗はUIKit側から受け取り、画面で通知する。
struct SSHTerminalView: View {
    var model: SSHTerminalModel
    // メニューとピンチの両方がこの値を書き換えるため、操作方法を切り替えても同じサイズを基準にする。
    @State private var terminalTextSize = TerminalTextSize.standard
    @State private var settings = TerminalSettings()
    @State private var showsSettings = false
    @State private var showsEncodingError = false
    @State private var ended = false
    @State private var endMessage = ""
    
    var body: some View {
        terminal
        // 接続中は端末の高さを確保するため、キーボードや画面の向きにかかわらず広告枠を閉じる。
        .preference(key: HideBannerKey.self, value: true)
        .navigationBarTitle(Text(model.hostname), displayMode: .inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Terminal Settings", systemImage: "gearshape") {
                    showsSettings = true
                }
                .popover(isPresented: $showsSettings, arrowEdge: .top) {
                    settingsPanel
                        .presentationCompactAdaptation(.popover)
                }
            }
        }
        .alert("Input Cannot Be Encoded", isPresented: $showsEncodingError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The selected input encoding does not support one or more characters.")
        }
        .alert("SSH Session Ended", isPresented: $ended) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(endMessage)
        }
    }

    // 値を個別にバインドし、パネルを閉じたり保存したりする操作を待たず、接続中の端末へ変更を渡す。
    private var settingsPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Terminal Settings").font(.headline)
                Stepper(value: $terminalTextSize, in: TerminalTextSize.limits, step: 1) {
                    Text("Text Size: \(Int(terminalTextSize)) pt")
                }
                .accessibilityIdentifier("terminal-text-size")
                colorPalette("Text Color", selection: $settings.foreground, colors: [
                    ("White", .white), ("Green", .green), ("Yellow", .yellow), ("Cyan", .cyan), ("Black", .black)
                ], identifier: "terminal-text-color")
                colorPalette("Background Color", selection: $settings.background, colors: [
                    ("Black", .black), ("Charcoal", Color(white: 0.16)), ("Navy", Color(red: 0.07, green: 0.12, blue: 0.23)),
                    ("Light Gray", Color(white: 0.89)), ("White", .white)
                ], identifier: "terminal-background-color")
                // 通常はUTF-8のまま使えるため、旧式の接続先で必要な場合にだけ入出力の違いを展開する。
                DisclosureGroup("Advanced Settings") {
                    encodingPicker("Input Encoding", selection: $settings.inputEncoding)
                        .accessibilityIdentifier("terminal-input-encoding")
                    encodingPicker("Output Encoding", selection: $settings.outputEncoding)
                        .accessibilityIdentifier("terminal-output-encoding")
                }
                .accessibilityIdentifier("terminal-advanced-settings")
                Button("Reset Terminal Settings") {
                    terminalTextSize = TerminalTextSize.standard
                    settings = TerminalSettings()
                }
            }
            .padding()
        }
        .accessibilityIdentifier("terminal-settings-panel")
        .frame(idealWidth: 290, idealHeight: 340)
    }

    // 色見本と任意色は同じ設定を更新する。変更は接続を維持したまま端末へ反映される。
    private func colorPalette(
        _ title: LocalizedStringKey,
        selection: Binding<Color>,
        colors: [(name: LocalizedStringKey, color: Color)],
        identifier: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).accessibilityAddTraits(.isHeader)
            // 狭い幅では44 ptのタップ領域を維持したまま折り返す。
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 44, maximum: 44), spacing: 4)], alignment: .leading, spacing: 4) {
                ForEach(colors.indices, id: \.self) { index in
                    let preset = colors[index]
                    let selected = selection.wrappedValue == preset.color
                    Button {
                        selection.wrappedValue = preset.color
                    } label: {
                        Circle()
                            .fill(preset.color)
                            .overlay { Circle().strokeBorder(.secondary, lineWidth: 1) }
                            .frame(width: 30, height: 30)
                            .overlay {
                                if selected {
                                    // 明るい色・暗い色の両方でチェックを読み取れるように下地を付ける。
                                    Image(systemName: "checkmark")
                                        .font(.caption.bold())
                                        .foregroundStyle(.white)
                                        .padding(4)
                                        .background(.black, in: Circle())
                                }
                            }
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(preset.name))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("\(identifier)-preset-\(index)")
                }
            }
            ColorPicker(selection: selection, supportsOpacity: false) {
                Text("Other Colors…")
            }
            .accessibilityIdentifier(identifier)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(title))
    }

    private func encodingPicker(_ title: LocalizedStringKey, selection: Binding<TerminalEncoding>) -> some View {
        // メニュースタイルでは選択値だけが見えるため、入出力の区別は行のラベルとして常に表示する。
        HStack {
            Text(title)
            Spacer()
            Picker(title, selection: selection) {
                ForEach(TerminalEncoding.allCases) { encoding in
                    Text(verbatim: encoding.rawValue).tag(encoding)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
        }
    }

    // DebugとReleaseで同じ端末ビューを使用し、設定を更新しても接続は作り直さない。
    private var terminal: some View {
        NativeTerminalView(connection: model.connection, textSize: $terminalTextSize, settings: settings,
                           didEnd: handleEnd, didRejectInput: { showsEncodingError = true })
    }

    private func handleEnd(_ error: Error?) {
        endMessage = error?.localizedDescription ?? SSHSessionError.remoteShellClosed.localizedDescription
        ended = true
    }
}


#if DEBUG
// 両方のターミナルViewで使うプレビュー用の接続。実際のSSHサーバーには接続せず、入力をローカルで返す。
@MainActor
final class TerminalPreviewSession: SSHSession {
    private var output: AsyncThrowingStream<[UInt8], Error>.Continuation?

    func openShell(columns: Int, rows: Int) async throws -> AsyncThrowingStream<[UInt8], Error> {
        disconnect()
        let (stream, continuation) = AsyncThrowingStream<[UInt8], Error>.makeStream()
        output = continuation
        continuation.yield(Array("\u{1B}[32mInsterm\u{1B}[0m — terminal preview\r\npreview@insterm:~$ ".utf8))
        return stream
    }

    func send(_ bytes: ArraySlice<UInt8>) {
        // Returnでは次のプロンプト、削除では直前の1文字の消去を返し、基本操作をキャンバスで試せるようにする。
        for byte in bytes {
            switch byte {
            case 0x0D, 0x0A: output?.yield(Array("\r\npreview@insterm:~$ ".utf8))
            case 0x7F: output?.yield([0x08, 0x20, 0x08])
            case 0x20...0xFF: output?.yield([byte])
            default: break
            }
        }
    }

    func resize(columns: Int, rows: Int) {}

    func disconnect() {
        output?.finish()
        output = nil
    }
}

#Preview("SSHターミナル") {
    NavigationStack {
        SSHTerminalView(model: SSHTerminalModel(connection: TerminalPreviewSession(), hostname: "preview.insterm"))
    }
}
#endif
