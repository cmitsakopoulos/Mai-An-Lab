// Drives the real TranscodeBridge.swift through `handle(_:result:)` with
// synthetic audio, as file.range's StreamConverter calls it (5.3 Q2.7):
// output `<dir>/<hash>-<kbps>.m4a.part`, then renamed to `.m4a`. Checks
// every supported rate and bitrate, the decoded output (AAC-LC, rate,
// channels, duration, signal), that the file opens for playback, queued
// use, cancellation, errors, cleanup, and that the main thread stays free.
// Run with ./run.sh; it prints one line per check and exits non-zero on a
// failure.
import AVFoundation
import AudioToolbox
import Foundation

var failures = 0
var checks = 0
func check(_ ok: Bool, _ what: String) {
  checks += 1
  if !ok { failures += 1 }
  print("\(ok ? "PASS" : "FAIL") \(what)")
}

let work = URL(fileURLWithPath: CommandLine.arguments.count > 1
  ? CommandLine.arguments[1]
  : NSTemporaryDirectory() + "maian_aac_harness_\(UUID().uuidString)")
let inputs = work.appendingPathComponent("in", isDirectory: true)
let conv = work.appendingPathComponent("stream_converted", isDirectory: true)
try FileManager.default.createDirectory(at: inputs, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: conv, withIntermediateDirectories: true)

let messenger = HarnessMessenger()
var progress: [String: [Double]] = [:]
messenger.onInvoke = { method, args in
  guard method == "progress", let a = args as? [String: Any],
        let id = a["jobId"] as? String, let f = a["fraction"] as? Double else { return }
  progress[id, default: []].append(f)
}
let bridge = TranscodeBridge()
bridge.attach(to: messenger)

/// Calls the bridge as the method channel does and waits on the main run
/// loop (where the bridge answers), as Flutter's platform thread would.
func call(_ method: String, _ args: [String: Any], timeout: TimeInterval = 120) -> [String: Any] {
  var out: Any?
  var done = false
  bridge.handle(FlutterMethodCall(methodName: method, arguments: args)) { v in
    out = v
    done = true
  }
  let end = Date().addingTimeInterval(timeout)
  while !done && Date() < end {
    RunLoop.main.run(until: Date().addingTimeInterval(0.005))
  }
  if let m = out as? [String: Any] { return m }
  if let b = out as? Bool { return ["value": b] }
  return [:]
}

func leftovers(_ dir: URL) -> [String] {
  ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
    .filter { $0.hasSuffix(".part.m4a") }
}

// MARK: - Synthetic inputs

func appendBE32(_ d: inout Data, _ v: UInt32) {
  for s in [24, 16, 8, 0] { d.append(UInt8((v >> UInt32(s)) & 0xFF)) }
}

func flacCrc8(_ data: Data) -> UInt8 {
  var crc: UInt8 = 0
  for b in data {
    crc ^= b
    for _ in 0..<8 { crc = (crc & 0x80) != 0 ? ((crc << 1) ^ 0x07) : (crc << 1) }
  }
  return crc
}

func flacCrc16(_ data: Data) -> UInt16 {
  var crc: UInt16 = 0
  for b in data {
    crc ^= UInt16(b) << 8
    for _ in 0..<8 { crc = (crc & 0x8000) != 0 ? ((crc << 1) ^ 0x8005) : (crc << 1) }
  }
  return crc
}

func flacUtf8(_ d: inout Data, _ v: UInt64) {
  if v < 0x80 {
    d.append(UInt8(v))
  } else if v < 0x800 {
    d.append(UInt8(0xC0 | (v >> 6))); d.append(UInt8(0x80 | (v & 0x3F)))
  } else {
    d.append(UInt8(0xE0 | (v >> 12)))
    d.append(UInt8(0x80 | ((v >> 6) & 0x3F)))
    d.append(UInt8(0x80 | (v & 0x3F)))
  }
}

