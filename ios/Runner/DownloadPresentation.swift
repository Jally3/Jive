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
  private let permissionKey = "jive.download.requestPermission"
  private let summariesKey = "jive.download.pendingSummaries"
  private let reminderPrefix = "jive.download.summary."
  private let reminderCategory = "jive.download.summary"
  private var summaries: [String: [String]] {
    get { defaults.dictionary(forKey: summariesKey) as? [String: [String]] ?? [:] }
    set { defaults.set(newValue, forKey: summariesKey) }
  }
  private var delivery: Task<Void, Never>?
  private var channel: FlutterMethodChannel?
  private var ready = false
  private var hasSynced = false
  private var pendingOpen = false

  func install() {
    UNUserNotificationCenter.current().delegate = self
    NotificationCenter.default.addObserver(
      self, selector: #selector(retryReminders(_:)),
      name: UIApplication.didBecomeActiveNotification, object: nil)
  }

  func register(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "jive/download_presentation", binaryMessenger: messenger)
    self.channel = channel
    ready = false
    hasSynced = false
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { result(nil); return }
      switch call.method {
      case "ready":
        self.ready = true
        self.hasSynced = false
        result(self.restoredMembers())
        self.retryReminders()
        if self.pendingOpen { self.openDownloads() }
      case "requestPermission":
        self.defaults.set(true, forKey: self.permissionKey)
        self.retryReminders()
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

  private func restoredMembers() -> [String] {
    guard let batch = defaults.string(forKey: batchKey) else { return [] }
    // A process exit may have interrupted the handoff after saving the result.
    if summaries[reminderPrefix + batch] != nil {
      clearBatch()
      return []
    }
    return defaults.stringArray(forKey: membersKey) ?? []
  }

  private func clearBatch() {
    defaults.removeObject(forKey: batchKey)
    defaults.removeObject(forKey: membersKey)
  }

  private func sync(_ data: [String: Any], members: [String]) {
    var retry = !hasSynced
    hasSynced = true
    let previous = defaults.string(forKey: batchKey)
    let batch = previous ?? UUID().uuidString
    let completed = data["completed"] as? Int ?? 0
    if members.isEmpty {
      if previous != nil, data["notify"] as? Bool == true,
         let ids = data["resultIds"] as? [String], !ids.isEmpty {
        // Retire membership only after the anonymous result can be retried.
        summaries[reminderPrefix + batch] = ids
        retry = true
      }
      clearBatch()
    } else {
      if previous == nil { defaults.set(batch, forKey: batchKey) }
      if defaults.stringArray(forKey: membersKey) != members {
        defaults.set(members, forKey: membersKey)
      }
    }
    if retry && !summaries.isEmpty { retryReminders() }

    if #available(iOS 16.2, *) {
      let state: DownloadAttributes.ContentState?
      if !members.isEmpty, let phase = data["phase"] as? String {
        state = DownloadAttributes.ContentState(
          total: members.count, completed: completed,
          percent: data["percent"] as? Int ?? 0, phase: phase,
          bytesPerSecond: data["speed"] as? Int ?? 0)
      } else {
        state = nil
      }
      Task { @MainActor in DownloadLiveActivity.shared.apply(batch: batch, state: state) }
    }
  }

  @objc private func retryReminders(_ notification: Notification? = nil) {
    // Only the enabled Dart bridge calls ready. Serialize retries with prompts
    // and submissions already in progress, including foreground transitions.
    guard ready else { return }
    // A prompt started by ready may finish after the first sync has already
    // queued its own delivery. Keep that first task permission-only.
    let canDeliver = hasSynced && !summaries.isEmpty
    guard canDeliver || defaults.bool(forKey: permissionKey) else { return }
    let previous = delivery
    delivery = Task { @MainActor in
      await previous?.value
      await deliverReminders(canDeliver: canDeliver)
    }
  }

  @MainActor
  private func deliverReminders(canDeliver: Bool) async {
    let needsPermission = defaults.bool(forKey: permissionKey)
    guard needsPermission || (canDeliver && !summaries.isEmpty) else { return }
    let center = UNUserNotificationCenter.current()
    var status = await center.notificationSettings().authorizationStatus
    if status == .notDetermined {
      guard needsPermission, UIApplication.shared.applicationState == .active else { return }
      do {
        _ = try await center.requestAuthorization(options: [.alert])
      } catch { return }
      status = await center.notificationSettings().authorizationStatus
    }
    switch status {
    case .denied:
      defaults.removeObject(forKey: summariesKey)
      defaults.removeObject(forKey: permissionKey)
      return
    case .authorized, .provisional: break
    default: return
    }
    if needsPermission { defaults.removeObject(forKey: permissionKey) }
    guard canDeliver, hasSynced, !summaries.isEmpty else { return }

    let categories = await center.notificationCategories()
    if !categories.contains(where: { $0.identifier == reminderCategory }) {
      let category = UNNotificationCategory(
        identifier: reminderCategory, actions: [], intentIdentifiers: [], options: [.customDismissAction])
      center.setNotificationCategories(categories.union([category]))
    }

    // The system may have accepted a request before the process exited.
    // Re-adding a delivered identifier would alert the user again.
    let pending = await center.pendingNotificationRequests()
    let delivered = await center.deliveredNotifications()
    let known = Set(pending.map(\.identifier) + delivered.map { $0.request.identifier })
    for (id, ids) in summaries {
      if !known.contains(id) {
        // A nil response means the queue is unavailable. A verified empty
        // result means all of this batch's members have gone away.
        guard let counts = await confirmResults(ids), summaries[id] != nil,
              let completed = counts["completed"], let failed = counts["failed"] else { continue }
        if completed + failed > 0 {
          do {
            try await center.add(reminder(id, completed: completed, failed: failed))
          } catch {
            // Keep this result for the next foreground transition or launch.
            continue
          }
        }
      }
      summaries.removeValue(forKey: id)
    }
  }

  @MainActor
  private func confirmResults(_ ids: [String]) async -> [String: Int]? {
    guard hasSynced, let channel else { return nil }
    let counts: [String: Int]? = await withCheckedContinuation { reply in
      channel.invokeMethod("confirmResults", arguments: ids) { response in
        reply.resume(returning: response as? [String: Int])
      }
    }
    return hasSynced && channel === self.channel ? counts : nil
  }

  private func reminder(_ id: String, completed: Int, failed: Int) -> UNNotificationRequest {
    let content = UNMutableNotificationContent()
    content.categoryIdentifier = reminderCategory
    content.title = failed == 0 ? "下载完成" : "下载结果"
    content.body = failed == 0
      ? "已完成 \(completed) 集，可离线观看"
      : "已完成 \(completed) 集，\(failed) 集待处理"
    content.threadIdentifier = "jive.downloads"
    return UNNotificationRequest(identifier: id, content: content, trigger: nil)
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter,
                              willPresent notification: UNNotification,
                              withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    // A batch may finalize on foreground reconciliation. Keep the summary in
    // Notification Center without interrupting playback with a banner.
    let id = notification.request.identifier
    guard id.hasPrefix(reminderPrefix) else { completionHandler([]); return }
    DispatchQueue.main.async {
      self.summaries.removeValue(forKey: id)
      if #available(iOS 14.0, *) {
        completionHandler([.list])
      } else {
        completionHandler([])
      }
    }
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter,
                              didReceive response: UNNotificationResponse,
                              withCompletionHandler completionHandler: @escaping () -> Void) {
    let id = response.notification.request.identifier
    guard id.hasPrefix(reminderPrefix) else { completionHandler(); return }
    let open = response.actionIdentifier == UNNotificationDefaultActionIdentifier
    DispatchQueue.main.async {
      self.summaries.removeValue(forKey: id)
      if open { self.openDownloads() }
      completionHandler()
    }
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
  private let defaults = UserDefaults.standard
  private let startedKey = "jive.download.startedActivity"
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
      let sameBatch = activity.attributes.batch == batch
      if state != nil && sameBatch && current == nil {
        current = activity
      } else {
        // Only an app-initiated end permits a restart after a network pause.
        // A missing or dismissed activity stays dismissed across launches.
        if state == nil, sameBatch,
           activity.activityState == .active || activity.activityState == .stale {
          defaults.removeObject(forKey: startedKey)
        }
        await activity.end(nil, dismissalPolicy: .immediate)
      }
    }
    guard let state else { return }
    let startedBatch = defaults.string(forKey: startedKey)
    let now = Date()
    let content = ActivityContent(state: state, staleDate: now.addingTimeInterval(30))
    if let activity = current {
      if startedBatch != batch { defaults.set(batch, forKey: startedKey) }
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
        defaults.set(batch, forKey: startedKey)
        lastUpdate = now
      } catch {
        // ActivityKit can refuse a start. Never interrupt an offline transfer.
      }
    }
  }
}
