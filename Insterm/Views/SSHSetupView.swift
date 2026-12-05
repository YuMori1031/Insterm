//
//  SSHSetupView.swift
//  Insterm
//
//  Created by Yusuke Mori on 2023/11/30.
//

import SwiftUI
import UniformTypeIdentifiers

// 接続先と認証情報を入力し、ホスト鍵の確認と認証結果を画面に反映する。
// 認証が成功した接続を端末画面に渡す。対話シェルの開始は端末画面が担当する。
struct SSHSetupView: View {
    @State private var formTopOffset: CGFloat = 0
    @State private var hostname: String = ""
    @State private var port: String = "22"
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var authenticationMethod: AuthenticationMethod = .password
    // 鍵は設定画面のメモリに保持する。読み込んだ秘密鍵のURLや内容は設定に書き込まない。
    @State private var importedKey: (name: String, data: Data)?
    @State private var keyPassphrase = ""
    @State private var isImportingKey = false
    @State private var keyImportError: String?

    private enum AuthenticationMethod: Hashable {
        case password, publicKey
    }
    @State private var connection: (any SSHSession)?
    @State private var isShowingTerminal = false
    @State private var isShowingPassword: Bool = false
    @State private var showAlert = false
    @State private var alertMessage = ""
    // 進行中の試行を識別する。キャンセル直後に再試行しても、古い結果を区別できる。
    @State private var connectionAttemptID: UUID?
    @State private var connectionTask: Task<Void, Never>?
    // 初回接続の確認ダイアログに使う状態。指紋と一緒に元の入力を保持し、承認後の再接続に使う。
    @State private var pendingHost: (credentials: SSHSetupModel, fingerprint: String)?
    
    private enum Field: Hashable {
        case hostname, port, username, password, passphrase
    }
    
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @FocusState private var focusedField: Field?
    // 最初の接続操作までは入力を促すエラーを出さず、その後は各欄の修正に合わせて更新する。
    @State private var didAttemptConnection = false

    // 空欄の場合はSSHの既定ポートを使う。入力がある場合は接続可能な範囲を確認する。
    private var validPort: Int? {
        if port.isEmpty { return 22 }
        guard let number = Int(port), (1...65535).contains(number) else { return nil }
        return number
    }

    // 横向きなど高さが限られる場合だけ、入力中に広告枠とナビゲーションバーの領域を空ける。
    private var isEditingInCompactHeight: Bool {
        verticalSizeClass == .compact && focusedField != nil
    }
    
    var body: some View {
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
            #if DEBUG && targetEnvironment(simulator)
            .onAppear(perform: loadSimulatorTerminalFixture)
            #endif
            .onDisappear {
                // 画面を離れた接続試行から、遅れて画面遷移やエラーが発生しないようにする。
                cancelConnection()
            }
    }

    #if DEBUG && targetEnvironment(simulator)
    private func loadSimulatorTerminalFixture() {
        // シミュレータ用の使い捨て鍵をファイル選択の代わりに渡す。接続・ホスト鍵確認・認証は通常の画面を通す。
        struct Fixture: Decodable {
            let port: Int
            let username: String
            let key: Data
            let passphrase: String
        }

        guard ProcessInfo.processInfo.arguments.contains("-seed-native-terminal-simulator-fixture"),
              hostname.isEmpty,
              let json = ProcessInfo.processInfo.environment["INSTERM_SSH_TEST_FIXTURE"],
              let fixture = try? JSONDecoder().decode(Fixture.self, from: Data(json.utf8)) else { return }
        hostname = "127.0.0.1"
        port = String(fixture.port)
        username = fixture.username
        authenticationMethod = .publicKey
        importedKey = ("Simulator fixture", fixture.key)
        keyPassphrase = fixture.passphrase
        // テストランナーとは別プロセスなので、同じアプリのローカルペーストボードに検証文字列を置く。
        // 通常の貼り付けボタンとSSH送信はテスト時も差し替えない。
        if let pasteSample = ProcessInfo.processInfo.environment["INSTERM_TERMINAL_PASTE_SAMPLE"] {
            UIPasteboard.general.setItems([["public.utf8-plain-text": pasteSample]], options: [.localOnly: true])
        }
    }
    #endif

