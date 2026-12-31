import AVFoundation
import CoreImage
import Photos
import UIKit

struct StudioError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}
enum MediaDiagnostics {
  static func describe(_ error: Error) -> String {
    var lines = [String]()
    var next: NSError? = error as NSError
    while let e = next, lines.count < 5 {
      let detail = [
        e.localizedDescription, e.localizedFailureReason, e.localizedRecoverySuggestion,
      ]
      .compactMap { $0 }.joined(separator: " ")
      lines.append("\(detail) [\(e.domain) \(e.code)]")
      next = e.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    return lines.joined(separator: "\n")
  }

  static func playback(_ player: AVPlayer, _ item: AVPlayerItem, cause: Error? = nil) -> String {
    let path =
      item.videoComposition == nil
      ? "Original"
      : (item.videoComposition?.customVideoCompositorClass == nil ? "AVFoundation" : "Core Image")
    let t = player.currentTime().seconds
    var lines = [
      "\(path) · \(t.isFinite ? t.clock : "–") · Player \(player.status.rawValue) / Item \(item.status.rawValue)"
    ]
    let audio = AVAudioSession.sharedInstance()
    let route = audio.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ", ")
    lines.append(
      "Audio · \(route) · System \(Int(audio.outputVolume * 100)) % · Player \(player.isMuted ? 0 : Int(player.volume * 100)) %"
    )
    if let cause = cause ?? item.error ?? player.error { lines.append(describe(cause)) }
    if let event = item.errorLog()?.events.last {
      lines.append("\(event.errorDomain) \(event.errorStatusCode) \(event.errorComment ?? "")")
    }
    if let reason = player.reasonForWaitingToPlay { lines.append(reason.rawValue) }
    return lines.joined(separator: "\n")
  }

  static func sourceReport(_ url: URL) async throws -> String {
    let source = try Files.source(url)
    let video = try await Files.videoTrack(source)
    let (size, transform, rate, formats, range) = try await video.load(
      .naturalSize, .preferredTransform, .nominalFrameRate, .formatDescriptions, .timeRange)
    let rect = CGRect(origin: .zero, size: size).applying(transform)
    let codec =
      formats.first.map { desc -> String in
        var bytes = CMFormatDescriptionGetMediaSubType(desc).bigEndian
        return withUnsafeBytes(of: &bytes) { String(decoding: $0, as: UTF8.self) }
      } ?? "?"
    let audio = try await source.loadTracks(withMediaType: .audio)
    let rotation = Int((atan2(transform.b, transform.a) * 180 / .pi).rounded())
    return
      "\(codec) · \(Int(rect.width)) × \(Int(rect.height)) · \(rotation)° · \(rate) fps · \(range.duration.seconds.clock) · Tonspuren \(audio.count)"
  }

  static func activate() throws {
    let audio = AVAudioSession.sharedInstance()
    try audio.setCategory(.playback, mode: .moviePlayback)
    try audio.setActive(true)
  }
}

