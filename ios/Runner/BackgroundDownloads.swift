import Flutter
import Foundation

/// The system owns the HTTP transfers. Only Dart writes jive_cache.
/// The serial delegate queue also owns every plan, task and receipt.
final class BackgroundDownloads: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
  static let shared = BackgroundDownloads()
  static let identifier = (Bundle.main.bundleIdentifier ?? "Jive") + ".offline.v1"

  private struct Resource: Codable {
    let id: String
    let url: URL
  }
  private struct Plan: Codable {
    let task: String
    let revision: String
    let headers: [String: String]
    let resources: [Resource]
  }
  private struct Receipt: Codable {
    let headers: [String: String]
    let size: Int64
    let error: Int?
  }

  private final class Job {
    let directory: URL
    let plan: Plan
    var token: String { directory.lastPathComponent }
    var running = [Int: URLSessionTask]()
    var finished = Set<Int>()
    var staged = [Int: Receipt]()
    var bytes: Int64 = 0
    var largestResource: Int64 = 0
    private(set) var held: Bool
    var error: Int?
    var cursor = 0
    let created: Date

    init(_ directory: URL, plan: Plan) throws {
      self.directory = directory
      self.plan = plan
      held = FileManager.default.fileExists(atPath: directory.appendingPathComponent("held.json").path)
      created = try directory.resourceValues(forKeys: [.creationDateKey]).creationDate ?? .distantPast
      for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        where file.pathExtension == "json" {
        guard let i = Int(file.deletingPathExtension().lastPathComponent),
              plan.resources.indices.contains(i) else { continue }
        let receipt = try JSONDecoder().decode(Receipt.self, from: Data(contentsOf: file))
        record(i, receipt)
      }
    }

    func file(_ index: Int) -> URL { directory.appendingPathComponent("\(index).data") }

    func setHeld(_ value: Bool) throws {
      guard held != value else { return }
      // A rename preserves the plan even with no space for a second copy.
      try FileManager.default.moveItem(
        at: directory.appendingPathComponent(value ? "plan.json" : "held.json"),
        to: directory.appendingPathComponent(value ? "held.json" : "plan.json"))
      held = value
      if held {
        running.values.forEach { $0.cancel() }
        running.removeAll()
        cursor = 0
      }
    }

    func record(_ i: Int, _ receipt: Receipt) {
      guard finished.insert(i).inserted else { return }
      bytes += receipt.size
      largestResource = max(largestResource, receipt.size)
      if let code = receipt.error { error = code }
      else if FileManager.default.fileExists(atPath: file(i).path) { staged[i] = receipt }
    }

    func finish(_ i: Int, _ receipt: Receipt) {
      guard !finished.contains(i) else { return }
      do {
        try JSONEncoder().encode(receipt).write(
          to: directory.appendingPathComponent("\(i).json"), options: .atomic)
        record(i, receipt)
      } catch {
        self.error = -3
      }
    }

    func snapshot() -> [String: Any] {
      // Dart unlinks only after the resource has passed the existing cache checks.
      // Dart consumes in index order. Avoid stat-ing the entire backlog on
      // every poll after a long suspension.
      for i in staged.keys.sorted().prefix(32) where !FileManager.default.fileExists(atPath: file(i).path) {
        staged.removeValue(forKey: i)
      }
      let files: [[String: Any]] = staged.keys.sorted().prefix(32).map { i in
        ["id": plan.resources[i].id, "path": file(i).path, "headers": staged[i]!.headers]
      }
      let received = running.reduce(bytes) {
        $0 + (finished.contains($1.key) ? 0 : $1.value.countOfBytesReceived)
      }
      var result: [String: Any] = [
        "bytes": received, "files": files,
        "done": finished.count == plan.resources.count && files.count == staged.count
      ]
      if files.count == staged.count { result["error"] = error }
      return result
    }
  }

  private let queue = DispatchQueue(label: "jive.ios.downloads")
  private let fm = FileManager.default
  private var jobs = [String: Job]()
  private var completion: (() -> Void)?
  private var connected = false
  private var connecting = false
  private var pending = [(Error?) -> Void]()
  // A failed restore may be followed by a system wake before Dart retries.
  // Keep its permissions on this queue, including any subsequent user stops.
  private var restoreRevisions: [String: String]?
  private lazy var root = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("jive-transfers-v1", isDirectory: true)
  private lazy var session: URLSession = {
    let config = URLSessionConfiguration.background(withIdentifier: Self.identifier)
    config.sessionSendsLaunchEvents = true
    config.isDiscretionary = false
    config.allowsCellularAccess = false
    config.httpShouldSetCookies = false
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.httpMaximumConnectionsPerHost = 5
    let operations = OperationQueue()
    operations.maxConcurrentOperationCount = 1
    operations.underlyingQueue = queue
    return URLSession(configuration: config, delegate: self, delegateQueue: operations)
  }()

  func register(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "jive/ios_downloads", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      self.queue.async {
        let reply: (Any?) -> Void = { value in DispatchQueue.main.async { result(value) } }
        let cancellation: [Job]?
        if call.method == "cancelTask" {
          guard let targets = self.stopRestoring(call.arguments) else { reply(nil); return }
          cancellation = targets
        } else {
          cancellation = nil
          if call.method == "restore", let revisions = call.arguments as? [String: String] {
            self.restoreRevisions = revisions
          }
        }
        do {
          try self.connect { failure in
            do {
              if let cancellation {
                defer { self.pump() }
                if let failure { throw failure }
                try self.cancel(cancellation)
                reply(nil)
              } else {
                if let failure { throw failure }
                reply(try self.handle(call))
              }
            } catch {
              reply(FlutterError(code: "unavailable", message: "无法保存系统下载任务", details: nil))
            }
          }
        } catch {
          reply(FlutterError(code: "storage", message: "暂时无法读取下载记录", details: nil))
        }
      }
    }
  }

  func reconnect(_ handler: @escaping () -> Void) {
    queue.async {
      self.completion = handler
      do { try self.connect { _ in self.pump() } }
      catch { self.finishEvents() }
    }
  }

  private func stopRestoring(_ arguments: Any?) -> [Job]? {
    guard let request = arguments as? [String: String],
          let task = request["task"], let revision = request["revision"],
          restoreRevisions?[task] == revision else { return nil }
    restoreRevisions?.removeValue(forKey: task)
    // Before association the revised list is applied by getAllTasks. Never
    // repeat a task-ID lookup after queued work could have submitted a retry.
    guard connected else { return [] }
    return jobs.values.filter { $0.plan.task == task && $0.plan.revision == revision }
  }

  private func connect(_ perform: @escaping (Error?) -> Void) throws {
    if connected { perform(nil); return }
    if connecting { pending.append(perform); return }
    try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [
      .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication
    ])
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try root.setResourceValues(values)
    var recovered = [String: Job]()
    for folder in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
      where UUID(uuidString: folder.lastPathComponent) != nil {
      let paused = folder.appendingPathComponent("held.json")
      let manifest = fm.fileExists(atPath: paused.path) ? paused : folder.appendingPathComponent("plan.json")
      if !fm.fileExists(atPath: manifest.path) { continue }
      do {
        let plan = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: manifest))
        let job = try Job(folder, plan: plan)
        recovered[job.token] = job
      } catch is DecodingError {
        // A damaged plan cannot safely associate a downloaded file to a resource.
        try fm.removeItem(at: folder)
      }
    }
    jobs = recovered
    connecting = true
    pending.append(perform)
    session.getAllTasks { tasks in
      self.queue.async {
        // A pending restore or cancellation must take effect before resuming
        // any suspended request or running an earlier AppDelegate pump.
        var failure: Error?
        if let revisions = self.restoreRevisions {
          do { _ = try self.reconcile(revisions) }
          catch { failure = error }
        }
        for task in tasks where task.state != .completed {
          guard let (job, i) = self.lookup(task), !job.held, !job.finished.contains(i),
                job.running[i] == nil else { task.cancel(); continue }
          job.running[i] = task
          if task.state == .suspended { task.resume() }
        }
        self.connected = true
        self.connecting = false
        let work = self.pending
        self.pending.removeAll()
        work.forEach { $0(failure) }
      }
    }
  }

  private func handle(_ call: FlutterMethodCall) throws -> Any? {
    switch call.method {
    case "restore":
      guard let revisions = call.arguments as? [String: String] else { return nil }
      let restored = try reconcile(revisions)
      pump()
      return restored
    case "submit":
      let data = try JSONSerialization.data(withJSONObject: call.arguments as Any)
      let plan = try JSONDecoder().decode(Plan.self, from: data)
      guard !plan.resources.isEmpty,
            plan.resources.allSatisfy({ $0.url.scheme == "https" && $0.url.host != nil && $0.url.user == nil }),
            !jobs.values.contains(where: { $0.plan.task == plan.task }) else { return nil }
      let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
      try fm.createDirectory(at: folder, withIntermediateDirectories: false)
      do {
        try data.write(to: folder.appendingPathComponent("plan.json"),
                       options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        let job = try Job(folder, plan: plan)
        // This new attempt can only be stopped by its own token, even if the
        // user retried the same task and revision after a failed restore.
        restoreRevisions?.removeValue(forKey: plan.task)
        jobs[job.token] = job
        pump()
        return job.token
      } catch {
        try? fm.removeItem(at: folder)
        throw error
      }
    case "hold":
      if let token = call.arguments as? String, let job = jobs[token] {
        try job.setHeld(true)
        pump()
      }
      return nil
    case "poll":
      guard let token = call.arguments as? String, let job = jobs[token] else { return nil }
      let state = job.snapshot()
      // Dart only resumes polling after the user retries. Let it import the
      // staged files first; a failed import must not start another request.
      if job.held && job.staged.isEmpty && job.finished.count < job.plan.resources.count {
        try job.setHeld(false)
        pump()
      }
      return state
    case "cancel":
      if let token = call.arguments as? String, let job = jobs[token] {
        defer { pump() }
        try cancel([job])
      }
      return nil
    default:
      return FlutterMethodNotImplemented
    }
  }

  private func reconcile(_ revisions: [String: String]) throws -> [String: String] {
    var restored = [String: String]()
    var obsolete = [Job]()
    for job in jobs.values {
      if revisions[job.plan.task] == job.plan.revision && restored[job.plan.task] == nil {
        restored[job.plan.task] = job.token
      } else { obsolete.append(job) }
    }
    try cancel(obsolete)
    return restored
  }

  private func cancel(_ targets: [Job]) throws {
    // A directory cleanup error must not leave the remaining jobs eligible
    // for URLSession callbacks or for the next pump.
    var failure: Error?
    for job in targets {
      jobs.removeValue(forKey: job.token)
      job.running.values.forEach { $0.cancel() }
      do { try fm.removeItem(at: job.directory) }
      catch { failure = error }
    }
    if let failure { throw failure }
  }

  private func lookup(_ task: URLSessionTask) -> (Job, Int)? {
    guard let fields = task.taskDescription?.split(separator: "/"), fields.count == 2,
          let job = jobs[String(fields[0])], let i = Int(fields[1]),
          job.plan.resources.indices.contains(i) else { return nil }
    // Delegate callbacks can arrive before getAllTasks finishes associating.
    if !connected, let revisions = restoreRevisions,
       revisions[job.plan.task] != job.plan.revision { return nil }
    return (job, i)
  }

  // Hold at most five episodes in URLSession and enqueue a window per episode.
  // No Flutter callback is needed to advance to the next prepared episode.
  private func pump() {
    guard connected else { return }
    var active = jobs.values.filter { !$0.running.isEmpty }.count
    let capacity = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
    let gib: Int64 = 1 << 30
    let safety = min(10 * gib, max(2 * gib, Int64(capacity?.volumeTotalCapacity ?? 0) / 20))
    // Disk capacity already excludes staged files and bytes on disk. Reserve
    // the unwritten part of each known response. For unknown lengths use the
    // largest observed segment (at least 8 MiB) and limit speculative requests.
    let minimumEstimate: Int64 = 8 << 20
    var headroom = max(0, (capacity?.volumeAvailableCapacityForImportantUsage ?? 0) - safety)
    var outstanding = 0
    for job in jobs.values {
      for (i, task) in job.running where !job.finished.contains(i) {
        let expected = task.countOfBytesExpectedToReceive
        let received = max(0, task.countOfBytesReceived)
        let remaining = expected > 0 ? max(0, expected - received)
          : max(minimumEstimate, job.largestResource, received)
        headroom = max(0, headroom - remaining)
        outstanding += 1
      }
    }
    for job in jobs.values.sorted(by: { $0.created < $1.created }) {
      guard !job.held, job.error == nil, job.cursor < job.plan.resources.count,
            !job.running.isEmpty || active < 5 else { continue }
      let idle = job.running.isEmpty
      let estimate = max(minimumEstimate, job.largestResource)
      var unknown = job.running.values.filter { $0.countOfBytesExpectedToReceive <= 0 }.count
      while unknown < 4 && job.running.count < 32 && job.cursor < job.plan.resources.count {
        let i = job.cursor
        if job.finished.contains(i) || job.running[i] != nil {
          job.cursor += 1
          continue
        }
        guard headroom >= estimate else {
          // An outstanding reservation can shrink on completion. Keep the
          // cursor at this resource so the next pump can reconsider it.
          if outstanding == 0 { job.finish(i, Receipt(headers: [:], size: 0, error: -2)) }
          break
        }
        job.cursor += 1
        headroom -= estimate
        outstanding += 1
        unknown += 1
        var request = URLRequest(url: job.plan.resources[i].url)
        request.allowsCellularAccess = false
        request.allHTTPHeaderFields = job.plan.headers
        let task = session.downloadTask(with: request)
        task.taskDescription = "\(job.token)/\(i)"
        job.running[i] = task
        task.resume()
      }
      if idle && !job.running.isEmpty { active += 1 }
    }
  }

  func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                  didFinishDownloadingTo location: URL) {
    guard let (job, i) = lookup(downloadTask), !job.held, !job.finished.contains(i),
          !connected || job.running[i]?.taskIdentifier == downloadTask.taskIdentifier,
          let response = downloadTask.response as? HTTPURLResponse else { return }
    guard response.statusCode == 200, response.url?.scheme == "https" else {
      job.finish(i, Receipt(headers: [:], size: 0, error: response.statusCode))
      return
    }
    do {
      let target = job.file(i)
      if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
      try fm.moveItem(at: location, to: target)
      let size = try target.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
      var headers = [String: String]()
      for key in ["content-type", "content-length", "content-encoding"] {
        headers[key] = response.value(forHTTPHeaderField: key)
      }
      job.finish(i, Receipt(headers: headers, size: Int64(size), error: nil))
    } catch {
      job.finish(i, Receipt(headers: [:], size: 0, error: -3))
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    guard let (job, i) = lookup(task), !job.held,
          !connected || job.running[i]?.taskIdentifier == task.taskIdentifier else { return }
    job.running.removeValue(forKey: i)
    if !job.finished.contains(i) {
      job.finish(i, Receipt(headers: [:], size: 0, error: -1))
    }
    pump()
  }

  func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
    if connecting {
      pending.append { _ in self.finishEvents() }
    } else {
      finishEvents()
    }
  }

  private func finishEvents() {
    guard let handler = completion else { return }
    completion = nil
    DispatchQueue.main.async { handler() }
  }
}