/// A verbatim FLAC (as RunnerTests writes it) at any of the rates a real
/// encoder codes in each frame header (44.1 to 192 kHz).
func writeFlac(_ url: URL, rate: Int, channels: Int, bits: Int, seconds: Double) throws {
  let block = 4096
  let blocks = Int((Double(rate) * seconds / Double(block)).rounded(.up))
  var out = Data("fLaC".utf8)
  out.append(contentsOf: [0x80, 0, 0, 34])
  var si = Data(count: 34)
  si[0] = UInt8(block >> 8); si[1] = UInt8(block & 0xFF)
  si[2] = UInt8(block >> 8); si[3] = UInt8(block & 0xFF)
  let packed = (UInt64(rate) << 44) | (UInt64(channels - 1) << 41)
    | (UInt64(bits - 1) << 36) | UInt64(blocks * block)
  for i in 0..<8 { si[10 + i] = UInt8((packed >> UInt64(56 - i * 8)) & 0xFF) }
  out.append(si)
  let rateCode: UInt8 = [44_100: 0x9, 48_000: 0xA, 88_200: 0x1, 96_000: 0xB, 176_400: 0x2, 192_000: 0x3][rate] ?? 0x0
  let bpsCode: UInt8 = bits == 24 ? 0x6 : 0x4
  let scale = bits == 24 ? 3_500_000.0 : 12_000.0
  for bi in 0..<blocks {
    var f = Data([0xFF, 0xF8, (0xC << 4) | rateCode, (UInt8(channels - 1) << 4) | (bpsCode << 1)])
    flacUtf8(&f, UInt64(bi))
    f.append(flacCrc8(f))
    for ch in 0..<channels {
      f.append(0x02)
      let freq = ch == 0 ? 440.0 : 554.37
      for i in 0..<block {
        let v = Int32(sin(2 * .pi * freq * Double(bi * block + i) / Double(rate)) * scale)
        if bits == 24 { f.append(UInt8((v >> 16) & 0xFF)) }
        f.append(UInt8((v >> 8) & 0xFF)); f.append(UInt8(v & 0xFF))
      }
    }
    let c = flacCrc16(f)
    f.append(UInt8(c >> 8)); f.append(UInt8(c & 0xFF))
    out.append(f)
  }
  try out.write(to: url)
}

/// PCM through Core Audio into [type] with [format] (WAV, AIFF, ALAC, AAC).
func writeCoreAudio(
  _ url: URL, type: AudioFileTypeID, format fileFormat: AudioStreamBasicDescription,
  rate: Int, channels: Int, seconds: Double
) throws {
  var ff = fileFormat
  var ref: ExtAudioFileRef?
  let st = ExtAudioFileCreateWithURL(url as CFURL, type, &ff, nil, AudioFileFlags.eraseFile.rawValue, &ref)
  guard st == noErr, let file = ref else { throw NSError(domain: "create", code: Int(st)) }
  defer { ExtAudioFileDispose(file) }
  if fileFormat.mFormatID == kAudioFormatMPEG4AAC {
    var conv: AudioConverterRef?
    var sz = UInt32(MemoryLayout<AudioConverterRef?>.size)
    ExtAudioFileGetProperty(file, kExtAudioFileProperty_AudioConverter, &sz, &conv)
    if let conv {
      var br: UInt32 = 320_000
      AudioConverterSetProperty(conv, kAudioConverterEncodeBitRate, UInt32(MemoryLayout<UInt32>.size), &br)
      var cfg: CFArray? = nil
      ExtAudioFileSetProperty(file, kExtAudioFileProperty_ConverterConfig, UInt32(MemoryLayout<CFArray?>.size), &cfg)
    }
  }
  let bpf = UInt32(channels * 4)
  var client = AudioStreamBasicDescription(
    mSampleRate: Double(rate), mFormatID: kAudioFormatLinearPCM,
    mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
    mBytesPerPacket: bpf, mFramesPerPacket: 1, mBytesPerFrame: bpf,
    mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
  ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat,
                          UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &client)
  let frames = Int(Double(rate) * seconds)
  var buf = [Float](repeating: 0, count: frames * channels)
  for i in 0..<frames {
    for ch in 0..<channels {
      buf[i * channels + ch] = Float(sin(2 * .pi * (ch == 0 ? 440.0 : 554.37) * Double(i) / Double(rate)) * 0.4)
    }
  }
  try buf.withUnsafeMutableBytes { raw in
    var abl = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
      mNumberChannels: UInt32(channels), mDataByteSize: UInt32(frames) * bpf, mData: raw.baseAddress))
    let w = ExtAudioFileWrite(file, UInt32(frames), &abl)
    if w != noErr { throw NSError(domain: "write", code: Int(w)) }
  }
}

