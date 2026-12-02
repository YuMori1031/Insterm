//
//  SSHSetupView.swift
//  Insterm
//
//  Created by Yusuke Mori on 2023/11/30.
//

import SwiftUI

// 接続先と認証情報を入力し、ホスト鍵の確認と認証結果を画面に反映する。
// 認証が成功した接続を端末画面に渡す。対話シェルの開始は端末画面が担当する。
struct SSHSetupView: View {
    @State private var hostname: String = ""
    @State private var port: String = "22"
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var connection: SSHConnection?
    @State private var isShowingTerminal = false
    @State private var isShowingPassword: Bool = false
    @State private var showAlert = false
    @State private var alertMessage = ""
    @State private var isConnecting = false
    @State private var connectionTask: Task<Void, Never>?
    // 初回接続の確認ダイアログに使う状態。指紋と一緒に元の入力を保持し、承認後の再接続に使う。
    @State private var pendingHost: (credentials: SSHSetupModel, fingerprint: String)?
    
    private enum Field: Hashable {
        case hostname, port, username, password
    }
    
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @FocusState private var focusedField: Field?
    @State private var didAttemptConnection = false

    // 空欄の場合はSSHの既定ポートを使う。入力がある場合は接続可能な範囲を確認する。
    private var validPort: Int? {
        if port.isEmpty { return 22 }
        guard let number = Int(port), (1...65535).contains(number) else { return nil }
        return number
    }

    private var isEditingInCompactHeight: Bool {
        verticalSizeClass == .compact && focusedField != nil
    }
    
