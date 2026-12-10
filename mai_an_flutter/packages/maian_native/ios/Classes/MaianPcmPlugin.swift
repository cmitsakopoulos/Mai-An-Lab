import Flutter
import Foundation
import Network
import UIKit

public final class MaianPcmPlugin: NSObject, FlutterPlugin {
  private let network = NWPathMonitor()

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.flet.flet_audio_service/decode", binaryMessenger: registrar.messenger())
    let plugin = MaianPcmPlugin()
    registrar.addMethodCallDelegate(plugin, channel: channel)
    let app = FlutterMethodChannel(name: "mai_an/app", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(plugin, channel: app)
    plugin.network.start(queue: DispatchQueue(label: "lab.maian.path"))
  }

  deinit {
    network.cancel()
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "deviceModel":
      result(UIDevice.current.model)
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
