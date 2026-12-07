import Foundation

/// The nights and settings on the phone (NightState), saved as a file, and their sync with the
/// server (POST /api/sync, by the rules in Sync.swift). The app holds it, saves it and does the HTTP.
public final class NightStore {
  public enum SyncResult: Equatable, Sendable { case synced, offline, unauthorized, failed(Int) }

  public internal(set) var state: NightState

  public init(state: NightState = NightState()) { self.state = state }

  /// The file the store came from is there but could not be read (on the iPhone, before the first
  /// unlock), or is broken and could not be moved aside: `write` refuses, so nothing is written over
  /// it, until `reopen` reads it.
  public private(set) var keepsOff = false
  public struct WouldOverwrite: Error {}

  /// The state saved at `url`; none: an empty one. A broken file is moved aside
  /// (nights.unreadable-<ms>.json), never written over: the store starts empty and the next sync
  /// brings the server's nights back. One that cannot be read for now is left be (keepsOff).
  public static func load(from url: URL, now: Date = Date()) -> NightStore {
    let s = NightStore(); s.reopen(from: url, now: now); return s
  }

  /// `load` again, into this store: when the file could not be read before.
  public func reopen(from url: URL, now: Date = Date()) {
    state = NightState(); keepsOff = false
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    guard let data = try? Data(contentsOf: url) else { keepsOff = true; return }
    if let state = try? JSONDecoder().decode(NightState.self, from: data) { self.state = state; return }
    let aside = url.deletingLastPathComponent().appendingPathComponent("nights.unreadable-\(Int64(Clock.ms(now))).json")
    do { try FileManager.default.moveItem(at: url, to: aside) } catch { keepsOff = true }
  }

  public func write(to url: URL) throws {
    guard !keepsOff else { throw WouldOverwrite() }
    try JSONEncoder().encode(state).write(to: url, options: .atomic)
  }

  /// The phone paired with `p`: the nights here become `p.owner`'s. Another profile's state (nights,
  /// rev, what it has not sent) and its night logs in `logs` go on the shelf, and this one's come
  /// back from it, so neither sees, sends or uploads the other's. A new token for the same profile
  /// changes nothing; nights from before links named the profile are claimed by the first one that does.
  /// ponytail: a night recording while the phone is paired elsewhere keeps writing its log into `logs`,
  /// so it goes to the new profile; pairing mid-night is not a thing done.
  public func use(_ p: Pairing, shelf: URL, logs: URL) throws {
    guard let current = state.owner, current != p.owner else { state.owner = p.owner; return }
    if current == p.server.absoluteString + "#" { state.owner = p.owner; return }   // paired before profiles
    let fm = FileManager.default
    let out = shelf.appendingPathComponent(Self.folder(current)), back = shelf.appendingPathComponent(Self.folder(p.owner))
    try fm.createDirectory(at: out.appendingPathComponent("logs"), withIntermediateDirectories: true)
    let next = try (try? Data(contentsOf: back.appendingPathComponent("nights.json"))).map { try JSONDecoder().decode(NightState.self, from: $0) } ?? NightState()
    try write(to: out.appendingPathComponent("nights.json"))
    for name in try fm.contentsOfDirectory(atPath: logs.path) where name.hasSuffix(".json") {
      let to = out.appendingPathComponent("logs").appendingPathComponent(name)
      try? fm.removeItem(at: to)   // an older copy of the same log
      try fm.moveItem(at: logs.appendingPathComponent(name), to: to)
    }
    let shelved = back.appendingPathComponent("logs")
    for name in (try? fm.contentsOfDirectory(atPath: shelved.path)) ?? [] where !fm.fileExists(atPath: logs.appendingPathComponent(name).path) {
      try fm.moveItem(at: shelved.appendingPathComponent(name), to: logs.appendingPathComponent(name))
    }
    state = next
    state.owner = p.owner
  }

  static func folder(_ owner: String) -> String { owner.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "profile" }

  /// Entries edited here that the server has not confirmed.
  public var dirtyCount: Int { state.dirty.count }

  /// A night saved or replaced; it goes up on the next sync.
  public func saveNight(_ n: NightRecord, now: Date) { state.save(n, ts: Clock.ms(now)) }
  public func deleteNight(_ id: String, now: Date) { state.delete(id, ts: Clock.ms(now)) }

  /// A finished night log of the app's own (Night.json), made into the night it holds, unless that
  /// night is here already (NightRecord.takeIn). True: a night was added.
  @discardableResult
  public func takeIn(log: Data, now: Date) -> Bool {
    guard let log = try? JSONDecoder().decode(NightLog.self, from: log), let n = NightRecord.takeIn(log, nights: state.nights) else { return false }
    saveNight(n, now: now)
    return true
  }

