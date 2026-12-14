//
//  TerminalTextRenderer.swift
//  Insterm
//
//  Created by Yusuke Mori on 2026/12/14.
//

import UIKit

// セルの装飾をUIKit向けに変換し、IMEの配置に必要なUTF-16位置を一緒に返す。
@MainActor
enum TerminalTextRenderer {
    static func render(_ screen: TerminalScreenModel, font: UIFont, defaultForeground: UIColor,
                       defaultBackground: UIColor, isComposing: Bool) -> (text: NSAttributedString, cursorIndex: Int) {
        let history = screen.usesAlternateScreen ? [] : screen.history
        let bold = UIFont.monospacedSystemFont(ofSize: font.pointSize, weight: .bold)
        let output = NSMutableAttributedString(string: "")
        let line = NSMutableParagraphStyle()
        line.minimumLineHeight = ceil(font.lineHeight)
        line.maximumLineHeight = line.minimumLineHeight
        let cursorRow = history.count + screen.cursor.row
        var cursorCharacterIndex = 0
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
                let atCursor = screen.cursorVisible && !isComposing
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
        return (output, cursorCharacterIndex)
    }

    private static func uiColor(_ color: TerminalScreenModel.Color) -> UIColor {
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
