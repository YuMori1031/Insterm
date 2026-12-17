//
//  ConnectionUITests.swift
//  InstermUITests
//
//  Created by Yusuke Mori on 2026/12/14.
//

import XCTest

// 実サーバーを使うシナリオをまとめる。テスト名とターゲットは既存の実行スクリプトと共通。
extension InstermUITests {
    // Telnetの選択時はポートを切り替え、入力フォームからSSH用の資格情報を要求しない。
    @MainActor
    func testTelnetQuickConnectRequiresPlaintextConfirmation() {
        let app = launchHome()
        openSSHSetup(in: app)
        let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Connection Method")).firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.tap()
        app.buttons["Telnet"].tap()
        XCTAssertEqual(app.textFields["Port"].value as? String, "23")
        XCTAssertTrue(app.textFields["Username"].exists)
        XCTAssertTrue(app.secureTextFields["Password"].exists)
        let host = app.textFields["Host"]
        host.tap()
        host.typeText("127.0.0.1\n")
        app.buttons["Connect"].tap()
        let warning = app.alerts["Connect Using Telnet?"]
        XCTAssertTrue(warning.waitForExistence(timeout: 5))
        warning.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Quick Connect"].exists)
        XCTAssertFalse(app.textViews["native-terminal-output"].exists)
    }

