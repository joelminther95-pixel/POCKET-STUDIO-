import AVKit
import SwiftUI

struct StudioMotion: View {
  @Environment(\.accessibilityReduceMotion) private var reduce
  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduce)) { context in
      let t =
        reduce
        ? 0.0
        : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4) * .pi / 2
      ZStack {
        ForEach(0..<5, id: \.self) { i in
          let k = Double(i - 2)
          RoundedRectangle(cornerRadius: 28)
            .stroke(
              LinearGradient(
                colors: [.white, .cyan, .iris], startPoint: .topLeading, endPoint: .bottomTrailing),
              lineWidth: 2
            )
            .frame(width: 96, height: 128)
            .rotationEffect(.degrees(k * (16 + 7 * sin(t)) + 12 * sin(t)))
            .offset(x: k * (12 + 6 * sin(t)), y: 7 * sin(t + k))
            .opacity(0.38 + Double(i) * 0.14)
        }
        Image(systemName: "play.fill").font(.system(size: 32)).padding(23).glassEffect()
          .scaleEffect(1 + 0.09 * sin(t))
      }.frame(width: 192, height: 180)
    }.accessibilityHidden(true)
  }
}

struct StudioRoot: View {
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var launching = true
  @StateObject private var account = Account()
  @AppStorage("intro.v2") private var complete = false
  @Environment(\.scenePhase) private var phase
  var body: some View {
    Group {
      if launching && !reduce {
        VStack(spacing: 20) {
          StudioMotion()
          Text("Pocket Studio").font(.largeTitle.bold())
        }.task {
          do { try await Task.sleep(for: .milliseconds(1100)) } catch { return }
          withAnimation(.easeOut(duration: 0.25)) { launching = false }
        }
      } else if account.wallet == nil {
        Welcome()
      } else if !complete {
        Tour { complete = true }
      } else {
        Home()
      }
    }
    .environmentObject(account)
    .onChange(of: phase) { _, value in
      if value == .background && account.owner { account.lock() }
      if value == .active && !Service.localTest && account.wallet != nil {
        Task { _ = try? await account.call("me") }
      }
    }
    .animation(.easeInOut(duration: 0.35), value: account.wallet?.id)
    .animation(.easeInOut(duration: 0.35), value: complete)
  }
}
struct Welcome: View {
  @EnvironmentObject private var account: Account
  @Environment(\.accessibilityReduceMotion) var reduce
  @State private var entered = false
  @State private var code = ""
  @AppStorage("test.hasEntered") var hasEntered = false
  var body: some View {
    ZStack {
      Color.black.ignoresSafeArea()
      RadialGradient(
        colors: [.indigo.opacity(0.55), .black.opacity(0)], center: .top, startRadius: 0,
        endRadius: 420
      )
      .ignoresSafeArea()
      ScrollView {
        VStack(spacing: 24) {
          StudioMotion().frame(height: 210)
          VStack(spacing: 8) {
            Text("Pocket Studio").font(.system(size: 38, weight: .bold, design: .rounded))
            Text("Dein Schnitt. Dein Stil.").foregroundStyle(.secondary)
          }
          if Service.localTest {
            Text("LOKALER TEST").font(.caption.bold()).tracking(2).foregroundStyle(Color.iris)
            Text(
              "Teste den Editor mit deinen eigenen Videos. KI ist in diesem Build kostenlos. Konten, Gutschriften und Owner-Zugriff sind deaktiviert."
            ).font(.subheadline)
            Button("Studio ausprobieren", systemImage: "arrow.right") {
              hasEntered = true
              account.enterTest()
            }.buttonStyle(.glassProminent)
          } else if account.inviteInput {
            SecureField("Einladung oder Owner-Aktivierung", text: $code)
              .textInputAutocapitalization(.never).autocorrectionDisabled().panel()
            Button("Zugang aktivieren", systemImage: "key.fill") {
              Task { await account.unlock(code: code) }
            }.buttonStyle(.glassProminent).disabled(account.busy || code.isEmpty)
            Text("Einmalig einlösen. Dein Zugang wird im Schlüsselbund dieses iPhones gesichert.")
              .font(.footnote).foregroundStyle(.secondary)
          } else {
            Button("Studio entsperren", systemImage: "lock.open") {
              Task { await account.unlock() }
            }.buttonStyle(.glassProminent).disabled(account.busy)
          }
          if account.busy { ProgressView() }
          if !account.error.isEmpty { Text(account.error).foregroundStyle(.orange).font(.footnote) }
        }.multilineTextAlignment(.center).controlSize(.large).padding(24).padding(.top, 30)
          .offset(y: entered ? 0 : 18).opacity(entered ? 1 : 0)
      }
    }.task {
      withAnimation(reduce ? nil : .spring(duration: 0.85)) { entered = true }
      if Service.localTest && hasEntered {
        account.enterTest()
      } else if !Service.localTest && account.error.isEmpty {
        await account.unlock()
      }
    }
  }
}