func pcm(rate: Int, channels: Int, bits: Int, bigEndian: Bool = false) -> AudioStreamBasicDescription {
  let bpf = UInt32(channels * bits / 8)
  var flags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked
  if bigEndian { flags |= kAudioFormatFlagIsBigEndian }
  return AudioStreamBasicDescription(
    mSampleRate: Double(rate), mFormatID: kAudioFormatLinearPCM, mFormatFlags: flags,
    mBytesPerPacket: bpf, mFramesPerPacket: 1, mBytesPerFrame: bpf,
    mChannelsPerFrame: UInt32(channels), mBitsPerChannel: UInt32(bits), mReserved: 0)
}

func coded(_ id: AudioFormatID, rate: Int, channels: Int, flags: UInt32 = 0) -> AudioStreamBasicDescription {
  AudioStreamBasicDescription(
    mSampleRate: Double(rate), mFormatID: id, mFormatFlags: flags, mBytesPerPacket: 0,
    mFramesPerPacket: 0, mBytesPerFrame: 0, mChannelsPerFrame: UInt32(channels),
    mBitsPerChannel: 0, mReserved: 0)
}

// MARK: - Decoding the output

struct Decoded {
  let formatID: AudioFormatID
  let rate: Int
  let channels: Int
  let ms: Int64
  let rms: Double
}

func decode(_ url: URL) -> Decoded? {
  var ref: ExtAudioFileRef?
  guard ExtAudioFileOpenURL(url as CFURL, &ref) == noErr, let f = ref else { return nil }
  defer { ExtAudioFileDispose(f) }
  var fmt = AudioStreamBasicDescription()
  var sz = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
  guard ExtAudioFileGetProperty(f, kExtAudioFileProperty_FileDataFormat, &sz, &fmt) == noErr else { return nil }
  let ch = Int(fmt.mChannelsPerFrame)
  let bpf = UInt32(ch * 4)
  var client = AudioStreamBasicDescription(
    mSampleRate: fmt.mSampleRate, mFormatID: kAudioFormatLinearPCM,
    mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
    mBytesPerPacket: bpf, mFramesPerPacket: 1, mBytesPerFrame: bpf,
    mChannelsPerFrame: UInt32(ch), mBitsPerChannel: 32, mReserved: 0)
  guard ExtAudioFileSetProperty(f, kExtAudioFileProperty_ClientDataFormat,
                                UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &client) == noErr
  else { return nil }
  var frames: Int64 = 0, sum = 0.0, n: Int64 = 0
  var buf = [Float](repeating: 0, count: 4096 * ch)
  var ok = true
  buf.withUnsafeMutableBytes { raw in
    while true {
      var count: UInt32 = 4096
      var abl = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
        mNumberChannels: UInt32(ch), mDataByteSize: count * bpf, mData: raw.baseAddress))
      if ExtAudioFileRead(f, &count, &abl) != noErr { ok = false; break }
      if count == 0 { break }
      frames += Int64(count)
      let p = raw.baseAddress!.assumingMemoryBound(to: Float.self)
      for i in 0..<(Int(count) * ch) { sum += Double(p[i] * p[i]) }
      n += Int64(Int(count) * ch)
    }
  }
  guard ok else { return nil }
  return Decoded(formatID: fmt.mFormatID, rate: Int(fmt.mSampleRate.rounded()), channels: ch,
                 ms: Int64((Double(frames) * 1000 / fmt.mSampleRate).rounded()),
                 rms: n > 0 ? (sum / Double(n)).squareRoot() : 0)
}

