import Flutter
import UIKit

/// The share sheet for a file the app wrote (an exported playlist): AirDrop,
/// Messages, Save to Files and so on. Answers true once the sheet closes
/// after a share, false when it was dismissed or could not open.
enum FileShare {
  @MainActor
  static func share(path: String, _ done: @escaping (Bool) -> Void) {
    guard FileManager.default.fileExists(atPath: path), let top = topController() else {
      done(false)
      return
    }
    let sheet = UIActivityViewController(
      activityItems: [URL(fileURLWithPath: path)], applicationActivities: nil)
    sheet.completionWithItemsHandler = { _, completed, _, _ in done(completed) }
    // iPad: a popover from the middle of the screen.
    if let pop = sheet.popoverPresentationController {
      pop.sourceView = top.view
      pop.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
      pop.permittedArrowDirections = []
    }
    top.present(sheet, animated: true)
  }

  /// The share sheet for plain text (a friend invite, a link). Like
  /// Android's chooser, answers true as soon as the sheet is up, so the
  /// caller doesn't also copy the text; false when it could not open.
  @MainActor
  static func share(text: String, _ done: @escaping (Bool) -> Void) {
    guard !text.isEmpty, let top = topController() else {
      done(false)
      return
    }
    let sheet = UIActivityViewController(activityItems: [text], applicationActivities: nil)
    if let pop = sheet.popoverPresentationController {
      pop.sourceView = top.view
      pop.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
      pop.permittedArrowDirections = []
    }
    top.present(sheet, animated: true) { done(true) }
  }

  /// The name Files gives the app's folder.
  static func appName() -> String {
    let info = Bundle.main.infoDictionary ?? [:]
    return (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? "Mai An"
  }

  @MainActor
  static func topController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let window = scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.first?.windows.first
    var top = window?.rootViewController
    while let presented = top?.presentedViewController { top = presented }
    return top
  }
}
