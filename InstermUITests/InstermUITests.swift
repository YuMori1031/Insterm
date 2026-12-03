//
//  InstermUITests.swift
//  InstermUITests
//
//  Created by Yusuke Mori on 2023/11/02.
//

import XCTest

final class InstermUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // SSH設定から戻った後も、もう一方のホーム項目からアプリ情報へ移動できることを確認する。
    @MainActor
    func testHomeNavigatesToSSHSetupAndAbout() {
        let app = launchHome()
        XCTAssertTrue(app.staticTexts["Remote Access"].exists)
        XCTAssertTrue(app.staticTexts["Information"].exists)

        openSSHSetup(in: app)
        app.navigationBars["SSH Setup"].buttons.firstMatch.tap()
        let about = app.staticTexts["About App"]
        XCTAssertTrue(about.waitForExistence(timeout: 5))
        about.tap()
        XCTAssertTrue(app.navigationBars["About App"].waitForExistence(timeout: 5))
    }

    // 未入力のフォームで接続ボタンを押したとき、通信中の画面に切り替わらず修正箇所を表示する。
    @MainActor
    func testEmptySSHFormShowsValidationWithoutConnecting() {
        let app = launchHome()
        openSSHSetup(in: app)
        app.buttons["Connect"].tap()

        XCTAssertTrue(app.staticTexts["Enter a hostname."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Cancel Connection"].exists)
        XCTAssertTrue(app.navigationBars["SSH Setup"].exists)
    }

    // 認証方式を往復し、それぞれに必要な入力欄だけが表示されることを確認する。
    @MainActor
    func testSSHSwitchesBetweenPasswordAndPublicKey() {
        let app = launchHome()
        openSSHSetup(in: app)

        // SwiftUIは現在の選択値を連結して読み上げるため、共通のラベル部分でピッカーを取得する。
        let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Authentication Method")).firstMatch
        XCTAssertTrue(app.secureTextFields["Password"].waitForExistence(timeout: 5))
        picker.tap()
        app.buttons["Public Key"].tap()
        XCTAssertTrue(app.buttons["Choose Private Key"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.secureTextFields["Password"].exists)

        picker.tap()
        app.buttons["Password"].tap()
        XCTAssertTrue(app.secureTextFields["Password"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Choose Private Key"].exists)
    }

    // 入力が維持され、表示状態に応じてアクセシビリティ上の操作名も変わることを確認する。
    @MainActor
    func testPasswordVisibilityPreservesInputAndUpdatesAccessibilityLabel() {
        let app = launchHome()
        openSSHSetup(in: app)

        let hidden = app.secureTextFields["Password"]
        // ナビゲーションバーの表示からフォームの描画までに時間差がある場合も待つ。
        XCTAssertTrue(hidden.waitForExistence(timeout: 5))
        if !hidden.isHittable { app.swipeUp() }
        hidden.tap()
        hidden.typeText("example-password")
        app.buttons["Show password"].tap()
        let visible = app.textFields["Password"]
        XCTAssertTrue(visible.waitForExistence(timeout: 5))
        XCTAssertEqual(visible.value as? String, "example-password")

        app.buttons["Hide password"].tap()
        XCTAssertTrue(hidden.waitForExistence(timeout: 5))
        XCTAssertFalse(visible.exists)
        XCTAssertTrue(app.buttons["Show password"].exists)
    }

    @MainActor
    func testPortOutsideValidRangeShowsValidation() {
        let app = launchHome()
        openSSHSetup(in: app)

        // ホスト名を埋めて、未入力エラーより後に行われるポートの上限チェックまで進める。
        let host = app.textFields["Host"]
        host.tap()
        host.typeText("example.invalid")
        let port = app.textFields["Port"]
        port.tap()
        port.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2) + "65536")
        XCTAssertEqual(port.value as? String, "65536")
        app.buttons["Connect"].tap()

        XCTAssertTrue(app.staticTexts["Enter a port between 1 and 65535."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Cancel Connection"].exists)
    }

    @MainActor
    func testAboutShowsInstalledLibraryLicenses() {
        let app = launchHome()
        app.staticTexts["About App"].tap()
        let libraryRow = app.staticTexts["Library"]
        XCTAssertTrue(libraryRow.waitForExistence(timeout: 5))
        libraryRow.tap()

        // ビルド時に生成されたライセンス一覧から、実際に組み込んでいる依存ライブラリの詳細を開く。
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
        // SwiftPMが解決してもiOS製品にリンクされないパッケージは、利用中のライブラリ一覧に出さない。
        for name in ["h", "swift-argument-parser", "swift-png"] {
            XCTAssertFalse(app.staticTexts[name].exists, "Unexpected license row: \(name)")
        }
        // ローカル依存をそれぞれ開き、自動生成された既存ライブラリの詳細にも引き続き移動できることを確認する。
        for name in ["libssh2", "OpenSSL", "SwiftTerm"] {
            let row = app.staticTexts[name]
            for _ in 0..<3 where !row.isHittable {
                app.swipeUp()
            }
            XCTAssertTrue(row.isHittable, "Missing license row: \(name)")
            row.tap()
            let detail = app.navigationBars[name]
            XCTAssertTrue(detail.waitForExistence(timeout: 5))
            detail.buttons.firstMatch.tap()
            XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
        }
    }

    @MainActor
    private func launchHome() -> XCUIApplication {
        // 起動スナップショットの横向き設定を、操作シナリオへ持ち越さない。
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        // ラベルを英語に固定し、広告や同意フォームの通信からテストを切り離す。
        app.launchArguments += ["-AppleLanguages", "(en)", "-skip-advertising-for-ui-tests"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Insterm"].waitForExistence(timeout: 5))
        return app
    }

    @MainActor
    private func openSSHSetup(in app: XCUIApplication) {
        app.staticTexts["SSH Setup"].tap()
        XCTAssertTrue(app.navigationBars["SSH Setup"].waitForExistence(timeout: 5))
    }

    func testLaunchPerformance() throws {
        if #available(macOS 10.15, iOS 13.0, tvOS 13.0, watchOS 7.0, *) {
            // 起動時間の変化を計測する。機能の合否とは分けて、必要なときに実行する。
            measure(metrics: [XCTApplicationLaunchMetric()]) {
                XCUIApplication().launch()
            }
        }
    }
}