/// The top-level MP4 boxes, in order, with their sizes.
func boxes(_ url: URL) -> [(type: String, size: Int)] {
  guard let d = try? Data(contentsOf: url) else { return [] }
  var out: [(type: String, size: Int)] = [], i = 0
  while i + 8 <= d.count {
    var size = Int(d[i]) << 24 | Int(d[i + 1]) << 16 | Int(d[i + 2]) << 8 | Int(d[i + 3])
    let type = String(bytes: d[(i + 4)..<(i + 8)], encoding: .ascii) ?? "?"
    if size == 1, i + 16 <= d.count {
      size = 0
      for k in 8..<16 { size = size << 8 | Int(d[i + k]) }
    }
    out.append((type, size))
    if size < 8 { break }
    i += size
  }
  return out
}

// MARK: - Every source rate and depth, every tier

struct Source {
  let name: String
  let url: URL
  let expectRate: Int
  let expectChannels: Int
  let tiers: [Int]
}

var sources: [Source] = []
func flac(_ rate: Int, _ bits: Int, _ ch: Int = 2, tiers: [Int] = [320, 256, 192]) throws {
  let u = inputs.appendingPathComponent("flac_\(bits)_\(rate)_\(ch)ch.flac")
  try writeFlac(u, rate: rate, channels: ch, bits: bits, seconds: 3)
  let exp = rate > 48_000 ? (rate % 44_100 == 0 ? 44_100 : 48_000) : rate
  sources.append(Source(name: "FLAC \(bits)/\(rate) \(ch)ch", url: u, expectRate: exp, expectChannels: ch, tiers: tiers))
}
try flac(44_100, 16)
try flac(48_000, 16)
try flac(88_200, 24)
try flac(96_000, 24)
try flac(176_400, 24)
try flac(192_000, 24)
try flac(44_100, 16, 1)
do {
  let wav = inputs.appendingPathComponent("pcm_16_48000.wav")
  try writeCoreAudio(wav, type: kAudioFileWAVEType, format: pcm(rate: 48_000, channels: 2, bits: 16),
                     rate: 48_000, channels: 2, seconds: 3)
  sources.append(Source(name: "WAV 16/48000", url: wav, expectRate: 48_000, expectChannels: 2, tiers: [320, 256, 192]))
  let aiff = inputs.appendingPathComponent("pcm_24_44100.aiff")
  try writeCoreAudio(aiff, type: kAudioFileAIFFType,
                     format: pcm(rate: 44_100, channels: 2, bits: 24, bigEndian: true),
                     rate: 44_100, channels: 2, seconds: 3)
  sources.append(Source(name: "AIFF 24/44100", url: aiff, expectRate: 44_100, expectChannels: 2, tiers: [320, 256, 192]))
  let alac = inputs.appendingPathComponent("alac_44100.m4a")
  try writeCoreAudio(alac, type: kAudioFileM4AType,
                     format: coded(kAudioFormatAppleLossless, rate: 44_100, channels: 2, flags: 1),
                     rate: 44_100, channels: 2, seconds: 3)
  sources.append(Source(name: "ALAC 16/44100", url: alac, expectRate: 44_100, expectChannels: 2, tiers: [320, 256, 192]))
  // An AAC above the cap converts down (never up: the Dart plan decides).
  let aac = inputs.appendingPathComponent("aac320_44100.m4a")
  try writeCoreAudio(aac, type: kAudioFileM4AType, format: coded(kAudioFormatMPEG4AAC, rate: 44_100, channels: 2),
                     rate: 44_100, channels: 2, seconds: 3)
  sources.append(Source(name: "AAC 320/44100", url: aac, expectRate: 44_100, expectChannels: 2, tiers: [256, 192]))
} catch {
  check(false, "write Core Audio sources: \(error)")
}

