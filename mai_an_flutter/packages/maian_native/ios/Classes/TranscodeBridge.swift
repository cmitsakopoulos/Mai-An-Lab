import AudioToolbox
import AVFoundation
import CoreMedia
import Flutter
import Foundation
import UIKit

/// Search 5.2 (item 62 / C3): on-device file-to-file AAC-LC (.m4a) transcoder
/// over Apple AudioToolbox (`ExtAudioFile` + `AudioConverter`).
///
/// Guarantees:
/// - Strictly serialized on a single background queue (one file at a time, FIFO).
/// - Supported local AAC-LC bitrates: 192, 256, 320 kbps (default 320).
/// - Decodes FLAC (16/24-bit, up to 192 kHz), WAV, AIFF, ALAC, MP3, and AAC
///   via Core Audio, resampling > 48 kHz cleanly (88.2/176.4 -> 44.1 kHz,
///   96/192 -> 48 kHz) and downmixing > 2ch -> stereo.
/// - Writes to a staged sibling temp file (`<dir>/.<name>.<jobId>.part.m4a`),
///   verifies AAC-LC format, real PCM decoding, and duration within
///   `defaultDurationToleranceMs` (500 ms) before atomic promotion to `outputPath`.
/// - Never modifies or deletes `inputPath`; caller removes input only after `ok`.
/// - Deletes staged files on failure, invalid output, or cancellation.
/// - Pauses on unplugged low battery (<= floor or Low Power Mode) and resumes
///   immediately when plugged in or recovered above floor + hysteresis.
/// - Never encodes FLAC locally (Apple AudioToolbox decodes FLAC but provides
///   no FLAC encoder) and never silently relabels ALAC/AAC bytes as FLAC.
public final class TranscodeBridge: NSObject, FlutterPlugin {
  public static let channelName = "mai_an/transcode"
  public static let defaultKbps = 320
  public static let defaultLowBatteryFloor = 15
  public static let batteryResumeHysteresis = 2
  public static let defaultDurationToleranceMs: Int64 = 500
  public static let allowedBitratesKbps: Set<Int> = [192, 256, 320]

  public static let shared = TranscodeBridge()

  private static let standardAacRates = [
    8_000, 11_025, 12_000, 16_000, 22_050, 24_000, 32_000, 44_100, 48_000,
  ]
  private static let progressIntervalSec: TimeInterval = 0.15
  private static let batteryPollIntervalSec: TimeInterval = 2.0
  private static let framesPerChunk: UInt32 = 4096

  internal struct BatterySnapshot: Equatable {
    let percent: Int?
    let plugged: Bool
    let powerSave: Bool
  }

  private struct VerifiedAudio {
    let durationMs: Int64
    let decodedDurationMs: Int64
    let decodedFrames: Int64
    let sampleRate: Int
    let channels: Int
  }

  private struct TranscodeError: Error {
    let code: String
    let message: String
    let durationMs: Int64?
    let inputDurationMs: Int64?
    let cancelled: Bool

    init(
      code: String,
      message: String,
      durationMs: Int64? = nil,
      inputDurationMs: Int64? = nil,
      cancelled: Bool = false
    ) {
      self.code = code
      self.message = message
      self.durationMs = durationMs
      self.inputDurationMs = inputDurationMs
      self.cancelled = cancelled
    }
  }

  private final class ActiveJob {
    let jobId: String
    private let stateLock = NSLock()
    private var _cancelled = false
    let wakeCondition = NSCondition()

    init(jobId: String) {
      self.jobId = jobId
    }

    var isCancelled: Bool {
      stateLock.lock()
      defer { stateLock.unlock() }
      return _cancelled
    }

    func cancel() {
      stateLock.lock()
      _cancelled = true
      stateLock.unlock()
      wake()
    }

    func wake() {
      wakeCondition.lock()
      wakeCondition.broadcast()
      wakeCondition.unlock()
    }
  }

  private let workerQueue = DispatchQueue(label: "lab.maian.transcode", qos: .utility)
  private let jobsLock = NSLock()
  private var cancelledJobs = Set<String>()
  private var activeJob: ActiveJob?
  private var jobCounter: Int64 = 0
  private var channel: FlutterMethodChannel?

  /// Injectable battery reader for deterministic tests (Simulator reports -1).
  internal var batteryReader: (() -> BatterySnapshot)?

  /// Optional test hook invoked just before Phase 2 verification runs.
  internal var onBeforeVerifyForTesting: ((URL) -> Void)?

  /// Optional test hook invoked on each chunk write (for deterministic cancel tests).
  internal var onChunkWrittenForTesting: ((String, Double) -> Void)?

  internal override init() {
    super.init()
  }

  @discardableResult
  public static func install(on messenger: FlutterBinaryMessenger) -> TranscodeBridge {
    let bridge = shared
    bridge.attach(to: messenger)
    return bridge
  }

  public static func register(with registrar: FlutterPluginRegistrar) {
    _ = install(on: registrar.messenger())
  }

