//
//  NativeTerminalInputField.swift
//  Insterm
//
//  Created by Yusuke Mori on 2026/12/14.
//

import UIKit

// ツールバーと物理キーを同じ定義にまとめ、リモート端末へ送るシーケンスを一致させる。
struct TerminalSpecialKey {
    let title: String
    let input: String?
    let sequence: String
    var modifiers: UIKeyModifierFlags = []
    var applicationCursor = false

    func sequence(applicationCursorMode: Bool) -> String {
        guard applicationCursor else { return sequence }
        return (applicationCursorMode ? "\u{1B}O" : "\u{1B}[") + sequence
    }

    static let escape = Self(title: "Esc", input: UIKeyCommand.inputEscape, sequence: "\u{1B}")
    static let tab = Self(title: "Tab", input: "\t", sequence: "\t")
    static let insert = Self(title: "Ins", input: nil, sequence: "\u{1B}[2~")
    static let delete = Self(title: "Del", input: nil, sequence: "\u{1B}[3~")
    static let arrows: [Self] = [
        .init(title: "↑", input: UIKeyCommand.inputUpArrow, sequence: "A", applicationCursor: true),
        .init(title: "↓", input: UIKeyCommand.inputDownArrow, sequence: "B", applicationCursor: true),
        .init(title: "←", input: UIKeyCommand.inputLeftArrow, sequence: "D", applicationCursor: true),
        .init(title: "→", input: UIKeyCommand.inputRightArrow, sequence: "C", applicationCursor: true)
    ]
    static let navigation: [Self] = [
        .init(title: "Home", input: UIKeyCommand.inputHome, sequence: "H", applicationCursor: true),
        .init(title: "End", input: UIKeyCommand.inputEnd, sequence: "F", applicationCursor: true),
        .init(title: "PgUp", input: UIKeyCommand.inputPageUp, sequence: "\u{1B}[5~"),
        .init(title: "PgDn", input: UIKeyCommand.inputPageDown, sequence: "\u{1B}[6~"),
        insert, delete, .init(title: "⇧Tab", input: "\t", sequence: "\u{1B}[Z", modifiers: .shift)
    ]

    static let functions: [Self] = {
        let inputs = [UIKeyCommand.f1, UIKeyCommand.f2, UIKeyCommand.f3, UIKeyCommand.f4,
                      UIKeyCommand.f5, UIKeyCommand.f6, UIKeyCommand.f7, UIKeyCommand.f8,
                      UIKeyCommand.f9, UIKeyCommand.f10, UIKeyCommand.f11, UIKeyCommand.f12]
        // xtermではF1〜F4と、F5以降で異なる形式を使う。
        let suffixes = ["OP", "OQ", "OR", "OS", "[15~", "[17~", "[18~", "[19~", "[20~", "[21~", "[23~", "[24~"]
        return zip(inputs, suffixes).enumerated().map { index, pair in
            Self(title: "F\(index + 1)", input: pair.0, sequence: "\u{1B}" + pair.1)
        }
    }()

    // Commandによるコピー・ペーストや、Optionを使った文字入力はUIKitに任せる。
    static let controlKeys: [Self] = Array("abcdefghijklmnopqrstuvwxyz@[]\\^_?").map { character in
        let input = String(character)
        let byte = character.asciiValue ?? 0
        let value = byte == 0x3F ? 0x7F : byte & 0x1F
        return Self(title: input, input: input, sequence: String(UnicodeScalar(value)), modifiers: .control)
    }

    static let hardware = [escape, tab] + arrows + navigation + functions + controlKeys
}

// UIKitに変換・貼り付けを任せ、確定前のmarked textはSSHへ流さない。
final class NativeTerminalInputField: UITextField {
    var onPaste: (() -> Void)?
    var onCommit: ((String) -> Void)?
    var onEmptyDelete: (() -> Void)?
    var onSpecialKey: ((TerminalSpecialKey) -> Void)?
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
        var commands = super.keyCommands ?? []
        // IME変換中はUIKitが候補選択を処理する。通常入力時だけ端末のキーを優先する。
        if markedTextRange == nil {
            commands += TerminalSpecialKey.hardware.compactMap { key in
                guard let input = key.input else { return nil }
                let command = UIKeyCommand(input: input, modifierFlags: key.modifiers, action: #selector(sendHardwareKey(_:)))
                command.wantsPriorityOverSystemBehavior = true
                return command
            }
        }
        if hasTerminalSelection?() == true {
            let copy = UIKeyCommand(input: "c", modifierFlags: .command, action: #selector(copyTerminalSelection))
            copy.wantsPriorityOverSystemBehavior = true
            commands.append(copy)
        }
        return commands
    }

    @objc private func sendHardwareKey(_ command: UIKeyCommand) {
        guard markedTextRange == nil, let key = TerminalSpecialKey.hardware.first(where: {
            $0.input == command.input && $0.modifiers == command.modifierFlags
        }) else { return }
        onSpecialKey?(key)
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard markedTextRange == nil else { return super.pressesBegan(presses, with: event) }
        // HIDで前方削除を区別し、通常のBackspaceは引き続きdeleteBackwardに任せる。
        let remaining = presses.filter { press in
            guard let key = press.key, key.modifierFlags.isEmpty else { return true }
            switch key.keyCode {
            case .keyboardInsert: onSpecialKey?(.insert)
            case .keyboardDeleteForward: onSpecialKey?(.delete)
            default: return true
            }
            return false
        }
        if !remaining.isEmpty { super.pressesBegan(remaining, with: event) }
    }

    @objc private func copyTerminalSelection() { onCopyTerminalSelection?() }

    override func paste(_ sender: Any?) {
        // Command+Vと端末の長押しメニューを同じ貼り付け処理に通す。
        guard markedTextRange == nil, let onPaste else { return super.paste(sender) }
        onPaste()
    }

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
