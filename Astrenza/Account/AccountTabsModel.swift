import Observation

/// The account's tabs: the tab shown, and the Home and Settings models, made once for the session and kept while the
/// account is open, so another tab and back keeps Home's timeline, its list and its pending changes. Home's timeline
/// runs once per home sync (`homeRunKey`), never because the tab shown changed.
@MainActor @Observable
final class AccountTabsModel {
  enum Tab: Hashable {
    case home
    case settings
  }

  var selection = Tab.home
  let home: HomeTimelineModel
  let settings: SettingsModel
  /// The runs of Home's timeline started (`runHome()`). Only tests read it.
  @ObservationIgnored private(set) var homeRuns = 0
  @ObservationIgnored let session: AccountSession

  init(session: AccountSession) {
    self.session = session
    home = HomeTimelineModel(session: session)
    settings = SettingsModel(session: session)
  }

  /// What starts a new run of Home's timeline: a home sync started (a restart with new settings starts another).
  var homeRunKey: Int { session.homeStarts }

  /// Runs Home's timeline for the home sync running now, until the task is cancelled (the view runs it for each
  /// `homeRunKey`).
  func runHome() async {
    guard session.homeStarts > 0 else { return }
    homeRuns += 1
    await home.run()
  }
}