var job = 0
for s in sources {
  let before = try Data(contentsOf: s.url)
  var sizes: [Int: Int] = [:]
  for kbps in s.tiers {
    job += 1
    let id = "tc-\(job)"
    // StreamConverter's names: <sha1-20>-<kbps>.m4a, made as .m4a.part.
    let final = conv.appendingPathComponent("\(String(format: "%020d", job))-\(kbps).m4a")
    let part = URL(fileURLWithPath: final.path + ".part")
    let t0 = Date()
    let r = call("toAac", [
      "jobId": id, "inputPath": s.url.path, "outputPath": part.path, "kbps": kbps,
      "pauseOnLowBattery": true, "lowBatteryFloor": 15, "durationToleranceMs": 500,
    ])
    let secs = Date().timeIntervalSince(t0)
    let ok = r["ok"] as? Bool == true && r["outputPath"] as? String == part.path
    check(ok, "\(s.name) -> AAC \(kbps): ok, at the .m4a.part path (\(String(format: "%.2f", secs)) s) \(ok ? "" : "\(r)")")
    guard ok else { continue }
    let inMs = (r["inputDurationMs"] as? NSNumber)?.int64Value ?? 0
    let outMs = (r["durationMs"] as? NSNumber)?.int64Value ?? 0
    check(abs(inMs - 3000) <= 120 && abs(outMs - inMs) <= 500,
          "\(s.name) -> AAC \(kbps): durations in \(inMs) ms, out \(outMs) ms")
    // As StreamConverter does next.
    try? FileManager.default.moveItem(at: part, to: final)
    guard let d = decode(final) else { check(false, "\(s.name) -> AAC \(kbps): decodes"); continue }
    check(d.formatID == kAudioFormatMPEG4AAC && d.rate == s.expectRate && d.channels == s.expectChannels,
          "\(s.name) -> AAC \(kbps): AAC-LC \(d.rate) Hz \(d.channels)ch (want \(s.expectRate) Hz \(s.expectChannels)ch)")
    check(abs(d.ms - inMs) <= 500 && d.rms > 0.01,
          "\(s.name) -> AAC \(kbps): decoded \(d.ms) ms, rms \(String(format: "%.3f", d.rms))")
    let size = (try? FileManager.default.attributesOfItem(atPath: final.path)[.size] as? Int) ?? 0
    sizes[kbps] = size
    // The audio's own rate, from the mdat payload (Core Audio also writes a
    // fixed ~56 KB `free` box after moov). Mono AAC-LC tops out at 256.
    let b = boxes(final)
    let mdat = b.first { $0.type == "mdat" }?.size ?? 0
    let measured = Double(max(0, mdat - 8)) * 8 / (Double(d.ms) / 1000) / 1000
    let want = Double(s.expectChannels == 1 ? min(kbps, 256) : kbps)
    check(measured > want * 0.75 && measured < want * 1.1,
          "\(s.name) -> AAC \(kbps): audio ~\(Int(measured)) kbps (want ~\(Int(want))), file \(size) bytes")
    let order = b.map { $0.type }
    check(order.first == "ftyp" && (order.firstIndex(of: "moov") ?? 99) < (order.firstIndex(of: "mdat") ?? -1),
          "\(s.name) -> AAC \(kbps): MP4 \(order.joined(separator: ",")) (moov before mdat)")
    let player = try? AVAudioPlayer(contentsOf: final)
    check(player != nil && abs((player?.duration ?? 0) * 1000 - Double(inMs)) <= 500,
          "\(s.name) -> AAC \(kbps): AVAudioPlayer opens it, \(String(format: "%.2f", player?.duration ?? 0)) s")
    let p = progress[id] ?? []
    check(!p.isEmpty && p.last == 1.0 && p == p.sorted(), "\(s.name) -> AAC \(kbps): progress 0..1 in order (\(p.count) events)")
  }
  if s.tiers.count == 3, let a = sizes[320], let b = sizes[256], let c = sizes[192] {
    let ok = s.expectChannels == 1 ? (a >= b && b > c) : (a > b && b > c)
    check(ok, "\(s.name): bytes fall with the tier (\(a), \(b), \(c))")
  }
  check((try? Data(contentsOf: s.url)) == before, "\(s.name): the original is unchanged")
}
check(leftovers(conv).isEmpty, "no staging file left after every tier")

