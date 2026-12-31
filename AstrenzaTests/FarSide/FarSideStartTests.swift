import Foundation
import Observation
import Testing

@testable import Astrenza

/// The start as the far side of the moon plays and measures it (docs/spec.md, "The far side of the moon").
@MainActor @Suite(.hangCap)
struct FarSideStartTests {
  private static let tokyo = TimeZone(identifier: "Asia/Tokyo") ?? .gmt
  private let store = MemoryPreferences()

  private func noon() throws -> Date { try Date("2026-11-20T12:00:00+09:00", strategy: .iso8601) }

  private func played(_ farSide: FarSide, _ plays: Int = 0, isStill: Bool = false) throws -> LaunchPlan? {
    var dice = SystemRandomNumberGenerator()
    return farSide.played(plays, for: nil, at: try noon(), in: Self.tokyo, isStill: isStill, using: &dice)
  }

  // MARK: - Another day

  /// Whatever else is chosen: the day is what somebody wants to see now.
  @Test func eachDayPlaysItsOwnStart() throws {
    let farSide = FarSide(store: store)
    farSide.start.show = .start(.icon)
    farSide.often = .never
    farSide.day = .newYear
    #expect(try played(farSide)?.show == .joke(.sunrise))
    let second = try #require(try played(farSide, 1))
    #expect(second.hasRiceCake)
    farSide.day = .night
    #expect(try played(farSide)?.show == .joke(.nightcap))
    farSide.day = .fullMoon
    let evening = try #require(try played(farSide))
    #expect(evening.show == .joke(.tonight))
    #expect(SkyMoon(on: evening.date, in: evening.zone).name == .full, "another moon than the one asked for")
    farSide.day = nil
    #expect(try played(farSide)?.show == .start(.icon))
  }

  /// "Reduce Motion" wins over the day too, and no time is no start.
  @Test func aPlayedStartKeepsToWhatWinsOverIt() throws {
    let farSide = FarSide(store: store)
    farSide.day = .newYear
    #expect(try played(farSide, isStill: true)?.isStill == true)
    farSide.start.stands = 0
    #expect(try played(farSide) == nil)
  }

  // MARK: - What is written down

  /// A start is found when it was seen to its end. One that is only played leaves nothing behind, no time either.
  @Test func onlyARealStartIsFoundAndMeasured() async throws {
    let name = "far-side-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let plan = LaunchPlan(show: .start(.stars), stands: 0.05, intro: 0.05)
    let moment = LaunchMoment(date: try noon(), zone: Self.tokyo)
    for (isReal, under, seen) in [
      (false, LaunchCover.Under.opened(isSettled: true), []), (true, .wanted, []),
      (true, .opened(isSettled: true), [AppSurprise.stars]),
    ] {
      let farSide = FarSide(store: MemoryPreferences())
      let run = LaunchRun(
        plan: plan, moment: isReal ? moment : nil, defaults: isReal ? defaults : nil, farSide: farSide)
      run.showed(.stars)
      await run.follow(under)
      #expect(run.cover.look == .gone)
      #expect(farSide.seen == Set(seen))
      #expect((LaunchDiary.stored(in: defaults).day != 0) == isReal)
    }
  }

  // MARK: - blazing fast™

  @Test func theMedianIsAStartThatWasMeasured() {
    var diary = LaunchDiary()
    #expect(diary.median == nil)
    diary.add(0.4)
    #expect(diary.median == 0.4)
    diary.add(0.2)
    #expect(diary.median == 0.4, "no number is better than the app was")
    diary.add(0.3)
    #expect(diary.median == 0.3)
  }

  /// The next start still knows which joke was the last and when somebody was here.
  @Test func forgettingTheStartsForgetsTheNumbersOnly() {
    var diary = LaunchDiary()
    for seconds in [0.4, 0.2, 0.3] { diary.add(seconds) }
    (diary.joke, diary.day) = (.race, 20_261_120)
    store.set(diary.values, forKey: LaunchDiary.key)
    let farSide = FarSide(store: store)
    #expect(farSide.diary.best == 0.2)
    farSide.forgetStarts()
    let after = FarSide(store: store).diary
    #expect(after.starts.isEmpty && after.best == nil && after.median == nil)
    #expect(after.joke == .race && after.day == 20_261_120)
  }

  /// The page under the question shows the quickest one too.
  @Test func whoeverShowsTheQuickestStartIsToldThatItIsForgotten() {
    var diary = LaunchDiary()
    diary.add(0.2)
    store.set(diary.values, forKey: LaunchDiary.key)
    let farSide = FarSide(store: store)
    let told = Recorded(false)
    let best = withObservationTracking {
      farSide.diary.best
    } onChange: {
      MainActor.assumeIsolated { told.value = true }
    }
    #expect(best == 0.2 && !told.value)
    farSide.forgetStarts()
    #expect(told.value && farSide.diary.best == nil)
  }
}
