import AVFoundation
import AVKit
import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

enum Tool: String, Identifiable {
  case clip = "Clip bearbeiten"
  case layer = "Ebene bearbeiten"
  case export = "Export"
  case auto = "KI-Schnitt"
  case cover = "Thumbnail"
  var id: String { rawValue }
}
private struct PreviewKey: Equatable {
  let movie: Movie
  let retry: Int
}
struct Editor: View {
  @Environment(\.dismiss) var dismiss
  @Environment(\.modelContext) var context
  @Environment(\.scenePhase) var phase
  let session: Session
  @State var movie: Movie
  @State var past: [CutState] = [], future: [CutState] = []
  @State var timeObserver: Any?
  @State var direct = false
  @State var retry = 0
  @State var resumeAudio = false
  @State var seeking = false
  @State var seekID = 0
  @State var scroll = ScrollPosition(edge: .leading)
  @State var lastScroll = -1.0
  @State var selected = 0, index = 0
  @State var tool: Tool?
  @State var player = AVPlayer()
  @State var position = 0.0, scale = 1.0
  @State var playing = false, loading = false
  @State var message = ""
  @State var picker: [PhotosPickerItem] = []
  @State var types: [UTType] = [.movie]
  @State var choose = false
  @State var pending: Task<Void, Never>?
  @State var auto: Bool
  @State var lastEdit = Date.distantPast
  init(session: Session) {
    self.session = session
    _movie = State(initialValue: session.movie)
    _auto = State(initialValue: session.auto)
  }
  var folder: URL { session.project.folder }
  var body: some View {
    VStack(spacing: 10) {
      header
      if movie.clips.isEmpty {
        empty
      } else {
        ZStack {
          Color.black.aspectRatio(movie.format.size(540), contentMode: .fit)
            .overlay {
              PreviewSurface(player: player, fill: direct && movie.clips.first?.fit == false)
            }.clipped()
          if !loading && player.currentItem == nil {
            Button("Vorschau neu laden", systemImage: "arrow.clockwise") { retry += 1 }.buttonStyle(
              .glass)
          }
          if loading { ProgressView().padding().glassEffect() }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
        transport
        timeline
        toolbar
      }
    }.padding(.horizontal, 12).background(Color.black)
      .sensoryFeedback(.selection, trigger: selected)
      .sensoryFeedback(.impact(weight: .light), trigger: past.count)
      .task(id: PreviewKey(movie: movie, retry: retry)) { await reload() }
      .onAppear { observeTime() }
      .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { n in
        if let item = n.object as? AVPlayerItem, item === player.currentItem {
          playing = false
          position = movie.duration
        }
      }
      .onReceive(
        NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification)
      ) { _ in
        resetPlayer()
        retry += 1
      }
      .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime)) {
        n in
        if let item = n.object as? AVPlayerItem, item === player.currentItem {
          playing = false
          let cause = n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
          message = MediaDiagnostics.playback(player, item, cause: cause)
          player.replaceCurrentItem(with: nil)
        }
      }
      .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification))
    { n in
      guard let type = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else { return }
      if type == AVAudioSession.InterruptionType.began.rawValue {
        resumeAudio = playing
        player.pause()
        playing = false
      } else {
        let options = n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
        if resumeAudio
          && AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
          && phase == .active && tool == nil
        {
          play()
        }
        resumeAudio = false
      }
    }
      .onChange(of: picker) { _, items in
        guard !items.isEmpty else { return }
        perform {
          var next = movie
          for item in items {
            guard let video = try await item.loadTransferable(type: ImportedVideo.self) else {
              throw StudioError("Video nicht verfügbar.")
            }
            defer { try? FileManager.default.removeItem(at: video.url) }
            next.clips.append(try await Files.video(video.url, to: folder))
            try Task.checkCancellation()
          }
          picker = []
          imported(next)
        }
      }
      .fileImporter(isPresented: $choose, allowedContentTypes: types, allowsMultipleSelection: true)
    { result in
      perform {
        var next = movie
        for url in try result.get() {
          try Task.checkCancellation()
          if types == [.movie] {
            next.clips.append(try await Files.video(url, to: folder))
          } else {
            let name = try Files.copy(url, to: folder)
            let audio = types == [.audio]
            var duration = 4.0
            if audio {
              let asset = AVURLAsset(url: folder.appending(path: name))
              duration = try await asset.load(.duration).seconds
              guard duration.isFinite, duration > 0,
                try await !asset.loadTracks(withMediaType: .audio).isEmpty
              else { throw StudioError("Ungültige Audiodatei.") }
            } else if UIImage(contentsOfFile: folder.appending(path: name).path) == nil {
              throw StudioError("Ungültiges Bild.")
            }
            let start = min(position, max(0, movie.duration - 0.2))
            next.layers.append(
              Layer(
                kind: audio ? .audio : .image, start: start,
                end: min(movie.duration, start + duration), file: name, y: 0.5, size: 0.35))
          }
        }
        try Task.checkCancellation()
        imported(next)
      }
    }
      .sheet(item: $tool) { item in
        NavigationStack {
          sheet(item).navigationTitle(item.rawValue).navigationBarTitleDisplayMode(.inline)
            .toolbar {
              ToolbarItem(placement: .confirmationAction) { Button("Fertig") { tool = nil } }
            }
        }.preferredColorScheme(.dark).tint(.iris)
      }
      .onChange(of: tool) { _, value in
        if value != nil {
          player.pause()
          playing = false
        }
        lastEdit = .distantPast
      }
      .onChange(of: phase) { _, value in
        if value == .background {
          player.pause()
          pending?.cancel()
          save()
        }
      }
      .onDisappear {
        player.pause()
        pending?.cancel()
        if let timeObserver {
          player.removeTimeObserver(timeObserver)
          self.timeObserver = nil
        }
      }
      .overlay {
        if pending != nil {
          VStack {
            ProgressView("Import läuft")
            Button("Abbrechen") { pending?.cancel() }
          }.padding(32).glassEffect(in: .rect(cornerRadius: 24)).frame(
            maxWidth: .infinity, maxHeight: .infinity
          ).background(.black.opacity(0.65))
        }
      }
      .failure($message)
  }
  @ViewBuilder func sheet(_ item: Tool) -> some View {
    switch item {
    case .clip:
      if movie.clips.indices.contains(selected) {
        ClipPanel(
          clip: Binding(
            get: { movie.clips[selected] },
            set: {
              var m = movie
              let before = m.clips[selected]
              m.clips[selected] = $0
              edit(m, continuous: true)
              if before.lower != $0.lower {
                position = m.offset(selected)
              } else if before.upper != $0.upper {
                position = max(m.offset(selected), m.offset(selected + 1) - 0.04)
              }
            }))
      }
    case .layer:
      if movie.layers.indices.contains(index) {
        LayerPanel(
          layer: Binding(
            get: {
              movie.layers.indices.contains(index)
                ? movie.layers[index] : Layer(kind: .text, start: 0, end: 1)
            },
            set: { l in
              guard movie.layers.indices.contains(index) else { return }
              var m = movie
              m.layers[index] = l
              edit(m, continuous: true)
            }), duration: movie.duration
        ) {
          var m = movie
          m.layers.remove(at: index)
          tool = nil
          edit(m)
        }
      }
    case .export: ExportPanel(movie: movie, folder: folder)
    case .cover: CoverEditor(movie: movie, folder: folder, position: position)
    case .auto:
      AutoPanel(movie: movie, folder: folder, shorts: session.shorts) { m in
        edit(m, manual: false)
        selected = 0
        position = 0
        tool = nil
      }
    }
  }
  var header: some View {
    HStack {
      Button("Schließen", systemImage: "chevron.left") {
        save()
        if message.isEmpty {
          clean()
          dismiss()
        }
      }.labelStyle(.iconOnly)
      TextField(
        "Projekt",
        text: Binding(
          get: { session.project.name },
          set: {
            session.project.name = $0
            save()
          })
      ).font(.headline)
      Button("Rückgängig", systemImage: "arrow.uturn.backward") {
        if let old = past.popLast() {
          future.append(snapshot)
          restore(old)
        }
      }.disabled(past.isEmpty).labelStyle(.iconOnly)
      Button("Wiederholen", systemImage: "arrow.uturn.forward") {
        if let old = future.popLast() {
          past.append(snapshot)
          restore(old)
        }
      }.disabled(future.isEmpty).labelStyle(.iconOnly)
      Button("Export", systemImage: "square.and.arrow.up") { tool = .export }.labelStyle(.iconOnly)
        .buttonStyle(.glassProminent).disabled(movie.clips.isEmpty)
    }.buttonStyle(.glass)
  }
  var empty: some View {
    VStack(spacing: 20) {
      Spacer()
      Image(systemName: movie.style.symbol).font(.system(size: 56)).foregroundStyle(spectrum)
      Text(auto ? "Material für \(movie.style.rawValue)" : "Dein erster Clip").font(.title2.bold())
      Text("Wähle ein oder mehrere Videos. Deine Originale bleiben unverändert.")
        .multilineTextAlignment(.center).foregroundStyle(.secondary)
      photos.buttonStyle(.glassProminent).controlSize(.large)
      Button("Aus Dateien", systemImage: "folder") { files(.movie) }.buttonStyle(.glass)
      Spacer()
    }.padding()
  }
  var photos: some View {
    PhotosPicker(
      selection: $picker, selectionBehavior: .ordered, matching: .videos,
      preferredItemEncoding: .current
    ) {
      Label("Fotos", systemImage: "photo.on.rectangle")
    }
  }
  var transport: some View {
    HStack {
      Text("\(position.clock) / \(movie.duration.clock)").monospacedDigit().font(.caption)
      Spacer()
      Button(playing ? "Pause" : "Start", systemImage: playing ? "pause.fill" : "play.fill") {
        if player.rate != 0 {
          player.pause()
          playing = false
        } else {
          play()
        }
      }.labelStyle(.iconOnly).buttonStyle(.glass).disabled(loading || player.currentItem == nil)
      Spacer()
      Picker(
        "Format",
        selection: Binding(
          get: { movie.format },
          set: {
            var m = movie
            m.format = $0
            edit(m)
          })
      ) {
        ForEach(Format.allCases, id: \.self) { f in Text(f.rawValue).tag(f) }
      }
    }
  }
  var timeline: some View {
    VStack(spacing: 4) {
      Slider(
        value: Binding(get: { position }, set: { seek($0) }), in: 0...max(0.001, movie.duration))
      GeometryReader { geo in
        let unit =
          max(geo.size.width, min(5000, movie.duration * 24)) * scale / max(0.001, movie.duration)
        ScrollView([.horizontal, .vertical]) {
          VStack(alignment: .leading, spacing: 4) {
            LazyHStack(spacing: 0) {
              ForEach(Array(movie.clips.enumerated()), id: \.element.id) { i, c in
                Button {
                  selected = i
                  seek(movie.offset(i))
                } label: {
                  Text("\(i+1)   \(c.duration.clock)").lineLimit(1).font(.caption.bold()).frame(
                    width: c.duration * unit, height: 46
                  )
                  .background {
                    ClipStrip(clip: c, folder: folder)
                      .overlay(
                        selected == i ? Color.indigo.opacity(0.3) : Color.black.opacity(0.53)
                      )
                      .clipShape(.rect(cornerRadius: 9))
                  }.shadow(radius: 2)
                  .overlay {
                    RoundedRectangle(cornerRadius: 9).stroke(
                      selected == i ? .white : .black, lineWidth: 2)
                  }
                }.buttonStyle(.plain)
              }
            }
            .frame(height: 46)
            LayerTracks(movie: movie, unit: unit) { i in
              index = i
              seek(min(movie.layers[i].start, movie.duration))
              tool = .layer
            }
          }.frame(minHeight: 90, alignment: .topLeading)
            .overlay(alignment: .leading) {
              Rectangle().fill(.white).frame(width: 2).offset(x: position * unit).allowsHitTesting(
                false)
            }
        }
        .scrollPosition($scroll)
        .onChange(of: position) { _, value in
          let page = max(1, geo.size.width * 0.75)
          let left = floor(value * unit / page) * page
          if left != lastScroll {
            scroll.scrollTo(x: left)
            lastScroll = left
          }
        }
      }.frame(height: movie.layers.isEmpty ? 54 : 124)
    }
  }
  var toolbar: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 18) {
        Button("KI-Schnitt", systemImage: "wand.and.stars") { tool = .auto }.foregroundStyle(
          Color.iris)
        Button("Teilen", systemImage: "scissors") {
          var m = movie
          if let i = m.index(at: position) {
            m.split(i, at: position)
            if m != movie {
              edit(m)
              selected = i + 1
            } else {
              message = "Setze die Abspielmarke mindestens 0,1 s vom Rand entfernt."
            }
          }
        }
        Menu {
          Button("Anfang bis zur Marke entfernen") { trim(true) }
          Button("Ende ab der Marke entfernen") { trim(false) }
        } label: {
          Label("Trimmen", systemImage: "timeline.selection")
        }
        Button("Clip", systemImage: "slider.horizontal.3") { tool = .clip }
        photos
        Menu {
          Button("Videodateien") { files(.movie) }
          Button("Musik oder Ton") { files(.audio) }
          Button("Bild oder Logo") { files(.image) }
          ForEach([Kind.text, .caption, .sticker], id: \.self) { k in Button(k.rawValue) { add(k) }
          }
        } label: {
          Label("Einfügen", systemImage: "plus.circle")
        }
        Button("Diagnose", systemImage: "waveform.path.ecg") {
          guard movie.clips.indices.contains(selected) else { return }
          let url = folder.appending(path: movie.clips[selected].file)
          let report =
            player.currentItem.map { MediaDiagnostics.playback(player, $0) } ?? "Kein Player-Item"
          Task {
            do {
              let source = try await MediaDiagnostics.sourceReport(url)
              message = source + "\n" + report
            } catch { message = MediaDiagnostics.describe(error) + "\n" + report }
          }
        }
        Button("Zurück", systemImage: "arrow.left") { move(-1) }.disabled(selected == 0)
        Button("Vor", systemImage: "arrow.right") { move(1) }.disabled(
          selected + 1 >= movie.clips.count)
        Button("Kopie", systemImage: "plus.square.on.square") {
          var m = movie
          var c = m.clips[selected]
          c.id = UUID()
          m.clips.insert(c, at: selected + 1)
          edit(m)
          selected += 1
          seek(m.offset(selected))
        }
        Button("Entfernen", systemImage: "trash") {
          var m = movie
          let t = m.offset(selected)
          m.removeClip(selected)
          edit(m)
          position = min(t, max(0, m.duration - 0.04))
          selected = m.index(at: position) ?? 0
        }
        Button(
          movie.duck ? "Musik −12 dB" : "Sprache +",
          systemImage: movie.duck ? "speaker.wave.3.fill" : "speaker.wave.1"
        ) {
          var m = movie
          m.duck.toggle()
          edit(m)
        }.foregroundStyle(movie.duck ? Color.iris : Color.white)
        Button("Thumbnail", systemImage: "photo") { tool = .cover }
        Button("Zoom +", systemImage: "plus.magnifyingglass") { scale = min(16, scale * 2) }
          .disabled(scale >= 16)
        Button("Zoom −", systemImage: "minus.magnifyingglass") { scale = max(1, scale / 2) }
          .disabled(scale <= 1)
      }.labelStyle(Stacked()).padding(.horizontal, 8).padding(.vertical, 10)
    }.foregroundStyle(.white).glassEffect(in: .rect(cornerRadius: 24))
  }
  func move(_ step: Int) {
    var m = movie
    m.move(selected, selected + step)
    edit(m)
    selected += step
    seek(m.offset(selected))
  }
  func add(_ kind: Kind) {
    var m = movie
    let t = min(position, max(0, m.duration - 0.2))
    m.layers.append(
      Layer(
        kind: kind, start: t, end: min(m.duration, t + 3),
        text: kind == .sticker ? "✨" : kind.rawValue))
    index = m.layers.count - 1
    edit(m)
    tool = .layer
  }
  func files(_ type: UTType) {
    types = [type]
    choose = true
  }
  func perform(_ action: @escaping @MainActor () async throws -> Void) {
    pending = Task { @MainActor in
      defer {
        pending = nil
        picker = []
      }
      do { try await action() } catch {
        if !Task.isCancelled { message = "Import · " + MediaDiagnostics.describe(error) }
      }
    }
  }
  func imported(_ next: Movie) {
    edit(next, manual: next.layers != movie.layers || !movie.clips.isEmpty)
    if auto && !next.clips.isEmpty {
      auto = false
      tool = .auto
    }
  }
  func clean() {
    // Undo is session-local. After a successful save, discard unused private copies.
    let keep = Set(movie.clips.map(\.file) + movie.layers.map(\.file))
    let fm = FileManager.default
    if let urls = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
      for url in urls where !keep.contains(url.lastPathComponent) {
        try? fm.removeItem(at: url)
      }
    }
  }
  func save() {
    do {
      session.project.data = try JSONEncoder().encode(movie)
      session.project.changed = .now
      try context.save()
    } catch { message = error.localizedDescription }
  }
  var snapshot: CutState { CutState(movie: movie, position: position, selected: selected) }
  func restore(_ old: CutState) {
    lastEdit = .distantPast
    position = old.position
    selected = old.selected
    apply(old.movie)
  }
  func trim(_ after: Bool) {
    var m = movie
    guard let i = m.index(at: position) else { return }
    m.trim(i, at: position, keepAfter: after)
    guard m != movie else {
      message = "Setze die Marke mindestens 0,1 s vom Rand entfernt."
      return
    }
    edit(m)
    position = after ? m.offset(i) : max(m.offset(i), m.offset(i + 1) - 0.04)
    selected = i
  }
  func edit(_ next: Movie, continuous: Bool = false, manual: Bool = true) {
    var m = next
    guard m != movie else { return }
    if !continuous || Date.now.timeIntervalSince(lastEdit) > 0.45 {
      past = Array((past + [snapshot]).suffix(60))
    }
    lastEdit = continuous ? .now : .distantPast
    future = []
    if manual { m.manualEdit = true }
    if m.clips.isEmpty {
      m.assisted = false
      m.manualEdit = false
    }
    apply(m)
  }
  func apply(_ m: Movie) {
    player.pause()
    playing = false
    loading = !m.clips.isEmpty
    movie = m
    selected = min(selected, max(0, m.clips.count - 1))
    position = min(m.duration, position)
    save()
  }
  func seek(_ t: Double) {
    player.pause()
    playing = false
    position = min(movie.duration, max(0, t))
    selected = movie.index(at: position) ?? 0
    seekID += 1
    let token = seekID
    guard player.currentItem != nil else {
      seeking = false
      return
    }
    seeking = true
    let target = min(position, max(0, movie.duration - 1.0 / 60))
    player.seek(to: timecode(target), toleranceBefore: .zero, toleranceAfter: .zero) { _ in
      Task { @MainActor in if seekID == token { seeking = false } }
    }
  }
  func resetPlayer() {
    if let timeObserver { player.removeTimeObserver(timeObserver) }
    timeObserver = nil
    player.pause()
    player = AVPlayer()
    observeTime()
  }

  func observeTime() {
    guard timeObserver == nil else { return }

    timeObserver = player.addPeriodicTimeObserver(forInterval: timecode(1.0 / 30), queue: .main) {
      t in
      Task { @MainActor in
        guard !loading, !seeking, t.seconds.isFinite else { return }
        playing = player.rate != 0
        let now = player.currentTime().seconds
        guard now.isFinite else { return }
        position = min(movie.duration, max(0, now))
        if let i = movie.index(at: position), selected != i { selected = i }
      }
    }
  }

  func play() {
    guard let item = player.currentItem else { return }
    guard item.status == .readyToPlay else {
      message = MediaDiagnostics.playback(player, item)
      player.replaceCurrentItem(with: nil)
      return
    }
    do {
      try MediaDiagnostics.activate()
      player.isMuted = false
      player.volume = 1
      if player.currentTime().seconds >= movie.duration - 0.08 { seek(0) }
      player.play()
      playing = true
    } catch { message = "Audiositzung · " + MediaDiagnostics.describe(error) }
  }
  func reload() async {
    if player.status == .failed { resetPlayer() }
    playing = false
    seekID += 1
    seeking = false
    player.pause()
    guard !movie.clips.isEmpty else {
      player.replaceCurrentItem(with: nil)
      loading = false
      return
    }
    loading = true
    do {
      try await Task.sleep(for: .milliseconds(180))
      let item = try await Engine.preview(movie, folder)
      try Task.checkCancellation()
      direct = item.videoComposition == nil
      player.replaceCurrentItem(with: item)
      for _ in 0..<300 {
        if item.status != .unknown { break }
        try await Task.sleep(for: .milliseconds(50))
      }
      try Task.checkCancellation()
      guard item.status == .readyToPlay else {
        throw StudioError("Vorschau · " + MediaDiagnostics.playback(player, item))
      }
      seek(position)
    } catch {
      if !Task.isCancelled {
        player.replaceCurrentItem(with: nil)
        message = MediaDiagnostics.describe(error)
      }
    }
    if !Task.isCancelled { loading = false }
  }
}
struct Stacked: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    VStack(spacing: 6) {
      configuration.icon.font(.title3)
      configuration.title.font(.caption2)
    }
  }
}

