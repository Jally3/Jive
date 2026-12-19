import ActivityKit

@available(iOS 16.2, *)
struct DownloadAttributes: ActivityAttributes {
  // No media identifier, URL, title or credentials cross into the widget.
  struct ContentState: Codable, Hashable {
    let total: Int
    let completed: Int
    let percent: Int
    let phase: String
    let bytesPerSecond: Int
  }

  let batch: String
}
