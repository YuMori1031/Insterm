import ActivityKit
import SwiftUI
import WidgetKit

@main
struct InstermLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SSHActivityAttributes.self) { context in
            HStack {
                Image(systemName: "terminal")
                VStack(alignment: .leading) {
                    Text("Insterm")
                    Text("\(context.state.count) SSH sessions")
                    if context.isStale || context.state.needsVerification {
                        Text("Connection status unverified").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            .padding()
            .widgetURL(URL(string: "insterm-session://open"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: "terminal") }
                DynamicIslandExpandedRegion(.trailing) { Text(context.state.count, format: .number) }
                DynamicIslandExpandedRegion(.bottom) {
                    if context.isStale || context.state.needsVerification {
                        Text("Connection status unverified")
                    } else {
                        Text("\(context.state.count) SSH sessions")
                    }
                }
            } compactLeading: {
                Image(systemName: context.isStale || context.state.needsVerification ? "exclamationmark.circle" : "terminal")
            } compactTrailing: {
                Text(context.state.count, format: .number)
            } minimal: {
                Image(systemName: "terminal")
            }
            .widgetURL(URL(string: "insterm-session://open"))
        }
    }
}
