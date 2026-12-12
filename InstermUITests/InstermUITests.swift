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

    // 2件の接続を開き、入力した文字がアプリ復帰後も元の端末に残ることを確認する。
    @MainActor
    func testParallelSessionsRemainAfterReturningHome() {
        let app = launchHome(simulatesSSH: true)
        func connect(_ name: String) {
            openSSHSetup(in: app)
            for (field, value) in [(app.textFields["Host"], name), (app.textFields["Username"], "demo"),
                                   (app.secureTextFields["Password"], "demo")] {
                XCTAssertTrue(field.waitForExistence(timeout: 5))
                field.tap()
                field.typeText(value + "\n")
            }
            app.buttons["Connect"].tap()
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 8))
            XCTAssertTrue(app.textViews["native-terminal-output"].waitForExistence(timeout: 5))
            // iOSの保存確認が出たときはタブや端末への入力が遮られるため閉じる。
            let label = NSPredicate(format: "label IN %@", ["今はしない", "Not Now"])
            let dismiss = app.buttons.matching(label).firstMatch
            if dismiss.waitForExistence(timeout: 3) { dismiss.tap() }
        }
        func capture(_ name: String) {
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        connect("build.example")
        let input = app.textFields["native-terminal-input"]
        input.tap()
        input.typeText("build output")
        app.navigationBars["build.example"].buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["open-sessions"].waitForExistence(timeout: 5))

        connect("monitor.example")
        let firstTab = app.buttons["build.example"]
        XCTAssertTrue(firstTab.waitForExistence(timeout: 5))
        capture("02-two-sessions")
        firstTab.tap()
        XCTAssertTrue(app.navigationBars["build.example"].waitForExistence(timeout: 5))
        XCTAssertTrue((app.textViews["native-terminal-output"].value as? String)?.contains("build output") == true)
        capture("01-switched-session")

        XCUIDevice.shared.press(.home)
        let background = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.state == .runningBackground || app.state == .runningBackgroundSuspended
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [background], timeout: 8), .completed)
        // 撮影だけはホーム画面のアニメーションが終わってから行う。
        Thread.sleep(forTimeInterval: 1)
        capture("03-background")
        app.activate()
        XCTAssertTrue(app.navigationBars["build.example"].exists)
        XCTAssertTrue((app.textViews["native-terminal-output"].value as? String)?.contains("build output") == true)

        app.buttons["terminal-disconnect"].tap()
        app.alerts["Disconnect from this host?"].buttons["Disconnect"].tap()
        XCTAssertTrue(app.navigationBars["monitor.example"].waitForExistence(timeout: 5))
        capture("04-other-session-remains")

        app.navigationBars["monitor.example"].buttons.firstMatch.tap()
        app.buttons["hosts-add"].tap()
        let tmux = app.switches["Resume work with tmux"]
        for _ in 0..<3 where !tmux.isHittable { app.collectionViews.firstMatch.swipeUp() }
        XCTAssertTrue(tmux.isHittable)
        capture("05-tmux-setting")
    }

    // ホストを登録していなくても、ホームから信頼記録の管理画面を開けることを確認する。
    @MainActor
    func testHomeOpensKnownHosts() {
        // 信頼記録は起動引数で一時的に与える。実際のサーバーや端末の信頼記録には触れない。
        let app = launchHome(arguments: ["-seed-known-host-for-navigation-test"])
        openManagement("Known Hosts", in: app)
        let knownHosts = app.navigationBars["Known Hosts"]
        XCTAssertTrue(knownHosts.waitForExistence(timeout: 5))
        let host = app.staticTexts["navigation.example"]
        XCTAssertTrue(host.waitForExistence(timeout: 5))
        host.tap()

        let detail = app.navigationBars["Host Key"]
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        detail.buttons.firstMatch.tap()
        XCTAssertTrue(knownHosts.waitForExistence(timeout: 5))
        XCTAssertTrue(host.isHittable)
        knownHosts.buttons.firstMatch.tap()
        XCTAssertTrue(knownHosts.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["hosts-quick-connect"].isHittable)
    }

    // 保存したプロフィールを一覧から開き直し、編集か削除かを選べることを確認する。
    @MainActor
    func testSavedSSHConnectionCanBeCreatedEditedAndDeleted() {
        let app = launchHome()
        XCTAssertTrue(app.staticTexts["No Hosts"].waitForExistence(timeout: 5))
        app.buttons["hosts-add"].tap()

        let (name, host, user) = fillHostForm(in: app, name: "Work Bench")
        XCTAssertFalse(app.buttons["Connect"].exists)
        app.navigationBars["Add Host"].buttons["Save"].tap()

        XCTAssertTrue(app.navigationBars["Hosts"].waitForExistence(timeout: 5), app.debugDescription)
        let row = app.buttons["saved-ssh-connection-row"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(row.label.contains("Work Bench"))
        row.tap()
        // 資格情報がなければ入力フォームを開かず、エラーを閉じると一覧に戻る。
        let connectionError = app.alerts["Connection Error"]
        XCTAssertTrue(connectionError.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Connect"].exists)
        XCTAssertFalse(app.buttons["Save"].exists)
        XCTAssertTrue(connectionError.buttons["Edit Host"].exists)
        connectionError.buttons["Cancel"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        // 長押しだけでは遷移せず、メニューの編集を選んだときに編集画面を開く。
        row.press(forDuration: 0.8)
        let edit = app.buttons["Edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars["Edit Host"].exists)
        edit.tap()
        let editSheet = app.navigationBars["Edit Host"]
        XCTAssertTrue(editSheet.waitForExistence(timeout: 5))
        XCTAssertTrue(editSheet.buttons["Cancel"].exists)
        XCTAssertEqual(host.value as? String, "example.invalid")
        XCTAssertEqual(user.value as? String, "test-user")
        name.tap()
        name.typeText(" 2\n")
        XCTAssertFalse(app.buttons["Connect"].exists)
        app.navigationBars["Edit Host"].buttons["Save"].tap()

        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(row.label.contains("Work Bench 2"))
        row.swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        app.sheets.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["No Hosts"].waitForExistence(timeout: 5))
    }

    // ホストの入力途中でも、鍵一覧から登録を始めて下書きに戻れることを確認する。
    @MainActor
    func testHostPrivateKeySelectionOpensListAndRegistration() {
        let app = launchHome(showsTestBanner: true)
        XCTAssertTrue(app.staticTexts["Test banner"].waitForExistence(timeout: 5))
        app.buttons["hosts-add"].tap()

        let host = app.textFields["Host"]
        XCTAssertTrue(host.waitForExistence(timeout: 5))
        host.tap()
        host.typeText("example.invalid\n")

        let method = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Authentication Method")).firstMatch
        if !method.isHittable { app.collectionViews.firstMatch.swipeUp() }
        method.tap()
        app.buttons["Public Key"].tap()
        let picker = app.buttons["host-private-key-selection"]
        if !picker.isHittable { app.collectionViews.firstMatch.swipeUp() }
        picker.tap()

        let list = app.navigationBars["Keychain"]
        XCTAssertTrue(list.waitForExistence(timeout: 5))
        list.buttons["Add Private Key"].tap()
        let editor = app.navigationBars["Add Private Key"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Choose Private Key"].exists)
        editor.buttons["Cancel"].tap()

        XCTAssertTrue(list.waitForExistence(timeout: 5))
        list.buttons.firstMatch.tap()
        XCTAssertTrue(host.waitForExistence(timeout: 5))
        XCTAssertEqual(host.value as? String, "example.invalid")
        // シートをキャンセルすると、途中まで入力したホストは一覧に追加されない。
        app.navigationBars["Add Host"].buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Hosts"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["saved-ssh-connection-row"].exists)
    }

    // 保存パスワードがあるときは、行を押したあとの「接続」操作を要求しない。
    @MainActor
    func testSavedSSHConnectionStartsWithRememberedPassword() {
        let app = launchHome(simulatesSSH: true, delaysSSH: true, showsTestBanner: true)
        app.buttons["hosts-add"].tap()

        fillHostForm(in: app, name: "One Tap")
        let form = app.collectionViews.firstMatch
        let password = app.secureTextFields["Password"]
        if !password.isHittable { form.swipeUp() }
        password.tap()
        password.typeText("test-only-password\n")
        let remember = app.switches["Save Password"]
        // バナー付きのフォームでは右端の操作部まで表示されるよう、先に最下部へ移動する。
        form.swipeUp()
        XCTAssertTrue(remember.isHittable)
        remember.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        if remember.value as? String == "0" {
            // OSのフォーム行の余白はバージョンで異なるため、行の標準タップも試す。
            remember.tap()
        }
        XCTAssertEqual(remember.value as? String, "1")
        app.navigationBars["Add Host"].buttons["Save"].tap()

        let row = app.buttons["saved-ssh-connection-row"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)

        // iOSのパスワード保存ダイアログはアプリのシートとは別に表示され、背後のホスト行を遮る。
        // アプリとSpringBoardの両方を探し、ダイアログが出た場合だけ閉じてから行を操作する。
        let dismissLabel = NSPredicate(format: "label IN %@", ["今はしない", "Not Now"])
        let appDismiss = app.buttons.matching(dismissLabel).firstMatch
        let springboardDismiss = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            .buttons.matching(dismissLabel).firstMatch
        let readyToConnect = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            row.isHittable || appDismiss.isHittable || springboardDismiss.isHittable
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [readyToConnect], timeout: 8), .completed, app.debugDescription)
        if appDismiss.isHittable {
            appDismiss.tap()
        } else if springboardDismiss.isHittable {
            springboardDismiss.tap()
        }
        let rowIsHittable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: row)
        XCTAssertEqual(XCTWaiter.wait(for: [rowIsHittable], timeout: 8), .completed, app.debugDescription)
        let banner = app.staticTexts["Test banner"]
        XCTAssertTrue(banner.waitForExistence(timeout: 5))
        let title = app.navigationBars["Hosts"]
        let initialGap = row.frame.minY - title.frame.maxY
        XCTAssertGreaterThanOrEqual(initialGap, 0)
        row.tap()
        // 接続中も一覧に留まり、同じ行のタップで取り消せることを確認する。
        XCTAssertTrue(app.navigationBars["Hosts"].exists)
        XCTAssertEqual(row.value as? String, "Connecting...")
        row.tap()
        XCTAssertTrue(app.navigationBars["Hosts"].exists)
        XCTAssertNotEqual(row.value as? String, "Connecting...")
        XCTAssertFalse(app.textViews["native-terminal-output"].exists)

        row.tap()
        // プレビューのセッションを使う。実サーバーにテスト用パスワードは送らない。
        XCTAssertTrue(app.textViews["native-terminal-output"].waitForExistence(timeout: 10), app.debugDescription)

        XCTAssertTrue(banner.waitForExistence(timeout: 5))
        // 開閉ボタンは端末の下にある。ナビゲーションバーに残っていないことも確認する。
        let keyboardButton = app.buttons["native-terminal-keyboard-toggle"]
        XCTAssertTrue(keyboardButton.isHittable)
        XCTAssertFalse(app.navigationBars["One Tap"].buttons["terminal-navigation-keyboard-toggle"].exists)
        XCTAssertGreaterThan(keyboardButton.frame.midY, app.navigationBars["One Tap"].frame.maxY)
        // 保存済み接続ではアドレスと異なる表示名をターミナルのタイトルに使う。
        let terminalTitle = app.navigationBars["One Tap"]
        XCTAssertTrue(terminalTitle.exists)
        // キャンセルでは接続を保ち、終了を選んだときだけホスト一覧へ戻る。
        let disconnect = terminalTitle.buttons["terminal-disconnect"]
        disconnect.tap()
        let confirmation = app.alerts["Disconnect from this host?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.buttons["Cancel"].tap()
        XCTAssertTrue(terminalTitle.exists)
        disconnect.tap()
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.buttons["Disconnect"].tap()
        XCTAssertTrue(terminalTitle.waitForNonExistence(timeout: 5))
        XCTAssertTrue(banner.waitForExistence(timeout: 5))
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        // スクロールやタップを挟まず、広告を表示した一覧に戻った直後の余白を比較する。
        XCTAssertEqual(row.frame.minY - title.frame.maxY, initialGap, accuracy: 3)
        row.swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        app.sheets.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["No Hosts"].waitForExistence(timeout: 5))
    }

    // SSH設定から戻った後も、もう一方のホーム項目からアプリ情報へ移動できることを確認する。
    @MainActor
    func testHomeNavigatesToSSHSetupAndAbout() {
        let app = launchHome()
        XCTAssertTrue(app.buttons["hosts-quick-connect"].isHittable)
        XCTAssertTrue(app.buttons["hosts-management"].isHittable)

        // 検索欄を出すためのスクロールを挟まず、各画面から戻ったときに操作できるか確認する。
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.isHittable)
        openSSHSetup(in: app)
        app.navigationBars["Quick Connect"].buttons.firstMatch.tap()
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertTrue(search.isHittable)
        for name in ["About App", "Keychain", "Known Hosts"] {
            openManagement(name, in: app)
            let destination = app.navigationBars[name]
            XCTAssertTrue(destination.waitForExistence(timeout: 5), name)
            // 管理一覧自身でも、スクロールせずに検索を始められる。
            if name != "About App" {
                XCTAssertTrue(search.isHittable, name)
            }
            destination.buttons.firstMatch.tap()
            XCTAssertTrue(search.waitForExistence(timeout: 5), name)
            XCTAssertTrue(search.isHittable, name)
        }
    }

    // 独自のジェスチャー処理を使わず、画面左端からのスワイプでホームに戻れることを確認する。
    @MainActor
    func testScreenEdgeSwipeReturnsFromQuickConnectToHome() {
        let app = launchHome()
        openSSHSetup(in: app)

        // 通常のフォーム内スクロールと区別するため、画面の左端から水平に動かす。
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.4))
        let destination = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.4))
        edge.press(forDuration: 0.05, thenDragTo: destination)

        XCTAssertTrue(app.navigationBars["Quick Connect"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["hosts-quick-connect"].isHittable)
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
        let title = app.navigationBars["Hosts"]
        let section = app.buttons["hosts-quick-connect"]
        XCTAssertTrue(banner.waitForExistence(timeout: 10))
        XCTAssertTrue(title.exists)
        XCTAssertTrue(section.isHittable)
        XCTAssertLessThanOrEqual(banner.frame.maxY, title.frame.minY)
        // 検索欄がナビゲーションバーの一部として表示されるため、その下端も一覧の比較基準に含める。
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.isHittable)
        let gap = section.frame.minY - max(title.frame.maxY, search.frame.maxY)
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
        XCTAssertTrue(app.navigationBars["Quick Connect"].exists)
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
        XCTAssertTrue(app.navigationBars["Quick Connect"].exists)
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

        let header = app.staticTexts["Connection Details"]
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
        openManagement("About App", in: app)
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
        let setupTitle = app.navigationBars["Quick Connect"].staticTexts["Quick Connect"]
        let serverHeading = app.staticTexts["Connection Details"]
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
        app.buttons["terminal-disconnect"].tap()
        app.alerts["Disconnect from this host?"].buttons["Disconnect"].tap()
        XCTAssertTrue(app.buttons["hosts-quick-connect"].waitForExistence(timeout: 5))
        XCTAssertTrue(banner.waitForExistence(timeout: 5))
    }

    @MainActor
    private func launchHome(simulatesSSH: Bool = false, delaysSSH: Bool = false, showsTestBanner: Bool = false, arguments: [String] = []) -> XCUIApplication {
        // 起動スナップショットの横向き設定を、操作シナリオへ持ち越さない。
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        // ラベルを英語に固定し、広告や同意フォームの通信からテストを切り離す。
        app.launchArguments += ["-AppleLanguages", "(en)", "-skip-advertising-for-ui-tests"]
        if simulatesSSH { app.launchArguments.append("-use-preview-ssh-for-ui-tests") }
        if delaysSSH { app.launchArguments.append("-delay-preview-ssh-for-ui-tests") }
        if showsTestBanner { app.launchArguments.append("-simulate-delayed-banner-for-ui-tests") }
        app.launchArguments += arguments
        app.launch()
        XCTAssertTrue(app.buttons["hosts-quick-connect"].waitForExistence(timeout: 8))
        return app
    }

    // 同じ接続先を入力しておき、テストごとに登録・編集や自動接続の違いを確認できるようにする。
    @discardableResult
    @MainActor
    private func fillHostForm(in app: XCUIApplication, name: String) -> (XCUIElement, XCUIElement, XCUIElement) {
        let fields = (app.textFields["Host Name"], app.textFields["Host"], app.textFields["Username"])
        for (field, value) in [(fields.0, name), (fields.1, "example.invalid"), (fields.2, "test-user")] {
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.tap()
            field.typeText(value + "\n")
        }
        return fields
    }

    // 管理メニューはホームに共通の入口を持つため、各画面のUIテストも実際の操作と同じ経路を通る。
    @MainActor
    private func openManagement(_ title: String, in app: XCUIApplication) {
        app.buttons["hosts-management"].tap()
        let item = app.buttons[title]
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.tap()
    }

    @MainActor
    private func openSSHSetup(in app: XCUIApplication) {
        app.buttons["hosts-quick-connect"].tap()
        XCTAssertTrue(app.navigationBars["Quick Connect"].waitForExistence(timeout: 5))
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