    var body: some View {
        ZStack {
            formView
                // ホームから引き継いだナビゲーションスタック上で、認証済みの接続を使って端末へ進む。
                .navigationDestination(isPresented: $isShowingTerminal, destination: {
                    if let sshConnection = connection {
                        let model = SSHTerminalModel(connection: sshConnection, hostname: hostname)
                        SSHTerminalView(model: model)
                            // 端末画面から戻ったときに接続を閉じ、次の接続に備える。
                            .onDisappear {
                                sshConnection.disconnect()
                                connection = nil
                            }
                    }
                })
                // 未確認の鍵は指紋を提示し、管理者から得た値と照合してもらう。
                // 鍵の変更や通信・認証エラーは、信頼を確定する選択肢のない通常のエラーとして表示する。
                .alert(isPresented: $showAlert) {
                    if let pendingHost {
                        Alert(
                            title: Text("Verify SSH Host"),
                            message: Text(verbatim: String(localized: "Verify this fingerprint with the server administrator before trusting the host.")
                                + "\n\n\(pendingHost.credentials.hostname):\(pendingHost.credentials.port)\n\(pendingHost.fingerprint)"),
                            primaryButton: .default(Text("Trust and Connect")) {
                                // ユーザーが確認した鍵を保存し、その鍵との照合を有効にして再接続する。
                                UserDefaults.standard.set(pendingHost.fingerprint, forKey: pendingHost.credentials.hostKeyID)
                                self.pendingHost = nil
                                connectToSSH(pendingHost.credentials)
                            },
                            secondaryButton: .cancel { self.pendingHost = nil }
                        )
                    } else {
                        Alert(title: Text("Connection Error"), message: Text(alertMessage), dismissButton: .default(Text("OK")))
                    }
                }
                .opacity(isConnecting ? 0.5 : 1.0)
            
            // isConnectingがtrueの場合にのみProgressViewを表示
            if isConnecting {
                ZStack {
                    Color.black.opacity(0.5) // 背景を半透明の黒に
                        .edgesIgnoringSafeArea(.all) // 画面の端まで広げる
                    
                    VStack {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: .white))
                            .scaleEffect(1.5) // インジケータのサイズを調整
                        
                        Text(String(localized: "Connecting...")) // インジケータの下にテキストを表示
                            .foregroundColor(.white)
                            .padding(.top, 20) // テキストとインジケータの間隔
                    }
                    .frame(width: 150, height: 150) // VStackのサイズを設定
                    .background(Color.black.opacity(0.8)) // VStackの背景を黒に
                    .cornerRadius(20) // 角を丸くする
                }
            }
        }
        .onDisappear {
            // 設定画面を離れたあとに、接続結果で画面が遷移しないようにする。
            connectionTask?.cancel()
        }
    }

    var formView: some View {
        VStack {
            Form {
                Section(header: Text(String(localized: "SSH Server")).textCase(nil)) {
                    VStack(alignment: .leading, spacing: 6) {
                        // 入力欄に同じ名前があるため、画面上の見出しはVoiceOverの移動先に含めない。
                        Text("Host")
                            .accessibilityHidden(true)
                        TextField("Host", text: $hostname, prompt: Text("IP or domain"))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focusedField, equals: .hostname)
                            .accessibilityLabel(Text("Host"))
                        if didAttemptConnection && hostname.isEmpty {
                            validationMessage("Enter a hostname.")
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Port")
                            .accessibilityHidden(true)
                        TextField("Port", text: $port, prompt: Text(verbatim: "22"))
                            .keyboardType(.numberPad)
                            .focused($focusedField, equals: .port)
                            .accessibilityLabel(Text("Port"))
                            .onChange(of: port) {
                                let filtered = String(port.filter { "0123456789".contains($0) }.prefix(5))
                                if filtered != port { port = filtered }
                            }
                        if didAttemptConnection && validPort == nil {
                            validationMessage("Enter a port between 1 and 65535.")
                        }
                    }
                }
                Section(header: Text("Authentication").textCase(nil)) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Username")
                            .accessibilityHidden(true)
                        TextField("Username", text: $username, prompt: Text(verbatim: "admin"))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focusedField, equals: .username)
                            .accessibilityLabel(Text("Username"))
                        if didAttemptConnection && username.isEmpty {
                            validationMessage("Enter a username.")
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Password")
                            .accessibilityHidden(true)
                        passwordField
                        if didAttemptConnection && password.isEmpty {
                            validationMessage("Enter a password.")
                        }
                    }
                }
            }
            .navigationBackButton()
            .navigationBarTitle(String(localized: "SSH Setup"), displayMode: .inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    if focusedField == .port && verticalSizeClass != .compact {
                        Spacer()
                        Button("Done") { focusedField = nil }
                    }
                }
            }
            // 狭い画面では、編集中の行がナビゲーションバーに隠れないようにする。
            .toolbar(isEditingInCompactHeight ? .hidden : .visible, for: .navigationBar)
            // 文字キーボードでは標準の「完了」を使い、数字キーボードだけ閉じる操作を補う。
            .submitLabel(.done)
            .onSubmit { focusedField = nil }
            .scrollDismissesKeyboard(.interactively)
            HStack(spacing: 0) {
                connectButton
                if verticalSizeClass == .compact && focusedField == .port {
                    // 横向きでは接続とキーボードを閉じる操作を同じ行に置く。
                    Button("Done") { focusedField = nil }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .padding(.trailing)
                }
            }
        }
        .preference(key: HideBannerForEditingKey.self, value: isEditingInCompactHeight)
    }

    private func validationMessage(_ message: LocalizedStringKey) -> some View {
        Text(message)
            .font(.footnote)
            .foregroundStyle(.red)
    }

    var passwordField: some View {
        HStack {
            Group {
                if isShowingPassword {
                    TextField("Password", text: $password, prompt: Text(verbatim: ""))
                } else {
                    SecureField("Password", text: $password, prompt: Text(verbatim: ""))
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .focused($focusedField, equals: .password)
            .accessibilityLabel(Text("Password"))
            Button {
                isShowingPassword.toggle()
            } label: {
                Image(systemName: isShowingPassword ? "eye.slash" : "eye")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(isShowingPassword ? Text("Hide password") : Text("Show password"))
        }
    }

    var connectButton: some View {
        Button {
            didAttemptConnection = true
            guard !hostname.isEmpty else {
                focusedField = .hostname
                return
            }
            guard let portNumber = validPort else {
                focusedField = .port
                return
            }
            guard !username.isEmpty else {
                focusedField = .username
                return
            }
            guard !password.isEmpty else {
                focusedField = .password
                return
            }
            focusedField = nil
            connectToSSH(SSHSetupModel(hostname: hostname, port: portNumber, username: username, password: password))
        } label: {
            Text("Connect")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .padding()
    }

    // ローディング表示から認証結果の反映までを管理する。
    // 新しいホスト鍵が提示された接続は一旦失敗で終わり、ユーザーが確認した場合に新しい接続を開始する。
    private func connectToSSH(_ credentials: SSHSetupModel) {
        // 連続タップで接続を重複して開始しない。成功・失敗・キャンセルのいずれでも終了時に状態を解除する。
        guard !isConnecting else { return }
        isConnecting = true
        connectionTask = Task { @MainActor in
            defer {
                isConnecting = false
                connectionTask = nil
            }
            do {
                connection = try await SSHConnection.connect(credentials)
                isShowingTerminal = true
            } catch SSHSessionError.untrustedHost(let fingerprint) {
                guard !Task.isCancelled else { return }
                pendingHost = (credentials, fingerprint)
                showAlert = true
            } catch {
                guard !Task.isCancelled else { return }
                updateAlert(message: error.localizedDescription)
            }
        }
    }

    private func updateAlert(message: String) {
        alertMessage = message
        showAlert = true
    }

}
     
#Preview {
    SSHSetupView()
}
