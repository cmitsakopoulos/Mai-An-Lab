import BackgroundTasks
import Darwin
import Flutter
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
  let identifier = Bundle.main.bundleIdentifier! + ".download." + UUID().uuidString
  private let log = Logger(subsystem: Bundle.main.bundleIdentifier!, category: "DirectDownload")
  private var grace = UIBackgroundTaskIdentifier.invalid
  private var continued: BGTask?
  private var submitted = false
  private var ended = false
  private var timer: Timer?
  var onFinish: (() -> Void)?

  init(handle: Int32, job: Int32, size: Int64) {
    self.handle = handle
    self.job = job
    self.size = size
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
      title: "Soulseek download", subtitle: "Waiting for the peer")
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
    if let fn = DirectEngine.symbol("maian_direct_pause_download") {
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
    guard let fn = DirectEngine.symbol("maian_direct_download_status") else { finish(success: false); return }
    let bytes = unsafeBitCast(fn, to: (@convention(c) (Int32, Int32) -> Int64).self)(handle, job)
    if bytes < 0 { finish(success: bytes == -2); return }
    if #available(iOS 26.0, *), let task = continued as? BGContinuedProcessingTask {
      if bytes != task.progress.completedUnitCount {
        task.progress.completedUnitCount = min(size, bytes)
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

  func install(on messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "mai_an/direct_downloads", binaryMessenger: messenger)
      .setMethodCallHandler { [weak self] call, reply in
        guard let self, call.method == "start", let args = call.arguments as? [String: NSNumber],
              let handle = args["handle"], let id = args["id"], let size = args["size"] else {
          reply(FlutterMethodNotImplemented)
          return
        }
        let job = DownloadExecution(handle: handle.int32Value, job: id.int32Value, size: size.int64Value)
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

class SceneDelegate: FlutterSceneDelegate {
  override func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
                      options connectionOptions: UIScene.ConnectionOptions) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    if let response = connectionOptions.notificationResponse { MaianNotifications.shared.receive(response, launching: true) }
  }

  override func sceneDidEnterBackground(_ scene: UIScene) {
    DirectDownloads.shared.background()
    super.sceneDidEnterBackground(scene)
  }

  override func sceneWillEnterForeground(_ scene: UIScene) {
    MaianNotifications.shared.discardExpired()
    DirectEngine.visibility(hidden: false)
    super.sceneWillEnterForeground(scene)
  }
}
