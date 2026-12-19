import BackgroundTasks
import Darwin
import Flutter
import Network
import OSLog
import UIKit
import maian_native

private enum DirectEngine {
  static func symbol(_ name: String) -> UnsafeMutableRawPointer? {
    guard let url = Bundle.main.privateFrameworksURL?.appendingPathComponent("MaianDirect.framework/MaianDirect"),
          let handle = dlopen(url.path, RTLD_NOLOAD | RTLD_LAZY) else { return nil }
    defer { dlclose(handle) } // Dart owns the framework for the process lifetime.
    return dlsym(handle, name)
  }

  static func visibility(hidden: Bool) {
    if let fn = symbol("maian_direct_background") {
      unsafeBitCast(fn, to: (@convention(c) (Int32) -> Void).self)(hidden ? 1 : 0)
    }
  }
}

private final class DownloadExecution {
  let handle: Int32, job: Int32, size: Int64
  /// One continued-processing task for a whole album run, not per file.
  let queue: Bool
  let identifier = Bundle.main.bundleIdentifier! + ".download." + UUID().uuidString
  private let log = Logger(subsystem: Bundle.main.bundleIdentifier!, category: "DirectDownload")
  private var grace = UIBackgroundTaskIdentifier.invalid
  private var continued: BGTask?
  private var submitted = false
  private(set) var granted = false
  private var ended = false
  private var timer: Timer?
  var onFinish: (() -> Void)?

  init(handle: Int32, job: Int32, size: Int64, queue: Bool = false) {
    self.handle = handle
    self.job = job
    self.size = size
    self.queue = queue
  }

  func start(reply: @escaping (Bool) -> Void) {
    timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.check() }
    beginGrace()
    guard #available(iOS 26.0, *), UIApplication.shared.applicationState == .active else { reply(false); return }
    let scheduler = BGTaskScheduler.shared
    let registered = scheduler.register(forTaskWithIdentifier: identifier, using: .main) { [weak self] task in
      guard let self, !self.ended, let running = task as? BGContinuedProcessingTask else {
        task.setTaskCompleted(success: false)
        return
      }
      self.log.notice("Continued execution granted for download \(self.job)")
      self.continued = running
      running.expirationHandler = { [weak self] in
        DispatchQueue.main.async { self?.expire() }
      }
      running.progress.totalUnitCount = max(1, self.size)
      self.check()
      self.endGrace()
    }
    guard registered else { log.error("Download task registration refused"); reply(false); return }
    let request = BGContinuedProcessingTaskRequest(identifier: identifier,
      title: queue ? "Soulseek album" : "Soulseek download", subtitle: "Waiting for the peer")
    request.strategy = .fail
    submitted = true
    // The iOS 27 completion API reports scheduler denials which the legacy
    // synchronous submission can miss. UIKit and Flutter state stay on main.
    DispatchQueue.global(qos: .userInitiated).async {
      let result: (Error?) -> Void = { error in
        DispatchQueue.main.async {
          if let error {
            self.log.notice("Download task request denied: \(error.localizedDescription, privacy: .public)")
          }
          if self.ended && error == nil { scheduler.cancel(taskRequestWithIdentifier: self.identifier) }
          self.granted = error == nil
          reply(error == nil)
        }
      }
      if #available(iOS 27.0, *) {
        scheduler.submitTaskRequest(request, completionHandler: result)
      } else {
        do { try scheduler.submit(request); result(nil) }
        catch { result(error) }
      }
    }
  }

  func beginGrace() {
    guard !ended, continued == nil, grace == .invalid else { return }
    grace = UIApplication.shared.beginBackgroundTask(withName: "Finish Soulseek download") { [weak self] in
      guard let self else { return }
      if self.continued == nil && UIApplication.shared.applicationState != .active {
        self.expire()
      } else {
        self.endGrace()
      }
    }
    if grace == .invalid && UIApplication.shared.applicationState == .background { expire() }
  }

  private func endGrace() {
    if grace != .invalid {
      let id = grace
      grace = .invalid
      UIApplication.shared.endBackgroundTask(id)
    }
  }

  private func expire() {
    guard !ended else { return }
    log.notice("System execution ended for download \(self.job)")
    // Return UIKit's assertion before touching peer socket cleanup. The
    // checkpoint and request identity are already on disk.
    finish(success: false)
    if queue {
      if let fn = DirectEngine.symbol("maian_direct_pause_queue") {
        unsafeBitCast(fn, to: (@convention(c) (Int32) -> Void).self)(handle)
      }
    } else if let fn = DirectEngine.symbol("maian_direct_pause_download") {
      unsafeBitCast(fn, to: (@convention(c) (Int32, Int32) -> Void).self)(handle, job)
    }
  }

  private func check() {
    // Leave a margin for the socket cancellation and journal cleanup if
    // UIKit is the only execution assertion and its deadline is near.
    if continued == nil && grace != .invalid && UIApplication.shared.applicationState == .background &&
        UIApplication.shared.backgroundTimeRemaining < 5 {
      expire()
      return
    }
    let bytes: Int64
    var total = size
    if queue {
      guard let fn = DirectEngine.symbol("maian_direct_queue_status"),
            let totalFn = DirectEngine.symbol("maian_direct_queue_total") else { finish(success: false); return }
      bytes = unsafeBitCast(fn, to: (@convention(c) (Int32) -> Int64).self)(handle)
      total = max(1, unsafeBitCast(totalFn, to: (@convention(c) (Int32) -> Int64).self)(handle))
    } else {
      guard let fn = DirectEngine.symbol("maian_direct_download_status") else { finish(success: false); return }
      bytes = unsafeBitCast(fn, to: (@convention(c) (Int32, Int32) -> Int64).self)(handle, job)
    }
    if bytes < 0 { finish(success: bytes == -2); return }
    if #available(iOS 26.0, *), let task = continued as? BGContinuedProcessingTask {
      if task.progress.totalUnitCount != total { task.progress.totalUnitCount = total }
      if bytes != task.progress.completedUnitCount {
        task.progress.completedUnitCount = min(total, bytes)
        task.updateTitle(task.title, subtitle: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) + " received")
      }
    }
  }

  private func finish(success: Bool) {
    guard !ended else { return }
    ended = true
    timer?.invalidate()
    timer = nil
    endGrace()
    if let continued {
      continued.expirationHandler = nil
      continued.setTaskCompleted(success: success)
    } else if submitted {
      let id = identifier
      DispatchQueue.global(qos: .utility).async { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id) }
    }
    continued = nil
    onFinish?()
  }
}

