import Testing
import Foundation
@testable import NightKit

// What the screens show, from a store with a real night in it (the fixture's: 165.5 min asleep on
// 29 October 2026, made from its log).
@Suite struct ViewsTests {
  func store() -> NightStore { let s = NightStore(); s.saveNight(NightRecord(log: Fixtures.shortLog()), now: Date()); return s }
  let now = Date(timeIntervalSince1970: 1_793_340_000)   // 30 October 2026, morning

  @Test func aNightsReport() throws {
    let r = try #require(store().report("2026-10-29"))
    #expect(r.title == "Thu, Oct 29")
    #expect(r.facts.map(\.label) == ["asleep", "to fall asleep", "restful"])
    #expect(r.facts[0].value == "2h 46m")
    #expect(!r.blank && r.score > 0)
    #expect(r.times.bed.count == 5 && r.times.on.count == 5 && r.times.wake.count == 5)
    #expect(r.parts.first?.label == "Duration")
    #expect(r.timeline?.states.isEmpty == false && r.timeline?.db.isEmpty == false)
    #expect(r.sounds.first?.label == "Snoring")
    #expect(r.alarm?.hasPrefix("The alarm rang at") == true)
    #expect(r.diag.first == ReportView.Diag(label: "Recorded by", value: "mySleep", bad: false))
    #expect(store().report("2026-01-01") == nil)
  }

  @Test func aMonthOfNights() throws {
    let s = store()
    #expect(s.startMonth(now: now) == MonthID(year: 2026, month: 9))
    let j = try #require(s.journal(MonthID(year: 2026, month: 9), selected: nil, now: now))
    #expect(j.title == "October" && j.lead == 3 && j.days.count == 31 && j.canNext == false)
    #expect(j.days[28].id == "2026-10-29" && j.days[28].kind == .scored && j.days[28].score != nil)
    #expect(j.days[0].kind == .none)
    #expect(j.selected?.id == "2026-10-29" && j.selected?.headline == "2h 46m asleep")
    #expect(s.journal(MonthID(year: 2025, month: 11), selected: nil, now: now)?.sub == "No nights this month")
  }

  @Test func trends() throws {
    let t = try #require(store().trends(days: 7, now: now))
    #expect(t.empty == nil && t.label == "This week" && t.kpis?.count == 4)
    #expect(t.scores?.count == 1 && t.hours?.first?.value == 165.5 && t.target?.label == "23:00–06:45")
    #expect(NightStore().trends(days: 7, now: now)?.empty == "Trends start after a couple of nights.")
  }
}

/// The connection as the screens show it (audit 2026-12-02): the device status 200 and a log sent
/// earlier, but /api/sync answering 500 with an edit waiting, showed all well. The sync's own result
/// counts, with what waits and when the last sync was confirmed.
@Suite struct Connection {
  var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Budapest")!; return c }
  func t(_ h: Int, _ m: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: h, minute: m))! }

  @Test func theSyncRefusedWithAnEditWaitingIsNotAllWell() {
    let v = ConnectionView.make(upload: nil, lastUpload: t(6, 55), sync: .failed(500), lastSynced: t(6, 50), pending: 1, calendar: cal)
    #expect(!v.ok)
    #expect(v.detail.contains("500") && v.detail.contains("1 change to send") && v.detail.contains("last synced 06:50"))
  }

  @Test func signedOutAndUnreachableSaySo() {
    let out = ConnectionView.make(upload: nil, lastUpload: nil, sync: .unauthorized, lastSynced: t(6, 50), pending: 0, calendar: cal)
    #expect(!out.ok && out.detail.contains("scripts/pair.sh"))
    let off = ConnectionView.make(upload: nil, lastUpload: nil, sync: .offline, lastSynced: t(6, 50), pending: 2, calendar: cal)
    #expect(!off.ok && off.detail.contains("could not be reached") && off.detail.contains("2 changes to send") && off.detail.contains("last synced 06:50"))
  }

  @Test func allWellAgainAfterTheNextSync() {
    let v = ConnectionView.make(upload: nil, lastUpload: t(6, 55), sync: .synced, lastSynced: t(7, 10), pending: 0, calendar: cal)
    #expect(v.ok && v.detail == "Synced 07:10")
  }
}
