import BackgroundTasks
import Flutter
import OSLog
import UIKit

/// A lease on the foreground user's existing Dart operation. The provider,
/// decoder and database stay with their normal owners.
final class FiniteJobs {
  private static let shared = FiniteJobs()
  private var channel: FlutterMethodChannel?
  private var active: [String: Lease] = [:]
  private var awaitingDart: [String: String] = [:]
  private let recoveryKey = "mai_an.interruptedLibraryWork"
  private static let unmarked: Set<String> = ["catalogue", "mac_copy"]

  static func install(on messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "mai_an/finite_jobs", binaryMessenger: messenger)
    shared.channel = channel
    channel.setMethodCallHandler(shared.handle)
  }

  private init() {
    NotificationCenter.default.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification,
      object: nil, queue: .main) { [weak self] _ in
      guard let self else { return }
      for lease in Array(self.active.values) where lease.needsUnlockedFiles {
        lease.pause("Unlock the iPhone to continue.")
      }
    }
    NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
      object: nil, queue: .main) { [weak self] _ in
      guard let self else { return }
      for lease in Array(self.active.values) { lease.checkBackgroundTime() }
    }
    NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification,
      object: nil, queue: .main) { [weak self] _ in
      self?.active.values.forEach { $0.beginGrace() }
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    if call.method == "interrupted" {
      // A new engine may ask after the current user has started another job.
      let running = Set(active.values.map(\.kind))
      let previous = Set(UserDefaults.standard.stringArray(forKey: recoveryKey) ?? [])
      result(Array(previous.subtracting(running)).sorted())
      UserDefaults.standard.set(Array(previous.intersection(running)), forKey: recoveryKey)
      return
    }
    guard let args = call.arguments as? [String: Any], let id = args["id"] as? String else {
      result(FlutterError(code: "argument", message: "Missing job identifier", details: nil))
      return
    }
    switch call.method {
    case "begin":
      guard let kind = args["kind"] as? String, let title = args["title"] as? String,
            ["catalogue", "analysis", "scan", "metadata", "research", "mac_copy"].contains(kind),
            active[id] == nil else {
        result(FlutterError(code: "argument", message: "Invalid finite job", details: nil))
        return
      }
      guard UIApplication.shared.isProtectedDataAvailable else {
        result("Unlock the iPhone to continue.")
        return
      }
      guard UIApplication.shared.applicationState == .active else {
        result("Open the app to continue.")
        return
      }
      let lease = Lease(kind: kind, title: title, paths: args["paths"] as? [String] ?? [])
      lease.expired = { [weak self] reason in
        self?.channel?.invokeMethod("paused", arguments: ["id": id, "reason": reason])
        if let lease = self?.active.removeValue(forKey: id) {
          lease.finish(false)
          // Retain the interruption marker until Dart actually reports the
          // pause. UIKit may suspend or terminate the engine immediately.
          self?.awaitingDart[id] = lease.kind
        }
      }
      active[id] = lease
      // A Mac copy needs no recovery note: the Mac asks again on return.
      if !Self.unmarked.contains(kind) { mark(kind, active: true) }
      lease.start()
      result(nil)
    case "progress":
      active[id]?.update(args)
      result(nil)
    case "end":
      end(id, success: args["success"] as? Bool == true)
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func mark(_ kind: String, active: Bool) {
    var kinds = Set(UserDefaults.standard.stringArray(forKey: recoveryKey) ?? [])
    if active { kinds.insert(kind) } else { kinds.remove(kind) }
    UserDefaults.standard.set(Array(kinds), forKey: recoveryKey)
  }

  private func end(_ id: String, success: Bool) {
    let lease = active.removeValue(forKey: id)
    lease?.finish(success)
    guard let kind = awaitingDart.removeValue(forKey: id) ?? lease?.kind,
          !Self.unmarked.contains(kind), !active.values.contains(where: { $0.kind == kind }) else { return }
    mark(kind, active: false)
  }
}

private final class Lease {
  let kind: String
  let title: String
  private let workingPaths: [String]
  let identifier = (Bundle.main.bundleIdentifier ?? "mai_an") + ".finite." + UUID().uuidString
  var expired: ((String) -> Void)?
  private var grace = UIBackgroundTaskIdentifier.invalid
  private var task: BGTask?
  private var submitted = false
  private var ended = false
  private var done: Int64 = 0, total: Int64 = 0
  private var detail = "Starting…"

  init(kind: String, title: String, paths: [String]) {
    self.kind = kind
    self.title = title
    self.workingPaths = paths
  }

  // Catalogue writes under known folders can continue after screen lock
  // if their data protection classes allow it. Library jobs can encounter
  // individually protected source files. Keep the user's protection intact.
  var needsUnlockedFiles: Bool {
    workingPaths.isEmpty || workingPaths.contains { path in
      guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
            let protection = attributes[.protectionKey] as? FileProtectionType else { return true }
      return protection != .completeUntilFirstUserAuthentication && protection != .none
    }
  }

  // Only fixed lifecycle events. Never log a title, path or device name.
  private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "mai_an",
                                  category: "MacCopy")
  private func recordCopy(_ state: String) {
    if kind == "mac_copy" { Self.log.info("Copy task: \(state, privacy: .public)") }
  }

  func start() {
    beginGrace()
    guard #available(iOS 26.0, *) else {
      recordCopy("short background time only")
      return
    }
    let permitted = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String]
    guard let bundle = Bundle.main.bundleIdentifier, permitted?.contains(bundle + ".finite.*") == true else {
      recordCopy("task identifier unavailable")
      return
    }
    let scheduler = BGTaskScheduler.shared
    guard scheduler.register(forTaskWithIdentifier: identifier, using: .main, launchHandler: { [weak self] task in
      guard let self, !self.ended, let task = task as? BGContinuedProcessingTask else {
        task.setTaskCompleted(success: false)
        return
      }
      self.task = task
      self.recordCopy("running")
      task.expirationHandler = { [weak self] in
        DispatchQueue.main.async { self?.pause("iOS ended the background task.") }
      }
      self.report()
      self.endGrace()
    }) else {
      recordCopy("registration failed")
      return
    }
    let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: detail)
    // Give this user-initiated transfer a chance to start during UIKit
    // grace if iOS is busy at handover. finish() cancels pending requests.
    request.strategy = kind == "mac_copy" ? .queue : .fail
    // A denied request leaves only the bounded UIKit assertion.
    let submitted: (Error?) -> Void = { error in
      DispatchQueue.main.async {
        guard error == nil else {
          self.recordCopy("submission denied")
          return
        }
        if self.ended {
          scheduler.cancel(taskRequestWithIdentifier: self.identifier)
        } else {
          self.submitted = true
          if self.task == nil { self.recordCopy("awaiting execution") }
        }
      }
    }
    DispatchQueue.global(qos: .userInitiated).async {
      #if compiler(>=6.4)
      if #available(iOS 27.0, *) {
        scheduler.submitTaskRequest(request, completionHandler: submitted)
        return
      }
      #endif
      do { try scheduler.submit(request); submitted(nil) } catch { submitted(error) }
    }
  }

  func beginGrace() {
    guard !ended, task == nil, grace == .invalid else { return }
    grace = UIApplication.shared.beginBackgroundTask(withName: title) { [weak self] in
      guard let self, self.task == nil else { return }
      if UIApplication.shared.applicationState == .active {
        self.endGrace()
      } else {
        self.pause("Background time ended.")
      }
    }
  }

  func checkBackgroundTime() {
    if grace == .invalid && task == nil { pause("Background execution unavailable.") }
  }

  func pause(_ reason: String) {
    guard !ended else { return }
    recordCopy(reason)
    expired?(reason)
  }

  func update(_ args: [String: Any]) {
    done = args["done"] as? Int64 ?? 0
    total = args["total"] as? Int64 ?? 0
    detail = args["detail"] as? String ?? title
    report()
  }

  private func report() {
    if #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask {
      // Leave the last unit for publication, database commit or graph build.
      task.progress.totalUnitCount = max(total, 0) + 1
      task.progress.completedUnitCount = min(max(done, 0), max(total, 0))
      task.updateTitle(title, subtitle: detail)
    }
  }

  func finish(_ success: Bool) {
    guard !ended else { return }
    ended = true
    recordCopy(success ? "finished" : "ended early")
    endGrace()
    if let task {
      task.expirationHandler = nil
      if success, #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask {
        task.progress.completedUnitCount = task.progress.totalUnitCount
      }
      task.setTaskCompleted(success: success)
    } else if submitted {
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
    }
    task = nil
    expired = nil
  }

  private func endGrace() {
    if grace != .invalid {
      let id = grace
      grace = .invalid
      UIApplication.shared.endBackgroundTask(id)
    }
  }
}