  /// Every finished log in `dir` not looked at in this version (`seen`: name@ms): the night it holds,
  /// if the store has not got it (takeIn). `seen` becomes the versions there now (it does not grow).
  public func takeInLogs(in dir: URL, seen: inout Set<String>, now: Date, save: () throws -> Void) {
    let fm = FileManager.default
    var there = Set<String>()
    for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasSuffix(".json") {
      let url = dir.appendingPathComponent(name)
      guard let m = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else { continue }
      let key = "\(name)@\(Int64(m.timeIntervalSince1970 * 1000))"
      there.insert(key)
      if seen.contains(key) { continue }
      if let log = try? Data(contentsOf: url) { takeIn(log: log, now: now) }
    }
    // nothing new: no save (it is the whole state, on the main thread, at every sync)
    guard there != seen else { return }
    // remembered only once the nights are saved: else the app opened again would skip the log for good
    do { try save(); seen = there } catch {}
  }

  /// The alarm as the app kept it before the settings were synced (UserDefaults): taken in once.
  public func adoptLegacyAlarm(from d: UserDefaults, save: () throws -> Void) {
    guard d.object(forKey: "wakeHour") != nil else { return }
    let a = AlarmSettings(on: d.object(forKey: "alarmOn") as? Bool ?? true, smart: d.object(forKey: "smart") as? Bool ?? true,
                          hour: d.integer(forKey: "wakeHour"), minute: d.object(forKey: "wakeMinute") as? Int ?? 45)
    adopt(legacy: a)
    guard (try? save()) != nil else { return }   // kept until it is saved
    ["alarmOn", "smart", "wakeHour", "wakeMinute"].forEach(d.removeObject(forKey:))
  }

  /// A night's times put right by hand ("HH:MM"; `on` may be blank): the sleep is counted from them.
  /// The words to show when they cannot be (nothing is saved), nil when saved.
  @discardableResult
  public func correct(_ id: String, bed: String, on: String, wake: String, now: Date) -> String? {
    guard let n = state.nights[id], !n.isDeleted else { return "This night is gone." }
    switch n.corrected(bed: bed, on: on, wake: wake) {
    case .refused(let e): return e
    case .night(let c): saveNight(c, now: now); return nil
    case .unchanged: return nil   // not stamped, not sent
    }
  }

  /// Changes per request: the server takes 1000 at most and 4 MB (api/server.js).
  public static let batch = 400

  /// Push what was edited here, take what the server has that this has not, `batch` changes at a
  /// time until nothing is left. Edits made while a request is out stay to send. `send` does the
  /// HTTP: the status (0: no answer) and the body.
  public func sync(now: Date, send: (Data) async -> (status: Int, body: Data)) async -> SyncResult {
    while true {
      let before = state.dirty.count
      let (result, full) = await syncOnce(now: now, send: send)
      // a full batch: more may be waiting; none went clean: stop, not an endless loop
      guard result == .synced, full, !state.dirty.isEmpty, state.dirty.count < before else { return result }
    }
  }

  private func syncOnce(now: Date, send: (Data) async -> (status: Int, body: Data)) async -> (SyncResult, full: Bool) {
    let pushed = Array(state.pendingChanges().prefix(Self.batch)), owner = state.owner
    guard let request = try? JSONEncoder().encode(SyncBody(since: state.rev, changes: pushed)) else { return (.failed(-1), false) }
    let (status, body) = await send(request)
    // paired with another profile while the request was out: the answer is not for these nights
    guard state.owner == owner else { return (.failed(-2), false) }
    switch status {
    case 200..<300: break
    case 0, 502...504: return (.offline, false)          // no answer, or Tailscale up with the API behind it not
    case 401: return (.unauthorized, false)
    default: return (.failed(status), false)
    }
    guard let reply = try? JSONDecoder().decode(SyncAnswer.self, from: body) else { return (.failed(-1), false) }
    // the state as it is now, not as it was: it may have been edited while the request was out
    state.afterSync(rev: reply.rev, changes: reply.changes, pushed: pushed, now: Clock.ms(now), restored: reply.restored == true)
    return (.synced, pushed.count == Self.batch)
  }

  // What the screens show (Views.swift).
  public func report(_ id: String) -> ReportView? { state.reportView(id) }
  public func startMonth(now: Date) -> MonthID { state.startMonth(now: now) }
  public func journal(_ month: MonthID, selected: String?, now: Date) -> JournalView? { state.journalView(month, selected: selected, now: now) }
  public func trends(days: Int, now: Date) -> TrendsView? { state.trendsView(days: days, now: now) }
}

/// When to sync again while the app is open (seconds), after how the last one went; nil: not until
/// something changes (a refusal means the pairing is gone).
public enum SyncSchedule {
  public static func next(after result: NightStore.SyncResult) -> TimeInterval? {
    switch result {
    case .synced: 60
    case .offline, .failed: 30
    case .unauthorized: nil
    }
  }
}