enum Files {
  static func source(_ url: URL) throws -> AVURLAsset {
    guard FileManager.default.isReadableFile(atPath: url.path),
      (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0
    else {
      throw StudioError("Lokale Mediendatei fehlt oder ist leer · " + url.lastPathComponent)
    }
    return AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
  }

  static func videoTrack(_ asset: AVURLAsset) async throws -> AVAssetTrack {
    guard try await asset.load(.isPlayable) else {
      throw StudioError("iOS kann die Quelle nicht abspielen · " + asset.url.lastPathComponent)
    }
    for track in try await asset.loadTracks(withMediaType: .video) {
      let (enabled, size, range) = try await track.load(.isEnabled, .naturalSize, .timeRange)
      if enabled, size.width > 0, size.height > 0, range.duration.seconds > 0 { return track }
    }
    throw StudioError("Keine aktive Videospur · " + asset.url.lastPathComponent)
  }

  static let base = URL.applicationSupportDirectory.appending(path: "Studio")
  static func folder(_ id: UUID) -> URL { base.appending(path: id.uuidString) }
  static func temp(_ ext: String) -> URL {
    URL.temporaryDirectory.appending(path: "Pocket-" + UUID().uuidString + "." + ext)
  }
  static func copy(_ url: URL, to folder: URL) throws -> String {
    let active = url.startAccessingSecurityScopedResource()
    defer { if active { url.stopAccessingSecurityScopedResource() } }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let name = UUID().uuidString + "." + (url.pathExtension.isEmpty ? "mov" : url.pathExtension)
    try FileManager.default.copyItem(at: url, to: folder.appending(path: name))
    return name
  }
  static func duplicate(_ names: Set<String>, from: URL, to: URL) async throws {
    try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
    for name in names {
      try Task.checkCancellation()
      try FileManager.default.copyItem(at: from.appending(path: name), to: to.appending(path: name))
    }
  }
  static func video(_ url: URL, to folder: URL) async throws -> Clip {
    let name = try copy(url, to: folder)
    let dest = folder.appending(path: name)
    do {
      let asset = try source(dest)
      let track = try await videoTrack(asset)
      let range = try await track.load(.timeRange)
      let end = range.end.seconds
      guard end.isFinite, range.duration.seconds >= 0.2 else {
        throw StudioError("Video ist zu kurz.")
      }
      let probe = AVAssetImageGenerator(asset: asset)
      probe.maximumSize = CGSize(width: 192, height: 192)
      probe.appliesPreferredTrackTransform = true
      _ = try await probe.image(at: timecode(max(0, range.start.seconds) + 0.1))
      try Task.checkCancellation()
      return Clip(
        file: name, length: end, lower: max(0, range.start.seconds), upper: end,
        sourceStart: max(0, range.start.seconds))
    } catch {
      try? FileManager.default.removeItem(at: dest)
      throw error
    }
  }
  static func save(_ url: URL) async throws {
    guard FileManager.default.isReadableFile(atPath: url.path) else {
      throw StudioError("Die fertige MP4 ist nicht mehr verfügbar. Erstelle sie erneut.")
    }
    let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
    guard status == .authorized || status == .limited else {
      throw StudioError("Bitte erlaube in den Einstellungen das Hinzufügen zu Fotos.")
    }
    try await PHPhotoLibrary.shared().performChanges {
      let request = PHAssetCreationRequest.forAsset()
      request.addResource(with: .video, fileURL: url, options: nil)
    }
  }
}
func timecode(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 60000) }

