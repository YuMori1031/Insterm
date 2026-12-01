//
//  SSHTerminalView.swift
//  Insterm
//
//  Created by Yusuke Mori on 2024/01/09.
//

import UIKit
import SwiftUI
import SwiftTerm

struct SSHTerminalView: View {
    var model: SSHTerminalModel
    @State private var ended = false
    @State private var endMessage = ""
    
    var body: some View {
        VStack {
            AdmobBannerView()
            UIKitSSHTerminalViewWrapper(connection: model.connection) { error in
                endMessage = error?.localizedDescription ?? SSHSessionError.disconnected.localizedDescription
                ended = true
            }
        }
        .navigationBackButton()
        .navigationBarTitle(Text(model.hostname), displayMode: .inline)
        .alert("SSH Session Ended", isPresented: $ended) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(endMessage)
        }
    }
}

struct UIKitSSHTerminalViewWrapper: UIViewRepresentable {
    var connection: SSHConnection
    var didEnd: (Error?) -> Void

    func makeUIView(context: Context) -> UIKitSSHTerminalView {
        let view = UIKitSSHTerminalView(connection: connection, frame: .zero)
        view.start(didEnd: didEnd)
        return view
    }

    func updateUIView(_ uiView: UIKitSSHTerminalView, context: Context) {}

    static func dismantleUIView(_ uiView: UIKitSSHTerminalView, coordinator: ()) {
        uiView.stop()
    }
}

class UIKitSSHTerminalView: TerminalView, TerminalViewDelegate {
    private let connection: SSHConnection
    private var sessionTask: Task<Void, Never>?
    private var columns = 80
    private var rows = 24

    init(connection: SSHConnection, frame: CGRect) {
        self.connection = connection
        super.init(frame: frame)
        terminalDelegate = self
        addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinchInOut)))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func start(didEnd: @escaping (Error?) -> Void) {
        sessionTask = Task { @MainActor [weak self, connection] in
            guard let size = self.map({ ($0.columns, $0.rows) }) else { return }
            defer { connection.disconnect() }
            do {
                let stream = try await connection.openShell(columns: size.0, rows: size.1)
                if let self {
                    connection.resize(columns: self.columns, rows: self.rows)
                    _ = self.becomeFirstResponder()
                }
                for try await bytes in stream {
                    self?.feed(byteArray: bytes[...])
                }
                if !Task.isCancelled { didEnd(nil) }
            } catch {
                if !Task.isCancelled { didEnd(error) }
            }
        }
    }

    func stop() {
        sessionTask?.cancel()
        sessionTask = nil
        connection.disconnect()
    }

    // ピンチイン・アウトでフォントサイズを変更
    @objc func pinchInOut(_ gestureRecognizer: UIPinchGestureRecognizer) {
        guard gestureRecognizer.state == .began || gestureRecognizer.state == .changed else { return }
        let newSize = font.pointSize * gestureRecognizer.scale
        gestureRecognizer.scale = 1.0
        
        if newSize >= 10 && newSize <= 40  {
            font = UIFont.monospacedSystemFont(ofSize: newSize, weight: .regular)
        }
    }
    
    // 以下はTerminalViewDelegate適用時に実装する必要のある各種メソッド
    public func scrolled(source: TerminalView, position: Double) {}
    
    public func setTerminalTitle(source: TerminalView, title: String) {}
    
    public func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        guard newCols > 0, newRows > 0 else { return }
        columns = newCols
        rows = newRows
        connection.resize(columns: newCols, rows: newRows)
    }
    
    public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    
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
