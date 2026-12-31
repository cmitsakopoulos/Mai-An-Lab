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

    // MARK: - N2: finished job notifications open the matching page

    let expectedTargets: [(String, String)] = [
      ("backup", "sync"),
      ("offload", "audio"),
      ("household-job-1", "downloads"),
      ("soulseek-filing", "soulseek"),
      ("soulseek-file-9", "soulseek"),
      ("download", "downloads"),
      ("receive", "downloads"),
      ("fill", "downloads"),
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

    // MARK: - N4: old finished-job summaries clear on open; friends and actionable alerts stay

    do {
      let now = Date(timeIntervalSince1970: 1_000_000)
      let old = now.addingTimeInterval(-30)
      let fresh = now.addingTimeInterval(-3)

      check(
        MaianNotifications.shouldDiscardOnOpen(
          id: MaianNotifications.progressId("sync"),
          info: [
            MaianNotifications.navigateKey: "sync",
            MaianNotifications.actionTargetKey: "",
            MaianNotifications.summaryExpiresKey: now.addingTimeInterval(-18).timeIntervalSince1970,
          ],
          deliveredAt: old, now: now),
        "N4: old plain finished-job summary clears on open")
      check(
        MaianNotifications.shouldDiscardOnOpen(
          id: MaianNotifications.progressId("backup"),
          info: [MaianNotifications.navigateKey: "sync", MaianNotifications.actionTargetKey: ""],
          deliveredAt: old, now: now),
        "N4: legacy plain finished-job summary clears when old")
      check(
        !MaianNotifications.shouldDiscardOnOpen(
          id: MaianNotifications.progressId("sync"),
          info: [
            MaianNotifications.navigateKey: "sync",
            MaianNotifications.actionTargetKey: "",
            MaianNotifications.summaryExpiresKey: now.addingTimeInterval(9).timeIntervalSince1970,
          ],
          deliveredAt: fresh, now: now),
        "N4: fresh plain finished-job summary stays during 12 s window")
      check(
        !MaianNotifications.shouldDiscardOnOpen(
          id: MaianNotifications.progressId("download"),
          info: [MaianNotifications.navigateKey: "downloads", MaianNotifications.actionTargetKey: "downloads:retry"],
          deliveredAt: old, now: now),
        "N4: finished-job summary with Retry action stays")
      check(
        !MaianNotifications.shouldDiscardOnOpen(
          id: MaianNotifications.alertId("friend:abc"),
          info: [MaianNotifications.navigateKey: "together:chat:abc", MaianNotifications.replyKey: "abc"],
          deliveredAt: old, now: now),
        "N4: friend message never clears on open")
      check(
        !MaianNotifications.shouldDiscardOnOpen(
          id: MaianNotifications.alertId("problem:Sync"),
          info: [MaianNotifications.navigateKey: "app"],
          deliveredAt: old, now: now),
        "N4: problem alert never clears on open")
      check(
        !MaianNotifications.shouldDiscardOnOpen(
          id: MaianNotifications.alertId("scan"),
          info: [MaianNotifications.navigateKey: "library", MaianNotifications.actionTargetKey: "library:analyse"],
          deliveredAt: old, now: now),
        "N4: actionable scan alert never clears on open")
      check(
        MaianNotifications.target(
          action: UNNotificationDefaultActionIdentifier,
          info: [
            MaianNotifications.navigateKey: "sync",
            MaianNotifications.summaryExpiresKey: now.addingTimeInterval(-18).timeIntervalSince1970,
          ]) == "sync",
        "N4: tapping an old summary still opens its route")

      // F2: failure/paused summaries marked with keepKey never clear on open.
      check(
        !MaianNotifications.shouldDiscardOnOpen(
          id: MaianNotifications.progressId("backup"),
          info: [
            MaianNotifications.navigateKey: "sync",
            MaianNotifications.actionTargetKey: "",
            MaianNotifications.keepKey: true,
          ],
          deliveredAt: old, now: now),
        "F2: kept failure/paused job summary never clears on open")

      // F9: stale snapshot with older seq is skipped when a newer card shares the ID.
      check(
        !MaianNotifications.shouldDiscardSnapshot(
          id: MaianNotifications.alertId("confirm"),
          info: [
            "maian.expires": now.addingTimeInterval(-5).timeIntervalSince1970,
            MaianNotifications.seqKey: 1,
          ],
          deliveredAt: old,
          latestSeq: 2,
          now: now),
        "F9: stale snapshot does not clobber newly posted card with same ID")
      check(
        MaianNotifications.shouldDiscardSnapshot(
          id: MaianNotifications.alertId("confirm"),
          info: [
            "maian.expires": now.addingTimeInterval(-5).timeIntervalSince1970,
            MaianNotifications.seqKey: 2,
          ],
          deliveredAt: old,
          latestSeq: 2,
          now: now),
        "F9: current expired snapshot still clears")
    }

    // MARK: - F14 & F16: handle("showAlertNotification"), handle("showProgressNotification") & willPresent

    do {
      let n = MaianNotifications()
      var delivered: Set<String> = []
      var added: [UNNotificationRequest] = []
      n.categoriesLoader = { done in done([]) }
      n.categoriesSetter = { _ in }
      n.deliveredIdsReader = { done in done(delivered) }
      n.requestAdder = { req, done in
        added.append(req)
        done(nil)
      }

      func invoke(_ method: String, _ args: [String: Any]) {
        var done = false
        let handled = n.handle(FlutterMethodCall(methodName: method, arguments: args)) { _ in
          done = true
        }
        check(handled, "F16: \(method) handled")
        let end = Date().addingTimeInterval(2)
        while !done && Date() < end {
          RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        check(done, "F16: \(method) completed")
      }

      // First friend alert plays sound.
      invoke("showAlertNotification", [
        "key": "friend:ana", "title": "Ana", "content": "Hello",
        "navigateTo": "together:chat:ana", "channel": "friend", "urgent": false,
      ])
      check(added.last?.content.sound != nil, "F16: showAlertNotification(channel: friend) sets sound")

      // F14: replacing an already-delivered friend card updates silently (setOnlyAlertOnce parity).
      delivered.insert("alert.friend:ana")
      invoke("showAlertNotification", [
        "key": "friend:ana", "title": "Ana (2)", "content": "Second msg",
        "navigateTo": "together:chat:ana", "channel": "friend", "urgent": false,
      ])
      check(added.last?.content.sound == nil, "F14: consecutive friend card while delivered is quiet")

      // Once cleared/dismissed, next message chimes again.
      delivered.remove("alert.friend:ana")
      invoke("showAlertNotification", [
        "key": "friend:ana", "title": "Ana", "content": "Later msg",
        "navigateTo": "together:chat:ana", "channel": "friend", "urgent": false,
      ])
      check(added.last?.content.sound != nil, "F14: friend card chimes again after dismissal")

      // Non-friend alerts stay silent unless urgent.
      invoke("showAlertNotification", [
        "key": "confirm", "title": "Queue", "content": "Plays next",
        "navigateTo": "app", "channel": "confirm", "urgent": false,
      ])
      check(added.last?.content.sound == nil, "F16: confirm alert via handle stays silent")

      // F2: plain finished-job summary stamps summaryExpiresKey (not maian.expires, no keepKey).
      invoke("showProgressNotification", [
        "job": "backup", "title": "Backup", "content": "Backup saved",
        "done": true, "look": [:],
      ])
      let plainInfo = added.last?.content.userInfo ?? [:]
      check(plainInfo[MaianNotifications.summaryExpiresKey] != nil, "F2: plain job summary stamps summaryExpiresKey")
      check(plainInfo["maian.expires"] == nil, "F2: plain job summary does not set maian.expires")
      check(plainInfo[MaianNotifications.keepKey] == nil, "F2: plain job summary does not set keepKey")

      // F2: failure/paused finished-job summary (look.keep == true) stamps keepKey and no expiry.
      invoke("showProgressNotification", [
        "job": "backup", "title": "Backup", "content": "Backup failed",
        "done": true, "look": ["keep": true],
      ])
      let keptInfo = added.last?.content.userInfo ?? [:]
      check(keptInfo[MaianNotifications.keepKey] as? Bool == true, "F2: kept failure job summary stamps keepKey")
      check(keptInfo[MaianNotifications.summaryExpiresKey] == nil, "F2: kept failure job summary has no expiry")

      // F16: willPresent options include .sound only when content.sound != nil.
      let loud = UNMutableNotificationContent()
      loud.sound = .default
      let silent = UNMutableNotificationContent()
      check(MaianNotifications.presentationOptions(for: loud).contains(.sound), "F16: willPresent includes .sound for sound-bearing card")
      check(!MaianNotifications.presentationOptions(for: silent).contains(.sound), "F16: willPresent omits .sound for silent card")
    }

    print("\(checks - failures)/\(checks) checks passed")
    exit(failures == 0 ? 0 : 1)
  }
}
