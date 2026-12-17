//
//  ContentModel.swift
//  Insterm
//
//  Created by Yusuke Mori on 2024/02/28.
//

// ホームの1行分の表示データ。翻訳されるタイトルと遷移先の識別子を分ける。
struct ContentModel {
    enum Destination: Hashable {
        case savedConnections, quickConnect, privateKeys, knownHosts, terminalLogs, about
    }

    var destination: Destination
    var title: String
    var iconName: String?
    // nilの項目は独立したグループに配置し、見出しだけを省く。
    var section: String?
}
