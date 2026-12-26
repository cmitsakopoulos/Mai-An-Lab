import AudioToolbox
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

private final class PendingPhoto: NSItemProvider, @unchecked Sendable {
  let progress = Progress(totalUnitCount: 1)
  var complete: (@Sendable (URL?, Error?) -> Void)?

  override func loadFileRepresentation(forTypeIdentifier typeIdentifier: String,
      completionHandler: @escaping @Sendable (URL?, Error?) -> Void) -> Progress {
    complete = completionHandler
    return progress
  }
}

final class RunnerTests: XCTestCase {
  @MainActor func testPhotoSupersessionTimeoutAndLateCallbacks() throws {
    let plugin = MaianPcmPlugin()
    var replies: [String] = []
    func start(_ id: Int) throws -> ArtworkPicker {
      try XCTUnwrap(plugin.beginArtworkPick(["requestId": id]) { value in
        replies.append((value as? FlutterError)?.code ?? (value == nil ? "cancel" : "unexpected"))
      })
    }
    func close(_ id: Int) {
      plugin.handle(FlutterMethodCall(methodName: "cancelPicture", arguments: id)) {
        XCTAssertNil($0)
      }
    }
    let old = try start(1), first = PendingPhoto()
    old.selected(first)
    let current = try start(2), second = PendingPhoto()
    XCTAssertTrue(first.progress.isCancelled)
    current.selected(second)
    close(1)
    old.providerTimedOut()
    first.complete?(nil, nil)
    XCTAssertEqual(replies, ["cancel"])
    XCTAssertFalse(second.progress.isCancelled)
    current.providerTimedOut()
    XCTAssertTrue(second.progress.isCancelled)
    second.complete?(nil, nil)
    let last = try start(3), third = PendingPhoto()
    last.selected(third)
    let drained = expectation(description: "late replies have reached main")
    DispatchQueue.main.async { drained.fulfill() }
    withExtendedLifetime((old, current)) { wait(for: [drained], timeout: 5) }
    close(3)
    XCTAssertTrue(third.progress.isCancelled)
    XCTAssertEqual(replies, ["cancel", "unreadable", "cancel"])
  }

