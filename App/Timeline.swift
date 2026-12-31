import Foundation

enum Format: String, Codable, CaseIterable {
  case portrait = "9:16"
  case landscape = "16:9"
  case square = "1:1"
  func size(_ pixels: Int) -> CGSize {
    let long = (pixels * 16 / 9 + 1) / 2 * 2
    return CGSize(
      width: self == .landscape ? long : pixels, height: self == .portrait ? long : pixels)
  }
}
enum Style: String, Codable, CaseIterable {
  case gaming = "Gaming"
  case reaction = "Reactions"
  case podcast = "Podcast"
  case vlog = "Vlog"
  case cinema = "Cinematic"
  case talk = "Talking Head"
  var zoom: Double { [1.18, 1.14, 1.04, 1.08, 1.05, 1.1][Self.allCases.firstIndex(of: self)!] }
  var visualWeight: Double { self == .gaming || self == .cinema || self == .vlog ? 2 : 0.6 }
  var symbol: String {
    ["gamecontroller", "face.smiling", "mic", "camera", "film", "person.crop.rectangle"][
      Self.allCases.firstIndex(of: self)!]
  }
}
struct Word: Codable, Equatable {
  var text: String
  var start, end: Double
}
struct FocusPoint: Codable, Equatable {
  var sourceTime: Double
  var x: Double
}
struct Clip: Identifiable, Codable, Equatable {
  var id = UUID()
  var file: String
  var length: Double
  var lower = 0.0
  var upper: Double
  var speed = 1.0, volume = 1.0, brightness = 0.0, contrast = 1.0, saturation = 1.0
  var zoom = 1.0, endZoom = 1.0, focus = 0.5
  var fade = false, fit = false
  var focusPath: [FocusPoint]?
  var sourceStart: Double?
  func horizontalFocus(at local: Double) -> Double {
    guard let path = focusPath, let first = path.first else { return focus }
    let t = lower + local * speed
    var a = first
    for b in path.dropFirst() {
      if t <= b.sourceTime {
        let amount = min(1, max(0, (t - a.sourceTime) / max(0.001, b.sourceTime - a.sourceTime)))
        return a.x + (b.x - a.x) * amount
      }
      a = b
    }
    return a.x
  }
  var duration: Double { (upper - lower) / speed }
  func slice(_ from: Double, _ to: Double) -> Clip {
    var c = self
    c.id = UUID()
    c.lower = lower + from * speed
    c.upper = min(upper, lower + to * speed)
    c.zoom = zoom + (endZoom - zoom) * from / duration
    c.endZoom = zoom + (endZoom - zoom) * to / duration
    return c
  }
}
enum Kind: String, Codable, CaseIterable {
  case audio = "Audio"
  case text = "Text"
  case caption = "Untertitel"
  case image = "Bild"
  case sticker = "Sticker"
}
struct Layer: Codable, Identifiable, Equatable {
  var id = UUID()
  var kind: Kind
  var start, end: Double
  var text = ""
  var file = ""
  var x = 0.5, y = 0.75, size = 0.07, volume = 0.5
  var color = "Weiß", font = "AvenirNext-Bold"
  var shadow = true, animated = false, highlight = true
  var words: [Word] = []
}
struct Movie: Codable, Equatable {
  var clips: [Clip] = []
  var layers: [Layer] = []
  var format = Format.portrait
  var style = Style.talk
  var duck = false
  // Optional fields allow documents from 1.0 to decode without a store migration.
  var assisted: Bool?
  var manualEdit: Bool?
  var rewardEligible: Bool {
    guard assisted == false, manualEdit == true, let first = clips.first, duration >= 0.2 else {
      return false
    }
    if layers.contains(where: {
      $0.start < duration && $0.end > $0.start && (!$0.file.isEmpty || !$0.text.isEmpty)
    }) {
      return true
    }
    var expected = first.sourceStart ?? 0
    for c in clips {
      if c.file != first.file || abs(c.lower - expected) > 0.001 || c.speed != 1 || c.volume != 1
        || c.brightness != 0 || c.contrast != 1 || c.saturation != 1 || c.zoom != 1
        || c.endZoom != 1 || c.focus != 0.5 || c.fade || c.fit
      {
        return true
      }
      expected = c.upper
    }
    return abs(expected - first.length) > 0.001
  }
  func index(at t: Double) -> Int? {
    guard !clips.isEmpty else { return nil }
    var end = 0.0
    for (i, c) in clips.enumerated() {
      end += c.duration
      if t < end - 0.000001 { return i }
    }
    return clips.count - 1
  }
  mutating func removeClip(_ i: Int) {
    guard clips.indices.contains(i) else { return }
    clips.remove(at: i)
    if clips.isEmpty { layers.removeAll() }
  }
  mutating func trim(_ i: Int, at t: Double, keepAfter: Bool) {
    guard clips.indices.contains(i) else { return }
    let c = clips[i]
    let p = t - offset(i)
    guard p >= 0.1, c.duration - p >= 0.1 else { return }
    clips[i] = keepAfter ? c.slice(p, c.duration) : c.slice(0, p)
  }
  var duration: Double { clips.reduce(0) { $0 + $1.duration } }
  func offset(_ i: Int) -> Double { clips.prefix(i).reduce(0) { $0 + $1.duration } }
  mutating func split(_ i: Int, at t: Double) {
    guard clips.indices.contains(i) else { return }
    let c = clips[i]
    let p = t - offset(i)
    guard p >= 0.1, c.duration - p >= 0.1 else { return }
    clips.replaceSubrange(i...i, with: [c.slice(0, p), c.slice(p, c.duration)])
  }
  mutating func move(_ from: Int, _ to: Int) {
    guard clips.indices.contains(from), clips.indices.contains(to) else { return }
    let c = clips.remove(at: from)
    clips.insert(c, at: to)
  }
  var srt: String {
    func stamp(_ t: Double) -> String {
      let n = Int((t * 1000).rounded())
      return String(
        format: "%02d:%02d:%02d,%03d", n / 3_600_000, n / 60000 % 60, n / 1000 % 60, n % 1000)
    }
    let entries = layers.filter { $0.kind == .caption && $0.start < duration && $0.end > $0.start }
      .sorted { $0.start < $1.start }
    return entries.enumerated().map { i, l in
      "\(i+1)\n\(stamp(l.start)) --> \(stamp(min(duration,l.end)))\n\(l.text)\n\n"
    }.joined()
  }
}
struct Sample {
  var time, power, change, light: Double
  var face: Double?
}
struct Options {
  var language = "de-DE"
  var pauses = true, fillers = false, empty = true, captions = true, effects = true
  var reframing = true
  var captionsOnly = false
  var shorts = false
  var seconds = 30.0
}
struct Analysis {
  var samples: [Sample]
  var words: [Word]
  var hasAudio: Bool
  var missedSpeechBlocks = 0
  func ranges(_ length: Double, _ options: Options, _ style: Style) -> [Range<Double>] {
    let peak = samples.map(\.power).max() ?? 0
    let sorted = samples.map(\.power).sorted()
    let floorLevel = sorted.isEmpty ? 0 : sorted[sorted.count / 8]
    // A noise floor relative to the recording avoids treating steady room tone as speech.
    let threshold = max(0.004, peak * 0.055, min(peak * 0.20, floorLevel * 1.65))
    var windows: [Range<Double>] = []
    var index = 0
    for s in samples {
      while index < words.count && words[index].end < s.time { index += 1 }
      let speech = index < words.count && words[index].start < s.time + 0.5
      let quiet = s.power < threshold && !speech
      if options.empty && quiet && s.light < 0.025 && s.change < 0.025 { continue }
      if options.pauses && hasAudio && peak > threshold && quiet
        && s.change * style.visualWeight < 0.12
      {
        continue
      }
      let a = max(0, s.time - 0.14)
      let b = min(length, s.time + 0.70)
      if let last = windows.last, a - last.upperBound < 0.32 {
        windows[windows.count - 1] = last.lowerBound..<b
      } else if b > a {
        windows.append(a..<b)
      }
    }
    if windows.isEmpty { return [0..<length] }
    if options.fillers {
      for (i, w) in words.enumerated() {
        let key = w.text.lowercased()
        guard
          ["äh", "ähm", "uh", "um", "erm"].contains(key)
            || (i > 0 && words[i - 1].text.lowercased() == key && w.start - words[i - 1].end < 0.35)
        else { continue }
        windows = windows.flatMap { r -> [Range<Double>] in
          guard w.start < r.upperBound && w.end > r.lowerBound else { return [r] }
          return [
            r.lowerBound..<max(r.lowerBound, w.start), min(w.end, r.upperBound)..<r.upperBound,
          ].filter { $0.countSeconds > 0.25 }
        }
      }
    }
    if windows.isEmpty { return [0..<length] }
    // Cut on a strong visual change when no recognized word crosses the boundary.
    guard options.effects else { return windows }
    let changes = samples.filter { $0.change * style.visualWeight > 0.42 }
    return windows.flatMap { window -> [Range<Double>] in
      var start = window.lowerBound
      var parts: [Range<Double>] = []
      for frame in changes where frame.time - start >= 1.5 && window.upperBound - frame.time >= 1.5
      {
        if words.contains(where: { $0.start < frame.time && $0.end > frame.time }) { continue }
        parts.append(start..<frame.time)
        start = frame.time
      }
      parts.append(start..<window.upperBound)
      return parts
    }
  }
  func highlights(_ length: Double, _ span: Double, _ style: Style) -> [Range<Double>] {
    let peak = max(0.001, samples.map(\.power).max() ?? 0)
    var scores: [(Double, Range<Double>)] = []
    for t in stride(from: 0.0, to: length, by: span / 2) {
      var start = t
      if let word = words.first(where: { $0.start < t && $0.end > t }) {
        start = max(0, word.start)
      }
      var end = min(length, start + span)
      if let word = words.first(where: { $0.start < end && $0.end > end }) {
        end = min(length, word.end)
      }
      let range = start..<end
      if range.countSeconds < span * 0.65 && t > 0 { continue }
      let frames = samples.filter { range.contains($0.time) }
      let energy = frames.reduce(0.0) { sum, s in
        sum + s.power / peak + s.change * style.visualWeight + (s.face == nil ? 0 : 0.1)
      }
      let spoken = words.filter { range.contains($0.start) }
      let count = Set(spoken.map { $0.text.lowercased() }).count
      let boundary = spoken.first.map { abs($0.start - start) < 0.4 ? 0.12 : 0 } ?? 0
      scores.append(((energy + Double(count) * 0.25) / range.countSeconds + boundary, range))
    }
    var result: [Range<Double>] = []
    for (_, r) in scores.sorted(by: { $0.0 > $1.0 })
    where !result.contains(where: { $0.overlaps(r) }) {
      result.append(r)
      if result.count == 5 { break }
    }
    return result
  }
  func append(_ source: Clip, range: Range<Double>, to m: inout Movie, options: Options) {
    var c = source.slice(range.lowerBound, range.upperBound)
    let offset = m.duration
    let frames = samples.filter { range.contains($0.time) }
    let faces = frames.compactMap(\.face).sorted()
    if options.reframing && !faces.isEmpty {
      c.focus = faces[faces.count / 2]
      var path: [FocusPoint] = []
      for frame in frames {
        guard let x = frame.face else { continue }
        let previous = path.last?.x ?? x
        let follow =
          frame.change > 0.20 ? x : previous + min(0.16, max(-0.16, (x - previous) * 0.55))
        path.append(FocusPoint(sourceTime: source.lower + frame.time * source.speed, x: follow))
      }
      c.focusPath = path
    }
    if options.effects {
      c.endZoom = m.style.zoom
      c.fade = m.style == .cinema || m.style == .vlog
    }
    m.clips.append(c)
    guard options.captions else { return }
    var group: [Word] = []
    func flush(_ movie: inout Movie) {
      guard let first = group.first, let last = group.last else { return }
      var l = Layer(
        kind: .caption, start: first.start, end: last.end,
        text: group.map(\.text).joined(separator: " "))
      l.words = group
      l.animated = movie.style == .gaming || movie.style == .reaction
      movie.layers.append(l)
      group.removeAll()
    }
    for var w in words where range.contains(w.start) {
      w.start += offset - range.lowerBound
      w.end = min(offset + c.duration, w.end + offset - range.lowerBound)
      if let last = group.last, w.start - last.end > 0.45 || group.count >= 4 { flush(&m) }
      group.append(w)
    }
    flush(&m)
  }
}
extension Range where Bound == Double {
  var countSeconds: Double { upperBound - lowerBound }
}
struct CutState: Equatable {
  var movie: Movie
  var position: Double
  var selected: Int
}
