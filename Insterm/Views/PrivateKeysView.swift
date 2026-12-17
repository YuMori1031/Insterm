//
//  PrivateKeysView.swift
//  Insterm
//
//  Created by Yusuke Mori on 2026/12/14.
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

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
    @State private var isGeneratingKey = false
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
            Menu("Add Private Key", systemImage: "plus") {
                Button("Generate Key", systemImage: "key") { isGeneratingKey = true }
                Button("Import Private Key", systemImage: "square.and.arrow.down") { isAddingKey = true }
            }
        }
        .onAppear(perform: reload)
        .sheet(isPresented: $isAddingKey, onDismiss: reload) { PrivateKeyEditorView() }
        .sheet(isPresented: $isGeneratingKey, onDismiss: reload) { PrivateKeyGeneratorView() }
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
        // Canvasでは空のキーチェーンを表示し、端末の秘密鍵の一覧を読み込まない。
        guard ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1" else { return }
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
    @State private var publicKey: String?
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
                if let publicKey {
                    Button("Copy Public Key", systemImage: "doc.on.doc") { UIPasteboard.general.string = publicKey }
                } else {
                    // 読み込んだ鍵の場合だけ、外部で設定された復号用パスフレーズを修正できる。
                    SecureField("Key Passphrase (Optional)", text: $passphrase)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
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
                    publicKey = key.publicKey
                    passphrase = key.passphrase
                    syncs = key.summary.syncs == true
                    originalSyncScope = syncs
                } catch { errorMessage = error.localizedDescription }
            }
            .fileImporter(isPresented: $isImporting, allowedContentTypes: [.item]) { result in
                do {
                    let url = try result.get()
                    keyData = try OpenSSHClientKey.read(from: url)
                    publicKey = nil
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
            try PrivateKeyModel(summary: summary, data: keyData, passphrase: passphrase, publicKey: publicKey).save(replacing: originalSyncScope)
            dismiss()
        } catch { errorMessage = error.localizedDescription }
    }
}

// RSAの生成は時間がかかるためフォームの描画から分離する。結果には公開鍵の操作だけを出す。
private struct PrivateKeyGeneratorView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var algorithm = SSHKeyAlgorithm.ed25519
    @State private var passphrase = ""
    @State private var syncs = false
    @State private var isGenerating = false
    @State private var publicKey: String?
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                if let publicKey {
                    Button("Copy Public Key", systemImage: "doc.on.doc") { UIPasteboard.general.string = publicKey }
                } else {
                    TextField("Key Name", text: $name)
                    Picker("Key Type", selection: $algorithm) {
                        ForEach(SSHKeyAlgorithm.allCases) { type in Text(verbatim: type.rawValue).tag(type) }
                    }
                    SecureField("Key Passphrase (Optional)", text: $passphrase)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Toggle("Sync with iCloud Keychain", isOn: $syncs)
                    if isGenerating { ProgressView() }
                    if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
                }
            }
            .disabled(isGenerating)
            .interactiveDismissDisabled(isGenerating)
            .navigationTitle("Generate Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(publicKey == nil ? "Cancel" : "Done") { dismiss() }.disabled(isGenerating)
                }
                if publicKey == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Generate", action: generate)
                            .disabled(isGenerating || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }

    private func generate() {
        let keyName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let type = algorithm
        let sync = syncs
        let password = passphrase
        isGenerating = true
        errorMessage = nil
        Task {
            defer { isGenerating = false }
            do {
                let generated = try await Task.detached(priority: .userInitiated) { try type.generate(passphrase: password) }.value
                let summary = PrivateKeyModel.Summary(name: keyName, syncs: sync)
                try PrivateKeyModel(summary: summary, data: generated.privateKey, passphrase: password,
                                    publicKey: generated.publicKey).save()
                passphrase = ""
                publicKey = generated.publicKey
            } catch { errorMessage = error.localizedDescription }
        }
    }
}

#Preview("キーチェーン（空）") {
    NavigationStack { PrivateKeysView() }
}

#Preview("SSH key generation") {
    PrivateKeyGeneratorView()
}
