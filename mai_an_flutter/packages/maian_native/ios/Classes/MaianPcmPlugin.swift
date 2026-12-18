import AVFoundation
import Flutter
import Foundation
import Network
import UIKit

public final class MaianPcmPlugin: NSObject, FlutterPlugin {
  private let network = NWPathMonitor()
  private var linkChannel: FlutterMethodChannel?
  private var watchingLink = false
  private var lastPath: [String: AnyHashable]?
  private var decodeChannel: FlutterMethodChannel?
  let bonjour = BonjourBrowser()

  public static func register(with registrar: FlutterPluginRegistrar) {
    FilesFolderPlugin.register(with: registrar)
    FiniteJobs.install(on: registrar.messenger())
    let channel = FlutterMethodChannel(
      name: "com.flet.flet_audio_service/decode", binaryMessenger: registrar.messenger())
    let plugin = MaianPcmPlugin()
    registrar.addMethodCallDelegate(plugin, channel: channel)
    let app = FlutterMethodChannel(name: "mai_an/app", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(plugin, channel: app)
    plugin.decodeChannel = channel
    plugin.bonjour.channel = channel
    MaianNotifications.install()
    let link = FlutterMethodChannel(name: "mai_an/link_watch", binaryMessenger: registrar.messenger())
    plugin.linkChannel = link
    registrar.addMethodCallDelegate(plugin, channel: link)
    let haptics = FlutterMethodChannel(name: "mai_an/haptics", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(plugin, channel: haptics)
    plugin.network.pathUpdateHandler = { [weak plugin] path in
      DispatchQueue.main.async { plugin?.publishPath(path) }
    }
    plugin.network.start(queue: DispatchQueue(label: "lab.maian.path"))
  }

  deinit {
    network.cancel()
  }

  private static func describe(_ path: NWPath) -> [String: AnyHashable] {
    let available = path.status == .satisfied
    let types: [(NWInterface.InterfaceType, String)] = [(.wifi, "wifi"), (.cellular, "cell"), (.wiredEthernet, "ethernet")]
    let active = types.first { path.usesInterfaceType($0.0) }
    let iface = path.availableInterfaces.first { $0.type == active?.0 }
    return ["transport": available ? active?.1 ?? "other" : "none", "validated": available,
            "metered": path.isExpensive || path.isConstrained, "iface": iface?.name ?? ""]
  }

  private func publishPath(_ path: NWPath) {
    guard watchingLink else { return }
    let data = Self.describe(path)
    guard data != lastPath else { return }
    lastPath = data
    linkChannel?.invokeMethod("event", arguments: ["kind": "net", "data": data,
      "at": Int64(Date().timeIntervalSince1970 * 1000)])
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    if call.method == "state" {
      watchingLink = true
      let path = network.currentPath
      publishPath(path)
      result(["net": Self.describe(path), "saver": ProcessInfo.processInfo.isLowPowerModeEnabled])
      return
    }
    if call.method == "takeNotificationRoutes" { MaianNotifications.shared.channel = decodeChannel }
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
    case "sealSecret", "openSecret", "sealHousehold", "openHousehold", "sealFriend", "openFriend":
      guard let input = call.arguments as? String else {
        result(FlutterError(code: "INVALID_ARGUMENT", message: "Expected an identity string", details: nil))
        return
      }
      do {
        // Separate device-only items: the pairing identity keeps
        // iroh.identity. A household or friend handle sealed before the
        // split is still read from iroh.identity (only when the handle
        // matches what is stored there), but nothing new is written there.
        let account: String
        switch call.method {
        case "sealHousehold", "openHousehold": account = RemoteIdentityStore.householdAccount
        case "sealFriend", "openFriend": account = RemoteIdentityStore.friendAccount
        default: account = RemoteIdentityStore.pairingAccount
        }
        if call.method.hasPrefix("seal") {
          result(try RemoteIdentityStore.seal(input, account: account))
        } else if let value = try RemoteIdentityStore.open(input, account: account) {
          result(value)
        } else if account != RemoteIdentityStore.pairingAccount {
          result(try RemoteIdentityStore.open(input, account: RemoteIdentityStore.pairingAccount))
        } else {
          result(nil)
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
    case "play":
      guard let args = call.arguments as? [String: Any],
            let steps = args["steps"] as? [[Any]] else {
        result(false)
        return
      }
      let strength = max(0.0, min(1.0, (args["strength"] as? NSNumber)?.doubleValue ?? 1.0))
      Self.playHaptics(steps: steps, strength: strength)
      result(true)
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

  private static func playHaptics(steps: [[Any]], strength: Double) {
    var offsetMs = 0
    for step in steps.prefix(8) {
      guard step.count >= 3,
            let prim = step[0] as? String else { continue }
      let scale = max(0.0, min(1.0, (step[1] as? NSNumber)?.doubleValue ?? 1.0))
      let delayMs = max(0, min(500, (step[2] as? NSNumber)?.intValue ?? 0))
      offsetMs = min(1000, offsetMs + delayMs)
      let (style, weight): (UIImpactFeedbackGenerator.FeedbackStyle, Double) = {
        switch prim {
        case "low_tick": return (.soft, 0.75)
        case "tick": return (.light, 0.65)
        case "click": return (.rigid, 0.85)
        case "thud": return (.heavy, 1.0)
        case "quick_rise", "slow_rise": return (.medium, 0.8)
        case "quick_fall": return (.soft, 0.85)
        case "spin": return (.medium, 0.9)
        default: return (.light, 0.75)
        }
      }()
      let intensity = CGFloat(max(0.15, min(1.0, scale * strength * weight)))
      let fire = {
        let gen = UIImpactFeedbackGenerator(style: style)
        gen.prepare()
        gen.impactOccurred(intensity: intensity)
      }
      if offsetMs == 0 {
        DispatchQueue.main.async(execute: fire)
      } else {
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(offsetMs), execute: fire)
      }
    }
  }
}
