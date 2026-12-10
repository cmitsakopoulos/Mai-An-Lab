import AudioToolbox
import Foundation

enum PcmDecoder {
  static let sampleRate = 22_050
  private static let windowSeconds = 120

  /// Matches Mai An's mobile analysis window and the Dart analyser's int16 input.
  static func decode(_ source: URL) throws -> URL {
    var opened: ExtAudioFileRef?
    try check(ExtAudioFileOpenURL(source as CFURL, &opened))
    guard let file = opened else { throw CocoaError(.fileReadCorruptFile) }
    defer { ExtAudioFileDispose(file) }

    var original = AudioStreamBasicDescription()
    var size = UInt32(MemoryLayout.size(ofValue: original))
    try check(ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &size, &original))
    var frames: Int64 = 0
    size = UInt32(MemoryLayout.size(ofValue: frames))
    try check(ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileLengthFrames, &size, &frames))

    var mono = AudioStreamBasicDescription(
      mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
      mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2,
      mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
    try check(ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat,
                                     UInt32(MemoryLayout.size(ofValue: mono)), &mono))
    let start = (frames - Int64(original.mSampleRate * Double(windowSeconds))) / 2
    if start > 0 { try check(ExtAudioFileSeek(file, start)) }

    // At most 5.1 MiB. Publish only a complete file for Dart to read and delete.
    let maxFrames = sampleRate * windowSeconds
    var pcm = Data()
    var samples = [Int16](repeating: 0, count: 8192)
    try samples.withUnsafeMutableBytes { bytes in
      while pcm.count / 2 < maxFrames {
        var count = UInt32(min(bytes.count / 2, maxFrames - pcm.count / 2))
        var buffers = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
          mNumberChannels: 1, mDataByteSize: count * 2, mData: bytes.baseAddress))
        try check(ExtAudioFileRead(file, &count, &buffers))
        if count == 0 { break }
        pcm.append(contentsOf: bytes.prefix(Int(count) * 2))
      }
    }
    guard !pcm.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).appendingPathExtension("pcm")
    try pcm.write(to: output, options: .atomic)
    return output
  }

  private static func check(_ status: OSStatus) throws {
    if status != noErr { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
  }
}