  internal func attach(to messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: Self.channelName, binaryMessenger: messenger)
    jobsLock.lock()
    channel = ch
    jobsLock.unlock()
    ch.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "toAac":
      handleToAac(call, result: result)
    case "cancel":
      let args = call.arguments as? [String: Any]
      let jobId = args?["jobId"] as? String
      result(requestCancel(jobId: jobId))
    case "batteryStatus":
      let args = call.arguments as? [String: Any]
      let floor = (args?["lowBatteryFloor"] as? NSNumber)?.intValue
        ?? Self.defaultLowBatteryFloor
      let snap = readBatterySnapshot()
      let isLow = Self.shouldPauseForBattery(snap, floor: floor, currentlyPaused: false)
      result([
        "percent": snap.percent as Any? ?? NSNull(),
        "plugged": snap.plugged,
        "powerSave": snap.powerSave,
        "isLow": isLow,
      ])
    case "capabilities":
      result(Self.probeRuntimeCapabilities())
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  internal func notifyBatteryChangedForTesting() {
    jobsLock.lock()
    let job = activeJob
    jobsLock.unlock()
    job?.wake()
  }

  // MARK: - Method handling

  private func handleToAac(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let args = call.arguments as? [String: Any] else {
      result(Self.failureMap(
        code: "invalid_arguments",
        reason: "Expected argument map for toAac."
      ))
      return
    }

    let rawJobId = (args["jobId"] as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let jobId: String
    if let rawJobId, !rawJobId.isEmpty {
      jobId = rawJobId
    } else {
      jobsLock.lock()
      jobCounter += 1
      jobId = "job-\(jobCounter)"
      jobsLock.unlock()
    }

    let inputPath = (args["inputPath"] as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let outputPath = (args["outputPath"] as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let kbps = (args["kbps"] as? NSNumber)?.intValue ?? Self.defaultKbps
    let pauseOnLowBattery = (args["pauseOnLowBattery"] as? Bool) ?? true
    let rawFloor = (args["lowBatteryFloor"] as? NSNumber)?.intValue
      ?? Self.defaultLowBatteryFloor
    let lowBatteryFloor = max(0, min(95, rawFloor))
    let rawTolerance = (args["durationToleranceMs"] as? NSNumber)?.int64Value
      ?? Self.defaultDurationToleranceMs
    let durationToleranceMs = max(0, rawTolerance)
    let rawTimeout = (args["lowBatteryPauseTimeoutMs"] as? NSNumber)?.int64Value
    let lowBatteryTimeoutMs: Int64? = (rawTimeout ?? 0) > 0 ? rawTimeout : nil

    if !Self.allowedBitratesKbps.contains(kbps) {
      result(Self.failureMap(
        code: "unsupported_bitrate",
        reason: "Unsupported AAC bitrate \(kbps) kbps (supported: 192, 256, 320)."
      ))
      return
    }

    if inputPath.isEmpty || outputPath.isEmpty {
      result(Self.failureMap(
        code: "input_missing",
        reason: "Both inputPath and outputPath are required."
      ))
      return
    }

    workerQueue.async { [weak self] in
      guard let self else {
        DispatchQueue.main.async {
          result(Self.failureMap(code: "cancelled", reason: "Transcode cancelled.", cancelled: true))
        }
        return
      }
      let outcome = self.runSerializedJob(
        jobId: jobId,
        inputPath: inputPath,
        outputPath: outputPath,
        kbps: kbps,
        pauseOnLowBattery: pauseOnLowBattery,
        lowBatteryFloor: lowBatteryFloor,
        durationToleranceMs: durationToleranceMs,
        lowBatteryTimeoutMs: lowBatteryTimeoutMs
      )
      DispatchQueue.main.async {
        result(outcome)
      }
    }
  }

  private func requestCancel(jobId: String?) -> Bool {
    jobsLock.lock()
    defer { jobsLock.unlock() }
    if jobId == nil || jobId!.isEmpty {
      guard let job = activeJob else { return false }
      job.cancel()
      return true
    }
    let id = jobId!
    cancelledJobs.insert(id)
    if let job = activeJob, job.jobId == id {
      job.cancel()
    }
    return true
  }

  // MARK: - Serialized transcode job

  private func runSerializedJob(
    jobId: String,
    inputPath: String,
    outputPath: String,
    kbps: Int,
    pauseOnLowBattery: Bool,
    lowBatteryFloor: Int,
    durationToleranceMs: Int64,
    lowBatteryTimeoutMs: Int64?
  ) -> [String: Any] {
    let job = ActiveJob(jobId: jobId)
    jobsLock.lock()
    let wasPreCancelled = cancelledJobs.remove(jobId) != nil
    if !wasPreCancelled {
      activeJob = job
    }
    jobsLock.unlock()

    if wasPreCancelled {
      return Self.failureMap(
        code: "cancelled",
        reason: "Transcode was cancelled before starting.",
        cancelled: true
      )
    }

    var stagedURL: URL?
    var promoted = false
    var currentlyPaused = false
    var latestBattery = readBatterySnapshot()
    var observers: [NSObjectProtocol] = []
    var prevBatteryMonitoring: Bool?

    defer {
      if currentlyPaused {
        emitPauseState(jobId: jobId, paused: false, reason: nil, snap: latestBattery)
      }
      for observer in observers {
        NotificationCenter.default.removeObserver(observer)
      }
      if let prevBatteryMonitoring {
        Self.runOnMainSync {
          UIDevice.current.isBatteryMonitoringEnabled = prevBatteryMonitoring
        }
      }
      if !promoted, let stagedURL {
        try? FileManager.default.removeItem(at: stagedURL)
      }
      jobsLock.lock()
      if activeJob === job {
        activeJob = nil
      }
      cancelledJobs.remove(jobId)
      jobsLock.unlock()
    }

    do {
      let fm = FileManager.default
      let inputURL = URL(fileURLWithPath: inputPath)
      let outputURL = URL(fileURLWithPath: outputPath)

      var isDir: ObjCBool = false
      guard fm.fileExists(atPath: inputURL.path, isDirectory: &isDir),
            !isDir.boolValue,
            let attrs = try? fm.attributesOfItem(atPath: inputURL.path),
            let fileSize = (attrs[.size] as? NSNumber)?.int64Value,
            fileSize > 0
      else {
        throw TranscodeError(
          code: "input_missing",
          message: "Input audio file is missing or empty: \(inputPath)"
        )
      }

      if Self.samePath(inputURL, outputURL) {
        throw TranscodeError(
          code: "same_path",
          message: "Output path must differ from input path so input is never overwritten."
        )
      }

      let parentDir = outputURL.deletingLastPathComponent()
      do {
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
      } catch {
        throw TranscodeError(
          code: "invalid_output",
          message: "Could not create output directory: \(parentDir.path) (\(error.localizedDescription))"
        )
      }

      let safeId = jobId.replacingOccurrences(
        of: "[^A-Za-z0-9._-]",
        with: "_",
        options: .regularExpression
      )
      let stage = parentDir.appendingPathComponent(".\(outputURL.lastPathComponent).\(safeId).part.m4a")
      stagedURL = stage
      if fm.fileExists(atPath: stage.path) {
        try? fm.removeItem(at: stage)
      }

      if pauseOnLowBattery && lowBatteryFloor > 0 && batteryReader == nil {
        prevBatteryMonitoring = Self.runOnMainSync {
          let prev = UIDevice.current.isBatteryMonitoringEnabled
          UIDevice.current.isBatteryMonitoringEnabled = true
          return prev
        }
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
          UIDevice.batteryLevelDidChangeNotification,
          UIDevice.batteryStateDidChangeNotification,
          Notification.Name.NSProcessInfoPowerStateDidChange,
        ]
        for name in names {
          observers.append(
            center.addObserver(forName: name, object: nil, queue: nil) { _ in
              job.wake()
            }
          )
        }
        latestBattery = readBatterySnapshot()
      }

      func awaitBatteryGate() throws {
        if job.isCancelled {
          throw TranscodeError(
            code: "cancelled",
            message: "Transcode cancelled.",
            cancelled: true
          )
        }
        guard pauseOnLowBattery && lowBatteryFloor > 0 else { return }
        var snap = readBatterySnapshot()
        latestBattery = snap
        guard Self.shouldPauseForBattery(snap, floor: lowBatteryFloor, currentlyPaused: currentlyPaused)
        else { return }

        let pauseStart = Date()
        if !currentlyPaused {
          currentlyPaused = true
          emitPauseState(
            jobId: jobId,
            paused: true,
            reason: snap.powerSave ? "battery_saver" : "low_battery",
            snap: snap
          )
        }

        while !job.isCancelled
          && Self.shouldPauseForBattery(snap, floor: lowBatteryFloor, currentlyPaused: true)
        {
          if let timeoutMs = lowBatteryTimeoutMs {
            let elapsedMs = Int64(Date().timeIntervalSince(pauseStart) * 1000.0)
            if elapsedMs >= timeoutMs {
              throw TranscodeError(
                code: "low_battery_timeout",
                message: "Paused for low battery longer than timeout."
              )
            }
          }
          job.wakeCondition.lock()
          if !job.isCancelled {
            let deadline = Date(timeIntervalSinceNow: Self.batteryPollIntervalSec)
            job.wakeCondition.wait(until: deadline)
          }
          job.wakeCondition.unlock()

          snap = readBatterySnapshot()
          latestBattery = snap
        }

        if job.isCancelled {
          throw TranscodeError(
            code: "cancelled",
            message: "Transcode cancelled while paused for low battery.",
            cancelled: true
          )
        }

        currentlyPaused = false
        emitPauseState(jobId: jobId, paused: false, reason: nil, snap: snap)
      }

      // Pause before opening codecs if battery is already low.
      try awaitBatteryGate()
      emitProgress(jobId: jobId, fraction: 0.0)

      // Phase 1: Decode input -> encode AAC-LC -> write staged M4A.
      let inputDurationMs = try transcodeToStagedFile(
        job: job,
        inputURL: inputURL,
        stagedURL: stage,
        kbps: kbps,
        awaitBatteryGate: awaitBatteryGate
      )

      try awaitBatteryGate()
      emitProgress(jobId: jobId, fraction: 0.96)
      onBeforeVerifyForTesting?(stage)

      // Phase 2: Verify staged M4A decodes cleanly as AAC-LC and matches
      // input duration within durationToleranceMs (default 500 ms).
      let verified = try verifyStagedOutput(
        job: job,
        stagedURL: stage,
        inputDurationMs: inputDurationMs,
        durationToleranceMs: durationToleranceMs,
        awaitBatteryGate: awaitBatteryGate
      )

      if job.isCancelled {
        throw TranscodeError(
          code: "cancelled",
          message: "Transcode cancelled before finalizing output.",
          inputDurationMs: inputDurationMs,
          cancelled: true
        )
      }

      // Phase 3: Atomic promotion to outputPath.
      try Self.promoteStagedFile(stagedURL: stage, outputURL: outputURL)
      promoted = true
      emitProgress(jobId: jobId, fraction: 1.0)

      return [
        "ok": true,
        "outputPath": outputURL.path,
        "durationMs": verified.durationMs,
        "inputDurationMs": inputDurationMs,
        "reason": NSNull(),
        "code": NSNull(),
        "cancelled": false,
      ]
    } catch let error as TranscodeError {
      return Self.failureMap(
        code: error.code,
        reason: error.message,
        durationMs: error.durationMs,
        inputDurationMs: error.inputDurationMs,
        cancelled: error.cancelled
      )
    } catch {
      return Self.failureMap(
        code: "codec_error",
        reason: error.localizedDescription.isEmpty
          ? String(describing: type(of: error))
          : error.localizedDescription
      )
    }
  }

  // MARK: - Phase 1: AudioToolbox decode + AAC-LC encode

  private func transcodeToStagedFile(
    job: ActiveJob,
    inputURL: URL,
    stagedURL: URL,
    kbps: Int,
    awaitBatteryGate: () throws -> Void
  ) throws -> Int64 {
    var inRef: ExtAudioFileRef?
    let openStatus = ExtAudioFileOpenURL(inputURL as CFURL, &inRef)
    guard openStatus == noErr, let inFile = inRef else {
      throw TranscodeError(
        code: "codec_error",
        message: "Failed to open input audio (OSStatus \(openStatus))."
      )
    }
    defer { ExtAudioFileDispose(inFile) }

    var srcFormat = AudioStreamBasicDescription()
    var propSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    let fmtStatus = ExtAudioFileGetProperty(
      inFile,
      kExtAudioFileProperty_FileDataFormat,
      &propSize,
      &srcFormat
    )
    guard fmtStatus == noErr, srcFormat.mSampleRate > 0, srcFormat.mChannelsPerFrame > 0 else {
      throw TranscodeError(
        code: "codec_error",
        message: "Input file has no readable audio format (OSStatus \(fmtStatus))."
      )
    }

    var fileLengthFrames: Int64 = 0
    var lenSize = UInt32(MemoryLayout<Int64>.size)
    _ = ExtAudioFileGetProperty(
      inFile,
      kExtAudioFileProperty_FileLengthFrames,
      &lenSize,
      &fileLengthFrames
    )

    let srcSampleRate = Int(srcFormat.mSampleRate.rounded())
    let srcChannels = Int(srcFormat.mChannelsPerFrame)
    let encSampleRate = Self.chooseAacSampleRate(srcSampleRate)
    let encChannels = Self.chooseAacChannels(srcChannels)

    let expectedOutputFrames: Int64
    if fileLengthFrames > 0 {
      expectedOutputFrames = Int64(
        (Double(fileLengthFrames) * Double(encSampleRate) / srcFormat.mSampleRate).rounded()
      )
    } else {
      expectedOutputFrames = 0
    }

    // Float32 interleaved PCM bridges decoder -> Core Audio resampler -> AAC-LC encoder
    // without losing 24-bit dynamic range prior to psychoacoustic encoding.
    let bytesPerFrame = UInt32(encChannels * MemoryLayout<Float>.size)
    var clientFormat = AudioStreamBasicDescription(
      mSampleRate: Double(encSampleRate),
      mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
      mBytesPerPacket: bytesPerFrame,
      mFramesPerPacket: 1,
      mBytesPerFrame: bytesPerFrame,
      mChannelsPerFrame: UInt32(encChannels),
      mBitsPerChannel: 32,
      mReserved: 0
    )

    let setInClientStatus = ExtAudioFileSetProperty(
      inFile,
      kExtAudioFileProperty_ClientDataFormat,
      UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
      &clientFormat
    )
    guard setInClientStatus == noErr else {
      throw TranscodeError(
        code: "codec_error",
        message: "Could not configure audio decoder format (OSStatus \(setInClientStatus))."
      )
    }

    // Request high-quality sample rate conversion when resampling (e.g. 96k -> 48k).
    var readerConverter: AudioConverterRef?
    var rcSize = UInt32(MemoryLayout<AudioConverterRef?>.size)
    if ExtAudioFileGetProperty(
      inFile,
      kExtAudioFileProperty_AudioConverter,
      &rcSize,
      &readerConverter
    ) == noErr, let readerConverter {
      var srcQuality = kAudioConverterQuality_Max
      _ = AudioConverterSetProperty(
        readerConverter,
        kAudioConverterSampleRateConverterQuality,
        UInt32(MemoryLayout<UInt32>.size),
        &srcQuality
      )
    }

    var outFormat = AudioStreamBasicDescription(
      mSampleRate: Double(encSampleRate),
      mFormatID: kAudioFormatMPEG4AAC,
      mFormatFlags: UInt32(MPEG4ObjectID.AAC_LC.rawValue),
      mBytesPerPacket: 0,
      mFramesPerPacket: 1024,
      mBytesPerFrame: 0,
      mChannelsPerFrame: UInt32(encChannels),
      mBitsPerChannel: 0,
      mReserved: 0
    )
    var outFmtSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    _ = AudioFormatGetProperty(kAudioFormatProperty_FormatInfo, 0, nil, &outFmtSize, &outFormat)

    var outRef: ExtAudioFileRef?
    let createStatus = ExtAudioFileCreateWithURL(
      stagedURL as CFURL,
      kAudioFileM4AType,
      &outFormat,
      nil,
      AudioFileFlags.eraseFile.rawValue,
      &outRef
    )
    guard createStatus == noErr, let outFile = outRef else {
      let code = Self.isDiskError(createStatus) ? "invalid_output" : "codec_error"
      throw TranscodeError(
        code: code,
        message: "Could not create staged M4A file (OSStatus \(createStatus))."
      )
    }

    var outDisposed = false
    func disposeOutFile() -> OSStatus {
      guard !outDisposed else { return noErr }
      outDisposed = true
      return ExtAudioFileDispose(outFile)
    }
    defer {
      if !outDisposed {
        _ = disposeOutFile()
      }
    }

    let setOutClientStatus = ExtAudioFileSetProperty(
      outFile,
      kExtAudioFileProperty_ClientDataFormat,
      UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
      &clientFormat
    )
    guard setOutClientStatus == noErr else {
      throw TranscodeError(
        code: "codec_error",
        message: "Could not configure AAC encoder input format (OSStatus \(setOutClientStatus))."
      )
    }

    var writerConverter: AudioConverterRef?
    var wcSize = UInt32(MemoryLayout<AudioConverterRef?>.size)
    let getConvStatus = ExtAudioFileGetProperty(
      outFile,
      kExtAudioFileProperty_AudioConverter,
      &wcSize,
      &writerConverter
    )
    if getConvStatus == noErr, let writerConverter {
      var codecQuality = kAudioConverterQuality_High
      _ = AudioConverterSetProperty(
        writerConverter,
        kAudioConverterCodecQuality,
        UInt32(MemoryLayout<UInt32>.size),
        &codecQuality
      )

      var controlMode = kAudioCodecBitRateControlMode_Constant
      _ = AudioConverterSetProperty(
        writerConverter,
        kAudioCodecPropertyBitRateControlMode,
        UInt32(MemoryLayout<UInt32>.size),
        &controlMode
      )

      var targetBps = Self.chooseApplicableBitrate(
        converter: writerConverter,
        requestedBps: UInt32(kbps * 1000)
      )
      let brStatus = AudioConverterSetProperty(
        writerConverter,
        kAudioConverterEncodeBitRate,
        UInt32(MemoryLayout<UInt32>.size),
        &targetBps
      )
      if brStatus != noErr {
        throw TranscodeError(
          code: "codec_error",
          message: "Could not set AAC bitrate \(targetBps) bps (OSStatus \(brStatus))."
        )
      }

      // Synchronize ExtAudioFile's converter config after mutating AudioConverter properties.
      var nilConfig: UnsafeRawPointer? = nil
      _ = withUnsafePointer(to: &nilConfig) { ptr in
        ExtAudioFileSetProperty(
          outFile,
          kExtAudioFileProperty_ConverterConfig,
          UInt32(MemoryLayout<UnsafeRawPointer?>.size),
          ptr
        )
      }
    }

    let sampleCount = Int(Self.framesPerChunk) * encChannels
    var pcmBuffer = [Float](repeating: 0, count: sampleCount)
    var totalEncodedFrames: Int64 = 0
    var lastProgressTime = Date.distantPast
    var lastProgressFrac = -1.0

    try pcmBuffer.withUnsafeMutableBytes { rawBytes in
      guard let baseAddress = rawBytes.baseAddress else { return }
      while true {
        try awaitBatteryGate()

        var frameCount = Self.framesPerChunk
        var bufferList = AudioBufferList(
          mNumberBuffers: 1,
          mBuffers: AudioBuffer(
            mNumberChannels: UInt32(encChannels),
            mDataByteSize: frameCount * bytesPerFrame,
            mData: baseAddress
          )
        )

        let readStatus = ExtAudioFileRead(inFile, &frameCount, &bufferList)
        guard readStatus == noErr else {
          throw TranscodeError(
            code: "codec_error",
            message: "Failed while decoding input audio (OSStatus \(readStatus))."
          )
        }
        if frameCount == 0 {
          break
        }

        try awaitBatteryGate()

        bufferList.mBuffers.mDataByteSize = frameCount * bytesPerFrame
        let writeStatus = ExtAudioFileWrite(outFile, frameCount, &bufferList)
        guard writeStatus == noErr else {
          let code = Self.isDiskError(writeStatus) ? "invalid_output" : "codec_error"
          throw TranscodeError(
            code: code,
            message: "Failed while encoding AAC audio (OSStatus \(writeStatus))."
          )
        }

        totalEncodedFrames += Int64(frameCount)

        let frac: Double
        if expectedOutputFrames > 0 {
          frac = min(0.95, max(0.0, Double(totalEncodedFrames) / Double(expectedOutputFrames)))
        } else {
          frac = 0.5
        }
        onChunkWrittenForTesting?(job.jobId, frac)

        let now = Date()
        if now.timeIntervalSince(lastProgressTime) >= Self.progressIntervalSec
          || frac - lastProgressFrac >= 0.02
        {
          lastProgressTime = now
          lastProgressFrac = frac
          emitProgress(jobId: job.jobId, fraction: frac)
        }
      }
    }

    // Flush encoder and finalize MP4 container atoms before verification.
    let closeStatus = disposeOutFile()
    guard closeStatus == noErr else {
      throw TranscodeError(
        code: "invalid_output",
        message: "Failed to finalize staged M4A file (OSStatus \(closeStatus))."
      )
    }

    guard totalEncodedFrames > 0 else {
      throw TranscodeError(
        code: "codec_error",
        message: "Input audio decoded zero frames."
      )
    }

    let decodedInputDurationMs = Int64(
      (Double(totalEncodedFrames) * 1000.0 / Double(encSampleRate)).rounded()
    )
    if decodedInputDurationMs > 0 {
      return decodedInputDurationMs
    }
    if fileLengthFrames > 0 {
      return Int64((Double(fileLengthFrames) * 1000.0 / srcFormat.mSampleRate).rounded())
    }
    throw TranscodeError(
      code: "codec_error",
      message: "Could not determine input audio duration."
    )
  }

  // MARK: - Phase 2: Staged output verification

  private func verifyStagedOutput(
    job: ActiveJob,
    stagedURL: URL,
    inputDurationMs: Int64,
    durationToleranceMs: Int64,
    awaitBatteryGate: () throws -> Void
  ) throws -> VerifiedAudio {
    let fm = FileManager.default
    guard fm.fileExists(atPath: stagedURL.path),
          let attrs = try? fm.attributesOfItem(atPath: stagedURL.path),
          let outSize = (attrs[.size] as? NSNumber)?.int64Value,
          outSize > 0
    else {
      throw TranscodeError(
        code: "invalid_output",
        message: "Staged M4A output is missing or empty.",
        inputDurationMs: inputDurationMs
      )
    }

    var verifyRef: ExtAudioFileRef?
    let openStatus = ExtAudioFileOpenURL(stagedURL as CFURL, &verifyRef)
    guard openStatus == noErr, let verifyFile = verifyRef else {
      throw TranscodeError(
        code: "invalid_output",
        message: "Staged M4A output cannot be opened for verification (OSStatus \(openStatus)).",
        inputDurationMs: inputDurationMs
      )
    }
    defer { ExtAudioFileDispose(verifyFile) }

    var outFormat = AudioStreamBasicDescription()
    var fmtSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    let fmtStatus = ExtAudioFileGetProperty(
      verifyFile,
      kExtAudioFileProperty_FileDataFormat,
      &fmtSize,
      &outFormat
    )
    guard fmtStatus == noErr,
          outFormat.mFormatID == kAudioFormatMPEG4AAC,
          outFormat.mSampleRate > 0,
          outFormat.mChannelsPerFrame > 0
    else {
      throw TranscodeError(
        code: "invalid_output",
        message: "Staged output is not valid AAC-LC audio (format=\(outFormat.mFormatID)).",
        inputDurationMs: inputDurationMs
      )
    }

    var containerFrames: Int64 = 0
    var lenSize = UInt32(MemoryLayout<Int64>.size)
    _ = ExtAudioFileGetProperty(
      verifyFile,
      kExtAudioFileProperty_FileLengthFrames,
      &lenSize,
      &containerFrames
    )
    let containerDurationMs: Int64 = containerFrames > 0
      ? Int64((Double(containerFrames) * 1000.0 / outFormat.mSampleRate).rounded())
      : 0

    let channels = Int(outFormat.mChannelsPerFrame)
    let bytesPerFrame = UInt32(channels * MemoryLayout<Int16>.size)
    var decodeFormat = AudioStreamBasicDescription(
      mSampleRate: outFormat.mSampleRate,
      mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
      mBytesPerPacket: bytesPerFrame,
      mFramesPerPacket: 1,
      mBytesPerFrame: bytesPerFrame,
      mChannelsPerFrame: outFormat.mChannelsPerFrame,
      mBitsPerChannel: 16,
      mReserved: 0
    )
    let clientStatus = ExtAudioFileSetProperty(
      verifyFile,
      kExtAudioFileProperty_ClientDataFormat,
      UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
      &decodeFormat
    )
    guard clientStatus == noErr else {
      throw TranscodeError(
        code: "invalid_output",
        message: "Could not configure AAC verification decoder (OSStatus \(clientStatus)).",
        inputDurationMs: inputDurationMs
      )
    }

    var decodedFrames: Int64 = 0
    var scratch = [Int16](repeating: 0, count: Int(Self.framesPerChunk) * channels)
    try scratch.withUnsafeMutableBytes { rawBytes in
      guard let baseAddress = rawBytes.baseAddress else { return }
      while true {
        try awaitBatteryGate()
        var frameCount = Self.framesPerChunk
        var bufferList = AudioBufferList(
          mNumberBuffers: 1,
          mBuffers: AudioBuffer(
            mNumberChannels: outFormat.mChannelsPerFrame,
            mDataByteSize: frameCount * bytesPerFrame,
            mData: baseAddress
          )
        )
        let readStatus = ExtAudioFileRead(verifyFile, &frameCount, &bufferList)
        guard readStatus == noErr else {
          throw TranscodeError(
            code: "invalid_output",
            message: "Verification decoder failed on staged AAC output (OSStatus \(readStatus)).",
            inputDurationMs: inputDurationMs
          )
        }
        if frameCount == 0 {
          break
        }
        decodedFrames += Int64(frameCount)
      }
    }

    guard decodedFrames > 0 else {
      throw TranscodeError(
        code: "invalid_output",
        message: "Staged AAC output decoded zero audio frames.",
        inputDurationMs: inputDurationMs
      )
    }

    let decodedDurationMs = Int64(
      (Double(decodedFrames) * 1000.0 / outFormat.mSampleRate).rounded()
    )
    let reportedDurationMs = containerDurationMs > 0 ? containerDurationMs : decodedDurationMs

    if !Self.isDurationWithinTolerance(
      inputDurationMs: inputDurationMs,
      outputDurationMs: reportedDurationMs,
      toleranceMs: durationToleranceMs
    ) {
      throw TranscodeError(
        code: "duration_mismatch",
        message: "Output duration (\(reportedDurationMs)ms) differs from input "
          + "(\(inputDurationMs)ms) by more than \(durationToleranceMs)ms.",
        durationMs: reportedDurationMs,
        inputDurationMs: inputDurationMs
      )
    }

    if !Self.isDurationWithinTolerance(
      inputDurationMs: inputDurationMs,
      outputDurationMs: decodedDurationMs,
      toleranceMs: durationToleranceMs
    ) {
      throw TranscodeError(
        code: "duration_mismatch",
        message: "Decoded AAC duration (\(decodedDurationMs)ms) differs from input "
          + "(\(inputDurationMs)ms) by more than \(durationToleranceMs)ms.",
        durationMs: decodedDurationMs,
        inputDurationMs: inputDurationMs
      )
    }

    return VerifiedAudio(
      durationMs: reportedDurationMs,
      decodedDurationMs: decodedDurationMs,
      decodedFrames: decodedFrames,
      sampleRate: Int(outFormat.mSampleRate.rounded()),
      channels: channels
    )
  }

  // MARK: - Phase 3: Atomic promotion

  private static func promoteStagedFile(stagedURL: URL, outputURL: URL) throws {
    if Darwin.rename(stagedURL.path, outputURL.path) == 0 {
      return
    }
    let err = errno
    do {
      if FileManager.default.fileExists(atPath: outputURL.path) {
        _ = try FileManager.default.replaceItemAt(outputURL, withItemAt: stagedURL)
      } else {
        try FileManager.default.moveItem(at: stagedURL, to: outputURL)
      }
    } catch {
      throw TranscodeError(
        code: "invalid_output",
        message: "Failed to move verified output into place (\(err)): \(error.localizedDescription)"
      )
    }
  }

  // MARK: - Native-to-Dart callbacks

  private func emitProgress(jobId: String, fraction: Double) {
    jobsLock.lock()
    let ch = channel
    jobsLock.unlock()
    guard let ch else { return }
    let clamped = min(1.0, max(0.0, fraction))
    DispatchQueue.main.async {
      ch.invokeMethod("progress", arguments: ["jobId": jobId, "fraction": clamped])
    }
  }

  private func emitPauseState(
    jobId: String,
    paused: Bool,
    reason: String?,
    snap: BatterySnapshot
  ) {
    jobsLock.lock()
    let ch = channel
    jobsLock.unlock()
    guard let ch else { return }
    let args: [String: Any] = [
      "jobId": jobId,
      "paused": paused,
      "reason": reason as Any? ?? NSNull(),
      "percent": snap.percent as Any? ?? NSNull(),
      "plugged": snap.plugged,
      "powerSave": snap.powerSave,
    ]
    DispatchQueue.main.async {
      ch.invokeMethod("pauseState", arguments: args)
    }
  }

  // MARK: - Battery & capability probes

  internal func readBatterySnapshot() -> BatterySnapshot {
    if let reader = batteryReader {
      return reader()
    }
    return Self.runOnMainSync {
      let device = UIDevice.current
      let wasMonitoring = device.isBatteryMonitoringEnabled
      if !wasMonitoring {
        device.isBatteryMonitoringEnabled = true
      }
      let rawLevel = device.batteryLevel
      let percent: Int? = rawLevel >= 0 ? Int((rawLevel * 100.0).rounded()) : nil
      let plugged: Bool
      switch device.batteryState {
      case .charging, .full:
        plugged = true
      default:
        plugged = false
      }
      if !wasMonitoring {
        device.isBatteryMonitoringEnabled = false
      }
      let powerSave = ProcessInfo.processInfo.isLowPowerModeEnabled
      return BatterySnapshot(percent: percent, plugged: plugged, powerSave: powerSave)
    }
  }

  internal static func probeRuntimeCapabilities() -> [String: Any] {
    let supportsAacLc = hasAudioCodec(
      property: kAudioFormatProperty_Encoders,
      formatID: kAudioFormatMPEG4AAC
    )
    let supportsFlacDecode = hasAudioCodec(
      property: kAudioFormatProperty_Decoders,
      formatID: kAudioFormatFLAC
    )
    let platformHasFlacEncoder = hasAudioCodec(
      property: kAudioFormatProperty_Encoders,
      formatID: kAudioFormatFLAC
    )
    let supportsAlacEncode = hasAudioCodec(
      property: kAudioFormatProperty_Encoders,
      formatID: kAudioFormatAppleLossless
    )
    // `mai_an/transcode` implements AAC-LC (192/256/320 kbps) only; CD (16-bit
    // FLAC) conversion runs on Companion while iPhone keeps hi-res lossless
    // untouched (never silently relabeled).
    let supportsFlacEncode = false
    let flacConstraint =
      "Local 16-bit FLAC encoding is not enabled on mai_an/transcode; "
      + "Companion converts CD 16-bit FLAC and iPhone keeps hi-res lossless as-is."

    return [
      "platform": "ios",
      "supportsAacLc": supportsAacLc,
      "aacBitratesKbps": supportsAacLc ? [192, 256, 320] : [],
      "supportsAacVbr": false,
      "supportsFlacDecode": supportsFlacDecode,
      "supportsFlacEncode": supportsFlacEncode,
      "platformHasFlacEncoder": platformHasFlacEncoder,
      "supportsAlacEncode": supportsAlacEncode,
      "maxAacSampleRate": 48_000,
      "flacEncodeConstraint": flacConstraint,
    ]
  }

  private static func hasAudioCodec(
    property: AudioFormatPropertyID,
    formatID: AudioFormatID
  ) -> Bool {
    var fmt = formatID
    var size: UInt32 = 0
    let status = AudioFormatGetPropertyInfo(
      property,
      UInt32(MemoryLayout<AudioFormatID>.size),
      &fmt,
      &size
    )
    return status == noErr && size >= UInt32(MemoryLayout<AudioClassDescription>.size)
  }

  // MARK: - Pure policy helpers

  internal static func shouldPauseForBattery(
    _ snap: BatterySnapshot,
    floor: Int,
    currentlyPaused: Bool
  ) -> Bool {
    if snap.plugged { return false }
    if floor <= 0 { return false }
    if snap.powerSave { return true }
    if let pct = snap.percent {
      if !currentlyPaused {
        return pct <= floor
      } else {
        return pct < min(floor + batteryResumeHysteresis, 100)
      }
    }
    return false
  }

  internal static func isDurationWithinTolerance(
    inputDurationMs: Int64,
    outputDurationMs: Int64,
    toleranceMs: Int64 = defaultDurationToleranceMs
  ) -> Bool {
    guard inputDurationMs > 0 && outputDurationMs > 0 else { return false }
    return abs(outputDurationMs - inputDurationMs) <= toleranceMs
  }

  internal static func chooseAacChannels(_ srcChannels: Int) -> Int {
    srcChannels <= 1 ? 1 : 2
  }

  internal static func chooseAacSampleRate(_ srcRate: Int) -> Int {
    if srcRate <= 8_000 { return 8_000 }
    if srcRate > 48_000 {
      return srcRate % 44_100 == 0 ? 44_100 : 48_000
    }
    if standardAacRates.contains(srcRate) {
      return srcRate
    }
    for rate in standardAacRates where rate > srcRate {
      return rate
    }
    return 48_000
  }

  private static func chooseApplicableBitrate(
    converter: AudioConverterRef,
    requestedBps: UInt32
  ) -> UInt32 {
    var size: UInt32 = 0
    guard AudioConverterGetPropertyInfo(
      converter,
      kAudioConverterApplicableEncodeBitRates,
      &size,
      nil
    ) == noErr, size >= UInt32(MemoryLayout<AudioValueRange>.size) else {
      return requestedBps
    }
    let count = Int(size) / MemoryLayout<AudioValueRange>.size
    var ranges = [AudioValueRange](repeating: AudioValueRange(mMinimum: 0, mMaximum: 0), count: count)
    guard AudioConverterGetProperty(
      converter,
      kAudioConverterApplicableEncodeBitRates,
      &size,
      &ranges
    ) == noErr else {
      return requestedBps
    }

    let req = Double(requestedBps)
    var bestAtOrBelow: Double?
    var closestAbove: Double?
    for range in ranges {
      if req >= range.mMinimum && req <= range.mMaximum {
        return requestedBps
      }
      if range.mMaximum <= req {
        if bestAtOrBelow == nil || range.mMaximum > bestAtOrBelow! {
          bestAtOrBelow = range.mMaximum
        }
      } else if range.mMinimum > req {
        if closestAbove == nil || range.mMinimum < closestAbove! {
          closestAbove = range.mMinimum
        }
      }
    }
    if let bestAtOrBelow, bestAtOrBelow > 0 {
      return UInt32(bestAtOrBelow.rounded())
    }
    if let closestAbove, closestAbove > 0 {
      return UInt32(closestAbove.rounded())
    }
    return requestedBps
  }

  private static func isDiskError(_ status: OSStatus) -> Bool {
    switch status {
    case kAudioFilePermissionsError,
         -34,   // dskFulErr (disk full)
         -44,   // wPrErr (volume write-protected)
         -45,   // fLckdErr (file locked)
         -54,   // permErr (permissions error)
         -120:  // dirNFErr (directory not found)
      return true
    default:
      return false
    }
  }

  private static func samePath(_ a: URL, _ b: URL) -> Bool {
    if a.standardizedFileURL.path == b.standardizedFileURL.path {
      return true
    }
    return a.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path
  }

  private static func failureMap(
    code: String,
    reason: String,
    durationMs: Int64? = nil,
    inputDurationMs: Int64? = nil,
    cancelled: Bool = false
  ) -> [String: Any] {
    [
      "ok": false,
      "outputPath": NSNull(),
      "durationMs": durationMs as Any? ?? NSNull(),
      "inputDurationMs": inputDurationMs as Any? ?? NSNull(),
      "reason": reason,
      "code": code,
      "cancelled": cancelled,
    ]
  }

  private static func runOnMainSync<T>(_ block: () -> T) -> T {
    if Thread.isMainThread {
      return block()
    }
    return DispatchQueue.main.sync(execute: block)
  }
}
