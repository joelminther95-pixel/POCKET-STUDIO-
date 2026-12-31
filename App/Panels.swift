import AVKit
import SwiftData
import SwiftUI

struct Adjust: View {
  let title: String
  @Binding var value: Double
  var range: ClosedRange<Double>
  init(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) {
    self.title = title
    _value = value
    self.range = range
  }
  var body: some View {
    VStack {
      HStack {
        Text(title)
        Spacer()
        Text(value, format: .number.precision(.fractionLength(2))).monospacedDigit()
          .foregroundStyle(.secondary)
      }
      Slider(value: $value, in: range.lowerBound...max(range.lowerBound + 0.001, range.upperBound))
    }
  }
}
struct ClipPanel: View {
  @Binding var clip: Clip
  var body: some View {
    Form {
      Section("Quellbereich · Sekunden") {
        Adjust(
          "Anfang", $clip.lower,
          (clip.sourceStart ?? 0)...max(clip.sourceStart ?? 0, clip.upper - 0.05))
        Adjust("Ende", $clip.upper, min(clip.length, clip.lower + 0.05)...clip.length)
        Adjust("Tempo ×", $clip.speed, 0.25...4)
        Adjust("Lautstärke", $clip.volume, 0...1)
      }
      Section("Bild und Keyframes") {
        Toggle("Ganzes Bild einpassen", isOn: $clip.fit)
        if clip.focusPath != nil {
          Button("Automatische Verfolgung lösen") { clip.focusPath = nil }
        } else {
          Adjust("Fokus horizontal", $clip.focus, 0...1)
        }
        Adjust("Zoom am Anfang", $clip.zoom, 1...3)
        Adjust("Zoom am Ende", $clip.endZoom, 1...3)
        Toggle("Schwarzblende", isOn: $clip.fade)
      }
      Section("Farbe") {
        HStack {
          Button("Neutral") {
            clip.saturation = 1
            clip.contrast = 1
            clip.brightness = 0
          }
          Button("Noir") {
            clip.saturation = 0
            clip.contrast = 1.24
          }
          Button("Pop") {
            clip.saturation = 1.4
            clip.contrast = 1.1
          }
        }.buttonStyle(.bordered)
        Adjust("Helligkeit", $clip.brightness, -0.5...0.5)
        Adjust("Kontrast", $clip.contrast, 0.5...2)
        Adjust("Sättigung", $clip.saturation, 0...2)
      }
    }
  }
}
struct LayerPanel: View {
  @Binding var layer: Layer
  let duration: Double
  let remove: () -> Void
  var body: some View {
    Form {
      Section(layer.kind.rawValue) {
        if layer.kind != .image && layer.kind != .audio {
          TextField(
            "Inhalt",
            text: Binding(
              get: { layer.text },
              set: { str in
                var l = layer
                l.text = str
                let parts = str.components(separatedBy: " ")
                if parts.count == l.words.count {
                  for i in l.words.indices { l.words[i].text = parts[i] }
                } else {
                  l.words = []
                }
                layer = l
              }), axis: .vertical)
          Picker("Schrift", selection: $layer.font) {
            ForEach(["AvenirNext-Bold", "Georgia-Bold", "HelveticaNeue", "Menlo-Bold"], id: \.self)
            { Text($0) }
          }
          Picker("Farbe", selection: $layer.color) {
            ForEach(["Weiß", "Blau", "Gelb", "Lila"], id: \.self) { Text($0) }
          }
          Toggle("Schatten", isOn: $layer.shadow)
          if !layer.words.isEmpty {
            Toggle("Wort hervorheben", isOn: $layer.highlight)
            DisclosureGroup("Wortzeiten") {
              ForEach(layer.words.indices, id: \.self) { i in
                let w = layer.words[i]
                Adjust(
                  w.text + " · von", $layer.words[i].start,
                  layer.start...max(layer.start, w.end - 0.01))
                Adjust("bis", $layer.words[i].end, min(w.start + 0.01, layer.end)...layer.end)
              }
            }
          }
        }
        if layer.kind == .audio {
          Adjust("Lautstärke", $layer.volume, 0...1)
        } else {
          Adjust("Größe", $layer.size, 0.025...(layer.kind == .image ? 1 : 0.22))
          Adjust("Horizontal", $layer.x, 0...1)
          Adjust("Vertikal", $layer.y, 0...1)
          Toggle("Einzoomen", isOn: $layer.animated)
        }
      }
      Section("Zeit im Projekt · Sekunden") {
        Adjust("Anfang", timing(true), 0...max(0, min(duration, layer.end) - 0.02))
        Adjust("Ende", timing(false), min(duration, layer.start + 0.02)...max(duration, layer.end))
      }
      Button("Ebene löschen", role: .destructive, action: remove)
    }
  }
  func timing(_ start: Bool) -> Binding<Double> {
    Binding(
      get: { start ? layer.start : layer.end },
      set: { v in
        var l = layer
        if start { l.start = v } else { l.end = v }
        let factor = (l.end - l.start) / max(0.001, layer.end - layer.start)
        for i in l.words.indices {
          l.words[i].start = l.start + (l.words[i].start - layer.start) * factor
          l.words[i].end = l.start + (l.words[i].end - layer.start) * factor
        }
        layer = l
      })
  }
}
struct Plan: Identifiable {
  let id = UUID()
  var title: String
  var movie: Movie
  var detail: String
}
struct AutoPanel: View {
  @EnvironmentObject var account: Account
  var action: Action { options.captionsOnly ? .captions : options.shorts ? .shorts : .cut }
  var movie: Movie
  var folder: URL
  @Environment(\.modelContext) var context
  @State private var saved = Set<UUID>()
  var commit: (Movie) -> Void
  @AppStorage("lang") var lang = "de-DE"
  @State var options = Options()
  @State var style: Style
  @State var plans: [Plan] = []
  @State var status = ""
  @State var progress = 0.0
  @State var job: Task<Void, Never>?
  @State var message = ""
  @State var preview = AVPlayer()
  @State var chosen: UUID?
  @Environment(\.scenePhase) var phase
  init(movie: Movie, folder: URL, shorts: Bool, commit: @escaping (Movie) -> Void) {
    self.movie = movie
    self.folder = folder
    self.commit = commit
    _style = State(initialValue: movie.style)
    _options = State(initialValue: Options(shorts: shorts))
  }
  var body: some View {
    Form {
      if job != nil {
        ProgressView(status, value: progress)
        Button("Abbrechen", role: .cancel) { job?.cancel() }
      } else if plans.isEmpty {
        Section("Schnittstil") {
          Picker("Stil", selection: $style) {
            ForEach(Style.allCases, id: \.self) { Text($0.rawValue) }
          }
          Toggle("Nur Untertitel erneuern", isOn: $options.captionsOnly)
            .onChange(of: options.captionsOnly) { _, on in
              if on {
                options.shorts = false
                options.captions = true
              }
            }
          if !options.captionsOnly {
            Toggle("Einzelne Shorts in 9:16", isOn: $options.shorts)
            if options.shorts {
              Adjust("Sekunden", $options.seconds, 10...90)
            } else {
              Toggle("Pausen kürzen", isOn: $options.pauses)
              Toggle("Schwarze Stille entfernen", isOn: $options.empty)
              Toggle("Füllwörter und Dopplungen entfernen", isOn: $options.fillers)
            }
            Toggle("Gesicht im Bild halten", isOn: $options.reframing)
            Toggle("Zoom und Stilblenden", isOn: $options.effects)
          }
          languagePicker($lang)
          if !options.captionsOnly {
            Toggle("Untertitel erstellen", isOn: $options.captions).disabled(lang == "off")
          }
        }
        Text(
          options.captionsOnly
            ? "Nur Untertitel werden ersetzt. Schnitte, Tempo und weitere Ebenen bleiben erhalten."
            : "Lokale Analyse mit Vision, Tonpegel und optionaler Spracherkennung. Der Vorschlag verwendet die gewählten Quellbereiche bei Originaltempo und ersetzt bestehende Effekte und Ebenen. Rückgängig bleibt möglich."
        ).font(.footnote)
        Text(account.balance + " · " + account.cost(action) + " pro erfolgreichem Vorschlagspaket")
          .font(.caption.bold()).foregroundStyle(Color.iris)
        Button("Mit KI bearbeiten", systemImage: "wand.and.stars") { run() }.buttonStyle(
          .glassProminent)
      } else {
        Section("Lokaler Vorschlag") {
          Text(status).font(.footnote)
          if chosen != nil { VideoPlayer(player: preview).frame(height: 230) }
          ForEach(plans) { p in
            VStack(alignment: .leading, spacing: 10) {
              Text(p.title).font(.headline)
              Text(p.detail).font(.caption)
              if !options.captionsOnly {
                DisclosureGroup("Schnittliste") {
                  ForEach(p.movie.clips) { clip in
                    HStack {
                      Image(systemName: clip.focusPath == nil ? "film" : "person.crop.rectangle")
                      Text(clip.lower.clock + " – " + clip.upper.clock).monospacedDigit()
                      Spacer()
                      if clip.fade {
                        Image(systemName: "circle.lefthalf.filled").accessibilityLabel(
                          "Schwarzblende")
                      }
                      Text(String(format: "%.2f×", clip.endZoom))
                    }.font(.caption)
                  }
                }
              }
              HStack {
                Button("Vorschau") { chosen = p.id }
                Button("Übernehmen") { commit(p.movie) }
              }.buttonStyle(.bordered)
              if options.shorts {
                Button(
                  saved.contains(p.id) ? "In Projekte gesichert" : "Als eigenes Projekt sichern"
                ) {
                  saveShort(p)
                }.buttonStyle(.bordered).disabled(saved.contains(p.id))
              }
            }
          }
          Button("Einstellungen ändern") {
            preview.pause()
            chosen = nil
            plans = []
          }
        }
      }
    }.task(id: chosen) {
      preview.pause()
      guard let p = plans.first(where: { $0.id == chosen }) else { return }
      do {
        let ready = try await Engine.prepare(p.movie, folder, pixels: 540, fps: 30)
        try Task.checkCancellation()
        try MediaDiagnostics.activate()
        preview.replaceCurrentItem(with: ready.playerItem())
      } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }.onDisappear {
      job?.cancel()
      preview.pause()
    }
    .onChange(of: phase) { _, v in
      if v == .background {
        job?.cancel()
        preview.pause()
      }
    }
    .failure($message)
  }
  func saveShort(_ plan: Plan) {
    job = Task { @MainActor in
      defer { job = nil }
      do {
        let p = try Project(plan.title, movie: plan.movie)
        let destination = p.folder
        let source = folder
        let names = Set(plan.movie.clips.map(\.file))
        status = "Short wird gesichert"
        progress = 0
        do {
          try await Files.duplicate(names, from: source, to: destination)
          try Task.checkCancellation()
          context.insert(p)
          try context.save()
          saved.insert(plan.id)
          status = "Gespeichert unter Projekte · " + plan.title
        } catch {
          if p.modelContext != nil { context.delete(p) }
          try? FileManager.default.removeItem(at: destination)
          throw error
        }
      } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }
  }
  func run() {
    progress = 0
    status = "Spracherkennung prüfen"
    job = Task { @MainActor in
      var ticket: Ticket?
      defer { job = nil }
      do {
        let speech = await Analyzer.speechAvailable(lang)
        var result: [Plan] = []
        var combined = Movie(format: movie.format, style: style)
        var count = 0
        var faces = 0
        var scenes = 0
        var missed = 0
        if options.captionsOnly {
          guard speech else {
            throw StudioError(
              "Wähle eine verfügbare lokale Spracherkennung oder erstelle manuelle Untertitel.")
          }
          combined = movie
          combined.layers.removeAll { $0.kind == .caption }
        }
        try Task.checkCancellation()
        ticket = try await account.reserve(action, project: folder.lastPathComponent)
        let total = movie.clips.count
        for (i, c) in movie.clips.enumerated() {
          try Task.checkCancellation()
          let analysis = try await Analyzer.run(c, folder: folder, language: speech ? lang : "off")
          { label, fraction in
            await MainActor.run {
              status = "\(i+1)/\(total) · " + label
              progress = (Double(i) + fraction) / Double(total)
            }
          }
          missed += analysis.missedSpeechBlocks
          count += analysis.words.count
          faces += analysis.samples.filter { $0.face != nil }.count
          scenes += analysis.samples.filter { $0.change > 0.2 }.count
          let length = c.upper - c.lower
          let source = Clip(
            file: c.file, length: c.length, lower: c.lower, upper: c.upper,
            sourceStart: c.sourceStart)
          if options.captionsOnly {
            var temp = Movie(style: style)
            analysis.append(source, range: 0..<length, to: &temp, options: options)
            let base = movie.offset(i)
            for var l in temp.layers {
              l.start = base + l.start / c.speed
              l.end = base + l.end / c.speed
              for j in l.words.indices {
                l.words[j].start = base + l.words[j].start / c.speed
                l.words[j].end = base + l.words[j].end / c.speed
              }
              combined.layers.append(l)
            }
          } else if options.shorts {
            for r in analysis.highlights(length, options.seconds, style) {
              var short = Movie(style: style, assisted: true)
              analysis.append(source, range: r, to: &short, options: options)
              let hook = analysis.words.filter { r.contains($0.start) }.prefix(8).map(\.text)
                .joined(separator: " ")
              let title = hook.isEmpty ? "Highlight \(result.count+1)" : "„" + hook + "“"
              result.append(
                Plan(
                  title: title, movie: short,
                  detail:
                    "Quelle \(i+1) · \((c.lower+r.lowerBound).clock) · \(short.duration.clock) · \(short.layers.count) Untertitel"
                ))
            }
          } else {
            for r in analysis.ranges(length, options, style) {
              analysis.append(source, range: r, to: &combined, options: options)
            }
          }
        }
        try Task.checkCancellation()
        if options.captionsOnly && count == 0 {
          throw StudioError("Keine Sprache erkannt. Vorhandene Untertitel bleiben erhalten.")
        }
        combined.assisted = true
        if !options.shorts {
          result.append(
            Plan(
              title: style.rawValue, movie: combined,
              detail:
                "\(movie.duration.clock) → \(combined.duration.clock) · \(combined.clips.count) Abschnitte · \(combined.layers.filter{$0.kind == .caption}.count) Untertitel"
            ))
        }
        status =
          "\(scenes) starke Bildwechsel · \(faces) Messpunkte mit Gesicht · "
          + (count > 0
            ? "\(count) Sprachsegmente erkannt" : "Ohne Transkript · nur Bild und verfügbarer Ton")
        if missed > 0 { status += " · \(missed) Audioblöcke ohne erfolgreiches Transkript" }
        if options.shorts && count > 0 { status += " · Titel und Hooks aus dem Transkriptanfang" }
        if options.effects && !options.captionsOnly { status += " · Zoom bis \(style.zoom)×" }
        guard let ticket, !result.isEmpty else {
          throw StudioError("Keine geeigneten Vorschläge gefunden.")
        }
        try await account.commit(ticket)
        plans = result
        chosen = result.first?.id
      } catch {
        account.cancel(ticket)
        if !Task.isCancelled { message = error.localizedDescription }
      }
    }
  }
}
struct ExportPanel: View {
  @EnvironmentObject var account: Account
  @State var receipt = ""
  @State var saving = false
  var movie: Movie
  var folder: URL
  @State var platform = "TikTok"
  @State var pixels = 1080, fps = 30
  @State var hevc = false
  @State var url: URL?, srt: URL?
  @State var job: Task<Void, Never>?
  @State var progress = 0.0
  @State var message = ""
  @State var player = AVPlayer()
  @Environment(\.scenePhase) var phase
  var body: some View {
    Form {
      Section("Vorschau · \(movie.format.rawValue)") {
        Picker("Plattform", selection: $platform) {
          ForEach(["TikTok", "Reels", "Shorts"], id: \.self) { Text($0) }
        }.pickerStyle(.segmented)
        VideoPlayer(player: player).aspectRatio(movie.format.size(100), contentMode: .fit).frame(
          maxHeight: 290
        )
        .overlay {
          GeometryReader { g in
            let bottom = platform == "TikTok" ? 0.24 : platform == "Reels" ? 0.30 : 0.19
            Rectangle().stroke(.white.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [5, 5]))
              .padding(.leading, g.size.width * 0.06).padding(.trailing, g.size.width * 0.16)
              .padding(.top, g.size.height * 0.1).padding(.bottom, g.size.height * bottom)
          }.allowsHitTesting(false)
        }
        Text(
          "Gestrichelt ist der geschätzte sichere Bereich. Die Markierung wird nicht exportiert."
        ).font(.caption)
      }
      if job != nil {
        ProgressView("MP4 rendern", value: progress)
        Button("Abbrechen", role: .cancel) { job?.cancel() }
      } else if let url {
        if !receipt.isEmpty { Text(receipt).font(.footnote) }
        ShareLink(item: url) { Label("MP4 teilen", systemImage: "square.and.arrow.up") }
        Button("In Fotos sichern", systemImage: "photo.badge.arrow.down") {
          saving = true
          Task {
            defer { saving = false }
            do {
              try await Files.save(url)
              message = "Video gesichert."
            } catch { message = "Fotos · " + MediaDiagnostics.describe(error) }
          }
        }.disabled(saving).buttonStyle(.glassProminent)
        Button("Weitere Version") { self.url = nil }
      } else {
        Picker("Auflösung", selection: $pixels) {
          Text("720p").tag(720)
          Text("1080p").tag(1080)
          Text("4K").tag(2160)
        }
        Picker("Bilder/s", selection: $fps) { ForEach([24, 30, 60], id: \.self) { Text("\($0)") } }
        Picker("Codec", selection: $hevc) {
          Text("H.264").tag(false)
          Text("HEVC").tag(true)
        }
        if !Service.localTest && !account.owner {
          Text(
            movie.rewardEligible
              ? "Manueller Schnitt · +1 Credit bei neuem Material. Der Server prüft Projekt-ID, Dateiprüfsummen und Dauer."
              : "Kostenloser Export · keine Prämie für unveränderte, ältere oder KI-Projekte."
          ).font(.footnote)
        }
        Button("MP4 erstellen", systemImage: "square.and.arrow.up") { render() }.buttonStyle(
          .glassProminent)
      }
      if let srt { ShareLink(item: srt) { Label("SRT teilen", systemImage: "captions.bubble") } }
    }.task {
      do {
        if !movie.srt.isEmpty {
          let file = Files.temp("srt")
          try movie.srt.write(to: file, atomically: true, encoding: .utf8)
          srt = file
        }
        let p = try await Engine.prepare(movie, folder, pixels: 540, fps: 30)
        try Task.checkCancellation()
        if job == nil && url == nil { player.replaceCurrentItem(with: p.playerItem()) }
        try MediaDiagnostics.activate()
      } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }.onDisappear {
      job?.cancel()
      player.pause()
    }
    .onChange(of: phase) { _, v in
      if v == .background {
        job?.cancel()
        player.pause()
      }
    }
    .failure($message)
  }
  func render() {
    progress = 0
    receipt = ""
    player.pause()
    job = Task { @MainActor in
      defer { job = nil }
      do {
        let p = try await Engine.prepare(movie, folder, pixels: pixels, fps: fps, exporting: true)
        let file = try await Engine.export(p, hevc: hevc) { value in
          await MainActor.run { progress = value }
        }
        url = file
        player.replaceCurrentItem(with: AVPlayerItem(url: file))
        Task {
          do { receipt = try await account.reward(movie, folder: folder, output: file) } catch {
            receipt = "Video fertig. Gutschrift nicht bestätigt: " + error.localizedDescription
          }
        }
      } catch {
        if !Task.isCancelled {
          message =
            "MP4 · \(hevc ? "HEVC" : "H.264") · \(pixels)p/\(fps) · "
            + MediaDiagnostics.describe(error)
        }
      }
    }
  }
}
