import Foundation

var tests = 0
func check(_ value: Bool, _ name: String) {
  precondition(value, name)
  print("OK", name)
  tests += 1
}
let source = Clip(file: "Fixture.mp4", length: 6, upper: 6)
var movie = Movie(clips: [source])
movie.clips[0].speed = 2
movie.split(0, at: 1)
check(movie.clips.count == 2 && movie.clips[1].lower == 2 && movie.duration == 3, "Split mit Tempo")
movie.move(1, 0)
check(movie.clips[0].lower == 2 && movie.clips[1].upper == 2, "Reihenfolge")
movie.split(0, at: 0)
check(movie.clips.count == 2, "Randposition")
movie.layers = [
  Layer(kind: .caption, start: 2, end: 4, text: "Zwei"),
  Layer(kind: .caption, start: 0.0396, end: 1, text: "Eins"),
]
check(
  movie.srt
    == "1\n00:00:00,040 --> 00:00:01,000\nEins\n\n2\n00:00:02,000 --> 00:00:03,000\nZwei\n\n",
  "SRT sortiert, gerundet und begrenzt")
let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try JSONEncoder().encode(movie).write(to: file, options: .atomic)
check(try JSONDecoder().decode(Movie.self, from: Data(contentsOf: file)) == movie, "Projektdatei")
try FileManager.default.removeItem(at: file)
check(Format.portrait.size(720) == CGSize(width: 720, height: 1280), "9:16")
check(Format.landscape.size(2160) == CGSize(width: 3840, height: 2160), "16:9")
check(Format.square.size(1080) == CGSize(width: 1080, height: 1080), "1:1")
var samples: [Sample] = []
for i in 0..<12 {
  samples.append(
    Sample(
      time: Double(i) / 2, power: (4..<8).contains(i) ? 0 : 0.5, change: 0, light: 0.4, face: 0.28))
}
var a = Analysis(samples: samples, words: [], hasAudio: true)
let cuts = a.ranges(6, Options(), .talk)
check(cuts.count == 2 && cuts[0].upperBound < 2.3 && cuts[1].lowerBound > 3.7, "Pausenschnitt")
a.words = [Word(text: "leise", start: 2, end: 4)]
check(a.ranges(6, Options(), .talk) == [0..<6], "Transkriptschutz")
a.words = [Word(text: "ähm", start: 0.5, end: 0.9), Word(text: "Hallo", start: 1, end: 1.5)]
let ranges = a.ranges(6, Options(fillers: true), .talk)
check(ranges.count == 3, "Füllwörter")
var result = Movie()
for r in ranges { a.append(source, range: r, to: &result, options: Options()) }
check(
  result.layers.count == 1 && abs(result.layers[0].start - 0.6) < 0.001
    && result.clips[0].focus == 0.28, "Untertitel nach Schnitt und Gesichtsfokus")
let shorts = a.highlights(6, 2, .talk)
check(shorts.count >= 2 && !shorts[0].overlaps(shorts[1]), "Highlight-Auswahl")
var changed = samples
changed[6].change = 0.9
let scene = Analysis(samples: changed, words: [], hasAudio: false)
check(scene.ranges(6, Options(), .gaming) == [0..<3, 3..<6], "Szenenwechsel")
var protected = scene
protected.words = [Word(text: "Hallo", start: 2.9, end: 3.3)]
check(protected.ranges(6, Options(), .gaming) == [0..<6], "Kein Szenenschnitt im Wort")
let clean = Movie(clips: [source], assisted: false)
var edits = clean
edits.trim(0, at: 1, keepAfter: true)
check(edits.duration == 5 && edits.clips[0].lower == 1, "Anfang trimmen")
edits.trim(0, at: 3, keepAfter: false)
check(edits.duration == 3 && edits.clips[0].upper == 4, "Ende trimmen")
edits.split(0, at: 1)
check(
  edits.index(at: 1) == 1 && edits.index(at: 0.99) == 0 && edits.index(at: 3) == 1, "Clip an Marke")
let snapshot = CutState(movie: edits, position: 1, selected: 1)
edits.removeClip(1)
check(edits.duration == 1, "Löschen")
edits = snapshot.movie
check(
  edits.duration == 3 && edits.index(at: snapshot.position) == snapshot.selected,
  "Undo mit Position")
edits.split(100, at: 0.2)
edits.move(-1, 0)
edits.removeClip(7)
check(edits == snapshot.movie, "Ungültige Indizes")
var moving = source
moving.focusPath = [FocusPoint(sourceTime: 0, x: 0.2), FocusPoint(sourceTime: 4, x: 0.8)]
check(
  abs(moving.horizontalFocus(at: 2) - 0.5) < 0.001
    && abs(moving.slice(1, 4).horizontalFocus(at: 1) - 0.5) < 0.001, "Smart-Reframing und Split")
let old = try JSONDecoder().decode(Movie.self, from: JSONEncoder().encode(Movie(clips: [source])))
check(
  old.clips.first?.focusPath == nil && old.assisted == nil && old.manualEdit == nil,
  "Lesen ohne neue Felder")
let archive = try Data(contentsOf: URL(fileURLWithPath: "Checks/legacy.json"))
let legacy = try JSONDecoder().decode(Movie.self, from: archive)
check(
  legacy.duration == 88 && legacy.clips.count == 2
    && legacy.layers.first?.text == "Älterer Schnitt", "Archiv aus Version 1")
var award = clean
award.manualEdit = true
award.split(0, at: 1)
check(!award.rewardEligible, "Kein Credit für unverändertes Teilen")
award.removeClip(0)
check(award.rewardEligible, "Manueller Schnitt qualifiziert")
award.assisted = true
check(!award.rewardEligible, "Keine Prämie mit KI")
for i in 1...100 {
  var m = Movie(clips: [source])
  m.clips[0].speed = Double(i) / 25
  let d = m.duration
  m.split(0, at: d * 0.37)
  precondition(abs(m.duration - d) < 0.00001 && m.clips[0].upper == m.clips[1].lower)
}
print(tests, "Prüfungen und 100 Split-Varianten bestanden")
if CommandLine.arguments.count == 2 {
  let levels = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
    .split(separator: "\n").compactMap { Double($0) }
  let measured = levels.enumerated().map {
    Sample(time: Double($0.offset) / 2, power: $0.element, change: 0, light: 1, face: nil)
  }
  let windows = Analysis(samples: measured, words: [], hasAudio: true).ranges(6, Options(), .talk)
  precondition(windows.count == 2)
  for window in windows { print("CUT", window.lowerBound, window.upperBound) }
}
