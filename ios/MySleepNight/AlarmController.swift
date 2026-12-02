import AlarmKit
import SwiftUI

/// The alarm is the system's (AlarmKit): it rings on the lock screen, through silent mode and Focus,
/// with Stop and Snooze there, and it rings even if iOS has closed this app in the night. The app
/// sets it for the wake time when the night starts; in the smart window it brings it forward to now.
/// The sound is the app's piano with its rise in the file (alarm-rise.wav, from scripts/make-alarm-rise.py):
/// the system plays it at full volume from the first instant, so it starts near silence by itself.
@MainActor final class AlarmController: ObservableObject, AlarmScheduler {
  typealias Phase = AlarmPhase
  @Published private(set) var phase: Phase = .none
  @Published private(set) var allowed: Bool?
  /// Each change of phase, as AlarmKit reports it (the engine follows the morning with it).
  var onPhase: ((Phase, Phase) -> Void)?
  var log: (String, [String: Any]) -> Void = { _, _ in }

  // one alarm of ours at a time, so a reschedule replaces it
  private let id = UUID(uuidString: "5B1D7E0A-3C2F-4E8B-9A61-6D0C2F8E4B17")!
  private let manager = AlarmManager.shared
  private var watching: Task<Void, Never>?

  init() {
    // known at once, so the evening screen can say so before the night starts
    switch manager.authorizationState {
    case .authorized: allowed = true
    case .denied: allowed = false
    default: allowed = nil
    }
    watch()
  }

  func ask() async -> Bool {
    if manager.authorizationState == .authorized { allowed = true; return true }
    let state = try? await manager.requestAuthorization()
    allowed = state == .authorized
    log("alarm-permission", ["state": "\(String(describing: state))"])
    return allowed == true
  }

  /// Ours set for `at`, replacing the one there was (AlarmKeeper decides when, and what is put back).
  func allowed() async -> Bool { await ask() }
  func schedule(at date: Date) async throws {
    let attributes = AlarmAttributes<NightAlarm>(
      presentation: AlarmPresentation(alert: .init(
        title: "Good morning",
        stopButton: AlarmButton(text: "Stop", textColor: .white, systemImageName: "sun.max.fill"),
        secondaryButton: AlarmButton(text: "Snooze", textColor: .white, systemImageName: "zzz"),
        secondaryButtonBehavior: .countdown)),
      tintColor: Theme.accent)
    try? manager.cancel(id: id)
    let config = AlarmManager.AlarmConfiguration(
      countdownDuration: Alarm.CountdownDuration(preAlert: nil, postAlert: Double(AlarmPlan.snoozeMinutes) * 60),
      schedule: .fixed(date), attributes: attributes, sound: .named("alarm-rise.wav"))
    do { _ = try await manager.schedule(id: id, configuration: config) }
    catch { log("alarm-failed", ["error": "\(error)", "at": Int64(date.timeIntervalSince1970 * 1000)]); throw error }
    phase = .set
    log("alarm-set", ["at": Int64(date.timeIntervalSince1970 * 1000)])
  }

  func cancel() {
    try? manager.cancel(id: id)
    if phase != .none { log("alarm-cancelled", [:]) }
    phase = .none
  }

  func stop() { try? manager.stop(id: id) }
  func snooze() { try? manager.countdown(id: id) }

  private func watch() {
    watching = Task { [weak self] in
      guard let updates = self?.manager.alarmUpdates else { return }
      for await alarms in updates {
        guard let self else { return }
        let ours = alarms.first { $0.id == self.id }
        let was = self.phase
        switch ours?.state {
        case .alerting?: self.phase = .ringing
        case .countdown?: self.phase = .snoozed
        case .scheduled?, .paused?: self.phase = .set
        case nil: self.phase = .none
        @unknown default: break
        }
        if self.phase != was { self.log("alarm-" + "\(self.phase)", [:]); self.onPhase?(was, self.phase) }
      }
    }
  }
}