struct Prepared {
  var asset: AVMutableComposition
  var video: AVMutableVideoComposition
  var mix: AVMutableAudioMix
  var duration: CMTime
  var audioEnd: Double
  var sound: Bool
  func playerItem() -> AVPlayerItem {
    let item = AVPlayerItem(asset: asset)
    item.videoComposition = video
    if sound { item.audioMix = mix }
    return item
  }
}
struct Shot {
  var start: Double
  var clip: Clip
  var transform: CGAffineTransform
}
// Render only visible text. Long transcripts must not keep thousands of RGBA bitmaps resident.
final class InkCache: @unchecked Sendable {
  private let cache = NSCache<NSUUID, Ink>()
  init() { cache.totalCostLimit = 64 * 1024 * 1024 }
  func ink(for l: Layer, width: CGFloat, folder: URL) throws -> Ink {
    if let hit = cache.object(forKey: l.id as NSUUID) { return hit }
    let value = try Ink.make(l, width: width, folder: folder)
    let bytes = value.images.reduce(0) { $0 + Int($1.extent.width * $1.extent.height) * 4 }
    cache.setObject(value, forKey: l.id as NSUUID, cost: bytes)
    return value
  }
}
final class Ink {
  init(layer: Layer, images: [CIImage]) {
    self.layer = layer
    self.images = images
  }
  var layer: Layer
  var images: [CIImage]
  static func make(_ l: Layer, width: CGFloat, folder: URL) throws -> Ink {
    if l.kind == .image {
      guard
        let im = CIImage(
          contentsOf: folder.appending(path: l.file), options: [.applyOrientationProperty: true])
      else { throw StudioError("Bild fehlt.") }
      let scale = width * l.size / im.extent.width
      return Ink(layer: l, images: [im.transformed(by: .init(scaleX: scale, y: scale))])
    }
    let font =
      UIFont(name: l.font, size: width * l.size) ?? UIFont.boldSystemFont(ofSize: width * l.size)
    let color =
      ["Blau": UIColor.systemCyan, "Gelb": .yellow, "Lila": .systemPurple][l.color] ?? .white
    let p = NSMutableParagraphStyle()
    p.alignment = .center
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    var images: [CIImage] = []
    let n = l.highlight ? l.words.count : 0
    for index in 0...n {
      let string = NSMutableAttributedString(
        string: l.text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: p])
      if index > 0 {
        let position = l.words.prefix(index - 1).reduce(0) { $0 + $1.text.utf16.count + 1 }
        let range = NSRange(location: position, length: l.words[index - 1].text.utf16.count)
        if NSMaxRange(range) <= string.length {
          string.addAttribute(.foregroundColor, value: UIColor.systemGreen, range: range)
        }
      }
      let w = width * 0.9
      let h = min(
        width * 2,
        ceil(
          string.boundingRect(
            with: CGSize(width: w, height: 10000),
            options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil
          ).height) + 24)
      let bitmap = UIGraphicsImageRenderer(size: CGSize(width: w + 24, height: h), format: format)
        .image { ctx in
          if l.shadow {
            ctx.cgContext.setShadow(
              offset: CGSize(width: 1, height: 3), blur: 6, color: UIColor.black.cgColor)
          }
          string.draw(in: CGRect(x: 12, y: 12, width: w, height: h - 24))
        }
      if let cg = bitmap.cgImage { images.append(CIImage(cgImage: cg)) }
    }
    return Ink(layer: l, images: images)
  }
}
enum Engine {
  // For a full, unedited take, let AVPlayer handle the camera matrix, HDR and audio directly.
  static func preview(_ m: Movie, _ folder: URL) async throws -> AVPlayerItem {
    if m.clips.count == 1, m.layers.isEmpty, let c = m.clips.first,
      c.lower == 0, c.upper == c.length, c.speed == 1, c.volume == 1,
      c.zoom == 1, c.endZoom == 1, c.focus == 0.5, c.focusPath == nil,
      !c.fade, c.brightness == 0, c.contrast == 1, c.saturation == 1
    {
      let asset = try Files.source(folder.appending(path: c.file))
      _ = try await Files.videoTrack(asset)
      let duration = try await asset.load(.duration)
      if abs(duration.seconds - c.upper) < 0.05 {
        let item = AVPlayerItem(asset: asset)
        item.forwardPlaybackEndTime = timecode(c.upper)
        return item
      }
    }
    return try await prepare(m, folder, pixels: 540, fps: 30).playerItem()
  }

  static func placement(
    _ natural: CGSize, _ transform: CGAffineTransform, _ canvas: CGSize,
    _ clip: Clip, _ local: Double
  ) -> CGAffineTransform {
    let rect = CGRect(origin: .zero, size: natural).applying(transform).standardized
    let sx = canvas.width / rect.width
    let sy = canvas.height / rect.height
    let zoom = clip.zoom + (clip.endZoom - clip.zoom) * local / clip.duration
    let scale = (clip.fit ? min(sx, sy) : max(sx, sy)) * zoom
    let w = rect.width * scale
    let x =
      w > canvas.width
      ? min(0, max(canvas.width - w, canvas.width / 2 - w * clip.horizontalFocus(at: local)))
      : (canvas.width - w) / 2
    return transform.concatenating(.init(scaleX: scale, y: scale))
      .concatenating(
        .init(translationX: x - rect.minX * scale, y: canvas.height / 2 - rect.midY * scale))
  }

