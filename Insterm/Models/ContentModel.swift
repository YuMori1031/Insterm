//
//  ContentModel.swift
//  Insterm
//
//  Created by Yusuke Mori on 2024/02/28.
//

// ホームの1行分の表示データ。sectionでグループ化し、titleを現在の画面遷移の判定にも使う。
struct ContentModel {
    var title: String
    var iconName: String
    var section: String
}
