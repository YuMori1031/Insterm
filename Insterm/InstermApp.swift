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
    @State private var hideBannerForEditing = false

    var body: some View {
        VStack(spacing: 0) {
            // バナーをナビゲーションの外に置き、タイトルより上に表示する。
            if canDisplayAds {
                AdmobBannerView(isSuppressed: hideBannerForEditing)
            }
            ContentView()
        }
        .onPreferenceChange(HideBannerForEditingKey.self) {
            hideBannerForEditing = $0
        }
    }
}

struct HideBannerForEditingKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

@MainActor
final class AdvertisingConsent: ObservableObject {
    @Published private(set) var canDisplayAds = false
    @Published private(set) var requiresPrivacyOptions = false

    private var didRequestConsent = false
    private var didStartMobileAds = false

    func prepare() async {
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

    func showPrivacyOptions() async throws {
        guard requiresPrivacyOptions else { return }
        defer { updateAdvertising() }
        try await ConsentForm.presentPrivacyOptionsForm(from: nil)
    }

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
