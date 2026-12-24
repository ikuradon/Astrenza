#if DEBUG
  import AVFoundation
  import CoreGraphics
  import NostrKit

  /// Videos for the fixture account and the tests, without network: a clip of twenty seconds, made on the device when it
  /// is first asked for, and a file the system has no decoder for.
  enum FixtureVideos {
    static let length = 20
    private static let clip = Task { await makeClip() }

    static let parts = VideoParts(
      asset: { AVURLAsset(url: $0.pathExtension == "mp4" ? await clip.value : unplayable()) },
      sound: VideoParts.app.sound)

    private static func file(_ name: String) -> URL { .temporaryDirectory.appending(path: "fixture-\(name)") }

    /// The first bytes of a WebM file.
    private static func unplayable() -> URL {
      let url = file("clip.webm")
      try? Data([0x1A, 0x45, 0xDF, 0xA3]).write(to: url)
      return url
    }

    private static let (width, height, rate) = (640, 360, 10)
    private static let samples = 44_100 / rate

    /// A sun that crosses the sky, and silence.
    private static func makeClip() async -> URL {
      let url = file("clip.mp4")
      try? FileManager.default.removeItem(at: url)
      guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return url }
      let frames = AVAssetWriterInput(
        mediaType: .video,
        outputSettings: [
          AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
      let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: frames)
      let sound = AVAssetWriterInput(
        mediaType: .audio,
        outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1])
      writer.add(frames)
      writer.add(sound)
      guard writer.startWriting() else { return url }
      writer.startSession(atSourceTime: .zero)
      for number in 0..<(length * rate) {
        while !(frames.isReadyForMoreMediaData && sound.isReadyForMoreMediaData), writer.status == .writing {
          await Task.yield()
        }
        let time = CMTime(value: CMTimeValue(number), timescale: CMTimeScale(rate))
        guard let frame = frame(number), let silence = try? silence(at: time),
          pixels.append(frame, withPresentationTime: time),
          sound.append(silence)
        else { break }
      }
      frames.markAsFinished()
      sound.markAsFinished()
      await writer.finishWriting()
      return url
    }

    private static func frame(_ number: Int) -> CVPixelBuffer? {
      var buffer: CVPixelBuffer?
      CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
      guard let buffer else { return nil }
      CVPixelBufferLockBaseAddress(buffer, [])
      defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
      guard
        let context = CGContext(
          data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
      else { return nil }
      context.setFillColor(CGColor(srgbRed: 0.45, green: 0.7, blue: 0.95, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: width, height: height))
      context.setFillColor(CGColor(srgbRed: 1, green: 0.85, blue: 0.3, alpha: 1))
      let across = CGFloat(width * number / (length * rate))
      context.fillEllipse(in: CGRect(x: across - 30, y: 220, width: 60, height: 60))
      context.setFillColor(CGColor(srgbRed: 0.2, green: 0.5, blue: 0.3, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: width, height: 110))
      return buffer
    }

    private static func silence(at time: CMTime) throws -> CMSampleBuffer {
      let format = try CMAudioFormatDescription(
        audioStreamBasicDescription: AudioStreamBasicDescription(
          mSampleRate: 44_100, mFormatID: kAudioFormatLinearPCM,
          mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: 2,
          mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0))
      let block = try CMBlockBuffer(length: samples * 2, flags: .assureMemoryNow)
      try block.fillDataBytes(with: 0)
      return try CMSampleBuffer(
        dataBuffer: block, formatDescription: format, numSamples: samples, presentationTimeStamp: time,
        packetDescriptions: [])
    }
  }

  /// The newest posts of the fixture `account-videos`.
  extension FixtureTimeline {
    static let photo = "https://media.example.com/hills.jpg"
    static let videos = [
      video(
        author: 2, minutes: 60, "A clip and a picture.", ["clip.mp4", "hills.jpg"],
        alt: ["The sun crosses the sky", "Hills"]),
      video(author: 3, minutes: 59, "In a format this phone does not know.", ["clip.webm"]),
      video(author: 4, minutes: 58, "Under a cover.", ["covered.mp4"], tags: [["content-warning", "a synthetic one"]]),
    ]

    private static func video(
      author: Int, minutes: Int64, _ text: String, _ names: [String], alt: [String] = [], tags: [Tag] = []
    ) -> Event {
      let entries = names.enumerated().map { index, name in
        Tag(
          ["imeta", "url https://media.example.com/\(name)"]
            + (name.hasSuffix("jpg") ? ["dim 1600x1200"] : ["dim 640x360", "blurhash LsCIq1eqfjf7?df%fQfjozfjfQfQ"])
            + (alt.isEmpty ? [] : ["alt \(alt[index])"]))
      }
      return event(
        author: author, at: start + 39 * 600 + minutes * 60, kind: 1, tags: entries + tags,
        content: ([text] + names.map { "https://media.example.com/\($0)" }).joined(separator: "\n"))
    }
  }
#endif