// MARK: - Asked at once: queued, one at a time, all made

do {
  let src = inputs.appendingPathComponent("flac_16_44100_2ch.flac")
  var order: [String] = []
  var results: [String: [String: Any]] = [:]
  for i in 1...3 {
    let id = "q-\(i)"
    let out = conv.appendingPathComponent("queued-\(i).m4a.part")
    bridge.handle(FlutterMethodCall(methodName: "toAac", arguments: [
      "jobId": id, "inputPath": src.path, "outputPath": out.path, "kbps": [320, 256, 192][i - 1],
      "pauseOnLowBattery": false,
    ])) { v in
      order.append(id)
      results[id] = v as? [String: Any]
    }
  }
  let end = Date().addingTimeInterval(120)
  while order.count < 3 && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
  check(order == ["q-1", "q-2", "q-3"], "three at once finish in order: \(order)")
  check(results.values.allSatisfy { $0["ok"] as? Bool == true }, "three at once all made")
  check(leftovers(conv).isEmpty, "three at once: no staging file left")
}

// MARK: - The main thread stays free while it converts

do {
  let long = inputs.appendingPathComponent("long_24_96000.flac")
  try writeFlac(long, rate: 96_000, channels: 2, bits: 24, seconds: 60)
  var maxGap = 0.0
  var last = Date()
  let timer = Timer(timeInterval: 0.01, repeats: true) { _ in
    let now = Date()
    maxGap = max(maxGap, now.timeIntervalSince(last))
    last = now
  }
  RunLoop.main.add(timer, forMode: .common)
  let t0 = Date()
  let r = call("toAac", [
    "jobId": "long", "inputPath": long.path,
    "outputPath": conv.appendingPathComponent("long-256.m4a.part").path, "kbps": 256,
    "pauseOnLowBattery": true, "lowBatteryFloor": 15,
  ])
  timer.invalidate()
  let secs = Date().timeIntervalSince(t0)
  check(r["ok"] as? Bool == true, "60 s of 24/96 FLAC -> AAC 256 in \(String(format: "%.2f", secs)) s (\(String(format: "%.0f", 60 / secs))x real time)")
  check(maxGap < 0.1, "main thread never blocked more than 100 ms while converting (longest gap \(Int(maxGap * 1000)) ms)")

  // MARK: Cancelled mid-flight: no output, no staging file, input kept.
  let before = try Data(contentsOf: long)
  let out = conv.appendingPathComponent("cancelled-256.m4a.part")
  var res: [String: Any]?
  var cancelled = false
  bridge.onChunkWrittenForTesting = { id, frac in
    if id == "mid" && frac > 0.2 && !cancelled {
      cancelled = true
      // As the channel's `cancel` would, from another thread.
      bridge.handle(FlutterMethodCall(methodName: "cancel", arguments: ["jobId": "mid"])) { _ in }
    }
  }
  bridge.handle(FlutterMethodCall(methodName: "toAac", arguments: [
    "jobId": "mid", "inputPath": long.path, "outputPath": out.path, "kbps": 256,
    "pauseOnLowBattery": false,
  ])) { v in res = v as? [String: Any] }
  let end = Date().addingTimeInterval(120)
  while res == nil && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
  bridge.onChunkWrittenForTesting = nil
  check(res?["cancelled"] as? Bool == true && res?["code"] as? String == "cancelled",
        "cancelled mid-flight answers cancelled: \(res?["code"] ?? "nil")")
  check(!FileManager.default.fileExists(atPath: out.path) && leftovers(conv).isEmpty,
        "cancelled mid-flight: no output and no staging file")
  check((try? Data(contentsOf: long)) == before, "cancelled mid-flight: the original is unchanged")
}

// Cancelled before it starts.
do {
  _ = call("cancel", ["jobId": "pre"])
  let r = call("toAac", [
    "jobId": "pre", "inputPath": inputs.appendingPathComponent("flac_16_44100_2ch.flac").path,
    "outputPath": conv.appendingPathComponent("pre-256.m4a.part").path, "kbps": 256,
  ])
  check(r["code"] as? String == "cancelled" && r["cancelled"] as? Bool == true, "cancelled before it starts")
}

