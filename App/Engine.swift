import AVFoundation
import CoreImage
import Photos
import UIKit

struct StudioError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}
enum Files {
  static let base = URL.applicationSupportDirectory.appending(path: "Studio")
  static func folder(_ id: UUID) -> URL { base.appending(path: id.uuidString) }
  static func temp(_ ext: String) -> URL {
    URL.temporaryDirectory.appending(path: "Pocket-" + UUID().uuidString + "." + ext)
  }
  static func copy(_ url: URL, to folder: URL) throws -> String {
    let active = url.startAccessingSecurityScopedResource()
    defer { if active { url.stopAccessingSecurityScopedResource() } }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let name = UUID().uuidString + "." + url.pathExtension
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
      let asset = AVURLAsset(url: dest)
      guard let track = try await asset.loadTracks(withMediaType: .video).first else {
        throw StudioError("Keine Videospur gefunden.")
      }
      let range = try await track.load(.timeRange)
      let end = range.end.seconds
      guard end.isFinite, range.duration.seconds >= 0.2 else {
        throw StudioError("Video ist zu kurz.")
      }
      return Clip(file: name, length: end, lower: max(0, range.start.seconds), upper: end)
    } catch {
      try? FileManager.default.removeItem(at: dest)
      throw error
    }
  }
  static func save(_ url: URL) async throws {
    let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
    guard status == .authorized || status == .limited else {
      throw StudioError("Bitte erlaube in den Einstellungen das Hinzufügen zu Fotos.")
    }
    try await PHPhotoLibrary.shared().performChanges {
      PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
    }
  }
}
func timecode(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 60000) }

struct Prepared {
  var asset: AVMutableComposition
  var video: AVMutableVideoComposition
  var mix: AVMutableAudioMix
  var sound: Bool
  func playerItem() -> AVPlayerItem {
    let item = AVPlayerItem(asset: asset)
    item.videoComposition = video
    item.audioMix = mix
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
    let size = m.format.size(pixels)
    let bounds = CGRect(origin: .zero, size: size)
    var cursor = CMTime.zero
    var has4K = false
    var maxRate: Float = 0
    func sound(_ source: AVAssetTrack, range: CMTimeRange, at: CMTime, speed: Double, gain: Double)
      async throws
    {
      let actual = CMTimeRangeGetIntersection(range, otherRange: try await source.load(.timeRange))
      guard actual.duration.seconds > 0,
        let track = asset.addMutableTrack(
          withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
      else { return }
      let start = at + timecode((actual.start - range.start).seconds / speed)
      try track.insertTimeRange(actual, of: source, at: start)
      track.scaleTimeRange(
        CMTimeRange(start: start, duration: actual.duration),
        toDuration: timecode(actual.duration.seconds / speed))
      let input = AVMutableAudioMixInputParameters(track: track)
      input.setVolume(Float(gain), at: start)
      params.append(input)
    }
    for c in m.clips {
      try Task.checkCancellation()
      let src = AVURLAsset(url: folder.appending(path: c.file))
      guard let v = try await src.loadTracks(withMediaType: .video).first else {
        throw StudioError("Video fehlt oder ist nicht lesbar.")
      }
      let (natural, transform, rate) = try await v.load(
        .naturalSize, .preferredTransform, .nominalFrameRate)
      has4K = has4K || min(natural.width, natural.height) >= 2160
      maxRate = max(maxRate, rate)
      shots.append(Shot(start: cursor.seconds, clip: c, transform: transform))
      let range = CMTimeRange(start: timecode(c.lower), end: timecode(c.upper))
      try video.insertTimeRange(range, of: v, at: cursor)
      let d = timecode(c.duration)
      video.scaleTimeRange(CMTimeRange(start: cursor, duration: range.duration), toDuration: d)
      if let a = try await src.loadTracks(withMediaType: .audio).first {
        try await sound(a, range: range, at: cursor, speed: c.speed, gain: c.volume)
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
    let cache = InkCache()
    for l in m.layers where l.start < m.duration && l.end > l.start {
      try Task.checkCancellation()
      if l.kind == .audio {
        let src = AVURLAsset(url: folder.appending(path: l.file))
        guard let a = try await src.loadTracks(withMediaType: .audio).first else {
          throw StudioError("Keine Audiospur gefunden.")
        }
        let range = CMTimeRange(start: .zero, duration: timecode(min(l.end, m.duration) - l.start))
        try await sound(
          a, range: range, at: timecode(l.start), speed: 1, gain: l.volume * (m.duck ? 0.25 : 1))
      } else {
        inks.append(l)
      }
    }
    let mix = AVMutableAudioMix()
    mix.inputParameters = params
    let timeline = shots
    let overlays = inks
    let comp = AVMutableVideoComposition(
      asset: asset,
      applyingCIFiltersWithHandler: { request in
        let t = request.compositionTime.seconds
        let shot = timeline.last(where: { $0.start <= t }) ?? timeline[0]
        let c = shot.clip
        let local = t - shot.start
        let zoom = c.zoom + (c.endZoom - c.zoom) * min(1, max(0, local / c.duration))
        let src = request.sourceImage
        let tr = shot.transform
        let oriented = src.transformed(
          by: CGAffineTransform(a: tr.a, b: -tr.b, c: -tr.c, d: tr.d, tx: 0, ty: 0))
        let sx = size.width / oriented.extent.width
        let sy = size.height / oriented.extent.height
        let scale = (c.fit ? min(sx, sy) : max(sx, sy)) * zoom
        var frame = oriented.transformed(by: .init(scaleX: scale, y: scale))
        let w = frame.extent.width
        let x =
          w > size.width
          ? min(0, max(size.width - w, size.width / 2 - w * c.focus)) : (size.width - w) / 2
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
        request.finish(with: frame.cropped(to: bounds), context: nil)
      })
    comp.renderSize = size
    comp.frameDuration = CMTime(value: 1, timescale: Int32(fps))
    return Prepared(asset: asset, video: comp, mix: mix, sound: !params.isEmpty)
  }
  static func export(
    _ p: Prepared, hevc: Bool, progress: @escaping @Sendable (Double) async -> Void
  ) async throws -> URL {
    let preset = hevc ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetHighestQuality
    guard let job = AVAssetExportSession(asset: p.asset, presetName: preset),
      job.supportedFileTypes.contains(.mp4)
    else { throw StudioError("Exportformat auf diesem Gerät nicht verfügbar.") }
    job.videoComposition = p.video
    job.audioMix = p.mix
    let out = Files.temp("mp4")
    let monitor = Task {
      for await state in job.states(updateInterval: 0.25) {
        if case .exporting(let value) = state { await progress(value.fractionCompleted) }
      }
    }
    defer { monitor.cancel() }
    do {
      try await job.export(to: out, as: .mp4)
      try Task.checkCancellation()
      let result = AVURLAsset(url: out)
      let videos = try await result.loadTracks(withMediaType: .video)
      let audio = try await result.loadTracks(withMediaType: .audio)
      guard let v = videos.first, !p.sound || !audio.isEmpty, try await result.load(.isPlayable),
        try await v.load(.naturalSize) == p.video.renderSize,
        abs(Double(try await v.load(.nominalFrameRate)) - 1 / p.video.frameDuration.seconds) < 1.0,
        let desc = try await v.load(.formatDescriptions).first,
        CMFormatDescriptionGetMediaSubType(desc)
          == (hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264)
      else {
        throw StudioError("Ausgabeprüfung fehlgeschlagen. Andere Auflösung oder Codec wählen.")
      }
      return out
    } catch {
      try? FileManager.default.removeItem(at: out)
      throw error
    }
  }
}
