//
//  AppInfoView.swift
//  Insterm
//
//  Created by Yusuke Mori on 2024/03/04.
//

import SwiftUI
import WebKit
import LicenseList

// アプリのバージョン、サポート情報、ライセンスおよび広告のプライバシー設定をまとめる。
struct AppInfoView: View {
    // 画面を直接渡さず、履歴に載せられる識別子で詳細を開く。
    private struct InfoDestination: Hashable { let title: String }

    @EnvironmentObject private var advertising: AdvertisingConsent
    @State private var privacyError = false
    let items: [AppInfoModel] = [
        AppInfoModel(title: String(localized: "Write a Review"), iconName: "pencil.circle.fill", destinationView: nil, url: URL(string: "https://apps.apple.com/app/id6742595334?action=write-review")),
        AppInfoModel(title: String(localized: "Developer"), iconName: "person.fill", destinationView: AnyView(WebViewContainer(url: URL(string:"https://www.yumori.dev")!, title: String(localized: "Developer"))), url: nil),
        AppInfoModel(title: String(localized: "Privacy Policy"), iconName: "lock.shield.fill", destinationView: AnyView(WebViewContainer(url: URL(string: "https://www.yumori.dev/privacy/insterm/")!, title: String(localized: "Privacy Policy"))), url: nil),
        AppInfoModel(title: String(localized: "Library"), iconName: "books.vertical.fill", destinationView: AnyView(LibraryView()), url: nil)
    ]
    
    var body: some View {
        VStack {
            HStack {
                Image("Logo")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 80)
                VStack(alignment: .leading, spacing: 10) {
                    Text(verbatim: "Insterm")
                        .font(.headline)
                    Text(verbatim: "\(getAppVersion())")
                        .font(.caption)
                    Text(verbatim: "© 2023 Yusuke Mori")
                        .font(.caption)
                }
            }
            .padding()
            List {
                ForEach(items) { item in
                    if let url = item.url {
                        Button(action: {
                            UIApplication.shared.open(url)
                        }) {
                            Label(item.title, systemImage: item.iconName)
                        }
                    } else if item.destinationView != nil {
                        NavigationLink(value: InfoDestination(title: item.title)) {
                            Label(item.title, systemImage: item.iconName)
                        }
                    }
                }
                // UMPの判定に応じて、同意をあとから変更・撤回できる入口を表示する。
                if advertising.requiresPrivacyOptions {
                    Button {
                        Task {
                            do {
                                try await advertising.showPrivacyOptions()
                            } catch {
                                privacyError = true
                            }
                        }
                    } label: {
                        Label("Ad Privacy Options", systemImage: "hand.raised")
                    }
                }
            }
            .navigationDestination(for: InfoDestination.self) { destination in
                items.first { $0.title == destination.title }?.destinationView
            }
            .navigationBarTitle(String(localized: "About App"), displayMode: .inline)
            .listStyle(GroupedListStyle())
            .alert("Could not open ad privacy options.", isPresented: $privacyError) {
                Button("OK", role: .cancel) {}
            }
        }
    }
}

struct WebView: UIViewRepresentable {
    let url: URL
    
    func makeUIView(context: Context) -> WKWebView {
        return WKWebView()
    }
    
    func updateUIView(_ uiView: WKWebView, context: Context) {
        let request = URLRequest(url: url)
        uiView.load(request)
    }
}

struct WebViewContainer: View {
    var url: URL
    var title: String

    var body: some View {
        WebView(url: url)
            .navigationBarTitle(Text(title), displayMode: .inline)
    }
}

struct LibraryView: View {
    private struct LibraryDestination: Hashable { let name: String }
    // Package.resolvedのバージョンやハッシュは不要。表示の照合に使う取得元だけを読み取る。
    private struct ResolvedPackages: Decodable {
        struct Pin: Decodable {
            let location: URL
        }
        let pins: [Pin]
    }

    private static func repositoryID(_ url: URL) -> String {
        // 同じリポジトリが末尾の.gitや大文字・小文字の違いで除外されないようにする。
        let repository = url.pathExtension.lowercased() == "git" ? url.deletingPathExtension() : url
        return (repository.host ?? "").lowercased() + repository.path.lowercased()
    }

    private var libraries: [Library] {
        // LicenseListの生成元にはXcodeが過去に取得した依存が残ることがある。
        // このビルドの固定ファイルを基準に、現在の依存に対応するライセンスだけを表示する。
        let manifest = Bundle.main.url(forResource: "Package", withExtension: "resolved", subdirectory: "Licenses")
        let resolved = manifest.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(ResolvedPackages.self, from: $0) }
        let repositories = Set(resolved?.pins.map { Self.repositoryID($0.location) } ?? [])
        let automatic = Library.libraries.filter { library in
            guard let url = library.url else { return false }
            return repositories.contains(Self.repositoryID(url))
        }
        // LicenseListはリモートのチェックアウトを読むため、Xcodeで同梱したローカル依存のLICENSEを補う。
        let local = [
            ("libssh2", "https://github.com/libssh2/libssh2"),
            ("OpenSSL", "https://openssl-library.org/")
        ].compactMap { (name, url) -> Library? in
            guard !automatic.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }),
                  let file = Bundle.main.url(forResource: "LICENSE", withExtension: nil, subdirectory: "Licenses/\(name)"),
                  let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
            return Library(name: name, url: url, licenseBody: text)
        }
        return (automatic + local).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        VStack {
            List(libraries, id: \.name) { library in
                NavigationLink(value: LibraryDestination(name: library.name)) {
                    Text(library.name)
                }
            }
            .navigationDestination(for: LibraryDestination.self) { destination in
                if let library = libraries.first(where: { $0.name == destination.name }) {
                    LicenseView(library: library)
                }
            }
            .navigationBarTitle(String(localized: "Library"), displayMode: .inline)
            .listStyle(GroupedListStyle())
        }
    }
}

private func getAppVersion() -> String {
    let versionNumber = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown"
    return "Version \(versionNumber)"
}

#Preview("このアプリについて") {
    NavigationStack { AppInfoView() }
        .environmentObject(AdvertisingConsent())
}


#Preview("ライブラリ") {
    NavigationStack { LibraryView() }
}

// WebKitの表示確認に使うローカルページ。キャンバスから開発者サイトへの通信は発生しない。
private let previewWebPage = URL(string: "data:text/html;charset=utf-8," +
    "%3Cmeta%20name%3Dviewport%20content%3Dwidth%3Ddevice-width%3E%3Ch1%3EInsterm%3C%2Fh1%3E%3Cp%3EPreview%3C%2Fp%3E")!

#Preview("Webページ") {
    NavigationStack {
        WebViewContainer(url: previewWebPage, title: "Insterm")
    }
}


#Preview("WebView単体") {
    WebView(url: previewWebPage)
}
