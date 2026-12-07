import Testing
import Foundation
@testable import NightKit

// The nights and settings on the phone, and their sync with the server (POST /api/sync): that
// the store drives the sync's rules right, against a stand-in server.
@Suite struct NightStoreTests {
  let t0 = Date(timeIntervalSince1970: 1000)
  func night(_ id: String, q: Double? = nil, asleep: Double? = nil) -> NightRecord {
    var n = NightRecord(id: id); n.asleepMin = asleep; if let q { n.extra["q"] = .number(q) }; return n
  }

  /// A server that answers with `reply` and remembers what it was sent.
  final class Server: @unchecked Sendable { var got: [[String: Any]] = []; var status = 200; var reply = #"{"rev":0,"changes":[]}"#
    func send(_ body: Data) async -> (status: Int, body: Data) {
      got.append((try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:])
      return (status, Data(reply.utf8))
    }
    var changes: [[String: Any]] { got.last?["changes"] as? [[String: Any]] ?? [] }
  }

  @Test func startsEmptyWithDefaultSettings() {
    let s = NightStore()
    #expect(s.state.nights.isEmpty && s.settings.wake == "06:45" && s.dirtyCount == 0)
  }

  @Test func aSavedNightGoesUpAndIsCleanAfterwards() async throws {
    let s = NightStore(), server = Server()
    s.saveNight(night("2026-10-29", asleep: 400), now: t0)
    #expect(s.dirtyCount == 1)
    server.reply = #"{"rev":5,"changes":[]}"#
    #expect(await s.sync(now: t0, send: server.send) == .synced)
    let sent = try #require(server.changes.first)
    #expect(server.got[0]["since"] as? Int == 0)
    #expect(sent["kind"] as? String == "night" && sent["id"] as? String == "2026-10-29" && sent["ts"] as? Int == 1_000_000)
    #expect((sent["data"] as? [String: Any])?["asleepMin"] as? Int == 400)
    #expect(s.dirtyCount == 0 && s.state.rev == 5)
    // the next sync asks from where this one ended, and sends nothing
    _ = await s.sync(now: t0, send: server.send)
    #expect(server.got[1]["since"] as? Int == 5 && server.changes.isEmpty)
  }