    var formView: some View {
        VStack {
            Form {
                Section(header: keyboardDismissLabel("SSH Server")) {
                    VStack(alignment: .leading, spacing: 6) {
                        // 入力欄に同じ名前があるため、画面上の見出しはVoiceOverの移動先に含めない。
                        keyboardDismissLabel("Host")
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
                        keyboardDismissLabel("Port")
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
                Section(header: keyboardDismissLabel("Authentication")) {
                    VStack(alignment: .leading, spacing: 6) {
                        keyboardDismissLabel("Username")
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
                    Picker("Authentication Method", selection: $authenticationMethod) {
                        Text("Password").tag(AuthenticationMethod.password)
                        Text("Public Key").tag(AuthenticationMethod.publicKey)
                    }
                    .onChange(of: authenticationMethod) {
                        // 方式変更で隠れたパスワード欄に、キーボードのフォーカスを残さない。
                        focusedField = nil
                    }
                    if authenticationMethod == .password {
                        VStack(alignment: .leading, spacing: 6) {
                            keyboardDismissLabel("Password")
                                .accessibilityHidden(true)
                            passwordField
                            if didAttemptConnection && password.isEmpty {
                                validationMessage("Enter a password.")
                            }
                        }
                    } else {
                        Button {
                            focusedField = nil
                            isImportingKey = true
                        } label: {
                            Text(importedKey == nil ? "Choose Private Key" : "Change Private Key")
                        }
                        if let importedKey {
                            Text(importedKey.name)
                            SecureField("Key Passphrase (Optional)", text: $keyPassphrase)
                                .focused($focusedField, equals: .passphrase)
                                .submitLabel(.done)
                        }
                        if let keyImportError {
                            Text(keyImportError).font(.footnote).foregroundStyle(.red)
                        } else if didAttemptConnection && importedKey == nil {
                            validationMessage("Choose a private key to connect.")
                        }
                    }
                }
            }
            // 戻る際に広告枠が再表示されても、フォームの上端をナビゲーションバーの下端に揃える。
            // 接続ボタンはフォームの外に置いたままにして、下端の位置は補正の影響を受けない。
            .padding(.top, isEditingInCompactHeight ? 0 : formTopOffset)
            // 試行中の接続先と認証情報を保持する。キャンセルはフォーム外から操作できる。
            .disabled(connectionAttemptID != nil)
            .navigationBarTitle(String(localized: "SSH Setup"), displayMode: .inline)
            // フォームの背景が見えている場所でも閉じられるようにする。入力欄やボタンのタップは各コントロールへ渡す。
            .scrollContentBackground(.hidden)
            .background {
                Color(uiColor: .systemGroupedBackground)
                    .onTapGesture { focusedField = nil }
                    .accessibilityHidden(true)
            }
            // 狭い画面では、編集中の行がナビゲーションバーに隠れないようにする。
            .toolbar(isEditingInCompactHeight ? .hidden : .visible, for: .navigationBar)
            // Returnのあるキーボードでは標準の確定操作でも入力を終了する。
            .submitLabel(.done)
            .onSubmit { focusedField = nil }
            .scrollDismissesKeyboard(.interactively)
            if connectionAttemptID != nil {
                // 文字の拡大や狭いウインドウで横並びが収まらない場合は縦に並べる。
                ViewThatFits(in: .horizontal) {
                    HStack {
                        connectionProgress
                        Spacer()
                        cancelButton
                    }
                    VStack(alignment: .leading) {
                        connectionProgress
                        cancelButton
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            } else {
                connectButton
            }
        }
        .background {
            NavigationBarLayoutView { offset in
                if formTopOffset != offset { formTopOffset = offset }
            }
        }
        .fileImporter(isPresented: $isImportingKey, allowedContentTypes: [.item]) { result in
            do {
                let url = try result.get()
                let data = try OpenSSHClientKey.read(from: url)
                importedKey = (url.lastPathComponent, data)
                // 鍵の差し替え後に、前の鍵のパスフレーズを新しい鍵へ使わないよう入力を消す。
                keyPassphrase = ""
                keyImportError = nil
            } catch {
                keyImportError = error.localizedDescription
            }
        }
        .preference(key: HideBannerKey.self, value: isEditingInCompactHeight)
    }

    // 見出しや欄のラベルでフォーカスを解除する。横向きでフォーム上端が画面外でも、入力欄の近くから閉じられる。
    private func keyboardDismissLabel(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .textCase(nil)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { focusedField = nil }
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
                    TextField("Password", text: $password, prompt: Text(verbatim: "password"))
                } else {
                    SecureField("Password", text: $password, prompt: Text(verbatim: "password"))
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
            // 入力に問題があれば通信を始めず、フォームの先頭から最初の修正対象にフォーカスする。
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
            // 選択中の認証情報を確定させる。初回のホスト鍵承認後も同じ値で再接続する。
            let authentication: SSHSetupModel.Authentication
            switch authenticationMethod {
            case .password:
                guard !password.isEmpty else {
                    focusedField = .password
                    return
                }
                authentication = .password(password)
            case .publicKey:
                guard let importedKey else { return }
                authentication = .fileKey(importedKey.data, passphrase: keyPassphrase)
            }
            focusedField = nil
            connectToSSH(SSHSetupModel(hostname: hostname, port: portNumber, username: username,
                                       authentication: authentication))
        } label: {
            Text("Connect")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .padding()
    }

    // 認証完了までの割合は分からないため、進行中であることだけを表示する。
    private var connectionProgress: some View {
        ProgressView("Connecting...")
            .fixedSize(horizontal: true, vertical: false)
    }

    private var cancelButton: some View {
        Button("Cancel Connection", role: .cancel, action: cancelConnection)
            .buttonStyle(.bordered)
            .controlSize(.large)
    }

    // 新しいホスト鍵は確認後に別の試行で接続する。
    private func connectToSSH(_ credentials: SSHSetupModel) {
        guard connectionAttemptID == nil else { return }
        let attemptID = UUID()
        connectionAttemptID = attemptID

        connectionTask = Task { @MainActor in
            defer {
                // 取り消した試行の終了処理で、再試行の進捗表示を消さない。
                if connectionAttemptID == attemptID {
                    connectionAttemptID = nil
                    connectionTask = nil
                }
            }
            do {
                let result: any SSHSession
                #if DEBUG
                // キャンバスから接続操作を試す場合は、入力検証を通過しても実ネットワークへ接続しない。
                if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" {
                    result = TerminalPreviewSession()
                } else {
                    result = try await SSHConnectionModel.connect(credentials)
                }
                #else
                result = try await SSHConnectionModel.connect(credentials)
                #endif
                guard !Task.isCancelled, connectionAttemptID == attemptID else {
                    // キャンセルと接続成功が前後した場合は、端末を開かず成功した接続を閉じる。
                    result.disconnect()
                    return
                }
                connection = result
                isShowingTerminal = true
            } catch SSHSessionError.untrustedHost(let fingerprint) {
                guard !Task.isCancelled, connectionAttemptID == attemptID else { return }
                pendingHost = (credentials, fingerprint)
                showAlert = true
            } catch {
                guard !Task.isCancelled, connectionAttemptID == attemptID else { return }
                updateAlert(message: error.localizedDescription)
            }
        }
    }

    private func cancelConnection() {
        // 先に試行を無効化して入力へ戻す。TCP接続待ちなどで通信側の終了が遅れても、古い結果は表示しない。
        connectionAttemptID = nil
        connectionTask?.cancel()
        connectionTask = nil
    }

    private func updateAlert(message: String) {
        alertMessage = message
        showAlert = true
    }

}
     
#Preview("SSH設定") {
    NavigationStack { SSHSetupView() }
}
