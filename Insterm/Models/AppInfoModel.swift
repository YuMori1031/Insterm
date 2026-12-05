//
//  AppInfoModel.swift
//  Insterm
//
//  Created by Yusuke Mori on 2024/03/04.
//

import SwiftUI

// アプリ情報の1行。外部URLはOSへ渡し、アプリ内で開く行は遷移先のビューを持つ。
struct AppInfoModel: Identifiable {
    let id = UUID()
    let title: String
    let iconName: String
    let destinationView: AnyView?
    let url: URL?
}