  @MainActor func testSelectedPhotoReturnsJustTheBoundedJPEG() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
    defer { try? FileManager.default.removeItem(at: url) }
    try png(side: 240, red: 0.7).write(to: url)
    let provider = try XCTUnwrap(NSItemProvider(contentsOf: url))
    let done = expectation(description: "photo bytes")
    let request = ArtworkPicker(arguments: ["maxPx": 72, "maxBytes": 8000]) { value in
      defer { done.fulfill() }
      XCTAssertTrue(Thread.isMainThread)
      guard let data = (value as? FlutterStandardTypedData)?.data else {
        XCTFail("Expected JPEG bytes")
        return
      }
      XCTAssertTrue(data.starts(with: [0xff, 0xd8]))
      XCTAssertLessThanOrEqual(data.count, 8000)
      XCTAssertEqual(UIImage(data: data)?.size, CGSize(width: 72, height: 72))
    }
    request.selected(provider)
    withExtendedLifetime(request) { wait(for: [done], timeout: 5) }
  }

  @MainActor func testCancelledPhotoIgnoresALateSelection() {
    var calls = 0
    let request = ArtworkPicker(arguments: nil) { value in
      XCTAssertNil(value)
      calls += 1
    }
    request.selected(nil)
    request.selected(NSItemProvider())
    request.selected(nil)
    XCTAssertEqual(calls, 1)
  }

  @MainActor func testUnreadablePhotoReportsAnErrorOnMain() {
    let done = expectation(description: "unreadable photo")
    let request = ArtworkPicker(arguments: nil) { value in
      XCTAssertTrue(Thread.isMainThread)
      XCTAssertEqual((value as? FlutterError)?.code, "unreadable")
      done.fulfill()
    }
    request.selected(NSItemProvider())
    withExtendedLifetime(request) { wait(for: [done], timeout: 5) }
  }

  @MainActor func testPhotoPickerWithoutAPresenterAnswersOnceAndCanRetry() {
    let plugin = MaianPcmPlugin()
    let call = FlutterMethodCall(methodName: "pickPicture", arguments: nil)
    var replies: [String] = []
    for _ in 0..<2 {
      plugin.handle(call) { value in
        replies.append((value as? FlutterError)?.code ?? "unexpected")
      }
    }
    XCTAssertEqual(replies, ["no_picker", "no_picker"])
  }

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
    for sym in [
      "maian_friends_start", "maian_friends_set", "maian_friends_status",
      "maian_friends_next", "maian_friends_reply", "maian_friends_request",
      "maian_friends_network_change", "maian_friends_stop",
    ] {
      XCTAssertNotNil(dlsym(library, sym), "MaianP2P.framework must export \(sym)")
    }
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

  func testModelNamesCoverRecentIPhonesAndFallBack() {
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

  func testFriendAlertsPlaySoundAndJobsStaySilent() {
    XCTAssertTrue(MaianNotifications.shouldPlaySound(args: ["channel": "friend"]))
    XCTAssertTrue(MaianNotifications.shouldPlaySound(args: ["channel": "friend", "urgent": false]))
    XCTAssertTrue(MaianNotifications.shouldPlaySound(args: ["urgent": true]))
    XCTAssertFalse(MaianNotifications.shouldPlaySound(args: ["channel": "confirm"]))
    XCTAssertFalse(MaianNotifications.shouldPlaySound(args: ["channel": "problem"]))
    XCTAssertFalse(MaianNotifications.shouldPlaySound(args: ["channel": ""]))
    XCTAssertFalse(MaianNotifications.shouldPlaySound(args: [:]))

    let (friendReq, _) = MaianNotifications.request(
      id: MaianNotifications.alertId("friend:abc"), title: "Ana", body: "Hi",
      navigate: "together:chat:abc", actionLabel: "", actionTarget: "",
      sound: MaianNotifications.shouldPlaySound(args: ["channel": "friend"]))
    XCTAssertNotNil(friendReq.content.sound)

    let (jobReq, _) = MaianNotifications.request(
      id: MaianNotifications.progressId("sync"), title: "Sync", body: "Done",
      navigate: "sync", actionLabel: "", actionTarget: "", sound: false)
    XCTAssertNil(jobReq.content.sound)

    let soundOpts = MaianNotifications.presentationOptions(for: friendReq.content)
    let silentOpts = MaianNotifications.presentationOptions(for: jobReq.content)
    XCTAssertTrue(soundOpts.contains(.sound))
    XCTAssertFalse(silentOpts.contains(.sound))
  }

  func testShowAlertNotificationWiringAndFriendBurstSilence() {
    let n = MaianNotifications()
    var delivered: Set<String> = []
    var posted: [UNNotificationRequest] = []
    n.categoriesLoader = { done in done([]) }
    n.categoriesSetter = { _ in }
    n.deliveredIdsReader = { done in done(delivered) }
    n.requestAdder = { req, done in
      posted.append(req)
      done(nil)
    }

    func send(_ method: String, _ args: [String: Any]) {
      let exp = expectation(description: method)
      XCTAssertTrue(n.handle(FlutterMethodCall(methodName: method, arguments: args)) { _ in
        exp.fulfill()
      })
      wait(for: [exp], timeout: 2)
    }

    send("showAlertNotification", [
      "key": "friend:ana", "title": "Ana", "content": "Hi",
      "navigateTo": "together:chat:ana", "channel": "friend",
    ])
    XCTAssertNotNil(posted.last?.content.sound)

    delivered.insert("alert.friend:ana")
    send("showAlertNotification", [
      "key": "friend:ana", "title": "Ana (2)", "content": "Again",
      "navigateTo": "together:chat:ana", "channel": "friend",
    ])
    XCTAssertNil(posted.last?.content.sound)

    delivered.remove("alert.friend:ana")
    send("showAlertNotification", [
      "key": "friend:ana", "title": "Ana", "content": "Later",
      "navigateTo": "together:chat:ana", "channel": "friend",
    ])
    XCTAssertNotNil(posted.last?.content.sound)

    send("showAlertNotification", [
      "key": "confirm", "title": "Library", "content": "Saved",
      "navigateTo": "app", "channel": "confirm",
    ])
    XCTAssertNil(posted.last?.content.sound)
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
    XCTAssertEqual(MaianNotifications.defaultTarget(job: "receive"), "downloads")
    XCTAssertEqual(MaianNotifications.defaultTarget(job: "household-abc"), "downloads")
    XCTAssertEqual(MaianNotifications.defaultTarget(job: "sync"), "sync")
    XCTAssertEqual(MaianNotifications.defaultTarget(job: "send"), "sync")
    XCTAssertEqual(MaianNotifications.defaultTarget(job: "backup"), "sync")
    XCTAssertEqual(MaianNotifications.defaultTarget(job: "dsp"), "audio")
    XCTAssertEqual(MaianNotifications.defaultTarget(job: "offload"), "audio")
    XCTAssertEqual(MaianNotifications.defaultTarget(job: "metadata"), "workbench")
    XCTAssertEqual(MaianNotifications.defaultTarget(job: "soulseek-filing"), "soulseek")
    XCTAssertEqual(MaianNotifications.defaultTarget(job: "update"), "update")
    XCTAssertEqual(MaianNotifications.defaultTarget(job: "update-engine"), "update")
    XCTAssertEqual(MaianNotifications.defaultTarget(job: "library-conversion"), "library")
    XCTAssertEqual(MaianNotifications.defaultTarget(job: "analysis"), "library")
  }

  func testSetBadgeCountClampsAndClears() {
    let n = MaianNotifications()
    var recorded: [Int] = []
    n.badgeSetter = { count, result in
      recorded.append(count)
      result(nil)
    }
    for (arg, expected) in [(3, 3), (0, 0), (-5, 0)] {
      let exp = expectation(description: "badge \(arg)")
      let handled = n.handle(FlutterMethodCall(methodName: "setBadgeCount", arguments: ["count": arg])) { _ in
        exp.fulfill()
      }
      XCTAssertTrue(handled)
      wait(for: [exp], timeout: 1)
      XCTAssertEqual(recorded.last, expected)
    }
    XCTAssertEqual(recorded, [3, 0, 0])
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

  func testOldFinishedJobSummariesClearOnOpenWhileAlertsAndFriendsStay() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    let old = now.addingTimeInterval(-30)
    let fresh = now.addingTimeInterval(-3)

    // Old plain finished-job summary clears on open.
    XCTAssertTrue(MaianNotifications.shouldDiscardOnOpen(
      id: MaianNotifications.progressId("sync"),
      info: [MaianNotifications.navigateKey: "sync", MaianNotifications.actionTargetKey: "",
             MaianNotifications.summaryExpiresKey: now.addingTimeInterval(-18).timeIntervalSince1970],
      deliveredAt: old, now: now))
    // Legacy plain finished-job summary without summaryExpiresKey also clears when old.
    XCTAssertTrue(MaianNotifications.shouldDiscardOnOpen(
      id: MaianNotifications.progressId("backup"),
      info: [MaianNotifications.navigateKey: "sync", MaianNotifications.actionTargetKey: ""],
      deliveredAt: old, now: now))
    // Fresh plain finished-job summary stays until its 12 s window passes.
    XCTAssertFalse(MaianNotifications.shouldDiscardOnOpen(
      id: MaianNotifications.progressId("sync"),
      info: [MaianNotifications.navigateKey: "sync", MaianNotifications.actionTargetKey: "",
             MaianNotifications.summaryExpiresKey: now.addingTimeInterval(9).timeIntervalSince1970],
      deliveredAt: fresh, now: now))
    // Finished-job card with an action button (e.g. Retry) stays.
    XCTAssertFalse(MaianNotifications.shouldDiscardOnOpen(
      id: MaianNotifications.progressId("download"),
      info: [MaianNotifications.navigateKey: "downloads", MaianNotifications.actionTargetKey: "downloads:retry"],
      deliveredAt: old, now: now))
    // Friend messages and alerts that need attention are never cleared on open.
    XCTAssertFalse(MaianNotifications.shouldDiscardOnOpen(
      id: MaianNotifications.alertId("friend:abc"),
      info: [MaianNotifications.navigateKey: "together:chat:abc", MaianNotifications.replyKey: "abc"],
      deliveredAt: old, now: now))
    XCTAssertFalse(MaianNotifications.shouldDiscardOnOpen(
      id: MaianNotifications.alertId("problem:Sync"),
      info: [MaianNotifications.navigateKey: "app"],
      deliveredAt: old, now: now))
    XCTAssertFalse(MaianNotifications.shouldDiscardOnOpen(
      id: MaianNotifications.alertId("scan"),
      info: [MaianNotifications.navigateKey: "library", MaianNotifications.actionTargetKey: "library:analyse"],
      deliveredAt: old, now: now))
    // Tapping an old plain finished-job summary before the app opened still navigates.
    XCTAssertEqual(MaianNotifications.target(
      action: UNNotificationDefaultActionIdentifier,
      info: [MaianNotifications.navigateKey: "sync",
             MaianNotifications.summaryExpiresKey: now.addingTimeInterval(-18).timeIntervalSince1970]),
      "sync")
    // F2: failure/paused job summaries marked with keepKey never clear on open.
    XCTAssertFalse(MaianNotifications.shouldDiscardOnOpen(
      id: MaianNotifications.progressId("backup"),
      info: [MaianNotifications.navigateKey: "sync", MaianNotifications.actionTargetKey: "",
             MaianNotifications.keepKey: true],
      deliveredAt: old, now: now))
    // F9: stale snapshot is skipped when a newer notification shares the ID.
    XCTAssertFalse(MaianNotifications.shouldDiscardSnapshot(
      id: MaianNotifications.alertId("confirm"),
      info: ["maian.expires": now.addingTimeInterval(-5).timeIntervalSince1970, MaianNotifications.seqKey: 1],
      deliveredAt: old, latestSeq: 2, now: now))
    XCTAssertTrue(MaianNotifications.shouldDiscardSnapshot(
      id: MaianNotifications.alertId("confirm"),
      info: ["maian.expires": now.addingTimeInterval(-5).timeIntervalSince1970, MaianNotifications.seqKey: 2],
      deliveredAt: old, latestSeq: 2, now: now))
  }

  func testShowProgressNotificationKeepAndSummaryExpiryWiring() {
    let n = MaianNotifications()
    var added: [UNNotificationRequest] = []
    n.categoriesLoader = { done in done([]) }
    n.categoriesSetter = { _ in }
    n.requestAdder = { req, done in
      added.append(req)
      done(nil)
    }

    func send(_ args: [String: Any]) {
      let exp = expectation(description: "progress")
      XCTAssertTrue(n.handle(FlutterMethodCall(methodName: "showProgressNotification", arguments: args)) { _ in
        exp.fulfill()
      })
      wait(for: [exp], timeout: 2)
    }

    send(["job": "sync", "title": "Sync", "content": "Done", "done": true])
    XCTAssertNotNil(added.last?.content.userInfo[MaianNotifications.summaryExpiresKey])
    XCTAssertNil(added.last?.content.userInfo["maian.expires"])
    XCTAssertNil(added.last?.content.userInfo[MaianNotifications.keepKey])

    send(["job": "backup", "title": "Backup", "content": "Backup failed", "done": true, "look": ["keep": true]])
    XCTAssertEqual(added.last?.content.userInfo[MaianNotifications.keepKey] as? Bool, true)
    XCTAssertNil(added.last?.content.userInfo[MaianNotifications.summaryExpiresKey])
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

  func testPermissionStatusesCoverAllFiveIphonePermissions() {
    XCTAssertTrue(PermissionStatus.names.contains("speechRecognition"))
    let reply = expectation(description: "statuses")
    PermissionStatus.read(notifications: { $0("notDetermined") }) { m in
      XCTAssertEqual(Set(m.keys), Set(PermissionStatus.names))
      let known: Set<String> = ["granted", "denied", "restricted", "provisional", "notDetermined"]
      for (k, v) in m { XCTAssertTrue(known.contains(v), "\(k)=\(v)") }
      reply.fulfill()
    }
    wait(for: [reply], timeout: 10)
  }

  func testSpeechRecognitionStatusNames() {
    XCTAssertEqual(PermissionStatus.speechAuthorization(.authorized), "granted")
    XCTAssertEqual(PermissionStatus.speechAuthorization(.denied), "denied")
    XCTAssertEqual(PermissionStatus.speechAuthorization(.restricted), "restricted")
    XCTAssertEqual(PermissionStatus.speechAuthorization(.notDetermined), "notDetermined")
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

// MARK: - Search 5.2 item 62: iOS native TranscodeBridge tests

private final class InProcessBinaryMessenger: NSObject, FlutterBinaryMessenger {
  private let lock = NSLock()
  private var handlers: [String: FlutterBinaryMessageHandler] = [:]
  var onProgress: ((String, Double) -> Void)?
  var onPauseState: ((String, Bool, String?) -> Void)?

  func send(onChannel channel: String, message: Data?) {
    send(onChannel: channel, message: message, binaryReply: nil)
  }

  func send(
    onChannel channel: String,
    message: Data?,
    binaryReply callback: FlutterBinaryReply? = nil
  ) {
    guard channel == TranscodeBridge.channelName, let message else {
      callback?(nil)
      return
    }
    let call = FlutterStandardMethodCodec.sharedInstance().decodeMethodCall(message)
    if let args = call.arguments as? [String: Any], let jobId = args["jobId"] as? String {
      switch call.method {
      case "progress":
        if let frac = (args["fraction"] as? NSNumber)?.doubleValue {
          onProgress?(jobId, frac)
        }
      case "pauseState":
        let paused = (args["paused"] as? Bool) == true
        let reason = args["reason"] as? String
        onPauseState?(jobId, paused, reason)
      default:
        break
      }
    }
    callback?(FlutterStandardMethodCodec.sharedInstance().encodeSuccessEnvelope(nil))
  }

  func setMessageHandlerOnChannel(
    _ channel: String,
    binaryMessageHandler handler: FlutterBinaryMessageHandler? = nil
  ) -> FlutterBinaryMessengerConnection {
    lock.lock()
    handlers[channel] = handler
    lock.unlock()
    return 1
  }

  func cleanUpConnection(_ connection: FlutterBinaryMessengerConnection) {}

  func invoke(
    method: String,
    arguments: Any?,
    completion: @escaping (Any?) -> Void
  ) {
    lock.lock()
    let handler = handlers[TranscodeBridge.channelName]
    lock.unlock()
    guard let handler else {
      completion(nil)
      return
    }
    let codec = FlutterStandardMethodCodec.sharedInstance()
    let encoded = codec.encode(FlutterMethodCall(methodName: method, arguments: arguments))
    DispatchQueue.main.async {
      handler(encoded) { reply in
        guard let reply else {
          completion(nil)
          return
        }
        completion(codec.decodeEnvelope(reply))
      }
    }
  }
}

final class TranscodeBridgeTests: XCTestCase {
  private var workDir: URL!
  private var messenger: InProcessBinaryMessenger!
  private var bridge: TranscodeBridge!

  override func setUpWithError() throws {
    try super.setUpWithError()
    workDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("maian_ios_transcode_test_\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    messenger = InProcessBinaryMessenger()
    bridge = TranscodeBridge()
    bridge.attach(to: messenger)
  }

  override func tearDownWithError() throws {
    if let workDir {
      // Restore write permissions on any read-only dir before cleanup.
      if let items = try? FileManager.default.contentsOfDirectory(at: workDir, includingPropertiesForKeys: nil) {
        for item in items {
          try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: item.path)
        }
      }
      try? FileManager.default.removeItem(at: workDir)
    }
    bridge = nil
    messenger = nil
    try super.tearDownWithError()
  }

  // MARK: - Tests

  func testInstallRegistrationAndRuntimeCapabilities() throws {
    let regMessenger = InProcessBinaryMessenger()
    let installed = TranscodeBridge.install(on: regMessenger)
    XCTAssertTrue(installed === TranscodeBridge.shared)

    let caps = try invokeSync(on: regMessenger, method: "capabilities", arguments: nil)
    XCTAssertEqual(caps["platform"] as? String, "ios")
    XCTAssertEqual(caps["supportsAacLc"] as? Bool, true)
    XCTAssertEqual(caps["aacBitratesKbps"] as? [Int], [192, 256, 320])
    XCTAssertEqual(caps["supportsAacVbr"] as? Bool, false)
    XCTAssertEqual(caps["supportsFlacDecode"] as? Bool, true)
    XCTAssertEqual(caps["supportsFlacEncode"] as? Bool, false)
    XCTAssertNotNil(caps["platformHasFlacEncoder"] as? Bool)
    XCTAssertEqual(caps["maxAacSampleRate"] as? Int, 48_000)
    let constraint = try XCTUnwrap(caps["flacEncodeConstraint"] as? String)
    XCTAssertFalse(constraint.isEmpty)
  }

  func testCdFlacWithTagsAndArtworkToAacAcrossAllBitratesVerifiesDecodingDurationAndSize() throws {
    let flacURL = workDir.appendingPathComponent("01 - Radiohead - 15 Step.flac")
    try writeSyntheticFlac(
      to: flacURL,
      sampleRate: 44_100,
      channels: 2,
      bitsPerSample: 16,
      blocks: 22,
      vorbisComments: [
        "TITLE=15 Step",
        "ARTIST=Radiohead",
        "ALBUM=In Rainbows",
        "TRACKNUMBER=1",
        "DATE=2007",
      ],
      embeddedPng: Self.tinyPng
    )
    let originalBytes = try Data(contentsOf: flacURL)
    var sizesByKbps: [Int: Int] = [:]

    for kbps in [320, 256, 192] {
      let outURL = workDir.appendingPathComponent("cd_out_\(kbps).m4a")
      var progressEvents: [Double] = []
      let lock = NSLock()
      messenger.onProgress = { _, frac in
        lock.lock()
        progressEvents.append(frac)
        lock.unlock()
      }

      let res = try invokeSync(
        method: "toAac",
        arguments: [
          "jobId": "ios-cd-\(kbps)",
          "inputPath": flacURL.path,
          "outputPath": outURL.path,
          "kbps": kbps,
          "pauseOnLowBattery": false,
        ]
      )

      XCTAssertEqual(res["ok"] as? Bool, true, "kbps=\(kbps) failed: \(res)")
      XCTAssertEqual(res["outputPath"] as? String, outURL.path)
      XCTAssertEqual(res["cancelled"] as? Bool, false)
      let inMs = try XCTUnwrap((res["inputDurationMs"] as? NSNumber)?.int64Value)
      let outMs = try XCTUnwrap((res["durationMs"] as? NSNumber)?.int64Value)
      XCTAssertTrue((1_900...2_200).contains(inMs), "Unexpected input duration \(inMs)ms")
      XCTAssertLessThanOrEqual(abs(outMs - inMs), 500)

      let outData = try Data(contentsOf: outURL)
      XCTAssertGreaterThan(outData.count, 0)
      XCTAssertLessThan(
        outData.count,
        originalBytes.count,
        "Local AAC \(kbps) kbps conversion must reduce stored bytes vs FLAC"
      )
      sizesByKbps[kbps] = outData.count

      let verified = try verifyPlayableAacM4a(
        outURL,
        expectedDurationMs: inMs,
        expectedSampleRate: 44_100,
        expectedChannels: 2
      )
      XCTAssertGreaterThan(verified.rms, 0.01, "Decoded AAC PCM must contain audible signal")
      XCTAssertFalse(progressEvents.isEmpty)
      XCTAssertEqual(progressEvents.last ?? 0, 1.0, accuracy: 0.001)
      assertNoStagedFiles()
    }

    XCTAssertGreaterThan(sizesByKbps[320]!, sizesByKbps[256]!)
    XCTAssertGreaterThan(sizesByKbps[256]!, sizesByKbps[192]!)
    XCTAssertEqual(try Data(contentsOf: flacURL), originalBytes, "Original FLAC must remain untouched")
  }

  func testHiRes24Bit96kAnd88kFlacResampleCleanlyToAac() throws {
    let flac96 = workDir.appendingPathComponent("hires_96k_24bit.flac")
    try writeSyntheticFlac(
      to: flac96,
      sampleRate: 96_000,
      channels: 2,
      bitsPerSample: 24,
      blocks: 47
    )
    let flac96Bytes = try Data(contentsOf: flac96)
    let out96 = workDir.appendingPathComponent("hires_96k_out.m4a")
    let res96 = try invokeSync(
      method: "toAac",
      arguments: [
        "jobId": "ios-hires-96k",
        "inputPath": flac96.path,
        "outputPath": out96.path,
        "kbps": 320,
        "pauseOnLowBattery": false,
      ]
    )
    XCTAssertEqual(res96["ok"] as? Bool, true, "96k failed: \(res96)")
    let in96 = try XCTUnwrap((res96["inputDurationMs"] as? NSNumber)?.int64Value)
    let out96Ms = try XCTUnwrap((res96["durationMs"] as? NSNumber)?.int64Value)
    XCTAssertLessThanOrEqual(abs(out96Ms - in96), 500)
    let v96 = try verifyPlayableAacM4a(
      out96,
      expectedDurationMs: in96,
      expectedSampleRate: 48_000,
      expectedChannels: 2
    )
    XCTAssertGreaterThan(v96.rms, 0.01)
    XCTAssertLessThan(try Data(contentsOf: out96).count, flac96Bytes.count)
    XCTAssertEqual(try Data(contentsOf: flac96), flac96Bytes)

    // 88.2 kHz is a multiple of 44.1 kHz and must resample to 44.1 kHz.
    let flac88 = workDir.appendingPathComponent("hires_88k_24bit.flac")
    try writeSyntheticFlac(
      to: flac88,
      sampleRate: 88_200,
      channels: 2,
      bitsPerSample: 24,
      blocks: 43
    )
    let out88 = workDir.appendingPathComponent("hires_88k_out.m4a")
    let res88 = try invokeSync(
      method: "toAac",
      arguments: [
        "jobId": "ios-hires-88k",
        "inputPath": flac88.path,
        "outputPath": out88.path,
        "kbps": 256,
        "pauseOnLowBattery": false,
      ]
    )
    XCTAssertEqual(res88["ok"] as? Bool, true, "88.2k failed: \(res88)")
    let in88 = try XCTUnwrap((res88["inputDurationMs"] as? NSNumber)?.int64Value)
    _ = try verifyPlayableAacM4a(
      out88,
      expectedDurationMs: in88,
      expectedSampleRate: 44_100,
      expectedChannels: 2
    )
    assertNoStagedFiles()
  }

  func testMonoFlacAndAlacInputsEncodeCleanly() throws {
    let monoFlac = workDir.appendingPathComponent("mono_44k.flac")
    try writeSyntheticFlac(
      to: monoFlac,
      sampleRate: 44_100,
      channels: 1,
      bitsPerSample: 16,
      blocks: 22
    )
    let monoOut = workDir.appendingPathComponent("mono_out.m4a")
    let monoRes = try invokeSync(
      method: "toAac",
      arguments: [
        "jobId": "ios-mono",
        "inputPath": monoFlac.path,
        "outputPath": monoOut.path,
        "kbps": 320,
        "pauseOnLowBattery": false,
      ]
    )
    XCTAssertEqual(monoRes["ok"] as? Bool, true, "Mono FLAC failed: \(monoRes)")
    let monoInMs = try XCTUnwrap((monoRes["inputDurationMs"] as? NSNumber)?.int64Value)
    _ = try verifyPlayableAacM4a(
      monoOut,
      expectedDurationMs: monoInMs,
      expectedSampleRate: 44_100,
      expectedChannels: 1
    )

    // ALAC .m4a lossless source (3.0s realistic broadband stereo) -> AAC-LC 192 kbps.
    let alacURL = workDir.appendingPathComponent("source_alac.m4a")
    try writeSyntheticAlacM4a(to: alacURL, sampleRate: 44_100, channels: 2, durationSec: 3.0)
    let alacBytes = try Data(contentsOf: alacURL)
    let alacOut = workDir.appendingPathComponent("alac_out_192.m4a")
    let alacRes = try invokeSync(
      method: "toAac",
      arguments: [
        "jobId": "ios-alac-192",
        "inputPath": alacURL.path,
        "outputPath": alacOut.path,
        "kbps": 192,
        "pauseOnLowBattery": false,
      ]
    )
    XCTAssertEqual(alacRes["ok"] as? Bool, true, "ALAC failed: \(alacRes)")
    let alacInMs = try XCTUnwrap((alacRes["inputDurationMs"] as? NSNumber)?.int64Value)
    _ = try verifyPlayableAacM4a(
      alacOut,
      expectedDurationMs: alacInMs,
      expectedSampleRate: 44_100,
      expectedChannels: 2
    )
    XCTAssertLessThan(try Data(contentsOf: alacOut).count, alacBytes.count)
    XCTAssertEqual(try Data(contentsOf: alacURL), alacBytes)
    assertNoStagedFiles()
  }

  func testMidFlightCancelCleansStagedFileAndPreservesOriginal() throws {
    let longFlac = workDir.appendingPathComponent("long_12s.flac")
    try writeSyntheticFlac(
      to: longFlac,
      sampleRate: 44_100,
      channels: 2,
      bitsPerSample: 16,
      blocks: 130
    )
    let originalBytes = try Data(contentsOf: longFlac)
    let outURL = workDir.appendingPathComponent("cancelled_out.m4a")
    let jobId = "ios-cancel-mid"

    var cancelSent = false
    bridge.onChunkWrittenForTesting = { [weak self] id, _ in
      guard let self, id == jobId, !cancelSent else { return }
      cancelSent = true
      self.messenger.invoke(method: "cancel", arguments: ["jobId": jobId]) { _ in }
    }

    let res = try invokeSync(
      method: "toAac",
      arguments: [
        "jobId": jobId,
        "inputPath": longFlac.path,
        "outputPath": outURL.path,
        "kbps": 320,
        "pauseOnLowBattery": false,
      ]
    )

    XCTAssertEqual(res["ok"] as? Bool, false)
    XCTAssertEqual(res["cancelled"] as? Bool, true)
    XCTAssertEqual(res["code"] as? String, "cancelled")
    XCTAssertFalse(FileManager.default.fileExists(atPath: outURL.path))
    assertNoStagedFiles()
    XCTAssertEqual(try Data(contentsOf: longFlac), originalBytes)
  }

  func testLowBatteryPauseResumeHysteresisAndCancelWhilePaused() throws {
    let flacURL = workDir.appendingPathComponent("battery_source.flac")
    try writeSyntheticFlac(
      to: flacURL,
      sampleRate: 44_100,
      channels: 2,
      bitsPerSample: 16,
      blocks: 22
    )
    let originalBytes = try Data(contentsOf: flacURL)

    // 1. Unplugged 12% pauses, plugging in at 12% resumes immediately (D6).
    let stateLock = NSLock()
    var currentBattery = TranscodeBridge.BatterySnapshot(percent: 12, plugged: false, powerSave: false)
    bridge.batteryReader = {
      stateLock.lock()
      defer { stateLock.unlock() }
      return currentBattery
    }

    let status = try invokeSync(method: "batteryStatus", arguments: ["lowBatteryFloor": 15])
    XCTAssertEqual(status["percent"] as? Int, 12)
    XCTAssertEqual(status["plugged"] as? Bool, false)
    XCTAssertEqual(status["isLow"] as? Bool, true)

    let pausedExp = expectation(description: "paused on low battery")
    let resumedExp = expectation(description: "resumed on plug-in")
    let doneExp = expectation(description: "transcode done after resume")
    var pauseEvents: [(Bool, String?)] = []
    messenger.onPauseState = { id, paused, reason in
      guard id == "ios-batt-resume" else { return }
      pauseEvents.append((paused, reason))
      if paused { pausedExp.fulfill() } else { resumedExp.fulfill() }
    }

    let outResume = workDir.appendingPathComponent("battery_resumed.m4a")
    var resumeResult: [String: Any]?
    messenger.invoke(
      method: "toAac",
      arguments: [
        "jobId": "ios-batt-resume",
        "inputPath": flacURL.path,
        "outputPath": outResume.path,
        "kbps": 256,
        "pauseOnLowBattery": true,
        "lowBatteryFloor": 15,
      ]
    ) { value in
      resumeResult = value as? [String: Any]
      doneExp.fulfill()
    }

    wait(for: [pausedExp], timeout: 5)
    XCTAssertFalse(FileManager.default.fileExists(atPath: outResume.path))

    stateLock.lock()
    currentBattery = TranscodeBridge.BatterySnapshot(percent: 12, plugged: true, powerSave: false)
    stateLock.unlock()
    bridge.notifyBatteryChangedForTesting()

    wait(for: [resumedExp, doneExp], timeout: 15)
    XCTAssertEqual(resumeResult?["ok"] as? Bool, true)
    XCTAssertEqual(pauseEvents.first?.0, true)
    XCTAssertEqual(pauseEvents.first?.1, "low_battery")
    XCTAssertEqual(pauseEvents.last?.0, false)
    XCTAssertTrue(FileManager.default.fileExists(atPath: outResume.path))

    // 2. Low Power Mode pauses and cancel while paused aborts immediately.
    stateLock.lock()
    currentBattery = TranscodeBridge.BatterySnapshot(percent: 50, plugged: false, powerSave: true)
    stateLock.unlock()

    let saverPausedExp = expectation(description: "paused on power save")
    let saverDoneExp = expectation(description: "cancelled while paused")
    var saverReason: String?
    messenger.onPauseState = { id, paused, reason in
      guard id == "ios-batt-cancel", paused else { return }
      saverReason = reason
      saverPausedExp.fulfill()
    }

    let outCancel = workDir.appendingPathComponent("battery_cancelled.m4a")
    var cancelResult: [String: Any]?
    messenger.invoke(
      method: "toAac",
      arguments: [
        "jobId": "ios-batt-cancel",
        "inputPath": flacURL.path,
        "outputPath": outCancel.path,
        "kbps": 320,
        "pauseOnLowBattery": true,
        "lowBatteryFloor": 15,
      ]
    ) { value in
      cancelResult = value as? [String: Any]
      saverDoneExp.fulfill()
    }

    wait(for: [saverPausedExp], timeout: 5)
    XCTAssertEqual(saverReason, "battery_saver")
    messenger.invoke(method: "cancel", arguments: ["jobId": "ios-batt-cancel"]) { _ in }
    wait(for: [saverDoneExp], timeout: 5)

    XCTAssertEqual(cancelResult?["ok"] as? Bool, false)
    XCTAssertEqual(cancelResult?["cancelled"] as? Bool, true)
    XCTAssertEqual(cancelResult?["code"] as? String, "cancelled")
    XCTAssertFalse(FileManager.default.fileExists(atPath: outCancel.path))
    XCTAssertEqual(try Data(contentsOf: flacURL), originalBytes)
    assertNoStagedFiles()
  }

  func testFailureModesPreserveOriginalAndCleanStagedFiles() throws {
    let validFlac = workDir.appendingPathComponent("valid.flac")
    try writeSyntheticFlac(to: validFlac, sampleRate: 44_100, channels: 2, bitsPerSample: 16, blocks: 22)
    let validBytes = try Data(contentsOf: validFlac)

    // Unsupported bitrate
    for badKbps in [0, 128, 512] {
      let out = workDir.appendingPathComponent("bad_\(badKbps).m4a")
      let res = try invokeSync(
        method: "toAac",
        arguments: [
          "jobId": "bad-kbps-\(badKbps)",
          "inputPath": validFlac.path,
          "outputPath": out.path,
          "kbps": badKbps,
          "pauseOnLowBattery": false,
        ]
      )
      XCTAssertEqual(res["ok"] as? Bool, false)
      XCTAssertEqual(res["code"] as? String, "unsupported_bitrate")
      XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }

    // Same path
    let sameRes = try invokeSync(
      method: "toAac",
      arguments: [
        "jobId": "same-path",
        "inputPath": validFlac.path,
        "outputPath": validFlac.path,
        "kbps": 320,
        "pauseOnLowBattery": false,
      ]
    )
    XCTAssertEqual(sameRes["ok"] as? Bool, false)
    XCTAssertEqual(sameRes["code"] as? String, "same_path")
    XCTAssertEqual(try Data(contentsOf: validFlac), validBytes)

    // Missing input
    let missingRes = try invokeSync(
      method: "toAac",
      arguments: [
        "jobId": "missing",
        "inputPath": workDir.appendingPathComponent("missing.flac").path,
        "outputPath": workDir.appendingPathComponent("missing_out.m4a").path,
        "kbps": 320,
        "pauseOnLowBattery": false,
      ]
    )
    XCTAssertEqual(missingRes["ok"] as? Bool, false)
    XCTAssertEqual(missingRes["code"] as? String, "input_missing")

    // Corrupt non-audio file
    let corrupt = workDir.appendingPathComponent("corrupt.flac")
    let corruptBytes = Data("not-a-real-flac-file".utf8)
    try corruptBytes.write(to: corrupt)
    let corruptOut = workDir.appendingPathComponent("corrupt_out.m4a")
    let corruptRes = try invokeSync(
      method: "toAac",
      arguments: [
        "jobId": "corrupt",
        "inputPath": corrupt.path,
        "outputPath": corruptOut.path,
        "kbps": 320,
        "pauseOnLowBattery": false,
      ]
    )
    XCTAssertEqual(corruptRes["ok"] as? Bool, false)
    XCTAssertEqual(corruptRes["code"] as? String, "codec_error")
    XCTAssertFalse(FileManager.default.fileExists(atPath: corruptOut.path))
    XCTAssertEqual(try Data(contentsOf: corrupt), corruptBytes)

    // Simulated disk failure: unwritable target directory
    let readOnlyDir = workDir.appendingPathComponent("readonly_dir", isDirectory: true)
    try FileManager.default.createDirectory(at: readOnlyDir, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyDir.path)
    let diskOut = readOnlyDir.appendingPathComponent("blocked.m4a")
    let diskRes = try invokeSync(
      method: "toAac",
      arguments: [
        "jobId": "disk-fail",
        "inputPath": validFlac.path,
        "outputPath": diskOut.path,
        "kbps": 320,
        "pauseOnLowBattery": false,
      ]
    )
    XCTAssertEqual(diskRes["ok"] as? Bool, false)
    XCTAssertFalse(FileManager.default.fileExists(atPath: diskOut.path))
    XCTAssertEqual(try Data(contentsOf: validFlac), validBytes)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: readOnlyDir.path)

    // Verification catches duration mismatch (> 500 ms) and cleans up staged file
    let shortFlac = workDir.appendingPathComponent("short_300ms.flac")
    try writeSyntheticFlac(to: shortFlac, sampleRate: 44_100, channels: 2, bitsPerSample: 16, blocks: 3)
    let shortM4a = workDir.appendingPathComponent("short_300ms.m4a")
    let shortRes = try invokeSync(
      method: "toAac",
      arguments: [
        "jobId": "make-short",
        "inputPath": shortFlac.path,
        "outputPath": shortM4a.path,
        "kbps": 192,
        "pauseOnLowBattery": false,
      ]
    )
    XCTAssertEqual(shortRes["ok"] as? Bool, true)
    let shortM4aBytes = try Data(contentsOf: shortM4a)

    bridge.onBeforeVerifyForTesting = { stagedURL in
      try? shortM4aBytes.write(to: stagedURL, options: .atomic)
    }
    let mismatchOut = workDir.appendingPathComponent("mismatch_out.m4a")
    let mismatchRes = try invokeSync(
      method: "toAac",
      arguments: [
        "jobId": "duration-mismatch",
        "inputPath": validFlac.path,
        "outputPath": mismatchOut.path,
        "kbps": 320,
        "pauseOnLowBattery": false,
      ]
    )
    bridge.onBeforeVerifyForTesting = nil
    XCTAssertEqual(mismatchRes["ok"] as? Bool, false)
    XCTAssertEqual(mismatchRes["code"] as? String, "duration_mismatch")
    XCTAssertFalse(FileManager.default.fileExists(atPath: mismatchOut.path))
    XCTAssertEqual(try Data(contentsOf: validFlac), validBytes)
    assertNoStagedFiles()
  }

  func testConcurrentJobsSerializeCleanly() throws {
    let f1 = workDir.appendingPathComponent("track1.flac")
    let f2 = workDir.appendingPathComponent("track2.flac")
    let f3 = workDir.appendingPathComponent("track3.flac")
    for f in [f1, f2, f3] {
      try writeSyntheticFlac(to: f, sampleRate: 44_100, channels: 2, bitsPerSample: 16, blocks: 12)
    }

    let exp = expectation(description: "all 3 concurrent jobs complete")
    exp.expectedFulfillmentCount = 3
    let lock = NSLock()
    var completedOrder: [String] = []
    var outcomes: [[String: Any]] = []

    for (idx, src) in [f1, f2, f3].enumerated() {
      let id = "serial-\(idx + 1)"
      let out = workDir.appendingPathComponent("serial_\(idx + 1).m4a")
      messenger.invoke(
        method: "toAac",
        arguments: [
          "jobId": id,
          "inputPath": src.path,
          "outputPath": out.path,
          "kbps": 256,
          "pauseOnLowBattery": false,
        ]
      ) { value in
        lock.lock()
        completedOrder.append(id)
        if let map = value as? [String: Any] { outcomes.append(map) }
        lock.unlock()
        exp.fulfill()
      }
    }

    wait(for: [exp], timeout: 30)
    XCTAssertEqual(completedOrder, ["serial-1", "serial-2", "serial-3"])
    XCTAssertEqual(outcomes.count, 3)
    for map in outcomes {
      XCTAssertEqual(map["ok"] as? Bool, true)
    }
    assertNoStagedFiles()
  }

  /// 5.3 Q2.7: file.range's StreamConverter asks for `<hash>-<kbps>.m4a.part`
  /// beside the copies it keeps, then renames it to `.m4a` for the Mac's
  /// player. Every source rate a phone library holds, every tier.
  func testStreamConverterPartPathAcrossSourceRatesAndTiers() throws {
    let conv = workDir.appendingPathComponent("stream_converted", isDirectory: true)
    try FileManager.default.createDirectory(at: conv, withIntermediateDirectories: true)
    let sources: [(rate: Int, bits: Int, expectRate: Int)] = [
      (44_100, 16, 44_100), (48_000, 16, 48_000), (96_000, 24, 48_000),
      (176_400, 24, 44_100), (192_000, 24, 48_000),
    ]
    for src in sources {
      let flac = workDir.appendingPathComponent("stream_\(src.bits)_\(src.rate).flac")
      let blocks = Int((Double(src.rate) * 2.0 / 4096.0).rounded(.up))
      try writeSyntheticFlac(
        to: flac, sampleRate: src.rate, channels: 2, bitsPerSample: src.bits, blocks: blocks)
      let original = try Data(contentsOf: flac)
      for kbps in [320, 256, 192] {
        let final = conv.appendingPathComponent("0123456789abcdef0123-\(src.rate)-\(kbps).m4a")
        let part = URL(fileURLWithPath: final.path + ".part")
        let res = try invokeSync(
          method: "toAac",
          arguments: [
            "jobId": "tc-\(src.rate)-\(kbps)",
            "inputPath": flac.path,
            "outputPath": part.path,
            "kbps": kbps,
            "pauseOnLowBattery": true,
            "lowBatteryFloor": 15,
            "durationToleranceMs": 500,
          ]
        )
        XCTAssertEqual(res["ok"] as? Bool, true, "\(src.rate)/\(kbps): \(res)")
        XCTAssertEqual(res["outputPath"] as? String, part.path)
        let inMs = try XCTUnwrap((res["inputDurationMs"] as? NSNumber)?.int64Value)
        try FileManager.default.moveItem(at: part, to: final)
        let verified = try verifyPlayableAacM4a(
          final, expectedDurationMs: inMs, expectedSampleRate: src.expectRate, expectedChannels: 2)
        XCTAssertGreaterThan(verified.rms, 0.01)
        let staged = (try? FileManager.default.contentsOfDirectory(atPath: conv.path)) ?? []
        XCTAssertTrue(staged.allSatisfy { !$0.hasSuffix(".part.m4a") }, "staging left: \(staged)")
      }
      XCTAssertEqual(try Data(contentsOf: flac), original, "the original stays as it was")
    }
  }

  // MARK: - Helpers

  private func invokeSync(
    on targetMessenger: InProcessBinaryMessenger? = nil,
    method: String,
    arguments: Any?
  ) throws -> [String: Any] {
    let m = targetMessenger ?? messenger!
    let exp = expectation(description: method)
    var out: Any?
    m.invoke(method: method, arguments: arguments) { value in
      out = value
      exp.fulfill()
    }
    wait(for: [exp], timeout: 30)
    return try XCTUnwrap(out as? [String: Any], "Expected dictionary reply for \(method), got \(String(describing: out))")
  }

  private func assertNoStagedFiles() {
    let items = (try? FileManager.default.contentsOfDirectory(
      at: workDir,
      includingPropertiesForKeys: nil
    )) ?? []
    let staged = items.filter { $0.lastPathComponent.hasSuffix(".part.m4a") }
    XCTAssertTrue(staged.isEmpty, "Found leftover staged files: \(staged)")
  }

  private func verifyPlayableAacM4a(
    _ url: URL,
    expectedDurationMs: Int64,
    expectedSampleRate: Int,
    expectedChannels: Int
  ) throws -> (durationMs: Int64, rms: Double) {
    var ref: ExtAudioFileRef?
    XCTAssertEqual(ExtAudioFileOpenURL(url as CFURL, &ref), noErr)
    let file = try XCTUnwrap(ref)
    defer { ExtAudioFileDispose(file) }

    var fmt = AudioStreamBasicDescription()
    var fmtSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    XCTAssertEqual(ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &fmtSize, &fmt), noErr)
    XCTAssertEqual(fmt.mFormatID, kAudioFormatMPEG4AAC)
    XCTAssertEqual(Int(fmt.mSampleRate.rounded()), expectedSampleRate)
    XCTAssertEqual(Int(fmt.mChannelsPerFrame), expectedChannels)

    let bytesPerFrame = UInt32(expectedChannels * MemoryLayout<Float>.size)
    var pcmFmt = AudioStreamBasicDescription(
      mSampleRate: fmt.mSampleRate,
      mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
      mBytesPerPacket: bytesPerFrame,
      mFramesPerPacket: 1,
      mBytesPerFrame: bytesPerFrame,
      mChannelsPerFrame: UInt32(expectedChannels),
      mBitsPerChannel: 32,
      mReserved: 0
    )
    XCTAssertEqual(
      ExtAudioFileSetProperty(
        file,
        kExtAudioFileProperty_ClientDataFormat,
        UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
        &pcmFmt
      ),
      noErr
    )

    var totalFrames: Int64 = 0
    var sumSquares = 0.0
    var totalSamples: Int64 = 0
    var buf = [Float](repeating: 0, count: 4096 * expectedChannels)
    buf.withUnsafeMutableBytes { raw in
      guard let base = raw.baseAddress else { return }
      while true {
        var count: UInt32 = 4096
        var abl = AudioBufferList(
          mNumberBuffers: 1,
          mBuffers: AudioBuffer(
            mNumberChannels: UInt32(expectedChannels),
            mDataByteSize: count * bytesPerFrame,
            mData: base
          )
        )
        let st = ExtAudioFileRead(file, &count, &abl)
        XCTAssertEqual(st, noErr)
        if count == 0 { break }
        totalFrames += Int64(count)
        let n = Int(count) * expectedChannels
        let floats = base.assumingMemoryBound(to: Float.self)
        for i in 0..<n {
          let v = Double(floats[i])
          sumSquares += v * v
        }
        totalSamples += Int64(n)
      }
    }

    let decodedMs = Int64((Double(totalFrames) * 1000.0 / fmt.mSampleRate).rounded())
    XCTAssertLessThanOrEqual(abs(decodedMs - expectedDurationMs), 500)
    let rms = totalSamples > 0 ? sqrt(sumSquares / Double(totalSamples)) : 0.0
    return (decodedMs, rms)
  }

  private func writeSyntheticAlacM4a(
    to url: URL,
    sampleRate: Int,
    channels: Int,
    durationSec: Double
  ) throws {
    let totalFrames = Int(Double(sampleRate) * durationSec)
    var alacFmt = AudioStreamBasicDescription(
      mSampleRate: Double(sampleRate),
      mFormatID: kAudioFormatAppleLossless,
      mFormatFlags: 1, // 16-bit source depth
      mBytesPerPacket: 0,
      mFramesPerPacket: 4096,
      mBytesPerFrame: 0,
      mChannelsPerFrame: UInt32(channels),
      mBitsPerChannel: 0,
      mReserved: 0
    )
    var outRef: ExtAudioFileRef?
    XCTAssertEqual(
      ExtAudioFileCreateWithURL(
        url as CFURL,
        kAudioFileM4AType,
        &alacFmt,
        nil,
        AudioFileFlags.eraseFile.rawValue,
        &outRef
      ),
      noErr
    )
    let outFile = try XCTUnwrap(outRef)
    defer { ExtAudioFileDispose(outFile) }

    let bytesPerFrame = UInt32(channels * MemoryLayout<Int16>.size)
    var pcmFmt = AudioStreamBasicDescription(
      mSampleRate: Double(sampleRate),
      mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
      mBytesPerPacket: bytesPerFrame,
      mFramesPerPacket: 1,
      mBytesPerFrame: bytesPerFrame,
      mChannelsPerFrame: UInt32(channels),
      mBitsPerChannel: 16,
      mReserved: 0
    )
    XCTAssertEqual(
      ExtAudioFileSetProperty(
        outFile,
        kExtAudioFileProperty_ClientDataFormat,
        UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
        &pcmFmt
      ),
      noErr
    )

    var samples = [Int16](repeating: 0, count: totalFrames * channels)
    var rng: UInt64 = 0x9E37_79B9_7F4A_7C15
    for f in 0..<totalFrames {
      let t = Double(f) / Double(sampleRate)
      for ch in 0..<channels {
        rng = rng &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        let noise = Double(Int16(bitPattern: UInt16(truncatingIfNeeded: rng >> 48))) / 32_768.0
        let freq = ch == 0 ? 440.0 : 554.37
        let tone = sin(2.0 * Double.pi * freq * t) * 0.45
        let mixed = max(-0.95, min(0.95, tone + noise * 0.45))
        samples[f * channels + ch] = Int16(mixed * 28_000.0)
      }
    }
    samples.withUnsafeMutableBytes { raw in
      var abl = AudioBufferList(
        mNumberBuffers: 1,
        mBuffers: AudioBuffer(
          mNumberChannels: UInt32(channels),
          mDataByteSize: UInt32(totalFrames) * bytesPerFrame,
          mData: raw.baseAddress
        )
      )
      XCTAssertEqual(ExtAudioFileWrite(outFile, UInt32(totalFrames), &abl), noErr)
    }
  }

  /// Writes a real RFC 9639-compliant verbatim FLAC file (decodable by Apple
  /// Core Audio, TinyTag, and ffmpeg) with optional Vorbis Comments and
  /// embedded METADATA_BLOCK_PICTURE PNG artwork.
  private func writeSyntheticFlac(
    to url: URL,
    sampleRate: Int,
    channels: Int,
    bitsPerSample: Int,
    blocks: Int,
    vorbisComments: [String] = [],
    embeddedPng: Data? = nil
  ) throws {
    let blockSize = 4096
    let totalSamples = UInt64(blocks * blockSize)
    var out = Data("fLaC".utf8)

    var extraBlocks: [(type: UInt8, body: Data)] = []
    if !vorbisComments.isEmpty {
      var vc = Data()
      let vendor = Data("MaiAnTest".utf8)
      appendUInt32LE(&vc, UInt32(vendor.count))
      vc.append(vendor)
      appendUInt32LE(&vc, UInt32(vorbisComments.count))
      for comment in vorbisComments {
        let b = Data(comment.utf8)
        appendUInt32LE(&vc, UInt32(b.count))
        vc.append(b)
      }
      extraBlocks.append((4, vc))
    }
    if let png = embeddedPng {
      var pic = Data()
      appendUInt32BE(&pic, 3) // Cover (front)
      let mime = Data("image/png".utf8)
      appendUInt32BE(&pic, UInt32(mime.count))
      pic.append(mime)
      appendUInt32BE(&pic, 0) // description
      appendUInt32BE(&pic, 1) // width
      appendUInt32BE(&pic, 1) // height
      appendUInt32BE(&pic, 24) // color depth
      appendUInt32BE(&pic, 0) // colors
      appendUInt32BE(&pic, UInt32(png.count))
      pic.append(png)
      extraBlocks.append((6, pic))
    }

    // STREAMINFO block (type 0, length 34)
    let streamInfoLast: UInt8 = extraBlocks.isEmpty ? 0x80 : 0x00
    out.append(contentsOf: [streamInfoLast, 0x00, 0x00, 34])
    var si = Data(count: 34)
    si[0] = UInt8((blockSize >> 8) & 0xFF)
    si[1] = UInt8(blockSize & 0xFF)
    si[2] = UInt8((blockSize >> 8) & 0xFF)
    si[3] = UInt8(blockSize & 0xFF)
    let packed: UInt64 =
      (UInt64(sampleRate) << 44)
      | (UInt64(channels - 1) << 41)
      | (UInt64(bitsPerSample - 1) << 36)
      | (totalSamples & 0xF_FFFF_FFFF)
    for i in 0..<8 {
      si[10 + i] = UInt8((packed >> (56 - i * 8)) & 0xFF)
    }
    out.append(si)

    for (idx, block) in extraBlocks.enumerated() {
      let isLast = idx == extraBlocks.count - 1
      let header0: UInt8 = (isLast ? 0x80 : 0x00) | (block.type & 0x7F)
      let len = block.body.count
      out.append(contentsOf: [
        header0,
        UInt8((len >> 16) & 0xFF),
        UInt8((len >> 8) & 0xFF),
        UInt8(len & 0xFF),
      ])
      out.append(block.body)
    }

    let rateCode: UInt8
    switch sampleRate {
    case 44_100: rateCode = 0x9
    case 48_000: rateCode = 0xA
    case 88_200: rateCode = 0x1
    case 96_000: rateCode = 0xB
    case 176_400: rateCode = 0x2
    case 192_000: rateCode = 0x3
    default: rateCode = 0x9
    }
    let bpsCode: UInt8 = bitsPerSample == 24 ? 0x6 : 0x4
    let chCode: UInt8 = UInt8(channels - 1)
    let scale = bitsPerSample == 24 ? 3_500_000.0 : 12_000.0
    let bytesPerSample = bitsPerSample / 8

    for blockIndex in 0..<blocks {
      var frame = Data()
      frame.append(0xFF)
      frame.append(0xF8) // sync + fixed blocksize
      frame.append((0xC << 4) | rateCode) // 4096 samples + sample rate code
      frame.append((chCode << 4) | (bpsCode << 1))
      appendFlacUtf8Number(&frame, UInt64(blockIndex))
      let crc8 = flacCrc8(frame)
      frame.append(crc8)

      for ch in 0..<channels {
        frame.append(0x02) // verbatim subframe header (00000010)
        let freq = ch == 0 ? 440.0 : 554.37
        for i in 0..<blockSize {
          let sampleIdx = blockIndex * blockSize + i
          let v = Int32(sin(2.0 * Double.pi * freq * Double(sampleIdx) / Double(sampleRate)) * scale)
          if bytesPerSample == 3 {
            frame.append(UInt8((v >> 16) & 0xFF))
            frame.append(UInt8((v >> 8) & 0xFF))
            frame.append(UInt8(v & 0xFF))
          } else {
            frame.append(UInt8((v >> 8) & 0xFF))
            frame.append(UInt8(v & 0xFF))
          }
        }
      }

      let crc16 = flacCrc16(frame)
      frame.append(UInt8((crc16 >> 8) & 0xFF))
      frame.append(UInt8(crc16 & 0xFF))
      out.append(frame)
    }

    try out.write(to: url, options: .atomic)
  }

  private func appendUInt32LE(_ data: inout Data, _ value: UInt32) {
    data.append(UInt8(value & 0xFF))
    data.append(UInt8((value >> 8) & 0xFF))
    data.append(UInt8((value >> 16) & 0xFF))
    data.append(UInt8((value >> 24) & 0xFF))
  }

  private func appendUInt32BE(_ data: inout Data, _ value: UInt32) {
    data.append(UInt8((value >> 24) & 0xFF))
    data.append(UInt8((value >> 16) & 0xFF))
    data.append(UInt8((value >> 8) & 0xFF))
    data.append(UInt8(value & 0xFF))
  }

  private func appendFlacUtf8Number(_ data: inout Data, _ value: UInt64) {
    if value < 0x80 {
      data.append(UInt8(value))
    } else if value < 0x800 {
      data.append(UInt8(0xC0 | (value >> 6)))
      data.append(UInt8(0x80 | (value & 0x3F)))
    } else {
      data.append(UInt8(0xE0 | (value >> 12)))
      data.append(UInt8(0x80 | ((value >> 6) & 0x3F)))
      data.append(UInt8(0x80 | (value & 0x3F)))
    }
  }

  private func flacCrc8(_ data: Data) -> UInt8 {
    var crc: UInt8 = 0
    for byte in data {
      crc ^= byte
      for _ in 0..<8 {
        crc = (crc & 0x80) != 0 ? ((crc << 1) ^ 0x07) : (crc << 1)
      }
    }
    return crc
  }

  private func flacCrc16(_ data: Data) -> UInt16 {
    var crc: UInt16 = 0
    for byte in data {
      crc ^= UInt16(byte) << 8
      for _ in 0..<8 {
        crc = (crc & 0x8000) != 0 ? ((crc << 1) ^ 0x8005) : (crc << 1)
      }
    }
    return crc
  }

  private static let tinyPng = Data(
    base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZsAAAAASUVORK5CYII="
  )!
}

// A second confirmation on the same album shares the existing execution request.
final class DirectGrantTests: XCTestCase {
  private final class Messenger: NSObject, FlutterBinaryMessenger {
    var handlers: [String: FlutterBinaryMessageHandler] = [:]
    func send(onChannel channel: String, message: Data?) {}
    func send(onChannel channel: String, message: Data?, binaryReply callback: FlutterBinaryReply? = nil) {}
    func setMessageHandlerOnChannel(_ channel: String, binaryMessageHandler handler: FlutterBinaryMessageHandler? = nil) -> FlutterBinaryMessengerConnection {
      handlers[channel] = handler
      return 1
    }
    func cleanUpConnection(_ connection: FlutterBinaryMessengerConnection) {}
  }

  @MainActor func testSecondConfirmationJoinsTheRunningAlbumGrant() throws {
    let messenger = Messenger()
    let downloads = DirectDownloads()
    downloads.install(on: messenger)
    let handler = try XCTUnwrap(messenger.handlers["mai_an/direct_downloads"])
    let codec = FlutterStandardMethodCodec.sharedInstance()
    var replies: [Int: Bool] = [:]
    let replied = expectation(description: "every start replies")
    replied.expectedFulfillmentCount = 4
    func start(_ job: Int, handle: Int, queue: Bool) {
      let call = FlutterMethodCall(methodName: "start",
        arguments: ["handle": handle, "id": job, "size": 8_041_737, "queue": queue])
      handler(codec.encode(call)) { data in
        replies[job] = data.flatMap { codec.decodeEnvelope($0) as? Bool }
        replied.fulfill()
      }
    }
    func executions() -> Int {
      let jobs = Mirror(reflecting: downloads).children.first { $0.label == "jobs" }?.value
      return (jobs as? [String: Any])?.count ?? -1
    }
    start(1, handle: 9_001, queue: true)
    XCTAssertEqual(executions(), 1, "the first album confirmation requests execution")
    start(2, handle: 9_001, queue: true)
    XCTAssertEqual(executions(), 1, "a second confirmation for the running album joins its request")
    start(3, handle: 9_002, queue: true)
    XCTAssertEqual(executions(), 2, "another engine session gets its own request")
    start(4, handle: 9_001, queue: false)
    XCTAssertEqual(executions(), 3, "a single-file request stays separate")
    wait(for: [replied], timeout: 10)
    XCTAssertEqual(replies.count, 4, "every start replies once")
    print("DirectGrantTests replies \(replies.sorted { $0.key < $1.key }) executions=\(executions())")
  }
}

final class CoreHapticsTests: XCTestCase {
  func testParseStepsClampsStrengthScaleDelayAndCount() {
    let raw: [[Any]] = [
      ["click", 1.5, -10],
      ["thud", 0.5, 2500],
      ["malformed"],
    ]
    let steps = HapticsPlayer.parseSteps(raw, strength: 0.01)
    XCTAssertEqual(steps.count, 2)
    XCTAssertEqual(steps[0].primitive, "click")
    XCTAssertEqual(steps[0].scale, 0.075, accuracy: 0.001)
    XCTAssertEqual(steps[0].delayMs, 0)
    XCTAssertEqual(steps[1].primitive, "thud")
    XCTAssertEqual(steps[1].scale, 0.025, accuracy: 0.001)
    XCTAssertEqual(steps[1].delayMs, 1000)
  }

  func testBuildPatternComponentsMapsAllPrimitivesAndDelays() {
    let success = HapticsPlayer.parseSteps([
      ["slow_rise", 0.6, 0],
      ["click", 1.0, 30],
    ], strength: 1.0)
    let (events, curves) = HapticsPlayer.buildPatternComponents(steps: success)
    XCTAssertEqual(events.count, 2)
    XCTAssertEqual(curves.count, 2, "slow_rise adds intensity and sharpness ramps")
    XCTAssertEqual(events[0].relativeTime, 0, accuracy: 0.001)
    XCTAssertEqual(events[1].relativeTime, 0.140, accuracy: 0.001, "click follows slow_rise + 30ms")

    let allPrimitives = HapticsPlayer.parseSteps([
      ["low_tick", 1.0, 0],
      ["tick", 1.0, 10],
      ["click", 1.0, 10],
      ["thud", 1.0, 10],
      ["quick_rise", 1.0, 10],
      ["quick_fall", 1.0, 10],
      ["spin", 1.0, 10],
    ], strength: 0.8)
    let (allEvents, allCurves) = HapticsPlayer.buildPatternComponents(steps: allPrimitives)
    // 4 transients + 2 continuous + 3 spin transients = 9 events
    XCTAssertEqual(allEvents.count, 9)
    // quick_rise (2) + quick_fall (2) = 4 parameter curves
    XCTAssertEqual(allCurves.count, 4)
  }

  func testPluginHandlesPlayMethodOnHapticsChannel() {
    let plugin = MaianPcmPlugin()
    let validReply = expectation(description: "valid play")
    plugin.handle(FlutterMethodCall(methodName: "play", arguments: [
      "steps": [["click", 0.7, 0], ["click", 1.0, 70]],
      "strength": 0.9,
    ])) { value in
      XCTAssertEqual(value as? Bool, true)
      validReply.fulfill()
    }
    let emptyReply = expectation(description: "empty play")
    plugin.handle(FlutterMethodCall(methodName: "play", arguments: [
      "steps": [],
      "strength": 1.0,
    ])) { value in
      XCTAssertEqual(value as? Bool, false)
      emptyReply.fulfill()
    }
    wait(for: [validReply, emptyReply], timeout: 2)
  }
}

final class FriendLinksTests: XCTestCase {
  private final class RecordingMessenger: NSObject, FlutterBinaryMessenger {
    var handlers: [String: FlutterBinaryMessageHandler] = [:]
    var sent: [(String, Data?)] = []
    func send(onChannel channel: String, message: Data?) {
      sent.append((channel, message))
    }
    func send(onChannel channel: String, message: Data?, binaryReply callback: FlutterBinaryReply? = nil) {
      sent.append((channel, message))
      callback?(nil)
    }
    func setMessageHandlerOnChannel(_ channel: String, binaryMessageHandler handler: FlutterBinaryMessageHandler? = nil) -> FlutterBinaryMessengerConnection {
      handlers[channel] = handler
      return 1
    }
    func cleanUpConnection(_ connection: FlutterBinaryMessengerConnection) {}
  }

  override func setUp() {
    super.setUp()
    FriendLinks.reset()
  }

  override func tearDown() {
    FriendLinks.reset()
    super.tearDown()
  }

  private func invokeTake(
    handler: FlutterBinaryMessageHandler,
    codec: FlutterStandardMethodCodec
  ) -> String? {
    var out: String?
    let exp = expectation(description: "take")
    handler(codec.encode(FlutterMethodCall(methodName: "take", arguments: nil))) { data in
      out = data.flatMap { codec.decodeEnvelope($0) as? String }
      exp.fulfill()
    }
    wait(for: [exp], timeout: 1)
    return out
  }

  func testColdLaunchBeforeAttachNotifiesAndDrainsOnce() throws {
    let messenger = RecordingMessenger()
    let codec = FlutterStandardMethodCodec.sharedInstance()

    XCTAssertTrue(FriendLinks.receive(URL(string: "maian://friend?i=first")!))
    XCTAssertTrue(FriendLinks.receive(URL(string: "MAIAN://FRIEND?i=second")!))

    FriendLinks.attach(messenger)
    let handler = try XCTUnwrap(messenger.handlers["mai_an/friend_links"])

    XCTAssertEqual(messenger.sent.count, 1)
    XCTAssertEqual(messenger.sent[0].0, "mai_an/friend_links")
    let pendingCall = codec.decodeMethodCall(try XCTUnwrap(messenger.sent[0].1))
    XCTAssertEqual(pendingCall.method, "pending")
    XCTAssertNil(pendingCall.arguments)

    XCTAssertEqual(invokeTake(handler: handler, codec: codec), "MAIAN://FRIEND?i=second")
    XCTAssertNil(invokeTake(handler: handler, codec: codec), "cold-start link is taken once")
  }

  func testWarmLaunchFilteringLengthCapAndUnknownMethod() throws {
    let messenger = RecordingMessenger()
    let codec = FlutterStandardMethodCodec.sharedInstance()
    FriendLinks.attach(messenger)
    let handler = try XCTUnwrap(messenger.handlers["mai_an/friend_links"])
    XCTAssertTrue(messenger.sent.isEmpty)

    // Non-friend URLs (including maian://pair) are ignored and never notify.
    XCTAssertFalse(FriendLinks.receive(URL(string: "maian://pair?host=127.0.0.1")!))
    XCTAssertFalse(FriendLinks.receive(URL(string: "https://example.com/friend")!))
    XCTAssertFalse(FriendLinks.receive(URL(string: "maian://other?x=1")!))
    XCTAssertTrue(messenger.sent.isEmpty)
    XCTAssertNil(invokeTake(handler: handler, codec: codec))

    // Warm link notifies `pending` without embedding the token, and `take` drains it.
    XCTAssertTrue(FriendLinks.receive(URL(string: "maian://friend?i=warm")!))
    XCTAssertEqual(messenger.sent.count, 1)
    let warmCall = codec.decodeMethodCall(try XCTUnwrap(messenger.sent[0].1))
    XCTAssertEqual(warmCall.method, "pending")
    XCTAssertNil(warmCall.arguments)
    XCTAssertEqual(invokeTake(handler: handler, codec: codec), "maian://friend?i=warm")
    XCTAssertNil(invokeTake(handler: handler, codec: codec))

    // Exact maxLength (32768) is preserved; 32769 is delivered as empty damaged marker.
    let prefix = "maian://friend?i="
    let exact = prefix + String(repeating: "a", count: FriendLinks.maxLength - prefix.count)
    XCTAssertEqual(exact.count, FriendLinks.maxLength)
    XCTAssertTrue(FriendLinks.receive(URL(string: exact)!))
    XCTAssertEqual(invokeTake(handler: handler, codec: codec), exact)

    let huge = exact + "a"
    XCTAssertEqual(huge.count, FriendLinks.maxLength + 1)
    XCTAssertTrue(FriendLinks.receive(URL(string: huge)!))
    XCTAssertEqual(invokeTake(handler: handler, codec: codec), "")

    // Unknown method returns FlutterMethodNotImplemented.
    let unknownExp = expectation(description: "unknown method")
    handler(codec.encode(FlutterMethodCall(methodName: "bogus", arguments: nil))) { data in
      XCTAssertNil(data, "FlutterMethodNotImplemented encodes as nil envelope")
      unknownExp.fulfill()
    }
    wait(for: [unknownExp], timeout: 1)
  }
}

final class FriendNotificationsAndShareTests: XCTestCase {
  override func setUp() {
    super.setUp()
    UserDefaults.standard.removeObject(forKey: MaianNotifications.pendingRepliesKey)
  }

  override func tearDown() {
    UserDefaults.standard.removeObject(forKey: MaianNotifications.pendingRepliesKey)
    super.tearDown()
  }

  func testReplyNotificationRequestBuildsTextInputAction() throws {
    let (msgReq, msgCat) = MaianNotifications.request(
      id: "alert.friend:msg", title: "Chris", body: "Check this out",
      navigate: "together", actionLabel: "", actionTarget: "", sound: true,
      replyTo: "friend-id-1")
    XCTAssertEqual(msgReq.content.userInfo[MaianNotifications.replyKey] as? String, "friend-id-1")
    XCTAssertEqual(msgReq.content.categoryIdentifier, "maian.action.reply")
    let msgCategory = try XCTUnwrap(msgCat)
    XCTAssertEqual(msgCategory.identifier, "maian.action.reply")
    XCTAssertEqual(msgCategory.actions.count, 1)
    let replyAction = try XCTUnwrap(msgCategory.actions.first as? UNTextInputNotificationAction)
    XCTAssertEqual(replyAction.identifier, MaianNotifications.replyAction)
    XCTAssertEqual(replyAction.title, "Reply")
    XCTAssertEqual(replyAction.options, [])
    XCTAssertEqual(replyAction.textInputButtonTitle, "Send")
    XCTAssertEqual(replyAction.textInputPlaceholder, "Message")

    // Song card with both an action button (Play) and Reply text input.
    let (songReq, songCat) = MaianNotifications.request(
      id: "alert.friend:song", title: "Chris shared a song", body: "Track",
      navigate: "together", actionLabel: "Play", actionTarget: "together:play:1",
      sound: false, replyTo: "friend-id-1")
    XCTAssertEqual(songReq.content.categoryIdentifier, "maian.action.Play.reply")
    let songCategory = try XCTUnwrap(songCat)
    XCTAssertEqual(songCategory.actions.count, 2)
    XCTAssertEqual(songCategory.actions[0].identifier, MaianNotifications.navigateAction)
    XCTAssertEqual(songCategory.actions[0].options, [.foreground])
    XCTAssertTrue(songCategory.actions[1] is UNTextInputNotificationAction)

    // Plain card without action or replyTo has no category.
    let (plainReq, plainCat) = MaianNotifications.request(
      id: "alert.plain", title: "Note", body: "Hello",
      navigate: "home", actionLabel: "", actionTarget: "", sound: false)
    XCTAssertEqual(plainReq.content.categoryIdentifier, "")
    XCTAssertNil(plainCat)
  }

  func testTakePendingRepliesDrainsUserDefaultsOnce() {
    UserDefaults.standard.set(["id1\nHello", "id2\nNice track"], forKey: MaianNotifications.pendingRepliesKey)

    let first = expectation(description: "first takePendingReplies")
    let handled1 = MaianNotifications.shared.handle(
      FlutterMethodCall(methodName: "takePendingReplies", arguments: nil)
    ) { value in
      XCTAssertEqual(value as? [String], ["id1\nHello", "id2\nNice track"])
      first.fulfill()
    }
    XCTAssertTrue(handled1)

    let second = expectation(description: "second takePendingReplies")
    let handled2 = MaianNotifications.shared.handle(
      FlutterMethodCall(methodName: "takePendingReplies", arguments: nil)
    ) { value in
      XCTAssertEqual(value as? [String], [])
      second.fulfill()
    }
    XCTAssertTrue(handled2)
    wait(for: [first, second], timeout: 2)
  }

  @MainActor
  func testShareTextRejectsEmptyString() {
    let exp = expectation(description: "share empty text")
    FileShare.share(text: "") { ok in
      XCTAssertFalse(ok)
      exp.fulfill()
    }
    wait(for: [exp], timeout: 2)
  }
}
