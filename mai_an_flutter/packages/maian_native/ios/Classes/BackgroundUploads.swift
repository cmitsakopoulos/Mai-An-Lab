import Flutter
import UIKit

public final class BackgroundUploads: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  public static let shared = BackgroundUploads()
  private let identifier = (Bundle.main.bundleIdentifier ?? "maian") + ".tracks.v1"
  private let writer = DispatchQueue(label: "mai_an.stage", qos: .userInitiated)
  private var finish: (() -> Void)?
  private var callbacks = [Int: FlutterResult]()
  private var generation = ["play": 0, "save": 0]
  private lazy var session: URLSession = {
    let config = URLSessionConfiguration.background(withIdentifier: identifier)
    config.isDiscretionary = false
    config.sessionSendsLaunchEvents = true
    config.allowsCellularAccess = false
    config.allowsExpensiveNetworkAccess = false
    config.allowsConstrainedNetworkAccess = false
    config.httpMaximumConnectionsPerHost = 1
    config.timeoutIntervalForResource = 3600
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.urlCache = nil
    return URLSession(configuration: config, delegate: self, delegateQueue: .main)
  }()

  public func handleEvents(_ name: String, completion: @escaping () -> Void) -> Bool {
    guard name == identifier else { return false }
    finish = completion
    _ = session
    return true
  }

  public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
    let completion = finish
    finish = nil
    DispatchQueue.main.async { completion?() }
  }

  func install(on messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "mai_an/background_uploads", binaryMessenger: messenger)
      .setMethodCallHandler { [self] call, result in
        guard let args = call.arguments as? [String: Any],
              let kind = args["kind"] as? String, let epoch = generation[kind] else {
          result(FlutterMethodNotImplemented)
          return
        }
        if call.method == "cancel" {
          generation[kind] = epoch + 1
          session.getAllTasks { tasks in
            for task in tasks where task.taskDescription?.hasPrefix(kind + ":") == true {
              task.cancel()
            }
            DispatchQueue.main.async { result(nil) }
          }
          return
        }
        guard call.method == "send", let path = args["path"] as? String,
              let size = args["size"] as? Int, let key = args["key"] as? FlutterStandardTypedData,
              let ticket = args["id"] as? String, let receipt = args["receipt"] as? String,
              let link = args["protocol"] as? Int,
              let endpoint = args["url"] as? String, let url = URL(string: endpoint),
              url.scheme == "http", url.path == "/api/v1/background/upload" else {
          result(FlutterError(code: "arguments", message: "Invalid upload", details: nil))
          return
        }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var grant = UIBackgroundTaskIdentifier.invalid
        func end() {
          if grant != .invalid {
            UIApplication.shared.endBackgroundTask(grant)
            grant = .invalid
          }
        }
        grant = UIApplication.shared.beginBackgroundTask(withName: "Prepare song", expirationHandler: end)
        let bytes = key.data
        writer.async { [self] in
          do {
            try UploadSealer.stage(URL(fileURLWithPath: path), size: size, key: bytes, to: temp)
          } catch {
            try? FileManager.default.removeItem(at: temp)
            DispatchQueue.main.async {
              end()
              result(FlutterError(code: "stage", message: "Could not prepare song", details: nil))
            }
            return
          }
          DispatchQueue.main.async {
            defer {
              // iOS makes its own copy for background file uploads.
              try? FileManager.default.removeItem(at: temp)
              end()
            }
            guard self.generation[kind] == epoch else {
              result(FlutterError(code: "cancelled", message: "Cancelled", details: nil))
              return
            }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue(ticket, forHTTPHeaderField: "X-Maian-Ticket")
            request.setValue(String(link), forHTTPHeaderField: "X-Link-Protocol")
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            let task = self.session.uploadTask(with: request, fromFile: temp)
            task.taskDescription = kind + ":" + receipt
            self.callbacks[task.taskIdentifier] = result
            task.resume()
          }
        }
      }
  }

  public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    let result = callbacks.removeValue(forKey: task.taskIdentifier)
    guard error == nil, let response = task.response as? HTTPURLResponse,
          response.statusCode == 200,
          let receipt = response.value(forHTTPHeaderField: "X-Maian-Receipt"),
          task.taskDescription?.hasSuffix(":" + receipt) == true else {
      result?(FlutterError(code: "unconfirmed", message: "Computer did not confirm this copy", details: nil))
      return
    }
    result?(["status": "ok", "duplicate": response.value(forHTTPHeaderField: "X-Maian-Duplicate") == "true"])
  }
}
