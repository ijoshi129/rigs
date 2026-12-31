import ActivityKit
import SwiftUI
import WidgetKit

@main
struct RigsWidgets: WidgetBundle {
    var body: some Widget {
        RigLiveActivity()
        StartHeatingControl()
        HeatPresetControl()
        StopHeatingControl()
    }
}

/// The views live in Rigs/Shared/RigActivityViews.swift.
struct RigLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RigActivityAttributes.self) { context in
            ActivityLockScreen(attributes: context.attributes, state: context.state.shown(isStale: context.isStale))
                .environment(\.rigActivityStale, context.isStale)
                .activityBackgroundTint(Theme.background)
                .activitySystemActionForegroundColor(Theme.accent)
        } dynamicIsland: { context in
            // Stale content is drawn as out of touch, never as a live reading.
            let s = context.state.shown(isStale: context.isStale)
            let a = context.attributes
            let stale = context.isStale
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ActivityTemperature(state: s, attributes: a, size: 40)
                        .padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    ActivityTrailing(state: s, size: 22)
                        .frame(maxHeight: .infinity, alignment: .center)
                        .padding(.trailing, 6)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    ActivityExpandedBottom(attributes: a, state: s)
                        .environment(\.rigActivityStale, stale)
                        .padding(.horizontal, 6)
                }
            } compactLeading: {
                ActivityCompactLeading(state: s, attributes: a)
            } compactTrailing: {
                ActivityCompactTrailing(state: s)
            } minimal: {
                ActivityMinimal(state: s, attributes: a)
            }
            .keylineTint(s.phase == .lost ? Theme.ink2 : Theme.accent)
        }
    }
}
