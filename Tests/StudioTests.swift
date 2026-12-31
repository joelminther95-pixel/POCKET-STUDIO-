import AVFoundation
import Photos
import SwiftData
import UIKit
import XCTest

@testable import PocketStudio

final class StudioTests: XCTestCase {
  @MainActor func testProjectPersistence() throws {
    let config = ModelConfiguration(isStoredInMemoryOnly: true)
    let container = try ModelContainer(for: Project.self, configurations: config)
    let m = Movie(
      clips: [Clip(file: "demo.mp4", length: 10, upper: 8)],
      layers: [Layer(kind: .caption, start: 1, end: 3, text: "Hallo")])
    let p = try Project("Test", movie: m)
    container.mainContext.insert(p)
    try container.mainContext.save()
    let context = ModelContext(container)
    let saved = try XCTUnwrap(context.fetch(FetchDescriptor<Project>()).first)
    XCTAssertEqual(try saved.read(), m)
  }
  func testImportAnalysisAndExport() async throws {
    let url = try XCTUnwrap(
      Bundle(for: Self.self).url(forResource: "Fixture", withExtension: "mp4"))
    let before = try Data(contentsOf: url)
    let folder = Files.folder(UUID())
    defer { try? FileManager.default.removeItem(at: folder) }
    let clip = try await Files.video(url, to: folder)
    XCTAssertEqual(clip.length, 6, accuracy: 0.1)
    XCTAssertEqual(before, try Data(contentsOf: folder.appending(path: clip.file)))
    let analysis = try await Analyzer.run(clip, folder: folder, language: "off") { _, _ in }
    XCTAssertTrue(analysis.hasAudio)
    XCTAssertGreaterThan(analysis.samples.map(\.power).max() ?? 0, 0.01)
    let ranges = analysis.ranges(clip.duration, Options(), .talk)
    XCTAssertGreaterThanOrEqual(ranges.count, 2)
    var m = Movie(clips: [clip])
    m.split(0, at: 1.5)
    m.move(1, 0)
    XCTAssertEqual(m.clips.first?.lower, 1.5)
    m.layers = [Layer(kind: .caption, start: 0, end: 1.5, text: "Hallo")]
    XCTAssertTrue(m.srt.contains("00:00:01,500"))
    for hevc in [false, true] {
      for format in Format.allCases {
        m.format = format
        let ready = try await Engine.prepare(m, folder, pixels: 1080, fps: 30, exporting: true)
        let out = try await Engine.export(ready, hevc: hevc) { _ in }
        defer { try? FileManager.default.removeItem(at: out) }
        XCTAssertEqual(out.pathExtension, "mp4")
        let asset = AVURLAsset(url: out)
        let playable = try await asset.load(.isPlayable)
        XCTAssertTrue(playable)
        let videos = try await asset.loadTracks(withMediaType: .video)
        let video = try XCTUnwrap(videos.first)
        let descriptions = try await video.load(.formatDescriptions)
        let description = try XCTUnwrap(descriptions.first)
        XCTAssertEqual(
          CMFormatDescriptionGetMediaSubType(description),
          hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264)
        let rate = try await video.load(.nominalFrameRate)
        XCTAssertEqual(rate, 30, accuracy: 0.6)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 6, accuracy: 0.15)
        let gen = AVAssetImageGenerator(asset: asset)
        // Also check a frame after the caption, so text over black cannot pass.
        for second in [0.25, 4.5] {
          let frame = try await gen.image(at: timecode(second)).image
          XCTAssertEqual(CGSize(width: frame.width, height: frame.height), format.size(1080))
          var pixels = [UInt8](repeating: 0, count: 32 * 32)
          try pixels.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            let context = try XCTUnwrap(
              CGContext(
                data: bytes.baseAddress, width: 32, height: 32, bitsPerComponent: 8,
                bytesPerRow: 32, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.draw(frame, in: CGRect(x: 0, y: 0, width: 32, height: 32))
          }
          XCTAssertGreaterThan(Int(pixels.max()!) - Int(pixels.min()!), 20, format.rawValue)
        }
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let audio = try XCTUnwrap(tracks.first)
        let data = try await Analyzer.audio(asset, audio, clip) { _, _ in }
        let audioLength = try await audio.load(.timeRange).duration.seconds
        XCTAssertEqual(audioLength, 6, accuracy: 0.12)
        XCTAssertGreaterThan(data.last ?? 0, 0.01)
        let peak = data.max() ?? 0
        XCTAssertGreaterThan(peak, 0.01)
        print(
          "MP4 · \(format.rawValue) · \(hevc ? "HEVC":"H.264") · \(duration.seconds) s · Audio-RMS max. \(peak)"
        )
      }
    }
    XCTAssertEqual(try Data(contentsOf: url), before)
  }

