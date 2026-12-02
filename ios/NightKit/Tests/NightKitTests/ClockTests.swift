import Testing
import Foundation
@testable import NightKit

@Suite struct ClockTests {
  @Test func namesANightAfterItsEveningAndPlacesClockTimesOnTheRightDay() {
    #expect(Clock.nightId(at(21, 2, 30)) == "2026-10-20")
    #expect(Clock.nightId(at(20, 23, 30)) == "2026-10-20")
    #expect(Clock.atClock("2026-10-20", "23:12") == at(20, 23, 12))
    #expect(Clock.atClock("2026-10-20", "06:48") == at(21, 6, 48))
    #expect(Clock.atClock("2026-10-31", "07:00") == at(1, 7, 0, month: 11))   // month end
  }

  // A night is named after the evening it began: from local noon to the next local noon (audit
  // 2026-12-02: noon was taken as 12 hours of elapsed time, which on the days the clocks change is
  // 11:00 or 13:00 local, so 12:30 on 29 March and 11:30 on 25 October went to the wrong night).
  @Test(arguments: [(3, 29), (10, 25), (11, 10)]) func aNightRunsFromLocalNoonToLocalNoon(month: Int, day: Int) throws {
    var bp = Calendar(identifier: .gregorian); bp.timeZone = try #require(TimeZone(identifier: "Europe/Budapest"))
    func ms(_ h: Int, _ m: Int) throws -> Double { Clock.ms(try #require(bp.date(from: DateComponents(year: 2026, month: month, day: day, hour: h, minute: m)))) }
    let today = String(format: "2026-%02d-%02d", month, day)
    let yesterday = String(format: "2026-%02d-%02d", month, day - 1)
    #expect(Clock.nightId(try ms(11, 59), calendar: bp) == yesterday)
    #expect(Clock.nightId(try ms(12, 0), calendar: bp) == today)
    #expect(Clock.nightId(try ms(day == 29 ? 12 : 11, 30), calendar: bp) == (day == 29 ? today : yesterday))
    #expect(Clock.nightId(try ms(23, 30), calendar: bp) == today)
    #expect(Clock.nightId(try ms(0, 30), calendar: bp) == yesterday)
  }

  @Test func noonBelongsToItsOwnDateAMinuteBeforeToTheNext() {
    #expect(Clock.atClock("2026-10-20", "12:00") == at(20, 12, 0))
    #expect(Clock.atClock("2026-10-20", "11:59") == at(21, 11, 59))
  }

  @Test func durRollsMinutesOverIntoTheHourInsteadOfPrinting60m() {
    #expect(Clock.dur(119.6) == "2h 00m")
    #expect(Clock.dur(59.5) == "1h 00m")
    #expect(Clock.dur(179.5) == "3h 00m")
    #expect(Clock.dur(59.4) == "59 min")
    #expect(Clock.dur(125) == "2h 05m")
  }

  @Test func labelsAndClockTimes() {
    #expect(Clock.dayLabel("2026-10-28") == "Wed, Oct 28")
    #expect(Clock.clockOf(at(29, 0, 5)) == "00:05")
    #expect(Clock.noonToClock(Clock.fromNoon(at(29, 23, 50))) == "23:50")
    #expect(Clock.toNoon("23:00") == 660 && Clock.toNoon("06:45") == 1125)
  }

  @Test func javaScriptsRoundingWhereTheWordsDependOnIt() {
    #expect(JS.round(2.5) == 3 && JS.round(-2.5) == -2 && JS.round(0.49) == 0)
    #expect(JS.int(.nan) == 0 && JS.int(.infinity) == 0)
    #expect(JS.num(12) == "12" && JS.num(5.5) == "5.5")
  }
}
