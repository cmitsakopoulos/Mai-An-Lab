import AVFoundation
import Darwin
import Flutter
import Network
import UIKit
import UserNotifications
import XCTest
@testable import Runner
@testable import maian_native

@MainActor
private final class CompanionTestApplication: CompanionDownloadApplication {
  var isIdleTimerDisabled = false
  var grantsGrace = true
  var expirations: [@MainActor @Sendable () -> Void] = []
  var ended: [UIBackgroundTaskIdentifier] = []

  func beginBackgroundTask(withName taskName: String?,
                           expirationHandler handler: (@MainActor @Sendable () -> Void)?) -> UIBackgroundTaskIdentifier {
    expirations.append(handler!)
    return grantsGrace ? UIBackgroundTaskIdentifier(rawValue: expirations.count) : .invalid
  }

  func endBackgroundTask(_ identifier: UIBackgroundTaskIdentifier) {
    ended.append(identifier)
  }
}

final class CompanionDownloadPowerTests: XCTestCase {
  @MainActor private func setActive(_ active: Bool, on execution: CompanionDownloadExecution) {
    execution.handle(FlutterMethodCall(methodName: "setActive", arguments: active)) {
      XCTAssertNil($0)
    }
  }

  @MainActor func testFinishCancelAndDisconnectReleaseTheResources() {
    let app = CompanionTestApplication()
    let execution = CompanionDownloadExecution(application: app)
    execution.sceneChanged(to: .foregroundActive)
    XCTAssertFalse(app.isIdleTimerDisabled)
    setActive(true, on: execution)
    XCTAssertTrue(app.isIdleTimerDisabled)
    XCTAssertTrue(app.expirations.isEmpty)
    setActive(false, on: execution)
    XCTAssertFalse(app.isIdleTimerDisabled)

    setActive(true, on: execution)
    execution.sceneChanged(to: .foregroundInactive)
    XCTAssertFalse(app.isIdleTimerDisabled)
    execution.sceneChanged(to: .background)
    XCTAssertEqual(app.expirations.count, 1)
    setActive(false, on: execution)
    XCTAssertEqual(app.ended.map(\.rawValue), [1])
    execution.sceneChanged(to: .foregroundActive)
    XCTAssertFalse(app.isIdleTimerDisabled)

    setActive(true, on: execution)
    execution.sceneChanged(to: .background)
    execution.sceneChanged(to: .unattached)
    XCTAssertFalse(app.isIdleTimerDisabled)
    XCTAssertEqual(app.ended.map(\.rawValue), [1, 2])
    execution.sceneChanged(to: .foregroundActive)
    XCTAssertFalse(app.isIdleTimerDisabled)
  }

  @MainActor func testExpirationIsFiniteAndReturningToForegroundRestoresActiveTransfer() {
    let app = CompanionTestApplication()
    let execution = CompanionDownloadExecution(application: app)
    execution.sceneChanged(to: .foregroundActive)
    setActive(true, on: execution)
    execution.sceneChanged(to: .foregroundInactive)
    app.expirations[0]()
    execution.sceneChanged(to: .background)
    setActive(true, on: execution)
    XCTAssertFalse(app.isIdleTimerDisabled)
    XCTAssertEqual(app.expirations.count, 1)
    XCTAssertEqual(app.ended.map(\.rawValue), [1])

    execution.sceneChanged(to: .foregroundActive)
    XCTAssertTrue(app.isIdleTimerDisabled)
    execution.sceneChanged(to: .foregroundInactive)
    XCTAssertEqual(app.expirations.count, 2)
    app.expirations[0]()
    XCTAssertEqual(app.ended.map(\.rawValue), [1])
    execution.sceneChanged(to: .foregroundActive)
    XCTAssertEqual(app.ended.map(\.rawValue), [1, 2])
    XCTAssertTrue(app.isIdleTimerDisabled)
  }

  @MainActor func testDeniedGraceAndExistingIdleTimerOwner() {
    let app = CompanionTestApplication()
    let execution = CompanionDownloadExecution(application: app)
    app.isIdleTimerDisabled = true
    app.grantsGrace = false
    execution.sceneChanged(to: .foregroundActive)
    execution.handle(FlutterMethodCall(methodName: "setActive", arguments: 1)) {
      XCTAssertEqual(($0 as? FlutterError)?.code, "invalid_argument")
    }
    execution.sceneChanged(to: .foregroundInactive)
    XCTAssertTrue(app.expirations.isEmpty)
    setActive(true, on: execution)
    execution.sceneChanged(to: .background)
    setActive(false, on: execution)
    XCTAssertEqual(app.expirations.count, 1)
    XCTAssertTrue(app.ended.isEmpty)
    execution.sceneChanged(to: .foregroundActive)
    setActive(true, on: execution)
    setActive(false, on: execution)
    XCTAssertTrue(app.isIdleTimerDisabled)
  }
}

