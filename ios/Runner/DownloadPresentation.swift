import ActivityKit
import Flutter
import UIKit
import UserNotifications

/// Only Dart's verified queue can complete a batch. A URLSession receipt alone
/// is not evidence that a video can be played offline.
final class DownloadPresentation: NSObject, UNUserNotificationCenterDelegate {
  static let shared = DownloadPresentation()
  private let defaults = UserDefaults.standard
  private let membersKey = "jive.download.members"
  private let batchKey = "jive.download.batch"
  private let reminderPrefix = "jive.download.summary."
  private let permissionRequests = DispatchGroup()
  private var channel: FlutterMethodChannel?
  private var ready = false
  private var pendingOpen = false

  func install() {
    UNUserNotificationCenter.current().delegate = self
  }

  func register(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "jive/download_presentation", binaryMessenger: messenger)
    self.channel = channel
    ready = false
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { result(nil); return }
      switch call.method {
      case "ready":
        self.ready = true
        result(self.defaults.stringArray(forKey: self.membersKey) ?? [])
        if self.pendingOpen { self.openDownloads() }
      case "requestPermission":
        self.requestPermission()
        result(nil)
      case "sync":
        guard let data = call.arguments as? [String: Any],
              let members = data["members"] as? [String] else {
          result(FlutterError(code: "invalid", message: "下载汇总数据无效", details: nil))
          return
        }
        self.sync(data, members: members)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func requestPermission() {
    let center = UNUserNotificationCenter.current()
    permissionRequests.enter()
    center.getNotificationSettings { [permissionRequests] settings in
      guard settings.authorizationStatus == .notDetermined else {
        permissionRequests.leave()
        return
      }
      DispatchQueue.main.async {
        guard UIApplication.shared.applicationState == .active else {
          permissionRequests.leave()
          return
        }
        center.requestAuthorization(options: [.alert]) { _, _ in permissionRequests.leave() }
      }
    }
  }

  private func sync(_ data: [String: Any], members: [String]) {
    let previous = defaults.string(forKey: batchKey)
    let batch = previous ?? UUID().uuidString
    if members.isEmpty {
      defaults.removeObject(forKey: batchKey)
      defaults.removeObject(forKey: membersKey)
      if previous != nil, data["notify"] as? Bool == true {
        // A cached batch may finish while the first permission prompt is open.
        // Only the reminder waits; always close the live activity immediately.
        permissionRequests.notify(queue: .main) {
          self.notify(batch, completed: data["completed"] as? Int ?? 0,
                      failed: data["failed"] as? Int ?? 0)
        }
      }
    } else {
      if previous == nil { defaults.set(batch, forKey: batchKey) }
      if defaults.stringArray(forKey: membersKey) != members {
        defaults.set(members, forKey: membersKey)
      }
    }

    if #available(iOS 16.2, *) {
      let state: DownloadAttributes.ContentState?
      if !members.isEmpty, let phase = data["phase"] as? String {
        state = DownloadAttributes.ContentState(
          total: members.count, completed: data["completed"] as? Int ?? 0,
          percent: data["percent"] as? Int ?? 0, phase: phase,
          bytesPerSecond: data["speed"] as? Int ?? 0)
      } else {
        state = nil
      }
      Task { @MainActor in DownloadLiveActivity.shared.apply(batch: batch, state: state) }
    }
  }

  private func notify(_ batch: String, completed: Int, failed: Int) {
    guard completed + failed > 0 else { return }
    let center = UNUserNotificationCenter.current()
    let id = reminderPrefix + batch
    center.getNotificationSettings { settings in
      switch settings.authorizationStatus {
      case .authorized, .provisional: break
      default: return
      }
      let content = UNMutableNotificationContent()
      content.title = failed == 0 ? "下载完成" : "下载结果"
      content.body = failed == 0
        ? "已完成 \(completed) 集，可离线观看"
        : "已完成 \(completed) 集，\(failed) 集待处理"
      content.threadIdentifier = "jive.downloads"
      center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter,
                              willPresent notification: UNNotification,
                              withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    // A batch may finalize on foreground reconciliation. Keep the summary in
    // Notification Center without interrupting playback with a banner.
    if #available(iOS 14.0, *), notification.request.identifier.hasPrefix(reminderPrefix) {
      completionHandler([.list])
    } else {
      completionHandler([])
    }
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter,
                              didReceive response: UNNotificationResponse,
                              withCompletionHandler completionHandler: @escaping () -> Void) {
    if response.notification.request.identifier.hasPrefix(reminderPrefix),
       response.actionIdentifier == UNNotificationDefaultActionIdentifier {
      DispatchQueue.main.async { self.openDownloads() }
    }
    completionHandler()
  }

  private func openDownloads() {
    pendingOpen = !ready
    if ready { channel?.invokeMethod("open", arguments: nil) }
  }
}

@available(iOS 16.2, *)
@MainActor
private final class DownloadLiveActivity {
  static let shared = DownloadLiveActivity()
  private typealias Live = Activity<DownloadAttributes>
  private var startedBatch: String?
  private var lastUpdate = Date.distantPast
  private var updates: Task<Void, Never>?

  func apply(batch: String, state: DownloadAttributes.ContentState?) {
    // Serialize ActivityKit writes so a delayed update can't undo a terminal event.
    let previous = updates
    updates = Task {
      await previous?.value
      await render(batch: batch, state: state)
    }
  }

  private func render(batch: String, state: DownloadAttributes.ContentState?) async {
    var current: Live?
    for activity in Live.activities {
      if state != nil && activity.attributes.batch == batch && current == nil {
        current = activity
      } else {
        await activity.end(nil, dismissalPolicy: .immediate)
      }
    }
    guard let state else { startedBatch = nil; return }
    let now = Date()
    let content = ActivityContent(state: state, staleDate: now.addingTimeInterval(30))
    if let activity = current {
      startedBatch = batch
      let prior = activity.content.state
      let age = now.timeIntervalSince(lastUpdate)
      let lostSpeed = prior.bytesPerSecond > 0 && state.bytesPerSecond == 0
      if !lostSpeed && prior.phase == state.phase && prior.completed == state.completed &&
        (age < 5 || (state == prior && age < 20)) { return }
      lastUpdate = now
      await activity.update(content)
    } else if startedBatch != batch, UIApplication.shared.applicationState == .active,
              ActivityAuthorizationInfo().areActivitiesEnabled {
      do {
        _ = try Live.request(attributes: DownloadAttributes(batch: batch), content: content)
        startedBatch = batch
        lastUpdate = now
      } catch {
        // ActivityKit can refuse a start. Never interrupt an offline transfer.
      }
    }
  }
}
