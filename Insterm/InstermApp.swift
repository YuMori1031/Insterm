//
//  InstermApp.swift
//  Insterm
//
//  Created by Yusuke Mori on 2023/11/01.
//

import SwiftUI
import SwiftData
import OSLog
import GoogleMobileAds
import UserMessagingPlatform

@main
struct InstermApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var advertising = AdvertisingConsent()
    private let savedConnections: ModelContainer?

    init() {
        // UIテストとCanvasが実際のiCloudデータを書き換えないよう、プロセスごとに隔離する。
        let process = ProcessInfo.processInfo
        let isolated = process.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" ||
            process.arguments.contains("-skip-advertising-for-ui-tests")
        do {
            savedConnections = try HostPersistence.makeContainer(inMemory: isolated)
        } catch {
            // 同期の署名やストアを調査できるようにし、SSHの単発接続は引き続き使えるようにする。
            Logger(subsystem: "dev.yumori.Insterm", category: "SavedConnections")
                .error("Could not open the saved connections store: \(error.localizedDescription, privacy: .private)")
            savedConnections = nil
        }
    }

    var body: some Scene {
        WindowGroup {
            InstermRootView(canDisplayAds: advertising.canDisplayAds, savedConnections: savedConnections)
                .environmentObject(advertising)
                // 同意フォームを表示できるよう、アプリが操作可能になってから準備する。
                .task(id: scenePhase == .active) {
                    guard scenePhase == .active else { return }
                    await advertising.prepare()
                }
        }
    }
}

// ナビゲーションと広告をウインドウごとに管理する。
private struct InstermRootView: View {
    let canDisplayAds: Bool
    var savedConnections: ModelContainer? = nil
    var body: some View {
        InstermBannerLayout(canDisplayAds: canDisplayAds) {
            if let savedConnections {
                // 一覧だけでなく、NavigationStackが開く登録画面にも同じコンテキストを渡す。
                ContentView(canUseSavedConnections: true).modelContainer(savedConnections)
            } else {
                ContentView()
            }
        }
    }
}

// ナビゲーションの外側に広告枠を置く。全画面のクイック接続も同じ配信条件と非表示ルールを使う。
struct InstermBannerLayout<Content: View>: View {
    let canDisplayAds: Bool
    @ViewBuilder let content: () -> Content
    @State private var hideBanner = false
    @State private var usesCompactBanner = false

    var body: some View {
        VStack(spacing: 0) {
            banner
            content()
        }
        .onPreferenceChange(HideBannerKey.self) {
            hideBanner = $0
        }
        .onPreferenceChange(CompactBannerKey.self) {
            usesCompactBanner = $0
        }
    }

    @ViewBuilder
    private var banner: some View {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-simulate-delayed-banner-for-ui-tests") {
            DelayedBannerForUITests(isSuppressed: hideBanner, usesCompactBanner: usesCompactBanner)
        } else if canDisplayAds {
            AdmobBannerView(isSuppressed: hideBanner, usesCompactBanner: usesCompactBanner)
        }
        #else
        if canDisplayAds {
            AdmobBannerView(isSuppressed: hideBanner, usesCompactBanner: usesCompactBanner)
        }
        #endif
    }
}

#if DEBUG && targetEnvironment(simulator)
// 配信や同意画面に依存せず、起動後に高さゼロの枠へバナーが届く流れを再現する。
private struct DelayedBannerForUITests: View {
    let isSuppressed: Bool
    let usesCompactBanner: Bool
    @State private var hasLoaded = false

    var body: some View {
        Group {
            if hasLoaded && !isSuppressed {
                Text(verbatim: "Test banner").frame(maxWidth: .infinity, minHeight: usesCompactBanner ? 50 : 100)
            } else {
                Color.clear.frame(height: 0)
            }
        }
        .task {
            do {
                try await Task.sleep(for: .seconds(2))
                hasLoaded = true
            } catch {}
        }
    }
}
#endif

// SSH設定の狭い画面で入力するときなど、表示中の画面が必要に応じて広告枠を閉じる。
// 画面がスタックから外れると既定値に戻るため、復帰時に表示状態を持ち越さない。
struct HideBannerKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

// 広告の表示可否とは独立させ、表示中の画面が低い広告枠を選べるようにする。
struct CompactBannerKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

@MainActor
final class AdvertisingConsent: ObservableObject {
    @Published private(set) var canDisplayAds = false
    @Published private(set) var requiresPrivacyOptions = false

