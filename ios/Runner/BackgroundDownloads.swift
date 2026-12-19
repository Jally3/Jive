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
    var error: Int?
    var cursor = 0
    let created: Date

    init(_ directory: URL, plan: Plan) throws {
      self.directory = directory
      self.plan = plan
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
    func record(_ i: Int, _ receipt: Receipt) {
      guard finished.insert(i).inserted else { return }
      bytes += receipt.size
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
  private var pending = [() -> Void]()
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
        do {
          try self.connect {
            do { reply(try self.handle(call)) }
            catch { reply(FlutterError(code: "unavailable", message: "无法保存系统下载任务", details: nil)) }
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
      do { try self.connect { self.pump() } }
      catch { self.finishEvents() }
    }
  }

  private func connect(_ perform: @escaping () -> Void) throws {
    if connected { perform(); return }
    if connecting { pending.append(perform); return }
    try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [
      .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication
    ])
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try root.setResourceValues(values)
    for folder in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
      where UUID(uuidString: folder.lastPathComponent) != nil {
      let manifest = folder.appendingPathComponent("plan.json")
      if !fm.fileExists(atPath: manifest.path) { continue }
      do {
        let plan = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: manifest))
        let job = try Job(folder, plan: plan)
        jobs[job.token] = job
      } catch is DecodingError {
        // A damaged plan cannot safely associate a downloaded file to a resource.
        try fm.removeItem(at: folder)
      }
    }
    connecting = true
    pending.append(perform)
    session.getAllTasks { tasks in
      self.queue.async {
        for task in tasks where task.state != .completed {
          guard let (job, i) = self.lookup(task), !job.finished.contains(i),
                job.running[i] == nil else { task.cancel(); continue }
          job.running[i] = task
          if task.state == .suspended { task.resume() }
        }
        self.connected = true
        self.connecting = false
        let work = self.pending
        self.pending.removeAll()
        work.forEach { $0() }
      }
    }
  }

  private func handle(_ call: FlutterMethodCall) throws -> Any? {
    switch call.method {
    case "restore":
      guard let revisions = call.arguments as? [String: String] else { return nil }
      var restored = [String: String]()
      for job in Array(jobs.values) {
        if revisions[job.plan.task] == job.plan.revision && restored[job.plan.task] == nil {
          restored[job.plan.task] = job.token
        } else { try cancel(job) }
      }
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
        jobs[job.token] = job
        pump()
        return job.token
      } catch {
        try? fm.removeItem(at: folder)
        throw error
      }
    case "poll":
      guard let token = call.arguments as? String else { return nil }
      return jobs[token]?.snapshot()
    case "cancel":
      if let token = call.arguments as? String, let job = jobs[token] {
        try cancel(job)
        pump()
      }
      return nil
    default:
      return FlutterMethodNotImplemented
    }
  }

  private func cancel(_ job: Job) throws {
    jobs.removeValue(forKey: job.token)
    job.running.values.forEach { $0.cancel() }
    try fm.removeItem(at: job.directory)
  }

  private func lookup(_ task: URLSessionTask) -> (Job, Int)? {
    guard let fields = task.taskDescription?.split(separator: "/"), fields.count == 2,
          let job = jobs[String(fields[0])], let i = Int(fields[1]),
          job.plan.resources.indices.contains(i) else { return nil }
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
    // Reserve space for outstanding files, which URLSession may not have
    // written yet. Check again on each completion as the actual sizes arrive.
    let outstanding = jobs.values.reduce(0) { $0 + $1.running.count }
    var headroom = (capacity?.volumeAvailableCapacityForImportantUsage ?? 0)
      - safety - Int64(outstanding) * 262144
    for job in jobs.values.sorted(by: { $0.created < $1.created }) {
      guard job.error == nil, job.cursor < job.plan.resources.count,
            !job.running.isEmpty || active < 5 else { continue }
      let idle = job.running.isEmpty
      while job.running.count < 32 && job.cursor < job.plan.resources.count {
        let i = job.cursor
        job.cursor += 1
        if job.finished.contains(i) || job.running[i] != nil { continue }
        guard headroom >= 262144 else {
          job.finish(i, Receipt(headers: [:], size: 0, error: -2))
          break
        }
        headroom -= 262144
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
    guard let (job, i) = lookup(downloadTask), !job.finished.contains(i),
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
    guard let (job, i) = lookup(task) else { return }
    job.running.removeValue(forKey: i)
    if !job.finished.contains(i) {
      job.finish(i, Receipt(headers: [:], size: 0, error: -1))
    }
    pump()
  }

  func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
    if connecting {
      pending.append { self.finishEvents() }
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