final class DirectDownloads {
  static let shared = DirectDownloads()
  private var jobs: [String: DownloadExecution] = [:]
  private let paths = NWPathMonitor()
  private var path: NWPath?
  private let log = Logger(subsystem: Bundle.main.bundleIdentifier!, category: "DirectRoute")

  func install(on messenger: FlutterBinaryMessenger) {
    // A hint only: the engine re-verifies the route from the kernel itself.
    paths.pathUpdateHandler = { [weak self] update in
      DispatchQueue.main.async {
        self?.path = update
        self?.log.notice("Path \(String(describing: update.status), privacy: .public) interfaces \(update.availableInterfaces.map { "\($0.name):\($0.type)" }.joined(separator: ","), privacy: .public)")
      }
      if let fn = DirectEngine.symbol("maian_direct_network_changed") {
        unsafeBitCast(fn, to: (@convention(c) () -> Void).self)()
      }
    }
    paths.start(queue: DispatchQueue(label: "lab.maian.direct.path"))
    FlutterMethodChannel(name: "mai_an/direct_downloads", binaryMessenger: messenger)
      .setMethodCallHandler { [weak self] call, reply in
        guard let self else { reply(FlutterMethodNotImplemented); return }
        if call.method == "path" {
          // Diagnostics for the settings screen. Never used as VPN evidence.
          let p = self.path
          reply([
            "status": p.map { String(describing: $0.status) } ?? "unknown",
            "interfaces": p?.availableInterfaces.map { ["name": $0.name, "type": String(describing: $0.type), "index": $0.index] } ?? [],
            "other": p?.usesInterfaceType(.other) ?? false,
            "continuedProcessing": { if #available(iOS 26.0, *) { return true } else { return false } }(),
          ] as [String: Any])
          return
        }
        guard call.method == "start", let args = call.arguments as? [String: NSNumber],
              let handle = args["handle"], let id = args["id"], let size = args["size"] else {
          reply(FlutterMethodNotImplemented)
          return
        }
        let queue = args["queue"]?.boolValue ?? false
        // One grant follows the whole album: a later confirmation joins it.
        if queue, let running = self.jobs.values.first(where: { $0.queue && $0.handle == handle.int32Value }) {
          reply(running.granted)
          return
        }
        let job = DownloadExecution(handle: handle.int32Value, job: id.int32Value, size: size.int64Value,
          queue: queue)
        let key = job.identifier
        self.jobs[key] = job
        job.onFinish = { [weak self] in self?.jobs.removeValue(forKey: key) }
        job.start { submitted in reply(submitted) }
      }
  }

  func background() {
    for job in Array(jobs.values) { job.beginGrace() }
    DirectEngine.visibility(hidden: true)
  }
}

@MainActor
protocol CompanionDownloadApplication: AnyObject {
  var isIdleTimerDisabled: Bool { get set }
  func beginBackgroundTask(withName taskName: String?,
                           expirationHandler handler: (@MainActor @Sendable () -> Void)?) -> UIBackgroundTaskIdentifier
  func endBackgroundTask(_ identifier: UIBackgroundTaskIdentifier)
}

extension UIApplication: CompanionDownloadApplication {}

@MainActor
final class CompanionDownloadExecution {
  private let application: CompanionDownloadApplication
  private var transferActive = false
  private var sceneState = UIScene.ActivationState.unattached
  private var ownsIdleTimer = false
  private var grace = UIBackgroundTaskIdentifier.invalid
  private var graceAttempt: UUID?

  init(application: CompanionDownloadApplication) {
    self.application = application
  }

