import Foundation

/// How mySleep reaches its server: the address and the device token that scripts/pair.sh
/// got for it (api/server.js POST /api/devices), opened in the app as a link. Kept in the Keychain.
public struct Pairing: Codable, Equatable, Sendable {
  public let server: URL
  public let token: String
  /// The profile on the server the token is for (the link's `profile`); nil in links before 2 Dec 2026.
  public let profile: String?
  public init(server: URL, token: String, profile: String? = nil) { self.server = server; self.token = token; self.profile = profile }
  /// Whose nights the phone holds while paired so: a new token for the same profile is the same owner.
  public var owner: String { server.absoluteString + "#" + (profile ?? "") }
}

/// The links that open mySleep: mysleepnight://pair?server&token&profile (scripts/pair.sh), and Sleep,
/// mysleepnight://sleep?alarm&smart&wake. Anything else is ignored.
public enum AppLink: Equatable, Sendable {
  case pair(Pairing)
  case sleep(AlarmSettings?)   // nil: the app's own settings

  public static func parse(_ url: URL) -> AppLink? {
    guard url.scheme == "mysleepnight", let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
    let q = Dictionary((c.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
    switch url.host {
    case "pair":
      guard let s = q["server"], let server = URL(string: s), ["https", "http"].contains(server.scheme), server.host != nil,
            let token = q["token"], token.count >= 20 else { return nil }
      return .pair(Pairing(server: server, token: token, profile: q["profile"].flatMap { $0.isEmpty ? nil : $0 }))
    case "sleep":
      let hm = (q["wake"] ?? "").split(separator: ":").compactMap { Int($0) }
      guard hm.count == 2, (0..<24).contains(hm[0]), (0..<60).contains(hm[1]) else { return .sleep(nil) }
      return .sleep(AlarmSettings(on: q["alarm"] == "1", smart: q["smart"] == "1", hour: hm[0], minute: hm[1]))
    default: return nil
    }
  }
}

/// When the free signature runs out: the app's embedded.mobileprovision says, in the property list
/// inside its signed envelope.
public enum Provisioning {
  public static func expiry(of data: Data) -> Date? {
    guard let a = data.range(of: Data("<?xml".utf8)), let b = data.range(of: Data("</plist>".utf8), in: a.lowerBound..<data.endIndex),
          let plist = try? PropertyListSerialization.propertyList(from: data[a.lowerBound..<b.upperBound], format: nil) as? [String: Any] else { return nil }
    return plist["ExpirationDate"] as? Date
  }
}

/// The requests the app makes, with its device token.
public enum ServerAPI {
  static func request(_ p: Pairing, _ method: String, _ path: String, _ body: Data) -> URLRequest {
    var r = URLRequest(url: p.server.appendingPathComponent(path))
    r.httpMethod = method
    r.setValue("Bearer " + p.token, forHTTPHeaderField: "Authorization")
    r.setValue("application/json", forHTTPHeaderField: "Content-Type")
    r.httpBody = body
    r.timeoutInterval = 60
    return r
  }

  /// A night's log (Night.json): the server keeps it as the night's flight recorder.
  public static func upload(_ p: Pairing, night: String, body: Data) -> URLRequest { request(p, "PUT", "api/debug/\(night)", body) }

  /// The nights and settings, both ways (NightStore.sync): the body is {since, changes}.
  public static func sync(_ p: Pairing, body: Data) -> URLRequest { request(p, "POST", "api/sync", body) }

  /// When the app stops working, so the server can remind before it does.
  public static func status(_ p: Pairing, expires: Date?, build: String) -> URLRequest {
    let body: [String: Any] = ["expires": expires.map { Int64($0.timeIntervalSince1970 * 1000) } as Any? ?? NSNull(), "build": build]
    return request(p, "POST", "api/devices/status", try! JSONSerialization.data(withJSONObject: body))
  }
}

/// The night logs in Documents that the server has not taken yet go up when the app can: after a
/// night, and whenever it opens. A log is saved every minute under one name, so what is remembered
/// is each name *with its version* (when it was written): a log written again goes up again.
/// The ledger keeps apart the versions the server confirmed (2xx), which alone may be deleted once
/// old, and those it refused for good (a 4xx but 401, 408, 429), which are not sent again but are
/// kept, being the only copy. Anything else (401: pair again; 408, 429, 5xx, no answer) is tried
/// next time, and all the rest once one gets no answer. Versions of files no longer there are forgotten.
public struct UploadLedger: Codable, Equatable, Sendable {
  public var taken: Set<String> = []
  public var refused: Set<String> = []
  public init() {}
}

public enum Uploader {
  public static func run(files: [(name: String, version: String)], ledger: inout UploadLedger, send: (String) async -> Int) async -> Int {
    var ok = 0
    let keys = Dictionary(files.map { ($0.name, "\($0.name)@\($0.version)") }, uniquingKeysWith: { a, _ in a })
    ledger.taken.formIntersection(keys.values); ledger.refused.formIntersection(keys.values)
    for (name, key) in keys.sorted(by: { $0.key < $1.key }) where name.hasSuffix(".json") && !ledger.taken.contains(key) && !ledger.refused.contains(key) {
      let code = await send(name)
      if code == 0 { break }   // no answer: the server is not there, the rest wait for next time
      if (200..<300).contains(code) { ledger.taken.insert(key); ok += 1 }
      else if (400..<500).contains(code) && ![401, 408, 429].contains(code) { ledger.refused.insert(key) }
    }
    return ok
  }

  /// Logs to delete: the server confirmed it has them (this very version), and they are older than
  /// `keepDays`. About 1 MB a night; one the server never took, or refused, stays, however old.
  public static func old(files: [(name: String, version: String, modified: Date)], taken: Set<String>, now: Date, keepDays: Double = 30) -> [String] {
    files.filter { taken.contains("\($0.name)@\($0.version)") && now.timeIntervalSince($0.modified) > keepDays * 86400 }.map(\.name)
  }
}
