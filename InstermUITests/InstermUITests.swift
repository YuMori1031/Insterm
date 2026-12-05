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

    // 独自のジェスチャー処理を使わず、画面左端からのスワイプでホームに戻れることを確認する。
    @MainActor
    func testScreenEdgeSwipeReturnsFromSSHSetupToHome() {
        let app = launchHome()
        openSSHSetup(in: app)

        // 通常のフォーム内スクロールと区別するため、画面の左端から水平に動かす。
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.4))
        let destination = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.4))
        edge.press(forDuration: 0.05, thenDragTo: destination)

        XCTAssertTrue(app.navigationBars["SSH Setup"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Remote Access"].isHittable)
    }

    // 広告枠が起動後に広がっても、画面を操作せずにタイトル直下へ一覧が配置される。
    @MainActor
    func testHomeSpacingAfterDelayedBannerLoads() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-skip-advertising-for-ui-tests",
                                "-simulate-delayed-banner-for-ui-tests"]
        app.launch()
        let banner = app.staticTexts["Test banner"]
        let title = app.staticTexts["Insterm"]
        let section = app.staticTexts["Remote Access"]
        XCTAssertTrue(banner.waitForExistence(timeout: 10))
        XCTAssertTrue(title.exists)
        XCTAssertTrue(section.isHittable)
        XCTAssertLessThanOrEqual(banner.frame.maxY, title.frame.minY)
        let gap = section.frame.minY - title.frame.maxY
        XCTAssertGreaterThanOrEqual(gap, 0)
        XCTAssertLessThan(gap, 44)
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

    // ホストとポートが有効でも、ユーザー名やパスワードが空の間はSSH接続を開始しない。
    @MainActor
    func testPasswordAuthenticationRequiresUsernameAndPasswordBeforeConnecting() {
        let app = launchHome()
        openSSHSetup(in: app)
        let host = app.textFields["Host"]
        host.tap()
        host.typeText("example.invalid")

        app.buttons["Connect"].tap()
        XCTAssertTrue(app.staticTexts["Enter a username."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Cancel Connection"].exists)

        let username = app.textFields["Username"]
        username.typeText("test-user\n")
        XCTAssertEqual(username.value as? String, "test-user")
        // Returnで編集を終えてから、空のパスワードで接続を試す。
        app.buttons["Connect"].tap()

        // キーボード表示中にエラー文が画面の下へ出る場合は、フォームを動かして読み取る。
        let passwordError = app.staticTexts["Enter a password."]
        for _ in 0..<3 where !passwordError.isHittable { app.collectionViews.firstMatch.swipeUp() }
        XCTAssertTrue(passwordError.isHittable, app.debugDescription)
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

    // 別の入力欄への移動を妨げず、数字キーボードを見出しのタップで閉じられることを確認する。
    @MainActor
    func testSSHSetupDismissesPortKeyboardByTappingHeader() {
        let app = launchHome()
        openSSHSetup(in: app)

        let keyboard = app.keyboards.firstMatch
        let port = app.textFields["Port"]
        app.textFields["Host"].tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        port.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertFalse(app.buttons["Done"].exists)
        }

        let header = app.staticTexts["SSH Server"]
        XCTAssertTrue(header.isHittable)
        header.tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))

        XCUIDevice.shared.orientation = .landscapeLeft
        port.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertFalse(app.buttons["Done"].exists)
        }

        // iPadにはOS標準のキーがあり、横向きでも見出しは表示範囲に残る。
        // iPhoneは表示範囲が狭くてもスクロールから入力を終了できる。
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCTAssertTrue(header.isHittable)
            header.tap()
        } else {
            let start = port.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
            let end = start.withOffset(CGVector(dx: 0, dy: 140))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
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
        for name in ["SwiftTerm", "h", "swift-argument-parser", "swift-png"] {
            XCTAssertFalse(app.staticTexts[name].exists, "Unexpected license row: \(name)")
        }
        // LicenseListはXcodeのキャッシュ状態によって製品名またはSwiftPMの識別名を返す。
        // どちらでも現行の広告SDK・同意SDK・ライセンス一覧の依存が表示されることを確かめる。
        for names in [
            ["GoogleMobileAds", "swift-package-manager-google-mobile-ads"],
            ["GoogleUserMessagingPlatform", "swift-package-manager-google-user-messaging-platform"],
            ["LicenseList"]
        ] {
            let row = app.staticTexts.matching(NSPredicate(format: "label IN %@", names)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), "Missing active dependency: \(names[0])")
        }

        // ローカル依存はアプリに同梱した原本を使うため、それぞれの本文まで開けることを確かめる。
        for name in ["libssh2", "OpenSSL"] {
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
    func testNativeTerminalInteractsWithLocalSSH() throws {
        guard ProcessInfo.processInfo.environment["INSTERM_NATIVE_TERMINAL_UI_TEST"] == "1" else {
            throw XCTSkip("Run Scripts/test-ssh-regression.sh with --terminal-ui.")
        }
        let fixture = try XCTUnwrap(ProcessInfo.processInfo.environment["INSTERM_SSH_TEST_FIXTURE"])
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments += [
            "-AppleLanguages", "(en)", "-skip-advertising-for-ui-tests",
            "-seed-native-terminal-simulator-fixture", "-simulate-delayed-banner-for-ui-tests"
        ]
        app.launchEnvironment["INSTERM_SSH_TEST_FIXTURE"] = fixture
        let utf8Sample = "日本語 中文 한글 café"
        app.launchEnvironment["INSTERM_TERMINAL_PASTE_SAMPLE"] = utf8Sample
        app.launch()
        openSSHSetup(in: app)
        let banner = app.staticTexts["Test banner"]
        XCTAssertTrue(banner.waitForExistence(timeout: 10))
        let setupTitle = app.navigationBars["SSH Setup"].staticTexts["SSH Setup"]
        let serverHeading = app.staticTexts["SSH Server"]
        let setupGap = serverHeading.frame.minY - setupTitle.frame.maxY
        app.buttons["Connect"].tap()

        // 初回は本物のホスト鍵確認を通り、RSA鍵で認証した後に試作の画面へ進む。
        let trust = app.alerts.buttons["Trust and Connect"]
        XCTAssertTrue(trust.waitForExistence(timeout: 15))
        trust.tap()
        let terminal = app.textViews["native-terminal-output"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        let input = app.textFields["native-terminal-input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))

        func expectOutput(_ value: String, timeout: TimeInterval = 10) {
            let predicate = NSPredicate(format: "value CONTAINS %@", value)
            let expectation = XCTNSPredicateExpectation(predicate: predicate, object: terminal)
            let result = XCTWaiter.wait(for: [expectation], timeout: timeout)
            if result != .completed {
                let output = (terminal.value as? String ?? "").split(whereSeparator: \.isNewline)
                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                XCTFail("Missing \(value). Terminal output: \(output.suffix(8))")
            }
        }

        func typeCommand(_ command: String) {
            input.tap()
            input.typeText(command + "\n")
        }

        expectOutput("Insterm terminal ready")
        XCTAssertTrue(banner.waitForNonExistence(timeout: 5))
        // キーボードからの文字入力とは別に、特殊キー列の貼り付け経由で複数の言語を送る。
        // 「Input received:」はテストサーバーが付けるため、入力中のエコーだけでは合格しない。
        let paste = app.buttons["Paste"]
        let specialKeys = app.scrollViews["native-terminal-keys"]
        for _ in 0..<4 where !specialKeys.frame.contains(paste.frame) { specialKeys.swipeLeft() }
        XCTAssertTrue(specialKeys.frame.contains(paste.frame) && paste.isHittable)
        paste.tap()
        input.typeText("\n")
        expectOutput("Input received: \(utf8Sample)")
        for _ in 0..<4 where !app.buttons["Esc"].isHittable { specialKeys.swipeRight() }
        // ソフトキーボードの入力をSSHへ送り、サーバーが受け取った内容を画面で確認する。
        // 入力欄をタップせずタイプできれば、接続時点でフォーカスが当たっている。
        input.typeText("simulator-check")
        expectOutput("simulator-check")
        input.typeText("\n")
        expectOutput("Input received: simulator-check")

        // UTF-8の既定値のまま、入力が相手のSSHシェルに届いてから返る文字を検証する。
        typeCommand("日本語入力")
        expectOutput("Input received: 日本語入力")

        typeCommand("size")
        expectOutput("PTY:")
        let sizePattern = try NSRegularExpression(pattern: "PTY: [0-9]+ [0-9]+")
        func lastPTYSize() -> String? {
            guard let value = terminal.value as? String,
                  let match = sizePattern.matches(in: value, range: NSRange(value.startIndex..., in: value)).last,
                  let range = Range(match.range, in: value) else { return nil }
            return String(value[range])
        }
        let portraitSize = try XCTUnwrap(lastPTYSize())

        // 全画面アプリの表示と、終了後に元のシェル出力へ復帰するところを確認する。
        typeCommand("vim")
        expectOutput("Insterm Vim Fixture")
        expectOutput("日本語の確認")
        // キー列のEscでVimのコマンド入力を取り消してから、標準キーボードで終了する。
        input.typeText(":")
        app.buttons["Esc"].tap()
        typeCommand(":q!")
        expectOutput("Returned from Vim")

        typeCommand("top")
        expectOutput("Processes:", timeout: 15)
        input.tap()
        input.typeText("q")
        expectOutput("Returned from Top")

        // 接続したまま歯車を開き、表示・文字コードの設定にアクセスできることを確認する。
        app.buttons["Terminal Settings"].tap()
        XCTAssertTrue(app.staticTexts["Terminal Settings"].waitForExistence(timeout: 5), app.debugDescription)
        // 主要な色は直接選択でき、任意色の入口も両方の行に残っている。
        let textColor = app.buttons["terminal-text-color-preset-1"]
        let backgroundColor = app.buttons["terminal-background-color-preset-1"]
        XCTAssertTrue(textColor.isHittable)
        XCTAssertTrue(backgroundColor.isHittable)
        textColor.tap()
        backgroundColor.tap()
        for identifier in ["terminal-text-size", "terminal-text-color", "terminal-background-color"] {
            XCTAssertTrue(app.descendants(matching: .any).matching(identifier: identifier).firstMatch.exists)
        }

        // 文字コードは展開するまで隠れ、開くと入出力の行を個別に識別できる。
        XCTAssertFalse(app.staticTexts["Input Encoding"].exists)
        XCTAssertFalse(app.staticTexts["Output Encoding"].exists)
        let advanced = app.buttons["terminal-advanced-settings"]
        let panel = app.scrollViews["terminal-settings-panel"]
        if !advanced.isHittable { panel.swipeUp() }
        advanced.tap()
        if !app.staticTexts["Output Encoding"].isHittable { panel.swipeUp() }
        XCTAssertTrue(app.staticTexts["Input Encoding"].exists)
        XCTAssertTrue(app.staticTexts["Output Encoding"].exists)
        // 入力と出力を別々に切り替え、SSH上の生バイトと画面に返る多言語文字列を照合する。
        for label in ["Input Encoding", "Output Encoding"] {
            let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
            XCTAssertTrue(picker.isHittable, app.debugDescription)
            picker.tap()
            let gb18030 = app.buttons["GB18030"]
            XCTAssertTrue(gb18030.waitForExistence(timeout: 5))
            if !gb18030.isHittable { app.swipeUp() }
            gb18030.tap()
        }
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.9)).tap()
        typeCommand("encoding-check 中文😀")
        expectOutput("Wire bytes: d6d0cec49439fc36")
        expectOutput("Input received: 中文😀")

        // 横スクロールの前後でキーボードボタンは同じ位置に残り、同じボタンで閉じて開ける。
        let keyboardToggle = app.buttons["native-terminal-keyboard-toggle"]
        let keyStrip = app.scrollViews["native-terminal-keys"]
        XCTAssertTrue(keyboardToggle.isHittable)
        XCTAssertGreaterThan(keyboardToggle.frame.minX, keyStrip.frame.maxX)
        let fixedX = keyboardToggle.frame.minX
        keyStrip.swipeLeft()
        XCTAssertEqual(keyboardToggle.frame.minX, fixedX, accuracy: 1)
        if app.keyboards.firstMatch.exists {
            keyboardToggle.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
            let visibleToggle = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "hittable == true AND label == %@", "Show Keyboard"),
                object: keyboardToggle
            )
            XCTAssertEqual(XCTWaiter.wait(for: [visibleToggle], timeout: 5), .completed)
            keyboardToggle.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        }

        // 回転後のサイズをリモートPTYから読み直し、単なる表示上のリサイズと区別する。
        XCUIDevice.shared.orientation = .landscapeLeft
        typeCommand("size")
        let resized = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let size = lastPTYSize() else { return false }
            return size != portraitSize
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [resized], timeout: 10), .completed)

        // ターミナルを閉じると同じバナーが戻る。触れて再レイアウトさせる前にフォームの間隔を比較する。
        XCUIDevice.shared.orientation = .portrait
        // 標準の戻るボタンは直前の画面名を持ち、端末設定ボタンより先に並ぶ。
        app.navigationBars.firstMatch.buttons.firstMatch.tap()
        XCTAssertTrue(banner.waitForExistence(timeout: 5))
        XCTAssertTrue(serverHeading.isHittable)
        XCTAssertEqual(serverHeading.frame.minY - setupTitle.frame.maxY, setupGap, accuracy: 4)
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
