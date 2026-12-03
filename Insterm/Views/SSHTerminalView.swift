//
//  SSHTerminalView.swift
//  Insterm
//
//  Created by Yusuke Mori on 2024/01/09.
//

import UIKit
import SwiftUI
import SwiftTerm

// セッション内だけで使用する。既定値はSwiftTermの現在の標準サイズに合わせる。
private enum TerminalTextSize {
    static let standard: CGFloat = 12
    static let limits: ClosedRange<CGFloat> = 10...40
    static let menuStep: CGFloat = 2

    static func clamped(_ size: CGFloat) -> CGFloat {
        min(max(size, limits.lowerBound), limits.upperBound)
    }
}

// 接続済みホストの名前と端末を表示するSwiftUI画面。
// リモートの終了やシェル起動の失敗はUIKit側から受け取り、画面で通知する。
struct SSHTerminalView: View {
    var model: SSHTerminalModel
    // メニューとピンチの両方がこの値を書き換えるため、操作方法を切り替えても同じサイズを基準にする。
    @State private var terminalTextSize = TerminalTextSize.standard
    @State private var ended = false
    @State private var endMessage = ""
    
    var body: some View {
        VStack {
            UIKitSSHTerminalViewWrapper(connection: model.connection, textSize: $terminalTextSize) { error in
                endMessage = error?.localizedDescription ?? SSHSessionError.disconnected.localizedDescription
                ended = true
            }
        }
        .navigationBackButton()
        .navigationBarTitle(Text(model.hostname), displayMode: .inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Increase Text Size", systemImage: "plus.magnifyingglass") {
                        terminalTextSize = TerminalTextSize.clamped(terminalTextSize + TerminalTextSize.menuStep)
                    }
                    .disabled(terminalTextSize >= TerminalTextSize.limits.upperBound)

                    Button("Decrease Text Size", systemImage: "minus.magnifyingglass") {
                        terminalTextSize = TerminalTextSize.clamped(terminalTextSize - TerminalTextSize.menuStep)
                    }
                    .disabled(terminalTextSize <= TerminalTextSize.limits.lowerBound)

                    Button("Reset Text Size", systemImage: "arrow.counterclockwise") {
                        terminalTextSize = TerminalTextSize.standard
                    }
                    .disabled(terminalTextSize == TerminalTextSize.standard)
                } label: {
                    Label("Terminal Text Size", systemImage: "textformat.size")
                }
            }
        }
        .alert("SSH Session Ended", isPresented: $ended) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(endMessage)
        }
    }
}

// UIKitで動くSwiftTermをSwiftUIに組み込む。
// ビュー生成時にシェルを開始し、SwiftUIの再描画では接続を作り直さず、ビューの破棄時に停止する。
struct UIKitSSHTerminalViewWrapper: UIViewRepresentable {
    var connection: any SSHSession
    @Binding var textSize: CGFloat
    var didEnd: (Error?) -> Void

    func makeUIView(context: Context) -> UIKitSSHTerminalView {
        let view = UIKitSSHTerminalView(connection: connection, frame: .zero)
        updateUIView(view, context: context)
        view.start(didEnd: didEnd)
        return view
    }

    func updateUIView(_ uiView: UIKitSSHTerminalView, context: Context) {
        uiView.onPinchScale = { scale in
            textSize = TerminalTextSize.clamped(textSize * scale)
        }
        // 同じサイズでフォントを設定し直すとSwiftTermが選択を解除するため、変更時だけ反映する。
        // 列・行の変更は従来どおりSwiftTermのデリゲートからSSHへ送る。
        if uiView.font.pointSize != textSize {
            uiView.font = uiView.font.withSize(textSize)
        }
    }

    static func dismantleUIView(_ uiView: UIKitSSHTerminalView, coordinator: ()) {
        uiView.stop()
    }
}

// SwiftTermの入力とリサイズをSSHへ送り、SSHの出力をSwiftTermに渡す。
// 画面の初期レイアウトでサイズがまだ得られない場合は80列×24行で開始する。
class UIKitSSHTerminalView: TerminalView, TerminalViewDelegate {
    private let connection: any SSHSession
    private var sessionTask: Task<Void, Never>?
    private var columns = 80
    private var rows = 24
    var onPinchScale: ((CGFloat) -> Void)?

    init(connection: any SSHSession, frame: CGRect) {
        self.connection = connection
        super.init(frame: frame)
        terminalDelegate = self
        addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinchInOut)))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // 初期サイズで対話シェルを開始し、準備ができてからキーボードの入力先にする。
    // 画面を閉じたことによるキャンセルでは終了アラートを出さず、サーバーからの終了や通信エラーだけを画面へ返す。
    func start(didEnd: @escaping (Error?) -> Void) {
        sessionTask = Task { @MainActor [weak self, connection] in
            guard let size = self.map({ ($0.columns, $0.rows) }) else { return }
            // 正常終了・エラー・キャンセルのすべてで親接続を閉じる。
            defer { connection.disconnect() }
            do {
                let stream = try await connection.openShell(columns: size.0, rows: size.1)
                if let self {
                    // シェルの準備中に変わった端末サイズをサーバーへ反映する。
                    connection.resize(columns: self.columns, rows: self.rows)
                    _ = self.becomeFirstResponder()
                }
                // UTF-8や制御シーケンスが分割されて届いても、バイト列のままSwiftTermに渡す。
                for try await bytes in stream {
                    self?.feed(byteArray: bytes[...])
                }
                if !Task.isCancelled { didEnd(nil) }
            } catch {
                if !Task.isCancelled { didEnd(error) }
            }
        }
    }

    // ビューの破棄時に受信タスクを取り消し、開始待ちや受信待ちが残らないよう接続も閉じる。
    func stop() {
        sessionTask?.cancel()
        sessionTask = nil
        connection.disconnect()
    }

    // 直前のイベントからの倍率だけを通知し、SwiftUI側の現在の文字サイズに反映する。
    @objc private func pinchInOut(_ gestureRecognizer: UIPinchGestureRecognizer) {
        guard gestureRecognizer.state == .began || gestureRecognizer.state == .changed else { return }
        let scale = gestureRecognizer.scale
        gestureRecognizer.scale = 1
        onPinchScale?(scale)
    }

    // 以下はTerminalViewDelegate適用時に実装する必要のある各種メソッド
    public func scrolled(source: TerminalView, position: Double) {}
    
    public func setTerminalTitle(source: TerminalView, title: String) {}
    
    // 回転やキーボード表示などで端末の列数・行数が変わった場合に呼ばれる。
    // シェルが準備中でも値を控えておき、開始直後に最新サイズを送る。
    public func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        guard newCols > 0, newRows > 0 else { return }
        columns = newCols
        rows = newRows
        connection.resize(columns: newCols, rows: newRows)
    }
    
    public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    
    // キー入力・貼り付け・制御キーを、SwiftTermが生成したバイト列のままリモートシェルへ送る。
    public func send(source: TerminalView, data: ArraySlice<UInt8>) {
        connection.send(data)
    }
    
    public func clipboardCopy(source: SwiftTerm.TerminalView, content: Data) {
        if let str = String (bytes: content, encoding: .utf8) {
            UIPasteboard.general.string = str
        }
    }
    
    public func requestOpenLink(source: SwiftTerm.TerminalView, link: String, params: [String : String]) {
        if let fixedup = link.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            if let url = NSURLComponents(string: fixedup) {
                if let nested = url.url {
                    UIApplication.shared.open (nested)
                }
            }
        }
    }
    
    func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) {}
}
