import AVFoundation
import CoreImage
import Speech
import Vision

enum Analyzer {
  typealias Report = @Sendable (String, Double) async -> Void
  static func speechAvailable(_ language: String) async -> Bool {
    guard language != "off", let rec = SFSpeechRecognizer(locale: Locale(identifier: language)),
      rec.supportsOnDeviceRecognition
    else { return false }
    let status = await withCheckedContinuation { c in
      SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
    }
    return status == .authorized && rec.isAvailable
  }
  static func recognize(_ url: URL, language: String, offset: Double) async throws -> [Word] {
    guard let rec = SFSpeechRecognizer(locale: Locale(identifier: language)),
      rec.supportsOnDeviceRecognition
    else { throw StudioError("Lokale Spracherkennung nicht verfügbar.") }
    let req = SFSpeechURLRecognitionRequest(url: url)
    req.requiresOnDeviceRecognition = true
    req.shouldReportPartialResults = false
    let stream = AsyncThrowingStream<[Word], Error> { sink in
      let job = rec.recognitionTask(with: req) { result, error in
        if let result, result.isFinal {
          sink.yield(
            result.bestTranscription.segments.map {
              Word(
                text: $0.substring, start: offset + $0.timestamp,
                end: offset + $0.timestamp + max(0.06, $0.duration))
            })
          sink.finish()
        } else if let error {
          sink.finish(throwing: error)
        }
      }
      sink.onTermination = { _ in job.cancel() }
    }
    for try await words in stream { return words }
    throw CancellationError()
  }
  static func audio(_ asset: AVAsset, _ track: AVAssetTrack, _ clip: Clip, _ report: Report)
    async throws -> [Double]
  {
    let reader = try AVAssetReader(asset: asset)
    reader.timeRange = CMTimeRange(start: timecode(clip.lower), end: timecode(clip.upper))
    let output = AVAssetReaderTrackOutput(
      track: track,
      outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true,
        AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false,
        AVLinearPCMIsBigEndianKey: false,
      ])
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? StudioError("Ton ist nicht lesbar.") }
    defer { reader.cancelReading() }
    var levels = [Double](repeating: 0, count: Int(ceil((clip.upper - clip.lower) * 2)))
    var last = -1
    while let buffer = output.copyNextSampleBuffer() {
      try Task.checkCancellation()
      let i = Int((CMSampleBufferGetPresentationTimeStamp(buffer).seconds - clip.lower) * 2)
      guard levels.indices.contains(i), let data = CMSampleBufferGetDataBuffer(buffer) else {
        continue
      }
      let length = CMBlockBufferGetDataLength(data)
      var floats = [Float](repeating: 0, count: length / 4)
      guard length > 0, length % 4 == 0,
        floats.withUnsafeMutableBytes({ bytes in
          CMBlockBufferCopyDataBytes(
            data, atOffset: 0, dataLength: length, destination: bytes.baseAddress!)
        }) == noErr
      else { continue }
      let rms = sqrt(Double(floats.reduce(Float.zero) { $0 + $1 * $1 }) / Double(floats.count))
      levels[i] = max(levels[i], rms)
      if i != last {
        last = i
        await report("Tonpegel", 0.2 * Double(i + 1) / Double(levels.count))
      }
    }
    if reader.status == .failed { throw reader.error ?? StudioError("Audioanalyse abgebrochen.") }
    return levels
  }
  static func run(_ clip: Clip, folder: URL, language: String, report: @escaping Report)
    async throws -> Analysis
  {
    let asset = AVURLAsset(url: folder.appending(path: clip.file))
    let track = try await asset.loadTracks(withMediaType: .audio).first
    let duration = clip.upper - clip.lower
    var levels: [Double] = []
    var words: [Word] = []
    var missed = 0
    if let track {
      levels = try await audio(asset, track, clip, report)
      if language != "off" {
        for start in stride(from: 0.0, to: duration, by: 48) {
          try Task.checkCancellation()
          await report("Sprache · \(Int(start)) s", 0.2 + 0.35 * start / duration)
          let url = Files.temp("m4a")
          defer { try? FileManager.default.removeItem(at: url) }
          guard
            let job = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A)
          else {
            missed += 1
            continue
          }
          job.timeRange = CMTimeRange(
            start: timecode(clip.lower + start), duration: timecode(min(48, duration - start)))
          do {
            try await job.export(to: url, as: .m4a)
            words += try await recognize(url, language: language, offset: start)
          } catch {
            try Task.checkCancellation()
            missed += 1
          }
        }
      }
    }
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: 320, height: 320)
    generator.requestedTimeToleranceBefore = timecode(0.18)
    generator.requestedTimeToleranceAfter = timecode(0.18)
    let count = Int(ceil(duration * 2))
    var previous: [UInt8] = []
    var face: Double?
    var decoded = 0
    var samples: [Sample] = []
    for i in 0..<count {
      try Task.checkCancellation()
      let t = Double(i) * 0.5
      var delta = 0.0
      var light = 1.0
      if let frame = try? await generator.image(at: timecode(clip.lower + t)).image {
        decoded += 1
        var bytes = [UInt8](repeating: 0, count: 144)
        bytes.withUnsafeMutableBytes { raw in
          let ctx = CGContext(
            data: raw.baseAddress, width: 16, height: 9, bitsPerComponent: 8, bytesPerRow: 16,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
          ctx?.draw(frame, in: CGRect(x: 0, y: 0, width: 16, height: 9))
        }
        light = Double(bytes.reduce(0) { $0 + Int($1) }) / (144 * 255)
        for (a, b) in zip(bytes, previous) { delta += abs(Double(a) - Double(b)) / (144 * 255) }
        previous = bytes
        if i % 2 == 0 || delta > 0.2 {
          let request = VNDetectFaceRectanglesRequest()
          try? VNImageRequestHandler(cgImage: frame, options: [:]).perform([request])
          face = request.results?.max(by: { $0.boundingBox.width < $1.boundingBox.width }).map {
            Double($0.boundingBox.midX)
          }
        }
      }
      samples.append(
        Sample(
          time: t, power: levels.indices.contains(i) ? levels[i] : 0, change: delta, light: light,
          face: face))
      let base = language == "off" || track == nil ? 0.2 : 0.55
      await report("Szenen und Gesichter", base + (1 - base) * Double(i + 1) / Double(count))
    }
    guard decoded > 0 else { throw StudioError("Keine Bilder für die Szenenanalyse lesbar.") }
    return Analysis(
      samples: samples, words: words, hasAudio: track != nil, missedSpeechBlocks: missed)
  }
}
