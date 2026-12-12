//
//  NativeTerminalView.swift
//  Insterm
//
//  Created by Yusuke Mori on 2026/12/04.
//

import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

// SwiftUIから同じUIKit端末へ設定を渡す。設定変更ではビューとSSHセッションを作り直さない。
struct NativeTerminalView: UIViewRepresentable {
    let connection: any SSHSession
    @Binding var textSize: CGFloat
    let settings: TerminalSettings
    let didEnd: (Error?) -> Void
    let didRejectInput: () -> Void
    var showsSpecialKeys = true
    var isVisible = true
    // セッションが所有する端末を再利用する。タブ切り替え後も受信処理とスクロール履歴が続く。
    var retainedSurface: NativeTerminalSurface?

    func makeUIView(context: Context) -> NativeTerminalSurface {
        let view = retainedSurface ?? NativeTerminalSurface(connection: connection)
        updateUIView(view, context: context)
        if retainedSurface == nil { view.start(didEnd: didEnd) }
        return view
    }

    func updateUIView(_ view: NativeTerminalSurface, context: Context) {
        view.applySettings(settings)
        view.didRejectInput = didRejectInput
        view.setTextSize(textSize)
        view.setSpecialKeysVisible(showsSpecialKeys)
        // 管理画面へ移ったとき、背後で維持している端末にキーボード入力を残さない。
        if !isVisible { view.endEditing(true) }
        view.onPinch = { scale in textSize = TerminalTextSize.clamped(textSize * scale) }
    }

    static func dismantleUIView(_ view: NativeTerminalSurface, coordinator: ()) {
        // セッション管理下の端末は、SwiftUIが表示を外しても終了させない。
        if !view.isRetainedSession { view.stop() }
    }
}

// 出力を選択できるテキストビューと、SSHに直接入力を送るUIKitのレスポンダーを組み合わせる。
final class NativeTerminalSurface: UIView, UITextFieldDelegate, UITextViewDelegate, UIGestureRecognizerDelegate, UIEditMenuInteractionDelegate {
    var isRetainedSession = false
    private let connection: any SSHSession
    private var screen = TerminalScreenModel(columns: 80, rows: 24)
    private var sessionTask: Task<Void, Never>?
    private var drawingTask: Task<Void, Never>?
    private var font = UIFont.monospacedSystemFont(ofSize: TerminalTextSize.standard, weight: .regular)
    private var shellOpened = false
    private var initialFocusScheduled = false
    private var keyboardDismissalHeight: NSLayoutConstraint?
    private var keyboardDismissalOffset: CGPoint?
    private var keyboardDismissalSnapshot: UIView?
    private var inputEncoding = TerminalEncoding.utf8
    private var outputDecoder = TerminalOutputDecoder()
    private var defaultForeground = UIColor.white
    private var defaultBackground = UIColor.black
    var didRejectInput: (() -> Void)?
    private var control = false
    private var alt = false
    private weak var keyboardToolbar: UIView?
    private weak var specialKeyScrollView: UIScrollView?
    private let keyboardButton = UIButton(type: .system)
    private weak var controlButton: UIButton?
    private weak var altButton: UIButton?
    private var followsCursor = true
    private var cursorCharacterIndex = 0
    private var pointerSelectionAnchor: Int?
    private var pointerSelection: NSRange?
    private var pointerSelectionText: String?
    // ハイライトの下にあったANSIの背景色を保存し、範囲変更と解除で元の色へ戻す。
    private var pointerSelectionOriginal: NSAttributedString?
    private var pointerMenu: UIEditMenuInteraction?
    private var showsSelectionHandles = false
    private var handleDragOffset = CGPoint.zero
    private let startHandle = UIView()
    private let endHandle = UIView()
    var onPinch: ((CGFloat) -> Void)?

    private let textView = UITextView(usingTextLayoutManager: false)
    private let inputField = NativeTerminalInputField(frame: .zero)

