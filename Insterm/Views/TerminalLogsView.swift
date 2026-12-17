//
//  TerminalLogsView.swift
//  Insterm
//
//  Created by Yusuke Mori on 2026/12/15.
//

import SwiftUI

// 記録済みのファイルはアプリ内で管理する。共有時は既存のファイルURLを使い、大きいログをメモリに読み直さない。
struct TerminalLogsView: View {
    @State private var files: [URL] = []
    @State private var pendingDeletion: URL?
    @State private var pendingRename: URL?
    @State private var renameText = ""
    @State private var errorMessage: String?

    var body: some View {
        List(files, id: \.self) { file in
            NavigationLink {
                TerminalLogDetailView(file: file)
            } label: {
                Label(file.deletingPathExtension().lastPathComponent, systemImage: "doc.text")
            }
            .contextMenu {
                Button("Rename", systemImage: "pencil") {
                    renameText = file.deletingPathExtension().lastPathComponent
                    pendingRename = file
                }
            }
            .swipeActions(allowsFullSwipe: false) {
                // スワイプでは確認だけを開き、行を通常のアニメーションで元の位置に戻す。
                Button("Delete", systemImage: "trash") { pendingDeletion = file }
                    .tint(.red)
            }
        }
        .modifier(NavigationListTopSpacing())
        .overlay {
            if files.isEmpty { ContentUnavailableView("No Terminal Logs", systemImage: "doc.text") }
        }
        .navigationTitle("Terminal Logs")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: reload)
        .refreshable { reload() }
        .confirmationDialog("Delete Terminal Log?", isPresented: Binding(
            get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }
        ), presenting: pendingDeletion) { file in
            Button("Delete", role: .destructive) {
                do {
                    try FileManager.default.removeItem(at: file)
                    reload()
                } catch { errorMessage = error.localizedDescription }
            }
        }
        .alert("Rename Terminal Log", isPresented: Binding(
            get: { pendingRename != nil }, set: { if !$0 { pendingRename = nil } }
        ), presenting: pendingRename) { file in
            TextField("File Name", text: $renameText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                do {
                    try TerminalLogModel.renameLog(file, to: renameText)
                    reload()
                } catch { errorMessage = error.localizedDescription }
            }
            .disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert("Terminal Log Error", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(errorMessage ?? "") }
    }

    private func reload() {
        do { files = try TerminalLogModel.savedLogs() }
        catch { errorMessage = error.localizedDescription }
    }
}

// プレビューの読み込み量を制限し、共有には元ファイルを使う。
private struct TerminalLogDetailView: View {
    let file: URL
    @State private var preview = ""
    @State private var isTruncated = false
    @State private var loadFailed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if loadFailed {
                    Text("Could Not Open Terminal Log")
                } else {
                    if isTruncated {
                        Text("Only the beginning is shown. Share the log to export the full file.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Text(preview)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle(file.lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ShareLink(item: file) }
        .task {
            do {
                let limit = 512 * 1024
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: limit + 1) ?? Data()
                isTruncated = data.count > limit
                preview = String(decoding: data.prefix(limit), as: UTF8.self)
            } catch { loadFailed = true }
        }
    }
}

#Preview("ターミナルログ一覧") {
    NavigationStack { TerminalLogsView() }
}
