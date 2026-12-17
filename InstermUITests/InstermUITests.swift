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
        // 接続先の応答に依存せず、実際のフォームとターミナルの切り替えを確認する。
        let app = launchHome(simulatesSSH: true)
        func connect(_ name: String) {
            openSSHSetup(in: app)
            // 固定IDを優先し、IDのない入力欄は端末の日本語・英語どちらでも特定する。
            let username = app.textFields.matching(NSPredicate(format: "label IN %@", ["Username", "ユーザ名"])).firstMatch
            let password = app.secureTextFields.matching(NSPredicate(format: "label IN %@", ["Password", "パスワード"])).firstMatch
            for (field, value) in [(app.textFields["connection-host-field"], name), (username, "demo"), (password, "demo")] {
                XCTAssertTrue(field.waitForExistence(timeout: 5))
                field.tap()
                field.typeText(value + "\n")
            }
            app.buttons["quick-connect-submit"].tap()
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 8))
            XCTAssertTrue(app.textViews["native-terminal-output"].waitForExistence(timeout: 5))
            // iOSのパスワード保存確認は画面遷移の後に遅れて出ることがある。
            // ターミナルへ入力する前に、アプリとシステムの両方で確認を閉じる。
            let label = NSPredicate(format: "label ==[c] %@ OR label == %@", "Not Now", "今はしない")
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let dismissButtons = [app, springboard].map { $0.buttons.matching(label).firstMatch }
            let prompt = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                dismissButtons.contains { $0.exists && $0.isHittable }
            }, object: nil)
            if XCTWaiter.wait(for: [prompt], timeout: 8) == .completed {
                dismissButtons.first { $0.exists && $0.isHittable }?.tap()
            }
        }
        // 表示の変化を後から確認できるよう、成功時も各スクリーンショットをテスト結果に残す。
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
        // ソフトウェアキーボードを閉じ、入力中の画面からナビゲーションに操作を戻す。
        if app.keyboards.firstMatch.exists {
            app.buttons["native-terminal-keyboard-toggle"].tap()
        }
        let back = app.navigationBars["build.example"].buttons["BackButton"]
        XCTAssertEqual(XCTWaiter.wait(for: [
            XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: back)
        ], timeout: 5), .completed)
        back.tap()
        XCTAssertTrue(app.buttons["open-sessions"].waitForExistence(timeout: 5))

        // 2件目を開いた後に最初の接続へ戻り、入力した内容が他の端末と混ざっていないことを確認する。
        connect("monitor.example")
        let firstTab = app.buttons["build.example"]
        XCTAssertTrue(firstTab.waitForExistence(timeout: 5))
        capture("02-two-sessions")
        firstTab.tap()
        XCTAssertTrue(app.navigationBars["build.example"].waitForExistence(timeout: 5))
        XCTAssertTrue((app.textViews["native-terminal-output"].value as? String)?.contains("build output") == true)
        capture("01-switched-session")

        // ホーム画面へ移動してからアプリを再アクティブ化し、同じ端末に戻ることを確認する。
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

        // 選択中の1件を切断し、別の接続が画面に残ることを確認する。
        app.buttons["terminal-settings"].tap()
        app.buttons["terminal-disconnect"].tap()
        let disconnect = app.alerts.firstMatch.buttons.matching(
            NSPredicate(format: "label IN %@", ["Disconnect", "接続を終了"])
        ).firstMatch
        XCTAssertTrue(disconnect.waitForExistence(timeout: 5))
        disconnect.tap()
        XCTAssertTrue(app.navigationBars["monitor.example"].waitForExistence(timeout: 5))
        capture("04-other-session-remains")

        app.navigationBars["monitor.example"].buttons.firstMatch.tap()
        app.buttons["hosts-add"].tap()
        // このテストでは設定への導線を確認する。tmuxサーバーへの再接続は別の検証で扱う。
        let tmux = app.switches.matching(
            NSPredicate(format: "label IN %@", ["Resume work with tmux", "tmuxで作業を再開"])
        ).firstMatch
        for _ in 0..<3 where !tmux.isHittable { app.collectionViews.firstMatch.swipeUp() }
        XCTAssertTrue(tmux.isHittable)
        capture("05-tmux-setting")
    }

    // 記録中にiPadの詳細列をログ一覧へ切り替えても、同じ端末に戻って記録を停止できる。
    @MainActor
    func testIPadOpensLogListWhileRecording() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        let app = launchHome(simulatesSSH: true)
        XCUIDevice.shared.orientation = .landscapeLeft
        openSSHSetup(in: app)
        for (field, value) in [(app.textFields["Host"], "log-navigation.example"),
                               (app.textFields["Username"], "demo"),
                               (app.secureTextFields["Password"], "demo")] {
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.tap()
            field.typeText(value + "\n")
        }
        app.buttons["Connect"].tap()
        let terminal = app.navigationBars["log-navigation.example"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        let passwordPrompt = app.buttons.matching(NSPredicate(format: "label IN %@", ["今はしない", "Not Now"])).firstMatch
        if passwordPrompt.waitForExistence(timeout: 3) { passwordPrompt.tap() }

        terminal.buttons["Terminal Settings"].tap()
        app.buttons["terminal-log"].tap()
        app.buttons["Record from Now"].tap()
        XCTAssertTrue(app.staticTexts["Recording Terminal Log"].exists || app.buttons["Stop Recording"].exists)

        // 最初のタップでiPadのポップオーバーが閉じる場合も、同じ管理ボタンからログ一覧を開く。
        let more = app.buttons["hosts-management"]
        let logs = app.buttons["Terminal Logs"]
        more.tap()
        if !logs.waitForExistence(timeout: 2) { more.tap() }
        XCTAssertTrue(logs.waitForExistence(timeout: 5))
        logs.tap()
        XCTAssertTrue(app.navigationBars["Terminal Logs"].waitForExistence(timeout: 8))

        app.buttons["open-sessions"].tap()
        app.buttons["log-navigation.example"].tap()
        XCTAssertTrue(terminal.waitForExistence(timeout: 8))
        terminal.buttons["Terminal Settings"].tap()
        app.buttons["terminal-log"].tap()
        XCTAssertTrue(app.buttons["Stop Recording"].waitForExistence(timeout: 5))
        app.buttons["Stop Recording"].tap()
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

    // フォルダへの移動と削除を画面から行い、ホストが一覧直下に戻ることを確認する。
    @MainActor
    func testDeletingHostFolderReturnsHostToMainList() {
        let app = launchHome()
        app.buttons["hosts-add"].tap()
        fillHostForm(in: app, name: "Folder Test Host")
        app.navigationBars["Add Host"].buttons["Save"].tap()

        app.buttons["hosts-management"].tap()
        app.buttons["New Folder"].tap()
        let editor = app.alerts["New Folder"]
        let name = editor.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Lab Folder")
        editor.buttons["Save"].tap()

        let host = app.buttons["saved-ssh-connection-row"].firstMatch
        XCTAssertTrue(host.waitForExistence(timeout: 5))
        host.press(forDuration: 0.8)
        app.buttons["Move to Folder"].firstMatch.tap()
        app.buttons["Lab Folder"].firstMatch.tap()

        // フォルダを開くまでホストが一覧の直下に現れないことを確かめる。
        let folder = app.staticTexts["Lab Folder"].firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 5))
        XCTAssertFalse(host.exists)
        folder.tap()
        XCTAssertTrue(host.waitForExistence(timeout: 5))

        folder.press(forDuration: 0.8)
        app.buttons["Delete"].firstMatch.tap()
        let confirmation = app.buttons["Delete"].firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.tap()
        XCTAssertTrue(host.waitForExistence(timeout: 5))
        XCTAssertFalse(folder.exists)
        XCTAssertTrue(host.label.contains("Folder Test Host"))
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
        app.buttons["Import Private Key"].tap()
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
        // 一覧行はダイアログより先に操作可能になることがある。保存確認の出現を先に待つ。
        if appDismiss.waitForExistence(timeout: 5) {
            appDismiss.tap()
        } else if !row.isHittable, springboardDismiss.waitForExistence(timeout: 5) {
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
        let disconnect = app.buttons["terminal-disconnect"]
        terminalTitle.buttons["Terminal Settings"].tap()
        disconnect.tap()
        let confirmation = app.alerts["Disconnect from this host?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.buttons["Cancel"].tap()
        XCTAssertTrue(terminalTitle.exists)
        terminalTitle.buttons["Terminal Settings"].tap()
        disconnect.tap()
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.buttons["Disconnect"].tap()
        XCTAssertTrue(terminalTitle.waitForNonExistence(timeout: 5))
        XCTAssertTrue(banner.waitForExistence(timeout: 5))
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        // スクロールやタップを挟まず、広告を表示した一覧に戻った直後の余白を比較する。
        XCTAssertEqual(row.frame.minY - title.frame.maxY, initialGap, accuracy: 3)
        // 接続試験で登録したホストは長押しメニューから後片付けする。スワイプ削除は登録・編集のテストで検証する。
        row.press(forDuration: 0.8)
        let delete = app.buttons["Delete"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        delete.tap()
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

        let header = app.staticTexts["connection-details-heading"]
        XCTAssertTrue(header.isHittable)
        header.tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))

        XCUIDevice.shared.orientation = .landscapeLeft
        port.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertFalse(app.buttons["Done"].exists)
        }

        // 横向きでも見出しが表示されていれば、同じタップ操作で閉じられることを確かめる。
        // 画面が狭く見出しが隠れる場合は、フォーカス中の入力欄のすぐ上にあるラベルを使う。
        if header.isHittable && app.frame.contains(CGPoint(x: header.frame.midX, y: header.frame.midY)) {
            header.tap()
        } else {
            port.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0))
                .withOffset(CGVector(dx: 0, dy: -10)).tap()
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

        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
        // 使用中の依存の詳細を開き、配布元と同梱されたライセンス本文を確認する。
        for name in ["SwiftTerm", "LicenseList"] {
            XCTAssertFalse(app.staticTexts[name].exists, "Unexpected license row: \(name)")
        }
        for name in ["GoogleMobileAds", "GoogleUserMessagingPlatform", "libssh2", "OpenSSL"] {
            let row = app.staticTexts[name]
            for _ in 0..<3 where !row.isHittable {
                app.swipeUp()
            }
            XCTAssertTrue(row.isHittable, "Missing license row: \(name)")
            row.tap()
            let detail = app.navigationBars[name]
            XCTAssertTrue(detail.waitForExistence(timeout: 5))
            XCTAssertTrue(app.links["Source"].exists)
            XCTAssertTrue(app.staticTexts["library-license-text"].exists)
            detail.buttons.firstMatch.tap()
            XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
        }
    }

    @MainActor
    func launchHome(simulatesSSH: Bool = false, delaysSSH: Bool = false, showsTestBanner: Bool = false, arguments: [String] = []) -> XCUIApplication {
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
    func openSSHSetup(in app: XCUIApplication) {
        app.buttons["hosts-quick-connect"].tap()
        XCTAssertTrue(app.buttons["quick-connect-submit"].waitForExistence(timeout: 8))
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