struct ClipStrip: View {
  let clip: Clip
  let folder: URL
  @State private var frames: [UIImage] = []
  var body: some View {
    GeometryReader { g in
      LazyHStack(spacing: 0) {
        ForEach(0..<max(1, Int(ceil(g.size.width / 66))), id: \.self) { i in
          if !frames.isEmpty {
            Image(uiImage: frames[i % frames.count]).resizable().scaledToFill().frame(
              width: 66, height: 46
            ).clipped()
          }
        }
      }
    }.background(spectrum).clipped().allowsHitTesting(false)
      .task(id: [clip.lower, clip.upper]) {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: folder.appending(path: clip.file)))
        gen.maximumSize = CGSize(width: 160, height: 160)
        gen.appliesPreferredTrackTransform = true
        var items: [UIImage] = []
        for part in [0.08, 0.38, 0.68, 0.94] {
          if Task.isCancelled { return }
          let t = clip.lower + part * (clip.upper - clip.lower)
          if let cg = try? await gen.image(at: timecode(t)).image {
            items.append(UIImage(cgImage: cg))
          }
        }
        if !Task.isCancelled { frames = items }
      }
  }
}
struct LayerTracks: View {
  let movie: Movie
  let unit: Double
  var select: (Int) -> Void
  var lanes: [[Int]] {
    var result: [[Int]] = []
    for kind in Kind.allCases {
      var rows: [[Int]] = []
      let ordered = movie.layers.indices.filter { movie.layers[$0].kind == kind }.sorted {
        movie.layers[$0].start < movie.layers[$1].start
      }
      for i in ordered {
        if let row = rows.firstIndex(where: { line in
          guard let end = line.last else { return true }
          return movie.layers[end].end <= movie.layers[i].start
        }) {
          rows[row].append(i)
        } else {
          rows.append([i])
        }
      }
      result += rows
    }
    return result
  }
  var body: some View {
    let tracks = lanes
    let width = max(movie.duration, movie.layers.map(\.end).max() ?? 0) * unit
    ForEach(tracks.indices, id: \.self) { row in
      ZStack(alignment: .leading) {
        Color.surface
        ForEach(tracks[row], id: \.self) { i in
          let l = movie.layers[i]
          Button {
            select(i)
          } label: {
            Text(l.text.isEmpty ? l.kind.rawValue : l.text).font(.caption).lineLimit(1)
              .frame(width: max(2, (l.end - l.start) * unit - 1), height: 30).clipped()
              .background(l.kind == .audio ? Color.teal : Color.indigo, in: .rect(cornerRadius: 6))
          }.buttonStyle(.plain).offset(x: l.start * unit)
        }
      }.frame(width: width, height: 30)
    }
  }
}

final class PlayerCanvas: UIView {
  override class var layerClass: AnyClass { AVPlayerLayer.self }
  var videoLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
struct PreviewSurface: UIViewRepresentable {
  let player: AVPlayer
  var fill = false
  func makeUIView(context: Context) -> PlayerCanvas {
    let v = PlayerCanvas()
    v.videoLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
    v.videoLayer.player = player
    return v
  }
  func updateUIView(_ uiView: PlayerCanvas, context: Context) {
    uiView.videoLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
    if uiView.videoLayer.player !== player { uiView.videoLayer.player = player }
  }
  static func dismantleUIView(_ uiView: PlayerCanvas, coordinator: ()) {
    uiView.videoLayer.player = nil
  }
}
