import AVFoundation
import AVKit
import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

@Model final class Project {
  @Attribute(.unique) var key: UUID
  var name: String
  var changed: Date
  var data: Data
  init(_ title: String, movie: Movie) throws {
    key = UUID()
    name = title
    changed = .now
    data = try JSONEncoder().encode(movie)
  }
  var folder: URL { Files.folder(key) }
  func read() throws -> Movie { try JSONDecoder().decode(Movie.self, from: data) }
}
extension Color {
  static let iris = Color(red: 0.62, green: 0.48, blue: 1)
  static let surface = Color(white: 0.085)
}
let spectrum = LinearGradient(
  colors: [.iris, .blue], startPoint: .topLeading, endPoint: .bottomTrailing)
extension View {
  func panel() -> some View { padding(16).background(Color.surface, in: .rect(cornerRadius: 22)) }
  func failure(_ message: Binding<String>) -> some View {
    alert(
      "Pocket Studio",
      isPresented: Binding(
        get: { !message.wrappedValue.isEmpty }, set: { if !$0 { message.wrappedValue = "" } })
    ) {
      Button("OK") { message.wrappedValue = "" }
    } message: {
      Text(message.wrappedValue)
    }
  }
}
extension Double {
  var clock: String {
    String(format: "%02d:%02d.%01d", Int(self) / 60, Int(self) % 60, Int(self * 10) % 10)
  }
}
@main struct Studio: App {
  init() {
    let fm = FileManager.default
    for url
      in (try? fm.contentsOfDirectory(at: URL.temporaryDirectory, includingPropertiesForKeys: nil))
      ?? [] where url.lastPathComponent.hasPrefix("Pocket-")
    {
      try? fm.removeItem(at: url)
    }
  }
  var body: some Scene {
    WindowGroup {
      StudioRoot().preferredColorScheme(.dark).tint(.iris).environment(
        \.locale, Locale(identifier: "de_DE"))
    }
    .modelContainer(for: Project.self)
  }
}
struct Session: Identifiable {
  let id = UUID()
  var project: Project
  var movie: Movie
  var auto = false
  var shorts = false
}
struct Home: View {
  @EnvironmentObject var account: Account
  @State private var showTour = false
  @Environment(\.modelContext) var context
  @Query(sort: \Project.changed, order: .reverse) var projects: [Project]
  @State private var session: Session?
  @State private var message = ""
  @State private var removing: Project?
  @AppStorage("creator") var creator = ""
  @AppStorage("lang") var lang = "de-DE"
  @State private var tab = 0
  var body: some View {
    TabView(selection: $tab) {
      Tab("Startseite", systemImage: "house.fill", value: 0) { page("Pocket Studio") { start } }
      Tab("Projekte", systemImage: "square.stack.3d.up.fill", value: 1) {
        page("Projekte") { library }
      }
      Tab("KI-Studio", systemImage: "sparkles", value: 2) { page("KI-Studio") { tools } }
      Tab("Vorlagen", systemImage: "rectangle.grid.2x2.fill", value: 3) {
        page("Vorlagen") { templates }
      }
      Tab("Profil", systemImage: "person.fill", value: 4) { page("Profil") { profile } }
    }
    .fullScreenCover(isPresented: $showTour) { Tour { showTour = false } }
    .fullScreenCover(item: $session) { item in
      Editor(session: item).preferredColorScheme(.dark).tint(.iris)
    }
    .failure($message)
    .confirmationDialog(
      "Projekt und lokale Kopien löschen?",
      isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
      presenting: removing
    ) { p in
      Button("Projekt löschen", role: .destructive) {
        let folder = p.folder
        context.delete(p)
        do {
          try context.save()
          if FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder)
          }
        } catch { message = error.localizedDescription }
      }
    }
  }
  func page<V: View>(_ title: String, @ViewBuilder content: () -> V) -> some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) { content() }.padding(18).frame(
          maxWidth: .infinity, alignment: .leading)
      }.background(Color.black).navigationTitle(title)
    }
  }
  func create(_ style: Style = .talk, auto: Bool = false, shorts: Bool = false) {
    do {
      let movie = Movie(style: style, assisted: false)
      let p = try Project(
        "\(shorts ? "Shorts" : style.rawValue) · \(projects.count+1)", movie: movie)
      context.insert(p)
      try context.save()
      session = Session(project: p, movie: movie, auto: auto, shorts: shorts)
    } catch { message = error.localizedDescription }
  }
  var start: some View {
    Group {
      NavigationLink {
        BalanceView()
      } label: {
        HStack {
          Image(systemName: "circle.hexagongrid.fill")
          Text(account.balance).font(.subheadline.bold())
          Spacer()
          Image(systemName: "chevron.right").font(.caption)
        }.padding(12).glassEffect()
      }
      if !creator.isEmpty { Text("Willkommen, \(creator)").foregroundStyle(.secondary) }
      Button {
        create()
      } label: {
        ZStack(alignment: .bottomLeading) {
          LinearGradient(
            colors: [Color(red: 0.12, green: 0.08, blue: 0.26), .indigo, .blue],
            startPoint: .bottomLeading, endPoint: .topTrailing)
          ForEach(0..<6, id: \.self) { i in
            RoundedRectangle(cornerRadius: 30).stroke(
              .white.opacity(0.13 + 0.07 * Double(i)), lineWidth: 1.5
            )
            .frame(width: 108, height: 158).rotationEffect(.degrees(Double(i) * 11 - 24)).offset(
              x: 168 + CGFloat(i) * 9, y: -38)
          }
          VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "plus").font(.title2.bold()).frame(width: 52, height: 52)
              .glassEffect()
            Spacer()
            Text("Neues Projekt").font(.title.bold())
            Text("Videos auswählen und schneiden").font(.subheadline)
          }.padding(22)
        }.frame(height: 204).clipShape(.rect(cornerRadius: 28))
      }.buttonStyle(.plain)
      HStack(spacing: 12) {
        action("KI-Schnitt", "wand.and.stars") { create(auto: true) }
        action("Shorts", "rectangle.portrait.on.rectangle.portrait") {
          create(auto: true, shorts: true)
        }
      }
      HStack {
        Text("Zuletzt bearbeitet").font(.title3.bold())
        Spacer()
        Button("Alle") { tab = 1 }
      }
      rows(Array(projects.prefix(3)))
    }
  }
  func action(_ title: String, _ icon: String, _ run: @escaping () -> Void) -> some View {
    Button(action: run) {
      VStack(alignment: .leading, spacing: 16) {
        Image(systemName: icon).font(.title2).foregroundStyle(spectrum)
        Text(title).font(.headline)
      }.frame(maxWidth: .infinity, alignment: .leading).panel()
    }.buttonStyle(.plain)
  }
  @ViewBuilder func rows(_ list: [Project]) -> some View {
    if list.isEmpty {
      ContentUnavailableView(
        "Noch keine Projekte", systemImage: "film.stack",
        description: Text("Dein erster Schnitt wird hier automatisch gespeichert."))
    }
    ForEach(list, id: \.key) { p in
      HStack {
        Button {
          do { session = Session(project: p, movie: try p.read()) } catch {
            message = error.localizedDescription
          }
        } label: {
          HStack(spacing: 14) {
            Poster(project: p)
            VStack(alignment: .leading, spacing: 5) {
              Text(p.name).font(.headline).lineLimit(1)
              Text(p.changed, style: .relative).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
          }
        }.buttonStyle(.plain)
        Menu {
          Button("Löschen", systemImage: "trash", role: .destructive) { removing = p }
        } label: {
          Image(systemName: "ellipsis").padding(10)
        }
      }.panel()
    }
  }
  var library: some View {
    Group {
      Button("Neues Projekt", systemImage: "plus") { create() }.buttonStyle(.glassProminent)
      rows(projects)
    }
  }
  var tools: some View {
    Group {
      action("Mit KI bearbeiten", "wand.and.stars") { create(auto: true) }
      action("Highlights als Shorts", "bolt.fill") { create(auto: true, shorts: true) }
      NavigationLink {
        Writer()
      } label: {
        Label("Skripte, Hooks & Teleprompter", systemImage: "text.quote").frame(maxWidth: .infinity)
          .panel()
      }
      Text(
        "Analyse auf deinem iPhone. Für Schnittvorschläge werden Bildwechsel, Tonpegel und verfügbare Sprachdaten ausgewertet."
      ).foregroundStyle(.secondary)
    }
  }
  var templates: some View {
    ForEach(Style.allCases, id: \.self) { s in
      Button {
        create(s, auto: true)
      } label: {
        HStack(spacing: 18) {
          Image(systemName: s.symbol).font(.title).foregroundStyle(spectrum).frame(width: 50)
          VStack(alignment: .leading) {
            Text(s.rawValue).font(.headline)
            Text("KI-Schnitt · Zoom bis \(s.zoom, specifier:"%.2f")×").foregroundStyle(.secondary)
              .font(.caption)
          }
          Spacer()
          Image(systemName: "chevron.right")
        }.panel()
      }.buttonStyle(.plain)
    }
  }
  var profile: some View {
    Group {
      TextField("Dein Name", text: $creator).panel()
      languagePicker($lang).panel()
      NavigationLink {
        BalanceView()
      } label: {
        Label(account.balance, systemImage: "circle.hexagongrid.fill").panel()
      }
      if account.owner {
        NavigationLink {
          OwnerPanel()
        } label: {
          Label("Owner-Dashboard", systemImage: "lock.shield").panel()
        }
        Button("Studio sperren") { account.lock() }
      }
      Button("Tutorial wiederholen", systemImage: "play.rectangle") { showTour = true }.buttonStyle(
        .glass)
      Text("\(projects.count) lokale Projekte").font(.headline)
      Text(
        "Pocket Studio – AI Video Creator\n\nMedien werden in den privaten App-Ordner kopiert. Originale bleiben unverändert. Projekte können Teil deines Gerätebackups sein."
      ).foregroundStyle(.secondary)
    }
  }
}
func languagePicker(_ lang: Binding<String>) -> some View {
  Picker("Spracherkennung", selection: lang) {
    Text("Deutsch").tag("de-DE")
    Text("Englisch").tag("en-US")
    Text("Aus").tag("off")
  }
}
struct Poster: View {
  var project: Project
  @State private var image: UIImage?
  var body: some View {
    ZStack {
      Color.indigo.opacity(0.25)
      if let image {
        Image(uiImage: image).resizable().scaledToFill()
      } else {
        Image(systemName: "film")
      }
    }.frame(width: 62, height: 76).clipShape(.rect(cornerRadius: 12))
      .task(id: project.changed) {
        image = nil
        guard let c = try? project.read().clips.first else { return }
        let gen = AVAssetImageGenerator(
          asset: AVURLAsset(url: project.folder.appending(path: c.file)))
        gen.maximumSize = CGSize(width: 220, height: 220)
        gen.appliesPreferredTrackTransform = true
        if let frame = try? await gen.image(at: timecode(c.lower)).image {
          image = UIImage(cgImage: frame)
        }
      }
  }
}
struct ImportedVideo: Transferable {
  let url: URL
  static var transferRepresentation: some TransferRepresentation {
    FileRepresentation(importedContentType: .movie) { file in
      let url = Files.temp(file.file.pathExtension)
      try FileManager.default.copyItem(at: file.file, to: url)
      return ImportedVideo(url: url)
    }
  }
}
