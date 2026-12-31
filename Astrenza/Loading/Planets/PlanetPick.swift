import Foundation
import QuartzCore

/// Which planet turns while something loads: one for all that turn at the same time, picked by chance
/// (docs/spec.md, "Small surprises") or chosen on the far side of the moon.
@MainActor
final class PlanetPick {
  static let shared = PlanetPick()

  /// A planet that comes this soon after the last one went belongs to it still, in seconds.
  private static let pause = 1.0

  /// Nil: today's planet.
  private var film: PlanetFilm?
  private var turning = 0
  private var wentAt = -Double.infinity
  /// The one after this. Its pictures are made while this one turns; until they are there today's planet does.
  private var next: PlanetKind?
  private var films: [String: PlanetFilm] = [:]
  /// Those that are there or being made.
  private var kinds: Set<String> = []
  private var making: Task<Void, Never>?
  private let clock: () -> Double
  private let dice: () -> Double
  /// Nil: what the far side of the moon says, which is by chance unless something was chosen there.
  private let only: SurpriseChoice<PlanetKind>?
  private let farSide: FarSide

  /// `only`: this one from the first moment on, nil being today's. Nothing in a test hangs on chance.
  init(
    _ choice: SurpriseChoice<PlanetKind> = .forThisLaunch, clock: @escaping () -> Double = CACurrentMediaTime,
    dice: @escaping () -> Double = { Chance.isOn ? .random(in: 0..<1) : 1 }, farSide: FarSide = .shared
  ) {
    if case .only = choice { only = choice } else { only = nil }
    (self.clock, self.dice, self.farSide) = (clock, dice, farSide)
  }

  /// A planet begins to turn. Returns what it shows, nil being today's.
  func begin() -> PlanetFilm? {
    turning += 1
    if case .only(let kind)? = only {
      if film == nil { film = kind.map(PlanetFilm.init) }
    } else if turning == 1, clock() - wentAt > Self.pause {
      pickAnew()
    }
    return film
  }

  /// It stopped.
  func end() {
    turning -= 1
    if turning == 0 { wentAt = clock() }
  }

  private func pickAnew() {
    let choice = farSide.planet
    if case .only(let kind) = choice { next = kind }
    film = next.flatMap { films[$0.name] }
    if case .byChance = choice, next == nil || film != nil { next = .picked(by: dice(), farSide.often) }
    makeNext()
  }

  /// Something else was chosen: its pictures are there when it is to turn.
  func prepare() {
    switch farSide.planet {
    case .only(let kind): next = kind
    // The one chosen before is no pick of chance.
    case .byChance: next = .picked(by: dice(), farSide.often)
    }
    makeNext()
  }

  private func makeNext() {
    guard let kind = next, kinds.insert(kind.name).inserted else { return }
    making = Task { [weak self] in
      let film = await Task.detached(priority: .utility) { PlanetFilm(kind) }.value
      self?.films[kind.name] = film
    }
  }

  /// Once the pictures of the next one are there.
  func made() async { await making?.value }

  /// Makes the pictures of the only one there is, so that it need not when it is to turn.
  func makeOnly() async {
    guard case .only(let kind?)? = only, film == nil else { return }
    film = await Task.detached(priority: .userInitiated) { PlanetFilm(kind) }.value
  }
}

extension SurpriseChoice<PlanetKind> {
  /// `-AstrenzaPlanet comet` names one.
  @MainActor static var forThisLaunch: SurpriseChoice {
    #if DEBUG
      if let name = UserDefaults.standard.string(forKey: "AstrenzaPlanet") {
        return .only(PlanetKind.all.first { $0.name == name })
      }
    #endif
    return .byChance
  }
}
