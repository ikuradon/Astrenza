import AstrenzaDesign
import Foundation
import QuartzCore
import ResolverCore
import SyncCore
import Testing

@testable import Astrenza

/// The planet's orbit shows how much of what is waited for is there (docs/spec.md, "While something loads").
@MainActor
struct OrbitLightTests {
  private func planet(_ kind: PlanetKind? = nil) -> OrbitLight {
    let size = LoadingPlanet.Size.regular
    return OrbitLight(
      size.orbit,
      kind.flatMap { PlanetFilm($0, in: .violet).scene(size, .accent(.violet, isDark: false)) } ?? .today(size))
  }

  /// Of the twenty dots one is never seen behind the planet, and only as many light up as are whole by then. A relay
  /// that is asked later makes the part smaller, and puts none out.
  @Test func theDotsLightUpAndNoneGoesOut() {
    let light = planet()
    light.show(0.5, isStill: false)
    #expect(light.lit == 9)
    light.show(0.4, isStill: false)
    #expect(light.lit == 9)
    light.show(0.99, isStill: false)
    #expect(light.lit == 18, "it looks as if all were there")
    light.show(1, isStill: false)
    #expect(light.lit == 19)
    light.goOut()
    #expect(light.lit == 0)
  }

  /// One after the other, however many are there at once; with "Reduce Motion" together.
  @Test func theyLightUpInTurn() throws {
    let light = planet()
    light.show(0.3, isStill: false)
    let turn = try #require(light.layers.compactMap { $0.animation(forKey: "lights up") }.first)
    #expect(turn.duration == 5 * OrbitLight.step)
    let still = planet()
    still.show(0.3, isStill: true)
    #expect(still.lit == 5 && still.layers.allSatisfy { ($0.animationKeys() ?? []).isEmpty })
  }

  /// A ring has no dots: as much of it is bright.
  @Test func aRingIsLitInTheirPlace() throws {
    let ring = try #require(PlanetKind.all.first { $0.name == "ring" })
    let light = planet(ring)
    #expect(light.ringLight == 1)
    light.show(0.5, isStill: true)
    #expect(light.lit == 10 && light.ringLight < 1)
  }

  /// Nothing false is said: no number before a relay answered.
  @Test func aNumberIsSaidOnceARelayAnswered() {
    #expect(LoadingShare(nil) == nil)
    #expect(LoadingShare(RelayAnswers(asked: FakeSync.oneOfTwo.asked)) == nil)
    let share = LoadingShare(FakeSync.oneOfTwo)
    #expect(share?.part == 0.5 && share?.spoken == "1 of 2 relays answered")
    #expect(LoadingShare.portion(0.456).spoken == 0.46.formatted(.percent))
    // Both answered, and are asked for more.
    let all = LoadingShare(RelayAnswers(answered: FakeSync.oneOfTwo.asked).goingOn)
    #expect(all?.spoken == 0.67.formatted(.percent))
  }

  /// Each picture's is its own, in each size it is drawn at, and never less than it was. It is gone with the last of the
  /// loads: two lists may have one each.
  @Test func aPictureSaysHowMuchOfItIsThere() {
    let arrivals = PictureArrivals()
    let (one, other) = ("https://media.example.com/a.jpg", "https://media.example.com/b.jpg")
    let (first, second) = (UUID(), UUID())
    arrivals.tell(one, .media, 0.5, by: first)
    arrivals.tell(one, .media, 0.25, by: second)
    #expect(arrivals.share(of: one, .media) == .portion(0.5))
    #expect(arrivals.share(of: one, .mediaCell) == nil && arrivals.share(of: other, .media) == nil)
    arrivals.tell(one, .media, nil, by: first)
    #expect(arrivals.share(of: one, .media) == .portion(0.5))
    arrivals.tell(one, .media, nil, by: second)
    #expect(arrivals.share(of: one, .media) == nil)
  }
}
