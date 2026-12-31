import AVFoundation

extension Engine {
  static func export(
    _ p: Prepared, hevc: Bool, progress: @escaping @Sendable (Double) async -> Void
  ) async throws -> URL {
    do {
      return try await write(p, hevc: hevc, progress: progress)
    } catch {
      try Task.checkCancellation()
      let first = MediaDiagnostics.describe(error)
      let preset = hevc ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetHighestQuality
      guard let session = AVAssetExportSession(asset: p.asset, presetName: preset),
        session.supportedFileTypes.contains(.mp4)
      else {
        throw StudioError("Reader/Writer · " + first + "\nKein kompatibles MP4-Systempreset.")
      }
      let file = Files.temp("mp4")
      session.videoComposition = p.video
      if p.sound { session.audioMix = p.mix }
      session.timeRange = CMTimeRange(start: .zero, duration: p.duration)
      let monitor = Task {
        for await state in session.states(updateInterval: 0.3) {
          if case .exporting(let value) = state {
            await progress(min(0.98, value.fractionCompleted))
          }
        }
      }
      defer { monitor.cancel() }
      do {
        try await session.export(to: file, as: .mp4)
        try await validate(file, p, hevc: hevc)
        try Task.checkCancellation()
        monitor.cancel()
        await progress(1)
        return file
      } catch {
        try? FileManager.default.removeItem(at: file)
        try Task.checkCancellation()
        throw StudioError(
          "Reader/Writer · " + first + "\nSystemexport · " + MediaDiagnostics.describe(error))
      }
    }
  }

  private static func write(
    _ p: Prepared, hevc: Bool, progress: @escaping @Sendable (Double) async -> Void
  ) async throws -> URL {
    let url = Files.temp("mp4")
    let duration = p.duration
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
    reader.timeRange = CMTimeRange(start: .zero, duration: duration)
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
    let format =
      p.video.customVideoCompositorClass == nil
      ? kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange : kCVPixelFormatType_32BGRA
    let input = AVAssetReaderVideoCompositionOutput(
      videoTracks: videos,
      videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: format])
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
    await writer.finishWriting()
    guard writer.status == .completed else {
      throw writer.error ?? StudioError("MP4 konnte nicht abgeschlossen werden.")
    }
    try Task.checkCancellation()
    try await validate(url, p, hevc: hevc)
    try Task.checkCancellation()
    completed = true
    await progress(1)
    return url
  }

  private static func validate(_ url: URL, _ p: Prepared, hevc: Bool) async throws {
    let duration = p.duration
    let size = p.video.renderSize
    let fps = Int((1 / p.video.frameDuration.seconds).rounded())
    let asset = try Files.source(url)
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
    let rate = try await video.load(.nominalFrameRate)
    guard abs(rate - Float(fps)) < 0.6 else {
      throw StudioError("Bildrate · \(rate) statt \(fps) fps.")
    }
    let seconds = try await video.load(.timeRange).duration.seconds
    guard abs(seconds - duration.seconds) < max(0.12, 2 / Double(fps)) else {
      throw StudioError("Dauer · \(seconds) statt \(duration.seconds) Sekunden.")
    }
    if p.sound {
      guard let track = try await asset.loadTracks(withMediaType: .audio).first,
        let description = try await track.load(.formatDescriptions).first,
        CMFormatDescriptionGetMediaSubType(description) == kAudioFormatMPEG4AAC
      else { throw StudioError("Die AAC-Tonspur fehlt.") }
      let actual = try await track.load(.timeRange)
      guard actual.duration.seconds > 0, actual.end.seconds + 0.12 >= p.audioEnd else {
        throw StudioError("Ton endet bei \(actual.end.seconds) s, erwartet bis \(p.audioEnd) s.")
      }
      let audioReader = try AVAssetReader(asset: asset)
      let output = AVAssetReaderTrackOutput(
        track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
      guard audioReader.canAdd(output) else { throw StudioError("AAC-Decoder nicht verfügbar.") }
      audioReader.add(output)
      defer { audioReader.cancelReading() }
      guard audioReader.startReading(), let buffer = output.copyNextSampleBuffer(),
        CMSampleBufferGetNumSamples(buffer) > 0
      else {
        throw audioReader.error ?? StudioError("AAC enthält keine lesbaren Tonsamples.")
      }
    }
    let decoder = AVAssetImageGenerator(asset: asset)
    decoder.maximumSize = CGSize(width: 128, height: 128)
    decoder.requestedTimeToleranceBefore = timecode(0.1)
    decoder.requestedTimeToleranceAfter = timecode(0.1)
    for t in [0.0, seconds * 0.5, max(0, seconds - 0.12)] {
      try Task.checkCancellation()
      _ = try await decoder.image(at: timecode(t))
    }
  }
}