    // ローカルのTelnet応答を使い、確認ダイアログから端末入出力、切断までを通して検証する。
    @MainActor
    func testTelnetQuickConnectWithLocalServer() throws {
        guard let portNumber = ProcessInfo.processInfo.environment["INSTERM_TELNET_UI_PORT"] else {
            throw XCTSkip("Run Scripts/test-ssh-regression.sh with --telnet.")
        }
        let app = launchHome()
        openSSHSetup(in: app)
        let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Connection Method")).firstMatch
        picker.tap()
        app.buttons["Telnet"].tap()
        let port = app.textFields["Port"]
        port.tap()
        port.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2) + portNumber)
        let host = app.textFields["Host"]
        host.tap()
        host.typeText("127.0.0.1\n")

        app.buttons["Connect"].tap()
        app.alerts["Connect Using Telnet?"].buttons["Connect"].tap()
        let terminal = app.textViews["native-terminal-output"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        func expectOutput(_ text: String) {
            let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", text), object: terminal)
            XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 12), .completed)
        }
        expectOutput("Legacy device login:")
        let input = app.textFields["native-terminal-input"]
        input.tap()
        input.typeText("show status\n")
        // 入力のエコーと区別するため、交渉と改行を受理したサーバーだけが返す応答を照合する。
        expectOutput("Interface is up")
        app.buttons["Terminal Settings"].tap()
        app.buttons["terminal-disconnect"].tap()
        app.alerts["Disconnect from this host?"].buttons["Disconnect"].tap()
        XCTAssertTrue(app.buttons["hosts-quick-connect"].waitForExistence(timeout: 8))
    }

    // 入力した認証情報で確認画面を経由し、保存せずにログイン後の端末を開く。
    @MainActor
    func testTelnetQuickConnectLogsInWithCredentials() throws {
        guard let portNumber = ProcessInfo.processInfo.environment["INSTERM_TELNET_UI_PORT"] else {
            throw XCTSkip("Run Scripts/test-ssh-regression.sh with --telnet-quick-login.")
        }
        let app = launchHome()
        openSSHSetup(in: app)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Connection Method")).firstMatch.tap()
        app.buttons["Telnet"].tap()
        let port = app.textFields["Port"]
        port.tap()
        port.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2) + portNumber)
        for (field, value) in [(app.textFields["Host"], "127.0.0.1"), (app.textFields["Username"], "fixture-user"),
                               (app.secureTextFields["Password"], "fixture-password")] {
            if !field.isHittable { app.collectionViews.firstMatch.swipeUp() }
            XCTAssertTrue(field.isHittable)
            field.tap()
            field.typeText(value + "\n")
        }
        app.buttons["Connect"].tap()
        let alert = app.alerts["Connect Using Telnet?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Connect"].tap()
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", "Fixture shell ready"),
                                               object: app.textViews["native-terminal-output"])
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed)
        app.terminate()
    }

    // 追加フォームから保存し、ホスト行を一度押すだけでサーバーのログイン後の出力が届くことを確かめる。
    @MainActor
    func testSavedTelnetHostLogsInWithOneTap() throws {
        guard let portNumber = ProcessInfo.processInfo.environment["INSTERM_TELNET_UI_PORT"] else {
            throw XCTSkip("Run Scripts/test-ssh-regression.sh with --telnet-login.")
        }
        let app = launchHome()
        app.buttons["hosts-add"].tap()
        let form = app.navigationBars["Add Host"]
        XCTAssertTrue(form.waitForExistence(timeout: 5))
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Connection Method")).firstMatch.tap()
        app.buttons["Telnet"].tap()

        let port = app.textFields["Port"]
        port.tap()
        port.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2) + portNumber)
        for (field, value) in [(app.textFields["Host"], "127.0.0.1"), (app.textFields["Username"], "fixture-user"),
                               (app.secureTextFields["Password"], "fixture-password")] {
            if !field.isHittable { app.collectionViews.firstMatch.swipeUp() }
            XCTAssertTrue(field.isHittable)
            field.tap()
            field.typeText(value + "\n")
        }
        let autoLogin = app.switches["Save Password and Log In Automatically"]
        app.collectionViews.firstMatch.swipeUp()
        XCTAssertTrue(autoLogin.isHittable)
        autoLogin.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        if autoLogin.value as? String == "0" { autoLogin.tap() }
        XCTAssertEqual(autoLogin.value as? String, "1")
        form.buttons["Save"].tap()

        // 保存シートの閉じるアニメーションが終わってから、背景のホスト行を押す。
        let row = app.buttons["saved-ssh-connection-row"].firstMatch
        // OSのパスワード保存提案が表示された場合は閉じ、Instermの保存だけを検証する。
        let dismissLabel = NSPredicate(format: "label IN %@", ["今はしない", "Not Now"])
        let appDismiss = app.buttons.matching(dismissLabel).firstMatch
        let springboardDismiss = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            .buttons.matching(dismissLabel).firstMatch
        if appDismiss.waitForExistence(timeout: 5) {
            appDismiss.tap()
        } else if !row.isHittable, springboardDismiss.waitForExistence(timeout: 5) {
            springboardDismiss.tap()
        }
        let readyToTap = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: row)
        guard XCTWaiter.wait(for: [readyToTap], timeout: 10) == .completed else {
            XCTFail("Saved host row is not tappable. " + app.debugDescription)
            return
        }
        XCTAssertFalse(form.exists, app.debugDescription)
        row.tap()
        let terminal = app.textViews["native-terminal-output"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", "Fixture shell ready"),
                                               object: terminal)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed)
        XCTAssertFalse(app.alerts["Connect Using Telnet?"].exists)
        app.buttons["Terminal Settings"].tap()
        app.buttons["terminal-disconnect"].tap()
        app.alerts["Disconnect from this host?"].buttons["Disconnect"].tap()
    }

    // SFTPはSSHと同じホスト鍵確認を表示し、承認後は端末ではなくファイル一覧を開く。
    @MainActor
    func testTerminalOpensSFTPAndReturnsToSameShell() throws {
        guard ProcessInfo.processInfo.environment["INSTERM_TERMINAL_SFTP_TEST"] == "1" else {
            throw XCTSkip("Run Scripts/test-ssh-regression.sh with --terminal-sftp.")
        }
        let fixture = try XCTUnwrap(ProcessInfo.processInfo.environment["INSTERM_SSH_TEST_FIXTURE"])
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments += ["-AppleLanguages", "(en)", "-skip-advertising-for-ui-tests", "-seed-native-terminal-simulator-fixture"]
        app.launchEnvironment["INSTERM_SSH_TEST_FIXTURE"] = fixture
        app.launch()
        XCTAssertTrue(app.buttons["hosts-quick-connect"].waitForExistence(timeout: 15))
        openSSHSetup(in: app)
        app.buttons["quick-connect-submit"].tap()
        let trust = app.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Trust and Connect", "信頼して接続"])).firstMatch
        XCTAssertTrue(trust.waitForExistence(timeout: 15))
        trust.tap()

        let terminal = app.textViews["native-terminal-output"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 15))
        let input = app.textFields["native-terminal-input"]
        func expectOutput(_ value: String) {
            let output = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", value), object: terminal)
            XCTAssertEqual(XCTWaiter.wait(for: [output], timeout: 12), .completed)
        }
        input.tap()
        input.typeText("before-sftp\n")
        expectOutput("Input received: before-sftp")

        app.buttons["terminal-settings"].tap()
        app.buttons["terminal-open-sftp"].tap()
        XCTAssertTrue(app.staticTexts["terminal-sftp-example.txt"].waitForExistence(timeout: 15))
        app.buttons["sftp-close"].tap()
        expectOutput("Input received: before-sftp")
        input.tap()
        input.typeText("after-sftp\n")
        expectOutput("Input received: after-sftp")
    }

    @MainActor
    func testQuickConnectOpensSFTPFiles() throws {
        guard ProcessInfo.processInfo.environment["INSTERM_SFTP_TEST"] == "1" else {
            throw XCTSkip("Run Scripts/test-ssh-regression.sh with --sftp.")
        }
        let fixture = try XCTUnwrap(ProcessInfo.processInfo.environment["INSTERM_SSH_TEST_FIXTURE"])
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments += ["-AppleLanguages", "(en)", "-skip-advertising-for-ui-tests", "-seed-native-terminal-simulator-fixture"]
        app.launchEnvironment["INSTERM_SSH_TEST_FIXTURE"] = fixture
        app.launch()
        XCTAssertTrue(app.buttons["hosts-quick-connect"].waitForExistence(timeout: 10))
        openSSHSetup(in: app)

        let picker = app.buttons["connection-method"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.tap()
        XCTAssertFalse(app.buttons["SFTP"].exists)
        app.buttons["SSH"].tap()
        app.buttons["quick-connect-actions"].tap()
        app.buttons["quick-connect-open-sftp"].tap()
        let trust = app.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Trust and Connect", "信頼して接続"])).firstMatch
        XCTAssertTrue(trust.waitForExistence(timeout: 15))
        trust.tap()
        XCTAssertTrue(app.staticTexts["sftp-example.txt"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.textViews["native-terminal-output"].exists)
        XCTAssertTrue(app.buttons["sftp-upload"].exists)

        // フォルダへ移動して親に戻り、サーバー上のファイルを選ぶと保存先選択画面が直接開くことを確認する。
        app.staticTexts["sftp-folder"].tap()
        XCTAssertTrue(app.buttons["sftp-parent-folder"].waitForExistence(timeout: 8))
        app.buttons["sftp-parent-folder"].tap()
        let file = app.staticTexts["sftp-example.txt"]
        XCTAssertTrue(file.waitForExistence(timeout: 8))
        file.tap()
        let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "キャンセル"])).firstMatch
        // ファイルプロバイダは別プロセスで起動する。初回の表示にはアプリ内の遷移より時間がかかる。
        XCTAssertTrue(cancel.waitForExistence(timeout: 30))
        cancel.tap()
        XCTAssertTrue(file.waitForExistence(timeout: 8))

        // 同じSFTP専用サーバーをSSHホストとして保存し、長押しからも対話シェルを要求せずに開く。
        app.buttons["sftp-close"].tap()
        let add = app.buttons["hosts-add"]
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        add.tap()
        let displayName = app.textFields["host-display-name"]
        XCTAssertTrue(displayName.waitForExistence(timeout: 8))
        displayName.tap()
        displayName.typeText("Saved SFTP fixture\n")
        app.buttons["host-save"].tap()

        let saved = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Saved SFTP fixture")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 8))
        saved.press(forDuration: 0.8)
        app.buttons["saved-host-open-sftp"].tap()
        XCTAssertTrue(app.navigationBars["Saved SFTP fixture"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["sftp-example.txt"].waitForExistence(timeout: 12))
        XCTAssertFalse(app.textViews["native-terminal-output"].exists)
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
        let setupTitle = app.navigationBars["Quick Connect"].staticTexts["Quick Connect"]
        let serverHeading = app.staticTexts["connection-details-heading"]
        XCTAssertGreaterThanOrEqual(serverHeading.frame.minY, setupTitle.frame.maxY)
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
        XCTAssertTrue(banner.waitForExistence(timeout: 5))
        // キーボードからの文字入力とは別に、端末の長押しメニューの貼り付け経由で複数の言語を送る。
        // 「Input received:」はテストサーバーが付けるため、入力中のエコーだけでは合格しない。
        let specialKeys = app.scrollViews["native-terminal-keys"]
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.2)).press(forDuration: 0.8)
        let paste = app.menuItems["Paste"]
        XCTAssertTrue(paste.waitForExistence(timeout: 5))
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
        let panel = app.scrollViews["terminal-settings-panel"]
        for _ in 0..<3 where !textColor.isHittable { panel.swipeUp() }
        XCTAssertTrue(textColor.isHittable)
        textColor.tap()
        for _ in 0..<3 where !backgroundColor.isHittable { panel.swipeUp() }
        XCTAssertTrue(backgroundColor.isHittable)
        backgroundColor.tap()
        for identifier in ["terminal-text-size", "terminal-text-color", "terminal-background-color"] {
            XCTAssertTrue(app.descendants(matching: .any).matching(identifier: identifier).firstMatch.exists)
        }

        // 文字コードは展開するまで隠れ、開くと入出力の行を個別に識別できる。
        XCTAssertFalse(app.staticTexts["Input Encoding"].exists)
        XCTAssertFalse(app.staticTexts["Output Encoding"].exists)
        let advanced = app.buttons["terminal-advanced-settings"]
        if !advanced.isHittable { panel.swipeUp() }
        advanced.tap()
        if !app.staticTexts["Output Encoding"].isHittable { panel.swipeUp() }
        XCTAssertTrue(app.staticTexts["Input Encoding"].exists)
        XCTAssertTrue(app.staticTexts["Output Encoding"].exists)
        // 入力と出力を別々に切り替え、SSH上の生バイトと画面に返る多言語文字列を照合する。
        for label in ["Input Encoding", "Output Encoding"] {
            let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
            // iPadのポップオーバーで表示済みの行もisHittableが偽になる場合がある。
            // 表示枠内にある行だけをタップし、実際にメニューが開いたことを次の検証で確認する。
            XCTAssertTrue(picker.exists, label)
            for _ in 0..<3 where !panel.frame.contains(picker.frame) { panel.swipeUp() }
            XCTAssertTrue(panel.frame.contains(picker.frame), app.debugDescription)
            picker.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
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
        XCTAssertGreaterThanOrEqual(keyboardToggle.frame.minX, keyStrip.frame.maxX)
        XCTAssertFalse(keyStrip.buttons["native-terminal-keyboard-toggle"].exists)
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

        // クイック接続を切断すると、フォームを重ねたままにせずホスト一覧へ戻る。
        XCUIDevice.shared.orientation = .portrait
        app.buttons["Terminal Settings"].tap()
        app.buttons["terminal-disconnect"].tap()
        app.alerts["Disconnect from this host?"].buttons["Disconnect"].tap()
        XCTAssertTrue(app.buttons["hosts-quick-connect"].waitForExistence(timeout: 5))
        XCTAssertTrue(banner.waitForExistence(timeout: 5))
    }
}
