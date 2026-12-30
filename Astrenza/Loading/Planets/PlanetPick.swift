import Foundation
import QuartzCore

/// Which planet turns while something loads: one for all that turn at the same time, picked by chance
/// (docs/spec.md, "Small surprises").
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
  private var making: Task<Void, Never>?
  private let clock: () -> Double
  private let dice: () -> Double
  private let choice: Choice

  enum Choice {
    case byChance
    /// Always this one, nil being today's. Nothing in a test hangs on chance.
    case only(PlanetKind?)
  }

  init(
    _ choice: Choice = .forThisLaunch, clock: @escaping () -> Double = CACurrentMediaTime,
    dice: @escaping () -> Double = { .random(in: 0..<1) }
  ) {
    (self.choice, self.clock, self.dice) = (choice, clock, dice)
  }

  /// A planet begins to turn. Returns what it shows, nil being today's.
  func begin() -> PlanetFilm? {
    turning += 1
    switch choice {
    case .only(let kind): if film == nil { film = kind.map(PlanetFilm.init) }
    case .byChance: if turning == 1, clock() - wentAt > Self.pause { pickAnew() }
    }
    return film
  }

  /// It stopped.
  func end() {
    turning -= 1
    if turning == 0 { wentAt = clock() }
  }

  private func pickAnew() {
    film = next.flatMap { films[$0.name] }
    guard next == nil || film != nil else { return }
    next = .picked(by: dice())
    guard let kind = next, films[kind.name] == nil else { return }
    making = Task { [weak self] in
      let film = await Task.detached(priority: .utility) { PlanetFilm(kind) }.value
      self?.films[kind.name] = film
    }
  }

  /// Once the pictures of the next one are there.
  func made() async { await making?.value }
}

extension PlanetPick.Choice {
  /// `-AstrenzaPlanet comet` names one. The fixture account and the unit tests have today's without it.
  @MainActor static var forThisLaunch: PlanetPick.Choice {
    #if DEBUG
      let (defaults, process) = (UserDefaults.standard, ProcessInfo.processInfo)
      if let name = defaults.string(forKey: "AstrenzaPlanet") {
        return .only(PlanetKind.all.first { $0.name == name })
      }
      if defaults.string(forKey: "AstrenzaAccountFixture") != nil { return .only(nil) }
      if process.environment["XCTestConfigurationFilePath"] != nil { return .only(nil) }
    #endif
    return .byChance
  }
}
