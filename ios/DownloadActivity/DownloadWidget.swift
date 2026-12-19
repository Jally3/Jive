import ActivityKit
import SwiftUI
import WidgetKit

private let downloads = URL(string: "jive-downloads://app/downloads")
private let gold = Color(red: 0.98, green: 0.73, blue: 0.24)

@main
struct DownloadWidgets: WidgetBundle {
  var body: some Widget { DownloadWidget() }
}

private struct DownloadWidget: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: DownloadAttributes.self) { context in
      HStack(spacing: 14) {
        Image(systemName: "arrow.down.circle.fill")
          .font(.largeTitle).foregroundStyle(gold)
        Summary(context: context)
      }
      .padding(.horizontal, 18).padding(.vertical, 14)
      .activityBackgroundTint(Color(red: 0.06, green: 0.08, blue: 0.13))
      .activitySystemActionForegroundColor(.white)
      .widgetURL(downloads)
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.center) {
          Summary(context: context).padding(.horizontal, 6)
        }
      } compactLeading: {
        Image(systemName: context.isStale ? "clock" : "arrow.down.circle.fill")
          .foregroundStyle(gold)
      } compactTrailing: {
        Text(context.isStale ? "等待" : "\(context.state.percent)%")
          .font(.caption).monospacedDigit().foregroundStyle(gold)
      } minimal: {
        ZStack {
          Circle().stroke(.white.opacity(0.28), lineWidth: 2)
          Circle().trim(from: 0, to: CGFloat(context.state.percent) / 100)
            .stroke(gold, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .rotationEffect(.degrees(-90))
          Image(systemName: context.isStale ? "clock" : "arrow.down")
            .font(.caption2.bold()).foregroundStyle(gold)
        }.padding(2)
        .accessibilityLabel("下载进度 \(context.state.percent)%")
      }
      .widgetURL(downloads)
      .keylineTint(gold)
    }
  }
}

private struct Summary: View {
  let context: ActivityViewContext<DownloadAttributes>
  private var state: DownloadAttributes.ContentState { context.state }

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(spacing: 6) {
        Text(context.isStale ? "等待更新" : state.phase)
          .font(.headline).lineLimit(1).minimumScaleFactor(0.75)
        Spacer(minLength: 4)
        Text("\(state.percent)%").font(.title3.bold()).foregroundStyle(gold)
      }
      ProgressView(value: Double(state.percent), total: 100).tint(gold)
      HStack {
        Text("已完成 \(state.completed)/\(state.total) 集")
        Spacer(minLength: 4)
        if !context.isStale && state.bytesPerSecond > 0 {
          Text(ByteCountFormatter.string(fromByteCount: Int64(state.bytesPerSecond),
                                         countStyle: .file) + "/s")
        }
      }.font(.caption).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
    }.foregroundStyle(.white).monospacedDigit()
  }
}
