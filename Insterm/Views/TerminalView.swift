//
//  TerminalView.swift
//  Insterm
//
//  Created by Yusuke Mori on 2024/01/09.
//

import UIKit
import SwiftUI

// UIKitの端末と読み取りタスクを画面遷移から分離する。切り替え後も同じ出力・カーソル位置を使う。
@MainActor @Observable
// 接続と端末の状態を画面遷移から独立して保持する。戻る操作やタブ変更ではこのオブジェクトを破棄しない。
final class OpenTerminalSession: Identifiable {
    let id = UUID()
    let host: HostProfileModel?
    let endpoint: SSHConnectionEndpoint
    let title: String
    let surface: NativeTerminalSurface
    let connection: any SSHSession
    var preferences: TerminalPreferences
    private(set) var endMessage: String?

    init(connection: any SSHSession, endpoint: SSHConnectionEndpoint, title: String, host: HostProfileModel? = nil) {
        self.connection = connection
        self.endpoint = endpoint
        self.title = title
        self.host = host
        preferences = host.map(TerminalPreferences.init(profile:)) ?? TerminalPreferences()
        surface = NativeTerminalSurface(connection: connection)
        surface.isRetainedSession = true
        // 初回の受信データから、保存済みホストの文字コードと文字サイズを適用する。
        surface.applySettings(preferences.terminalSettings)
        surface.setTextSize(CGFloat(preferences.textSize))
        surface.start { [weak self] error in
            self?.endMessage = error?.localizedDescription ?? (endpoint.method == .telnet
                ? String(localized: "The Telnet connection closed.") : SSHSessionError.remoteShellClosed.localizedDescription)
        }
    }

    deinit {
        // ウインドウが閉じられた場合も、表示から独立させた読み取りを終了する。
        let surface = surface
        Task { @MainActor in surface.stop() }
    }
}

// 接続済みホストの名前と端末を表示するSwiftUI画面。
// リモートの終了やシェル起動の失敗はUIKit側から受け取り、画面で通知する。
struct SSHTerminalView: View {
    var model: SSHTerminalModel
    var isVisible: Bool
    var retainedSession: OpenTerminalSession?
    var onDisconnect: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    var onPreferencesChanged: ((TerminalPreferences, TerminalPreferences) throws -> Void)?
    // メニューとピンチの両方がこの値を書き換えるため、操作方法を切り替えても同じサイズを基準にする。
    @AppStorage("terminalCompactSpecialKeysVisible") private var showsSpecialKeys = true
    @State private var terminalTextSize = TerminalTextSize.standard
    @State private var settings = TerminalSettings()
    @State private var showsSettings = false
    @State private var confirmsDisconnect = false
    @State private var showsEncodingError = false
    @State private var ended = false
    @State private var endMessage = ""
    @State private var showsPreferencesError = false

    init(
        model: SSHTerminalModel,
        preferences: TerminalPreferences = TerminalPreferences(),
        isVisible: Bool = true,
        retainedSession: OpenTerminalSession? = nil,
        onDisconnect: (() -> Void)? = nil,
        onPreferencesChanged: ((TerminalPreferences, TerminalPreferences) throws -> Void)? = nil
    ) {
        self.model = model
        self.isVisible = isVisible
        self.onDisconnect = onDisconnect
        self.retainedSession = retainedSession
        self.onPreferencesChanged = onPreferencesChanged
        _terminalTextSize = State(initialValue: TerminalTextSize.clamped(CGFloat(preferences.textSize)))
        _settings = State(initialValue: preferences.terminalSettings)
    }

    private var preferences: TerminalPreferences {
        TerminalPreferences(textSize: terminalTextSize, settings: settings)
    }
    
    var body: some View {
        terminal
        // キーボードとの間隔は UIKit の keyboardLayoutGuide で調整する。SwiftUI 側でも縮めると遷移中に高さが二重に変わる。
        .ignoresSafeArea(.keyboard, edges: .bottom)
        // iPhoneの横向きでは縦の表示領域が限られるため、ターミナルだけ小さい広告枠を使う。
        .preference(key: CompactBannerKey.self, value: isVisible &&
                    UIDevice.current.userInterfaceIdiom == .phone && verticalSizeClass == .compact)
        .navigationBarTitle(isVisible ? Text(verbatim: model.title) : Text("Hosts"), displayMode: .inline)
        .toolbar {
            if isVisible {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Disconnect", systemImage: "rectangle.portrait.and.arrow.right") {
                        confirmsDisconnect = true
                    }
                    .accessibilityIdentifier("terminal-disconnect")
                }
            }
            if isVisible {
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
        }
        // 通常接続ではコールバックを設定せず、保存済み接続に限って次回の表示へ引き継ぐ。
        .safeAreaInset(edge: .top, spacing: 0) {
            if let message = retainedSession?.endMessage {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .frame(maxWidth: .infinity)
                    .padding(8)
                    .background(.regularMaterial)
            }
        }
        .onChange(of: preferences) { previous, current in
            retainedSession?.preferences = current
            do { try onPreferencesChanged?(previous, current) }
            catch { showsPreferencesError = true }
        }
        .alert("Disconnect from this host?", isPresented: $confirmsDisconnect) {
            Button("Cancel", role: .cancel) {}
            Button("Disconnect", role: .destructive) {
                // iPadの詳細ペインは親が閉じる。プッシュ遷移は標準で戻り、既存の終了処理に任せる。
                if let onDisconnect { onDisconnect() }
                else { dismiss() }
            }
        } message: {
            if model.connection is TelnetConnectionModel {
                Text("The current Telnet session will end.")
            } else {
                Text("The current SSH session will end.")
            }
        }
        .alert("Could Not Save Terminal Settings", isPresented: $showsPreferencesError) {
            Button("OK", role: .cancel) {}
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
                // 設定を端末の向きやポップオーバーのサイズクラスに依存させず、先頭で切り替えられるようにする。
                Toggle("Show Special Keys", isOn: $showsSpecialKeys)
                Stepper(value: $terminalTextSize, in: TerminalTextSize.limits, step: 1) {
                    Text("Text Size: \(Int(terminalTextSize)) pt")
                }
                .accessibilityIdentifier("terminal-text-size")
                Menu("Color Theme", systemImage: "paintpalette") {
                    Button("Light Text on Dark") {
                        settings.foreground = .white
                        settings.background = .black
                    }
                    Button("Dark Text on Light") {
                        settings.foreground = .black
                        settings.background = .white
                    }
                }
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
                    let selected = TerminalPreferences.rgb(selection.wrappedValue) == TerminalPreferences.rgb(preset.color)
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
                           didEnd: handleEnd, didRejectInput: { showsEncodingError = true },
                           showsSpecialKeys: showsSpecialKeys, isVisible: isVisible, retainedSurface: retainedSession?.surface)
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
        SSHTerminalView(model: SSHTerminalModel(connection: TerminalPreviewSession(), title: "preview.insterm"))
    }
}
#endif
