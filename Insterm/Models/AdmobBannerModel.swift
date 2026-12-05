//
//  AdmobBannerModel.swift
//  Insterm
//
//  Created by Yusuke Mori on 2024/04/16.
//

import GoogleMobileAds
import AppTrackingTransparency

class AdmobBannerModel {
    // 配信先はビルドが用意したInfo.plistの値を使う。値がない構成ではGoogleのテスト用バナーIDで表示確認する。
    let adUnitID: String = Bundle.main.object(forInfoDictionaryKey: "GADBannerIdentifier") as? String ?? "ca-app-pub-3940256099942544/2934735716" // テスト用バナーID
    
    func createAdRequest() -> Request {
        let request = Request()
        // ATTで明示的に許可されていない状態では、広告リクエストを非パーソナライズに指定する。
        if ATTrackingManager.trackingAuthorizationStatus != .authorized {
            let extras = Extras()
            extras.additionalParameters = ["npa": "1"]
            request.register(extras)
        }
        return request
    }
}
