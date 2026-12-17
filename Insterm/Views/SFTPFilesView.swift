//
//  SFTPFilesView.swift
//  Insterm
//
//  Created by Yusuke Mori on 2026/12/13.
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

// ファイル画面を閉じるまで同じSFTP接続を使う。ダウンロードは一時ファイルに保存し、システムの書き出し画面で保存先を選ぶ。
struct SFTPFilesView: View {
    struct Session: Identifiable {
        let id = UUID()
        let name: String
        let connection: SSHConnectionModel
    }

    let session: Session?
    var disconnectOnDismiss = true
    @Environment(\.dismiss) private var dismiss
    @State private var folders: [String] = []
    @State private var files: [SSHConnectionModel.RemoteFile] = []
    @State private var isImporting = false
    @State private var isBusy = false
    @State private var error: String?
    @State private var downloadedFile: URL?
    @State private var task: Task<Void, Never>?

    private func remotePath(_ components: [String]) -> String {
        (["."] + components).joined(separator: "/")
    }

    var body: some View {
        List {
            if !folders.isEmpty {
                Button("Parent Folder", systemImage: "arrow.up") {
                    load(Array(folders.dropLast()))
                }
                .accessibilityIdentifier("sftp-parent-folder")
            }
            ForEach(files) { file in
                Button {
                    if file.isDirectory { load(folders + [file.name]) }
                    else { download(file) }
                } label: {
                    Label(file.name, systemImage: file.isDirectory ? "folder" : "doc")
                }
                .disabled(!file.isDirectory && !file.isRegularFile)
            }
            if isBusy { ProgressView() }
        }
        .disabled(isBusy)
        .navigationTitle(session?.name ?? "SFTP")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(disconnectOnDismiss ? "Disconnect" : "Close") { dismiss() }
                    .accessibilityIdentifier("sftp-close")
                    .disabled(!disconnectOnDismiss && isBusy)
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Reload", systemImage: "arrow.clockwise") { load(folders) }
                    .disabled(isBusy || session == nil)
                Button("Upload File", systemImage: "square.and.arrow.up") { isImporting = true }
                    .accessibilityIdentifier("sftp-upload")
                    .disabled(isBusy || session == nil)
            }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let file): upload(file)
            case .failure(let failure): error = failure.localizedDescription
            }
        }
        .background {
            SFTPDownloadPicker(file: downloadedFile, didFinish: removeDownload)
        }
        .alert("SFTP Error", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
        // 共有接続では、進行中の処理を閉じる操作で取り残さない。
        .interactiveDismissDisabled(!disconnectOnDismiss && isBusy)
        .onAppear { load(folders) }
        .onDisappear {
            // 中断した転送が戻ってきても、閉じた画面に結果を反映しない。
            task?.cancel()
            if disconnectOnDismiss { session?.connection.disconnect() }
            removeDownload()
        }
    }

    private func load(_ destination: [String]) {
        run { connection in
            try await refreshFiles(using: connection, at: destination)
        }
    }

    private func upload(_ file: URL) {
        let name = file.lastPathComponent
        guard SSHConnectionModel.isSafeFileName(name) else {
            error = SSHConnectionModel.FileTransferError.invalidName.localizedDescription
            return
        }
        run { connection in
            try await connection.uploadFile(from: file, to: remotePath(folders + [name]))
            try await refreshFiles(using: connection, at: folders)
        }
    }

    private func download(_ file: SSHConnectionModel.RemoteFile) {
        run { connection in
            let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            let destination = folder.appending(path: file.name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            do {
                try await connection.downloadFile(at: remotePath(folders + [file.name]), to: destination)
                try Task.checkCancellation()
                // 転送が完了したファイルだけを渡す。保存先の選択中は元データを残す。
                downloadedFile = destination
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
        }
    }

    // フォルダ移動とアップロード後の再読込で、一覧の並びと更新条件を揃える。
    private func refreshFiles(using connection: SSHConnectionModel, at destination: [String]) async throws {
        let entries = try await connection.listFiles(at: remotePath(destination))
        try Task.checkCancellation()
        folders = destination
        files = entries.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private func removeDownload() {
        // 書き出し完了またはキャンセル後に、その転送専用の一時フォルダを片付ける。
        if let downloadedFile {
            try? FileManager.default.removeItem(at: downloadedFile.deletingLastPathComponent())
        }
        downloadedFile = nil
    }

    private func run(_ operation: @escaping @MainActor (SSHConnectionModel) async throws -> Void) {
        guard !isBusy, let connection = session?.connection else { return }
        isBusy = true
        task = Task { @MainActor in
            defer { isBusy = false }
            do { try await operation(connection) }
            catch where !Task.isCancelled { self.error = error.localizedDescription }
            catch {}
        }
    }
}

// URLをファイルのまま渡し、サイズの大きい転送でもUIのために全体をメモリへ読み込まない。
private struct SFTPDownloadPicker: UIViewControllerRepresentable {
    let file: URL?
    let didFinish: () -> Void

    func makeUIViewController(context: Context) -> Presenter { Presenter() }

    func updateUIViewController(_ controller: Presenter, context: Context) {
        controller.file = file
        controller.didFinish = didFinish
        // SwiftUIの更新が完了してから、表示中のファイル画面を起点にシステムのピッカーを開く。
        Task { @MainActor in controller.presentIfReady() }
    }

    final class Presenter: UIViewController, UIDocumentPickerDelegate {
        var file: URL?
        var didFinish: (() -> Void)?
        private var presentedFile: URL?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            presentIfReady()
        }

        func presentIfReady() {
            guard let file, file != presentedFile, viewIfLoaded?.window != nil,
                  presentedViewController == nil else { return }
            presentedFile = file
            let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
            picker.delegate = self
            // ピッカー自身のキャンセル操作に揃え、一時ファイルの破棄を必ず通知できるようにする。
            picker.isModalInPresentation = true
            picker.modalPresentationStyle = .formSheet
            present(picker, animated: true)
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish()
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            finish()
        }

        private func finish() {
            file = nil
            presentedFile = nil
            didFinish?()
        }
    }
}

#if DEBUG
extension SFTPFilesView {
    // 本番の一覧をサンプルで描画する。セッションがないため転送や再読み込みは実行できない。
    fileprivate static var preview: Self {
        var view = Self(session: nil)
        view._files = State(initialValue: [
            .init(name: "documents", isDirectory: true, isRegularFile: false),
            .init(name: "README.txt", isDirectory: false, isRegularFile: true)
        ])
        return view
    }
}

#Preview("SFTPファイル一覧") {
    NavigationStack { SFTPFilesView.preview }
}
#endif
