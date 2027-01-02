import AstrenzaDesign
import Testing
import UIKit

@testable import Astrenza

/// The planets that turn now and then while something loads (docs/spec.md, "Small surprises").
@MainActor
struct PlanetPickTests {
  /// Throws what the test says next, on a clock it moves.
  @MainActor private final class Hand {
    var throwing = [0.0]
    var now = 0.0
    private(set) lazy var pick = PlanetPick(.byChance, clock: { self.now }, dice: { self.throwing.removeFirst() })
  }

  /// Three of them have a sixth each, the hare a thirtieth, and today's planet all the rest.
  @Test func chanceKeepsTheShares() {
    let picked = (0..<3_000).map { PlanetKind.picked(by: (Double($0) + 0.5) / 3_000)?.name ?? "today" }
    let shares = Dictionary(grouping: picked) { $0 }.mapValues(\.count)
    #expect(shares == ["comet": 500, "night": 500, "ring": 500, "hare": 100, "today": 1_400])
  }

  /// Side by side they are the same, and none changes while it stands.
  @Test func allThatTurnAtTheSameTimeAreOne() async throws {
    let hand = Hand()
    let pick = hand.pick
    // The pictures of the comet are made while this one turns.
    #expect(pick.begin() == nil)
    #expect(pick.begin() == nil)
    await pick.made()
    #expect(pick.begin() == nil, "another planet beside one that turns")
    for _ in 0..<3 { pick.end() }
    hand.now = 0.5
    #expect(pick.begin() == nil, "another planet right after")
    pick.end()
    hand.now = 5
    hand.throwing = [0.99]
    let comet = try #require(pick.begin()?.scene(.regular, .accent(.violet, isDark: false)))
    #expect(comet.trail != nil && comet.isIcon)
    #expect(pick.begin()?.scene(.small, .accent(.violet, isDark: true))?.trail != nil)
    for _ in 0..<2 { pick.end() }
    hand.now = 10
    hand.throwing = [0]
    #expect(pick.begin() == nil, "today's planet has a turn too")
  }

  /// Without their pictures today's planet turns, however the dice fell.
  @Test func nothingWaitsForPictures() {
    let hand = Hand()
    let pick = hand.pick
    _ = pick.begin()
    pick.end()
    hand.now = 5
    #expect(pick.begin() == nil)
  }

  @Test(arguments: PlanetKind.all.map(\.name)) func aKindHasItsPicturesInEverySizeAndColour(_ name: String) throws {
    let film = PlanetFilm(try #require(PlanetKind.all.first { $0.name == name }), in: .cherry)
    for size in [LoadingPlanet.Size.small, .picture, .regular] {
      for tint in [PlanetTint.accent(.cherry, isDark: false), .accent(.cherry, isDark: true), .picture] {
        let scene = try #require(film.scene(size, tint))
        for strip in [scene.ball, scene.trail, scene.guest].compactMap(\.self) {
          #expect(strip.picture != nil && !strip.parts.isEmpty)
        }
        // The tail and the ring go round with the moon.
        if let trail = scene.trail { #expect(trail.parts.count == scene.way.count && trail.seconds == scene.lap) }
        // A pull hands its planet over with the moon at the left of the orbit.
        #expect(scene.way[0].point.x <= size.orbit.width * -0.85)
      }
    }
  }

  /// "Reduce Motion": today's planet, whatever was picked.
  @Test func theStillPlanetIsTodays() throws {
    let pick = PlanetPick(.only(.hare))
    let planet = LoadingPlanetView(size: .regular, pick: pick)
    planet.start(isStill: true)
    #expect(planet.beginsAsTheIcon)
    planet.stop()
    planet.start(isStill: false)
    #expect(!planet.beginsAsTheIcon)
    planet.stop()
  }

  // MARK: - The eyes

  /// They look after the moon while it is before the planet, and straight on while it is behind.
  @Test func theEyesFollowTheMoon() throws {
    let scene = PlanetScene.today(.regular)
    let gazes = PlanetEyes.gazes(at: scene, of: LoadingPlanet.Size.regular.orbit)
    #expect(gazes.count == 120, "two of the moon's ways round")
    #expect(gazes[0].isShut && gazes.count { $0.isShut } < 12)
    for (index, gaze) in gazes.enumerated() {
      let turn = (PlanetEyes.opens + Double(index) * PlanetEyes.step) / scene.lap
      let moon = scene.way[Int(turn.truncatingRemainder(dividingBy: 1) * 32)]
      if moon.isBehind { #expect(gaze.across == 0) } else if moon.point.x < -30 { #expect(gaze.across == -2) }
      if !moon.isBehind, moon.point.x > 30 { #expect(gaze.across == 2) }
    }
  }
}
