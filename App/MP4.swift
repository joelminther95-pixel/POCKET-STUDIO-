import AVFoundation

extension Engine {
  static func export(
    _ p: Prepared, hevc: Bool, progress: @escaping @Sendable (Double) async -> Void
  ) async throws -> URL {
    let url = Files.temp("mp4")
    let duration = try await p.asset.load(.duration)
    let size = p.video.renderSize
    let fps = Int((1 / p.video.frameDuration.seconds).rounded())
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let reader = try AVAssetReader(asset: p.asset)
    var completed = false
    defer {
      if !completed {
        if reader.status == .reading { reader.cancelReading() }
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: url)
      }
    }
    let codec: AVVideoCodecType = hevc ? .hevc : .h264
    let settings: [String: Any] = [
      AVVideoCodecKey: codec, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
      AVVideoCompressionPropertiesKey: [
        AVVideoExpectedSourceFrameRateKey: fps,
        AVVideoAverageBitRateKey: max(
          2_000_000, Int(Double(size.width * size.height) * Double(fps) * (hevc ? 0.12 : 0.18))),
        AVVideoAllowFrameReorderingKey: false,
      ] as [String: Any],
    ]
    guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
      throw StudioError("Das Gerät unterstützt diese Kombination aus Codec und Auflösung nicht.")
    }
    let videos = try await p.asset.loadTracks(withMediaType: .video)
    let input = AVAssetReaderVideoCompositionOutput(
      videoTracks: videos,
      videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    input.videoComposition = p.video
    let encoder = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    encoder.mediaTimeScale = 60000
    var streams: [(AVAssetReaderOutput, AVAssetWriterInput)] = [(input, encoder)]
    if p.sound {
      let tracks = try await p.asset.loadTracks(withMediaType: .audio)
      let audio = AVAssetReaderAudioMixOutput(
        audioTracks: tracks,
        audioSettings: [
          AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000.0, AVNumberOfChannelsKey: 2,
          AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
          AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
      audio.audioMix = p.mix
      let aac = AVAssetWriterInput(
        mediaType: .audio,
        outputSettings: [
          AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000.0, AVNumberOfChannelsKey: 2,
          AVEncoderBitRateKey: 192000,
        ])
      streams.append((audio, aac))
    }
    for (source, sink) in streams {
      guard reader.canAdd(source), writer.canAdd(sink) else {
        throw StudioError("Bild- oder Tonspur nicht kompatibel.")
      }
      source.alwaysCopiesSampleData = false
      reader.add(source)
      writer.add(sink)
    }
    try Task.checkCancellation()
    guard writer.startWriting() else {
      throw writer.error ?? StudioError("MP4-Encoder konnte nicht starten.")
    }
    writer.startSession(atSourceTime: .zero)
    guard reader.startReading() else {
      throw reader.error ?? StudioError("Videodecoder konnte nicht starten.")
    }
    // Each encoder drains independently. A full audio queue must never block video or vice versa.
    try await withThrowingTaskGroup(of: Void.self) { group in
      for (source, sink) in streams {
        group.addTask {
          var count = 0
          var lastReady = Date()
          while true {
            try Task.checkCancellation()
            guard writer.status == .writing else {
              throw writer.error ?? StudioError("Schreibvorgang unterbrochen.")
            }
            guard reader.status != .failed else {
              throw reader.error ?? StudioError("Fehler beim Lesen der Quelle.")
            }
            guard sink.isReadyForMoreMediaData else {
              if Date().timeIntervalSince(lastReady) > 45 {
                throw StudioError("Encoder reagiert nicht mehr.")
              }
              try await Task.sleep(for: .milliseconds(4))
              continue
            }
            lastReady = Date()
            guard let sample = source.copyNextSampleBuffer() else { break }
            guard sink.append(sample) else {
              throw writer.error ?? StudioError("Ein Medienblock konnte nicht geschrieben werden.")
            }
            count += 1
            if sink.mediaType == .video && count % 6 == 0 {
              await progress(
                min(0.98, CMSampleBufferGetPresentationTimeStamp(sample).seconds / duration.seconds)
              )
            }
          }
          sink.markAsFinished()
          guard count > 0 else {
            throw reader.error ?? StudioError("Leere Spur: " + sink.mediaType.rawValue)
          }
        }
      }
      while (try await group.next()) != nil {}
    }
    try Task.checkCancellation()
    guard reader.status == .completed else {
      throw reader.error ?? StudioError("Die Quelldatei konnte nicht vollständig gelesen werden.")
    }
    writer.endSession(atSourceTime: duration)
    await writer.finishWriting()
    guard writer.status == .completed else {
      throw writer.error ?? StudioError("MP4 konnte nicht abgeschlossen werden.")
    }
    try Task.checkCancellation()
    let asset = AVURLAsset(url: url)
    guard try await asset.load(.isPlayable),
      let video = try await asset.loadTracks(withMediaType: .video).first
    else { throw StudioError("Die Datei enthält kein abspielbares Video.") }
    let actual = try await video.load(.naturalSize)
    guard actual == size else {
      throw StudioError("Die ausgegebene Größe \(actual) weicht von \(size) ab.")
    }
    guard let desc = try await video.load(.formatDescriptions).first,
      CMFormatDescriptionGetMediaSubType(desc)
        == (hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264)
    else { throw StudioError("Der Encoder hat den gewählten Codec nicht geliefert.") }
    let seconds = try await video.load(.timeRange).duration.seconds
    guard abs(seconds - duration.seconds) < max(0.12, 2 / Double(fps)) else {
      throw StudioError("Das exportierte Video ist unvollständig.")
    }
    if p.sound {
      guard let track = try await asset.loadTracks(withMediaType: .audio).first,
        try await track.load(.timeRange).duration.seconds > 0
      else { throw StudioError("Die AAC-Tonspur fehlt.") }
    }
    let decoder = AVAssetImageGenerator(asset: asset)
    decoder.maximumSize = CGSize(width: 128, height: 128)
    _ = try await decoder.image(at: timecode(seconds * 0.5))
    completed = true
    await progress(1)
    return url
  }
}
