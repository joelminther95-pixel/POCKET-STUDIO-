import Combine
import CryptoKit
import Foundation
import Security
import SwiftUI

enum Service {
  // Ditto test configuration. For production set localTest to false AND provide
  // your HTTPS origin here. Never place setup credentials in this file.
  static let localTest = true
  static let origin = ""
  static var url: URL? {
    guard let u = URL(string: origin), u.scheme == "https", u.host != nil, u.user == nil,
      u.password == nil,
      u.query == nil, u.fragment == nil, u.path.isEmpty || u.path == "/"
    else { return nil }
    return u
  }
}
enum Action: String, CaseIterable {
  case cut, shorts, captions, script
  var title: String {
    switch self {
    case .cut: return "KI-Schnitt"
    case .shorts: return "Shorts"
    case .captions: return "Untertitel"
    case .script: return "Schreibstudio"
    }
  }
}
struct Entry: Decodable, Identifiable {
  let id: Int
  let action: String
  let delta, stamp: Int
}
struct Invite: Decodable, Identifiable {
  var id, label: String
  var created, expires: Int
  var used, revoked: Int?
  var state: String {
    if revoked != nil { return "Widerrufen" }
    if used != nil { return "Aktiv" }
    return TimeInterval(expires) < Date.now.timeIntervalSince1970 ? "Abgelaufen" : "Offen"
  }
}
struct Wallet: Decodable {
  let id: String
  let owner: Bool
  let balance: Int
  let history: [Entry]
  let costs: [String: Int]
  var code: String?
  var token: String?
  var invites: [Invite]?
  var notice: String?
}
struct ServerMessage: Decodable { let message: String }
struct Ticket {
  let id: String
  let action: Action
}
private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) { completionHandler(nil) }
}
enum Vault {
  static var base: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "PocketStudio-" + Service.origin,
      kSecAttrAccount as String: "access",
    ]
  }
  static func store(_ token: String, owner: Bool) throws {
    var item = base
    item[kSecValueData as String] = Data(token.utf8)
    if owner {
      guard
        let access = SecAccessControlCreateWithFlags(
          nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .userPresence, nil)
      else { throw StudioError("Gerätesperre erforderlich.") }
      item[kSecAttrAccessControl as String] = access
    } else {
      item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    }
    let result = SecItemAdd(item as CFDictionary, nil)
    guard result == errSecSuccess else {
      throw StudioError("Schlüsselbund konnte den Zugang nicht sichern (\(result)).")
    }
  }
  static func load() throws -> String? {
    var item = base
    item[kSecReturnData as String] = true
    item[kSecMatchLimit as String] = kSecMatchLimitOne
    var data: CFTypeRef?
    let status = SecItemCopyMatching(item as CFDictionary, &data)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let d = data as? Data,
      let token = String(data: d, encoding: .utf8)
    else { throw StudioError("Zugang konnte nicht entsperrt werden.") }
    return token
  }
}
@MainActor final class Account: ObservableObject {
  @Published private(set) var wallet: Wallet?
  @Published var error = ""
  @Published var busy = false
  @Published var inviteInput = false
  private var token = ""
  private var generation = 0
  private let network = URLSession(
    configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
  var owner: Bool { wallet?.owner == true && !Service.localTest }
  var balance: String {
    Service.localTest ? "Lokaler Test" : owner ? "∞ Credits" : "\(wallet?.balance ?? 0) Credits"
  }
  func cost(_ action: Action) -> String {
    if Service.localTest { return "Test · kostenlos" }
    if owner { return "Owner · unbegrenzt" }
    return "\(wallet?.costs[action.rawValue] ?? 1) Credit"
  }
  func lock() {
    generation += 1
    token = ""
    wallet = nil
    busy = false
  }
  func enterTest() {
    guard Service.localTest else { return }
    wallet = Wallet(id: "local", owner: false, balance: 0, history: [], costs: [:])
  }
  func unlock(code: String? = nil) async {
    guard !busy, !Service.localTest else { return }
    busy = true
    defer { busy = false }
    let version = generation
    do {
      guard Service.url != nil else {
        throw StudioError("Die Serveradresse fehlt oder ist ungültig.")
      }
      let saved = try await Task.detached { try Vault.load() }.value
      guard generation == version else { return }
      if let saved {
        token = saved
        _ = try await call("me")
      } else if let code {
        // Check that this build can use the Keychain before redeeming a single-use invite.
        let probe = UUID().uuidString
        try Vault.store(probe, owner: true)
        guard SecItemDelete(Vault.base as CFDictionary) == errSecSuccess else {
          throw StudioError("Schlüsselbundprüfung fehlgeschlagen.")
        }
        let result = try await call(
          "activate", ["code": code.trimmingCharacters(in: .whitespacesAndNewlines)], publish: false
        )
        guard let session = result.token else { throw StudioError("Ungültige Serverantwort.") }
        try Vault.store(session, owner: result.owner)
        if result.owner {
          guard try await Task.detached(operation: { try Vault.load() }).value == session else {
            throw StudioError("Entsperren fehlgeschlagen.")
          }
        }
        guard generation == version else { return }
        token = session
        var safe = result
        safe.token = nil
        wallet = safe
      } else {
        inviteInput = true
      }
    } catch { self.error = error.localizedDescription }
  }
  @discardableResult func call(_ route: String, _ body: [String: Any] = [:], publish: Bool = true)
    async throws -> Wallet
  {
    guard !Service.localTest, let base = Service.url else {
      throw StudioError("Kein Produktivserver eingerichtet.")
    }
    let version = generation
    var req = URLRequest(url: base.appending(path: route), timeoutInterval: 25)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    if !token.isEmpty { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
    req.httpBody = try JSONSerialization.data(withJSONObject: body)
    let (data, response) = try await network.data(for: req)
    guard version == generation else { throw CancellationError() }
    let status = (response as? HTTPURLResponse)?.statusCode
    guard status == 200 else {
      if status == 401 {
        SecItemDelete(Vault.base as CFDictionary)
        lock()
        inviteInput = true
      }
      throw StudioError(
        (try? JSONDecoder().decode(ServerMessage.self, from: data))?.message
          ?? "Dienst nicht erreichbar.")
    }
    let result = try JSONDecoder().decode(Wallet.self, from: data)
    if publish {
      var safe = result
      safe.code = nil
      safe.token = nil
      wallet = safe
    }
    return result
  }
  func reserve(_ action: Action, project: String = "") async throws -> Ticket {
    let t = Ticket(id: UUID().uuidString, action: action)
    if !Service.localTest {
      try await call("reserve", ["event": t.id, "action": action.rawValue, "project": project])
    }
    return t
  }
  func commit(_ t: Ticket) async throws {
    try Task.checkCancellation()
    if !Service.localTest { try await call("commit", ["event": t.id]) }
  }
  func cancel(_ t: Ticket?) {
    guard let t, !Service.localTest else { return }
    Task { _ = try? await call("cancel", ["event": t.id]) }
  }
  func reward(_ movie: Movie, folder: URL, output: URL) async throws -> String {
    guard !Service.localTest, !owner, movie.rewardEligible else { return "" }
    let digests = try await Task.detached(priority: .utility) { () throws -> ([String], String) in
      func hash(_ url: URL) throws -> String {
        var sha = SHA256()
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty {
          sha.update(data: data)
        }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
      }
      let sources = try Set(movie.clips.map(\.file)).map { try hash(folder.appending(path: $0)) }
      return (sources, try hash(output))
    }.value
    return try await call(
      "reward",
      [
        "manual": true, "assisted": false, "project": folder.lastPathComponent,
        "seconds": movie.duration, "sources": digests.0, "output": digests.1,
      ]
    ).notice ?? ""
  }
}

struct BalanceView: View {
  @EnvironmentObject var account: Account
  @State var offset = 0
  @State var entries: [Entry] = []
  @State var error = ""
  var body: some View {
    List {
      Section("Guthaben") {
        Text(account.balance).font(.largeTitle.bold()).foregroundStyle(spectrum)
        Text(
          Service.localTest
            ? "Testmodus ohne Kontobuchungen. Dein Guthaben wird nicht übertragen."
            : "+1 Credit für einen bearbeiteten, manuell exportierten Film aus neuem Material. Maximal 10 pro 24 Stunden. KI-Bearbeitungen sind ausgeschlossen."
        )
      }
      Section("Pro erfolgreicher Analyse oder Erstellung") {
        ForEach(Action.allCases, id: \.self) { a in LabeledContent(a.title, value: account.cost(a))
        }
      }
      if !Service.localTest {
        Section("Verlauf") {
          if entries.isEmpty { Text("Keine Buchungen auf dieser Seite.") }
          ForEach(entries) { e in
            HStack {
              VStack(alignment: .leading) {
                Text(Action(rawValue: e.action)?.title ?? "Manueller Export")
                Text(Date(timeIntervalSince1970: Double(e.stamp)), style: .date).font(.caption)
                  .foregroundStyle(.secondary)
              }
              Spacer()
              Text(String(format: "%+d", e.delta)).monospacedDigit()
            }
          }
          HStack {
            Button("Neuer") { offset -= 50 }.disabled(offset == 0)
            Spacer()
            Button("Älter") { offset += 50 }.disabled(entries.count < 50)
          }.buttonStyle(.bordered)
        }
      }
    }.navigationTitle("Credits").task(id: offset) {
      if !Service.localTest {
        do { entries = try await account.call("me", ["offset": offset]).history } catch {
          self.error = error.localizedDescription
        }
      }
    }.failure($error)
  }
}
struct OwnerPanel: View {
  @EnvironmentObject var account: Account
  @State var label = "", code = "", message = ""
  @State var invites: [Invite] = []
  @State var offset = 0
  @State var pending: Invite?
  @State var working = false
  var body: some View {
    Form {
      if account.owner {
        Section("Joel · Owner") {
          TextField("Name oder Notiz", text: $label)
          Button("Einladung erstellen", systemImage: "plus.circle") {
            perform {
              code = try await account.call("invite", ["label": label]).code ?? ""
              label = ""
              offset = 0
            }
          }.disabled(working || !code.isEmpty)
          if !code.isEmpty {
            Text("Sieben Tage gültig. Nur jetzt sichtbar.").font(.caption)
            Text(code).font(.footnote.monospaced()).textSelection(.enabled)
            ShareLink(item: code) { Label("Code teilen", systemImage: "square.and.arrow.up") }
            Button("Code ausblenden") { code = "" }
          }
        }
        Section("Einladungen und Zugänge") {
          ForEach(invites) { inv in
            VStack(alignment: .leading, spacing: 6) {
              Text(inv.label.isEmpty ? String(inv.id.prefix(8)) : inv.label).bold()
              Text(inv.state + " · " + Date(timeIntervalSince1970: Double(inv.created)).formatted())
                .font(.caption)
              if inv.revoked == nil {
                Button("Widerrufen", role: .destructive) { pending = inv }.disabled(working)
              }
            }
          }
          HStack {
            Button("Neuer") { offset -= 50 }.disabled(offset == 0)
            Spacer()
            Button("Älter") { offset += 50 }.disabled(invites.count < 50)
          }.buttonStyle(.bordered)
        }
      }
    }.navigationTitle("Owner-Dashboard")
      .task(id: offset) { await reload() }
      .confirmationDialog(
        "Einladung und ggf. aktiven Zugang sperren?",
        isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
        presenting: pending
      ) { item in
        Button("Widerrufen", role: .destructive) {
          perform {
            try await account.call("revoke", ["id": item.id])
            code = ""
          }
        }
      }.failure($message)
  }
  func perform(_ action: @escaping @MainActor () async throws -> Void) {
    working = true
    Task {
      defer { working = false }
      do {
        try await action()
        await reload()
      } catch { message = error.localizedDescription }
    }
  }
  func reload() async {
    guard account.owner else { return }
    do { invites = try await account.call("list", ["offset": offset]).invites ?? [] } catch {
      message = error.localizedDescription
    }
  }
}
