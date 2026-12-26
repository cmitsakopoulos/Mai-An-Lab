import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Only a new, upright JPEG crosses the channel. Never copy photo metadata.
enum ArtworkPhoto {
  static func square(_ url: URL, maxPx: Int, maxBytes: Int) -> Data? {
    guard url.isFileURL, maxPx > 0, maxBytes > 0 else { return nil }
    let limit = min(500, maxPx)
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: limit * 3,
      kCGImageSourceShouldCacheImmediately: true,
    ]
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else { return nil }

    let side = min(thumb.width, thumb.height)
    let crop = CGRect(x: (thumb.width - side) / 2, y: (thumb.height - side) / 2,
                      width: side, height: side)
    guard let center = thumb.cropping(to: crop),
          let rgb = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }

    // Same size and quality steps as Android's squarePicture. Never enlarge.
    var previous = 0
    for px in [limit, limit * 4 / 5, limit * 3 / 5, limit / 2] {
      let size = min(side, px)
      if size == previous || size == 0 { continue }
      previous = size
      guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                    bytesPerRow: 0, space: rgb,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
      else { return nil }
      context.interpolationQuality = .high
      context.draw(center, in: CGRect(x: 0, y: 0, width: size, height: size))
      guard let image = context.makeImage() else { return nil }
      for quality in [0.88, 0.80, 0.70] {
        let bytes = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
          bytes, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(
          dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        if CGImageDestinationFinalize(dest), bytes.length <= min(40_000, maxBytes) {
          return bytes as Data
        }
      }
    }
    return nil
  }
}
