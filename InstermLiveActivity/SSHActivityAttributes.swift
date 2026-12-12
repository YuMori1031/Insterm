//
//  SSHActivityAttributes.swift
//  Insterm
//
//  Created by Yusuke Mori on 2026/12/10.
//

import ActivityKit

// アプリ本体とWidgetKit拡張が共有する表示データ。ロック画面にも表示されるため、
// ホスト名や認証情報は渡さず、接続数と確認状態だけを保持する。
struct SSHActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        // アプリが最後に把握した、終了していないSSHセッションの件数。
        let count: Int
        // アプリが非アクティブな間は、表示中の件数が現在の接続状態と一致するか確認できない。
        let needsVerification: Bool
    }
}