    // シーンが再びアクティブになっても、同じアプリ起動中に初回の同意案内を繰り返さない。
    private var didRequestConsent = false
    private var didStartMobileAds = false

    func prepare() async {
        #if DEBUG
        // UIテストは広告の取得や同意フォームに左右されず、アプリの操作を確認する。
        if ProcessInfo.processInfo.arguments.contains("-skip-advertising-for-ui-tests") { return }
        #endif
        guard !didRequestConsent,
              ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1" else { return }
        didRequestConsent = true

        // 同意状態は起動時に更新し、必要なフォームの完了まで広告の読み込みを待つ。
        // ATTの案内が必要な場合は、AdMobで設定したIDFAメッセージをUMPが表示する。
        let parameters = RequestParameters()
        #if DEBUG && targetEnvironment(simulator)
        // 同意フォームの初回表示を、実際の現在地に依存せずシミュレータで確認する。
        let testsEuropeanConsent = ProcessInfo.processInfo.arguments.contains("-test-european-ad-consent")
        let consentLogger = Logger(subsystem: "dev.yumori.Insterm", category: "ConsentProbe")
        if testsEuropeanConsent {
            ConsentInformation.shared.reset()
            let debug = DebugSettings()
            debug.geography = .EEA
            parameters.debugSettings = debug
        }
        #endif
        do {
            try await ConsentInformation.shared.requestConsentInfoUpdate(with: parameters)
            #if DEBUG && targetEnvironment(simulator)
            if testsEuropeanConsent {
                let consent = ConsentInformation.shared
                consentLogger.notice("Consent status: \(consent.consentStatus.rawValue, privacy: .public), form: \(consent.formStatus.rawValue, privacy: .public)")
            }
            #endif
            try await ConsentForm.loadAndPresentIfRequired(from: nil)
        } catch {
            // 取得に失敗しても、前回の状態で広告を出せるかはUMPが判断する。
            #if DEBUG && targetEnvironment(simulator)
            if testsEuropeanConsent {
                consentLogger.error("\(error.localizedDescription, privacy: .public)")
            }
            #endif
            print("AdMob consent: \(error.localizedDescription)")
        }
        updateAdvertising()
    }

    // 選択中は現在のバナーを取り除く。フォームを閉じたらUMPの最新状態で
    // 配信可否を判断し、許可されている場合は新しい設定で広告を取り直す。
    func showPrivacyOptions() async throws {
        guard requiresPrivacyOptions else { return }
        canDisplayAds = false
        defer { updateAdvertising() }
        try await ConsentForm.presentPrivacyOptionsForm(from: nil)
    }

    // 同意フォームを表示したかどうかにかかわらず、広告要求の可否はUMPの判定に従う。
    // 広告SDKの初期化は、最初に要求可能になった時点で一度だけ行う。
    private func updateAdvertising() {
        let consent = ConsentInformation.shared
        requiresPrivacyOptions = consent.privacyOptionsRequirementStatus == .required
        if consent.canRequestAds && !didStartMobileAds {
            didStartMobileAds = true
            MobileAds.shared.start(completionHandler: nil)
        }
        canDisplayAds = consent.canRequestAds
    }
}


#if DEBUG
// 各Canvasから本番と同じルートを開く。ホスト例はメモリ内にだけ保存し、端末の登録情報と分離する。
@MainActor
enum InstermPreview {
    @ViewBuilder
    static func home(canDisplayAds: Bool = false) -> some View {
        if let container = try? HostPersistence.makeContainer(inMemory: true) {
            let host = HostProfileModel(name: "Development Server", endpoint: .init(
                hostname: "dev.example", port: 22, username: "admin", authenticationMethod: .password
            ))
            let router = HostProfileModel(name: "Lab Router", endpoint: .init(
                hostname: "router.example", port: 23, username: "", authenticationMethod: .password, method: .telnet
            ))
            let _ = container.mainContext.insert(host)
            let _ = container.mainContext.insert(router)
            InstermRootView(canDisplayAds: canDisplayAds, savedConnections: container)
                .environmentObject(AdvertisingConsent())
        } else {
            ContentUnavailableView("Hosts", systemImage: "exclamationmark.circle")
        }
    }
}

#Preview("アプリのルートと広告枠") {
    InstermPreview.home(canDisplayAds: true)
}
#endif
