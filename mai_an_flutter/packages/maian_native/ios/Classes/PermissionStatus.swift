import AVFoundation
import Foundation
import Network
import Speech
import UserNotifications

/// Settings → Permissions on iPhone: the microphone, speech recognition,
/// camera, local network and notification statuses, each as `granted`,
/// `denied`, `restricted`, `provisional` or `notDetermined`, and asking for
/// one that was never asked.
enum PermissionStatus {
  static let names = [
    "notifications", "microphone", "speechRecognition", "camera", "localNetwork",
  ]

  /// [notifications] is swapped in tests: the notification centre does
  /// not answer inside the unit-test host.
  static func read(
    notifications: @escaping (@escaping (String) -> Void) -> Void = MaianNotifications.status,
    _ done: @escaping ([String: String]) -> Void
  ) {
    var out: [String: String] = [
      "microphone": microphone(),
      "speechRecognition": speechRecognition(),
      "camera": camera(),
    ]
    let group = DispatchGroup()
    group.enter()
    notifications { s in
      DispatchQueue.main.async {
        out["notifications"] = s
        group.leave()
      }
    }
    group.enter()
    LocalNetworkProbe.check { s in
      DispatchQueue.main.async {
        out["localNetwork"] = s
        group.leave()
      }
    }
    group.notify(queue: .main) { done(out) }
  }

  static func request(_ name: String, _ done: @escaping (String) -> Void) {
    let main: (String) -> Void = { s in DispatchQueue.main.async { done(s) } }
    switch name {
    case "microphone":
      AVAudioApplication.requestRecordPermission { _ in main(microphone()) }
    case "speechRecognition":
      SFSpeechRecognizer.requestAuthorization { status in
        main(speechAuthorization(status))
      }
    case "camera":
      AVCaptureDevice.requestAccess(for: .video) { _ in main(camera()) }
    case "notifications":
      UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
        MaianNotifications.status(main)
      }
    case "localNetwork":
      LocalNetworkProbe.check(main)
    default:
      main("notDetermined")
    }
  }

  static func microphone() -> String {
    switch AVAudioApplication.shared.recordPermission {
    case .granted: return "granted"
    case .denied: return "denied"
    case .undetermined: return "notDetermined"
    @unknown default: return "notDetermined"
    }
  }

  static func speechRecognition() -> String {
    speechAuthorization(SFSpeechRecognizer.authorizationStatus())
  }

  static func speechAuthorization(_ s: SFSpeechRecognizerAuthorizationStatus) -> String {
    switch s {
    case .authorized: return "granted"
    case .denied: return "denied"
    case .restricted: return "restricted"
    case .notDetermined: return "notDetermined"
    @unknown default: return "notDetermined"
    }
  }

  static func camera() -> String {
    authorization(AVCaptureDevice.authorizationStatus(for: .video))
  }

  static func authorization(_ s: AVAuthorizationStatus) -> String {
    switch s {
    case .authorized: return "granted"
    case .denied: return "denied"
    case .restricted: return "restricted"
    case .notDetermined: return "notDetermined"
    @unknown default: return "notDetermined"
    }
  }
}

/// iOS has no API for the Local Network permission. The probe advertises a
/// throwaway Bonjour service and browses for it: seeing it means access is
/// allowed, a PolicyDenied error means it was refused. Running it asks the
/// first time, which the Permissions page is the place for. A probe still
/// waiting after a few seconds (the prompt is up) answers `notDetermined`;
/// the page asks again when the app returns to the front.
final class LocalNetworkProbe {
  static let serviceType = "_maianprobe._tcp"
  private static var running: [LocalNetworkProbe] = []

  private let queue = DispatchQueue(label: "lab.maian.localnetwork")
  private let name = "probe-\(UUID().uuidString.prefix(8))"
  private var listener: NWListener?
  private var browser: NWBrowser?
  private var done: ((String) -> Void)?

  static func check(timeout: TimeInterval = 3, _ done: @escaping (String) -> Void) {
    let p = LocalNetworkProbe()
    DispatchQueue.main.async { running.append(p) }
    p.start(timeout: timeout) { s in
      DispatchQueue.main.async { running.removeAll { $0 === p } }
      done(s)
    }
  }

  /// `denied` for the error Bonjour reports when the user refused.
  static func outcome(of error: NWError) -> String? {
    if case .dns(let code) = error, code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) {
      return "denied"
    }
    return nil
  }

  private func start(timeout: TimeInterval, _ done: @escaping (String) -> Void) {
    self.done = done
    do {
      let l = try NWListener(using: .tcp)
      l.service = NWListener.Service(name: name, type: Self.serviceType)
      l.newConnectionHandler = { $0.cancel() }
      l.stateUpdateHandler = { [weak self] s in
        if case .failed(let e) = s { self?.finish(Self.outcome(of: e) ?? "notDetermined") }
      }
      listener = l
      l.start(queue: queue)
    } catch {
      finish("notDetermined")
      return
    }
    let b = NWBrowser(for: .bonjour(type: Self.serviceType, domain: nil), using: .tcp)
    b.stateUpdateHandler = { [weak self] s in
      switch s {
      case .waiting(let e), .failed(let e):
        if let out = Self.outcome(of: e) { self?.finish(out) }
      default: break
      }
    }
    b.browseResultsChangedHandler = { [weak self] results, _ in
      guard let self else { return }
      for r in results {
        if case .service(let n, _, _, _) = r.endpoint, n == self.name { self.finish("granted") }
      }
    }
    browser = b
    b.start(queue: queue)
    queue.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.finish("notDetermined") }
  }

  private func finish(_ s: String) {
    queue.async {
      guard let d = self.done else { return }
      self.done = nil
      self.browser?.cancel()
      self.listener?.cancel()
      d(s)
    }
  }
}