struct Tour: View {
  let finish: () -> Void
  @EnvironmentObject private var account: Account
  @State private var page = 0
  @State private var player = AVPlayer()
  @State private var sample = Movie()
  @State private var marker = 2.0
  @State private var observer: Any?
  @State private var result = ""
  @State private var task: Task<Void, Never>?
  @State private var message = ""
  @State private var output: URL?
  private let titles = [
    "Dein Studio", "Die Abspielmarke", "Zwei Clips aus einem", "Schnittvorschläge",
    "Credits im Blick", "Dein erstes MP4",
  ]
  private let notes = [
    "Öffne über Startseite ein Projekt. Oben siehst du die Vorschau, unten die Spuren und Werkzeuge. Spiele das Beispiel ab.",
    "Ziehe den Regler bis zum Farbwechsel. Die weiße Linie zeigt die aktuelle Position.",
    "Teile an der Marke. Im Editor kürzt du mit Trimmen die linke oder rechte Seite. Der gebogene Pfeil macht den Schritt rückgängig.",
    "Prüfe den Bildwechsel im Beispiel. Im KI-Studio findest du zusätzlich Highlights, Pausenschnitt, Gesichtsfokus und Untertitel.",
    "Ein manuell bearbeiteter Export mit neuem Material bringt 1 Credit. KI-Aktionen kosten je 1 Credit. Unter Profil siehst du den Verlauf. Dieses Tutorial ist kostenlos.",
    "Im Editor öffnet der Pfeil oben rechts den Export. Erstelle hier ein echtes 720p-Video und speichere es auf Wunsch in Fotos.",
  ]
  private var folder: URL { Bundle.main.bundleURL }
  var body: some View {
    VStack(spacing: 14) {
      HStack {
        Text("ABENDLICHT  /  \(page+1) VON 6").font(.caption.bold()).tracking(1)
        Spacer()
        Button("Überspringen") { finish() }
      }
      ProgressView(value: Double(page + 1), total: 6)
      VideoPlayer(player: player).frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(.rect(cornerRadius: 20))
      GeometryReader { g in
        HStack(spacing: 0) {
          ForEach(sample.clips) { c in
            RoundedRectangle(cornerRadius: 6).fill(spectrum).frame(
              width: max(1, g.size.width * c.duration / max(sample.duration, 0.1) - 2)
            ).padding(.trailing, 2)
          }
        }.overlay(alignment: .leading) {
          Rectangle().fill(.white).frame(width: 2).offset(
            x: g.size.width * marker / max(sample.duration, 0.1))
        }
      }.frame(height: 26)
      if page == 1 || page == 2 {
        Slider(
          value: Binding(
            get: { marker },
            set: { t in
              marker = t
              player.pause()
              player.seek(to: timecode(t), toleranceBefore: .zero, toleranceAfter: .zero)
            }), in: 0.2...5.8)
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 9) {
          Text(titles[page]).font(.title2.bold())
          Text(notes[page]).font(.subheadline).foregroundStyle(.secondary)
          if page == 2 {
            Button(
              sample.clips.count == 1 ? "Hier teilen" : "Rückgängig",
              systemImage: sample.clips.count == 1 ? "scissors" : "arrow.uturn.backward"
            ) {
              if sample.clips.count == 1 { sample.split(0, at: marker) } else { reset() }
              rebuild()
            }.buttonStyle(.glass)
          }
          if page == 3 {
            Button("Bildwechsel finden", systemImage: "wand.and.stars") { analyze() }.buttonStyle(
              .glass)
            Text(result).font(.footnote)
          }
          if page == 4 { Text(account.balance).bold().foregroundStyle(Color.iris) }
          if page == 5 {
            if let output {
              HStack {
                ShareLink(item: output) { Text("Teilen") }
                Button("In Fotos sichern") {
                  Task {
                    do {
                      try await Files.save(output)
                      message = "Gesichert."
                    } catch { message = error.localizedDescription }
                  }
                }
              }.buttonStyle(.glass)
            } else {
              Button("Beispiel exportieren") { export() }.buttonStyle(.glass)
            }
          }
          if task != nil { ProgressView() }
        }.frame(maxWidth: .infinity, alignment: .leading).disabled(task != nil)
      }.frame(height: 190).id(page).transition(.opacity.combined(with: .move(edge: .trailing)))
      HStack {
        Button("Zurück") { page -= 1 }.disabled(page == 0)
        Spacer()
        Button(page == 5 ? "Studio öffnen" : "Weiter") {
          if page == 5 { finish() } else { page += 1 }
        }.buttonStyle(.glassProminent)
      }.disabled(task != nil)
    }.padding().background(.black).preferredColorScheme(.dark)
      .sensoryFeedback(.selection, trigger: page).animation(.snappy, value: page)
      .onAppear {
        reset()
        rebuild()
        if observer == nil {
          observer = player.addPeriodicTimeObserver(forInterval: timecode(1.0 / 20), queue: .main) {
            t in
            Task { @MainActor in
              if player.rate != 0 && t.seconds.isFinite { marker = min(5.8, max(0.2, t.seconds)) }
            }
          }
        }
      }
      .onDisappear {
        player.pause()
        task?.cancel()
        if let observer {
          player.removeTimeObserver(observer)
          self.observer = nil
        }
      }
      .failure($message)
  }
  func reset() {
    sample = Movie(clips: [Clip(file: "Abendlicht.mp4", length: 6, upper: 6)], assisted: true)
  }
  func perform(_ action: @escaping @MainActor () async throws -> Void) {
    player.pause()
    task = Task {
      defer { task = nil }
      do { try await action() } catch {
        if !Task.isCancelled { message = error.localizedDescription }
      }
    }
  }
  func rebuild() {
    perform {
      let item = try await Engine.prepare(sample, folder, pixels: 540, fps: 30).playerItem()
      player.replaceCurrentItem(with: item)
      _ = await player.seek(to: timecode(marker), toleranceBefore: .zero, toleranceAfter: .zero)
    }
  }
  func analyze() {
    perform {
      let info = try await Analyzer.run(
        Clip(file: "Abendlicht.mp4", length: 6, upper: 6), folder: folder, language: "off"
      ) { _, _ in }
      guard let peak = info.samples.max(by: { $0.change < $1.change }), peak.change > 0 else {
        throw StudioError("Kein Wechsel erkannt.")
      }
      marker = peak.time
      _ = await player.seek(to: timecode(marker), toleranceBefore: .zero, toleranceAfter: .zero)
      result = "Stärkster Wechsel bei " + marker.clock
    }
  }
  func export() {
    perform {
      let ready = try await Engine.prepare(sample, folder, pixels: 720, fps: 30, exporting: true)
      let url = try await Engine.export(ready, hevc: false) { _ in }
      output = url
      player.replaceCurrentItem(with: AVPlayerItem(url: url))
    }
  }
}
