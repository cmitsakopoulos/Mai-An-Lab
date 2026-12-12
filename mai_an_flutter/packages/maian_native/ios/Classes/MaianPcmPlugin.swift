import AVFoundation
import Flutter
import Foundation
import Network
import UIKit

public final class MaianPcmPlugin: NSObject, FlutterPlugin {
  private let network = NWPathMonitor()
  let bonjour = BonjourBrowser()

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.flet.flet_audio_service/decode", binaryMessenger: registrar.messenger())
    let plugin = MaianPcmPlugin()
    registrar.addMethodCallDelegate(plugin, channel: channel)
    let app = FlutterMethodChannel(name: "mai_an/app", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(plugin, channel: app)
    MaianNotifications.shared.channel = channel
    plugin.bonjour.channel = channel
    MaianNotifications.install()
    plugin.network.start(queue: DispatchQueue(label: "lab.maian.path"))
  }

  deinit {
    network.cancel()
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    if MaianNotifications.shared.handle(call, result: result) { return }
    switch call.method {
    case "availableDownloadBytes", "shareSavedDownload", "isPlayableDownload":
      guard let path = call.arguments as? String else {
        result(FlutterError(code: "PATH", message: "Expected a saved file path.", details: nil))
        return
      }
      let url = URL(fileURLWithPath: path).standardizedFileURL
      if call.method == "isPlayableDownload" {
        Task { @MainActor in
          do {
            let asset = AVURLAsset(url: url)
            let playable = try await asset.load(.isPlayable)
            let audio = try await asset.loadTracks(withMediaType: .audio)
            let video = try await asset.loadTracks(withMediaType: .video)
            result(playable && !audio.isEmpty && video.isEmpty)
          } catch {
            result(false)
          }
        }
        return
      }
      if call.method == "availableDownloadBytes" {
        do {
          let capacity = try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
          result(capacity.volumeAvailableCapacityForImportantUsage)
        } catch {
          result(nil) // Writes still report the actual filesystem error.
        }
        return
      }
      guard FileManager.default.isReadableFile(atPath: url.path),
            let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
              .first(where: { $0.activationState == .foregroundActive }),
            var presenter = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else {
        result(FlutterError(code: "SHARE", message: "Open the app to share this saved file.", details: nil))
        return
      }
      while let next = presenter.presentedViewController { presenter = next }
      let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
      sheet.popoverPresentationController?.sourceView = presenter.view
      sheet.popoverPresentationController?.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
      presenter.present(sheet, animated: true) { result(nil) }
      return
    case "resolveArtwork":
      guard let args = call.arguments as? [String: Any] else {
        result(nil)
        return
      }
      let path = args["path"] as? String ?? ""
      let sidecar = args["sidecar"] as? String
      let key = args["key"] as? String ?? path
      Task.detached(priority: .utility) {
        let out = await ArtworkResolver.resolve(path: path, sidecar: sidecar, key: key)
        await MainActor.run { result(out) }
      }
      return
    case "bonjourStart":
      bonjour.start()
      result(nil)
      return
    case "bonjourStop":
      bonjour.stop()
      result(nil)
      return
    case "permissionStatuses":
      PermissionStatus.read { result($0) }
      return
    case "requestPermission":
      PermissionStatus.request(call.arguments as? String ?? "") { result($0) }
      return
    case "shareFile":
      let path = call.arguments as? String ?? ""
      Task { @MainActor in FileShare.share(path: path) { result($0) } }
      return
    case "appName":
      result(FileShare.appName())
      return
    case "deviceModel":
      result(DeviceHealth.modelName())
      return
    case "deviceHealth":
      Task { @MainActor in result(DeviceHealth.read()) }
      return
    case "sealSecret", "openSecret":
      guard let input = call.arguments as? String else {
        result(FlutterError(code: "INVALID_ARGUMENT", message: "Expected an identity string", details: nil))
        return
      }
      do {
        if call.method == "sealSecret" {
          result(try RemoteIdentityStore.seal(input))
        } else {
          result(try RemoteIdentityStore.open(input))
        }
      } catch {
        result(FlutterError(code: "KEYCHAIN", message: error.localizedDescription, details: nil))
      }
      return
    case "directSoulseekAccountRead", "directSoulseekAccountSave", "directSoulseekAccountForget":
      let args = call.arguments as? [String: Any] ?? [:]
      let account = args["fixture"] as? Bool == true ? "soulseek.simulator.fixture" : "soulseek.public.iphone.v1"
      do {
        switch call.method {
        case "directSoulseekAccountRead":
          guard let data = try RemoteIdentityStore.read(account) else { result(nil); return }
          result(try JSONDecoder().decode([String: String].self, from: data))
        case "directSoulseekAccountForget":
          try RemoteIdentityStore.forget(account)
          result(nil)
        default:
          guard let user = args["username"] as? String, !user.isEmpty,
                let pass = args["password"] as? String, !pass.isEmpty else {
            result(FlutterError(code: "ACCOUNT", message: "Enter your Soulseek username and password.", details: nil))
            return
          }
          let data = try JSONEncoder().encode(["username": user, "password": pass])
          _ = try RemoteIdentityStore.seal(String(decoding: data, as: UTF8.self), account: account)
          result(nil)
        }
      } catch {
        result(FlutterError(code: "KEYCHAIN", message: "Unlock this iPhone and try accessing the saved Soulseek account again.", details: nil))
      }
      return
    case "previewPairingRead", "previewPairingSave", "previewPairingForget":
      guard let args = call.arguments as? [String: Any], let mac = args["mac"] as? String,
            mac.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else {
        result(FlutterError(code: "INVALID_ARGUMENT", message: "Expected a Mac fingerprint", details: nil))
        return
      }
      let account = "soulseek-preview." + mac
      do {
        switch call.method {
        case "previewPairingRead":
          let data = try RemoteIdentityStore.read(account)
          result(data.flatMap { String(data: $0, encoding: .utf8) })
        case "previewPairingForget":
          try RemoteIdentityStore.forget(account)
          result(nil)
        default:
          guard let token = args["key"] as? String, !token.isEmpty else {
            result(FlutterError(code: "INVALID_ARGUMENT", message: "Expected a device key", details: nil))
            return
          }
          _ = try RemoteIdentityStore.seal(token, account: account)
          result(nil)
        }
      } catch {
        result(FlutterError(code: "KEYCHAIN", message: "Saved pairing is unavailable", details: nil))
      }
      return
    case "activeNetworkMetered":
      let path = network.currentPath
      result(path.status != .satisfied || path.isExpensive || path.isConstrained)
      return
    default:
      break
    }
    guard call.method == "decodePcm" else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard let args = call.arguments as? [String: Any], let path = args["path"] as? String else {
      result(FlutterError(code: "INVALID_PATH", message: "Expected a local audio file", details: nil))
      return
    }
    DispatchQueue.global(qos: .utility).async {
      do {
        let output = try PcmDecoder.decode(URL(fileURLWithPath: path))
        DispatchQueue.main.async {
          result(["output_path": output.path, "sample_rate": PcmDecoder.sampleRate])
        }
      } catch {
        DispatchQueue.main.async {
          result(FlutterError(code: "DECODE_FAILED", message: error.localizedDescription, details: nil))
        }
      }
    }
  }
}
