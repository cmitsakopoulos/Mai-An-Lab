import XCTest

final class ArtworkUITests: XCTestCase {
  private enum Color: String { case magenta, cyan }

  // PhotosUI's grid isn't always in the accessibility tree. Only tap a
  // generated tile. In Edit, check the cover itself, away from the swatches.
  @MainActor private func fixture(_ color: Color, cover: CGVector? = nil) -> CGVector? {
    guard let screen = XCUIScreen.main.screenshot().image.cgImage else { return nil }
    let width = 180, height = 360
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.draw(screen, in: CGRect(x: 0, y: 0, width: width, height: height))
    let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
    func matches(_ x: Int, _ y: Int) -> Bool {
      guard (0..<width).contains(x), (0..<height).contains(y) else { return false }
      let i = (width * y + x) * 4
      guard pixels[i + 2] > 210 else { return false }
      switch color {
      case .magenta: return pixels[i] > 210 && pixels[i + 1] < 45
      case .cyan: return pixels[i] < 45 && pixels[i + 1] > 210
      }
    }
    func patch(_ x: Int, _ y: Int) -> Bool {
      [-12, 0, 12].allSatisfy { dx in
        [-12, 0, 12].allSatisfy { dy in matches(x + dx, y + dy) }
      }
    }
    if let cover {
      let x = Int(cover.dx * CGFloat(width)), y = Int(cover.dy * CGFloat(height))
      return patch(x, y) ? cover : nil
    }
    for y in stride(from: 65, through: 310, by: 4) {
      for x in stride(from: 15, through: 165, by: 4) where patch(x, y) {
        return CGVector(dx: CGFloat(x) / CGFloat(width), dy: CGFloat(y) / CGFloat(height))
      }
    }
    return nil
  }

  @MainActor func testPhotos() throws {
    continueAfterFailure = false
    let app = XCUIApplication(bundleIdentifier: "com.mitsakopoulos.maianlab.soulseekpreview")
    app.launchArguments = ["--disable-vm-service-publication"]
    let cancel = app.buttons["Cancel"].firstMatch
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 30), app.debugDescription)
      XCTAssertTrue(button.isEnabled, app.debugDescription)
      button.tap()
    }
    func openPicker() {
      tap("Pick a photo")
      XCTAssertTrue(cancel.waitForExistence(timeout: 30), app.debugDescription)
      XCTAssertFalse(app.staticTexts["Couldn’t open Photos."].exists)
    }
    func waitForPixels(_ color: Color, cover: CGVector? = nil) {
      let condition = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
        MainActor.assumeIsolated { self.fixture(color, cover: cover) != nil }
      }, object: nil)
      wait(for: [condition], timeout: 45)
    }
    func preview(_ color: Color, _ phase: String) {
      XCTAssertTrue(cancel.waitForNonExistence(timeout: 30))
      let remove = app.buttons["Take the cover off"].firstMatch
      XCTAssertTrue(remove.waitForExistence(timeout: 30), app.debugDescription)
      // The 112 pt cover at 18 pt inset is centered beside the two actions.
      let pick = app.buttons["Pick a photo"].firstMatch
      let center = CGVector(dx: 74 / app.frame.width,
                            dy: (pick.frame.midY + remove.frame.midY) / (2 * app.frame.height))
      waitForPixels(color, cover: center)
      let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      attachment.name = "\(color.rawValue) \(phase)"
      attachment.lifetime = .keepAlways
      self.add(attachment)
      print("Verified \(color.rawValue) cover pixels at \(phase)")
    }
    app.launch()
    tap("Edit fixture")
    for color in [Color.magenta, .cyan] {
      openPicker()
      waitForPixels(color)
      app.coordinate(withNormalizedOffset: try XCTUnwrap(fixture(color))).tap()
      preview(color, "selection")
      if color == .magenta {
        openPicker()
        cancel.tap()
        preview(color, "cancel")
        openPicker()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08))
          .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.96)))
        preview(color, "swipe")
      }
      tap("Save")
      XCTAssertTrue(app.staticTexts["Verified \(color.rawValue) JPEG"].waitForExistence(timeout: 30),
                    app.debugDescription)
      tap("Edit fixture")
      preview(color, "reopen")
      app.terminate()
      XCTAssertTrue(app.wait(for: .notRunning, timeout: 30))
      app.launch()
      tap("Edit fixture")
      preview(color, "cold launch")
    }
  }
}
