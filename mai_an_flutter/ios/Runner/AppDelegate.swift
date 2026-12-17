import Flutter
import UIKit
import CryptoKit
import Security

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    FlutterMethodChannel(
      name: "mai_an/app", binaryMessenger: engineBridge.applicationRegistrar.messenger()
    ).setMethodCallHandler { call, result in
      switch (call.method, call.arguments as? String) {
      // The household and friend slots seal the same way here: each value
      // is its own ciphertext under one device-only key.
      case ("sealSecret", .some(let plain)), ("sealHousehold", .some(let plain)),
           ("sealFriend", .some(let plain)):
        do {
          let key = try MobileVault.key(create: true)
          let box = try AES.GCM.seal(Data(plain.utf8), using: key)
          result(box.combined?.base64EncodedString())
        } catch {
          result(FlutterError(code: "keychain", message: "Could not seal secret", details: nil))
        }
      case ("openSecret", .some(let sealed)), ("openHousehold", .some(let sealed)),
           ("openFriend", .some(let sealed)):
        let clear = try? MobileVault.open(sealed)
        result(clear)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}

private enum MobileVault {
  static let query: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "mai_an.mobile_vault",
    kSecAttrAccount as String: "seal-key"
  ]

  enum VaultError: Error {
    case unavailable
  }

  static func key(create: Bool) throws -> SymmetricKey {
    var lookup = query
    lookup[kSecReturnData as String] = true
    var found: CFTypeRef?
    let status = SecItemCopyMatching(lookup as CFDictionary, &found)
    if status == errSecSuccess, let bytes = found as? Data {
      return SymmetricKey(data: bytes)
    }
    guard status == errSecItemNotFound, create else { throw VaultError.unavailable }
    let key = SymmetricKey(size: .bits256)
    var insertion = query
    insertion[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
    insertion[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    guard SecItemAdd(insertion as CFDictionary, nil) == errSecSuccess else {
      throw VaultError.unavailable
    }
    return key
  }

  static func open(_ text: String) throws -> String? {
    guard let combined = Data(base64Encoded: text) else { return nil }
    let box = try AES.GCM.SealedBox(combined: combined)
    let data = try AES.GCM.open(box, using: key(create: false))
    return String(data: data, encoding: .utf8)
  }
}
