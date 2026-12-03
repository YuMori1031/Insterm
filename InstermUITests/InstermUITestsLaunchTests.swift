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

        // 起動テストはXcodeが選ぶ言語で起動するため、アプリが提供する両方の表示名を使う。
        func text(_ english: String, _ japanese: String) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format: "label IN %@", [english, japanese])).firstMatch
        }
        let title = app.staticTexts["Insterm"]
        let firstSection = text("Remote Access", "リモートアクセス")
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertTrue(firstSection.waitForExistence(timeout: 5))
        XCTAssertTrue(firstSection.isHittable)
        XCTAssertTrue(text("SSH Setup", "SSH設定").isHittable)
        XCTAssertTrue(text("About App", "このアプリについて").isHittable)

        // スクロール操作の前に、以前の起動時の余白が再発していないことを確認する。
        let gap = firstSection.frame.minY - title.frame.maxY
        XCTAssertGreaterThanOrEqual(gap, 0, "The title overlaps the first section.")
        XCTAssertLessThan(gap, 44, "Unexpected space above the first section.")

        // 通過した構成も後から見比べられるよう、ホーム画像をXcodeのテスト結果に添付する。
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Home after launch"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
