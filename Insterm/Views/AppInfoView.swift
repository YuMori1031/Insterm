//
//  AppInfoView.swift
//  Insterm
//
//  Created by Yusuke Mori on 2024/03/04.
//

import SwiftUI
import WebKit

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
                Image("LaunchLogo")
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

// 一覧と詳細で同じモデルを使い、行を選んだ後にライセンスを名前で引き直す必要をなくす。
struct LibraryView: View {
    var body: some View {
        List(LibraryLicenseModel.installed, id: \.self) { library in
            NavigationLink(value: library) {
                Text(library.name)
            }
        }
        .navigationDestination(for: LibraryLicenseModel.self) { library in
            LibraryLicenseView(library: library)
        }
        .navigationBarTitle(String(localized: "Library"), displayMode: .inline)
        .listStyle(.grouped)
    }
}

private struct LibraryLicenseView: View {
    let library: LibraryLicenseModel

    var body: some View {
        List {
            Link("Source", destination: library.source)
            if let documentation = library.documentation {
                Link("SDK Information", destination: documentation)
            }

            // 原文は翻訳対象にせず、そのまま表示する。長い条文も選択してコピーできる。
            Section("License") {
                if let license = library.licenseText() {
                    Text(verbatim: license)
                        .font(.footnote)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("library-license-text")
                } else {
                    Text("License text is unavailable.")
                }
            }
        }
        .navigationBarTitle(Text(verbatim: library.name), displayMode: .inline)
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


#Preview("ライセンス詳細") {
    NavigationStack { LibraryLicenseView(library: LibraryLicenseModel.installed[0]) }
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
