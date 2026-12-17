//
//  ShellSetupView.swift
//  Insterm
//
//  Created by Yusuke Mori on 2023/11/30.
//

import SwiftUI
import SwiftData
import UniformTypeIdentifiers

// 接続先と認証情報を入力し、ホスト鍵の確認と認証結果を画面に反映する。
// 認証が成功した接続を端末画面に渡す。対話シェルの開始は端末画面が担当する。
struct SSHSetupView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var savedConnection: HostProfileModel?
    private let allowsSaving: Bool
    private let showsCancel: Bool
    @State private var connectionName = ""
    @State private var platformOverride: HostIcon?
    @State private var rememberCredential = false
    @State private var syncPassword = false
    @State private var didLoadSavedCredential = false
    @State private var profileError: String?

    @State private var formTopOffset: CGFloat = 0
    @State private var usesTmux = false
    @State private var automaticallyRecordsLog = false
    @State private var method: HostConnectionMethod = .ssh
    @State private var hostname: String = ""
    @State private var port: String = "22"
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var authenticationMethod: SSHAuthenticationMethod = .password
    // 読み込んだ鍵は設定画面のメモリに保持する。保存を選んだ場合だけデータを端末内のKeychainへ移す。
    @State private var importedKey: (name: String, data: Data)?
    @State private var keyPassphrase = ""
    @State private var selectedKeyName: String?
    @State private var selectedKeyID: UUID?
    @State private var legacyKeyName: String?
    @State private var isImportingKey = false
    @State private var keyImportError: String?

    @State private var connection: (any SSHSession)?
    @State private var isShowingTerminal = false
    @State private var fileSession: SFTPFilesView.Session?
    @State private var isShowingPassword: Bool = false
    @State private var showAlert = false
    @State private var pendingTelnet: SSHSetupModel?
    @State private var alertMessage = ""
    // 進行中の試行を識別する。キャンセル直後に再試行しても、古い結果を区別できる。
    @State private var connectionAttemptID: UUID?
    @State private var connectionTask: Task<Void, Never>?
    // 初回接続の確認ダイアログに使う状態。指紋と一緒に元の入力を保持し、承認後の再接続に使う。
    @State private var pendingHost: (credentials: SSHSetupModel, fingerprint: String)?
    
    private enum Field: Hashable {
        case connectionName, hostname, port, username, password, passphrase
    }
    
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @FocusState private var focusedField: Field?
    // 最初の接続操作までは入力を促すエラーを出さず、その後は各欄の修正に合わせて更新する。
    @State private var didAttemptConnection = false

    private var onConnected: (((any SSHSession), SSHConnectionEndpoint, Bool) -> Void)?

    init(savedConnection: HostProfileModel? = nil, allowsSaving: Bool = false, showsCancel: Bool = false,
         onConnected: (((any SSHSession), SSHConnectionEndpoint, Bool) -> Void)? = nil) {
        self.onConnected = onConnected
        self.allowsSaving = allowsSaving
        self.showsCancel = showsCancel
        _savedConnection = State(initialValue: savedConnection)
        if let savedConnection {
            _method = State(initialValue: savedConnection.endpoint.method)
            _usesTmux = State(initialValue: savedConnection.usesTmux)
            _automaticallyRecordsLog = State(initialValue: savedConnection.automaticallyRecordsLog ?? false)
            _hostname = State(initialValue: savedConnection.hostname)
            _port = State(initialValue: String(savedConnection.port))
            _username = State(initialValue: savedConnection.username)
            _authenticationMethod = State(initialValue: savedConnection.endpoint.authenticationMethod)
            _connectionName = State(initialValue: savedConnection.name)
            _platformOverride = State(initialValue: savedConnection.selectedIcon)
        }
    }

    private var navigationTitle: String {
        if allowsSaving {
            return savedConnection == nil ? String(localized: "Add Host") : String(localized: "Edit Host")
        }
        return String(localized: "Quick Connect")
    }

    private var validPort: Int? { port.isEmpty ? method.port : SSHConnectionEndpoint.validatedPort(port) }

    private var endpoint: SSHConnectionEndpoint? {
        guard let validPort else { return nil }
        let usesLoginForm = method != .telnet
        let value = SSHConnectionEndpoint(hostname: hostname, port: validPort, username: username,
                                          authenticationMethod: usesLoginForm ? authenticationMethod : .password, method: method)
        return value.hostname.isEmpty || (usesLoginForm && value.username.isEmpty) ? nil : value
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
                    let model = SSHTerminalModel(connection: sshConnection, title: hostname)
                    SSHTerminalView(model: model)
                        // 端末画面から戻ったときに接続を閉じ、次の接続に備える。
                        .onDisappear {
                            sshConnection.disconnect()
                            connection = nil
                        }
                }
            })
            .alert("Connect Using Telnet?", isPresented: Binding(
                get: { pendingTelnet != nil }, set: { if !$0 { pendingTelnet = nil } }
            ), presenting: pendingTelnet) { settings in
                Button("Connect") {
                    pendingTelnet = nil
                    connectToHost(settings)
                }
                Button("Cancel", role: .cancel) { pendingTelnet = nil }
            } message: { _ in
                Text("Telnet does not encrypt your connection.")
            }
            .sheet(item: $fileSession) { files in
                NavigationStack { SFTPFilesView(session: files) }
            }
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
                            KnownHostModel.trust(pendingHost.fingerprint, for: pendingHost.credentials)
                            self.pendingHost = nil
                            connectToHost(pendingHost.credentials)
                        },
                        secondaryButton: .cancel {
                            self.pendingHost = nil
                        }
                    )
                } else {
                    Alert(title: Text("Connection Error"), message: Text(alertMessage), dismissButton: .default(Text("OK")))
                }
            }
            .onAppear(perform: prepareSavedCredential)
            .alert("Could Not Update Host", isPresented: Binding(
                get: { profileError != nil }, set: { if !$0 { profileError = nil } }
            )) {
                Button("OK", role: .cancel) { profileError = nil }
            } message: {
                Text(profileError ?? "")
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
        if allowsSaving {
            // 保存経路のテストでは、実際のKeychain読み出しを通るよう一時鍵を固定のテストIDで登録する。
            let testKeyID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 62))
            let key = PrivateKeyModel(summary: .init(id: testKeyID, name: "Simulator fixture"),
                                      data: fixture.key, passphrase: fixture.passphrase)
            do {
                try key.save()
                selectedKeyID = key.summary.id
                selectedKeyName = key.summary.name
            } catch {
                profileError = error.localizedDescription
            }
        } else {
            importedKey = ("Simulator fixture", fixture.key)
            keyPassphrase = fixture.passphrase
        }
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
                if allowsSaving {
                    Section(header: keyboardDismissLabel("Display Settings")) {
                        TextField("Host Name", text: $connectionName)
                            .accessibilityIdentifier("host-display-name")
                            .focused($focusedField, equals: .connectionName)
                        // 一般的なSSH識別文字列しか返さない機器でも、利用者がアイコンを指定できる。
                        Picker("Host Icon", selection: $platformOverride) {
                            Text("Detect Automatically").tag(nil as HostIcon?)
                            ForEach(HostIcon.allCases, id: \.self) { icon in
                                Text(icon.displayName).tag(Optional(icon))
                            }
                        }
                    }
                }
                connectionFields
                if allowsSaving && method == .ssh {
                    Section {
                        Toggle("Resume work with tmux", isOn: $usesTmux)
                    } footer: {
                        Text("Requires tmux on the host. If it is unavailable, a regular shell opens.")
                    }
                }
                if allowsSaving {
                    Section {
                        Toggle("Record Terminal Log Automatically", isOn: $automaticallyRecordsLog)
                    } footer: {
                        Text("Logs are stored on this device. Server output can include sensitive text, including echoed input.")
                    }
                }
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        keyboardDismissLabel("Username")
                            .accessibilityHidden(true)
                        TextField("Username", text: $username, prompt: Text(verbatim: "admin"))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focusedField, equals: .username)
                            .accessibilityLabel(Text("Username"))
                        if method == .ssh && didAttemptConnection && username.isEmpty {
                            validationMessage("Enter a username.")
                        }
                    }
                    if method == .ssh {
                        Picker("Authentication Method", selection: $authenticationMethod) {
                            Text("Password").tag(SSHAuthenticationMethod.password)
                            Text("Public Key").tag(SSHAuthenticationMethod.publicKey)
                        }
                        .onChange(of: authenticationMethod) {
                            // 方式変更で隠れたパスワード欄に、キーボードのフォーカスを残さない。
                            focusedField = nil
                        }
                    }
                    if method == .telnet || authenticationMethod == .password {
                        VStack(alignment: .leading, spacing: 6) {
                            keyboardDismissLabel("Password")
                                .accessibilityHidden(true)
                            passwordField
                            if didAttemptConnection && password.isEmpty && !rememberCredential && (method == .ssh || !username.isEmpty) {
                                validationMessage("Enter a password.")
                            }
                        }
                        if allowsSaving {
                            VStack(alignment: .leading, spacing: 4) {
                                if method == .telnet {
                                    Toggle("Save Password and Log In Automatically", isOn: $rememberCredential)
                                    Text("Telnet sends your password without encryption.")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Toggle("Save Password", isOn: $rememberCredential)
                                }
                                if method == .ssh && (!rememberCredential || !syncPassword) {
                                    Text("Saved on this device.")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            if method == .ssh && rememberCredential {
                                VStack(alignment: .leading, spacing: 4) {
                                    Toggle("Sync with iCloud Keychain", isOn: $syncPassword)
                                    Text("Available on devices using the same Apple Account and iCloud Keychain.")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    } else if allowsSaving {
                        // 管理画面と同じ一覧を開く。選択時だけホストの下書きを更新し、
                        // 一覧から戻るだけなら入力値や既存の鍵の割り当てを保持する。
                        NavigationLink {
                            PrivateKeysView(onSelect: { key in
                                selectedKeyID = key?.id
                                selectedKeyName = key?.name
                            }, selectedKeyID: selectedKeyID)
                        } label: {
                            LabeledContent("Private Key") {
                                Text(selectedKeyName ?? legacyKeyName ?? String(localized: "Select Private Key"))
                            }
                        }
                        .accessibilityIdentifier("host-private-key-selection")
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
                        } else if didAttemptConnection && importedKey == nil && !rememberCredential {
                            validationMessage("Choose a private key to connect.")
                        }
                    }
                } header: {
                    keyboardDismissLabel("Authentication")
                } footer: {
                    if method == .telnet && !allowsSaving {
                        Text("Telnet does not encrypt your connection.")
                    }
                }
                if !allowsSaving && connectionAttemptID == nil {
                    // 接続操作もフォームの一部にして、入力欄の直後まで一緒にスクロールする。
                    connectButton
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            // 戻る際に広告枠が再表示されても、フォームの上端をナビゲーションバーの下端に揃える。
            .padding(.top, isEditingInCompactHeight ? 0 : formTopOffset)
            // 試行中の接続先と認証情報を保持する。キャンセルはフォーム外から操作できる。
            .disabled(connectionAttemptID != nil)
            .navigationBarTitle(Text(verbatim: navigationTitle), displayMode: .inline)
            .toolbar {
                if showsCancel {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
                if allowsSaving {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Save", action: saveConnection)
                            .accessibilityIdentifier("host-save")
                            .disabled(endpoint == nil || connectionAttemptID != nil)
                    }
                }
            }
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

    // クイック接続と登録・編集は、同じホスト名・ポートの入力欄を使う。
    private var connectionFields: some View {
        Section(header: keyboardDismissLabel("Connection Details").accessibilityIdentifier("connection-details-heading")) {
            Picker("Connection Method", selection: $method) {
                ForEach(HostConnectionMethod.allCases, id: \.self) { method in
                    Text(verbatim: method.rawValue).tag(method)
                }
            }
            .accessibilityIdentifier("connection-method")
            .onChange(of: method) { previous, current in
                // 明示的に変更された非標準ポートはそのまま残す。
                if port.isEmpty || port == String(previous.port) { port = String(current.port) }
                // SSHでの保存許可をTelnetの平文送信の許可として引き継がない。
                password = ""
                rememberCredential = false
                syncPassword = false
                focusedField = nil
            }
            VStack(alignment: .leading, spacing: 6) {
                // 入力欄に同じ名前があるため、画面上の見出しはVoiceOverの移動先に含めない。
                keyboardDismissLabel("Host")
                    .accessibilityHidden(true)
                TextField("Host", text: $hostname, prompt: Text("IP or domain"))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .hostname)
                    .accessibilityLabel(Text("Host"))
                    .accessibilityIdentifier("connection-host-field")
                if didAttemptConnection && hostname.isEmpty {
                    validationMessage("Enter a hostname.")
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                keyboardDismissLabel("Port")
                    .accessibilityHidden(true)
                TextField("Port", text: $port, prompt: Text(verbatim: String(method.port)))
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
        .padding(.trailing, 44)
        // 44ptの操作範囲を重ねて確保し、ボタンの高さが入力欄を押し広げないようにする。
        .overlay(alignment: .trailing) {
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
        HStack {
            Button("Connect") { startConnection() }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("quick-connect-submit")

            if method == .ssh {
                Menu {
                    Button("Open Files (SFTP)", systemImage: "folder") {
                        startConnection(opensFiles: true)
                    }
                    .accessibilityIdentifier("quick-connect-open-sftp")
                } label: {
                    Label("Connection Actions", systemImage: "ellipsis.circle")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("quick-connect-actions")
            }
        }
        .controlSize(.large)
        .frame(maxWidth: .infinity)
    }

    private func startConnection(opensFiles: Bool = false) {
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
        if method == .telnet, let endpoint {
            // クイック接続の入力は今回の認証だけに使い、保存済みホストやKeychainには書き込まない。
            if !username.isEmpty && password.isEmpty {
                focusedField = .password
                return
            }
            if !password.isEmpty && !TelnetLoginModel.canSubmit(username: username, password: password) {
                alertMessage = String(localized: "Telnet credentials cannot contain control characters.")
                showAlert = true
                return
            }
            focusedField = nil
            pendingTelnet = SSHSetupModel(hostname: endpoint.hostname, port: portNumber,
                                          username: endpoint.username, authentication: .password(password), method: .telnet)
            return
        }
        guard !username.isEmpty else {
            focusedField = .username
            return
        }
        guard let endpoint else {
            focusedField = .hostname
            return
        }
        // クイック接続では、その場で入力した認証情報だけを使う。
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
        connectToHost(SSHSetupModel(hostname: endpoint.hostname, port: portNumber,
                                   username: endpoint.username, authentication: authentication, method: endpoint.method,
                                   opensFiles: opensFiles))
    }

    private func prepareSavedCredential() {
        do {
            if !didLoadSavedCredential {
                didLoadSavedCredential = true
                if let profile = savedConnection {
                    let stored = try HostCredentialModel.entry(id: profile.id, endpoint: profile.endpoint)
                    let credential = stored?.credential
                    syncPassword = stored?.syncs == true && credential?.password != nil
                    rememberCredential = credential?.password != nil
                    selectedKeyID = credential?.privateKeyID
                    legacyKeyName = credential?.privateKeyName
                }
            }
            // 鍵一覧で登録名を変更して戻った場合は、ホストの下書きを読み直さず名前だけ更新する。
            if let selectedKeyID {
                selectedKeyName = try PrivateKeyModel.list().first { $0.id == selectedKeyID }?.name
                    ?? String(localized: "Unavailable Private Key")
            }
        } catch {
            profileError = error.localizedDescription
        }
    }

    private func saveConnection() {
        guard let endpoint else { return }
        if endpoint.method == .telnet && rememberCredential && endpoint.username.isEmpty {
            profileError = String(localized: "Enter a username.")
            return
        }
        focusedField = nil
        let label = connectionName.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile = savedConnection ?? HostProfileModel(endpoint: endpoint)
        if savedConnection != nil && (profile.modelContext == nil || profile.isDeleted) {
            profileError = String(localized: "This host was deleted on another device.")
            return
        }

        do {
            let previous = try HostCredentialModel.entry(id: profile.id, endpoint: profile.endpoint)
            let previousCredential = previous?.credential
            let credential: HostCredential?
            var syncs = false
            switch endpoint.authenticationMethod {
            case .password where rememberCredential:
                let previousPassword = previousCredential.flatMap { $0.matches(endpoint) ? $0.password : nil }
                guard let value = password.isEmpty ? previousPassword : password else {
                    profileError = String(localized: "Enter a password.")
                    return
                }
                if endpoint.method == .telnet && !TelnetLoginModel.canSubmit(username: endpoint.username, password: value) {
                    profileError = String(localized: "Telnet credentials cannot contain control characters.")
                    return
                }
                credential = HostCredential(endpoint: endpoint, password: value)
                syncs = endpoint.method == .ssh && syncPassword
            case .publicKey:
                if let selectedKeyID {
                    guard let key = try PrivateKeyModel.read(id: selectedKeyID) else {
                        profileError = String(localized: "No private key is available on this device. Select one in Edit Host.")
                        return
                    }
                    credential = HostCredential(endpoint: endpoint, privateKeyID: selectedKeyID)
                    // ホストから鍵を参照する情報も、同期を許可した鍵に限って別端末に渡す。
                    syncs = key.summary.syncs == true
                } else {
                    credential = previousCredential.flatMap {
                        $0.matches(endpoint) && $0.privateKey != nil ? $0 : nil
                    }
                }
            default:
                credential = nil
            }

            profile.name = label.isEmpty ? endpoint.hostname : label
            profile.updateEndpoint(endpoint)
            profile.usesTmux = usesTmux
            profile.automaticallyRecordsLog = automaticallyRecordsLog
            profile.platformOverrideName = platformOverride?.rawValue
            if savedConnection == nil { context.insert(profile) }
            try HostPersistence.save(context)
            // SwiftDataとKeychainは別々に完了する。プロフィール保存後にKeychainだけが失敗した場合は、
            // 同じIDで再試行できるようにし、旧接続先の資格情報は照合で引き続きブロックする。
            savedConnection = profile
            if let credential {
                try HostCredentialModel.save(credential, id: profile.id, syncs: syncs, replacing: previous?.syncs)
            } else if let previous {
                try HostCredentialModel.remove(id: profile.id, syncs: previous.syncs)
            }
            dismiss()
        } catch {
            profileError = error.localizedDescription
        }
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
    private func connectToHost(_ credentials: SSHSetupModel) {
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
                let result = try await SSHConnectionModel.connectForInterface(credentials)
                guard !Task.isCancelled, connectionAttemptID == attemptID else {
                    // キャンセルと接続成功が前後した場合は、端末を開かず成功した接続を閉じる。
                    result.disconnect()
                    return
                }
                if let onConnected {
                    onConnected(result, credentials.endpoint, credentials.opensFiles)
                } else if credentials.opensFiles, let result = result as? SSHConnectionModel {
                    fileSession = .init(name: credentials.hostname, connection: result)
                } else {
                    connection = result
                    isShowingTerminal = true
                }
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
     
#if DEBUG
#Preview("クイック接続") {
    NavigationStack { SSHSetupView(showsCancel: true, onConnected: { _, _, _ in }) }
}

#Preview("ホストを追加") {
    if let container = try? HostPersistence.makeContainer(inMemory: true) {
        NavigationStack { SSHSetupView(allowsSaving: true, showsCancel: true) }
            .modelContainer(container)
    }
}
#endif
