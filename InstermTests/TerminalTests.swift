//
//  TerminalTests.swift
//  InstermTests
//
//  Created by Yusuke Mori on 2026/12/14.
//

import UIKit
import XCTest

@testable import Insterm

extension InstermTests {
    @MainActor
    func testTerminalLogRecordsOnlyOutputReceivedAfterStart() throws {
        let log = TerminalLogModel()
        // 受信チャンクをまたいだANSI制御列は、保存する本文から除去する。
        log.append(Array("開始\u{1B}[3".utf8))
        log.append(Array("1m\r\n".utf8))
        log.start(title: "Regression")
        let url = try XCTUnwrap(log.recordingURL, log.errorMessage ?? "")
        defer {
            log.stop()
            try? FileManager.default.removeItem(at: url)
        }

        XCTAssertFalse(try TerminalLogModel.savedLogs().contains(url))
        log.append(Array("記録中\n".utf8))
        log.stop()
        log.append(Array("停止後\n".utf8))

        // 停止後の出力は履歴だけに残る。
        XCTAssertTrue(try TerminalLogModel.savedLogs().contains(url))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "記録中\n")
        XCTAssertEqual(String(decoding: log.snapshot, as: UTF8.self), "開始\n記録中\n停止後\n")
    }

    @MainActor
    func testExportedTerminalLogCopyIsListedWithTheSameContents() throws {
        let log = TerminalLogModel()
        log.append(Array("before export\n".utf8))
        let exported = log.snapshot
        // 保存先を選んでいる間に届いた出力は、書き出し済みのファイルや控えに混ぜない。
        log.append(Array("after export\n".utf8))

        let url = try TerminalLogModel.saveLog(exported, title: "Regression")
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(try TerminalLogModel.savedLogs().contains(url))
        XCTAssertEqual(try Data(contentsOf: url), Data("before export\n".utf8))
    }

    func testPrototypeTerminalDecodesFragmentedUTF8AndColorSequences() {
        var screen = TerminalScreenModel(columns: 8, rows: 2)
        let bytes = Array("\u{1B}[31m日A".utf8)
        // SSHの受信境界が、制御列や日本語のUTF-8の途中に来ても同じ結果になる。
        for byte in bytes { screen.feed([byte]) }
        XCTAssertEqual(screen.lines[0][0].text, "日")
        XCTAssertNil(screen.lines[0][1].text)
        XCTAssertEqual(screen.lines[0][2].text, "A")
        XCTAssertEqual(screen.lines[0][0].style.foreground, .indexed(1))
        XCTAssertEqual(screen.cursor.column, 3)
    }

    func testPrototypeTerminalUpdatesLinesAndRestoresPrimaryScreen() {
        var screen = TerminalScreenModel(columns: 8, rows: 3)
        screen.feed("prompt\r\nstatus".utf8)
        // カーソル位置指定と行末消去で、同じ行を短い内容に更新する。
        screen.feed("\u{1B}[2;1HOK\u{1B}[K".utf8)
        XCTAssertEqual(screen.lines[1].compactMap(\.text).joined(), "OK      ")

        screen.feed("\u{1B}[?1049hfull".utf8)
        XCTAssertTrue(screen.usesAlternateScreen)
        XCTAssertEqual(screen.lines[0].compactMap(\.text).joined(), "full    ")
        screen.resize(columns: 10, rows: 4)
        screen.feed("\u{1B}[?1049l".utf8)
        XCTAssertFalse(screen.usesAlternateScreen)
        XCTAssertEqual(screen.lines[0].compactMap(\.text).joined(), "prompt    ")
        XCTAssertEqual(screen.lines[1].compactMap(\.text).joined(), "OK        ")
    }

    func testPrototypeTerminalScrollsAndAnswersCursorQueries() {
        var screen = TerminalScreenModel(columns: 8, rows: 2)
        screen.feed("first\r\nsecond\r\nthird\u{1B}[6n".utf8)
        XCTAssertEqual(screen.history.first?.compactMap(\.text).joined(), "first   ")
        XCTAssertEqual(screen.lines[0].compactMap(\.text).joined(), "second  ")
        XCTAssertEqual(screen.lines[1].compactMap(\.text).joined(), "third   ")
        XCTAssertEqual(String(decoding: screen.takeResponses(), as: UTF8.self), "\u{1B}[2;6R")
        XCTAssertTrue(screen.takeResponses().isEmpty)
    }

    func testPrototypeTerminalIgnoresUnsupportedControlStrings() {
        var screen = TerminalScreenModel(columns: 16, rows: 2)
        // OSCを途中で分け、本文や終端が画面へ漏れないことを確認する。
        screen.feed("A\u{1B}]0;ignored".utf8)
        screen.feed("\u{1B}\\B".utf8)
        screen.feed(("\u{1B}[" + String(repeating: "1", count: 90) + "mC").utf8)
        XCTAssertEqual(screen.lines[0].compactMap(\.text).joined(), "ABC             ")
    }

    // キーボードが画面を狭めても入力中のプロンプトを残し、押し出された行は読み返せるよう履歴に移す。
    func testTerminalShrinkingKeepsPromptAndScrollback() {
        var screen = TerminalScreenModel(columns: 20, rows: 4)
        screen.feed("first\r\nsecond\r\nthird\r\n$ command".utf8)

        screen.resize(columns: 20, rows: 2)

        XCTAssertEqual(screen.cursor.row, 1)
        XCTAssertEqual(screen.cursor.column, 9)
        XCTAssertTrue(screen.lines[1].compactMap(\.text).joined().hasPrefix("$ command"))
        XCTAssertEqual(screen.history.map { $0.compactMap(\.text).joined().trimmingCharacters(in: .whitespaces) },
                       ["first", "second"])
    }

    // 1バイトずつ受信しても日本語を壊さず、接続中の設定切替後に未完データが混ざらないことを確かめる。
    func testTerminalOutputEncodingPreservesSplitCharactersAndControlBytes() throws {
        for encoding in [TerminalEncoding.shiftJIS, .eucJP] {
            var decoder = TerminalOutputDecoder()
            decoder.encoding = encoding
            // SSHが1バイトずつ分けて届けても、日本語とANSI制御コードを元の順序で復元する。
            let text = "\u{1B}[31m日本語\r\n"
            let encoded = try XCTUnwrap(text.data(using: encoding.foundationEncoding))
            let decoded = encoded.flatMap { decoder.decode([$0]) }
            XCTAssertEqual(String(decoding: decoded, as: UTF8.self), text)

            let partial = try XCTUnwrap("日".data(using: encoding.foundationEncoding)?.first)
            XCTAssertTrue(decoder.decode([partial]).isEmpty)
            decoder.encoding = .utf8
            XCTAssertEqual(decoder.decode(Array("新".utf8)), Array("新".utf8))
        }
    }

    // バイト列の期待値はFoundationから作らず、送信側が誤ったコードページへ変換しても検出する。
    func testTerminalLegacyEncodingsRoundTripFixedBytes() throws {
        let samples: [(TerminalEncoding, String, [UInt8])] = [
            (.cp932, "①", [0x87, 0x40]),
            (.gb18030, "中文😀", [0xD6, 0xD0, 0xCE, 0xC4, 0x94, 0x39, 0xFC, 0x36]),
            (.big5, "繁體", [0xC1, 0x63, 0xC5, 0xE9]),
            (.cp949, "똠", [0x8C, 0x63]),
            (.eucKR, "한글", [0xC7, 0xD1, 0xB1, 0xDB]),
            (.windows1250, "Łódź", [0xA3, 0xF3, 0x64, 0x9F]),
            (.windows1251, "Привет", [0xCF, 0xF0, 0xE8, 0xE2, 0xE5, 0xF2]),
            (.windows1252, "café €", [0x63, 0x61, 0x66, 0xE9, 0x20, 0x80]),
            (.windows1255, "שלום", [0xF9, 0xEC, 0xE5, 0xED]),
            (.windows1256, "مرحبا", [0xE3, 0xD1, 0xCD, 0xC8, 0xC7]),
        ]
        let setColor = "\u{1B}[31m"
        let moveCursor = "\u{1B}[2C"
        for (encoding, text, bytes) in samples {
            let outbound = try XCTUnwrap(text.data(using: encoding.foundationEncoding), encoding.rawValue)
            XCTAssertEqual(Array(outbound), bytes, encoding.rawValue)

            // SSHが最大限細かく分割した場合も、文字と制御の順序を読めることを確認する。
            var decoder = TerminalOutputDecoder()
            decoder.encoding = encoding
            let inbound = Array(setColor.utf8) + bytes + Array(moveCursor.utf8)
            let decoded = inbound.flatMap { decoder.decode([$0]) }
            XCTAssertEqual(String(decoding: decoded, as: UTF8.self), setColor + text + moveCursor, encoding.rawValue)
        }
    }

    // 途切れたGB18030の直後にESCが来ても、制御シーケンスを置換文字の一部として捨てない。
    func testTerminalLegacyDecoderKeepsControlAfterInvalidSequence() {
        var decoder = TerminalOutputDecoder()
        decoder.encoding = .gb18030
        XCTAssertTrue(decoder.decode([0x94, 0x39, 0xFC]).isEmpty)
        XCTAssertEqual(decoder.decode(Array("\u{1B}[0mA".utf8)), Array("�\u{1B}[0mA".utf8))
    }

    @MainActor
    func testPrototypeSurfaceRendersAndSendsTerminalInput() async throws {
        let session = PrototypeTerminalSession()
        let surface = NativeTerminalSurface(connection: session)
        surface.frame = CGRect(x: 0, y: 0, width: 320, height: 240)
        surface.layoutIfNeeded()
        defer { surface.stop() }

        surface.start { error in
            if let error { XCTFail(error.localizedDescription) }
        }
        await fulfillment(of: [session.started], timeout: 5)
        // UIKitの入力・削除をSSHに送る。改行はリモート端末のReturnとしてCRにする。
        surface.insertText("pwd\n")
        surface.deleteBackward()
        XCTAssertEqual(session.sent, Array("pwd\r\u{7F}".utf8))
        XCTAssertNotNil(session.dimensions)

        // 同じセッションの出力が、実際のUIKit表示まで届くことを確認する。
        session.output?.yield(Array("native terminal ready".utf8))
        let textView = try XCTUnwrap(surface.subviews.compactMap { $0 as? UITextView }.first)
        let deadline = ContinuousClock.now + .seconds(3)
        while textView.text?.contains("native terminal ready") != true, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(textView.text?.contains("native terminal ready") == true)

        // マウス選択の範囲だけがハイライトされ、Command+Cで同じ文字列がコピーされることを確認する。
        let selected = (textView.text as NSString).range(of: "terminal")
        guard selected.location != NSNotFound else {
            XCTFail("The selected test output did not render.")
            return
        }
        let originalColor = textView.textStorage.attribute(.backgroundColor, at: selected.location, effectiveRange: nil) as? UIColor
        surface.setPointerSelection(selected)
        XCTAssertEqual(textView.textStorage.attribute(.backgroundColor, at: selected.location, effectiveRange: nil) as? UIColor,
                       UIColor.systemBlue)
        let clipboard = UIPasteboard.general
        let previousClipboardItems = clipboard.items
        defer { clipboard.items = previousClipboardItems }
        let inputForCopy = try XCTUnwrap(surface.subviews.compactMap { $0 as? UITextField }.first)
        let copy = try XCTUnwrap(inputForCopy.keyCommands?.last { $0.input == "c" && $0.modifierFlags == .command })
        XCTAssertTrue(UIApplication.shared.sendAction(try XCTUnwrap(copy.action), to: inputForCopy, from: copy, for: nil))
        XCTAssertEqual(clipboard.string, "terminal")
        // 指の長押しに対応する座標からも、同じ単語を選んでコピーできる。
        let wordMiddle = try XCTUnwrap(textView.position(from: textView.beginningOfDocument,
                                                        offset: selected.location + 3))
        let caret = textView.caretRect(for: wordMiddle)
        surface.selectWord(at: CGPoint(x: caret.midX, y: caret.midY))
        surface.copyPointerSelection()
        XCTAssertEqual(clipboard.string, "terminal")
        // 開始・終了のハンドルを動かす処理で、選択範囲が広がり、その後に縮まる。
        surface.moveSelectionBoundary(to: selected.location - 7, movesStart: true)
        surface.copyPointerSelection()
        XCTAssertEqual(clipboard.string, "native terminal")
        surface.moveSelectionBoundary(to: selected.location - 1, movesStart: false)
        surface.copyPointerSelection()
        XCTAssertEqual(clipboard.string, "native")
        surface.setPointerSelection(nil)
        XCTAssertEqual(textView.textStorage.attribute(.backgroundColor, at: selected.location, effectiveRange: nil) as? UIColor,
                       originalColor)


        // 画面を超える改行の後も、スクロールの末尾に追従して入力位置が表示範囲に残る。
        session.output?.yield(Array((String(repeating: "\r\n", count: 80) + "end of scrollback").utf8))
        let scrollDeadline = ContinuousClock.now + .seconds(3)
        while !textView.text.contains("end of scrollback"), ContinuousClock.now < scrollDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(textView.text.contains("end of scrollback"))
        XCTAssertGreaterThan(textView.contentOffset.y, 0)
        XCTAssertGreaterThanOrEqual(textView.contentOffset.y + textView.bounds.height, textView.contentSize.height - 1)

        // サーバーから応答がない状態で、通常入力・Return・削除のいずれも履歴から直ちに復帰する。
        let inputField = try XCTUnwrap(surface.subviews.compactMap { $0 as? UITextField }.first)
        let inputActions: [() -> Void] = [
            { surface.insertText("a") },
            { _ = surface.textFieldShouldReturn(inputField) },
            { surface.deleteBackward() }
        ]
        let expectedOffset = textView.contentOffset.y
        for action in inputActions {
            textView.setContentOffset(.zero, animated: false)
            XCTAssertEqual(textView.contentOffset.y, 0)
            action()
            XCTAssertEqual(textView.contentOffset.y, expectedOffset, accuracy: 1)
        }

        // 特殊キーを通常のボタン操作として発火させ、SSHへ渡すバイト列と修飾キーの1回限りの動作を検証する。
        func buttons(in view: UIView) -> [UIButton] {
            view.subviews.flatMap { child in
                if let button = child as? UIButton { return [button] }
                return buttons(in: child)
            }
        }
        func press(_ title: String) throws {
            let button = try XCTUnwrap(buttons(in: surface).first { $0.configuration?.title == title })
            button.sendActions(for: .touchUpInside)
        }
        let startOfKeys = session.sent.count
        // 物理Tabのキーコマンドがフォーカス移動より優先され、画面上のTabと同じバイトを送る。
        let hardwareTab = try XCTUnwrap(inputField.keyCommands?.last { $0.input == "\t" && $0.modifierFlags.isEmpty })
        XCTAssertTrue(hardwareTab.wantsPriorityOverSystemBehavior)
        XCTAssertTrue(UIApplication.shared.sendAction(try XCTUnwrap(hardwareTab.action), to: inputField, from: hardwareTab, for: nil))
        try press("Tab")
        try press("|")
        try press("Ctrl")
        surface.insertText("c")
        surface.insertText("x")
        try press("Alt")
        surface.insertText("b")
        surface.insertText("y")
        try press("^]")
        try press("^S")
        try press("^Z")
        XCTAssertEqual(Array(session.sent.dropFirst(startOfKeys)), [0x09, 0x09, 0x7C, 0x03, 0x78, 0x1B, 0x62, 0x79, 0x1D, 0x13, 0x1A])

        // 同じ移動キーを両方の入口から発火し、サーバーに同じシーケンスが届くことを確認する。
        let specialKeyStart = session.sent.count
        for (title, input, modifiers) in [
            ("Home", UIKeyCommand.inputHome, UIKeyModifierFlags()),
            ("PgDn", UIKeyCommand.inputPageDown, []),
            ("F12", UIKeyCommand.f12, []),
            ("⇧Tab", "\t", .shift)
        ] {
            try press(title)
            let command = try XCTUnwrap(inputField.keyCommands?.last {
                $0.input == input && $0.modifierFlags == modifiers
            })
            XCTAssertTrue(UIApplication.shared.sendAction(try XCTUnwrap(command.action), to: inputField, from: command, for: nil))
        }
        try press("Ins")
        try press("Del")
        XCTAssertEqual(Array(session.sent.dropFirst(specialKeyStart)),
                       Array("\u{1B}[H\u{1B}[H\u{1B}[6~\u{1B}[6~\u{1B}[24~\u{1B}[24~\u{1B}[Z\u{1B}[Z\u{1B}[2~\u{1B}[3~".utf8))

        // 同じ接続の描画済みテキストと、変更後の送受信に新設定が反映される。
        var settings = TerminalSettings()
        settings.foreground = .red
        settings.background = .blue
        settings.inputEncoding = .shiftJIS
        settings.outputEncoding = .eucJP
        surface.applySettings(settings)
        surface.insertText("日")
        let encodedInput = try XCTUnwrap("日".data(using: .shiftJIS))
        XCTAssertEqual(Array(session.sent.suffix(encodedInput.count)), Array(encodedInput))

        // 送信先の文字コードで表現できない入力は、別の文字へ置き換えてコマンドとして送らない。
        var rejectedInput = false
        surface.didRejectInput = { rejectedInput = true }
        let beforeRejectedInput = session.sent
        surface.insertText("😀")
        XCTAssertTrue(rejectedInput)
        XCTAssertEqual(session.sent, beforeRejectedInput)
        let encodedOutput = try XCTUnwrap("\r\n確認".data(using: .japaneseEUC))
        session.output?.yield(Array(encodedOutput))
        let settingsDeadline = ContinuousClock.now + .seconds(3)
        while !textView.text.contains("確認"), ContinuousClock.now < settingsDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(textView.text.contains("確認"))
        XCTAssertEqual(textView.backgroundColor, UIColor(settings.background))
        let earlierOutput = (textView.text as NSString).range(of: "end of scrollback")
        if earlierOutput.location != NSNotFound {
            XCTAssertEqual(textView.attributedText.attribute(.foregroundColor, at: earlierOutput.location,
                                                             effectiveRange: nil) as? UIColor, UIColor(settings.foreground))
        } else {
            XCTFail("The existing terminal output should remain visible in the scrollback.")
        }
    }
}

// XCTestではソケットやサーバーを起動せず、端末ビューとSSHSessionの境界だけを検証する。
@MainActor
private final class PrototypeTerminalSession: SSHSession {
    let started = XCTestExpectation(description: "Native terminal opened its shell")
    var output: AsyncThrowingStream<[UInt8], Error>.Continuation?
    var sent: [UInt8] = []
    var dimensions: (Int, Int)?

    func openShell(columns: Int, rows: Int) async throws -> AsyncThrowingStream<[UInt8], Error> {
        dimensions = (columns, rows)
        let (stream, continuation) = AsyncThrowingStream<[UInt8], Error>.makeStream()
        output = continuation
        started.fulfill()
        return stream
    }

    func send(_ bytes: ArraySlice<UInt8>) { sent.append(contentsOf: bytes) }
    func resize(columns: Int, rows: Int) { dimensions = (columns, rows) }
    func disconnect() { output?.finish() }
}
