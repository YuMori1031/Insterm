//
//  InstermLiveActivity.swift
//  Insterm
//
//  Created by Yusuke Mori on 2026/12/10.
//

import ActivityKit
import SwiftUI
import WidgetKit

@main
struct InstermLiveActivity: Widget {
    var body: some WidgetConfiguration {
        // ロック画面用。アプリから届いた件数を表示し、確認できない状態は本文でも伝える。
        ActivityConfiguration(for: SSHActivityAttributes.self) { context in
            HStack {
                Image(systemName: "terminal")
                VStack(alignment: .leading) {
                    Text(verbatim: "Insterm")
                    Text("\(context.state.count, specifier: "%lld") SSH sessions")
                    // staleはActivityKit側の期限切れ、needsVerificationはアプリ側の状態を示す。
                    if context.isStale || context.state.needsVerification {
                        Text("Connection status unverified").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            .padding()
            // タップするとInstermのセッション一覧を開く。遷移はHostsViewで処理する。
            .widgetURL(URL(string: "insterm-session://open"))
        } dynamicIsland: { context in
            // 展開時は状態を文章で説明し、通常の表示では記号と件数で伝える。
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: "terminal") }
                DynamicIslandExpandedRegion(.trailing) { Text(context.state.count, format: .number) }
                DynamicIslandExpandedRegion(.bottom) {
                    if context.isStale || context.state.needsVerification {
                        Text("Connection status unverified")
                    } else {
                        Text("\(context.state.count, specifier: "%lld") SSH sessions")
                    }
                }
            } compactLeading: {
                Image(systemName: context.isStale || context.state.needsVerification ? "exclamationmark.circle" : "terminal")
            } compactTrailing: {
                Text(context.state.count, format: .number)
            } minimal: {
                // 他のアクティビティと並ぶ最小表示では、Instermを識別するアイコンを出す。
                Image(systemName: "terminal")
            }
            .widgetURL(URL(string: "insterm-session://open"))
        }
    }
}
