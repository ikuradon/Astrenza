import AstrenzaDesign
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
  /// The throw for the one after this. Kept as a throw and no kind: "How often" may be changed until that one turns.
  private lazy var thrown = dice()
  private var films: [PlanetFilm.Key: PlanetFilm] = [:]
  /// Those that are there or being made.
  private var kinds: Set<PlanetFilm.Key> = []
  private var making: Task<Void, Never>?
  private let clock: () -> Double
  private let dice: () -> Double
  /// Nil: what the far side of the moon says, which is by chance unless something was chosen there.
  private let only: SurpriseChoice<PlanetKind>?
  private let farSide: FarSide
  private var accent: Accent { AppPreferences.shared.accent }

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
      if film?.key.accent != accent { film = kind.map { PlanetFilm($0, in: accent) } }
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

  /// The one after this. Its pictures are made while this one turns; until they are there today's planet does.
  private var next: PlanetKind? {
    switch farSide.planet {
    case .only(let kind): kind
    case .byChance: .picked(by: thrown, farSide.often)
    }
  }

  private func pickAnew() {
    let next = next
    film = next.flatMap { films[PlanetFilm.Key(name: $0.name, accent: accent)] }
    if case .byChance = farSide.planet, next == nil || film != nil { thrown = dice() }
    prepare()
  }

  /// Makes the pictures of the next one, also when something else was chosen just now.
  func prepare() {
    let accent = accent
    guard let kind = next, kinds.insert(PlanetFilm.Key(name: kind.name, accent: accent)).inserted else { return }
    making = Task { [weak self] in
      let film = await Task.detached(priority: .utility) { PlanetFilm(kind, in: accent) }.value
      self?.films[film.key] = film
    }
  }

  /// Once the pictures of the next one are there.
  func made() async { await making?.value }

  /// Makes the pictures of the only one there is, so that it need not when it is to turn.
  func makeOnly() async {
    guard case .only(let kind?)? = only, film == nil else { return }
    let accent = accent
    film = await Task.detached(priority: .userInitiated) { PlanetFilm(kind, in: accent) }.value
  }
}

extension SurpriseChoice<PlanetKind> {
  @MainActor static var forThisLaunch: SurpriseChoice { .byChance }
}
