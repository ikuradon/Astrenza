#if DEBUG
  import Foundation
  import NostrKit
  import UIKit

  /// The start of an app that was launched with the fixture account (`FixtureAccountBackend`): none on purpose, so that
  /// no test waits for one, unless the arguments name it: `-AstrenzaLaunchShow light`, `stars+slit`, `race`, `moon+cake`
  /// with New Year's rice cake, or `still` for the picture of "Reduce Motion". Nothing hangs on chance or on the date
  /// then: `-AstrenzaLaunchDate 2027-01-01T08:00:00Z` says that, `-AstrenzaLaunchSeconds 0.23` how long the start took,
  /// `-AstrenzaLaunchStands 2.5` how long it is shown at least, and `-AstrenzaLaunchIcon Comet` which icon was chosen.
  struct LaunchFixture {
    let plan: LaunchPlan?

    @MainActor static func fromLaunchArguments() -> LaunchFixture? {
      let defaults = UserDefaults.standard
      guard defaults.string(forKey: "AstrenzaAccountFixture") != nil else { return nil }
      LaunchClock.told = defaults.string(forKey: "AstrenzaLaunchSeconds").flatMap(Double.init)
      let names = (defaults.string(forKey: "AstrenzaLaunchShow") ?? "").split(separator: "+").map(String.init)
      let isStill = names.first == "still" || UIAccessibility.isReduceMotionEnabled
      guard let show = isStill ? .start(.light) : names.first.flatMap(LaunchShow.init(name:)), !names.isEmpty
      else { return LaunchFixture(plan: nil) }
      let opening = names.lazy.compactMap(LaunchOpening.init(rawValue:)).first ?? .ripple
      let date = defaults.string(forKey: "AstrenzaLaunchDate").flatMap { try? Date($0, strategy: .iso8601) }
      let icon = defaults.string(forKey: "AstrenzaLaunchIcon").flatMap(AppIcon.init(rawValue:))
      let account = FixtureData.account.hex
      if show == .joke(.own) { LaunchOwnPlanet.draw(for: account) }
      let least = if case .joke(let joke) = show { joke.seconds } else { LaunchTimes.stands }
      let stands = defaults.string(forKey: "AstrenzaLaunchStands").flatMap(Double.init) ?? least
      return LaunchFixture(
        plan: LaunchPlan(
          show: show, opening: opening, stands: stands,
          intro: LaunchTimes.intro(LaunchTimes.stands), isStill: isStill,
          hasRiceCake: names.contains("cake") && !isStill, face: 5, date: date ?? Date(),
          icon: icon ?? .pixelPlanet, account: account))
    }
  }
#endif
