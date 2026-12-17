import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The iOS side of `resolveArtwork` (FletAudioServicePlugin.kt on Android):
/// the cover embedded in the audio file, else the folder's cover file,
/// scaled to at most 512 px and cached as a JPEG under Caches/np_art, one
/// file per album key. Returns nil when there is no artwork.
enum ArtworkResolver {
  static let maxPixels = 512

  static func cacheDirectory() -> URL {
    let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    return caches.appendingPathComponent("np_art", isDirectory: true)
  }

  static func resolve(path: String, sidecar: String?, key: String) async -> String? {
    let dir = cacheDirectory()
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let out = dir.appendingPathComponent(sha1(key) + ".jpg")
    let isLocal = !path.isEmpty && !path.hasPrefix("http")

    // The key is album-level and the cache persists, so an art or tag edit
    // must invalidate it: reuse only while neither the audio file nor the
    // sidecar is newer than the cached file (as on Android).
    if let cached = modified(out.path), size(out.path) > 0 {
      let audio = isLocal ? modified(path) ?? .distantPast : .distantPast
      let side = sidecar.flatMap { modified($0) } ?? .distantPast
      if max(audio, side) <= cached { return out.path }
    }

    var image: CGImage?
    if isLocal, let bytes = await embeddedPicture(path) {
      image = scaled(CGImageSourceCreateWithData(bytes as CFData, nil))
    }
    if image == nil, let sidecar, !sidecar.isEmpty {
      image = scaled(CGImageSourceCreateWithURL(URL(fileURLWithPath: sidecar) as CFURL, nil))
    }
    guard let image else { return nil }
    let tmp = dir.appendingPathComponent(out.lastPathComponent + ".tmp")
    guard let dest = CGImageDestinationCreateWithURL(
      tmp as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(
      dest, image, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { return nil }
    do {
      try? FileManager.default.removeItem(at: out)
      try FileManager.default.moveItem(at: tmp, to: out)
      return out.path
    } catch {
      try? FileManager.default.removeItem(at: tmp)
      return nil
    }
  }

  /// The file's embedded cover: FLAC picture blocks read directly, other
  /// formats (ID3 APIC, MP4 covr) through AVFoundation's metadata.
  static func embeddedPicture(_ path: String) async -> Data? {
    if let flac = flacPicture(path) { return flac }
    let asset = AVURLAsset(url: URL(fileURLWithPath: path))
    guard let items = try? await asset.load(.commonMetadata) else { return nil }
    for item in AVMetadataItem.metadataItems(
      from: items, filteredByIdentifier: .commonIdentifierArtwork)
    {
      if let data = try? await item.load(.dataValue), !data.isEmpty { return data }
    }
    return nil
  }

  /// The front cover (picture type 3), else the first picture, from a FLAC
  /// file's METADATA_BLOCK_PICTURE blocks. Reads only the metadata blocks.
  static func flacPicture(_ path: String) -> Data? {
    guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? fh.close() }
    func read(_ n: Int) -> Data? {
      guard let d = try? fh.read(upToCount: n), d.count == n else { return nil }
      return d
    }
    guard var magic = read(4) else { return nil }
    // A leading ID3v2 tag (some taggers write one): skip it.
    if magic.prefix(3) == Data("ID3".utf8), let rest = read(6) {
      let header = magic + rest
      let s = header[6...9].reduce(0) { ($0 << 7) | Int($1 & 0x7f) }
      let footer = header[5] & 0x10 != 0 ? 10 : 0
      try? fh.seek(toOffset: UInt64(10 + s + footer))
      guard let m = read(4) else { return nil }
      magic = m
    }
    guard magic == Data("fLaC".utf8) else { return nil }
    var fallback: Data?
    while let header = read(4) {
      let last = header[0] & 0x80 != 0
      let type = header[0] & 0x7f
      let length = Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
      if type == 6 {
        guard let block = read(length) else { break }
        if let (kind, data) = parsePicture(block) {
          if kind == 3 { return data }
          if fallback == nil { fallback = data }
        }
      } else {
        guard let offset = try? fh.offset() else { break }
        try? fh.seek(toOffset: offset + UInt64(length))
      }
      if last { break }
    }
    return fallback
  }

  /// One METADATA_BLOCK_PICTURE body: (picture type, image bytes).
  static func parsePicture(_ b: Data) -> (UInt32, Data)? {
    let bytes = [UInt8](b)
    var i = 0
    func u32() -> UInt32? {
      guard i + 4 <= bytes.count else { return nil }
      defer { i += 4 }
      return bytes[i..<i + 4].reduce(0) { ($0 << 8) | UInt32($1) }
    }
    guard let kind = u32(), let mime = u32() else { return nil }
    i += Int(mime)
    guard let desc = u32() else { return nil }
    i += Int(desc) + 16  // width, height, depth, colours
    guard let length = u32(), length > 0, i + Int(length) <= bytes.count else { return nil }
    return (kind, Data(bytes[i..<i + Int(length)]))
  }

  private static func scaled(_ source: CGImageSource?) -> CGImage? {
    guard let source else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixels,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
  }

  private static func modified(_ path: String) -> Date? {
    (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
  }

  private static func size(_ path: String) -> Int {
    ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.intValue ?? 0
  }

  private static func sha1(_ s: String) -> String {
    Insecure.SHA1.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
  }
}
