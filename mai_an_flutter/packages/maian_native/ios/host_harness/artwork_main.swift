import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Compile beside Classes/ArtworkPhoto.swift. Only generated pixels are used.
@main enum ArtworkChecks {
  static func main() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("test.jpg")
    let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
    func bitmap(_ width: Int, _ height: Int) -> CGContext {
      CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: rgb,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    }
    func write(_ canvas: CGContext, orientation: Int) {
      let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
      CGImageDestinationAddImage(dest, canvas.makeImage()!, [
        kCGImagePropertyOrientation: orientation,
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFArtist: "Synthetic artist"],
        kCGImageDestinationLossyCompressionQuality: 1.0,
      ] as CFDictionary)
      precondition(CGImageDestinationFinalize(dest))
    }
    func square(_ limit: Int = 500, bytes: Int = 40_000) -> Data? {
      ArtworkPhoto.square(url, maxPx: limit, maxBytes: bytes)
    }
    func read(_ data: Data) -> CGImage {
      let source = CGImageSourceCreateWithData(data as CFData, nil)!
      precondition(CGImageSourceGetType(source) == UTType.jpeg.identifier as CFString)
      let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)! as NSDictionary
      precondition((props[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
      precondition(data.range(of: Data("Synthetic artist".utf8)) == nil)
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
      precondition(image.width == image.height && image.width <= 500 && data.count <= 40_000)
      return image
    }

    try Data("not an image".utf8).write(to: url)
    precondition(square() == nil)
    // The green ends must disappear. The red and blue halves must rotate or
    // mirror with EXIF, including a phone held upright (orientation 6).
    let bars = bitmap(240, 120)
    bars.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
    bars.fill(CGRect(x: 0, y: 0, width: 240, height: 120))
    bars.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    bars.fill(CGRect(x: 60, y: 0, width: 60, height: 120))
    bars.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
    bars.fill(CGRect(x: 120, y: 0, width: 60, height: 120))
    for orientation in 1...8 {
      write(bars, orientation: orientation)
      let image = read(square()!)
      precondition(image.width == 120)
      let out = bitmap(120, 120)
      out.draw(image, in: CGRect(x: 0, y: 0, width: 120, height: 120))
      let p = out.data!.assumingMemoryBound(to: UInt8.self)
      for offset in [12, 108] {
        let i = 4 * (orientation <= 4 ? 60 * 120 + offset : offset * 120 + 60)
        let red = (offset < 60) == [1, 4, 5, 6].contains(orientation)
        precondition(p[i + (red ? 0 : 2)] > 200 && p[i + 1] < 40)
      }
    }
    precondition(square(0) == nil && square(500, bytes: 1) == nil)
    precondition(read(square(60)!).width == 60)

    let large = bitmap(3000, 1600)
    write(large, orientation: 1)
    precondition(read(square(Int.max)!).width == 500)
    let noise = bitmap(500, 500)
    let pixels = noise.data!.assumingMemoryBound(to: UInt32.self)
    var seed: UInt32 = 42
    for i in 0..<250_000 {
      seed = seed &* 1664525 &+ 1013904223
      pixels[i] = (seed & 0x7f7f7f) + 0x404040
    }
    write(noise, orientation: 1)
    guard let encoded = square() else { print("No JPEG fits"); exit(1) }
    let small = read(encoded)
    precondition([400, 300, 250].contains(small.width))
    print("Passed orientation, crop, metadata, size, quality fallback and invalid input checks")
  }
}