  @Test func nightsFromTheServerAreMergedAndANewerLocalEditStays() async {
    let s = NightStore(), server = Server()
    s.saveNight(night("a", q: 3), now: Date(timeIntervalSince1970: 200))
    server.reply = #"""
    {"rev":9,"changes":[{"kind":"night","id":"a","ts":100000,"rev":8,"deleted":false,"data":{"id":"a","q":1}},
                        {"kind":"night","id":"b","ts":100,"rev":9,"deleted":false,"data":{"id":"b","q":5}}]}
    """#
    _ = await s.sync(now: t0, send: server.send)
    #expect(s.state.nights["a"]?.extra["q"] == .number(3))   // the local edit (ts 200000) is newer than the server's (100000)
    #expect(s.state.nights["b"]?.extra["q"] == .number(5))
  }

  @Test func aDeletedNightGoesUpAsADeletionAndIsGoneFromTheScreens() async throws {
    let s = NightStore(), server = Server()
    s.saveNight(NightRecord(log: Fixtures.shortLog()), now: t0)
    #expect(s.report("2026-10-29") != nil)
    s.deleteNight("2026-10-29", now: t0.addingTimeInterval(5))
    #expect(s.report("2026-10-29") == nil)
    #expect(s.journal(MonthID(year: 2026, month: 9), selected: nil, now: t0)?.selected == nil)
    _ = await s.sync(now: t0, send: server.send)
    let sent = try #require(server.changes.first)
    #expect(sent["deleted"] as? Bool == true && sent["data"] == nil)
  }

  @Test func anEditMadeWhileTheSyncIsOutStaysToSend() async {
    let s = NightStore(), server = Server()
    s.saveNight(night("a", q: 1), now: t0)
    let r = await s.sync(now: t0) { body in
      s.saveNight(self.night("a", q: 2), now: self.t0.addingTimeInterval(9))
      return await server.send(body)
    }
    #expect(r == .synced && s.dirtyCount == 1)
  }

  @Test func offlineRefusedAndUnreadableKeepTheEditsAndSayWhy() async {
    let s = NightStore(), server = Server()
    s.saveNight(night("a"), now: t0)
    server.status = 0
    #expect(await s.sync(now: t0, send: server.send) == .offline)
    server.status = 502
    #expect(await s.sync(now: t0, send: server.send) == .offline)    // Tailscale up, the API behind it not
    server.status = 401
    #expect(await s.sync(now: t0, send: server.send) == .unauthorized)
    server.status = 500
    #expect(await s.sync(now: t0, send: server.send) == .failed(500))
    server.status = 200; server.reply = "<html>a proxy's page</html>"
    #expect(await s.sync(now: t0, send: server.send) == .failed(-1))
    #expect(s.dirtyCount == 1)
  }

  @Test func settingsAreMergedStampedAndGoUp() async {
    let s = NightStore(), server = Server()
    s.change(now: t0) { $0.wake = "07:00" }
    #expect(s.settings.wake == "07:00" && s.settings.bedtime == "23:00" && s.settings.ts == 1_000_000)
    _ = await s.sync(now: t0, send: server.send)
    #expect(server.changes.first?["kind"] as? String == "settings")
    #expect((server.changes.first?["data"] as? [String: Any])?["wake"] as? String == "07:00")
  }

  // The phone and the server's revision (the fixes of 2026-11-22/23 as tests).
  @Test func aServerBehindThePhoneRestoredFromABackupGetsEveryNightAgain() async {
    let s = NightStore(), server = Server()
    s.saveNight(night("a"), now: t0); s.saveNight(night("b"), now: t0)
    server.reply = #"{"rev":40,"changes":[]}"#
    _ = await s.sync(now: t0, send: server.send)
    #expect(s.dirtyCount == 0)
    // data/ put back from a backup: the server is at 12 and has neither night
    server.reply = #"{"rev":12,"changes":[]}"#
    _ = await s.sync(now: t0, send: server.send)
    #expect(s.state.rev == 12 && s.dirtyCount == 2)
    server.reply = #"{"rev":14,"changes":[]}"#
    _ = await s.sync(now: t0, send: server.send)
    #expect(Set(server.changes.compactMap { $0["id"] as? String }) == ["a", "b"])
    #expect(s.dirtyCount == 0)
  }

  // The same, with C sent in the very request that finds the server put back (audit 2026-12-02): C
  // brings the server's rev level with the phone's (5), or past it (8). The server says it was
  // behind (api/server.js "restored"); the phone then sends everything: A, the deletion, the settings.
  @Test(arguments: [5, 8]) func aServerPutBackSaysSoThoughTheBatchBringsItsRevLevelOrPast(rev: Int) async {
    let s = NightStore(), server = Server()
    s.saveNight(night("A"), now: t0); s.deleteNight("D", now: t0); s.change(now: t0) { $0.wake = "06:30" }
    server.reply = #"{"rev":5,"changes":[]}"#
    _ = await s.sync(now: t0, send: server.send)
    #expect(s.dirtyCount == 0 && s.state.rev == 5)
    s.saveNight(night("C"), now: t0)
    server.reply = #"{"rev":\#(rev),"restored":true,"changes":[{"kind":"night","id":"C","ts":1000000,"rev":\#(rev),"deleted":false,"data":{"id":"C"}}]}"#
    _ = await s.sync(now: t0, send: server.send)
    #expect(server.changes.map { $0["id"] as? String } == ["C"])
    #expect(s.state.rev == rev)
    server.reply = #"{"rev":\#(rev + 3),"changes":[]}"#
    _ = await s.sync(now: t0, send: server.send)
    let sent = Dictionary(server.changes.map { ($0["id"] as? String ?? "", $0) }, uniquingKeysWith: { a, _ in a })
    #expect(Set(sent.keys).isSuperset(of: ["A", "D", "main"]))
    #expect(sent["D"]?["deleted"] as? Bool == true)
    #expect(s.dirtyCount == 0)
  }

  @Test func aPhoneBehindTheServerTakesWhatItHasNotSeen() async {
    let s = NightStore(), server = Server()
    server.reply = #"{"rev":30,"changes":[{"kind":"night","id":"x","ts":5,"rev":30,"deleted":false,"data":{"id":"x","asleepMin":300}},{"kind":"night","id":"y","ts":6,"rev":29,"deleted":true,"data":null}]}"#
    _ = await s.sync(now: t0, send: server.send)
    #expect(server.got[0]["since"] as? Int == 0)
    #expect(s.state.nights["x"]?.asleepMin == 300 && s.state.nights["y"]?.deleted == true)
    #expect(s.state.rev == 30 && s.dirtyCount == 0)
    #expect(s.report("y") == nil && s.report("x") != nil)
  }

  /// Two writes racing: the same night edited here while the server sends an older and a newer edit of it.
  @Test func racingWritesTheNewerEditWinsOnBothSides() async {
    let s = NightStore(), server = Server()
    s.saveNight(night("a", q: 1), now: Date(timeIntervalSince1970: 100))
    server.reply = #"{"rev":3,"changes":[{"kind":"night","id":"a","ts":150000,"rev":3,"deleted":false,"data":{"id":"a","q":9}}]}"#
    _ = await s.sync(now: t0) { body in
      s.saveNight(self.night("a", q: 2), now: Date(timeIntervalSince1970: 200))   // edited again while the request is out
      return await server.send(body)
    }
    #expect(s.state.nights["a"]?.extra["q"] == .number(2) && s.dirtyCount == 1)   // the server's 150000 is older than 200000
    server.reply = #"{"rev":4,"changes":[{"kind":"night","id":"a","ts":300000,"rev":4,"deleted":false,"data":{"id":"a","q":7}}]}"#
    _ = await s.sync(now: t0, send: server.send)
    #expect(s.state.nights["a"]?.extra["q"] == .number(7))   // a newer edit from elsewhere wins here
  }

  @Test func theStateSurvivesTheFileAndAnUnreadableOneIsMovedAsideNotWrittenOver() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("store-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("nights.json")
    #expect(NightStore.load(from: url).state == NightState())   // no file: empty
    let s = NightStore()
    s.saveNight(NightRecord(log: Fixtures.shortLog()), now: t0)
    try s.write(to: url)
    let again = NightStore.load(from: url)
    #expect(again.state == s.state && again.dirtyCount == 1)
    try Data("{ broken".utf8).write(to: url)
    let broken = NightStore.load(from: url, now: t0)
    #expect(broken.dirtyCount == 0)
    #expect(!FileManager.default.fileExists(atPath: url.path))
    #expect(try String(contentsOf: dir.appendingPathComponent("nights.unreadable-1000000.json"), encoding: .utf8) == "{ broken")
  }

  // The times as the sheet shows them (HH:MM) sent back unchanged (audit 2026-12-02: the stored
  // times carry seconds, so they did not match, and the night was counted again from bed to wake: 390
  // asleep became 450, stamped and sent). Unchanged: the night, its ts and dirty stay as they were.
  // A field really changed keeps the others' exact times; a blank fell-asleep is no sleep.
  @Test func theTimesSentBackUnchangedChangeNothing() async {
    let s = NightStore(), server = Server()
    var n = NightRecord(id: "2026-10-29")
    n.bed = at(29, 23, 0) + 4321; n.on = at(29, 23, 30) + 12345; n.wake = at(30, 7, 0) + 5678; n.asleepMin = 390; n.awakeMin = 60
    s.saveNight(n, now: t0)
    _ = await s.sync(now: t0, send: server.send)
    let before = s.state
    #expect(s.correct("2026-10-29", bed: "23:00", on: "23:30", wake: "07:00", now: t0.addingTimeInterval(60)) == nil)
    #expect(s.state == before && s.dirtyCount == 0)

    #expect(s.correct("2026-10-29", bed: "23:00", on: "23:30", wake: "07:30", now: t0.addingTimeInterval(60)) == nil)
    let c = s.state.nights["2026-10-29"]
    #expect(c?.bed == n.bed && c?.on == n.on && c?.wake == at(30, 7, 30))
    #expect(c?.asleepMin == 8 * 60 - 60 && s.dirtyCount == 1)

    #expect(s.correct("2026-10-29", bed: "23:00", on: "", wake: "07:30", now: t0.addingTimeInterval(120)) == nil)
    #expect(s.state.nights["2026-10-29"]?.on == nil && s.state.nights["2026-10-29"]?.asleepMin == 0)
  }

  // Durable saves (audit 2026-12-02): nothing is taken as done before the store is saved, and an
  // empty store is never written over a file that could not be read.
  struct Folder {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("durable-\(UUID().uuidString)")
    var url: URL { dir.appendingPathComponent("nights.json") }
    var logs: URL { dir.appendingPathComponent("Documents") }
    init() throws { try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true) }
    func bytes() throws -> Data { try Data(contentsOf: url) }
  }
  struct DiskFull: Error {}

  // a file that is there but cannot be read for a while (on the iPhone, before the first unlock) is not
  // taken for no file, nor moved aside: nothing is written over it, and once readable it is the store
  @Test func aFileBrieflyUnreadableIsNeitherWrittenOverNorMovedAside() throws {
    let f = try Folder(); defer { try? FileManager.default.removeItem(at: f.dir) }
    let before = NightStore(); before.saveNight(night("2026-11-30", asleep: 400), now: t0)
    try before.write(to: f.url)
    let original = try f.bytes()
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: f.url.path)
    let locked = NightStore.load(from: f.url, now: t0)
    #expect(throws: (any Error).self) { try locked.write(to: f.url) }
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: f.url.path)
    #expect(try f.bytes() == original)
    locked.reopen(from: f.url, now: t0)   // the app back in front, the phone unlocked
    #expect(locked.state.nights["2026-11-30"]?.asleepMin == 400)
    try locked.write(to: f.url)
  }

  // a broken file whose place aside is taken: it stays where it is, and nothing is written over it
  @Test func aBrokenFileThatCannotBeMovedAsideIsNotWrittenOver() throws {
    let f = try Folder(); defer { try? FileManager.default.removeItem(at: f.dir) }
    try Data("{ broken".utf8).write(to: f.url)
    try Data("an earlier one".utf8).write(to: f.dir.appendingPathComponent("nights.unreadable-1000000.json"))
    let s = NightStore.load(from: f.url, now: t0)
    s.saveNight(night("2026-12-01"), now: t0)
    #expect(throws: (any Error).self) { try s.write(to: f.url) }
    #expect(try f.bytes() == Data("{ broken".utf8))
    #expect(try Data(contentsOf: f.dir.appendingPathComponent("nights.unreadable-1000000.json")) == Data("an earlier one".utf8))
  }

  // a night log taken in, the save failing: the log is not marked done, so the app opened again takes
  // it in again, and saves it
  @Test func aLogIsMarkedTakenInOnlyOnceTheNightIsSaved() throws {
    let f = try Folder(); defer { try? FileManager.default.removeItem(at: f.dir) }
    try logData(Fixtures.shortLog()).write(to: f.logs.appendingPathComponent("2026-10-29_1.json"))
    var seen = Set<String>()
    let s = NightStore.load(from: f.url, now: t0)
    s.takeInLogs(in: f.logs, seen: &seen, now: t0) { throw DiskFull() }
    #expect(seen.isEmpty)
    // the app again: nothing was saved, the log is taken in again
    let again = NightStore.load(from: f.url, now: t0)
    #expect(again.state.nights.isEmpty)
    again.takeInLogs(in: f.logs, seen: &seen, now: t0) { try again.write(to: f.url) }
    #expect(seen.count == 1)
    #expect(NightStore.load(from: f.url, now: t0).state.nights.count == 1)
  }

  // the app looks for logs at every sync (a minute apart while open): with nothing new it does not
  // write the whole state (2 MB a year) on the main thread again
  @Test func noNewLogNoSave() throws {
    let f = try Folder(); defer { try? FileManager.default.removeItem(at: f.dir) }
    try logData(Fixtures.shortLog()).write(to: f.logs.appendingPathComponent("2026-10-29_1.json"))
    var seen = Set<String>(), saves = 0
    let s = NightStore.load(from: f.url, now: t0)
    s.takeInLogs(in: f.logs, seen: &seen, now: t0) { saves += 1 }
    s.takeInLogs(in: f.logs, seen: &seen, now: t0) { saves += 1 }
    #expect(saves == 1)
    #expect(s.state.nights.count == 1)
  }

  // the alarm kept in UserDefaults before the settings synced: its keys go only once it is saved
  @Test func theOldAlarmIsForgottenOnlyOnceSaved() throws {
    let f = try Folder(); defer { try? FileManager.default.removeItem(at: f.dir) }
    let suite = "durable-\(UUID().uuidString)", d = try #require(UserDefaults(suiteName: suite))
    defer { d.removePersistentDomain(forName: suite) }
    d.set(6, forKey: "wakeHour"); d.set(30, forKey: "wakeMinute"); d.set(false, forKey: "smart")
    let s = NightStore.load(from: f.url, now: t0)
    s.adoptLegacyAlarm(from: d) { throw DiskFull() }
    #expect(d.object(forKey: "wakeHour") as? Int == 6 && d.object(forKey: "smart") as? Bool == false)
    let again = NightStore.load(from: f.url, now: t0)
    again.adoptLegacyAlarm(from: d) { try again.write(to: f.url) }
    #expect(d.object(forKey: "wakeHour") == nil)
    #expect(NightStore.load(from: f.url, now: t0).settings.wake == "06:30")
  }

  // Pairing again with another profile (audit 2026-12-02: the night not yet sent, and the log not yet
  // uploaded, went up into the new profile, from the old one's rev). Each profile's nights, rev and
  // logs are its own; the other's wait on the shelf until it is paired again.
  struct Phone {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("profiles-\(UUID().uuidString)")
    var shelf: URL { dir.appendingPathComponent("profiles") }
    var logs: URL { dir.appendingPathComponent("Documents") }
    init() throws { try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true) }
    func log(_ name: String) throws { try Data("{}".utf8).write(to: logs.appendingPathComponent(name)) }
    func has(_ name: String) -> Bool { FileManager.default.fileExists(atPath: logs.appendingPathComponent(name).path) }
  }
  let a = Pairing(server: URL(string: "https://sleep.example.test:8443")!, token: String(repeating: "a", count: 32), profile: "profileA")
  let b = Pairing(server: URL(string: "https://sleep.example.test:8443")!, token: String(repeating: "b", count: 32), profile: "profileB")

  @Test func anotherProfileOnTheSameServerGetsNoneOfThisOnesNightsRevOrLogs() async throws {
    let phone = try Phone(); defer { try? FileManager.default.removeItem(at: phone.dir) }
    let s = NightStore(), server = Server()
    try s.use(a, shelf: phone.shelf, logs: phone.logs)
    server.reply = #"{"rev":7,"changes":[]}"#
    _ = await s.sync(now: t0, send: server.send)
    s.saveNight(night("2026-12-01", asleep: 400), now: t0)   // not sent yet: offline
    try phone.log("2026-12-01_1.json")                       // not uploaded yet
    try s.use(b, shelf: phone.shelf, logs: phone.logs)
    server.reply = #"{"rev":3,"changes":[]}"#
    _ = await s.sync(now: t0, send: server.send)
    #expect(server.got.last?["since"] as? Int == 0)
    #expect(server.changes.isEmpty)
    #expect(s.state.nights.isEmpty && s.state.rev == 3)
    #expect(!phone.has("2026-12-01_1.json"))   // not there for the uploader to send as B's
    // A again: what it had not sent is still to send, from where it was, and its log is back
    try s.use(a, shelf: phone.shelf, logs: phone.logs)
    #expect(s.state.rev == 7 && s.dirtyCount == 1 && s.state.nights["2026-12-01"]?.asleepMin == 400)
    #expect(phone.has("2026-12-01_1.json"))
    try s.use(b, shelf: phone.shelf, logs: phone.logs)
    #expect(s.state.rev == 3 && s.state.nights.isEmpty)
  }

  @Test func aNewTokenForTheSameProfileKeepsEverything() async throws {
    let phone = try Phone(); defer { try? FileManager.default.removeItem(at: phone.dir) }
    let s = NightStore(), server = Server()
    try s.use(a, shelf: phone.shelf, logs: phone.logs)
    server.reply = #"{"rev":7,"changes":[]}"#
    _ = await s.sync(now: t0, send: server.send)
    s.saveNight(night("2026-12-01", asleep: 400), now: t0)
    try phone.log("2026-12-01_1.json")
    let renewed = Pairing(server: a.server, token: String(repeating: "c", count: 32), profile: a.profile)
    try s.use(renewed, shelf: phone.shelf, logs: phone.logs)
    #expect(s.state.rev == 7 && s.dirtyCount == 1 && phone.has("2026-12-01_1.json"))
  }

  // the nights on a phone paired before links named the profile are that profile's, once it does
  @Test func nightsFromBeforeProfilesAreClaimedByTheFirstProfileOnThatServer() throws {
    let phone = try Phone(); defer { try? FileManager.default.removeItem(at: phone.dir) }
    let s = NightStore()
    s.saveNight(night("2026-11-30"), now: t0)
    try s.use(Pairing(server: a.server, token: a.token), shelf: phone.shelf, logs: phone.logs)
    try s.use(a, shelf: phone.shelf, logs: phone.logs)
    #expect(s.state.nights["2026-11-30"] != nil && s.state.owner == a.owner)
    try s.use(b, shelf: phone.shelf, logs: phone.logs)   // a profile already named: not claimed again
    #expect(s.state.nights.isEmpty)
  }

  // A's sync still out when B is paired: its answer is not B's
  @Test func aLateAnswerForTheProfileBeforeIsDropped() async throws {
    let phone = try Phone(); defer { try? FileManager.default.removeItem(at: phone.dir) }
    let s = NightStore()
    try s.use(a, shelf: phone.shelf, logs: phone.logs)
    s.saveNight(night("2026-12-01"), now: t0)
    let result = await s.sync(now: t0) { _ in
      try? s.use(self.b, shelf: phone.shelf, logs: phone.logs)
      return (200, Data(#"{"rev":9,"changes":[{"kind":"night","id":"x","ts":5,"rev":9,"deleted":false,"data":{"id":"x","asleepMin":300}}]}"#.utf8))
    }
    #expect(result != .synced)
    #expect(s.state.owner == b.owner && s.state.rev == 0 && s.state.nights.isEmpty && s.dirtyCount == 0)
    try s.use(a, shelf: phone.shelf, logs: phone.logs)
    #expect(s.state.rev == 0 && s.dirtyCount == 1)   // A's night not confirmed: still to send
  }

  // the server takes 1000 changes at most (api/server.js): after a restored backup the phone sends
  // every night again, so a phone with more nights than that sends them a few hundred at a time
  @Test func manyChangesGoUpInBatchesTheServerTakes() async {
    let s = NightStore(), server = Server()
    for i in 0..<1200 { s.saveNight(night("n\(i)"), now: t0) }
    #expect(await s.sync(now: t0, send: server.send) == .synced)
    #expect(server.got.count == 3)
    #expect(server.got.allSatisfy { ($0["changes"] as? [Any])?.count ?? 0 <= NightStore.batch })
    #expect(s.dirtyCount == 0)
  }

  /// The state file the JavaScript store wrote (user, the nights with nulls): read as it is.
  @Test func aStateFileWrittenByTheJavaScriptStoreIsRead() throws {
    let old = #"{"user":null,"nights":{"2026-10-29":{"id":"2026-10-29","bed":1793311200000,"on":null,"wake":1793322000000,"asleepMin":0,"ts":5,"source":"native","timeline":{"start":1793311200000,"states":"ww","events":"..","db":[30,null]}},"2026-10-28":{"id":"2026-10-28","deleted":true,"ts":4}},"settings":{"bedtime":"23:00","wake":"06:45","alarm":true,"smart":false,"remind":true,"tz":"Europe/Budapest","ts":3},"rev":7,"dirty":{"night:2026-10-29":true},"lastSynced":99}"#
    let s = try JSONDecoder().decode(NightState.self, from: Data(old.utf8))
    #expect(s.nights.count == 2 && s.nights["2026-10-29"]?.on == nil && s.nights["2026-10-29"]?.timeline?.db == [30, nil])
    #expect(s.nights["2026-10-28"]?.deleted == true && s.settings.smart == false && s.settings.ts == 3)
    #expect(s.rev == 7 && s.dirty == ["night:2026-10-29": true] && s.lastSynced == 99)
  }

  @Test func aFinishedLogBecomesTheNightOnceAndGoesUp() throws {
    let s = NightStore()
    let log = try logData(Fixtures.shortLog())
    #expect(s.takeIn(log: log, now: t0))
    #expect(s.dirtyCount == 1)
    let n = try #require(s.state.nights["2026-10-29"])
    #expect(n.source == "native" && n.asleepMin == 165.5)
    #expect(!s.takeIn(log: log, now: t0))   // the same log again: nothing new
    var unfinished = Fixtures.shortLog(); unfinished.final = false
    #expect(!s.takeIn(log: try logData(unfinished), now: t0))
    #expect(!s.takeIn(log: Data("not json".utf8), now: t0))
    #expect(s.dirtyCount == 1)
  }

  /// A log as Night.json writes it (the app's own format), from a NightLog.
  func logData(_ l: NightLog) throws -> Data {
    let n = Night(start: Int64(l.start), night: l.night, env: ["app": "native"])
    for i in l.samples.db.indices { n.append(db: l.samples.db[i] ?? .nan, low: l.samples.low?[i] ?? 0, mid: l.samples.mid?[i] ?? 0, vr: l.samples.vr?[i] ?? 0, at: l.samples.at?[i] ?? 0) }
    for e in l.events { n.log(e.type, e.data.mapValues { v -> Any in v.number ?? v.string ?? 0 }, at: Int64(l.start + e.ms)) }
    return try n.json(final: l.final ?? false)
  }

  @Test func timesCorrectedByHandAreCountedAndImpossibleOnesRefused() throws {
    let s = NightStore()
    s.saveNight(NightRecord(log: Fixtures.shortLog()), now: t0)
    // falling asleep before going to bed: said, nothing saved
    #expect(s.correct("2026-10-29", bed: "22:00", on: "21:00", wake: "00:45", now: t0) == "Falling asleep has to be between going to bed and waking up.")
    #expect(s.correct("2026-10-29", bed: "", on: "", wake: "00:45", now: t0) != nil)
    #expect(s.correct("2030-01-01", bed: "22:00", on: "", wake: "06:00", now: t0) == "This night is gone.")
    // 22:20 to 00:45 is 145 min, none of it awake
    #expect(s.correct("2026-10-29", bed: "22:00", on: "22:20", wake: "00:45", now: t0.addingTimeInterval(5)) == nil)
    let n = try #require(s.state.nights["2026-10-29"])
    #expect(n.asleepMin == 145 && n.ts == 1_005_000)
    #expect(s.dirtyCount == 1)
  }
}
