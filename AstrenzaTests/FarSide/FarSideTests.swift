import Foundation
import Testing
import TimelineSources
import UIKit

@testable import Astrenza

/// What is chosen on the far side of the moon, and what was found (docs/spec.md, "The far side of the moon").
@MainActor
struct FarSideTests {
  private let store = MemoryPreferences()

  // MARK: - What is chosen

  /// The day holds until the app is started anew, everything else until it is taken back. What was found and measured is
  /// no choice.
  @Test func aChoiceStaysUntilEverythingIsAsItWas() {
    var diary = LaunchDiary()
    diary.add(0.3)
    store.set(diary.values, forKey: LaunchDiary.key)
    let chosen = FarSide(store: store)
    chosen.isKnown = true
    chosen.start = LaunchTaste(stands: 2.4, show: .joke(.over), opening: .slit, jokes: .always)
    chosen.looks = [.loading: "comet", .pull: "sling", .heart: SurprisePlace.plain]
    chosen.day = .fullMoon
    chosen.chill.hasPosts = true
    chosen.isPlain = true
    chosen.saw(.comet)

    let later = FarSide(store: store)
    #expect(later.isKnown && later.start == chosen.start && later.looks == chosen.looks)
    #expect(later.day == nil && later.chill.hasPosts && !later.chill.hasClock && later.isPlain)

    chosen.putBack()
    let after = FarSide(store: store)
    for farSide in [chosen, after] { #expect(farSide.isAsItWas && farSide.often == .asMeant) }
    #expect(store.object(forKey: LaunchTaste.key) == nil)
    #expect(after.isKnown && after.seen == [.comet] && after.diary.starts == [0.3])
  }

  /// And nothing hangs on a choice that this version does not know.
  @Test func whatIsChosenForAPlaceAlwaysComesThere() {
    let farSide = FarSide(store: store)
    let hearts = [SmallMoment.heartPlanet, .heartMoon]
    farSide.looks = [.heart: "heart-moon", .pull: "cells", .loading: "from a later version"]
    // Also when chance may let nothing come.
    farSide.often = .never
    for _ in 0..<5 {
      #expect(SmallMoment.next(of: hearts, farSide: farSide) == .heartMoon)
      #expect(PullDrawing.next(farSide).name == "cells")
    }
    #expect(SmallMoment.next(of: [.repostMoon], farSide: farSide) == nil)
    if case .only = farSide.planet { Issue.record("a planet nobody knows") }

    farSide.looks = [.heart: SurprisePlace.plain]
    farSide.often = .always
    #expect(SmallMoment.next(of: hearts, farSide: farSide) == nil)
  }

  /// The page names what comes at each place: by chance, the usual look, or the one chosen.
  @Test func aPlaceSaysWhatWasChosenForIt() {
    let looks = [nil, SmallMoment.heartMoon.rawValue, SurprisePlace.plain, "from a later version"]
    let names = looks.map { String(localized: SurprisePlace.heart.name(of: $0)) }
    #expect(names == ["By chance", "Once around", "Without a surprise", "By chance"])
  }

  /// "Never" is for a pull too, which has to be drawn somehow.
  @Test func withoutSurprisesEveryPullIsTheSame() {
    let farSide = FarSide(store: store)
    farSide.often = .never
    #expect((0..<20).allSatisfy { _ in PullDrawing.next(farSide).name == "orbit" })
  }

  @Test(arguments: [
    (HowOften.never, 0.0), (.seldom, 0.125), (.asMeant, 0.5), (.often, 0.75), (.always, 1),
  ])
  func howOftenChangesHowManyComeAndNotWhich(_ often: HowOften, _ share: Double) {
    let throwing = (0..<4_000).map { (Double($0) + 0.5) / 4_000 }
    let picked = throwing.compactMap { SmallMoment.picked(from: [.heartPlanet, .heartMoon], by: $0, often) }
    #expect(abs(Double(picked.count) / 4_000 - share) < 0.001)
    #expect(abs(picked.count { $0 == .heartMoon } * 2 - picked.count) <= 2)
  }

  /// The chosen one turns as soon as its pictures are made, and the day's while there is one.
  @Test func theChosenPlanetTurns() async {
    let farSide = FarSide(store: store)
    farSide.looks = [.loading: "ring"]
    var now = 0.0
    let pick = PlanetPick(.byChance, clock: { now }, dice: { 0 }, farSide: farSide)
    func turned() async -> String? {
      now += 10
      defer { pick.end() }
      return pick.begin()?.name
    }
    pick.prepare()
    await pick.made()
    #expect(await turned() == "ring")
    farSide.day = .newYear
    pick.prepare()
    await pick.made()
    #expect(await turned() == "cake")
    farSide.day = nil
    #expect(await turned() == "ring")
    farSide.looks = [.loading: SurprisePlace.plain]
    #expect(await turned() == nil)
  }

  /// The next planet is picked while one turns, and "How often" may be changed before it comes.
  @Test func howOftenCountsForTheVeryNextPlanet() async {
    let farSide = FarSide(store: store)
    var now = 0.0
    let pick = PlanetPick(.byChance, clock: { now }, dice: { 0.6 }, farSide: farSide)
    func turned() -> String? {
      now += 10
      defer { pick.end() }
      return pick.begin()?.name
    }
    #expect(turned() == nil)
    farSide.often = .always
    pick.prepare()
    await pick.made()
    #expect(turned() == "night")
    farSide.often = .never
    #expect(turned() == nil)
  }

  // MARK: - What was found

  /// Whatever the app can show is in the list, and the list has nothing else.
  @Test func everySurpriseHasItsPlaceInTheList() {
    let kinds =
      LaunchShow.all.map(AppSurprise.init) + LaunchOpening.allCases.map(AppSurprise.init)
      + PullDrawing.all.map { AppSurprise(pull: $0.name) } + PlanetKind.all.map { AppSurprise(planet: $0.name) }
      + SmallMoment.allCases.map(AppSurprise.init)
    #expect(!kinds.contains(nil))
    let others: [AppSurprise] =
      [.riceCake, .pullStars, .eyes, .moonsLand, .flag, .envelope] + ChillKind.all.map(\.surprise)
    #expect(Set(kinds.compactMap(\.self) + others) == Set(AppSurprise.allCases))
    #expect(AppSurprise.allCases.count == 36)
    #expect(AppSurprise.Place.allCases.flatMap(\.surprises) == AppSurprise.allCases)
    for surprise in AppSurprise.allCases {
      let words = [surprise.title, surprise.hint].map { String(localized: $0) }
      #expect(!words.contains(surprise.rawValue) && words[0] != words[1])
    }
  }

  /// Each has a picture of its own, in both looks, and as a shadow.
  @Test func everySurpriseHasAPicture() {
    let pictures = SurprisePictures(account: String(repeating: "0b", count: 32))
    for (isDark, isShape) in [(false, false), (true, false), (false, true)] {
      let all = AppSurprise.allCases.map {
        ($0, pictures.picture(of: $0, isDark: isDark, in: .violet, isShape: isShape).pngData() ?? Data())
      }
      let empty = UIGraphicsImageRenderer(size: CGSize(width: 72, height: 72)).image { _ in }.pngData()
      for (surprise, picture) in all {
        #expect(picture != empty, "\(surprise) is blank")
        #expect(all.count { $0.1 == picture } == 1, "\(surprise) looks like another")
      }
    }
  }

  /// The drawing of a pull when the finger has gone all the way, the stars with the first of them.
  @Test func aPullIsFoundWhenItWasSeenToItsEnd() {
    let farSide = FarSide(store: store)
    let view = PullView(farSide: farSide)
    func pull(_ reach: CGFloat, open: CGFloat) {
      view.place(in: CGRect(x: 0, y: 0, width: 390, height: open), reach: reach, isOnPicture: false, leaves: false)
    }
    view.begin(.sling)
    pull(0.9, open: 75)
    #expect(farSide.seen.isEmpty)
    pull(1, open: 84)
    #expect(farSide.seen == [.pullSling])
    pull(1, open: 104)
    #expect(farSide.seen == [.pullSling, .pullStars])
    // Nobody saw this one: "Reduce Motion".
    view.begin(.calm)
    pull(1, open: 134)
    #expect(farSide.seen.count == 2)
  }

  /// In a list it may be there long before anybody moves the list to it.
  @Test func aSurpriseCountsOnceItIsOnTheScreen() async throws {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.isHidden = false
    defer { window.isHidden = true }
    let view = SurpriseView(.envelope, counts: .envelope)
    view.frame = CGRect(x: 0, y: window.bounds.maxY + 100, width: 84, height: 48)
    window.addSubview(view)
    try await Task.sleep(for: .milliseconds(400))
    #expect(!FarSide.shared.seen.contains(.envelope))
    view.frame.origin.y = 100
    for _ in 0..<50 where !FarSide.shared.seen.contains(.envelope) { try await Task.sleep(for: .milliseconds(100)) }
    #expect(FarSide.shared.seen.contains(.envelope))
  }
}
