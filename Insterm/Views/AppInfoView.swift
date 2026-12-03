//
//  AppInfoView.swift
//  Insterm
//
//  Created by Yusuke Mori on 2024/03/04.
//

import SwiftUI
import WebKit
import LicenseList

struct AppInfoView: View {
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
                    } else if let destinationView = item.destinationView {
                        NavigationLink(destination: destinationView) {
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
            .navigationBackButton()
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
            .navigationBackButton()
            .navigationBarTitle(Text(title), displayMode: .inline)
    }
}

struct LibraryView: View {
    private var libraries: [Library] {
        // LicenseListは解決済みのパッケージも列挙する。現行SwiftTermのiOS製品には
        // 非Apple向けのPNG・CRC処理と、termcast用の引数パーサーは組み込まれない。
        let swiftTermNonAppDependencies: Set<String> = [
            "/rarestype/h", "/apple/swift-argument-parser", "/tayloraswift/swift-png"
        ]
        let automatic = Library.libraries.filter { library in
            guard let url = library.url, url.host?.lowercased() == "github.com" else { return true }
            return !swiftTermNonAppDependencies.contains(url.deletingPathExtension().path.lowercased())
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
                NavigationLink(destination: VStack {
                    LicenseView(library: library)
                        .navigationBackButton()
                }) {
                    Text(library.name)
                }
            }
            .navigationBackButton()
            .navigationBarTitle(String(localized: "Library"), displayMode: .inline)
            .listStyle(GroupedListStyle())
        }
    }
}

private func getAppVersion() -> String {
    let versionNumber = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown"
    return "Version \(versionNumber)"
}

#Preview {
    AppInfoView().environmentObject(AdvertisingConsent())
}