  func handle(_ call: FlutterMethodCall, result: FlutterResult) {
    guard call.method == "setActive" else { result(FlutterMethodNotImplemented); return }
    guard let active = call.arguments as? NSNumber, CFGetTypeID(active) == CFBooleanGetTypeID() else {
      result(FlutterError(code: "invalid_argument", message: "setActive requires a boolean", details: nil))
      return
    }
    transferActive = active.boolValue
    update()
    result(nil)
  }

  func sceneChanged(to state: UIScene.ActivationState) {
    sceneState = state
    if state == .unattached { transferActive = false }
    if state == .foregroundActive || state == .unattached { graceAttempt = nil }
    update()
  }

  private func update() {
    if transferActive && sceneState == .foregroundActive {
      if !application.isIdleTimerDisabled {
        application.isIdleTimerDisabled = true
        ownsIdleTimer = true
      }
    } else if ownsIdleTimer {
      application.isIdleTimerDisabled = false
      ownsIdleTimer = false
    }

    guard transferActive && (sceneState == .foregroundInactive || sceneState == .background) else {
      endGrace()
      return
    }
    // UIKit grants one finite opportunity to finish when leaving the foreground.
    // Repeated queue or scene updates must not renew an expired assertion.
    guard graceAttempt == nil else { return }
    let attempt = UUID()
    graceAttempt = attempt
    grace = application.beginBackgroundTask(withName: "Finish Companion download") { [weak self] in
      guard let self, self.graceAttempt == attempt else { return }
      self.endGrace()
    }
  }

  private func endGrace() {
    guard grace != .invalid else { return }
    let identifier = grace
    grace = .invalid
    application.endBackgroundTask(identifier)
  }
}

/// Friend invitation links (`maian://friend?…`, PLAN_FRIENDS P0) handed to
/// Dart on `mai_an/friend_links`, the same protocol as Android's
/// FriendLinks.kt. The link holds a one-time token: memory only, at most
/// one (the newest wins), never logged, and it crosses to Dart only on
/// `take`, which empties the slot. `maian://pair` and anything else is
/// ignored here.
enum FriendLinks {
  /// Longer is not a link Mai An made: handed over empty (damaged).
  static let maxLength = 32768
  private static var pending: String?
  private static var channel: FlutterMethodChannel?

  static func attach(_ messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: "mai_an/friend_links", binaryMessenger: messenger)
    ch.setMethodCallHandler { call, result in
      if call.method == "take" {
        let link = pending
        pending = nil
        result(link)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
    channel = ch
    if pending != nil { ch.invokeMethod("pending", arguments: nil) }
  }

  /// Keeps [url] if it is a friend link; true if it was.
  @discardableResult
  static func receive(_ url: URL) -> Bool {
    guard url.scheme?.lowercased() == "maian", url.host?.lowercased() == "friend" else { return false }
    let link = url.absoluteString
    pending = link.count <= maxLength ? link : ""
    channel?.invokeMethod("pending", arguments: nil)
    return true
  }

  /// Clears test state between isolated XCTest runs.
  static func reset() {
    channel?.setMethodCallHandler(nil)
    channel = nil
    pending = nil
  }
}

class SceneDelegate: FlutterSceneDelegate {
  private let companionDownloads = CompanionDownloadExecution(application: UIApplication.shared)
  private var companionChannel: FlutterMethodChannel?

  override func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
                      options connectionOptions: UIScene.ConnectionOptions) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    if let controller = window?.rootViewController as? FlutterViewController {
      let channel = FlutterMethodChannel(name: "mai_an/companion_downloads", binaryMessenger: controller.binaryMessenger)
      channel.setMethodCallHandler { [companionDownloads] call, result in
        companionDownloads.handle(call, result: result)
      }
      companionChannel = channel
    }
    if let response = connectionOptions.notificationResponse { MaianNotifications.shared.receive(response, launching: true) }
    // A friend link that cold-started the app waits until Dart takes it.
    for context in connectionOptions.urlContexts { FriendLinks.receive(context.url) }
  }

  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    var rest = Set<UIOpenURLContext>()
    for context in URLContexts where !FriendLinks.receive(context.url) { rest.insert(context) }
    if !rest.isEmpty { super.scene(scene, openURLContexts: rest) }
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    companionDownloads.sceneChanged(to: .foregroundActive)
    super.sceneDidBecomeActive(scene)
  }

  override func sceneWillResignActive(_ scene: UIScene) {
    companionDownloads.sceneChanged(to: .foregroundInactive)
    super.sceneWillResignActive(scene)
  }

  override func sceneDidEnterBackground(_ scene: UIScene) {
    companionDownloads.sceneChanged(to: .background)
    DirectDownloads.shared.background()
    super.sceneDidEnterBackground(scene)
  }

  override func sceneWillEnterForeground(_ scene: UIScene) {
    MaianNotifications.shared.discardExpired()
    DirectEngine.visibility(hidden: false)
    super.sceneWillEnterForeground(scene)
  }

  override func sceneDidDisconnect(_ scene: UIScene) {
    companionChannel?.setMethodCallHandler(nil)
    companionChannel = nil
    companionDownloads.sceneChanged(to: .unattached)
    super.sceneDidDisconnect(scene)
  }
}
