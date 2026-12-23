import HomeTimeline
import TimelineSources

// MARK: - Mutes

extension HomeTimelineModel {
  /// The account's mutes changed (docs/spec.md, "Mutes"): what shows dims now and leaves at the next pull to refresh,
  /// which asks for the rules itself.
  func setMutes(_ rules: MuteRules) { source?.setMutes(rules) }

  /// The mutes may have changed while a list was built, when `setMutes` reached the one shown before it.
  func judgeAgainIfChanged(_ source: HomeTimelineSource) {
    let rules = session.mutes.rules
    if rules.version > source.mutes.rules.version { source.setMutes(rules) }
  }
}
