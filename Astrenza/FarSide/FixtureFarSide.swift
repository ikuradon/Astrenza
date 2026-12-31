#if DEBUG
  import Foundation

  /// What the fixture account and the unit tests find of the far side of the moon: nothing chosen and nothing seen, in
  /// memory. With `-AstrenzaFarSide known` the page was found before, with 14 surprises and 20 starts, all made up; with
  /// `-AstrenzaFarSide all` every surprise was.
  @MainActor
  enum FixtureFarSide {
    static var store: any PreferenceStore {
      let store = MemoryPreferences()
      guard let known = UserDefaults.standard.string(forKey: "AstrenzaFarSide") else { return store }
      if known == "all" { LaunchOwnPlanet.draw(for: FixtureData.account.hex) }
      let farSide = FarSide(store: store)
      farSide.isKnown = true
      let seen: [AppSurprise] = [
        .light, .stars, .icon, .ripple, .slit, .race, .tonight, .pullOrbit, .pullCells, .comet, .hare, .heartPlanet,
        .repostMoon, .flag,
      ]
      for surprise in known == "all" ? AppSurprise.allCases : seen { farSide.saw(surprise) }
      var diary = LaunchDiary()
      for hundredths in [41, 38, 52, 36, 35, 61, 33, 34, 32, 47, 31, 30, 35, 29, 88, 27, 31, 26, 21, 24] {
        diary.add(Double(hundredths) / 100)
      }
      store.set(diary.values, forKey: LaunchDiary.key)
      return store
    }
  }
#endif
