//
//  InstermApp.swift
//  Insterm
//
//  Created by Yusuke Mori on 2023/11/01.
//

import SwiftUI
import GoogleMobileAds
import AppTrackingTransparency

@main
struct InstermApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey : Any]? = nil) -> Bool {
        // ATT許可リクエスト
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            self.requestTrackingAuthorization()
        }
        
        return true
    }
    
    // ATT許可をリクエストする関数
    private func requestTrackingAuthorization() {
        ATTrackingManager.requestTrackingAuthorization { status in
            // AdMob SDKの初期化
            GADMobileAds.sharedInstance().start(completionHandler: nil)
        }
    }
}
