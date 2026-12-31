import Flutter
import Foundation
import UIKit
import UserNotifications

/// The iPhone side of the Kotlin's alert and progress cards
/// (`showAlertNotification`, `showProgressNotification`,
/// `cancelAlertNotification`, `takePendingNavigate`).
///
/// iOS has no ongoing progress cards, so a job's card is posted only when it
/// ends with a summary, as Android's finished card does. A tap reaches Dart
/// as `notificationAction(job: navigate, action: <target>)`; a tap that
/// launched the app waits in [pending] until Dart asks for it.
///
/// AppDelegate makes [shared] the notification centre's delegate before
/// launch finishes, which iOS needs to hand over the tap that opened the app.
public final class MaianNotifications: NSObject, UNUserNotificationCenterDelegate {
  public static let shared = MaianNotifications()

  static let navigateKey = "maian.navigate"
  static let actionTargetKey = "maian.actionTarget"
  static let navigateAction = "maian.navigate"
  static let replyKey = "maian.replyTo"
  static let replyAction = "maian.reply"
  static let summaryExpiresKey = "maian.summaryExpires"
  static let keepKey = "maian.keep"
  static let seqKey = "maian.seq"
  /// Plain finished-job summaries expire after 12 s (matching Android's
  /// ProgressNotifications.SUMMARY_TIMEOUT_MS) and are cleared on foreground
  /// open. Cards with an action button or `keep` stay until acted on or dismissed.
  static let summaryTimeoutMs = 12_000
  /// Replies typed while Dart wasn't listening, as Android keeps them.
  static let pendingRepliesKey = "maian.pendingReplies"

  /// Set once the plugin registers; taps go through it once Dart listens.
  weak var channel: FlutterMethodChannel?
  private var dartListening = false
  private var pending: [String] = []
  private var recentResponses: [String] = []
  private let centerQueue = DispatchQueue(label: "lab.maian.notifications")
  private var expiryTimers: [String: DispatchWorkItem] = [:]
  private var nextSeq = 0
  private var latestSeq: [String: Int] = [:]
  private var categories: [String: UNNotificationCategory] = [:]
  private var categoriesLoaded = false
  private var waitingForCategories: [() -> Void] = []
  var categoriesLoader: (@escaping (Set<UNNotificationCategory>) -> Void) -> Void = { done in
    UNUserNotificationCenter.current().getNotificationCategories(completionHandler: done)
  }
  var categoriesSetter: (Set<UNNotificationCategory>) -> Void = { categories in
    UNUserNotificationCenter.current().setNotificationCategories(categories)
  }
  var deliveredIdsReader: (@escaping (Set<String>) -> Void) -> Void = { done in
    UNUserNotificationCenter.current().getDeliveredNotifications { notifications in
      done(Set(notifications.map { $0.request.identifier }))
    }
  }
  var requestAdder: (UNNotificationRequest, @escaping (Error?) -> Void) -> Void = { req, done in
    UNUserNotificationCenter.current().add(req, withCompletionHandler: done)
  }
  var badgeSetter: (Int, @escaping FlutterResult) -> Void = { count, result in
    UNUserNotificationCenter.current().setBadgeCount(count) { error in
      DispatchQueue.main.async {
        if let error {
          result(FlutterError(code: "BADGE", message: error.localizedDescription, details: nil))
        } else {
          result(nil)
        }
      }
    }
  }

  /// Installs [shared] as the delegate unless the app chose another one.
  public static func install() {
    let center = UNUserNotificationCenter.current()
    if center.delegate == nil || center.delegate === shared { center.delegate = shared }
  }

  // MARK: Method channel

