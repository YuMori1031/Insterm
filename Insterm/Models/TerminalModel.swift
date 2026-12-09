//
//  TerminalModel.swift
//  Insterm
//
//  Created by Yusuke Mori on 2024/04/13.
//

import SwiftUI
import UIKit

// 端末の文字サイズを表示や永続化のどちらから変更しても、同じ範囲に収める。
enum TerminalTextSize {
    static let standard: CGFloat = 12
    static let limits: ClosedRange<CGFloat> = 10...40

    static func clamped(_ size: CGFloat) -> CGFloat {
        min(max(size, limits.lowerBound), limits.upperBound)
    }
}

// 端末の描画と送受信に渡す設定。接続や認証情報とは独立して更新できる。
struct TerminalSettings {
    var foreground = SwiftUI.Color.white
    var background = SwiftUI.Color.black
    var inputEncoding = TerminalEncoding.utf8
    var outputEncoding = TerminalEncoding.utf8
}

// 認証後の接続を設定画面から端末へ引き渡す。画面に表示するホスト名もこの時点の値を使う。
struct SSHTerminalModel {
    var connection: any SSHSession
    // 保存済みホストは表示名、クイック接続は入力したアドレスを渡す。
    var title: String
}


// 保存用の値は色を8ビットsRGBで持つ。SwiftUIの色オブジェクトはSwiftDataの属性には載せない。
struct TerminalPreferences: Equatable {
    var textSize: Double = Double(TerminalTextSize.standard)
    var foregroundRGB: Int = 0xFFFFFF
    var backgroundRGB: Int = 0
    var inputEncodingName = TerminalEncoding.utf8.rawValue
    var outputEncodingName = TerminalEncoding.utf8.rawValue

    init() {}

    init(profile: HostProfileModel) {
        textSize = Double(TerminalTextSize.clamped(CGFloat(profile.textSize)))
        foregroundRGB = profile.foregroundRGB
        backgroundRGB = profile.backgroundRGB
        inputEncodingName = profile.inputEncodingName
        outputEncodingName = profile.outputEncodingName
    }

    init(textSize: CGFloat, settings: TerminalSettings) {
        self.textSize = Double(TerminalTextSize.clamped(textSize))
        foregroundRGB = Self.rgb(settings.foreground)
        backgroundRGB = Self.rgb(settings.background)
        inputEncodingName = settings.inputEncoding.rawValue
        outputEncodingName = settings.outputEncoding.rawValue
    }

    var terminalSettings: TerminalSettings {
        TerminalSettings(
            foreground: Self.color(from: foregroundRGB),
            background: Self.color(from: backgroundRGB),
            inputEncoding: TerminalEncoding(rawValue: inputEncodingName) ?? .utf8,
            outputEncoding: TerminalEncoding(rawValue: outputEncodingName) ?? .utf8
        )
    }

    // 現在のセッションで変更した属性だけを書き戻す。同期で届いた別の設定を丸ごと上書きしない。
    func applyChanges(since previous: Self, to profile: HostProfileModel) {
        if textSize != previous.textSize { profile.textSize = textSize }
        if foregroundRGB != previous.foregroundRGB { profile.foregroundRGB = foregroundRGB }
        if backgroundRGB != previous.backgroundRGB { profile.backgroundRGB = backgroundRGB }
        if inputEncodingName != previous.inputEncodingName { profile.inputEncodingName = inputEncodingName }
        if outputEncodingName != previous.outputEncodingName { profile.outputEncodingName = outputEncodingName }
    }

    static func rgb(_ color: Color) -> Int {
        let uiColor = UIColor(color).resolvedColor(with: UITraitCollection.current)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let components = uiColor.cgColor.converted(to: space, intent: .relativeColorimetric, options: nil)?.components,
              components.count >= 3 else { return 0 }
        return components.prefix(3).reduce(0) { rgb, component in
            (rgb << 8) | Int((min(1, max(0, component)) * 255).rounded())
        }
    }

    private static func color(from rgb: Int) -> Color {
        Color(.sRGB, red: Double((rgb >> 16) & 255) / 255,
              green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}
