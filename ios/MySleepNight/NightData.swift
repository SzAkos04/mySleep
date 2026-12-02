import Foundation

/// The nights and settings on this phone (NightKit's NightStore, kept in Application Support) and
/// their sync with the server. After a night the app's own log becomes the night here; the screens
/// read from `store` and refresh when `version` changes.
@MainActor final class NightData: ObservableObject {
  @Published private(set) var version = 0
  @Published private(set) var syncResult: NightStore.SyncResult?
  @Published private(set) var lastSync: Date?
  @Published private(set) var settings = AppSettings()
  /// What came of scheduling the reminders (Notifier): shown in Settings.
  @Published var notify: NotifyStatus = .unknown
  let store: NightStore
  /// The pairing, for the sync that follows an edit (set by the app).
  var pairing: () -> Pairing? = { nil }
  private var pending: Task<Void, Never>?
  private let file: URL = {
    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("nights.json")
  }()

  /// Saves in order, off the main thread: a year of nights is 2 MB of JSON.
  private let writer = DispatchQueue(label: "nights.json")

  init() {
    if Demo.on { store = NightStore(state: .demo(now: Date())); return }
    store = NightStore.load(from: file)
    store.adoptLegacyAlarm(from: .standard) { try saveNow() }
    settings = store.settings
  }

  /// Paired with `p`: the nights here become its profile's, another's go on the shelf with their logs
  /// (NightStore.use). False: they could not be put aside, so the pairing must not go ahead.
  func use(_ p: Pairing) -> Bool {
    if Demo.on { return true }
    do { try store.use(p, shelf: file.deletingLastPathComponent().appendingPathComponent("profiles"), logs: NightEngine.documents) }
    catch { return false }
    persist()
    return true
  }

  /// A change to the settings, sent up a moment later (a run of edits is one sync).
  func change(_ edit: (inout AppSettings) -> Void) {
    store.change(now: Date(), edit)
    persist(); syncSoon()
  }

  func saveAlarm(_ a: AlarmSettings) { store.saveAlarm(a, now: Date()); persist(); syncSoon() }

  private func syncSoon() {
    pending?.cancel()
    pending = Task { try? await Task.sleep(for: .milliseconds(800)); if !Task.isCancelled { await refresh(pairing: pairing()) } }
  }

  /// When the app opens, comes back, and after a night: the app's own logs into nights, then the
  /// sync (without a pairing, only the first).
  func refresh(pairing: Pairing?) async {
    if !Demo.on {
      if store.keepsOff { store.reopen(from: file); settings = store.settings }   // readable now (unlocked)?
      var seen = Set(UserDefaults.standard.stringArray(forKey: "takenIn") ?? [])
      store.takeInLogs(in: NightEngine.documents, seen: &seen, now: Date()) { try saveNow() }
      UserDefaults.standard.set(Array(seen), forKey: "takenIn")
      version += 1
    }
    persist()
    guard let p = pairing else { return }
    let result = await store.sync(now: Date()) { body in
      do {
        let (data, res) = try await URLSession.shared.data(for: ServerAPI.sync(p, body: body))
        return ((res as? HTTPURLResponse)?.statusCode ?? 0, data)
      } catch { return (0, Data()) }
    }
    syncResult = result
    if result == .synced { lastSync = Date() }
    persist()
  }

  /// A night's times put right (HH:MM): nil when saved, else the words to show. Goes up on the next sync.
  func correct(_ id: String, bed: String, on: String, wake: String) -> String? {
    let error = store.correct(id, bed: bed, on: on, wake: wake, now: Date())
    persist(); syncSoon()
    return error
  }

  func delete(_ id: String) {
    store.deleteNight(id, now: Date())
    persist(); syncSoon()
  }

  /// What the screens say of the connection: the sync's result with the log upload's (ConnectionView).
  func connection(_ server: ServerLink) -> ConnectionView {
    ConnectionView.make(upload: server.problem, lastUpload: server.lastUpload, sync: syncResult,
                        lastSynced: store.state.lastSynced.map { Date(timeIntervalSince1970: $0 / 1000) }, pending: store.dirtyCount)
  }

  /// Waits for the saves still on their way.
  func flush() { writer.sync {} }

  /// Saved now, after the saves on their way: what is marked done only once saved waits for this.
  private func saveNow() throws {
    if Demo.on { return }
    try writer.sync { try store.write(to: file) }
  }

  private func persist() {
    let state = store.state, file = file
    // never over a file not yet read (NightStore.keepsOff)
    if !Demo.on && !store.keepsOff { writer.async { try? NightStore(state: state).write(to: file) } }
    settings = store.settings
    version += 1
  }
}