  /// Handles the notification methods; false for any other call.
  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) -> Bool {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "showAlertNotification":
      post(
        id: Self.alertId(args["key"] as? String ?? ""),
        title: args["title"] as? String ?? "",
        body: args["content"] as? String ?? "",
        navigate: args["navigateTo"] as? String ?? "",
        actionLabel: args["actionLabel"] as? String ?? "",
        actionTarget: args["actionTarget"] as? String ?? "",
        sound: Self.shouldPlaySound(args: args),
        timeoutMs: args["timeoutMs"] as? Int ?? 0,
        replyTo: args["replyTo"] as? String ?? "", result: result)
    case "takePendingReplies":
      let replies = UserDefaults.standard.stringArray(forKey: Self.pendingRepliesKey) ?? []
      UserDefaults.standard.removeObject(forKey: Self.pendingRepliesKey)
      result(replies)
    case "showProgressNotification":
      let id = Self.progressId(args["job"] as? String ?? "")
      let body = args["content"] as? String ?? ""
      if args["done"] as? Bool == true {
        if body.isEmpty {
          withCategories { self.remove(id) }
          result(nil)
        } else {
          let actionLabel = args["actionLabel"] as? String ?? ""
          let actionTarget = args["actionTarget"] as? String ?? ""
          let hasAction = !actionLabel.isEmpty && !actionTarget.isEmpty
          let look = args["look"] as? [String: Any]
          let keep = look?["keep"] as? Bool == true
          let keepCard = hasAction || keep
          // A tap opens the job's screen; the button its own target.
          // Plain success summaries clear on foreground open after 12 s;
          // cards with an action button or failure/paused flag stay.
          post(
            id: id, title: args["title"] as? String ?? "", body: body,
            navigate: Self.defaultTarget(job: args["job"] as? String ?? ""),
            actionLabel: actionLabel,
            actionTarget: actionTarget, sound: false,
            summaryTimeoutMs: keepCard ? 0 : Self.summaryTimeoutMs,
            keep: keepCard,
            result: result)
        }
      } else { result(nil) }
    case "cancelAlertNotification":
      let id = Self.alertId(args["key"] as? String ?? "")
      withCategories { self.remove(id) }
      result(nil)
    case "takeNotificationRoutes":
      dartListening = true
      let targets = pending
      pending.removeAll()
      result(targets)
    case "takePendingNavigate":
      result(pending.isEmpty ? nil : pending.removeFirst())
    case "notificationBlocks":
      UNUserNotificationCenter.current().getNotificationSettings { settings in
        let authorized = [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus)
        let visible = settings.alertSetting == .enabled || settings.notificationCenterSetting == .enabled ||
          settings.lockScreenSetting == .enabled
        DispatchQueue.main.async { result(["enabled": authorized && visible, "off": []]) }
      }
    case "openNotificationSettings":
      UIApplication.shared.open(URL(string: UIApplication.openNotificationSettingsURLString)!) { opened in
        if opened { result(nil) }
        else { result(FlutterError(code: "SETTINGS", message: "Could not open notification settings.", details: nil)) }
      }
    case "setBadgeCount":
      badgeSetter(Self.badgeCount(from: args["count"]), result)
    case "notificationPermission":
      Self.status { result($0) }
    case "requestNotificationPermission":
      UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, error in
        if let error {
          DispatchQueue.main.async { result(FlutterError(code: "PERMISSION", message: error.localizedDescription, details: nil)) }
        } else { Self.status { result($0) } }
      }
    default:
      return false
    }
    return true
  }

  static func alertId(_ key: String) -> String { "alert.\(key)" }
  static func progressId(_ job: String) -> String { "progress.\(job)" }

  /// Sound plays for urgent alerts and friend notices (matching Android's
  /// Alerts and Friends channels); confirmations, problems and jobs stay silent.
  static func shouldPlaySound(args: [String: Any]) -> Bool {
    args["urgent"] as? Bool == true || (args["channel"] as? String) == "friend"
  }

  static func badgeCount(from raw: Any?) -> Int {
    max(0, (raw as? NSNumber)?.intValue ?? 0)
  }

  /// The screen a job's card opens: ProgressNotifications.kt `navigateTargetFor`.
  static func defaultTarget(job: String) -> String {
    if job.hasPrefix("soulseek") { return "soulseek" }
    if job.hasPrefix("household-") { return "downloads" }
    switch job {
    case "download", "receive", "fill": return "downloads"
    case "sync", "send", "backup": return "sync"
    case "offload", "dsp": return "audio"
    case "metadata": return "workbench"
    case "update", "update-engine": return "update"
    default: return "library"
    }
  }

  /// `granted`, `denied`, `notDetermined` or `provisional`.
  static func status(_ done: @escaping (String) -> Void) {
    UNUserNotificationCenter.current().getNotificationSettings { s in
      let out: String
      switch s.authorizationStatus {
      case .authorized, .ephemeral: out = "granted"
      case .denied: out = "denied"
      case .provisional: out = "provisional"
      case .notDetermined: out = "notDetermined"
      @unknown default: out = "notDetermined"
      }
      DispatchQueue.main.async { done(out) }
    }
  }

  // MARK: Posting

  /// The request for one card: [navigate] on a tap, plus one button that
  /// opens [actionTarget] when [actionLabel] is set (Android's Retry), and
  /// a Reply field when [replyTo] (a friend's identity) is set.
  static func request(
    id: String, title: String, body: String, navigate: String,
    actionLabel: String, actionTarget: String, sound: Bool, replyTo: String = ""
  ) -> (UNNotificationRequest, UNNotificationCategory?) {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    if sound { content.sound = .default }
    content.threadIdentifier = id
    content.userInfo = [navigateKey: navigate, actionTargetKey: actionTarget, replyKey: replyTo]
    var actions: [UNNotificationAction] = []
    var cid = "maian.action"
    if !actionLabel.isEmpty && !actionTarget.isEmpty {
      cid += ".\(actionLabel)"
      actions.append(UNNotificationAction(identifier: navigateAction, title: actionLabel, options: [.foreground]))
    }
    if !replyTo.isEmpty {
      // Sent in the background, as Android's RemoteInput reply is.
      cid += ".reply"
      actions.append(UNTextInputNotificationAction(
        identifier: replyAction, title: "Reply", options: [],
        textInputButtonTitle: "Send", textInputPlaceholder: "Message"))
    }
    var category: UNNotificationCategory?
    if !actions.isEmpty {
      content.categoryIdentifier = cid
      category = UNNotificationCategory(identifier: cid, actions: actions, intentIdentifiers: [])
    }
    return (UNNotificationRequest(identifier: id, content: content, trigger: nil), category)
  }

  private func post(
    id: String, title: String, body: String, navigate: String,
    actionLabel: String, actionTarget: String, sound: Bool, timeoutMs: Int = 0,
    summaryTimeoutMs: Int = 0, keep: Bool = false, replyTo: String = "",
    result: @escaping FlutterResult
  ) {
    let (req, category) = Self.request(
      id: id, title: title, body: body, navigate: navigate,
      actionLabel: actionLabel, actionTarget: actionTarget, sound: sound, replyTo: replyTo)
    withCategories {
      if let c = category, self.categories[c.identifier] == nil {
        self.categories[c.identifier] = c
        self.categoriesSetter(Set(self.categories.values))
      }
      self.expiryTimers.removeValue(forKey: id)?.cancel()
      self.nextSeq += 1
      let seq = self.nextSeq
      self.latestSeq[id] = seq
      let submit: (Bool) -> Void = { suppressSound in
        var request = req
        if let content = req.content.mutableCopy() as? UNMutableNotificationContent {
          content.userInfo[Self.seqKey] = seq
          if suppressSound { content.sound = nil }
          if keep { content.userInfo[Self.keepKey] = true }
          if timeoutMs > 0 {
            let expires = Date().addingTimeInterval(Double(timeoutMs) / 1000)
            content.userInfo["maian.expires"] = expires.timeIntervalSince1970
            let work = DispatchWorkItem { [weak self = self] in self?.remove(id) }
            self.expiryTimers[id] = work
            self.centerQueue.asyncAfter(deadline: .now() + Double(timeoutMs) / 1000, execute: work)
          } else if summaryTimeoutMs > 0 {
            // Plain finished-job summaries stay visible until the app returns
            // to the foreground (no background timer deletes unread cards).
            let expires = Date().addingTimeInterval(Double(summaryTimeoutMs) / 1000)
            content.userInfo[Self.summaryExpiresKey] = expires.timeIntervalSince1970
          }
          request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        }
        // A newer card with the same key replaces the older one, as on Android.
        self.requestAdder(request) { error in
          DispatchQueue.main.async {
            if let error {
              result(FlutterError(code: "NOTIFICATION", message: error.localizedDescription, details: nil))
            } else { result(nil) }
          }
        }
      }
      // Match Android's setOnlyAlertOnce(true) on CHANNEL_FRIENDS: replacing an
      // already-delivered unread card from the same friend updates quietly.
      if sound && id.hasPrefix("alert.friend:") {
        self.deliveredIdsReader { delivered in
          self.centerQueue.async {
            guard self.latestSeq[id] == seq else {
              DispatchQueue.main.async { result(nil) }
              return
            }
            submit(delivered.contains(id))
          }
        }
      } else {
        submit(false)
      }
    }
  }

  // setNotificationCategories replaces the entire set, including the actions
  // on result cards delivered by a previous process.
  private func withCategories(_ post: @escaping () -> Void) {
    centerQueue.async {
      if self.categoriesLoaded { post(); return }
      self.waitingForCategories.append(post)
      guard self.waitingForCategories.count == 1 else { return }
      self.categoriesLoader { existing in
        self.centerQueue.async {
          for category in existing { self.categories[category.identifier] = category }
          self.categoriesLoaded = true
          let posts = self.waitingForCategories
          self.waitingForCategories.removeAll()
          for submit in posts { submit() }
        }
      }
    }
  }

  /// Whether a delivered notification should be cleared when the app opens.
  /// Removes expired confirmations and old plain finished-job summaries, while
  /// never clearing friend messages or alerts/summaries that still need attention.
  static func shouldDiscardOnOpen(
    id: String,
    info: [AnyHashable: Any],
    deliveredAt: Date,
    now: Date = Date()
  ) -> Bool {
    if info[keepKey] as? Bool == true { return false }
    let nowTs = now.timeIntervalSince1970
    if let expires = info["maian.expires"] as? Double {
      return expires <= nowTs
    }
    if let summaryExpires = info[summaryExpiresKey] as? Double {
      return summaryExpires <= nowTs
    }
    // Legacy plain finished-job summaries delivered before summaryExpiresKey.
    if id.hasPrefix("progress.") {
      let actionTarget = info[actionTargetKey] as? String ?? ""
      if actionTarget.isEmpty {
        return now.timeIntervalSince(deliveredAt) >= Double(summaryTimeoutMs) / 1000
      }
    }
    return false
  }

  /// Guards `discardExpired` against deleting a fresher notification posted
  /// under the same identifier while `getDeliveredNotifications` was in flight.
  static func shouldDiscardSnapshot(
    id: String,
    info: [AnyHashable: Any],
    deliveredAt: Date,
    latestSeq: Int?,
    now: Date = Date()
  ) -> Bool {
    if let latest = latestSeq, (info[seqKey] as? Int) != latest {
      return false
    }
    return shouldDiscardOnOpen(id: id, info: info, deliveredAt: deliveredAt, now: now)
  }

  public func discardExpired(now: Date = Date()) {
    let center = UNUserNotificationCenter.current()
    center.getDeliveredNotifications { notifications in
      self.centerQueue.async {
        let ids = notifications.compactMap { n -> String? in
          let id = n.request.identifier
          guard Self.shouldDiscardSnapshot(
            id: id,
            info: n.request.content.userInfo,
            deliveredAt: n.date,
            latestSeq: self.latestSeq[id],
            now: now
          ) else { return nil }
          self.expiryTimers.removeValue(forKey: id)?.cancel()
          self.latestSeq.removeValue(forKey: id)
          return id
        }
        if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
      }
    }
  }

  private func remove(_ id: String) {
    expiryTimers.removeValue(forKey: id)?.cancel()
    latestSeq.removeValue(forKey: id)
    let center = UNUserNotificationCenter.current()
    center.removePendingNotificationRequests(withIdentifiers: [id])
    center.removeDeliveredNotifications(withIdentifiers: [id])
  }

  // MARK: Taps

  /// The route a tap asks for: the button's target, else the card's own.
  static func target(action: String, info: [AnyHashable: Any], launching: Bool = false) -> String? {
    let t: String?
    if action == navigateAction {
      t = info[actionTargetKey] as? String
    } else if action == UNNotificationDefaultActionIdentifier {
      t = info[navigateKey] as? String
    } else {
      t = nil
    }
    guard let t, !t.isEmpty else { return nil }
    if let expires = info["maian.expires"] as? Double {
      // UIKit delivers the selected action after starting the app. It gives
      // no tap timestamp. Match PlaylistUndo's bounded cold-start allowance;
      // its one-use receipt still validates the playlist and song ordering.
      let restoring = launching && action == navigateAction && t.hasPrefix("playlist-undo:")
      let deadline = restoring ? expires + 30 : expires
      if deadline <= Date().timeIntervalSince1970 { return nil }
    }
    return t
  }

  func deliver(_ target: String) {
    if dartListening, let channel {
      channel.invokeMethod("notificationAction", arguments: ["job": "navigate", "action": target])
    } else {
      pending.append(target)
    }
  }

  /// A Reply typed on a friend's card (T5): straight to Dart when it
  /// listens, otherwise kept until Dart asks (`takePendingReplies`), so a
  /// reply is never lost to a cold start. The card goes once answered.
  func reply(_ response: UNTextInputNotificationResponse) {
    let n = response.notification
    let identity = n.request.content.userInfo[Self.replyKey] as? String ?? ""
    let text = response.userText.trimmingCharacters(in: .whitespacesAndNewlines)
    centerQueue.async { self.remove(n.request.identifier) }
    guard !identity.isEmpty, !text.isEmpty else { return }
    let payload = "\(identity)\n\(text)"
    if dartListening, let channel {
      channel.invokeMethod("notificationAction", arguments: ["job": "friend_reply", "action": payload])
    } else {
      let defaults = UserDefaults.standard
      defaults.set((defaults.stringArray(forKey: Self.pendingRepliesKey) ?? []) + [payload],
                   forKey: Self.pendingRepliesKey)
    }
  }

  /// A scene connection and the notification delegate can receive the same tap.
  public func receive(_ response: UNNotificationResponse, launching: Bool = false) {
    let n = response.notification
    if response.actionIdentifier == Self.replyAction, let typed = response as? UNTextInputNotificationResponse {
      let key = "\(n.request.identifier)|\(n.date.timeIntervalSince1970)|reply"
      guard !recentResponses.contains(key) else { return }
      recentResponses.append(key)
      if recentResponses.count > 32 { recentResponses.removeFirst() }
      reply(typed)
      return
    }
    guard let target = Self.target(action: response.actionIdentifier, info: n.request.content.userInfo,
                                   launching: launching || !dartListening) else { return }
    let key = "\(n.request.identifier)|\(n.date.timeIntervalSince1970)|\(response.actionIdentifier)"
    guard !recentResponses.contains(key) else { return }
    recentResponses.append(key)
    if recentResponses.count > 32 { recentResponses.removeFirst() }
    deliver(target)
  }

  public func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    DispatchQueue.main.async {
      self.receive(response)
      guard response.actionIdentifier == Self.replyAction else { completionHandler(); return }
      // A background reply: give Dart a few seconds to send it before iOS
      // suspends the app again.
      let grace = ReplyGrace()
      grace.task = UIApplication.shared.beginBackgroundTask(withName: "Send friend reply") { grace.end() }
      completionHandler()
      DispatchQueue.main.asyncAfter(deadline: .now() + 15) { grace.end() }
    }
  }

  /// Foreground presentation options: sound only when the notification carries one.
  static func presentationOptions(for content: UNNotificationContent) -> UNNotificationPresentationOptions {
    content.sound != nil ? [.banner, .list, .sound] : [.banner, .list]
  }

  /// In the app too, as Android's heads-up cards are.
  public func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    completionHandler(Self.presentationOptions(for: notification.request.content))
  }
}

/// One background-time assertion for a reply, ended once (main thread only).
private final class ReplyGrace: @unchecked Sendable {
  var task = UIBackgroundTaskIdentifier.invalid
  func end() {
    guard task != .invalid else { return }
    UIApplication.shared.endBackgroundTask(task)
    task = .invalid
  }
}
