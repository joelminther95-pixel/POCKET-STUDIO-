import AVFoundation
import SwiftData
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
    for format in Format.allCases {
      m.format = format
      let ready = try await Engine.prepare(m, folder, pixels: 720, fps: 30, exporting: true)
      let out = try await Engine.export(ready, hevc: false) { _ in }
      defer { try? FileManager.default.removeItem(at: out) }
      XCTAssertEqual(out.pathExtension, "mp4")
      let asset = AVURLAsset(url: out)
      let playable = try await asset.load(.isPlayable)
      XCTAssertTrue(playable)
      let videos = try await asset.loadTracks(withMediaType: .video)
      let video = try XCTUnwrap(videos.first)
      let descriptions = try await video.load(.formatDescriptions)
      let description = try XCTUnwrap(descriptions.first)
      XCTAssertEqual(CMFormatDescriptionGetMediaSubType(description), kCMVideoCodecType_H264)
      let duration = try await asset.load(.duration)
      XCTAssertEqual(duration.seconds, 6, accuracy: 0.15)
      let gen = AVAssetImageGenerator(asset: asset)
      // Also check a frame after the caption, so text over black cannot pass.
      for second in [0.25, 4.5] {
        let frame = try await gen.image(at: timecode(second)).image
        XCTAssertEqual(CGSize(width: frame.width, height: frame.height), format.size(720))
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
      let peak = data.max() ?? 0
      XCTAssertGreaterThan(peak, 0.01)
      print("MP4 · \(format.rawValue) · H.264 · \(duration.seconds) s · Audio-RMS max. \(peak)")
    }
    XCTAssertEqual(try Data(contentsOf: url), before)
  }
}
