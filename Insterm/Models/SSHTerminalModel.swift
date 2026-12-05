//
//  SSHTerminalModel.swift
//  Insterm
//
//  Created by Yusuke Mori on 2024/04/13.
//

// 認証後の接続を設定画面から端末へ引き渡す。画面に表示するホスト名もこの時点の値を使う。
struct SSHTerminalModel {
    var connection: any SSHSession
    var hostname: String
}
