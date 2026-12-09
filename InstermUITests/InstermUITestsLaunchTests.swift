//
//  InstermUITestsLaunchTests.swift
//  InstermUITests
//
//  Created by Yusuke Mori on 2023/11/02.
//

import XCTest

final class InstermUITestsLaunchTests: XCTestCase {

    // Xcodeが提供する向き・外観・言語の組み合わせで、同じ起動条件を検証する。
    override class var runsForEachTargetApplicationUIConfiguration: Bool {
        true
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testLaunchShowsHomeBeforeScrolling() {
        let app = XCUIApplication()
        app.launchArguments.append("-skip-advertising-for-ui-tests")
        app.launch()

        // ラベルの翻訳に依存せず、起動直後から主操作と管理メニューが使えることを確認する。
        let quickConnect = app.buttons["hosts-quick-connect"]
        XCTAssertTrue(quickConnect.waitForExistence(timeout: 10))
        XCTAssertTrue(quickConnect.isHittable)
        XCTAssertTrue(app.buttons["hosts-management"].isHittable)
        // 通過した構成も後から見比べられるよう、ホーム画像をXcodeのテスト結果に添付する。
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Home after launch"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
