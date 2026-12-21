import CryptoKit
import Foundation

// The pairing credential stays in Flutter. Each reservation gives this
// process one record key. Only ciphertext and an opaque id leave via iOS.
enum UploadSealer {
  static func stage(_ source: URL, size: Int, key: Data, to output: URL) throws {
    guard size > 0, size <= 256 << 20, key.count == 32,
          try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
          FileManager.default.createFile(atPath: output.path, contents: nil,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
    else { throw CocoaError(.fileReadCorruptFile) }
    let input = try FileHandle(forReadingFrom: source)
    defer { try? input.close() }
    let out = try FileHandle(forWritingTo: output)
    defer { try? out.close() }
    let secret = SymmetricKey(data: key)
    var remaining = size
    var index: UInt64 = 0
    while remaining > 0 {
      try autoreleasepool {
        let count = min(256 * 1024, remaining)
        guard let data = try input.read(upToCount: count), data.count == count else {
          throw CocoaError(.fileReadCorruptFile)
        }
        let nonce = Data(repeating: 0, count: 4) + withUnsafeBytes(of: index.bigEndian) { Data($0) }
        let sealed = try ChaChaPoly.seal(data, using: secret, nonce: ChaChaPoly.Nonce(data: nonce))
        try out.write(contentsOf: sealed.ciphertext)
        try out.write(contentsOf: sealed.tag)
        remaining -= count
        index += 1
      }
    }
    guard try input.read(upToCount: 1)?.isEmpty != false else {
      throw CocoaError(.fileReadCorruptFile)
    }
  }
}
