//
//  SSHSetupView.swift
//  Insterm
//
//  Created by Yusuke Mori on 2023/11/30.
//

import SwiftUI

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
    @State private var pendingHost: (credentials: SSHSetupModel, fingerprint: String)?
    
    private enum Field: Hashable {
        case hostname, port, username, password
    }
    
    @FocusState private var focusedField: Field?
    
    var body: some View {
        ZStack {
            formView
                .navigationDestination(isPresented: $isShowingTerminal, destination: {
                    if let sshConnection = connection {
                        let model = SSHTerminalModel(connection: sshConnection, hostname: hostname)
                        SSHTerminalView(model: model)
                            .onDisappear {
                                sshConnection.disconnect()
                                connection = nil
                            }
                    }
                })
                .alert(isPresented: $showAlert) {
                    if let pendingHost {
                        Alert(
                            title: Text("Verify SSH Host"),
                            message: Text(verbatim: String(localized: "Verify this fingerprint with the server administrator before trusting the host.")
                                + "\n\n\(pendingHost.credentials.hostname):\(pendingHost.credentials.port)\n\(pendingHost.fingerprint)"),
                            primaryButton: .default(Text("Trust and Connect")) {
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
            connectionTask?.cancel()
        }
    }

    var formView: some View {
        VStack {
            AdmobBannerView()
            Form {
                Section(header: Text(String(localized: "SSH Server")).textCase(nil)) {
                    HStack {
                        Text(String(localized: "Host"))
                            .frame(width: 80, alignment: .leading)
                        TextField(String(localized: "IP or domain"), text: $hostname)
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.leading)
                            .autocapitalization(.none)
                            .padding()
                            .focused($focusedField, equals: .hostname)
                    }
                    HStack {
                        Text(String(localized: "Port"))
                            .frame(width: 80, alignment: .leading)
                        TextField(String("22"), text: $port)
                            .keyboardType(.numberPad)
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.leading)
                            .padding()
                            .focused($focusedField, equals: .port)
                            .onChange(of: port) {
                                // 数字のみかつ5桁以内の文字列に制限
                                let filtered = port.filter { "0123456789".contains($0) }
                                if filtered != port || filtered.count > 5 {
                                    port = String(filtered.prefix(5))
                                }
                            }
                    }
                }
                Section(header: Text(String(localized: "Authentication")).textCase(nil)) {
                    HStack {
                        Text(String(localized: "Username"))
                        .frame(width: 80, alignment: .leading)
                        TextField(String("admin"), text: $username)
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.leading)
                            .autocapitalization(.none)
                            .padding()
                            .focused($focusedField, equals: .username)
                    }
                    HStack {
                        Text(String(localized: "Password"))
                        .frame(width: 80, alignment: .leading)
                        passwordField
                    }
                }
            }
            .navigationBackButton()
            .navigationBarTitle(String(localized: "SSH Setup"), displayMode: .inline)
            .toolbar {
                ToolbarItem(placement: .keyboard) {
                    HStack {
                        Spacer()
                        Button(String(localized: "Done")) {
                            focusedField = nil
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            connectButton
        }
    }

    var passwordField: some View {
        Group {
            if isShowingPassword {
                TextField(String(""), text: $password)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.leading)
                    .autocapitalization(.none)
                    .padding()
                    .focused($focusedField, equals: .password)
            } else {
                SecureField(String(""), text: $password)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.leading)
                    .autocapitalization(.none)
                    .padding()
                    .focused($focusedField, equals: .password)
            }
            Button(action: { isShowingPassword.toggle() }, label: {
                Image(systemName: isShowingPassword ? "eye" : "eye.slash")
            })
            .buttonStyle(.plain)
            .foregroundColor(.blue)
        }
    }

    var connectButton: some View {
        Button(String(localized: "Connect")) {
            focusedField = nil
            if isValidInput() {
                let portNumber = port.isEmpty ? 22 : Int(port)
                guard let portNumber, (1...65535).contains(portNumber) else {
                    updateAlert(message: SSHSessionError.invalidPort.localizedDescription)
                    return
                }
                connectToSSH(SSHSetupModel(hostname: hostname, port: portNumber, username: username, password: password))
            } else {
                alertMessage = String(localized: "Hostname, Username and Password are required.")
                showAlert = true
            }
        }
        .font(.system(size: 24, weight: .bold, design: .default))
        .padding()
        .frame(minWidth: 0, maxWidth: .infinity)
        .background(Color.blue)
        .cornerRadius(9)
        .foregroundColor(Color.white)
        .padding()
    }
    
    private func connectToSSH(_ credentials: SSHSetupModel) {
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

    func isValidInput() -> Bool {
        !hostname.isEmpty && !username.isEmpty && !password.isEmpty
    }
}
     
#Preview {
    SSHSetupView()
}