// MARK: - Errors answer a code and leave nothing

do {
  let src = inputs.appendingPathComponent("flac_16_44100_2ch.flac")
  func code(_ args: [String: Any]) -> String? { call("toAac", args)["code"] as? String }
  check(code(["jobId": "e1", "inputPath": inputs.appendingPathComponent("missing.flac").path,
              "outputPath": conv.appendingPathComponent("e1.m4a.part").path, "kbps": 256]) == "input_missing",
        "missing input: input_missing")
  check(code(["jobId": "e2", "inputPath": src.path, "outputPath": src.path, "kbps": 256]) == "same_path",
        "same path: same_path")
  check(code(["jobId": "e3", "inputPath": src.path,
              "outputPath": conv.appendingPathComponent("e3.m4a.part").path, "kbps": 128]) == "unsupported_bitrate",
        "128 kbps: unsupported_bitrate")
  let junk = inputs.appendingPathComponent("junk.flac")
  try Data((0..<65_536).map { _ in UInt8.random(in: 0...255) }).write(to: junk)
  check(code(["jobId": "e4", "inputPath": junk.path,
              "outputPath": conv.appendingPathComponent("e4.m4a.part").path, "kbps": 256]) == "codec_error",
        "not audio: codec_error")
  let opus = inputs.appendingPathComponent("song.opus")
  try Data("OggS".utf8 + [UInt8](repeating: 0, count: 4096)).write(to: opus)
  check(code(["jobId": "e5", "inputPath": opus.path,
              "outputPath": conv.appendingPathComponent("e5.m4a.part").path, "kbps": 256]) == "codec_error",
        "a format Core Audio can't read: codec_error")
  check(leftovers(conv).isEmpty
        && !FileManager.default.fileExists(atPath: conv.appendingPathComponent("e4.m4a.part").path),
        "after errors: no output and no staging file")
}

// MARK: - Low battery off the charger: paused, gives up at the timeout

do {
  bridge.batteryReader = { TranscodeBridge.BatterySnapshot(percent: 9, plugged: false, powerSave: false) }
  let st = call("batteryStatus", ["lowBatteryFloor": 15])
  check(st["isLow"] as? Bool == true && st["plugged"] as? Bool == false, "battery 9% unplugged reads low")
  let r = call("toAac", [
    "jobId": "bat", "inputPath": inputs.appendingPathComponent("flac_16_44100_2ch.flac").path,
    "outputPath": conv.appendingPathComponent("bat-256.m4a.part").path, "kbps": 256,
    "pauseOnLowBattery": true, "lowBatteryFloor": 15, "lowBatteryPauseTimeoutMs": 300,
  ])
  check(r["code"] as? String == "low_battery_timeout", "low battery: paused, then low_battery_timeout")
  bridge.batteryReader = { TranscodeBridge.BatterySnapshot(percent: 60, plugged: false, powerSave: true) }
  check(call("batteryStatus", ["lowBatteryFloor": 15])["isLow"] as? Bool == true, "Low Power Mode reads low")
  bridge.batteryReader = { TranscodeBridge.BatterySnapshot(percent: 9, plugged: true, powerSave: false) }
  let charging = call("toAac", [
    "jobId": "bat2", "inputPath": inputs.appendingPathComponent("flac_16_44100_2ch.flac").path,
    "outputPath": conv.appendingPathComponent("bat2-256.m4a.part").path, "kbps": 256,
    "pauseOnLowBattery": true, "lowBatteryFloor": 15,
  ])
  check(charging["ok"] as? Bool == true, "low battery on the charger converts")
  bridge.batteryReader = nil
  check(leftovers(conv).isEmpty, "after battery cases: no staging file")
}

print("\(checks - failures)/\(checks) checks passed")
if CommandLine.arguments.count <= 1 { try? FileManager.default.removeItem(at: work) }
exit(failures == 0 ? 0 : 1)