  static func instruction(
    _ track: AVCompositionTrack, _ range: CMTimeRange, _ natural: CGSize,
    _ transform: CGAffineTransform, _ size: CGSize, _ c: Clip
  )
    -> AVMutableVideoCompositionInstruction
  {
    let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
    let instruction = AVMutableVideoCompositionInstruction()
    instruction.timeRange = range
    instruction.layerInstructions = [layer]
    let points = (c.focusPath ?? []).map { ($0.sourceTime - c.lower) / c.speed }
      .filter { $0 > 0 && $0 < c.duration }.sorted()
    var start = range.start
    var previous = placement(natural, transform, size, c, 0)
    for t in points + [c.duration] {
      let end = range.start + timecode(t)
      guard end > start else { continue }
      let next = placement(natural, transform, size, c, t)
      if previous == next {
        layer.setTransform(previous, at: start)
      } else {
        layer.setTransformRamp(
          fromStart: previous, toEnd: next,
          timeRange: CMTimeRange(start: start, end: end))
      }
      start = end
      previous = next
    }
    if c.fade {
      let d = timecode(min(0.22, c.duration / 2))
      layer.setOpacityRamp(
        fromStartOpacity: 0, toEndOpacity: 1,
        timeRange: CMTimeRange(start: range.start, duration: d))
      layer.setOpacityRamp(
        fromStartOpacity: 1, toEndOpacity: 0,
        timeRange: CMTimeRange(start: range.end - d, duration: d))
    }
    return instruction
  }

