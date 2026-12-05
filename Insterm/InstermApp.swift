//
//  InstermApp.swift
//  Insterm
//
//  Created by Yusuke Mori on 2023/11/01.
//

import SwiftUI
import GoogleMobileAds
import UserMessagingPlatform

@main
struct InstermApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var advertising = AdvertisingConsent()

    var body: some Scene {
        WindowGroup {
            InstermRootView(canDisplayAds: advertising.canDisplayAds)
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
    @State private var hideBanner = false

    var body: some View {
        VStack(spacing: 0) {
            // バナーとナビゲーションを縦に並べ、遅れて届いた広告もタイトルより上に置く。
            banner
            ContentView()
        }
        .onPreferenceChange(HideBannerKey.self) {
            hideBanner = $0
        }
    }

    @ViewBuilder
    private var banner: some View {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-simulate-delayed-banner-for-ui-tests") {
            DelayedBannerForUITests(isSuppressed: hideBanner)
        } else if canDisplayAds {
            AdmobBannerView(isSuppressed: hideBanner)
        }
        #else
        if canDisplayAds {
            AdmobBannerView(isSuppressed: hideBanner)
        }
        #endif
    }
}

#if DEBUG && targetEnvironment(simulator)
// 配信や同意画面に依存せず、起動後に高さゼロの枠へバナーが届く流れを再現する。
private struct DelayedBannerForUITests: View {
    let isSuppressed: Bool
    @State private var hasLoaded = false

    var body: some View {
        Group {
            if hasLoaded && !isSuppressed {
                Text("Test banner").frame(maxWidth: .infinity, minHeight: 100)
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

// SSH設定の狭い画面での入力中と、ターミナル画面の表示中はルートの広告枠を閉じる。
// 画面がスタックから外れると既定値に戻るため、復帰時に表示状態を持ち越さない。
struct HideBannerKey: PreferenceKey {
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
        do {
            try await ConsentInformation.shared.requestConsentInfoUpdate(with: RequestParameters())
            try await ConsentForm.loadAndPresentIfRequired(from: nil)
        } catch {
            // 取得に失敗しても、前回の状態で広告を出せるかはUMPが判断する。
            print("AdMob consent: \(error.localizedDescription)")
        }
        updateAdvertising()
    }

    // 選択を変更して閉じたあと、広告を要求できるかと設定の入口が必要かを読み直す。
    func showPrivacyOptions() async throws {
        guard requiresPrivacyOptions else { return }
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


#Preview("アプリのルートと広告枠") {
    InstermRootView(canDisplayAds: true)
        .environmentObject(AdvertisingConsent())
}