    init(connection: any SSHSession) {
        self.connection = connection
        super.init(frame: .zero)
        backgroundColor = .black
        textView.backgroundColor = .black
        textView.isEditable = false
        textView.isSelectable = true
        textView.delegate = self
        let notifications = NotificationCenter.default
        notifications.addObserver(self, selector: #selector(keyboardWillHide(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        notifications.addObserver(self, selector: #selector(keyboardTransitionFinished), name: UIResponder.keyboardDidHideNotification, object: nil)
        notifications.addObserver(self, selector: #selector(keyboardTransitionFinished), name: UIResponder.keyboardWillShowNotification, object: nil)
        textView.contentInsetAdjustmentBehavior = .never
        textView.textContainerInset = UIEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)
        textView.textContainer.lineFragmentPadding = 0
        textView.textContainer.lineBreakMode = .byClipping
        textView.accessibilityLabel = String(localized: "Terminal output")
        textView.accessibilityIdentifier = "native-terminal-output"
        textView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(textView)
        // ハードウェアキーボード接続時も制御キーを操作できるよう、ツールバーは端末の一部として置く。
        let toolbar = makeKeyboardToolbar()
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(toolbar)
        keyboardToolbar = toolbar
        let toolbarHeight = toolbar.heightAnchor.constraint(equalToConstant: 44)
        let textViewBottom = textView.bottomAnchor.constraint(equalTo: toolbar.topAnchor)
        // 閉じる間だけ本文の高さを固定できるよう、ツールバーとの接続を一段低い優先度にする。
        textViewBottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            textView.leadingAnchor.constraint(equalTo: leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: trailingAnchor),
            textView.topAnchor.constraint(equalTo: topAnchor),
            textViewBottom,
            toolbar.leadingAnchor.constraint(equalTo: leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: trailingAnchor),
            // 回転時も入力欄とツールバーがソフトウェアキーボードに隠れないようにする。
            toolbar.bottomAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor),
            toolbarHeight,
        ])
        // 確定文字はその場でSSHに送る。変換中だけUIKitの入力を端末カーソルに重ねて表示する。
        inputField.borderStyle = .none
        inputField.textColor = .white
        inputField.tintColor = .clear
        inputField.autocapitalizationType = .none
        inputField.autocorrectionType = .no
        inputField.spellCheckingType = .no
        inputField.smartDashesType = .no
        inputField.smartQuotesType = .no
        inputField.smartInsertDeleteType = .no
        inputField.accessibilityIdentifier = "native-terminal-input"
        inputField.accessibilityLabel = String(localized: "Terminal input")
        inputField.delegate = self
        inputField.onCommit = { [weak self] in self?.insertText($0) }
        inputField.onEmptyDelete = { [weak self] in self?.deleteBackward() }
        inputField.onArrow = { [weak self] direction in self?.sendArrow(direction) }
        inputField.onEscape = { [weak self] in self?.sendEscape() }
        inputField.onTab = { [weak self] in self?.sendTab() }
        inputField.hasTerminalSelection = { [weak self] in self?.pointerSelectionText != nil }
        inputField.onCopyTerminalSelection = { [weak self] in self?.copyPointerSelection() }
        inputField.onCompositionChange = { [weak self] in
            guard let self else { return }
            if inputField.isComposing { resumeFollowingCursor() }
            scheduleDraw()
        }
        addSubview(inputField)
        let tap = UITapGestureRecognizer(target: self, action: #selector(focusTerminal))
        tap.cancelsTouchesInView = false
        textView.addGestureRecognizer(tap)
        // ポインタの押しドラッグだけを文字選択に使う。指のスクロールとホイールは従来どおりUITextViewが扱う。
        let selectionDrag = TerminalPointerDragRecognizer(target: self, action: #selector(selectWithPointer(_:)))
        selectionDrag.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        selectionDrag.delegate = self
        addGestureRecognizer(selectionDrag)
        // UITextViewの標準ジェスチャにクリックを取られる前に、押したまま移動したかを判定する。
        for recognizer in (textView.gestureRecognizers ?? []) + (inputField.gestureRecognizers ?? []) {
            recognizer.require(toFail: selectionDrag)
        }
        let editMenu = UIEditMenuInteraction(delegate: self)
        textView.addInteraction(editMenu)
        pointerMenu = editMenu

        // 指のタップは入力フォーカスに使い、長押しで単語を選択する。ポインタ操作とは別に認識する。
        let touchSelection = UILongPressGestureRecognizer(target: self, action: #selector(selectWithTouch(_:)))
        touchSelection.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        for recognizer in textView.gestureRecognizers ?? [] where recognizer is UILongPressGestureRecognizer {
            recognizer.require(toFail: touchSelection)
        }
        textView.addGestureRecognizer(touchSelection)
        tap.require(toFail: touchSelection)
        for handle in [startHandle, endHandle] {
            handle.isHidden = true
            handle.backgroundColor = .clear
            let knob = UIView(frame: CGRect(x: 15, y: 15, width: 14, height: 14))
            knob.backgroundColor = .systemBlue
            knob.layer.cornerRadius = 7
            knob.isUserInteractionEnabled = false
            handle.addSubview(knob)
            handle.accessibilityIdentifier = handle === startHandle ? "terminal-selection-start" : "terminal-selection-end"
            handle.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(dragSelectionHandle(_:))))
            addSubview(handle)
        }

        let deselect = UITapGestureRecognizer(target: self, action: #selector(dismissSelectionOnTap(_:)))
        deselect.delegate = self
        deselect.cancelsTouchesInView = false
        deselect.require(toFail: selectionDrag)
        deselect.require(toFail: touchSelection)
        addGestureRecognizer(deselect)
        addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:))))
    }

    required init?(coder: NSCoder) { nil }

    // シェルの開始後に出力を受け取り、文字コード変換、セル更新、応答の送信を到着順に行う。
    // 画面を離れてタスクが取り消された場合は、切断をエラーとして表示しない。
    func start(didEnd: @escaping (Error?) -> Void) {
        sessionTask = Task { @MainActor [weak self, connection] in
            await Task.yield()
            guard !Task.isCancelled, let dimensions = self.map({ ($0.screen.columns, $0.screen.rows) }) else { return }
            defer { connection.disconnect() }
            do {
                let stream = try await connection.openShell(columns: dimensions.0, rows: dimensions.1)
                guard !Task.isCancelled else { return }
                self?.shellOpened = true
                if let self {
                    connection.resize(columns: screen.columns, rows: screen.rows)
                    scheduleInitialFocus()
                }
                for try await bytes in stream {
                    guard !Task.isCancelled, let self else { break }
                    screen.feed(outputDecoder.decode(bytes))
                    let responses = screen.takeResponses()
                    if !responses.isEmpty { connection.send(responses[...]) }
                    scheduleDraw()
                }
                if !Task.isCancelled { didEnd(nil) }
            } catch {
                if !Task.isCancelled { didEnd(error) }
            }
            self?.shellOpened = false
        }
    }

    func stop() {
        sessionTask?.cancel()
        drawingTask?.cancel()
        sessionTask = nil
        drawingTask = nil
        shellOpened = false
        inputField.resignFirstResponder()
        connection.disconnect()
    }

    // キーボード・回転・文字サイズ変更後の可視領域をセルの行列数へ換算し、PTYとローカル画面を合わせる。
    override func layoutSubviews() {
        super.layoutSubviews()
        guard keyboardDismissalHeight == nil else { return }
        let viewport = textView.bounds
        guard viewport.width > 8, viewport.height > 8 else { return }
        let cellWidth = ("M" as NSString).size(withAttributes: [.font: font]).width
        let columns = max(1, Int((viewport.width - 8) / cellWidth))
        let rows = max(1, Int((viewport.height - 8) / ceil(font.lineHeight)))
        let sizeChanged = columns != screen.columns || rows != screen.rows
        guard sizeChanged || keyboardDismissalOffset != nil else { return }
        if sizeChanged {
            screen.resize(columns: columns, rows: rows)
            if shellOpened { connection.resize(columns: columns, rows: rows) }
        }
        let preservedOffset = keyboardDismissalOffset
        keyboardDismissalOffset = nil

        // 高さだけが先に変わると、UITextView が古い内容の末尾に合わせてスクロール位置を補正する。
        // 行数・文字・スクロール位置を同じレイアウトの中で確定し、途中の位置が表示されるのを防ぐ。
        drawingTask?.cancel()
        drawingTask = nil
        UIView.performWithoutAnimation {
            drawScreen(preserving: preservedOffset)
        }
    }

    // 閉じる途中の高さで画面を縮めると、端末の行が履歴へ移動し、接続先にも途中の行数が伝わる。
    // 本文も同じ高さに保つことで、UITextView が空いた領域に合わせて履歴を一時的に引き上げるのを防ぐ。
    @objc private func keyboardWillHide(_ notification: Notification) {
        guard window?.isKeyWindow == true,
              notification.userInfo?[UIResponder.keyboardIsLocalUserInfoKey] as? Bool != false else { return }
        beginKeyboardDismissal()
    }

    private func beginKeyboardDismissal() {
        guard keyboardDismissalHeight == nil, textView.bounds.height > 0 else { return }
        keyboardDismissalOffset = textView.contentOffset

        // 入力欄のフォーカス解除から画面の高さが確定するまで、TextKit の更新結果を直接見せない。
        // 本文だけのスナップショットを元の位置に置き、その下で受信とカーソル更新は継続する。
        if let snapshot = textView.snapshotView(afterScreenUpdates: false) {
            snapshot.frame = textView.frame
            snapshot.isUserInteractionEnabled = false
            snapshot.accessibilityElementsHidden = true
            insertSubview(snapshot, aboveSubview: textView)
            keyboardDismissalSnapshot = snapshot
        }
        let height = textView.heightAnchor.constraint(equalToConstant: textView.bounds.height)
        keyboardDismissalHeight = height
        height.isActive = true
    }

    @objc private func keyboardTransitionFinished() {
        guard let height = keyboardDismissalHeight else { return }
        // 最終サイズで文字とスクロール位置を確定してから、遷移中の表示を外す。
        UIView.performWithoutAnimation {
            height.isActive = false
            keyboardDismissalHeight = nil
            setNeedsLayout()
            layoutIfNeeded()
            keyboardDismissalSnapshot?.removeFromSuperview()
            keyboardDismissalSnapshot = nil
        }
    }

    // 色は表示済みの既定色セルにも反映する。文字コードは次に処理する送受信データから使う。
    func applySettings(_ settings: TerminalSettings) {
        inputEncoding = settings.inputEncoding
        outputDecoder.encoding = settings.outputEncoding
        let foreground = UIColor(settings.foreground)
        let background = UIColor(settings.background)
        guard !defaultForeground.isEqual(foreground) || !defaultBackground.isEqual(background) else { return }
        defaultForeground = foreground
        defaultBackground = background
        backgroundColor = background
        textView.backgroundColor = background
        inputField.compositionColor = foreground
        scheduleDraw()
    }

    // 設定はスクロールする特殊キーだけに適用し、右端の開閉ボタンとタップ領域を残す。
    func setSpecialKeysVisible(_ visible: Bool) {
        specialKeyScrollView?.isHidden = !visible
        keyboardToolbar?.backgroundColor = visible ? .secondarySystemBackground : .clear
    }

    func setTextSize(_ size: CGFloat) {
        guard font.pointSize != size else { return }
        font = .monospacedSystemFont(ofSize: size, weight: .regular)
        setNeedsLayout()
        scheduleDraw()
    }

    // 確定済みの文字を直ちに送る。Ctrlが待機中ならASCIIの組み合わせを制御バイトに変換する。
    func insertText(_ text: String) {
        guard shellOpened else { return }
        let usesControl = control
        let usesAlt = alt
        control = false
        alt = false
        updateModifierButtons()

        if usesControl, text.utf8.count == 1, let byte = text.utf8.first,
           byte == 0x20 || byte == 0x3F || (0x40...0x7E).contains(byte) {
            resumeFollowingCursor()
            let value: UInt8 = byte == 0x3F ? 0x7F : byte & 0x1F
            let bytes: [UInt8] = usesAlt ? [0x1B, value] : [value]
            connection.send(bytes[...])
        } else {
            let normalized = text.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
            // Alt/Metaは次の入力にだけESCを前置する。端末への送信時に文字コードの変換も適用する。
            send(usesAlt ? "\u{1B}" + normalized : normalized)
        }
    }

    func deleteBackward() { send("\u{7F}") }

    // キーボードを閉じる遷移中は端末の表示位置を固定する。
    private func toggleKeyboard() {
        guard window != nil else { return }
        if inputField.isFirstResponder {
            // 外付けキーボードで画面上のキーボードがない場合は、終了通知を待たずにフォーカスだけ解除する。
            if keyboardLayoutGuide.layoutFrame.height > safeAreaInsets.bottom {
                beginKeyboardDismissal()
            }
            if !inputField.resignFirstResponder() { keyboardTransitionFinished() }
        } else {
            // ボタンのタッチ処理が完了してから入力欄を再びファーストレスポンダーにする。
            DispatchQueue.main.async { [weak self] in self?.focusTerminal() }
        }
    }

    private func makeKeyboardToolbar() -> UIView {
        // キーの大きさを保ったまま横に送れるよう、各ボタンをスクロール領域に直接並べる。
        let bar = UIView()
        bar.backgroundColor = .secondarySystemBackground
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        specialKeyScrollView = scroll
        keyboardButton.translatesAutoresizingMaskIntoConstraints = false
        keyboardButton.accessibilityIdentifier = "native-terminal-keyboard-toggle"
        keyboardButton.addAction(UIAction { [weak self] _ in self?.toggleKeyboard() }, for: .touchUpInside)
        updateKeyboardButton(hasFocus: false)

        // ボタンはスクロール領域の外に置く。キー列を横に送っても右端から動かない。
        bar.addSubview(scroll)
        bar.addSubview(keyboardButton)
        NSLayoutConstraint.activate([
            keyboardButton.rightAnchor.constraint(equalTo: bar.rightAnchor, constant: -6),
            keyboardButton.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            keyboardButton.widthAnchor.constraint(equalToConstant: 44),
            keyboardButton.heightAnchor.constraint(equalTo: bar.heightAnchor),
            scroll.leftAnchor.constraint(equalTo: bar.leftAnchor),
            scroll.rightAnchor.constraint(equalTo: keyboardButton.leftAnchor, constant: -5),
            scroll.topAnchor.constraint(equalTo: bar.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
        ])
        scroll.showsHorizontalScrollIndicator = false
        scroll.accessibilityIdentifier = "native-terminal-keys"
        let keys = UIStackView()
        keys.spacing = 6
        keys.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(keys)
        NSLayoutConstraint.activate([
            keys.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 8),
            keys.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -8),
            keys.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            keys.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            keys.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])

        @discardableResult
        func addKey(_ title: String, action: @escaping (NativeTerminalSurface) -> Void) -> UIButton {
            let button = UIButton(type: .system)
            var configuration = UIButton.Configuration.gray()
            configuration.title = title
            configuration.cornerStyle = .small
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10)
            button.configuration = configuration
            button.addAction(UIAction { [weak self] _ in
                if let self { action(self) }
            }, for: .touchUpInside)
            let slot = UIView()
            button.translatesAutoresizingMaskIntoConstraints = false
            slot.addSubview(button)
            keys.addArrangedSubview(slot)
            NSLayoutConstraint.activate([
                button.leadingAnchor.constraint(equalTo: slot.leadingAnchor),
                button.trailingAnchor.constraint(equalTo: slot.trailingAnchor),
                button.centerYAnchor.constraint(equalTo: slot.centerYAnchor),
                button.heightAnchor.constraint(equalToConstant: 34),
                button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            ])
            return button
        }

        addKey("Esc") { $0.sendEscape() }
        addKey("Tab") { $0.sendTab() }
        controlButton = addKey("Ctrl") {
            $0.control.toggle()
            $0.updateModifierButtons()
        }
        altButton = addKey("Alt") {
            $0.alt.toggle()
            $0.updateModifierButtons()
        }
        for symbol in ["/", "|", "-", "~"] {
            addKey(symbol) { $0.insertText(symbol) }
        }
        for (title, byte) in [("^C", "\u{03}"), ("^]", "\u{1D}"), ("^S", "\u{13}"), ("^Z", "\u{1A}")] {
            addKey(title) { $0.send(byte) }
        }
        addKey("↑") { $0.sendArrow("A") }
        addKey("↓") { $0.sendArrow("B") }
        addKey("←") { $0.sendArrow("D") }
        addKey("→") { $0.sendArrow("C") }
        addKey(String(localized: "Paste")) { $0.pasteInput() }
        return bar
    }

    // CtrlとAltは次の入力1回分だけ保持する。選択中は見た目とVoiceOverの状態をそろえる。
    private func updateModifierButtons() {
        for (button, enabled) in [(controlButton, control), (altButton, alt)] {
            button?.configuration?.baseBackgroundColor = enabled ? tintColor : nil
            if enabled { button?.accessibilityTraits.insert(.selected) }
            else { button?.accessibilityTraits.remove(.selected) }
        }
    }

    private func sendEscape() { send("\u{1B}") }

    private func sendTab() { send("\t") }

    // 全画面アプリがアプリケーションカーソルモードにした場合は、そのモードの矢印シーケンスを送る。
    private func sendArrow(_ direction: String) {
        send((screen.applicationCursorKeys ? "\u{1B}O" : "\u{1B}[") + direction)
    }

    private func pasteInput() {
        // 明示的なボタン操作でだけ読み取り、リモートの制御シーケンスからは触れない。
        guard let value = UIPasteboard.general.string else { return }
        send(screen.bracketedPaste ? "\u{1B}[200~" + value + "\u{1B}[201~" : value)
    }

    // 選んだ文字コードに変換できる入力だけを送る。入力操作があれば履歴の閲覧状態から最新出力へ戻す。
    private func send(_ value: String) {
        guard shellOpened else { return }
        guard let encoded = value.data(using: inputEncoding.foundationEncoding) else {
            didRejectInput?()
            return
        }
        resumeFollowingCursor()
        connection.send(Array(encoded)[...])
    }

    // 入力フォーカスに合わせて、右下のアイコンとVoiceOverの読み上げをそろえる。
    func textFieldDidBeginEditing(_ textField: UITextField) { updateKeyboardButton(hasFocus: true) }
    func textFieldDidEndEditing(_ textField: UITextField) { updateKeyboardButton(hasFocus: false) }

    private func updateKeyboardButton(hasFocus: Bool) {
        var configuration = UIButton.Configuration.gray()
        configuration.cornerStyle = .small
        configuration.image = UIImage(systemName: hasFocus ? "keyboard.chevron.compact.down" : "keyboard")
        keyboardButton.configuration = configuration
        keyboardButton.accessibilityLabel = hasFocus ? String(localized: "Hide Keyboard") : String(localized: "Show Keyboard")
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        sendReturn()
        return false
    }

    // IMEの未確定部分を先に確定してからCRを送る。SSH側の端末がReturnとして扱うのはこの1バイト。
    private func sendReturn() {
        inputField.unmarkText()
        inputField.commitUnmarkedText()
        send("\r")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            keyboardDismissalHeight?.isActive = false
            keyboardDismissalHeight = nil
            keyboardDismissalOffset = nil
            keyboardDismissalSnapshot?.removeFromSuperview()
            keyboardDismissalSnapshot = nil
        }
        scheduleInitialFocus()
    }

    private func scheduleInitialFocus() {
        guard shellOpened, window != nil, !initialFocusScheduled else { return }
        initialFocusScheduled = true

        // シェルが先に開いてもナビゲーション遷移中は待ち、表示が確定してからターミナルに入力を渡す。
        // 外付けキーボード接続時を含め、ソフトウェアキーボードの表示判断はUIKitに任せる。
        var responder: UIResponder? = self
        while let current = responder {
            if let controller = current as? UIViewController,
               let transition = controller.transitionCoordinator,
               transition.animate(alongsideTransition: nil, completion: { [weak self] context in
                   guard !context.isCancelled else { return }
                   self?.focusInitialInput()
               }) {
                return
            }
            responder = current.next
        }
        DispatchQueue.main.async { [weak self] in self?.focusInitialInput() }
    }

    private func focusInitialInput() {
        guard shellOpened, window != nil else { return }
        focusTerminal()
    }

    @objc private func focusTerminal() { _ = inputField.becomeFirstResponder() }

    @objc private func pinch(_ recognizer: UIPinchGestureRecognizer) {
        guard recognizer.state == .changed else { return }
        onPinch?(recognizer.scale)
        recognizer.scale = 1
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer is UITapGestureRecognizer {
            guard pointerSelection != nil else { return false }
            return touch.view !== startHandle && touch.view !== endHandle
        }
        return textView.bounds.contains(touch.location(in: textView))
            && touch.view !== startHandle && touch.view !== endHandle
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // 解除用のタップを受けても、同じ操作でターミナルへのフォーカスやボタン操作を続けられる。
        gestureRecognizer is UITapGestureRecognizer
    }

    // 選択内のタップはコピー操作のために残し、範囲外だけで色とつまみを消す。
    @objc private func dismissSelectionOnTap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: textView)
        if textView.bounds.contains(point), let position = characterIndex(at: point),
           let range = pointerSelection, NSLocationInRange(position, range) { return }
        clearSelection()
    }

    private func clearSelection() {
        showsSelectionHandles = false
        setPointerSelection(nil)
        pointerMenu?.dismissMenu()
    }

    // マウスでは押下地点を起点に連続選択し、ボタンを離した位置にコピーのメニューを出す。
    @objc private func selectWithPointer(_ gesture: TerminalPointerDragRecognizer) {
        let point = gesture.location(in: textView)
        switch gesture.state {
        case .began:
            guard let start = gesture.startLocation(in: textView) else { return }
            pointerMenu?.dismissMenu()
            showsSelectionHandles = false
            pointerSelectionAnchor = characterIndex(at: start)
            followsCursor = false
            updatePointerSelection(to: point)
        case .changed:
            updatePointerSelection(to: point)
        case .ended:
            updatePointerSelection(to: point)
            pointerSelectionAnchor = nil
            if pointerSelectionText != nil {
                pointerMenu?.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
            }
        case .cancelled:
            pointerSelectionAnchor = nil
        default: break
        }
    }

    // 指では長押し位置の単語を選び、つまみを出す。範囲の変更はその後に個別のドラッグで扱う。
    @objc private func selectWithTouch(_ gesture: UILongPressGestureRecognizer) {
        let point = gesture.location(in: textView)
        switch gesture.state {
        case .began:
            pointerMenu?.dismissMenu()
            followsCursor = false
            showsSelectionHandles = true
            selectWord(at: point)
        case .ended:
            if pointerSelectionText != nil {
                pointerMenu?.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
            }
        case .cancelled:
            setPointerSelection(nil)
        default: break
        }
    }

    @objc private func dragSelectionHandle(_ gesture: UIPanGestureRecognizer) {
        guard let handle = gesture.view, let selection = pointerSelection else { return }
        let movesStart = handle === startHandle
        let point = gesture.location(in: self)
        switch gesture.state {
        case .began:
            // ハンドルのつまみと文字のキャレットは位置が異なる。押した点との差を保ってドラッグする。
            let index = movesStart ? selection.location : NSMaxRange(selection)
            guard let caret = selectionCaret(at: index) else { return }
            handleDragOffset = CGPoint(x: caret.midX - point.x, y: caret.midY - point.y)
            pointerMenu?.dismissMenu()
            fallthrough
        case .changed, .ended:
            let target = CGPoint(x: point.x + handleDragOffset.x, y: point.y + handleDragOffset.y)
            let textPoint = convert(target, to: textView)
            if let index = characterIndex(at: textPoint) {
                moveSelectionBoundary(to: index, movesStart: movesStart)
            }
            if gesture.state == .ended, pointerSelectionText != nil {
                pointerMenu?.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: textPoint))
            }
        default: break
        }
    }

    func moveSelectionBoundary(to index: Int, movesStart: Bool) {
        guard let selection = pointerSelection else { return }
        let start = movesStart ? max(0, min(index, NSMaxRange(selection) - 1)) : selection.location
        let end = movesStart ? NSMaxRange(selection) : min(textView.textStorage.length, max(start + 1, index))
        // 端が交差して空にならないようにし、絵文字などの途中で止まった場合は文字の境界まで含める。
        let range = (textView.text as NSString).rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start))
        setPointerSelection(range)
    }

    private func selectionCaret(at index: Int) -> CGRect? {
        guard let position = textView.position(from: textView.beginningOfDocument, offset: index) else { return nil }
        return textView.convert(textView.caretRect(for: position), to: self)
    }

    // スクロールや回転でキャレットが移動したら位置を計算し直し、可視範囲外のつまみは隠す。
    private func updateSelectionHandles() {
        for (handle, index) in [(startHandle, pointerSelection?.location), (endHandle, pointerSelection.map(NSMaxRange))] {
            guard showsSelectionHandles, let index, let caret = selectionCaret(at: index),
                  textView.frame.intersects(caret.insetBy(dx: -1, dy: 0)) else {
                handle.isHidden = true
                continue
            }
            // 開始側はキャレット上、終了側は下に置き、同じ行の短い選択でもつまみを分ける。
            let y = handle === startHandle ? caret.minY - 8 : caret.maxY + 8
            handle.frame = CGRect(x: caret.midX - 22, y: y - 22, width: 44, height: 44)
            handle.isHidden = false
        }
    }

    // 単語の区切りはUIKitに任せる。境界上の場合は前後の方向を調べ、UTF-16の位置に変換する。
    func selectWord(at point: CGPoint) {
        guard let position = textView.closestPosition(to: point),
              let word = textView.tokenizer.rangeEnclosingPosition(
                  position, with: .word, inDirection: .storage(.forward)
              ) ?? textView.tokenizer.rangeEnclosingPosition(
                  position, with: .word, inDirection: .storage(.backward)
              ) else {
            setPointerSelection(nil)
            return
        }
        let start = textView.offset(from: textView.beginningOfDocument, to: word.start)
        let length = textView.offset(from: word.start, to: word.end)
        setPointerSelection(NSRange(location: start, length: length))
    }

    private func characterIndex(at point: CGPoint) -> Int? {
        guard let position = textView.closestPosition(to: point) else { return nil }
        return textView.offset(from: textView.beginningOfDocument, to: position)
    }

    private func updatePointerSelection(to point: CGPoint) {
        guard let anchor = pointerSelectionAnchor, let end = characterIndex(at: point) else { return }
        // UITextViewのカーソル位置はUTF-16単位。両端を並べ替え、左向きのドラッグでも同じ範囲を選べるようにする。
        let range = NSRange(location: min(anchor, end), length: abs(end - anchor))
        setPointerSelection(range.length > 0 ? range : nil)
    }

    func setPointerSelection(_ range: NSRange?) {
        let storage = textView.textStorage
        if let previous = pointerSelection, let original = pointerSelectionOriginal,
           NSMaxRange(previous) <= storage.length {
            original.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: original.length)) { color, range, _ in
                let destination = NSRange(location: previous.location + range.location, length: range.length)
                if let color { storage.addAttribute(.backgroundColor, value: color, range: destination) }
                else { storage.removeAttribute(.backgroundColor, range: destination) }
            }
        }
        pointerSelection = nil
        pointerSelectionText = nil
        pointerSelectionOriginal = nil
        defer { updateSelectionHandles() }
        guard let range, range.length > 0, NSMaxRange(range) <= textView.textStorage.length else { return }
        pointerSelection = range
        let original = storage.attributedSubstring(from: range)
        pointerSelectionOriginal = original
        pointerSelectionText = original.string
        // 入力のフォーカスを保ったままハイライトし、解除時は端末が元々指定していた背景色を復元する。
        storage.addAttribute(.backgroundColor, value: UIColor.systemBlue, range: range)
    }

    func copyPointerSelection() {
        // メニューまたはCommand+Cを押したときだけ、選択した端末出力をクリップボードへ書き込む。
        if let pointerSelectionText { UIPasteboard.general.string = pointerSelectionText }
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard pointerSelectionText != nil else { return nil }
        let copy = UIAction(title: String(localized: "Copy"), image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
            self?.copyPointerSelection()
        }
        return UIMenu(children: [copy])
    }

    private func scheduleDraw() {
        // 出力が細かく届いても、画面全体の更新は最大およそ30回/秒にまとめる。
        guard drawingTask == nil else { return }
        drawingTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(33))
            guard let self, !Task.isCancelled else { return }
            drawingTask = nil
            drawScreen()
        }
    }

    // 固定幅セルをUIKitの属性付きテキストへ変換する。端末の列番号とUIKitのUTF-16位置を別々に管理する。
    private func drawScreen(preserving preservedOffset: CGPoint? = nil) {
        let previousOffset = textView.contentOffset
        let selection = textView.selectedRange
        let history = screen.usesAlternateScreen ? [] : screen.history
        let bold = UIFont.monospacedSystemFont(ofSize: font.pointSize, weight: .bold)
        let output = NSMutableAttributedString(string: "")
        let line = NSMutableParagraphStyle()
        line.minimumLineHeight = ceil(font.lineHeight)
        line.maximumLineHeight = line.minimumLineHeight
        let cursorRow = history.count + screen.cursor.row
        cursorCharacterIndex = 0
        for (row, cells) in (history + screen.lines).enumerated() {
            var runText = ""
            var runStyle = TerminalScreenModel.Style()
            var runInverted = false
            if row == cursorRow { cursorCharacterIndex = output.length }
            func flushRun() {
                guard !runText.isEmpty else { return }
                let foreground = runStyle.foreground.map(uiColor) ?? defaultForeground
                let background = runStyle.background.map(uiColor) ?? defaultBackground
                output.append(NSAttributedString(string: runText, attributes: [
                    .font: runStyle.bold ? bold : font,
                    .paragraphStyle: line,
                    .foregroundColor: runInverted ? background : foreground,
                    .backgroundColor: runInverted ? foreground : background,
                ]))
                runText.removeAll(keepingCapacity: true)
            }
            // 同じ装飾の連続セルをひとつの描画単位にし、出力が多いときの組版負荷を減らす。
            let cursor = screen.cursor
            for (column, cell) in cells.enumerated() {
                if row == cursorRow && column == screen.cursor.column {
                    cursorCharacterIndex = output.length + runText.utf16.count
                }
                guard let text = cell.text else { continue }
                // 変換中はUIKitが入力文字の後ろにカーソルを描く。SSH側のブロックは重ねない。
                let atCursor = screen.cursorVisible && !inputField.isComposing
                    && row == cursorRow && column == cursor.column
                let inverted = cell.style.inverse != atCursor
                if cell.style != runStyle || inverted != runInverted {
                    flushRun()
                    runStyle = cell.style
                    runInverted = inverted
                }
                runText.append(text)
            }
            flushRun()
            if row < history.count + screen.rows - 1 {
                output.append(NSAttributedString(string: "\n", attributes: [.font: font, .paragraphStyle: line]))
            }
        }
        let heldRange = pointerSelection
        let heldText = pointerSelectionText
        pointerSelectionOriginal = nil
        textView.attributedText = output
        // 更新で履歴が入れ替わった時は古い範囲を使わない。同じ内容が残っていれば色変更などでも選択を保持する。
        if let heldRange, NSMaxRange(heldRange) <= output.length,
           (output.string as NSString).substring(with: heldRange) == heldText {
            setPointerSelection(heldRange)
        } else {
            setPointerSelection(nil)
        }
        if selection.length > 0, NSMaxRange(selection) <= output.length {
            textView.selectedRange = selection
        }
        // TextKitの組版を確定してから末尾へ移動する。履歴を見ている間はユーザーの位置を維持する。
        textView.layoutManager.ensureLayout(for: textView.textContainer)
        textView.layoutIfNeeded()
        if let preservedOffset, !screen.usesAlternateScreen {
            textView.setContentOffset(CGPoint(x: 0, y: min(preservedOffset.y, bottomOffset)), animated: false)
        } else if followsCursor || screen.usesAlternateScreen {
            textView.setContentOffset(CGPoint(x: 0, y: bottomOffset), animated: false)
        } else {
            textView.setContentOffset(previousOffset, animated: false)
        }
        positionInputAtCursor()
        updateSelectionHandles()
    }

    // 入力が画面にエコーされない場合でも、その場でプロンプトへ戻る。
    // 描画の更新をサーバーからの応答に任せると、無反応のキーや通信の遅延中に履歴位置へ残ってしまう。
    private func resumeFollowingCursor() {
        followsCursor = true
        clearSelection()
        let target = bottomOffset
        guard textView.contentOffset.y != target else { return }
        textView.setContentOffset(CGPoint(x: 0, y: target), animated: false)
        positionInputAtCursor()
    }

    private var bottomOffset: CGFloat {
        max(0, textView.contentSize.height - textView.bounds.height)
    }

    // 手動スクロールだけを追従の切り替えに使う。描画のために行ったスクロールで閲覧状態を変えない。
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView.isTracking || scrollView.isDecelerating else { return }
        followsCursor = scrollView.contentOffset.y >= bottomOffset - 2
        positionInputAtCursor()
        updateSelectionHandles()
    }

    // IME候補の基準となるテキスト入力欄をリモートカーソルに重ね、キーボード上の可視領域内に収める。
    private func positionInputAtCursor() {
        guard let position = textView.position(from: textView.beginningOfDocument, offset: cursorCharacterIndex) else { return }
        let cursor = textView.convert(textView.caretRect(for: position), to: self)
        let viewport = textView.frame
        guard viewport.width > 8, viewport.height > 0 else { return }
        let x = min(max(cursor.minX, viewport.minX + 4), viewport.maxX - 8)
        let y = min(max(cursor.midY - font.lineHeight / 2, viewport.minY), max(viewport.minY, viewport.maxY - font.lineHeight))
        inputField.font = font
        inputField.frame = CGRect(x: x, y: y, width: max(8, viewport.maxX - x - 4), height: font.lineHeight)
    }

    private func uiColor(_ color: TerminalScreenModel.Color) -> UIColor {
        switch color {
        case .rgb(let red, let green, let blue):
            UIColor(red: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
        case .indexed(let index):
            Self.palette[index]
        }
    }

    private static let palette: [UIColor] = [
        .black, .systemRed, .systemGreen, .systemYellow, .systemBlue, .systemPink, .systemTeal, .lightGray,
        .darkGray, .red, .green, .yellow, .cyan, .magenta, .systemCyan, .white,
    ] + (16..<256).map { index in
        if index >= 232 {
            return UIColor(white: CGFloat(8 + (index - 232) * 10) / 255, alpha: 1)
        }
        let levels: [CGFloat] = [0, 95, 135, 175, 215, 255]
        let value = index - 16
        return UIColor(red: levels[value / 36] / 255, green: levels[value / 6 % 6] / 255,
                       blue: levels[value % 6] / 255, alpha: 1)
    }
}