  static func prepare(_ m: Movie, _ folder: URL, pixels: Int, fps: Int, exporting: Bool = false)
    async throws -> Prepared
  {
    let asset = AVMutableComposition()
    guard
      let video = asset.addMutableTrack(
        withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid), !m.clips.isEmpty
    else { throw StudioError("Füge zuerst ein Video hinzu.") }
    var params: [AVAudioMixInputParameters] = []
    var shots: [Shot] = []
    video.naturalTimeScale = 60000
    video.preferredTransform = .identity
    var native: [AVMutableVideoCompositionInstruction] = []
    var sources: [String: AVURLAsset] = [:]
    let size = m.format.size(pixels)

    var cursor = CMTime.zero
    var has4K = false
    var maxRate: Float = 0
    var audioEnd = 0.0
    var primaryAudio: (AVMutableCompositionTrack, AVMutableAudioMixInputParameters)?
    func sound(
      _ source: AVAssetTrack, range: CMTimeRange, at: CMTime, speed: Double, gain: Double,
      primary: Bool = false
    )
      async throws
    {
      let actual = CMTimeRangeGetIntersection(range, otherRange: try await source.load(.timeRange))
      guard actual.duration.seconds > 0 else { return }
      let track: AVMutableCompositionTrack
      let input: AVMutableAudioMixInputParameters
      if primary, let existing = primaryAudio {
        (track, input) = existing
      } else {
        guard
          let added = asset.addMutableTrack(
            withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw StudioError("Die Tonspur konnte nicht angelegt werden.") }
        track = added
        input = AVMutableAudioMixInputParameters(track: added)
        params.append(input)
        if primary { primaryAudio = (track, input) }
      }
      let start = at + timecode((actual.start - range.start).seconds / speed)
      try track.insertTimeRange(actual, of: source, at: start)
      if speed != 1 {
        track.scaleTimeRange(
          CMTimeRange(start: start, duration: actual.duration),
          toDuration: timecode(actual.duration.seconds / speed))
      }
      audioEnd = max(audioEnd, start.seconds + actual.duration.seconds / speed)
      input.setVolume(Float(gain), at: start)
    }
    for c in m.clips {
      guard c.speed.isFinite, c.speed > 0, c.duration.isFinite, c.duration > 0 else {
        throw StudioError("Ungültige Schnittgrenzen.")
      }
      try Task.checkCancellation()
      let src = try sources[c.file] ?? Files.source(folder.appending(path: c.file))
      sources[c.file] = src
      let v = try await Files.videoTrack(src)
      let (natural, transform, rate) = try await v.load(
        .naturalSize, .preferredTransform, .nominalFrameRate)
      has4K = has4K || min(natural.width, natural.height) >= 2160
      maxRate = max(maxRate, rate)
      shots.append(Shot(start: cursor.seconds, clip: c, transform: transform))
      let valid = try await v.load(.timeRange)
      let range = CMTimeRangeGetIntersection(
        valid, otherRange: CMTimeRange(start: timecode(c.lower), end: timecode(c.upper)))
      guard range.duration.seconds > 0 else { throw StudioError("Schnitt außerhalb des Videos.") }
      try video.insertTimeRange(range, of: v, at: cursor)
      let d = timecode(c.duration)
      if range.duration != d {
        video.scaleTimeRange(CMTimeRange(start: cursor, duration: range.duration), toDuration: d)
      }
      native.append(
        instruction(video, CMTimeRange(start: cursor, duration: d), natural, transform, size, c))
      if let a = try await src.loadTracks(withMediaType: .audio).first {
        try await sound(a, range: range, at: cursor, speed: c.speed, gain: c.volume, primary: true)
      }
      cursor = cursor + d
    }
    if exporting && pixels == 2160 && !has4K {
      throw StudioError("Für 4K wird mindestens eine 4K-Quelle benötigt.")
    }
    if exporting && fps == 60 && maxRate < 59 {
      throw StudioError("Für 60 fps fehlt eine passende Quelle.")
    }
    var inks: [Layer] = []

    for l in m.layers where l.start < m.duration && l.end > l.start {
      try Task.checkCancellation()
      if l.kind == .audio {
        let src = AVURLAsset(url: folder.appending(path: l.file))
        guard let a = try await src.loadTracks(withMediaType: .audio).first else {
          throw StudioError("Keine Audiospur gefunden.")
        }
        let range = CMTimeRange(
          start: try await a.load(.timeRange).start,
          duration: timecode(min(l.end, m.duration) - l.start))
        try await sound(
          a, range: range, at: timecode(l.start), speed: 1, gain: l.volume * (m.duck ? 0.25 : 1))
      } else {
        inks.append(l)
      }
    }
    let mix = AVMutableAudioMix()
    mix.inputParameters = params
    let comp = AVMutableVideoComposition()
    if inks.isEmpty
      && m.clips.allSatisfy({ $0.brightness == 0 && $0.contrast == 1 && $0.saturation == 1 })
    {
      comp.instructions = native
    } else {
      comp.customVideoCompositorClass = StudioCompositor.self
      comp.instructions = [
        StudioInstruction(
          id: video.trackID, duration: cursor, shots: shots, overlays: inks, folder: folder)
      ]
    }
    comp.renderSize = size
    comp.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
    comp.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
    comp.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
    comp.frameDuration = CMTime(value: 1, timescale: Int32(fps))
    return Prepared(
      asset: asset, video: comp, mix: mix, duration: cursor,
      audioEnd: min(audioEnd, cursor.seconds), sound: !params.isEmpty)
  }
}

