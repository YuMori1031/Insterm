//
//  NativeTerminalInputField.swift
//  Insterm
//
//  Created by Yusuke Mori on 2026/12/14.
//

import UIKit

// UIKitに変換・貼り付けを任せ、確定前のmarked textはSSHへ流さない。
final class NativeTerminalInputField: UITextField {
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