  @MainActor func testPreviewAndTutorial() async throws {
    let source = try XCTUnwrap(Bundle.main.url(forResource: "Abendlicht", withExtension: "mp4"))
    var movie = Movie(clips: [Clip(file: source.lastPathComponent, length: 6, upper: 6)])
    movie.split(0, at: 3)
    let prepared = try await Engine.prepare(
      movie, source.deletingLastPathComponent(), pixels: 540, fps: 30)
    let item = prepared.playerItem()
    let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
    ])
    item.add(output)
    let player = AVPlayer(playerItem: item)
    defer { player.pause() }
    player.play()
    var seen = false
    for _ in 0..<120 {
      try await Task.sleep(for: .milliseconds(50))
      if item.status == .failed { throw item.error ?? StudioError("Preview fehlgeschlagen") }
      let t = player.currentTime()
      if t.seconds > 0.15,
        let buffer = output.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil)
      {
        XCTAssertEqual(CVPixelBufferGetWidth(buffer), 540)
        XCTAssertEqual(CVPixelBufferGetHeight(buffer), 960)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let ptr = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(
          to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        seen = (1..<9).contains { row in ptr[row * 100 * stride + 270 * 4] > 60 }
        if seen { break }
      }
    }
    XCTAssertTrue(seen, "Kein sichtbares Bild aus der Vorschau")
    player.pause()
    let ok = await player.seek(to: timecode(3.2), toleranceBefore: .zero, toleranceAfter: .zero)
    XCTAssertTrue(ok)
    XCTAssertEqual(movie.index(at: player.currentTime().seconds), 1)
  }

  func testPhotoLibraryWrite() async throws {
    guard ProcessInfo.processInfo.environment["POCKET_TEST_PHOTOS"] == "1" else {
      throw XCTSkip("Nur explizit auf einem freigegebenen Testgerät in Fotos schreiben.")
    }
    let file = try XCTUnwrap(
      Bundle(for: Self.self).url(forResource: "Fixture", withExtension: "mp4"))
    let m = Movie(clips: [Clip(file: file.lastPathComponent, length: 6, upper: 6)])
    let ready = try await Engine.prepare(
      m, file.deletingLastPathComponent(), pixels: 1080, fps: 30, exporting: true)
    let url = try await Engine.export(ready, hevc: false) { _ in }
    defer { try? FileManager.default.removeItem(at: url) }
    try await Files.save(url)
  }
  func testBuildAndOrientation() {
    #if POCKET_LOCAL
      XCTAssertTrue(Service.localTest)
      XCTAssertNil(Service.url)
    #else
      XCTAssertFalse(Service.localTest)
      XCTAssertEqual(Service.url?.host, "pocket-studio-auth.joelminther1.workers.dev")
    #endif
    let clip = Clip(file: "clip.mov", length: 82, upper: 82)
    let sensor = CGSize(width: 1920, height: 1080)
    for angle in [0.0, 90, 180, 270] {
      let rotation = CGAffineTransform(rotationAngle: angle * .pi / 180)
        .concatenating(.init(translationX: 1080, y: 1920))
      for format in Format.allCases {
        let size = format.size(1080)
        let transform = Engine.placement(sensor, rotation, size, clip, 41)
        let frame = CGRect(origin: .zero, size: sensor).applying(transform)
        XCTAssertEqual(frame.midX, size.width / 2, accuracy: 0.001)
        XCTAssertEqual(frame.midY, size.height / 2, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(frame.width + 0.001, size.width)
        XCTAssertGreaterThanOrEqual(frame.height + 0.001, size.height)
      }
    }
  }

  @MainActor func testOriginalAndNativeEdit() async throws {
    let source = try XCTUnwrap(
      Bundle(for: Self.self).url(forResource: "Fixture", withExtension: "mp4"))
    let folder = Files.folder(UUID())
    defer { try? FileManager.default.removeItem(at: folder) }
    let take = try await Files.video(source, to: folder)
    var m = Movie(clips: [take])
    let original = try await Engine.preview(m, folder)
    XCTAssertTrue(original.asset is AVURLAsset)
    XCTAssertNil(original.videoComposition)
    m.split(0, at: 2)
    let edit = try await Engine.preview(m, folder)
    XCTAssertEqual(edit.videoComposition?.instructions.count, 2)
    XCTAssertNil(edit.videoComposition?.customVideoCompositorClass)
    try MediaDiagnostics.activate()
    XCTAssertEqual(AVAudioSession.sharedInstance().category, .playback)
    for item in [original, edit] {
      try await checkPlayback(item, at: 0)
    }
  }

  @MainActor private func checkPlayback(_ item: AVPlayerItem, at start: Double) async throws {
    let player = AVPlayer(playerItem: item)
    let layer = AVPlayerLayer(player: player)
    layer.frame = CGRect(x: 0, y: 0, width: 270, height: 480)
    defer {
      player.pause()
      layer.player = nil
    }
    if start > 0 {
      let ok = await player.seek(to: timecode(start), toleranceBefore: .zero, toleranceAfter: .zero)
      XCTAssertTrue(ok)
    }
    player.play()
    for _ in 0..<240 {
      try await Task.sleep(for: .milliseconds(50))
      if item.status == .failed { break }
      if layer.isReadyForDisplay && player.currentTime().seconds > start + 1 {
        XCTAssertFalse(player.isMuted)
        XCTAssertTrue(item.tracks.contains { $0.isEnabled && $0.assetTrack?.mediaType == .audio })
        return
      }
    }
    XCTFail(MediaDiagnostics.playback(player, item))
  }

  @MainActor func testDeviceCameraMovie() async throws {
    #if targetEnvironment(simulator)
      throw XCTSkip("Kamera-Langtest nur auf einem physischen iPhone.")
    #else
      guard let name = ProcessInfo.processInfo.environment["POCKET_CAMERA_FILE"], !name.isEmpty
      else {
        throw XCTSkip("Kameraoriginal in Documents und POCKET_CAMERA_FILE erforderlich.")
      }
      let source = URL.documentsDirectory.appending(path: name)
      let folder = Files.folder(UUID())
      defer { try? FileManager.default.removeItem(at: folder) }
      let clip = try await Files.video(source, to: folder)
      XCTAssertGreaterThanOrEqual(clip.duration, 80)
      var m = Movie(clips: [clip])
      try MediaDiagnostics.activate()
      let item = try await Engine.preview(m, folder)
      try await checkPlayback(item, at: 0)
      m.split(0, at: 41)
      let edit = try await Engine.preview(m, folder)
      try await checkPlayback(edit, at: 40.5)
      for format in Format.allCases {
        m.format = format
        for hevc in [false, true] {
          let p = try await Engine.prepare(m, folder, pixels: 1080, fps: 30, exporting: true)
          XCTAssertTrue(p.sound)
          let url = try await Engine.export(p, hevc: hevc) { _ in }
          defer { try? FileManager.default.removeItem(at: url) }
          let asset = AVURLAsset(url: url)
          let audio = try await asset.loadTracks(withMediaType: .audio)
          let track = try XCTUnwrap(audio.first)
          let exported = Clip(file: url.lastPathComponent, length: m.duration, upper: m.duration)
          let levels = try await Analyzer.audio(asset, track, exported) { _, _ in }
          XCTAssertGreaterThan(levels.max() ?? 0, 0.001)
          try await checkPlayback(AVPlayerItem(asset: asset), at: m.duration - 3)
          if ProcessInfo.processInfo.environment["POCKET_TEST_PHOTOS"] == "1" {
            try await Files.save(url)
          }
        }
      }
    #endif
  }
}