// ポインタの座標は押下時に保存する。クリックだけなら失敗にして、通常のタップや右クリックに操作を渡す。
private final class TerminalPointerDragRecognizer: UIGestureRecognizer {
    private var initialWindowPoint: CGPoint?
    private var latestWindowPoint: CGPoint?
    private weak var activeTouch: UITouch?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first, touch.type == .indirectPointer,
              event.buttonMask.isEmpty || event.buttonMask == .primary else {
            state = .failed
            return
        }
        activeTouch = touch
        let point = touch.location(in: nil)
        initialWindowPoint = point
        latestWindowPoint = point
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let activeTouch, touches.contains(activeTouch), let initialWindowPoint else { return }
        let point = activeTouch.location(in: nil)
        latestWindowPoint = point
        if state == .possible {
            if hypot(point.x - initialWindowPoint.x, point.y - initialWindowPoint.y) >= 2 {
                state = .began
            }
        } else if state == .began || state == .changed {
            state = .changed
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if let activeTouch { latestWindowPoint = activeTouch.location(in: nil) }
        state = state == .possible ? .failed : .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = state == .possible ? .failed : .cancelled
    }

    override func reset() {
        super.reset()
        initialWindowPoint = nil
        latestWindowPoint = nil
        activeTouch = nil
    }

