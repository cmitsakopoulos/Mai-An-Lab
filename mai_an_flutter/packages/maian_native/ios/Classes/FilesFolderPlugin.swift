import Flutter
import UIKit
import UniformTypeIdentifiers

final class FilesFolderPlugin: NSObject, FlutterPlugin, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
  private let worker = DispatchQueue(label: "lab.maian.files.bookmarks")
  private let reads = OperationQueue()
  // Accessed on worker. ScopedFolder is also retained by each operation.
  private let bookmarks = FilesBookmarks()
  // Accessed on the main thread.
  private weak var activePicker: UIDocumentPickerViewController?
  private var pickerResult: FlutterResult?
  private var pickingDownload = false
  private var leases: [String: DispatchSemaphore] = [:]
  private var detached = false

  static func register(with registrar: FlutterPluginRegistrar) {
    let plugin = FilesFolderPlugin()
    let channel = FlutterMethodChannel(name: "mai_an/files_folders", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(plugin, channel: channel)
    registrar.publish(plugin)
  }

  func detachFromEngine(for registrar: FlutterPluginRegistrar) {
    detached = true
    leases.values.forEach { $0.signal() }
    leases.removeAll()
    pickerResult = nil
    worker.async { _ = self.bookmarks.restore([], startup: false) }
  }

  private var failure: FlutterError {
    FlutterError(code: "FOLDER_ACCESS", message: "The Files folder is unavailable.", details: nil)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "pick":
      guard pickerResult == nil,
            let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
              .first(where: { $0.activationState == .foregroundActive }),
            var presenter = scene.keyWindow?.rootViewController else { result(failure); return }
      while let next = presenter.presentedViewController { presenter = next }
      guard !presenter.isBeingDismissed, presenter.viewIfLoaded?.window != nil else { result(failure); return }
      let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
      picker.delegate = self
      activePicker = picker
      pickerResult = result
      pickingDownload = call.arguments as? Bool == true
      presenter.present(picker, animated: true)
      picker.presentationController?.delegate = self
    case "endRead":
      if let id = call.arguments as? String { leases.removeValue(forKey: id)?.signal() }
      result(nil)
    case "restore", "list", "beginRead", "publish":
      worker.async {
        do {
          if call.method == "restore" {
            let roots = self.bookmarks.restore(args["ids"] as? [String] ?? [], startup: args["startup"] as? Bool == true)
            DispatchQueue.main.async { result(roots) }
            return
          }
          guard let id = args["id"] as? String, let folder = self.bookmarks.active[id] else { throw FolderError.inaccessible }
          switch call.method {
          case "beginRead":
            let paths = args["paths"] as? [String] ?? []
            let intents = try folder.readIntents(paths)
            NSFileCoordinator().coordinate(with: intents, queue: self.reads) { error in
              guard error == nil, intents.map({ $0.url.standardizedFileURL.path }) == paths else {
                DispatchQueue.main.async { result(self.failure) }
                return
              }
              let done = DispatchSemaphore(value: 0)
              DispatchQueue.main.async {
                guard !self.detached else { done.signal(); return }
                let lease = UUID().uuidString
                self.leases[lease] = done
                result(lease)
              }
              withExtendedLifetime(folder) { done.wait() }
            }
          case "list":
            let extensions = Set(args["extensions"] as? [String] ?? [])
            self.perform(result) { try folder.audioFiles(extensions: extensions) }
          default:
            guard let source = args["source"] as? String, let parts = args["components"] as? [String] else {
              throw FolderError.inaccessible
            }
            let local = URL(fileURLWithPath: source).resolvingSymlinksInPath()
            guard local.path.hasPrefix(URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path + "/")
            else { throw FolderError.inaccessible }
            self.perform(result) { try folder.publish(source: local, components: parts) }
          }
        } catch { DispatchQueue.main.async { result(self.failure) } }
      }
    default: result(FlutterMethodNotImplemented)
    }
  }

  private func perform(_ result: @escaping FlutterResult, _ work: @escaping () throws -> Any) {
    DispatchQueue.global(qos: .utility).async {
      do {
        let value = try work()
        DispatchQueue.main.async { result(value) }
      } catch { DispatchQueue.main.async { result(self.failure) } }
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { cancelPicker(controller) }
  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    cancelPicker(presentationController.presentedViewController)
  }

  private func cancelPicker(_ controller: UIViewController) {
    guard controller === activePicker else { return }
    let result = pickerResult
    pickerResult = nil
    activePicker = nil
    result?(nil)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard controller === activePicker, let result = pickerResult else { return }
    pickerResult = nil
    activePicker = nil
    guard let url = urls.first else { result(nil); return }
    let download = pickingDownload
    worker.async {
      do {
        let docs = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                appropriateFor: nil, create: false).resolvingSymlinksInPath()
        let local = url.resolvingSymlinksInPath()
        if local.path == docs.path || local.path.hasPrefix(docs.path + "/") {
          DispatchQueue.main.async { result(local.path) }
          return
        }
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path
        guard local.path != home, !local.path.hasPrefix(home + "/") else { throw FolderError.inaccessible }
        let id = try self.bookmarks.remember(url, writable: download)
        DispatchQueue.main.async { result(id) }
      } catch { DispatchQueue.main.async { result(self.failure) } }
    }
  }
}
