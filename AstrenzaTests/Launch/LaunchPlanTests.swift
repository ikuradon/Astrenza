import Foundation
import Testing

@testable import Astrenza

/// Which start comes when (docs/spec.md, "The start"). The dice fall the same way each time.
struct LaunchPlanTests {
  private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var mixed = state
      mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
      mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
      return mixed ^ (mixed >> 31)
    }
  }

  private static let tokyo = TimeZone(identifier: "Asia/Tokyo") ?? .gmt
  private let account = String(repeating: "0a", count: 32)

  /// By the clock in Tokyo.
  private func date(_ text: String) throws -> Date { try Date(text + "+09:00", strategy: .iso8601) }

  /// A quick app at noon, on a day without anything of its own.
  private func moment(_ time: String = "2026-11-20T12:00:00", change: (inout LaunchMoment) -> Void = { _ in })
    throws -> LaunchMoment
  {
    var moment = LaunchMoment(date: try date(time), zone: Self.tokyo, elapsed: 0.1, account: account)
    moment.diary.add(0.3)
    moment.diary.planet = account
    change(&moment)
    return moment
  }

  /// How often each start comes, by its name, of all; `opening`: how often each opening does.
  private func shares(of moment: LaunchMoment, _ name: (LaunchPlan) -> String = \.show.name) -> [String: Double] {
    var (dice, seen) = (Dice(state: 7), [String: Double]())
    let rolls = 40_000
    for _ in 0..<rolls {
      if let plan = moment.plan(using: &dice) { seen[name(plan), default: 0] += 1 / Double(rolls) }
    }
    return seen
  }

  private func expect(_ shares: [String: Double], _ meant: [String: Double], within: Double = 0.01) {
    #expect(Set(shares.keys) == Set(meant.keys))
    for (name, share) in meant { #expect(abs((shares[name] ?? 0) - share) < within, "\(name): \(shares)") }
  }

  @Test func theJokesComeOneTimeInTwelveAndTheOthersInTheirShares() throws {
    let rest = 1 - (1 / 30.0 + 1 / 100.0 + 1 / 50.0 + 1 / 60.0)
    expect(
      shares(of: try moment()),
      [
        "race": 1 / 30, "blazing": 1 / 100, "over": 1 / 50, "own": 1 / 60, "light": rest * 0.5, "stars": rest * 0.2,
        "moon": rest * 0.2, "icon": rest * 0.1,
      ])
    expect(shares(of: try moment()) { $0.opening.rawValue }, ["ripple": 0.6, "slit": 0.2, "pill": 0.2])
  }

  @Test func whoChoseAnotherIconSeesItEveryOtherTime() throws {
    let moment = try moment {
      $0.diary.icon = AppIcon.comet.rawValue
      $0.taste.jokes = .never
    }
    expect(shares(of: moment), ["light": 5 / 18, "stars": 1 / 9, "moon": 1 / 9, "icon": 0.5])
    var dice = Dice(state: 1)
    #expect(moment.plan(using: &dice)?.icon == .comet)
  }

  /// What speaks of speed never comes when the app is slow, was slow the last time, or when nobody knows.
  @Test(arguments: ["slow", "was slow", "unknown", "first start"])
  func aSlowStartMakesNoJokeAboutSpeed(_ reason: String) throws {
    let moment = try moment {
      $0.taste.jokes = .always
      switch reason {
      case "slow": $0.elapsed = 0.8
      case "was slow": $0.diary.add(0.9)
      case "unknown": $0.elapsed = nil
      default: $0.diary.forgetStarts()
      }
    }
    expect(shares(of: moment), ["own": 1])
  }

  @Test func theSameJokeDoesNotComeTwiceInARow() throws {
    let moment = try moment { $0.diary.joke = .race }
    #expect(shares(of: moment)["race"] == nil)
  }

  /// The planet of the user is drawn at the start before, for this account.
  @Test func theOwnPlanetComesOnlyOnceItIsDrawn() throws {
    let moment = try moment {
      $0.diary.planet = String(repeating: "0b", count: 32)
      $0.taste.show = .joke(.own)
      $0.taste.jokes = .never
    }
    #expect(shares(of: moment)["own"] == nil)
  }

  // MARK: - By the clock

  @Test func theYearBeginsWithASunriseOnce() throws {
    var moment = try moment("2027-01-01T00:20:00")
    expect(shares(of: moment), ["sunrise": 1])
    moment.write(.joke(.sunrise), to: &moment.diary)
    #expect(shares(of: moment)["sunrise"] == nil)
    // The same moment is still the old year further west, and a year later it comes again.
    moment = try self.moment("2027-01-01T00:20:00") { $0.zone = .gmt }
    #expect(shares(of: moment)["sunrise"] == nil)
    moment = try self.moment("2028-01-01T10:00:00") { $0.diary.day = 20_270_101 }
    expect(shares(of: moment), ["sunrise": 1])
  }

  /// On every everyday start of three days, once the year has had its sunrise.
  @Test func theFirstThreeDaysLieARiceCakeOnThePlanet() throws {
    var first = try moment("2027-01-01T08:00:00")
    expect(shares(of: first) { "\($0.show.name) \($0.hasRiceCake)" }, ["sunrise false": 1])
    first.write(.joke(.sunrise), to: &first.diary)
    let day = first.diary.day
    let everyday = ["light true": 5 / 9.0, "stars true": 2 / 9.0, "moon true": 2 / 9.0]
    for time in ["2027-01-01T08:10:00", "2027-01-02T09:00:00", "2027-01-03T23:59:00"] {
      let moment = try moment(time) {
        ($0.diary.day, $0.diary.evening, $0.diary.joke) = (day, 20_270_103, .sunrise)
        $0.elapsed = nil
        $0.diary.planet = nil
        // The planet of the app stands under it, whichever icon was chosen.
        $0.diary.icon = AppIcon.comet.rawValue
      }
      expect(shares(of: moment) { "\($0.show.name) \($0.hasRiceCake)" }, everyday)
    }
    for time in ["2026-12-31T23:59:00", "2027-01-04T00:01:00"] {
      #expect(shares(of: try moment(time)) { "\($0.hasRiceCake)" }["true"] == nil, "\(time)")
    }
    let without = try moment("2027-01-02T09:00:00") { $0.taste.jokes = .never }
    #expect(shares(of: without) { "\($0.hasRiceCake)" }["true"] == nil)
  }

  @Test func theNightcapComesOneTimeInThreeAtTheFirstStartDeepInTheNight() throws {
    var moment = try moment("2026-11-20T03:00:00") { $0.diary.evening = 20_261_119 }
    #expect(abs((shares(of: moment)["nightcap"] ?? 0) - 1 / 3) < 0.01)
    moment.write(nil, to: &moment.diary)
    #expect(shares(of: moment)["nightcap"] == nil)
    for time in ["2026-11-20T00:59:00", "2026-11-20T05:00:00"] {
      #expect(shares(of: try self.moment(time))["nightcap"] == nil)
    }
  }

  @Test func theMoonComesOneEveningInTenAndAlwaysAtAQuarter() throws {
    var moment = try moment("2026-12-20T19:00:00")
    #expect(abs((shares(of: moment)["tonight"] ?? 0) - 0.1) < 0.01)
    // Full on the 24th, and until five in the morning it is the same night.
    moment = try self.moment("2026-12-24T19:00:00")
    expect(shares(of: moment), ["tonight": 1])
    moment.write(.joke(.tonight), to: &moment.diary)
    #expect(shares(of: moment)["tonight"] == nil)
    let marked = moment.diary
    #expect(shares(of: try self.moment("2026-12-25T00:30:00") { $0.diary = marked })["tonight"] == nil)
  }

  // MARK: - What the user sets

  @Test func whatTheUserSetsWinsOverChance() throws {
    let moment = try moment("2027-01-01T08:00:00") {
      $0.taste = LaunchTaste(stands: 0.4, show: .start(.stars), opening: .slit, jokes: .always)
    }
    var dice = Dice(state: 3)
    let plan = try #require(moment.plan(using: &dice))
    #expect(plan.show == .start(.stars))
    #expect(plan.opening == .slit)
    #expect(plan.stands == 0.4)
  }

  @Test func noTimeIsNoStartScreen() throws {
    var dice = Dice(state: 3)
    #expect(try moment { $0.taste.stands = 0 }.plan(using: &dice) == nil)
  }

  /// Also on New Year's Day, and whatever is set: with "Reduce Motion" there is one picture.
  @Test func withReduceMotionThereIsOneStillPicture() throws {
    let moment = try moment("2027-01-01T08:00:00") {
      $0.isStill = true
      $0.taste.show = .joke(.blazing)
    }
    var dice = Dice(state: 3)
    let plan = try #require(moment.plan(using: &dice))
    #expect(plan.isStill && plan.show == .start(.light) && !plan.hasRiceCake)
  }

  @Test func whoWasAwayForADayIsWelcomedBack() throws {
    let left = try date("2026-11-19T12:00:00")
    expect(shares(of: try moment { $0.diary.left = left }) { $0.opening.rawValue }, ["land": 1])
    #expect(shares(of: try moment { $0.diary.left = left + 60 }) { $0.opening.rawValue }["land"] == nil)
  }

  // MARK: - What is kept

  @Test func theLastTwentyStartsAndTheBestOneAreKept() throws {
    let defaults = try #require(UserDefaults(suiteName: "launch-diary"))
    defer { defaults.removePersistentDomain(forName: "launch-diary") }
    #expect(LaunchDiary.stored(in: defaults) == LaunchDiary())
    #expect(LaunchTaste.stored(in: defaults) == LaunchTaste())
    LaunchDiary.change(in: defaults) { diary in
      diary.add(0.19)
      for number in 1...25 { diary.add(Double(number)) }
      diary.joke = .over
      diary.left = Date(timeIntervalSince1970: 1_800_000_000)
      diary.icon = "Comet"
      diary.planet = account
    }
    let diary = LaunchDiary.stored(in: defaults)
    #expect(diary.starts == (6...25).map(Double.init))
    #expect(diary.best == 0.19)
    #expect(diary.joke == .over && diary.icon == "Comet" && diary.planet == account && diary.left != nil)
    let taste = LaunchTaste(stands: 1.2, show: .joke(.own), opening: .land, jokes: .often)
    defaults.set(taste.values, forKey: LaunchTaste.key)
    #expect(LaunchTaste.stored(in: defaults) == taste)
  }

  /// From the process's beginning; or from the first code of the app, where iOS had made the process long before; else
  /// not at all.
  @Test func aStartIsMeasuredFromTheMomentTheAppWasOpened() {
    #expect(LaunchClock.moment(after: 0.25, at: 100) == 99.75)
    #expect(LaunchClock.moment(after: 600, at: 100) == 100)
    #expect(LaunchClock.moment(after: 7, at: 100) == nil)
    // The clock was set back.
    #expect(LaunchClock.moment(after: -3, at: 100) == nil)
  }

  @Test func aNumberIsNeverBetterThanTheStart() {
    #expect(0.2301.formatted(.launchSeconds.locale(Locale(identifier: "en"))) == "0.24")
    #expect(0.23.formatted(.launchSeconds.locale(Locale(identifier: "en"))) == "0.23")
  }
}
