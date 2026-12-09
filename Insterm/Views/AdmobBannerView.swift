//
//  AdmobBannerView.swift
//  Insterm
//
//  Created by Yusuke Mori on 2024/04/16.
//

import SwiftUI
import UIKit
import GoogleMobileAds

struct AdmobBannerView: View {
    var isSuppressed = false
    var usesCompactBanner = false
    @State private var availableWidth: CGFloat = 0

    var body: some View {
        Group {
            if availableWidth > 0 {
                // 横向きの端末画面では高さだけを抑え、広告SDKには表示枠と同じ横幅を渡す。
                let adSize = usesCompactBanner
                    ? adSizeFor(cgSize: CGSize(width: availableWidth, height: AdSizeBanner.size.height))
                    : largeAnchoredAdaptiveBanner(width: availableWidth)
                LoadedAdmobBanner(adSize: adSize, isSuppressed: isSuppressed)
                    // 幅や高さが変わったら新しい広告を要求し、前の取得状態を引き継がない。
                    .id(string(for: adSize))
            } else {
                Color.clear.frame(height: 0)
            }
        }
        // 現在の広告より狭いウインドウでも、親から渡された幅を計測する。
        .frame(minWidth: 0, maxWidth: .infinity)
        .clipped()
        .onGeometryChange(for: CGFloat.self) { geometry in
            geometry.size.width.rounded(.down)
        } action: {
            availableWidth = $0
        }
    }
}

private struct LoadedAdmobBanner: View {
    let adSize: AdSize
    let isSuppressed: Bool
    @State private var hasLoadedAd = false

    var body: some View {
        // 表示を抑制する画面では枠の高さをゼロにする。取得済みの広告は再表示に備えて保持する。
        let showsAd = (hasLoadedAd || isPreview) && !isSuppressed

        // 高さが0の間もSDKのビューを保持し、読み込みや自動更新の結果を受け取る。
        bannerContent
            .frame(width: adSize.size.width, height: adSize.size.height)
            .frame(height: showsAd ? adSize.size.height : 0, alignment: .top)
            .clipped()
            .allowsHitTesting(showsAd)
            .accessibilityHidden(!showsAd)
            .frame(maxWidth: .infinity)
    }

    // キャンバスではSDKの通信を行わず、読み込み済み広告と同じ高さで枠を描画する。
    private var isPreview: Bool {
        ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
    }

    @ViewBuilder
    private var bannerContent: some View {
        if isPreview {
            Text(verbatim: "AdMob Preview")
                .font(.caption)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.secondary.opacity(0.15))
        } else {
            BannerView(adSize: adSize, hasLoadedAd: $hasLoadedAd)
        }
    }
}

// UIKitで受け取る広告取得結果を、SwiftUI側の表示枠の高さに反映する。
private struct BannerView: UIViewControllerRepresentable {
    let adSize: AdSize
    @Binding var hasLoadedAd: Bool

    func makeUIViewController(context: Context) -> AdmobBannerViewController {
        let controller = AdmobBannerViewController()
        controller.adSize = adSize
        updateUIViewController(controller, context: context)
        return controller
    }

    func updateUIViewController(_ controller: AdmobBannerViewController, context: Context) {
        // SwiftUIがビューを更新したら、現在の表示状態を参照するBindingに結び直す。
        controller.onLoadStateChange = { hasLoadedAd = $0 }
    }
}

private final class AdmobBannerViewController: UIViewController, BannerViewDelegate {
    var adSize: AdSize = AdSizeBanner
    var bannerView: GoogleMobileAds.BannerView!
    let adModel = AdmobBannerModel()
    var onLoadStateChange: ((Bool) -> Void)?
    
    override func viewDidLoad() {
        super.viewDidLoad()
        setupBannerView()
    }

    private func setupBannerView() {
        bannerView = GoogleMobileAds.BannerView(adSize: adSize)
        bannerView.adUnitID = adModel.adUnitID
        bannerView.delegate = self
        bannerView.rootViewController = self
        setAdView(bannerView)
        bannerView.load(adModel.createAdRequest())
    }

    private func setAdView(_ view: GoogleMobileAds.BannerView) {
        self.view.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
            view.topAnchor.constraint(equalTo: self.view.topAnchor),
            view.bottomAnchor.constraint(equalTo: self.view.bottomAnchor)
        ])
    }
    
    private func updateLoadState(_ hasLoadedAd: Bool) {
        // 無効な広告IDなどでload中に結果が返っても、SwiftUIの更新中はBindingを書き換えない。
        DispatchQueue.main.async { [weak self] in
            self?.onLoadStateChange?(hasLoadedAd)
        }
    }

    // MARK: - BannerViewDelegate Methods
    
    /// 広告が正常にロードされたとき
    func bannerViewDidReceiveAd(_ bannerView: GoogleMobileAds.BannerView) {
        updateLoadState(true)
        print("AdMob: Ad successfully received.")
    }
    
    /// 広告のロードが失敗したとき
    func bannerView(_ bannerView: GoogleMobileAds.BannerView, didFailToReceiveAdWithError error: Error) {
        updateLoadState(false)
        print("AdMob Error: \(error.localizedDescription)")
    }
    
    /// 広告がクリックされたとき
    func bannerViewDidRecordClick(_ bannerView: GoogleMobileAds.BannerView) {
        print("AdMob: Ad clicked.")
    }
    
    /// ユーザーが広告を閉じたとき
    func bannerViewWillDismissScreen(_ bannerView: GoogleMobileAds.BannerView) {
        print("AdMob: Ad dismissed.")
    }
}

#Preview("広告バナー") {
    VStack(spacing: 0) {
        AdmobBannerView()
        Color(uiColor: .systemGroupedBackground)
    }
}

#Preview("広告を隠した状態") {
    VStack(spacing: 0) {
        AdmobBannerView(isSuppressed: true)
        Color(uiColor: .systemGroupedBackground)
    }
}
