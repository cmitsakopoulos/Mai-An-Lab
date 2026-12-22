// Host-only stand-ins for the few Flutter and UIKit names
// TranscodeBridge.swift uses, so the real bridge source compiles and runs
// on a Mac against AudioToolbox (the same codec stack as iOS). Not part of
// the pod (its podspec takes Classes/*.swift only).
import Foundation

public typealias FlutterResult = (Any?) -> Void
public let FlutterMethodNotImplemented = NSObject()

public protocol FlutterBinaryMessenger: AnyObject {}

public protocol FlutterPluginRegistrar: AnyObject {
  func messenger() -> FlutterBinaryMessenger
}

public protocol FlutterPlugin: NSObjectProtocol {
  static func register(with registrar: FlutterPluginRegistrar)
}

public final class FlutterMethodCall: NSObject {
  public let method: String
  public let arguments: Any?
  public init(methodName: String, arguments: Any?) {
    self.method = methodName
    self.arguments = arguments
  }
}

/// Records what the bridge sends back to Dart (progress, pauseState).
public final class HarnessMessenger: FlutterBinaryMessenger {
  public var onInvoke: ((String, Any?) -> Void)?
  public init() {}
}

public final class FlutterMethodChannel: NSObject {
  let name: String
  weak var messenger: FlutterBinaryMessenger?
  public init(name: String, binaryMessenger: FlutterBinaryMessenger) {
    self.name = name
    self.messenger = binaryMessenger
  }
  public func setMethodCallHandler(
    _ handler: ((FlutterMethodCall, @escaping FlutterResult) -> Void)?
  ) {}
  public func invokeMethod(_ method: String, arguments: Any?) {
    (messenger as? HarnessMessenger)?.onInvoke?(method, arguments)
  }
}

/// macOS has no UIDevice: an unplugged device whose level is unknown, as
/// the iOS Simulator reports (-1).
public final class UIDevice {
  public enum BatteryState { case unknown, unplugged, charging, full }
  public static let current = UIDevice()
  public static let batteryLevelDidChangeNotification =
    Notification.Name("HarnessBatteryLevelDidChange")
  public static let batteryStateDidChangeNotification =
    Notification.Name("HarnessBatteryStateDidChange")
  public var isBatteryMonitoringEnabled = false
  public var batteryLevel: Float = -1
  public var batteryState: BatteryState = .unknown
}
