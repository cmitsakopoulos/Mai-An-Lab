import XCTest

final class ArtworkUITests: XCTestCase {
  // PhotosUI runs out of process. Its grid is not always in the accessibility
  // tree. Tap only the injected magenta tile, never an arbitrary first photo.
  @MainActor private func fixture() -> CGVector? {
    guard let screen = XCUIScreen.main.screenshot().image.cgImage else { return nil }
    let width = 180, height = 360
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.draw(screen, in: CGRect(x: 0, y: 0, width: width, height: height))
    let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
    func magenta(_ x: Int, _ y: Int) -> Bool {
      let i = (width * y + x) * 4
      return pixels[i] > 210 && pixels[i + 1] < 45 && pixels[i + 2] > 210
    }
    for y in stride(from: 65, through: 310, by: 4) {
      for x in stride(from: 15, through: 165, by: 4) {
        if magenta(x - 10, y - 10) && magenta(x + 10, y + 10) && magenta(x, y) {
          return CGVector(dx: CGFloat(x) / CGFloat(width), dy: CGFloat(y) / CGFloat(height))
        }
      }
    }
    return nil
  }

  @MainActor func testPhotos() throws {
    continueAfterFailure = false
    let app = XCUIApplication(bundleIdentifier: "com.mitsakopoulos.maianlab.soulseekpreview")
    app.launch()
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 20), app.debugDescription)
      button.tap()
    }
    tap("Edit fixture")
    tap("Pick a photo")
    let cancel = app.buttons["Cancel"].firstMatch
    XCTAssertTrue(cancel.waitForExistence(timeout: 20), app.debugDescription)
    let tile = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      MainActor.assumeIsolated { self.fixture() != nil }
    }, object: nil)
    wait(for: [tile], timeout: 45)
    app.coordinate(withNormalizedOffset: try XCTUnwrap(fixture())).tap()
    XCTAssertTrue(cancel.waitForNonExistence(timeout: 20))
    XCTAssertTrue(app.buttons["Take the cover off"].waitForExistence(timeout: 20), app.debugDescription)
    XCTAssertFalse(app.staticTexts["Couldn’t open Photos."].exists, app.debugDescription)
    tap("Pick a photo")
    XCTAssertTrue(cancel.waitForExistence(timeout: 20), app.debugDescription)
    cancel.tap()
    XCTAssertTrue(cancel.waitForNonExistence(timeout: 20))
    tap("Pick a photo")
    XCTAssertTrue(cancel.waitForExistence(timeout: 20))
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08))
      .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.96)))
    XCTAssertTrue(cancel.waitForNonExistence(timeout: 20))
    tap("Save")
    XCTAssertTrue(app.staticTexts["Verified saved JPEG"].waitForExistence(timeout: 20),
                  app.debugDescription)
  }
}