final class RunnerTests: XCTestCase {
  func testCompanionLabelUsesTheCurrentDeviceModel() {
    let plugin = MaianPcmPlugin()
    let reply = expectation(description: "device model")
    plugin.handle(FlutterMethodCall(methodName: "deviceModel", arguments: nil)) { value in
      // The simulated iPhone 17's marketing name, as Android sends "Pixel 9 Pro".
      XCTAssertEqual(value as? String, DeviceHealth.modelName())
      XCTAssertTrue((value as? String)?.hasPrefix("iPhone") == true)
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

  // MARK: Embedded artwork (resolveArtwork, as on Android)

  private func png(side: Int, red: CGFloat) throws -> Data {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
      .image { ctx in
        UIColor(red: red, green: 0.2, blue: 0.4, alpha: 1).setFill()
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
      }
    return try XCTUnwrap(image.pngData())
  }

  private func be32(_ v: Int) -> Data { withUnsafeBytes(of: UInt32(v).bigEndian) { Data($0) } }

  private func pictureBlock(type: Int, image: Data, last: Bool) -> Data {
    var body = be32(type) + be32(9) + Data("image/png".utf8) + be32(0)
    body += be32(0) + be32(0) + be32(0) + be32(0) + be32(image.count) + image
    let header = Data([(last ? 0x80 : 0) | 6, UInt8(body.count >> 16 & 0xff),
                       UInt8(body.count >> 8 & 0xff), UInt8(body.count & 0xff)])
    return header + body
  }

  /// A FLAC file's metadata: STREAMINFO, a back-cover picture, then the
  /// front cover; optionally behind an ID3v2 tag.
  private func flacFile(front: Data, back: Data, id3: Bool = false) throws -> URL {
    var bytes = Data()
    if id3 { bytes += Data("ID3".utf8) + Data([4, 0, 0, 0, 0, 0, 20]) + Data(count: 20) }
    bytes += Data("fLaC".utf8) + Data([0x00, 0, 0, 34]) + Data(count: 34)
    bytes += pictureBlock(type: 4, image: back, last: false)
    bytes += pictureBlock(type: 3, image: front, last: true)
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).appendingPathExtension("flac")
    try bytes.write(to: url)
    return url
  }

  private func pixelSize(_ path: String) throws -> CGSize {
    let image = try XCTUnwrap(UIImage(contentsOfFile: path))
    return CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
  }

  func testFlacFrontCoverIsPreferredAndScaled() async throws {
    let front = try png(side: 1024, red: 0.9)
    let file = try flacFile(front: front, back: try png(side: 64, red: 0.1))
    defer { try? FileManager.default.removeItem(at: file) }
    XCTAssertEqual(ArtworkResolver.flacPicture(file.path), front)
    let key = UUID().uuidString
    let out = await ArtworkResolver.resolve(path: file.path, sidecar: nil, key: key)
    let path = try XCTUnwrap(out)
    defer { try? FileManager.default.removeItem(atPath: path) }
    XCTAssertTrue(path.hasPrefix(ArtworkResolver.cacheDirectory().path))
    XCTAssertEqual(try pixelSize(path), CGSize(width: 512, height: 512))
  }

  func testFlacBehindAnId3TagStillHasItsCover() throws {
    let front = try png(side: 32, red: 0.5)
    let file = try flacFile(front: front, back: try png(side: 16, red: 0.1), id3: true)
    defer { try? FileManager.default.removeItem(at: file) }
    XCTAssertEqual(ArtworkResolver.flacPicture(file.path), front)
  }

  func testM4aArtworkIsReadThroughAVFoundation() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let source = dir.appendingPathComponent("tone.caf")
    let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
    let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100))
    buffer.frameLength = buffer.frameCapacity
    try AVAudioFile(forWriting: source, settings: format.settings).write(from: buffer)
    let art = AVMutableMetadataItem()
    art.identifier = .commonIdentifierArtwork
    art.dataType = kCMMetadataBaseDataType_PNG as String
    art.value = try png(side: 48, red: 0.7) as NSData
    let export = try XCTUnwrap(
      AVAssetExportSession(asset: AVURLAsset(url: source), presetName: AVAssetExportPresetAppleM4A))
    let m4a = dir.appendingPathComponent("tone.m4a")
    export.metadata = [art]
    try await export.export(to: m4a, as: .m4a)
    let data = await ArtworkResolver.embeddedPicture(m4a.path)
    XCTAssertNotNil(data.flatMap { UIImage(data: $0) })
  }

  func testFolderCoverIsUsedWhenTheFileHasNone() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let audio = dir.appendingPathComponent("track.mp3")
    try Data(count: 128).write(to: audio)
    let cover = dir.appendingPathComponent("cover.png")
    try png(side: 100, red: 0.3).write(to: cover)
    let out = await ArtworkResolver.resolve(
      path: audio.path, sidecar: cover.path, key: UUID().uuidString)
    let path = try XCTUnwrap(out)
    defer { try? FileManager.default.removeItem(atPath: path) }
    XCTAssertEqual(try pixelSize(path), CGSize(width: 100, height: 100))
    let none = await ArtworkResolver.resolve(path: audio.path, sidecar: nil, key: UUID().uuidString)
    XCTAssertNil(none)
  }

  func testCachedArtworkIsRefreshedAfterTheFileChanges() async throws {
    let file = try flacFile(front: try png(side: 40, red: 0.9), back: try png(side: 8, red: 0.1))
    defer { try? FileManager.default.removeItem(at: file) }
    let key = UUID().uuidString
    let first = await ArtworkResolver.resolve(path: file.path, sidecar: nil, key: key)
    let path = try XCTUnwrap(first)
    defer { try? FileManager.default.removeItem(atPath: path) }
    XCTAssertEqual(try pixelSize(path), CGSize(width: 40, height: 40))
    // A tag edit: new cover, newer file.
    let edited = try flacFile(front: try png(side: 60, red: 0.2), back: try png(side: 8, red: 0.1))
    try FileManager.default.removeItem(at: file)
    try FileManager.default.moveItem(at: edited, to: file)
    try FileManager.default.setAttributes(
      [.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: file.path)
    let second = await ArtworkResolver.resolve(path: file.path, sidecar: nil, key: key)
    XCTAssertEqual(second, path)
    XCTAssertEqual(try pixelSize(path), CGSize(width: 60, height: 60))
  }

  func testPluginAnswersResolveArtwork() throws {
    let plugin = MaianPcmPlugin()
    let reply = expectation(description: "artwork")
    plugin.handle(FlutterMethodCall(methodName: "resolveArtwork", arguments: [
      "path": "/nonexistent/track.flac", "sidecar": NSNull(), "key": UUID().uuidString,
    ])) { value in
      XCTAssertNil(value)
      reply.fulfill()
    }
    wait(for: [reply], timeout: 5)
  }

  // MARK: Device health for the Mac (deviceHealth, as on Android)

  func testModelNamesCoverRaulsPhoneAndFallBack() {
    XCTAssertEqual(DeviceHealth.name(for: "iPhone17,2"), "iPhone 16 Pro Max")
    XCTAssertEqual(DeviceHealth.name(for: "iPhone18,3"), "iPhone 17")
    XCTAssertNil(DeviceHealth.name(for: "iPhone99,9"))
    XCTAssertTrue(DeviceHealth.identifier().hasPrefix("iPhone"))
    XCTAssertNotEqual(DeviceHealth.modelName(), "iPhone")
  }

  func testDeviceHealthUsesTheAndroidKeys() throws {
    let plugin = MaianPcmPlugin()
    let reply = expectation(description: "health")
    var health: [String: Any] = [:]
    plugin.handle(FlutterMethodCall(methodName: "deviceHealth", arguments: nil)) { value in
      health = value as? [String: Any] ?? [:]
      reply.fulfill()
    }
    wait(for: [reply], timeout: 5)
    XCTAssertEqual(health["manufacturer"] as? String, "Apple")
    XCTAssertEqual(health["model"] as? String, DeviceHealth.modelName())
    let free = try XCTUnwrap(health["storage_free"] as? NSNumber).int64Value
    let total = try XCTUnwrap(health["storage_total"] as? NSNumber).int64Value
    XCTAssertGreaterThan(total, free)
    XCTAssertGreaterThan(free, 0)
    XCTAssertEqual(
      (health["mem_total"] as? NSNumber)?.uint64Value, ProcessInfo.processInfo.physicalMemory)
    XCTAssertNotNil(health["power_save"] as? Bool)
    XCTAssertNotNil(health["thermal"] as? Int)
    // The simulator reports its battery as unknown; a phone always has both.
    if let level = health["battery_level"] as? Int {
      XCTAssertTrue((0...100).contains(level))
    }
    for androidOnly in ["battery_temp", "battery_health", "battery_cycles", "android", "sdk"] {
      XCTAssertNil(health[androidOnly])
    }
  }

  // MARK: Notifications (MaianNotifications.swift)

  func testAlertCardCarriesItsRouteAndButton() throws {
    let (req, category) = MaianNotifications.request(
      id: MaianNotifications.alertId("playback_error"), title: "Playback stopped",
      body: "Couldn't play it", navigate: "home", actionLabel: "Retry",
      actionTarget: "downloads:retry", sound: true)
    XCTAssertEqual(req.identifier, "alert.playback_error")
    XCTAssertEqual(req.content.title, "Playback stopped")
    XCTAssertEqual(req.content.userInfo["maian.navigate"] as? String, "home")
    XCTAssertEqual(req.content.userInfo["maian.actionTarget"] as? String, "downloads:retry")
    XCTAssertNotNil(req.content.sound)
    let c = try XCTUnwrap(category)
    XCTAssertEqual(req.content.categoryIdentifier, c.identifier)
    XCTAssertEqual(c.actions.map(\.title), ["Retry"])
    XCTAssertEqual(c.actions.first?.identifier, MaianNotifications.navigateAction)
  }

  func testSummaryWithoutButtonHasNoCategory() {
    let (req, category) = MaianNotifications.request(
      id: MaianNotifications.progressId("sync"), title: "Sending to Mac",
      body: "Sent 3 tracks", navigate: MaianNotifications.defaultTarget(job: "sync"),
      actionLabel: "", actionTarget: "", sound: false)
    XCTAssertNil(category)
    XCTAssertEqual(req.identifier, "progress.sync")
    XCTAssertNil(req.content.sound)
    XCTAssertEqual(req.content.userInfo["maian.navigate"] as? String, "sync")
  }

  func testJobCardsOpenTheSameScreensAsAndroid() {
    // ProgressNotifications.kt navigateTargetFor.
    XCTAssertEqual(MaianNotifications.defaultTarget(job: "download"), "downloads")
    XCTAssertEqual(MaianNotifications.defaultTarget(job: "sync"), "sync")
    XCTAssertEqual(MaianNotifications.defaultTarget(job: "dsp"), "audio")
    XCTAssertEqual(MaianNotifications.defaultTarget(job: "metadata"), "workbench")
    XCTAssertEqual(MaianNotifications.defaultTarget(job: "analysis"), "home")
  }

  func testTapBeforeDartListensWaitsForIt() {
    let n = MaianNotifications()
    n.deliver("downloads")
    func take() -> String? {
      var out: String?
      let reply = expectation(description: "take")
      _ = n.handle(FlutterMethodCall(methodName: "takePendingNavigate", arguments: nil)) {
        out = $0 as? String
        reply.fulfill()
      }
      wait(for: [reply], timeout: 1)
      return out
    }
    XCTAssertEqual(take(), "downloads")
    XCTAssertNil(take(), "a cold-start tap is routed once")
  }

  func testBodyActionDismissAndExpiredConfirmation() {
    let payload = [MaianNotifications.navigateKey: "sync", MaianNotifications.actionTargetKey: "playlist-undo:one"]
    XCTAssertEqual(MaianNotifications.target(action: UNNotificationDefaultActionIdentifier, info: payload), "sync")
    XCTAssertEqual(MaianNotifications.target(action: MaianNotifications.navigateAction, info: payload), "playlist-undo:one")
    XCTAssertNil(MaianNotifications.target(action: UNNotificationDismissActionIdentifier, info: payload))
    var expired: [AnyHashable: Any] = payload
    expired["maian.expires"] = Date().timeIntervalSince1970 - 1
    XCTAssertNil(MaianNotifications.target(action: MaianNotifications.navigateAction, info: expired))
    XCTAssertEqual(MaianNotifications.target(action: MaianNotifications.navigateAction, info: expired,
      launching: true), "playlist-undo:one")
    XCTAssertNil(MaianNotifications.target(action: UNNotificationDefaultActionIdentifier, info: expired, launching: true))
    expired[MaianNotifications.actionTargetKey] = "run:1"
    XCTAssertNil(MaianNotifications.target(action: MaianNotifications.navigateAction, info: expired, launching: true))
    expired[MaianNotifications.actionTargetKey] = "playlist-undo:one"
    expired["maian.expires"] = Date().timeIntervalSince1970 - 31
    XCTAssertNil(MaianNotifications.target(action: MaianNotifications.navigateAction, info: expired, launching: true))
  }

  func testColdNotificationRoutesDrainInOrderOnce() {
    let notifications = MaianNotifications()
    notifications.deliver("library")
    notifications.deliver("playlist-undo:one")
    let drain = FlutterMethodCall(methodName: "takeNotificationRoutes", arguments: nil)
    _ = notifications.handle(drain) { XCTAssertEqual($0 as? [String], ["library", "playlist-undo:one"]) }
    _ = notifications.handle(drain) { XCTAssertEqual($0 as? [String], []) }
  }

  func testAppDelegateInstalledTheNotificationDelegate() {
    XCTAssertTrue(UNUserNotificationCenter.current().delegate === MaianNotifications.shared)
  }

  // MARK: Permissions (PermissionStatus.swift)

  func testPermissionStatusesCoverTheFourIphonePermissions() {
    let reply = expectation(description: "statuses")
    PermissionStatus.read(notifications: { $0("notDetermined") }) { m in
      XCTAssertEqual(Set(m.keys), Set(PermissionStatus.names))
      let known: Set<String> = ["granted", "denied", "restricted", "provisional", "notDetermined"]
      for (k, v) in m { XCTAssertTrue(known.contains(v), "\(k)=\(v)") }
      reply.fulfill()
    }
    wait(for: [reply], timeout: 10)
  }

  func testLocalNetworkRefusalIsRecognised() {
    let denied = NWError.dns(DNSServiceErrorType(kDNSServiceErr_PolicyDenied))
    XCTAssertEqual(LocalNetworkProbe.outcome(of: denied), "denied")
    XCTAssertNil(LocalNetworkProbe.outcome(of: .dns(DNSServiceErrorType(kDNSServiceErr_NoSuchName))))
    XCTAssertNil(LocalNetworkProbe.outcome(of: .posix(.ECONNREFUSED)))
  }

  func testCameraStatusNames() {
    XCTAssertEqual(PermissionStatus.authorization(.authorized), "granted")
    XCTAssertEqual(PermissionStatus.authorization(.denied), "denied")
    XCTAssertEqual(PermissionStatus.authorization(.restricted), "restricted")
    XCTAssertEqual(PermissionStatus.authorization(.notDetermined), "notDetermined")
  }

  func testTheProbeServiceIsDeclaredForBonjour() throws {
    let services = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "NSBonjourServices") as? [String])
    XCTAssertTrue(services.contains(LocalNetworkProbe.serviceType))
  }


  // MARK: Bonjour (BonjourBrowser.swift)

  func testBonjourServiceBecomesABeacon() throws {
    let txt = ["service": "mai_an_sync", "version": "1", "name": "Raúl’s Mac",
               "ip": "10.0.0.9", "port": "8945", "role": "companion"]
    let r = try XCTUnwrap(BonjourBrowser.report(name: "Raúl’s Mac", txt: txt, ip: "192.168.1.60"))
    XCTAssertEqual(r["ip"] as? String, "192.168.1.60", "the address that answered wins")
    XCTAssertEqual(r["port"] as? Int, 8945)
    XCTAssertEqual(r["name"] as? String, "Raúl’s Mac")
    XCTAssertEqual(r["role"] as? String, "companion")
    XCTAssertEqual(r["service"] as? String, "mai_an_sync")
    XCTAssertEqual(r["bonjour"] as? String, "Raúl’s Mac")
    let fallback = BonjourBrowser.report(name: "Mac", txt: txt, ip: nil)
    XCTAssertEqual(fallback?["ip"] as? String, "10.0.0.9")
    XCTAssertNil(BonjourBrowser.report(name: "Mac", txt: ["ip": "1.2.3.4"], ip: nil))
  }

  func testResolvedAddressHasNoInterfaceSuffix() throws {
    let host = NWEndpoint.Host("192.168.1.60")
    XCTAssertEqual(BonjourBrowser.address(host), "192.168.1.60")
  }

  func testTheCompanionServiceIsDeclaredForBonjour() throws {
    let services = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "NSBonjourServices") as? [String])
    XCTAssertTrue(services.contains(BonjourBrowser.serviceType))
  }
}
