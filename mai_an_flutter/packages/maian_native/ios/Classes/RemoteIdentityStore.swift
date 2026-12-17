import CryptoKit
import Foundation
import Security

/// Prefs carry a fingerprint. The corresponding iroh secret stays in this
/// installation's device-only Keychain item and is excluded from state ZIPs.
enum RemoteIdentityStore {
  private static func item(_ account: String) -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword,
     kSecAttrService as String: "lab.maian.companion",
     kSecAttrAccount as String: account]
  }

  private static func reference(_ data: Data) -> String {
    "keychain-v1:" + Data(SHA256.hash(data: data)).base64EncodedString()
  }

  static func seal(_ secret: String, account: String = "iroh.identity") throws -> String {
    let item = item(account)
    let data = Data(secret.utf8)
    let attributes: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    var status = SecItemAdd(item.merging(attributes) { _, value in value } as CFDictionary, nil)
    if status == errSecDuplicateItem {
      status = SecItemUpdate(item as CFDictionary, attributes as CFDictionary)
    }
    guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    return reference(data)
  }

  static func open(_ handle: String, account: String = "iroh.identity") throws -> String? {
    guard handle.hasPrefix("keychain-v1:") else { return nil }
    guard let data = try read(account), reference(data) == handle else { return nil }
    return String(data: data, encoding: .utf8)
  }

  static func read(_ account: String) throws -> Data? {
    var query = item(account)
    query[kSecReturnData as String] = true
    var value: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &value)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    return value as? Data
  }

  static func forget(_ account: String) throws {
    let status = SecItemDelete(item(account) as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
  }
}
