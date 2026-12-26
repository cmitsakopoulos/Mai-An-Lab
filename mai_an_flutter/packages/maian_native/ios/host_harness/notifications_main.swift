// Drives the real MaianNotifications.swift on macOS against host shims.
import Foundation
import UserNotifications

// Minimal Flutter/UIKit shims beyond Shims.swift.
public final class FlutterError: NSObject {
  public let code: String
  public let message: String?
  public let details: Any?
  public init(code: String, message: String?, details: Any?) {
    self.code = code
    self.message = message
    self.details = details
  }
}

public struct UIBackgroundTaskIdentifier: Equatable {
  public let rawValue: Int
  public static let invalid = UIBackgroundTaskIdentifier(rawValue: 0)
}

public final class UIApplication {
  public static let shared = UIApplication()
  public static let openNotificationSettingsURLString = "app-settings:"
  public func open(_ url: URL, completionHandler: ((Bool) -> Void)? = nil) {
    completionHandler?(true)
  }
  public func beginBackgroundTask(withName: String?, expirationHandler: (() -> Void)?) -> UIBackgroundTaskIdentifier {
    .invalid
  }
  public func endBackgroundTask(_ id: UIBackgroundTaskIdentifier) {}
}

@main
struct NotificationsHarnessMain {
  static func main() {
    var failures = 0
    var checks = 0
    func check(_ ok: Bool, _ what: String) {
      checks += 1
      if !ok { failures += 1 }
      print("\(ok ? "PASS" : "FAIL") \(what)")
    }

    // MARK: - N3: friend alerts play sound; jobs, confirm, problem stay silent

    check(MaianNotifications.shouldPlaySound(args: ["channel": "friend"]), "N3: friend channel plays sound")
    check(MaianNotifications.shouldPlaySound(args: ["channel": "friend", "urgent": false]), "N3: friend channel plays sound even when urgent=false")
    check(MaianNotifications.shouldPlaySound(args: ["urgent": true]), "N3: urgent alert plays sound")
    check(!MaianNotifications.shouldPlaySound(args: ["channel": "confirm"]), "N3: confirm stays silent")
    check(!MaianNotifications.shouldPlaySound(args: ["channel": "problem"]), "N3: problem stays silent")
    check(!MaianNotifications.shouldPlaySound(args: ["channel": ""]), "N3: done/results stays silent")
    check(!MaianNotifications.shouldPlaySound(args: [:]), "N3: default alert stays silent")

    let (friendReq, _) = MaianNotifications.request(
      id: MaianNotifications.alertId("friend:abc"), title: "Ana", body: "Hi",
      navigate: "together:chat:abc", actionLabel: "", actionTarget: "",
      sound: MaianNotifications.shouldPlaySound(args: ["channel": "friend"]))
    check(friendReq.content.sound != nil, "N3: friend UNNotificationRequest sets sound")

    let (jobReq, _) = MaianNotifications.request(
      id: MaianNotifications.progressId("sync"), title: "Sync", body: "Done",
      navigate: "sync", actionLabel: "", actionTarget: "", sound: false)
    check(jobReq.content.sound == nil, "N3: job UNNotificationRequest stays silent")

    // MARK: - N3/F14/F16: showAlertNotification handle wiring, burst silence, willPresent

    let notifier = MaianNotifications()
    var deliveredIds: Set<String> = []
    var postedRequests: [UNNotificationRequest] = []
    notifier.categoriesLoader = { done in done([]) }
    notifier.categoriesSetter = { _ in }
    notifier.deliveredIdsReader = { done in done(deliveredIds) }
    notifier.requestAdder = { req, done in
      postedRequests.append(req)
      done(nil)
    }

    func callHandle(_ method: String, _ args: [String: Any]) {
      var done = false
      let ok = notifier.handle(FlutterMethodCall(methodName: method, arguments: args)) { _ in
        done = true
      }
      check(ok, "F16: \(method) handled")
      let deadline = Date().addingTimeInterval(2)
      while !done && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
      }
      check(done, "F16: \(method) completed")
    }

    callHandle("showAlertNotification", [
      "key": "friend:ana", "title": "Ana", "content": "Hi",
      "navigateTo": "together:chat:ana", "channel": "friend",
    ])
    check(postedRequests.last?.content.sound != nil, "F16: showAlertNotification(channel: friend) sets sound")

    // Consecutive message while friend's card is still delivered updates quietly (setOnlyAlertOnce parity).
    deliveredIds.insert("alert.friend:ana")
    callHandle("showAlertNotification", [
      "key": "friend:ana", "title": "Ana (2)", "content": "Second message",
      "navigateTo": "together:chat:ana", "channel": "friend",
    ])
    check(postedRequests.last?.content.sound == nil, "F14: consecutive friend card while delivered is quiet")

    // After the user clears/reads the card, a new message chimes again.
    deliveredIds.remove("alert.friend:ana")
    callHandle("showAlertNotification", [
      "key": "friend:ana", "title": "Ana", "content": "Later",
      "navigateTo": "together:chat:ana", "channel": "friend",
    ])
    check(postedRequests.last?.content.sound != nil, "F14: friend card chimes again after dismissal")

    callHandle("showAlertNotification", [
      "key": "confirm", "title": "Library", "content": "Saved",
      "navigateTo": "app", "channel": "confirm",
    ])
    check(postedRequests.last?.content.sound == nil, "F16: confirm alert via handle stays silent")

    let soundOpts = MaianNotifications.presentationOptions(for: friendReq.content)
    let silentOpts = MaianNotifications.presentationOptions(for: jobReq.content)
    check(soundOpts.contains(.sound), "F16: willPresent includes .sound for sound-bearing card")
    check(!silentOpts.contains(.sound), "F16: willPresent omits .sound for silent card")

    // MARK: - N2: finished job notifications open the matching page

    let expectedTargets: [(String, String)] = [
      ("backup", "sync"),
      ("offload", "audio"),
      ("household-job-1", "downloads"),
      ("soulseek-filing", "soulseek"),
      ("soulseek-file-9", "soulseek"),
      ("download", "downloads"),
      ("receive", "downloads"),
      ("sync", "sync"),
      ("send", "sync"),
      ("dsp", "audio"),
      ("metadata", "workbench"),
      ("update", "update"),
      ("update-engine", "update"),
      ("library-conversion", "library"),
    ]
    for (job, target) in expectedTargets {
      check(
        MaianNotifications.defaultTarget(job: job) == target,
        "N2: \(job) -> \(target)"
      )
    }

    // MARK: - N5: setBadgeCount sets unread count, clamps negatives, and clears on 0

    do {
      let n = MaianNotifications()
      var badges: [Int] = []
      n.badgeSetter = { count, result in
        badges.append(count)
        result(nil)
      }
      for raw in [4, 0, -2] {
        var replied = false
        let handled = n.handle(FlutterMethodCall(methodName: "setBadgeCount", arguments: ["count": raw])) { _ in
          replied = true
        }
        check(handled && replied, "N5: setBadgeCount(\(raw)) handled")
      }
      check(badges == [4, 0, 0], "N5: badge sequence \(badges) == [4, 0, 0]")
    }

    print("\(checks - failures)/\(checks) checks passed")
    exit(failures == 0 ? 0 : 1)
  }
}
