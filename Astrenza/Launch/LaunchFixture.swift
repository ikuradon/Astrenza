#if DEBUG
  import Foundation
  import NostrKit
  import UIKit

  /// The start of an app that was launched with the fixture account (`FixtureAccountBackend`): none on purpose, so that
  /// no test waits for one, unless the arguments name it: `-AstrenzaLaunchShow light`, `stars+slit` or `race`.
  /// Nothing hangs on chance then, and `-AstrenzaLaunchStands 2.5` says how long it is shown at least.
  struct LaunchFixture {
    let plan: LaunchPlan?

    @MainActor static func fromLaunchArguments() -> LaunchFixture? {
      let defaults = UserDefaults.standard
      guard defaults.string(forKey: "AstrenzaAccountFixture") != nil else { return nil }
      let names = (defaults.string(forKey: "AstrenzaLaunchShow") ?? "").split(separator: "+").map(String.init)
      guard let named = names.first.flatMap(LaunchShow.init(name:)) else { return LaunchFixture(plan: nil) }
      let show = Stillness.isOn ? .start(.light) : named
      let opening = names.lazy.compactMap(LaunchOpening.init(rawValue:)).first ?? .ripple
      let account = FixtureData.account.hex
      if show == .joke(.own) { LaunchOwnPlanet.draw(for: account) }
      let least = if case .joke(let joke) = show { joke.seconds } else { LaunchTimes.stands }
      let stands = defaults.string(forKey: "AstrenzaLaunchStands").flatMap(Double.init) ?? least
      return LaunchFixture(
        plan: LaunchPlan(
          show: show, opening: opening, stands: stands,
          intro: LaunchTimes.intro(LaunchTimes.stands), isStill: Stillness.isOn, face: 5, date: Date(),
          icon: .pixelPlanet, account: account))
    }
  }
#endif
