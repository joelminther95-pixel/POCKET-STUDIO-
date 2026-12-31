import AVFoundation
import FoundationModels
import SwiftUI

struct Writer: View {
  @EnvironmentObject var account: Account
  @AppStorage("script") var script = ""
  @AppStorage("origin") var origin = ""
  @State var topic = ""
  @State var mode = "Short"
  @State var prompt = false
  @State var busy = false
  @State var message = ""
  var available: Bool { SystemLanguageModel.default.isAvailable }
  var body: some View {
    Form {
      Section(available ? "Apple Intelligence · lokal" : "Lokale Vorlage · ohne KI") {
        TextField("Thema oder Stichpunkte", text: $topic, axis: .vertical)
        Picker("Inhalt", selection: $mode) {
          ForEach(["Short", "YouTube", "Hooks", "Titel", "Beschreibung", "Hashtags"], id: \.self) {
            Text($0)
          }
        }
        if available { Text(account.balance + " · " + account.cost(.script)).font(.caption) }
        Button(available ? "KI-Vorschlag erstellen" : "Schreibvorlage erstellen") { generate() }
          .disabled(topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
        if busy { ProgressView() }
      }
      Section(origin.isEmpty ? "Manuskript" : origin) {
        TextEditor(text: $script).frame(minHeight: 220)
        Button("Teleprompter", systemImage: "text.alignleft") { prompt = true }.disabled(
          script.isEmpty)
        ShareLink(item: script).disabled(script.isEmpty)
      }
    }.navigationTitle("Schreibstudio").fullScreenCover(isPresented: $prompt) {
      Prompter(script: script)
    }.failure($message)
  }
  func generate() {
    let subject = topic
    let kind = mode
    if available {
      busy = true
      Task {
        defer { busy = false }
        var ticket: Ticket?
        do {
          ticket = try await account.reserve(.script)
          let session = LanguageModelSession(
            instructions:
              "Du schreibst kurze, konkrete deutsche Texte für Video-Creator. Erfinde keine Fakten. Gib nur den gewünschten Text aus."
          )
          let reply = try await session.respond(
            to:
              "Erstelle \(kind) für das Thema: \(subject). Bei Short oder YouTube schreibe ein sprechfertiges Skript mit Hook, Hauptteil und Schluss, sonst fünf Ideen."
          )
          if let ticket { try await account.commit(ticket) }
          script = reply.content
          origin = "KI-Vorschlag · Apple Intelligence"
        } catch {
          account.cancel(ticket)
          message = "Lokale KI konnte den Text nicht erstellen. \(error.localizedDescription)"
        }
      }
    } else {
      origin = "Vorlage ohne KI"
      switch kind {
      case "Hashtags":
        script = subject.split(separator: " ").map { "#" + $0 }.joined(separator: " ")
      case "Beschreibung":
        script =
          "Heute geht es um \(subject). Ich zeige meinen Ablauf und worauf ich beim nächsten Mal achten würde."
      case "Titel":
        script =
          "\(subject) Schritt für Schritt\nMein Einstieg in \(subject)\nWas ich über \(subject) gelernt habe"
      case "Hooks":
        script =
          "Wo fängt man bei \(subject) an?\nWas würde ich heute anders machen?\nDieser Schritt hat mir bei \(subject) geholfen."
      case "YouTube":
        script =
          "Was steckt hinter \(subject)?\n\nIch zeige euch zuerst das Ergebnis. Dann gehen wir den Ablauf gemeinsam durch.\n\nWas war dabei schwierig? Hier ist mein wichtigster Tipp.\n\nWelche Fragen sind für euch noch offen?"
      default:
        script =
          "Du willst mit \(subject) starten? Ich zeige dir, wie ich vorgehe.\n\nSchau dir den Unterschied an. Was würdest du ausprobieren?"
      }
    }
  }
}
struct Prompter: View {
  @Environment(\.dismiss) var dismiss
  var script: String
  @State var speed = 42.0, distance = 0.0, height = 0.0
  @State var running = false
  var body: some View {
    VStack {
      HStack {
        Button("Schließen") { dismiss() }
        Spacer()
        Button("Neustart") {
          distance = 0
          running = false
        }
      }
      GeometryReader { geo in
        Text(script).font(.system(size: 36, weight: .semibold)).lineSpacing(10).fixedSize(
          horizontal: false, vertical: true
        )
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          height = $0
        }
        .offset(y: geo.size.height * 0.35 - distance)
      }.clipped()
      HStack {
        Image(systemName: "tortoise")
        Slider(value: $speed, in: 10...130)
        Image(systemName: "hare")
      }
      Button(running ? "Pause" : "Start") { running.toggle() }.buttonStyle(.glassProminent)
    }.padding().background(.black).task {
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(33))
        if running {
          distance += speed * 0.033
          if distance > height { running = false }
        }
      }
    }
  }
}
struct CoverEditor: View {
  var movie: Movie
  var folder: URL
  @State var position: Double
  @State var text = ""
  @State var side = 0
  @State var shape = 1
  @State var frame: UIImage?
  @State var output: URL?
  @State var message = ""
  var body: some View {
    Form {
      art
      Adjust("Standbild", $position, 0...movie.duration)
      TextField("Titel", text: $text)
      Picker("Layout", selection: $side) {
        Text("Oben").tag(0)
        Text("Mitte").tag(1)
        Text("Unten").tag(2)
      }
      Picker("Form", selection: $shape) {
        Text("Keine").tag(0)
        Text("Balken").tag(1)
        Text("Kreis").tag(2)
      }
      Button("PNG erstellen") {
        let renderer = ImageRenderer(content: art.frame(width: 1280, height: 720))
        renderer.scale = 1
        do {
          guard let data = renderer.uiImage?.pngData() else {
            throw StudioError("Bild konnte nicht erstellt werden.")
          }
          let file = Files.temp("png")
          try data.write(to: file)
          output = file
        } catch { message = error.localizedDescription }
      }.disabled(frame == nil)
      if let output {
        ShareLink(item: output) { Label("Thumbnail teilen", systemImage: "square.and.arrow.up") }
      }
    }.task(id: position) {
      output = nil
      frame = nil
      guard let i = movie.clips.indices.last(where: { movie.offset($0) <= position }) else {
        return
      }
      let c = movie.clips[i]
      let generator = AVAssetImageGenerator(asset: AVURLAsset(url: folder.appending(path: c.file)))
      generator.appliesPreferredTrackTransform = true
      generator.maximumSize = CGSize(width: 1920, height: 1920)
      do {
        try await Task.sleep(for: .milliseconds(130))
        let t = min(c.upper - 0.01, c.lower + (position - movie.offset(i)) * c.speed)
        let cg = try await generator.image(at: timecode(t)).image
        try Task.checkCancellation()
        frame = UIImage(cgImage: cg)
      } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }.onChange(of: text) { output = nil }.onChange(of: shape) { output = nil }.onChange(of: side) {
      output = nil
    }.failure($message)
  }
  var art: some View {
    Color.black.aspectRatio(16.0 / 9, contentMode: .fit).overlay {
      GeometryReader { g in
        ZStack {
          if let frame {
            Image(uiImage: frame).resizable().scaledToFill().frame(
              width: g.size.width, height: g.size.height
            ).clipped()
          }
          ZStack {
            if shape == 1 {
              Rectangle().fill(spectrum.opacity(0.85)).frame(height: g.size.height * 0.28)
            }
            if shape == 2 { Circle().fill(spectrum).frame(height: g.size.height * 0.38) }
            Text(text).font(.system(size: g.size.width * 0.09, weight: .black)).foregroundStyle(
              .white
            ).lineLimit(1).minimumScaleFactor(0.3).shadow(radius: 4).padding(.horizontal)
          }.position(x: g.size.width / 2, y: g.size.height * (0.2 + Double(side) * 0.3))
        }
      }
    }.clipped()
  }
}