    func startLocation(in view: UIView) -> CGPoint? {
        initialWindowPoint.map { view.convert($0, from: nil) }
    }

    override func location(in view: UIView?) -> CGPoint {
        guard let latestWindowPoint else { return super.location(in: view) }
        return view?.convert(latestWindowPoint, from: nil) ?? latestWindowPoint
    }
}

// UIKitに変換・貼り付けを任せ、確定前のmarked textはSSHへ流さない。
private final class NativeTerminalInputField: UITextField {
    var onCommit: ((String) -> Void)?
    var onEmptyDelete: (() -> Void)?
    var onArrow: ((String) -> Void)?
    var onEscape: (() -> Void)?
    var onTab: (() -> Void)?
    var hasTerminalSelection: (() -> Bool)?
    var onCopyTerminalSelection: (() -> Void)?
    var onCompositionChange: (() -> Void)?
    private(set) var isComposing = false
    var compositionColor = UIColor.white {
        didSet {
            textColor = compositionColor
            if isComposing { tintColor = compositionColor }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        addTarget(self, action: #selector(handleEditingChange), for: .editingChanged)
    }

    required init?(coder: NSCoder) { nil }

    override var keyCommands: [UIKeyCommand]? {
        // 入力欄がフォーカスを持つ間は、物理TabをUIKitのフォーカス移動より先に処理する。
        let tab = UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(sendHardwareTab))
        tab.wantsPriorityOverSystemBehavior = true
        var commands = (super.keyCommands ?? []) + [tab]
        // iPadOSがEscapeを画面の操作に使う前にSSHへ渡す。IME変換中はUIKitにキーを任せる。
        if markedTextRange == nil {
            let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(sendHardwareEscape))
            escape.wantsPriorityOverSystemBehavior = true
            commands.append(escape)
            // 矢印もフォーカス中の入力欄で受け、UIKitによるカーソル移動より先にSSHへ渡す。
            // 画面の矢印ボタンと同じ送信経路で、Vimなどが指定したカーソルモードに従う。
            for input in [UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow,
                          UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow] {
                let arrow = UIKeyCommand(input: input, modifierFlags: [], action: #selector(arrowCommand(_:)))
                arrow.wantsPriorityOverSystemBehavior = true
                commands.append(arrow)
            }
        }
        if hasTerminalSelection?() == true {
            let copy = UIKeyCommand(input: "c", modifierFlags: .command, action: #selector(copyTerminalSelection))
            copy.wantsPriorityOverSystemBehavior = true
            commands.append(copy)
        }
        return commands
    }

    @objc private func arrowCommand(_ command: UIKeyCommand) {
        switch command.input {
        case UIKeyCommand.inputUpArrow: onArrow?("A")
        case UIKeyCommand.inputDownArrow: onArrow?("B")
        case UIKeyCommand.inputRightArrow: onArrow?("C")
        case UIKeyCommand.inputLeftArrow: onArrow?("D")
        default: break
        }
    }

    @objc private func sendHardwareEscape() { onEscape?() }
    @objc private func sendHardwareTab() { onTab?() }
    @objc private func copyTerminalSelection() { onCopyTerminalSelection?() }

    override func insertText(_ text: String) {
        if markedTextRange == nil && !hasText {
            onCommit?(text)
        } else {
            super.insertText(text)
            commitUnmarkedText()
        }
    }

    override func deleteBackward() {
        if markedTextRange != nil || hasText {
            super.deleteBackward()
        } else {
            onEmptyDelete?()
        }
    }

    override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        super.setMarkedText(markedText, selectedRange: selectedRange)
        updateComposition()
    }

    override func unmarkText() {
        super.unmarkText()
        handleEditingChange()
    }

    @objc private func handleEditingChange() {
        updateComposition()
        commitUnmarkedText()
    }

    // 未確定文字がある間だけUIKitのキャレットを出す。通常時はリモート端末のブロックカーソルを表示する。
    private func updateComposition() {
        let composing = markedTextRange != nil && hasText
        guard isComposing != composing else { return }
        isComposing = composing
        tintColor = composing ? compositionColor : .clear
        onCompositionChange?()
    }

    @objc func commitUnmarkedText() {
        guard markedTextRange == nil, let text, !text.isEmpty else { return }
        self.text = nil
        onCommit?(text)
    }
}


#if DEBUG
#Preview("ターミナルと特殊キー") {
    @Previewable @State var textSize = TerminalTextSize.standard
    NativeTerminalView(connection: TerminalPreviewSession(), textSize: $textSize,
                       settings: TerminalSettings(), didEnd: { _ in }, didRejectInput: {})
}
#endif
