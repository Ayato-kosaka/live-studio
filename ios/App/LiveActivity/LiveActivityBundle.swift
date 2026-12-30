import ActivityKit
import SwiftUI
import WidgetKit

@main
struct LiveActivityBundle: WidgetBundle {
    var body: some Widget { LiveActivity() }
}

/// ロック画面と Dynamic Island の、配信中の印。押すとアプリに戻る。
struct LiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LiveAttributes.self) { context in
            HStack(spacing: 10) {
                Mark(state: context.state)
                Spacer()
                if context.state.micMuted { Image(systemName: "mic.slash.fill").accessibilityLabel("消音中") }
                Elapsed(since: context.state.startedAt).font(.title2.bold())
            }
            .padding(16)
            .foregroundStyle(.white)
            .activityBackgroundTint(.black.opacity(0.8))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Mark(state: context.state) }
                DynamicIslandExpandedRegion(.trailing) { Elapsed(since: context.state.startedAt).font(.title3.bold()) }
                DynamicIslandExpandedRegion(.bottom) { if context.state.micMuted { Label("消音中", systemImage: "mic.slash.fill") } }
            } compactLeading: {
                Dot(state: context.state)
            } compactTrailing: {
                Elapsed(since: context.state.startedAt).frame(maxWidth: 56)
            } minimal: {
                Dot(state: context.state)
            }
        }
    }
}

private struct Dot: View {
    let state: LiveAttributes.ContentState

    var body: some View {
        Image(systemName: state.reconnecting ? "wifi.exclamationmark" : "circle.fill")
            .foregroundStyle(state.reconnecting ? .orange : .red)
            .accessibilityLabel(state.reconnecting ? "つなぎ直し中" : "配信中")
    }
}

private struct Mark: View {
    let state: LiveAttributes.ContentState

    var body: some View {
        HStack(spacing: 8) {
            Dot(state: state).accessibilityHidden(true)
            Text(state.reconnecting ? "つなぎ直し中" : "配信中").font(.headline)
        }
    }
}

/// 時計は OS が進める。毎秒の知らせは送らない。
private struct Elapsed: View {
    let since: Date

    var body: some View {
        Text(timerInterval: since...Date.distantFuture, countsDown: false)
            .monospacedDigit()
            .multilineTextAlignment(.trailing)
            .accessibilityLabel("配信した時間")
    }
}
