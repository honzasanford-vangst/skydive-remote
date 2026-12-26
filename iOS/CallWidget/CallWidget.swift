import ActivityKit
import SwiftUI
import WidgetKit

@main
struct CallWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CallAttributes.self) { context in
            HStack(spacing: 14) {
                Image(systemName: "desktopcomputer").font(.title).foregroundStyle(.mint)
                VStack(alignment: .leading) {
                    Text("Call Mac").font(.headline)
                    Text(context.state.status).font(.subheadline)
                }
                Spacer()
                Text(context.attributes.started, style: .timer).monospacedDigit().multilineTextAlignment(.trailing)
            }.padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Label("Call Mac", systemImage: "desktopcomputer") }
                DynamicIslandExpandedRegion(.trailing) { Text(context.attributes.started, style: .timer).monospacedDigit() }
                DynamicIslandExpandedRegion(.bottom) { Text(context.state.status) }
            } compactLeading: {
                Image(systemName: "desktopcomputer").foregroundStyle(.mint)
            } compactTrailing: {
                Text(context.attributes.started, style: .timer).monospacedDigit().frame(width: 52)
            } minimal: {
                Image(systemName: "phone.fill")
            }
        }
    }
}
