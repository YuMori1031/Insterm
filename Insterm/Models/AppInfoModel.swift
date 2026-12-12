//
//  AppInfoModel.swift
//  Insterm
//
//  Created by Yusuke Mori on 2024/03/04.
//

import SwiftUI

// アプリ情報の1行。外部URLはOSへ渡し、アプリ内で開く行は遷移先のビューを持つ。
struct AppInfoModel: Identifiable {
    let id = UUID()
    let title: String
    let iconName: String
    let destinationView: AnyView?
    let url: URL?
}

// アプリに組み込む依存だけを登録する。配布元の本文はビルド時に同梱し、通信なしで読めるようにする。
struct LibraryLicenseModel: Hashable {
    let name: String
    // SDKの配布リポジトリと、バイナリ本体の公式情報は別のリンクとして扱う。
    let source: URL
    var documentation: URL? = nil

    // nameは表示名と同梱フォルダ名を兼ねる。依存の追加・削除時はXcodeのEmbed License Resourcesも更新する。
    static let installed = [
        Self(name: "GoogleMobileAds",
             source: URL(string: "https://github.com/googleads/swift-package-manager-google-mobile-ads")!,
             documentation: URL(string: "https://developers.google.com/admob/ios/terms")),
        Self(name: "GoogleUserMessagingPlatform",
             source: URL(string: "https://github.com/googleads/swift-package-manager-google-user-messaging-platform")!,
             documentation: URL(string: "https://developers.google.com/admob/ios/privacy/download")),
        Self(name: "libssh2", source: URL(string: "https://github.com/libssh2/libssh2")!),
        Self(name: "OpenSSL", source: URL(string: "https://openssl-library.org/")!)
    ]

    // ビルド時にコピーされた原本を読む。欠落やUTF-8の読み込み失敗は呼び出し側で表示する。
    func licenseText(in bundle: Bundle = .main) -> String? {
        guard let file = bundle.url(forResource: "LICENSE", withExtension: nil, subdirectory: "Licenses/\(name)") else {
            return nil
        }
        return try? String(contentsOf: file, encoding: .utf8)
    }
}
