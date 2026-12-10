import AVFoundation
import Darwin
import Flutter
import UIKit
import XCTest
@testable import maian_native

final class RunnerTests: XCTestCase {
  func testCompanionLabelUsesTheCurrentDeviceModel() {
    let plugin = MaianPcmPlugin()
    let reply = expectation(description: "device model")
    plugin.handle(FlutterMethodCall(methodName: "deviceModel", arguments: nil)) { value in
      XCTAssertEqual(value as? String, UIDevice.current.model)
      XCTAssertFalse(UIDevice.current.model.isEmpty)
      reply.fulfill()
    }
    wait(for: [reply], timeout: 1)
  }

  func testBundledRemoteLinkCanGenerateAnIdentity() throws {
    let frameworks = try XCTUnwrap(Bundle.main.privateFrameworksURL)
    let binary = frameworks.appendingPathComponent("MaianP2P.framework/MaianP2P")
    try XCTSkipUnless(FileManager.default.fileExists(atPath: binary.path), "Optional remote link omitted")
    let library = try XCTUnwrap(dlopen(binary.path, RTLD_NOW))
    defer { dlclose(library) }
    typealias Keygen = @convention(c) () -> UnsafeMutablePointer<CChar>?
    typealias Release = @convention(c) (UnsafeMutablePointer<CChar>) -> Void
    let keygen = unsafeBitCast(try XCTUnwrap(dlsym(library, "maian_p2p_keygen")), to: Keygen.self)
    let release = unsafeBitCast(try XCTUnwrap(dlsym(library, "maian_p2p_free")), to: Release.self)
    let json = try XCTUnwrap(keygen())
    defer { release(json) }
    let identity = try JSONDecoder().decode([String: String].self, from: Data(String(cString: json).utf8))
    XCTAssertEqual(identity["id"]?.count, 64)
    XCTAssertEqual(identity["secret"]?.count, 64)
  }

  func testDecodeReturnsMonoInt16AtAnalysisRate() throws {
    let source = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).appendingPathExtension("caf")
    defer { try? FileManager.default.removeItem(at: source) }
    let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
    let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100))
    buffer.frameLength = buffer.frameCapacity
    let channels = try XCTUnwrap(buffer.floatChannelData)
    for frame in 0..<Int(buffer.frameLength) {
      let sample = Float(sin(2 * Double.pi * 440 * Double(frame) / 44_100)) * 0.25
      channels[0][frame] = sample
      channels[1][frame] = sample
    }
    try AVAudioFile(forWriting: source, settings: format.settings).write(from: buffer)
    let output = try PcmDecoder.decode(source)
    defer { try? FileManager.default.removeItem(at: output) }
    let pcm = try Data(contentsOf: output)
    XCTAssertEqual(pcm.count, 22_050 * MemoryLayout<Int16>.size)
    XCTAssertTrue(pcm.contains(where: { $0 != 0 }))
  }
}
