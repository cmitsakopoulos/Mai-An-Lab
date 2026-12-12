import Flutter
import Foundation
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

  /// Set once the plugin registers; taps go through it once Dart listens.
  weak var channel: FlutterMethodChannel?
  private var dartListening = false
  private var pending: String?
  private var categories: [String: UNNotificationCategory] = [:]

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
        sound: true)
      result(nil)
    case "showProgressNotification":
      let id = Self.progressId(args["job"] as? String ?? "")
      let body = args["content"] as? String ?? ""
      if args["done"] as? Bool == true {
        if body.isEmpty {
          remove(id)
        } else {
          // A tap opens the job's screen; the button its own target.
          post(
            id: id, title: args["title"] as? String ?? "", body: body,
            navigate: Self.defaultTarget(job: args["job"] as? String ?? ""),
            actionLabel: args["actionLabel"] as? String ?? "",
            actionTarget: args["actionTarget"] as? String ?? "", sound: false)
        }
      }
      result(nil)
    case "cancelAlertNotification":
      remove(Self.alertId(args["key"] as? String ?? ""))
      result(nil)
    case "notificationListen":
      dartListening = true
      result(nil)
    case "takePendingNavigate":
      let p = pending
      pending = nil
      result(p)
    case "notificationPermission":
      Self.status { result($0) }
    case "requestNotificationPermission":
      UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
        Self.status { s in DispatchQueue.main.async { result(s) } }
      }
    default:
      return false
    }
    return true
  }

  static func alertId(_ key: String) -> String { "alert.\(key)" }
  static func progressId(_ job: String) -> String { "progress.\(job)" }

  /// The screen a job's card opens: ProgressNotifications.kt `navigateTargetFor`.
  static func defaultTarget(job: String) -> String {
    switch job {
    case "download": return "downloads"
    case "sync": return "sync"
    case "dsp": return "audio"
    case "metadata": return "workbench"
    default: return "home"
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
      done(out)
    }
  }

  // MARK: Posting

  /// The request for one card: [navigate] on a tap, plus one button that
  /// opens [actionTarget] when [actionLabel] is set (Android's Retry).
  static func request(
    id: String, title: String, body: String, navigate: String,
    actionLabel: String, actionTarget: String, sound: Bool
  ) -> (UNNotificationRequest, UNNotificationCategory?) {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    if sound { content.sound = .default }
    content.threadIdentifier = id
    content.userInfo = [navigateKey: navigate, actionTargetKey: actionTarget]
    var category: UNNotificationCategory?
    if !actionLabel.isEmpty && !actionTarget.isEmpty {
      let cid = "maian.action.\(actionLabel)"
      content.categoryIdentifier = cid
      category = UNNotificationCategory(
        identifier: cid,
        actions: [UNNotificationAction(identifier: navigateAction, title: actionLabel, options: [.foreground])],
        intentIdentifiers: [])
    }
    return (UNNotificationRequest(identifier: id, content: content, trigger: nil), category)
  }

  private func post(
    id: String, title: String, body: String, navigate: String,
    actionLabel: String, actionTarget: String, sound: Bool
  ) {
    let (req, category) = Self.request(
      id: id, title: title, body: body, navigate: navigate,
      actionLabel: actionLabel, actionTarget: actionTarget, sound: sound)
    let center = UNUserNotificationCenter.current()
    if let c = category, categories[c.identifier] == nil {
      categories[c.identifier] = c
      center.setNotificationCategories(Set(categories.values))
    }
    // A newer card with the same key replaces the older one, as on Android.
    center.removeDeliveredNotifications(withIdentifiers: [id])
    center.add(req) { error in
      if let error { NSLog("Mai An notification \(id) failed: \(error.localizedDescription)") }
    }
  }

  private func remove(_ id: String) {
    let center = UNUserNotificationCenter.current()
    center.removePendingNotificationRequests(withIdentifiers: [id])
    center.removeDeliveredNotifications(withIdentifiers: [id])
  }

  // MARK: Taps

  /// The route a tap asks for: the button's target, else the card's own.
  static func target(of response: UNNotificationResponse) -> String? {
    let info = response.notification.request.content.userInfo
    let t: String?
    if response.actionIdentifier == navigateAction {
      t = info[actionTargetKey] as? String
    } else if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
      t = info[navigateKey] as? String
    } else {
      t = nil
    }
    guard let t, !t.isEmpty else { return nil }
    return t
  }

  func deliver(_ target: String) {
    if dartListening, let channel {
      channel.invokeMethod("notificationAction", arguments: ["job": "navigate", "action": target])
    } else {
      pending = target
    }
  }

  public func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    if let t = Self.target(of: response) {
      DispatchQueue.main.async { self.deliver(t) }
    }
    completionHandler()
  }

  /// In the app too, as Android's heads-up cards are.
  public func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    completionHandler([.banner, .list, .sound])
  }
}
