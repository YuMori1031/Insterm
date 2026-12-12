//
//  HostsView.swift
//  Insterm
//
//  Created by Yusuke Mori on 2026/12/05.
//

import ActivityKit
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct HostsView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var advertising: AdvertisingConsent
    // SwiftDataが反映したローカル更新とCloudKitからの変更を同じ一覧に表示する。
    @Query(sort: \HostProfileModel.name) private var connections: [HostProfileModel]
    @State private var editingHost: HostProfileModel?
    @State private var isAddingHost = false
    @State private var connectingHostID: UUID?
    @State private var attemptID: UUID?
    @State private var connectionTask: Task<Void, Never>?
    @State private var liveActivity: Activity<SSHActivityAttributes>?
    @State private var sessions: [OpenTerminalSession] = []
    @State private var selectedSessionID: UUID?
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private var terminal: OpenTerminalSession? { sessions.first { $0.id == selectedSessionID } }
    @State private var showsTerminal = false
    @State private var searchText = ""
    @State private var opensQuickConnect = false
    @State private var detailPath = NavigationPath()
    @State private var splitVisibility = NavigationSplitViewVisibility.all
    @State private var compactColumn = NavigationSplitViewColumn.sidebar
    @State private var failedHost: HostProfileModel?
    @State private var needsCredentials = false
    @State private var verification: (host: HostProfileModel, credentials: SSHSetupModel, fingerprint: String)?
    @State private var connectionError: String?
    @State private var showsConnectionAlert = false
    @State private var pendingDeletion: HostProfileModel?
    @State private var showsDeletionError = false

    private var usesSplitNavigation: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private var filteredConnections: [HostProfileModel] {
        connections.matchingSearch(searchText) { host, query in
            [host.name, host.hostname, host.username].contains { $0.localizedStandardContains(query) }
        }
    }

    var body: some View {
        navigation
            .task(id: liveStatus) { await updateLiveActivity() }
            .onOpenURL { url in
                guard url.scheme == "insterm-session", url.host == "open", !sessions.isEmpty else { return }
                showsSessionList = true
            }
            .sheet(isPresented: $showsSessionList) {
                NavigationStack {
                    List { sessionChoices }
                        .navigationTitle("Open Sessions")
                        .toolbar { Button("Done") { showsSessionList = false } }
                }
            }
    }

    @State private var showsSessionList = false

    // 終了済みの端末は履歴を読めるよう一覧に残すが、Live Activityの接続数からは除外する。
    private var liveStatus: SSHActivityAttributes.ContentState {
        .init(count: sessions.filter { $0.endMessage == nil }.count,
              needsVerification: scenePhase != .active)
    }

    // アプリが停止している間は通信状態を更新できない。直近のセッション数を表示し、確認が必要なことを伝える。
    private func updateLiveActivity() async {
        let status = liveStatus
        if status.count == 0 || !ActivityAuthorizationInfo().areActivitiesEnabled {
            if let activity = liveActivity {
                liveActivity = nil
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        } else if let activity = liveActivity {
            await activity.update(ActivityContent(state: status, staleDate: status.needsVerification ? .now : nil))
        } else if scenePhase == .active {
            // 新しいLive Activityの開始はフォアグラウンドで行う。
            liveActivity = try? Activity.request(attributes: SSHActivityAttributes(),
                content: ActivityContent(state: status, staleDate: nil), pushType: nil)
        }
    }

    @ViewBuilder
    private var navigation: some View {
        if usesSplitNavigation {
            // ウインドウ幅が狭い場合はSwiftUIが列を折りたたむ。同じセッションを詳細列に保持する。
            NavigationSplitView(columnVisibility: $splitVisibility, preferredCompactColumn: $compactColumn) {
                hostList
            } detail: {
                splitTerminalPane
            }
            .navigationSplitViewStyle(.balanced)
            .fullScreenCover(isPresented: $opensQuickConnect, onDismiss: showNewQuickSession) {
                // クイック接続は保存済みホストの詳細列と独立させ、サイドバーの幅でターミナルを開かない。
                InstermBannerLayout(canDisplayAds: advertising.canDisplayAds) {
                    NavigationStack { SSHSetupView(showsCancel: true, onConnected: addQuickSession) }
                }
            }
            .preference(key: HideBannerKey.self, value: opensQuickConnect)
            .onChange(of: compactColumn) { previous, current in
                if previous == .detail, current == .sidebar, detailPath.isEmpty, showsTerminal {
                    showsTerminal = false
                }
            }
            .onChange(of: detailPath.count) { previous, current in
                if previous > 0, current == 0, !showsTerminal { compactColumn = .sidebar }
            }
        } else {
            NavigationStack(path: $detailPath) {
                hostList
                    .navigationDestination(for: ContentModel.Destination.self, destination: managementView)
                    .navigationDestination(isPresented: $opensQuickConnect) {
                        SSHSetupView(onConnected: addQuickSession)
                            .onDisappear(perform: showNewQuickSession)
                    }
                    .navigationDestination(isPresented: $showsTerminal) { terminalView }
            }
        }
    }

    private var splitTerminalPane: some View {
        // 詳細列は1つの履歴だけを持つ。各画面が値を積むため、標準の戻る操作で末尾の1画面だけを外す。
        NavigationStack(path: $detailPath) {
            ZStack {
                // 管理画面を開いても接続中の端末ビューは破棄しない。
                if terminal != nil {
                    terminalView
                        .opacity(showsTerminal ? 1 : 0)
                        .allowsHitTesting(showsTerminal)
                        .accessibilityHidden(!showsTerminal)
                }
                if !showsTerminal {
                    ContentUnavailableView("Hosts", systemImage: "list.bullet")
                        .navigationTitle("Hosts")
                        .navigationBarTitleDisplayMode(.inline)
                }
            }
            .navigationDestination(for: ContentModel.Destination.self, destination: managementView)
        }
    }

    private var hostList: some View {
        List {
            Section {
                if !sessions.isEmpty {
                    Menu {
                        sessionChoices
                    } label: {
                        Label("Open Sessions", systemImage: "rectangle.stack")
                            .badge(sessions.count)
                    }
                    .accessibilityIdentifier("open-sessions")
                }
                Button {
                    opensQuickConnect = true
                } label: {
                    Label("Quick Connect", systemImage: "bolt")
                }
                .accessibilityIdentifier("hosts-quick-connect")
            }
            ForEach(filteredConnections) { connection in
                hostRow(connection)
            }
            if connections.isEmpty {
                ContentUnavailableView {
                    Label("No Hosts", systemImage: "server.rack")
                } actions: {
                    Button("Add Host") { isAddingHost = true }
                        .accessibilityIdentifier("empty-add-host")
                }
                .listRowBackground(Color.clear)
            } else if filteredConnections.isEmpty {
                ContentUnavailableView.search(text: searchText)
                    .listRowBackground(Color.clear)
            }
        }
        .modifier(NavigationListTopSpacing())
        // 画面から戻ったときも検索欄を折りたたまず、一覧をスクロールせずに検索を始められるようにする。
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Search"))
        .navigationTitle("Hosts")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editingHost) { host in
            NavigationStack {
                SSHSetupView(savedConnection: host, allowsSaving: true, showsCancel: true)
            }
        }
        .onDisappear(perform: cancelConnection)
        .alert(isPresented: $showsConnectionAlert) {
            if let verification {
                Alert(
                    title: Text("Verify SSH Host"),
                    message: Text(verbatim: String(localized: "Verify this fingerprint with the server administrator before trusting the host.")
                        + "\n\n\(verification.credentials.hostname):\(verification.credentials.port)\n\(verification.fingerprint)"),
                    primaryButton: .default(Text("Trust and Connect")) {
                        self.verification = nil
                        guard verification.host.modelContext != nil, !verification.host.isDeleted,
                              verification.host.endpoint == verification.credentials.endpoint else { return }
                        KnownHostModel.trust(verification.fingerprint, for: verification.credentials)
                        startConnection(to: verification.host)
                    },
                    secondaryButton: .cancel { self.verification = nil }
                )
            } else {
                Alert(
                    title: Text("Connection Error"), message: Text(connectionError ?? ""),
                    primaryButton: .default(Text(needsCredentials ? LocalizedStringKey("Edit Host") : LocalizedStringKey("Retry"))) {
                        guard let host = failedHost, host.modelContext != nil, !host.isDeleted else { return }
                        if needsCredentials { editingHost = host }
                        else { startConnection(to: host) }
                    },
                    secondaryButton: .cancel(Text("Cancel"))
                )
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Add Host", systemImage: "plus") { isAddingHost = true }
                    .accessibilityIdentifier("hosts-add")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Keychain", systemImage: "key") { openManagement(.privateKeys) }
                    Button("Known Hosts", systemImage: "touchid") { openManagement(.knownHosts) }
                    Button("About App", systemImage: "info.circle") { openManagement(.about) }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                        .accessibilityIdentifier("hosts-management")
                }
                .accessibilityIdentifier("hosts-management")
            }
        }
        .sheet(isPresented: $isAddingHost) {
            // シート内でも、秘密鍵の選択画面へ進み、入力中のホストに戻れるようにする。
            NavigationStack {
                SSHSetupView(allowsSaving: true, showsCancel: true)
            }
        }
        .confirmationDialog("Delete Host?", isPresented: isConfirmingDeletion, titleVisibility: .visible) {
            Button("Delete", role: .destructive, action: deleteConnection)
            Button("Cancel", role: .cancel) { pendingDeletion = nil }
        } message: {
            Text("The host will also be removed from your synced devices.")
        }
        .alert("Could Not Delete Host", isPresented: $showsDeletionError) {
            Button("OK", role: .cancel) {}
        }
    }

    private func hostRow(_ connection: HostProfileModel) -> some View {
        let isConnecting = connectingHostID == connection.id
        return Button {
            if isConnecting {
                cancelConnection()
            } else {
                startConnection(to: connection)
            }
        } label: {
            HStack(spacing: 12) {
                platformIcon(for: connection)
                VStack(alignment: .leading, spacing: 3) {
                    Text(connection.name)
                    Group {
                        if isConnecting {
                            Text("Connecting...")
                                .accessibilityHidden(true)
                        } else {
                            Text(verbatim: "\(connection.username)@\(connection.hostname)")
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                if isConnecting {
                    Image(systemName: "xmark.circle.fill")
                        .accessibilityHidden(true)
                } else if terminal?.host?.id == connection.id {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("saved-ssh-connection-row")
        .accessibilityValue(isConnecting ? Text("Connecting...") : Text(""))
        .accessibilityAddTraits(terminal?.host?.id == connection.id ? .isSelected : [])
        .accessibilityHint(isConnecting ? Text("Tap again to cancel the connection.") : Text(""))
        .contextMenu {
            Button("New SSH Session", systemImage: "plus.rectangle") { startConnection(to: connection, opensNewSession: true) }
            Button("Edit", systemImage: "pencil") { editingHost = connection }
            Button("Delete", systemImage: "trash", role: .destructive) { pendingDeletion = connection }
        }
        .swipeActions(allowsFullSwipe: false) {
            Button("Delete", systemImage: "trash") {
                pendingDeletion = connection
            }
            .tint(.red)
        }
    }

    @ViewBuilder
    private var sessionChoices: some View {
        ForEach(sessions) { session in
            Button {
                showsSessionList = false
                select(session)
            } label: {
                Label(sessionLabel(session), systemImage: session.endMessage != nil ? "exclamationmark.circle" :
                        (session.id == selectedSessionID ? "checkmark" : "terminal"))
            }
        }
    }

    // 同じホストに複数接続したときも、タブと一覧で各セッションを区別できるようにする。
    private func sessionLabel(_ session: OpenTerminalSession) -> String {
        let matches = sessions.filter { $0.title == session.title }
        guard matches.count > 1, let index = matches.firstIndex(where: { $0.id == session.id }) else { return session.title }
        return "\(session.title) · \(index + 1)"
    }

    @ViewBuilder
    private var terminalView: some View {
        if let terminal {
            let visible = !usesSplitNavigation || showsTerminal
            SSHTerminalView(
                model: SSHTerminalModel(connection: terminal.connection, title: terminal.title),
                preferences: terminal.preferences,
                isVisible: visible,
                retainedSession: terminal,
                onDisconnect: { close(terminal) },
                onPreferencesChanged: { previous, current in
                    guard let host = terminal.host, host.modelContext != nil, !host.isDeleted,
                          host.endpoint == terminal.endpoint else { return }
                    current.applyChanges(since: previous, to: host)
                    try HostPersistence.save(context)
                }
            )
            .id(terminal.id)
            .safeAreaInset(edge: .top, spacing: 0) {
                if visible && sessions.count > 1 && verticalSizeClass != .compact {
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(sessions) { session in
                                Button(sessionLabel(session)) { select(session) }
                                    .buttonStyle(.bordered)
                                    .tint(session.id == selectedSessionID ? .accentColor : .secondary)
                                    .accessibilityAddTraits(session.id == selectedSessionID ? .isSelected : [])
                            }
                        }.padding(.horizontal, 12)
                    }
                    .accessibilityIdentifier("session-tabs")
                }
            }
            .toolbar {
                if visible && sessions.count > 1 && (verticalSizeClass == .compact || sessions.count > 5) {
                    ToolbarItem(placement: .topBarLeading) {
                        Menu("Open Sessions", systemImage: "rectangle.stack") { sessionChoices }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func managementView(_ destination: ContentModel.Destination) -> some View {
        switch destination {
        case .privateKeys: PrivateKeysView()
        case .knownHosts: KnownHostsView(profiles: connections)
        case .about: AppInfoView()
        default: EmptyView()
        }
    }

    private func openManagement(_ destination: ContentModel.Destination) {
        // メニューを起点に履歴を作り、iPhoneでも詳細の戻る操作を同じ経路で処理する。
        if usesSplitNavigation {
            showsTerminal = false
            compactColumn = .detail
        }
        var path = NavigationPath()
        path.append(destination)
        detailPath = path
    }

    private func presentTerminal() {
        showsTerminal = true
        detailPath = NavigationPath()
        if usesSplitNavigation { compactColumn = .detail }
    }

    private func select(_ session: OpenTerminalSession) {
        selectedSessionID = session.id
        presentTerminal()
    }

    // クイック接続のフォームを閉じてからターミナルを表示し、2つの遷移が競合するのを避ける。
    @State private var pendingQuickSession = false

    private func addQuickSession(_ connection: any SSHSession, _ endpoint: SSHConnectionEndpoint) {
        let session = OpenTerminalSession(connection: connection, endpoint: endpoint, title: endpoint.hostname)
        sessions.append(session)
        selectedSessionID = session.id
        pendingQuickSession = true
        opensQuickConnect = false
    }

    private func showNewQuickSession() {
        guard pendingQuickSession else { return }
        pendingQuickSession = false
        presentTerminal()
    }

    // 選んだ接続だけを停止する。表示中の接続を閉じた場合は、残っている最後の接続へ切り替える。
    private func close(_ session: OpenTerminalSession) {
        session.surface.stop()
        sessions.removeAll { $0.id == session.id }
        guard selectedSessionID == session.id else { return }
        if let next = sessions.last {
            select(next)
        } else {
            selectedSessionID = nil
            showsTerminal = false
            if usesSplitNavigation {
                compactColumn = .sidebar
                splitVisibility = .all
            }
        }
    }

    private func platformIcon(for host: HostProfileModel) -> some View {
        Image(systemName: host.displayIcon?.symbol ?? "network")
            .resizable()
            .scaledToFit()
            .frame(width: 20, height: 20)
            .foregroundStyle(.tint)
            .frame(width: 36, height: 36)
            .background(Color.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityHidden(true)
    }

    private func startConnection(to host: HostProfileModel, opensNewSession: Bool = false) {
        // 接続済みのセッションは複数保持する。新規の認証試行だけを1件に限定する。
        if !opensNewSession, let existing = sessions.first(where: { $0.host?.id == host.id && $0.endpoint == host.endpoint && $0.endMessage == nil }) {
            select(existing)
            return
        }
        cancelConnection()
        let id = UUID()
        attemptID = id
        connectingHostID = host.id
        let endpoint = host.endpoint
        let hostID = host.id

        connectionTask = Task { @MainActor in
            defer {
                // キャンセル済みの試行から、新しい接続中表示を消さない。
                if attemptID == id {
                    attemptID = nil
                    connectingHostID = nil
                    connectionTask = nil
                }
            }
            do {
                let credentials = try HostCredentialModel.connectionCredentials(id: hostID, endpoint: endpoint, usesTmux: host.usesTmux)
                let session: any SSHSession
                do {
                    session = try await SSHConnectionModel.connectForInterface(credentials)
                } catch SSHSessionError.untrustedHost(let fingerprint) {
                    guard attemptID == id, !Task.isCancelled, host.modelContext != nil,
                          !host.isDeleted, host.endpoint == endpoint else { return }
                    verification = (host, credentials, fingerprint)
                    showsConnectionAlert = true
                    return
                }
                guard attemptID == id, !Task.isCancelled, host.modelContext != nil,
                      !host.isDeleted, host.endpoint == endpoint else {
                    session.disconnect()
                    return
                }
                if let platform = (session as? SSHConnectionModel)?.hostPlatform,
                   host.platformName != platform.rawValue {
                    host.platformName = platform.rawValue
                    // アイコンの保存に失敗しても、認証済みのセッションは開く。
                    try? HostPersistence.save(context)
                }
                let opened = OpenTerminalSession(connection: session, endpoint: endpoint,
                    title: host.name.isEmpty ? endpoint.hostname : host.name, host: host)
                sessions.append(opened)
                select(opened)
            } catch {
                guard attemptID == id, !Task.isCancelled else { return }
                failedHost = host
                needsCredentials = error is HostCredentialModel.MissingCredential
                connectionError = error.localizedDescription
                showsConnectionAlert = true
            }
        }
    }

    private func cancelConnection() {
        attemptID = nil
        connectingHostID = nil
        connectionTask?.cancel()
        connectionTask = nil
    }

    private var isConfirmingDeletion: Binding<Bool> {
        Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } })
    }

    private func deleteConnection() {
        guard let connection = pendingDeletion else { return }
        defer { pendingDeletion = nil }
        if connectingHostID == connection.id { cancelConnection() }
        do {
            // この端末の資格情報を先に消す。SwiftDataの保存が失敗しても認証情報を改めて入力できる。
            try HostCredentialModel.remove(id: connection.id)
            context.delete(connection)
            try HostPersistence.save(context)
        } catch {
            showsDeletionError = true
        }
    }
}

// 一覧の検索では前後の空白を無視し、検索語がなければ元の並びを返す。
extension Array {
    func matchingSearch(_ text: String, where matches: (Element, String) -> Bool) -> Self {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? self : filter { matches($0, query) }
    }
}

// 広告の表示や画面遷移で本文の上端がナビゲーションバーから離れたときに、ずれた分だけ詰める。
// 計測は補正前の位置で行い、スクロール領域自体の上余白は一覧間で揃える。
struct NavigationListTopSpacing: ViewModifier {
    @State private var topOffset: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .contentMargins(.top, 16, for: .scrollContent)
            .padding(.top, topOffset)
            .background {
                NavigationBarLayoutView { offset in
                    if topOffset != offset { topOffset = offset }
                }
            }
    }
}

#Preview("ホスト") {
    if let container = try? HostPersistence.makeContainer(inMemory: true) {
        HostsView()
            .modelContainer(container)
    }
}

// ホスト登録とは別に鍵を管理する。同じ鍵を複数のホストから選べる。
struct PrivateKeysView: View {
    @Environment(\.dismiss) private var dismiss
    // ホームから開いた場合は鍵を管理し、ホストから開いた場合は同じ一覧で割り当てる。
    var onSelect: ((PrivateKeyModel.Summary?) -> Void)? = nil
    var selectedKeyID: UUID? = nil

    @State private var searchText = ""
    @State private var keys: [PrivateKeyModel.Summary] = []
    @State private var editingKey: PrivateKeyModel.Summary?
    @State private var isAddingKey = false
    @State private var deletion: PrivateKeyModel.Summary?
    @State private var errorMessage: String?
    @State private var showsError = false

    // 鍵の管理と割り当てで同じ検索を使い、鍵の内容ではなく表示名だけを対象にする。
    private var filteredKeys: [PrivateKeyModel.Summary] {
        keys.matchingSearch(searchText) { $0.name.localizedStandardContains($1) }
    }

    var body: some View {
        List {
            ForEach(filteredKeys) { key in
                Group {
                    if let onSelect {
                        Button {
                            onSelect(key)
                            dismiss()
                        } label: {
                            keyRow(key)
                        }
                        .accessibilityAddTraits(key.id == selectedKeyID ? .isSelected : [])
                    } else {
                        keyRow(key)
                            .swipeActions(allowsFullSwipe: false) {
                                // ここでは確認を開くだけなので、行は通常のスワイプ解除アニメーションで戻す。
                                Button("Delete", systemImage: "trash") { deletion = key }
                                    .tint(.red)
                            }
                    }
                }
                // 選択用と管理用のどちらでも、鍵の編集と削除は長押しメニューから操作する。
                .contextMenu {
                    Button("Edit", systemImage: "pencil") { editingKey = key }
                    Button("Delete", systemImage: "trash", role: .destructive) { deletion = key }
                }
            }
            if !keys.isEmpty && filteredKeys.isEmpty {
                ContentUnavailableView.search(text: searchText)
                    .listRowBackground(Color.clear)
            }
            if let onSelect, selectedKeyID != nil {
                Button("Remove Key Assignment") {
                    onSelect(nil)
                    dismiss()
                }
            }
        }
        .modifier(NavigationListTopSpacing())
        .overlay {
            if keys.isEmpty && selectedKeyID == nil {
                ContentUnavailableView("No Private Keys", systemImage: "key")
            }
        }
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Search"))
        .navigationTitle("Keychain")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Add Private Key", systemImage: "plus") { isAddingKey = true }
        }
        .onAppear(perform: reload)
        .sheet(isPresented: $isAddingKey, onDismiss: reload) { PrivateKeyEditorView() }
        .sheet(item: $editingKey, onDismiss: reload) { key in PrivateKeyEditorView(existing: key) }
        .confirmationDialog("Delete This Private Key from the Keychain?", isPresented: Binding(
            get: { deletion != nil }, set: { if !$0 { deletion = nil } }
        ), titleVisibility: .visible, presenting: deletion) { key in
            Button("Delete", role: .destructive) {
                do {
                    try PrivateKeyModel.remove(id: key.id)
                    reload()
                } catch {
                    show(error)
                }
            }
        } message: { key in
            if key.syncs == true {
                Text("This key will also be removed from other devices using iCloud Keychain.")
            }
            Text("Hosts using this key will need another key.")
        }
        .alert("Private Key Error", isPresented: $showsError) {
            Button("OK", role: .cancel) {}
        } message: { Text(errorMessage ?? "") }
    }

    private func keyRow(_ key: PrivateKeyModel.Summary) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "key.fill")
                .foregroundStyle(.tint)
                .frame(width: 24)
                .accessibilityHidden(true)
            Text(key.name)
            Spacer()
            if key.id == selectedKeyID {
                Image(systemName: "checkmark").accessibilityHidden(true)
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func reload() {
        do { keys = try PrivateKeyModel.list() } catch { show(error) }
    }

    private func show(_ error: Error) {
        errorMessage = error.localizedDescription
        showsError = true
    }
}

private struct PrivateKeyEditorView: View {
    @Environment(\.dismiss) private var dismiss
    var existing: PrivateKeyModel.Summary? = nil
    @State private var keyData: Data?
    @State private var name = ""
    @State private var passphrase = ""
    @State private var syncs = false
    @State private var originalSyncScope: Bool?
    @State private var isImporting = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                TextField("Key Name", text: $name)
                Button(keyData == nil ? "Choose Private Key" : "Change Private Key") { isImporting = true }
                SecureField("Key Passphrase (Optional)", text: $passphrase)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Sync with iCloud Keychain", isOn: $syncs)
                    if syncs {
                        Text("The private key and its passphrase sync together. Save any existing hosts again to sync their key assignments.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Private keys and passphrases stay on this device.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(existing == nil ? "Add Private Key" : "Edit Private Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(keyData == nil || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .task {
                guard let existing else { return }
                do {
                    guard let key = try PrivateKeyModel.read(id: existing.id) else {
                        throw HostCredentialModel.StorageError()
                    }
                    name = key.summary.name
                    keyData = key.data
                    passphrase = key.passphrase
                    syncs = key.summary.syncs == true
                    originalSyncScope = syncs
                } catch { errorMessage = error.localizedDescription }
            }
            .fileImporter(isPresented: $isImporting, allowedContentTypes: [.item]) { result in
                do {
                    let url = try result.get()
                    keyData = try OpenSSHClientKey.read(from: url)
                    if name.isEmpty { name = url.lastPathComponent }
                    // 新しい鍵に以前のパスフレーズを誤って紐付けない。
                    passphrase = ""
                    errorMessage = nil
                } catch { errorMessage = error.localizedDescription }
            }
        }
    }

    private func save() {
        guard let keyData else { return }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let summary = PrivateKeyModel.Summary(id: existing?.id ?? UUID(), name: name, syncs: syncs)
        do {
            try PrivateKeyModel(summary: summary, data: keyData, passphrase: passphrase).save(replacing: originalSyncScope)
            dismiss()
        } catch { errorMessage = error.localizedDescription }
    }
}

#Preview("秘密鍵") {
    NavigationStack { PrivateKeysView() }
}