final class StudioInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable
{
  let timeRange: CMTimeRange
  let enablePostProcessing = false
  let containsTweening = true
  let passthroughTrackID = kCMPersistentTrackID_Invalid
  let requiredSourceTrackIDs: [NSValue]?
  let id: CMPersistentTrackID
  let timeline: [Shot]
  let overlays: [Layer]
  let folder: URL
  let cache = InkCache()
  init(id: CMPersistentTrackID, duration: CMTime, shots: [Shot], overlays: [Layer], folder: URL) {
    self.id = id
    requiredSourceTrackIDs = [NSNumber(value: id)]
    timeRange = CMTimeRange(start: .zero, duration: duration)
    timeline = shots
    self.overlays = overlays
    self.folder = folder
    super.init()
  }
  func render(_ request: AVAsynchronousVideoCompositionRequest, context: CIContext) {
    guard let source = request.sourceFrame(byTrackID: id),
      let target = request.renderContext.newPixelBuffer()
    else {
      request.finish(with: StudioError("Videobild konnte nicht geladen werden."))
      return
    }
    let t = request.compositionTime.seconds
    let size = request.renderContext.size
    let bounds = CGRect(origin: .zero, size: size)
    let shot = timeline.last(where: { $0.start <= t }) ?? timeline[0]
    let c = shot.clip
    let local = t - shot.start
    let zoom = c.zoom + (c.endZoom - c.zoom) * min(1, max(0, local / c.duration))
    let src = CIImage(cvPixelBuffer: source)
    let tr = shot.transform
    let oriented = src.transformed(
      by: CGAffineTransform(a: tr.a, b: -tr.b, c: -tr.c, d: tr.d, tx: 0, ty: 0))
    let sx = size.width / oriented.extent.width
    let sy = size.height / oriented.extent.height
    let scale = (c.fit ? min(sx, sy) : max(sx, sy)) * zoom
    var frame = oriented.transformed(by: .init(scaleX: scale, y: scale))
    let w = frame.extent.width
    let focus = c.horizontalFocus(at: local)
    let x =
      w > size.width
      ? min(0, max(size.width - w, size.width / 2 - w * focus)) : (size.width - w) / 2
    frame = frame.transformed(
      by: .init(translationX: x - frame.extent.minX, y: size.height / 2 - frame.extent.midY)
    )
    .applyingFilter(
      "CIColorControls",
      parameters: [
        kCIInputBrightnessKey: c.brightness, kCIInputContrastKey: c.contrast,
        kCIInputSaturationKey: c.saturation,
      ])
    if c.fade {
      let f = min(1, max(0, min(local, c.duration - local) / 0.22))
      frame = frame.applyingFilter(
        "CIColorMatrix",
        parameters: [
          "inputAVector": CIVector(x: 0, y: 0, z: 0, w: f),
          "inputRVector": CIVector(x: f, y: 0, z: 0, w: 0),
          "inputGVector": CIVector(x: 0, y: f, z: 0, w: 0),
          "inputBVector": CIVector(x: 0, y: 0, z: f, w: 0),
        ])
    }
    frame = frame.composited(over: CIImage(color: .black).cropped(to: bounds))
    for l in overlays where l.start <= t && t < l.end {
      let ink: Ink
      do { ink = try cache.ink(for: l, width: size.width, folder: folder) } catch {
        request.finish(with: error)
        return
      }
      guard !ink.images.isEmpty else { continue }
      let index = l.words.firstIndex(where: { $0.start <= t && t < $0.end }).map { $0 + 1 } ?? 0
      var image = ink.images[index < ink.images.count ? index : 0]
      if l.animated {
        let k = min(1, 0.7 + 2.5 * (t - l.start))
        image = image.transformed(by: .init(scaleX: k, y: k))
      }
      image = image.transformed(
        by: .init(
          translationX: size.width * l.x - image.extent.midX,
          y: size.height * (1 - l.y) - image.extent.midY))
      frame = image.composited(over: frame)
    }
    context.render(
      frame.cropped(to: bounds), to: target, bounds: bounds,
      colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    request.finish(withComposedVideoFrame: target)
  }
}

// Request original frames explicitly, and map the oriented extent onto the output canvas once.
final class StudioCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
  private let queue = DispatchQueue(label: "studio.frames", qos: .userInitiated)
  private let context = CIContext(options: [.cacheIntermediates: false])
  private let lock = NSLock()
  private var epoch = 0
  var sourcePixelBufferAttributes: [String: any Sendable]? {
    [
      kCVPixelBufferPixelFormatTypeKey as String: [
        kCVPixelFormatType_32BGRA, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
      ]
    ]
  }
  var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
    [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
  }
  func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}
  func cancelAllPendingVideoCompositionRequests() { lock.withLock { epoch += 1 } }
  func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
    let version = lock.withLock { epoch }
    queue.async { [self] in
      guard lock.withLock({ epoch == version }) else {
        request.finishCancelledRequest()
        return
      }
      guard let plan = request.videoCompositionInstruction as? StudioInstruction else {
        request.finish(with: StudioError("Videoplan fehlt."))
        return
      }
      autoreleasepool { plan.render(request, context: context) }
    }
  }
}
