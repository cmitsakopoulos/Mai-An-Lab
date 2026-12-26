import Flutter
import PhotosUI
import UniformTypeIdentifiers

/// One request per Edit tap. The plugin keeps it until dismissal or encoding
/// finishes. A late provider callback can only answer its own request.
final class ArtworkPicker: NSObject, PHPickerViewControllerDelegate, UIAdaptivePresentationControllerDelegate {
  private weak var picker: PHPickerViewController?
  private var reply: FlutterResult?
  private var loading: Progress?
  let requestId: Int?
  var isLoading: Bool { loading != nil }
  private let maxPx: Int
  private let maxBytes: Int

  init(arguments: Any?, reply: @escaping FlutterResult) {
    self.reply = reply
    let args = arguments as? [String: Any]
    requestId = args?["requestId"] as? Int
    maxPx = args?["maxPx"] as? Int ?? 500
    maxBytes = args?["maxBytes"] as? Int ?? 40_000
  }

  deinit {
    loading?.cancel()
    if let picker {
      DispatchQueue.main.async { picker.dismiss(animated: false) }
    }
  }

  func present(from presenter: UIViewController?) {
    let unavailable = FlutterError(code: "no_picker", message: "Couldn’t open Photos.", details: nil)
    guard let presenter, let scene = presenter.viewIfLoaded?.window?.windowScene,
          scene.activationState == .foregroundActive, presenter.presentedViewController == nil,
          !presenter.isBeingDismissed, !presenter.isBeingPresented else {
      finish(unavailable)
      return
    }
    // Use the system picker alone, without a PHPhotoLibrary or asset identifiers.
    var config = PHPickerConfiguration()
    config.filter = .images
    config.selectionLimit = 1
    let sheet = PHPickerViewController(configuration: config)
    sheet.delegate = self
    picker = sheet
    NotificationCenter.default.addObserver(
      self, selector: #selector(cancel), name: UIScene.didDisconnectNotification, object: scene)
    // PhotosUI can attach after present returns. Keep the request alive
    // through the transition and check attachment only once UIKit finishes.
    presenter.present(sheet, animated: true) { [weak self, weak sheet] in
      guard let self, let sheet, sheet === self.picker else { return }
      guard sheet.presentingViewController != nil else {
        self.finish(unavailable)
        return
      }
      sheet.presentationController?.delegate = self
    }
    sheet.presentationController?.delegate = self
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    if presentationController.presentedViewController === picker { finish(nil) }
  }

  @objc func cancel() {
    picker?.dismiss(animated: false)
    finish(nil)
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    guard picker === self.picker else { return }
    self.picker = nil
    picker.dismiss(animated: true)
    selected(results.first?.itemProvider)
  }

  func selected(_ provider: NSItemProvider?) {
    guard reply != nil, loading == nil else { return }
    guard let provider else {
      finish(nil)
      return
    }
    // The temporary file is valid only inside the provider's background
    // callback. Downsample it there, without copying the original into the app.
    loading = provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) {
      [weak self, maxPx, maxBytes] url, error in
      let bytes = error == nil ? url.flatMap {
        ArtworkPhoto.square($0, maxPx: maxPx, maxBytes: maxBytes)
      } : nil
      DispatchQueue.main.async {
        self?.loaded(bytes)
      }
    }
    // An unresponsive cloud provider must not keep Edit busy indefinitely.
    DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in self?.providerTimedOut() }
  }

  func providerTimedOut() {
    if isLoading { loaded(nil) }
  }

  private func loaded(_ data: Data?) {
    if let data {
      finish(FlutterStandardTypedData(bytes: data))
    } else {
      finish(FlutterError(code: "unreadable", message: "This picture can’t be read.", details: nil))
    }
  }

  private func finish(_ value: Any?) {
    guard let reply else { return }
    self.reply = nil
    picker = nil
    NotificationCenter.default.removeObserver(self)
    loading?.cancel()
    loading = nil
    reply(value)
  }
}
