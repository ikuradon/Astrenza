import Observation

/// The account's tabs, in a fixed order (Home, Profile, Settings): the tab shown, each tab's pushed profiles, and the
/// Home, Profile and Settings models, made once for the session and kept while the account is open, so another tab and
/// back keeps Home's timeline and the account's profile, their lists and their pending changes. Both run once per home
/// sync (`homeRunKey`), never because the tab shown changed.
@MainActor @Observable
final class AccountTabsModel {
  enum Tab: Hashable {
    case home
    case profile
    case settings
  }

  var selection = Tab.home
  /// The profiles pushed on each tab's navigation stack.
  var homePath: [ProfileRoute] = []
  var profilePath: [ProfileRoute] = []
  let home: HomeTimelineModel
  /// The account's own profile (decision 0002, "Profiles").
  let profile: ProfileTimelineModel
  let settings: SettingsModel
  /// The runs of Home's timeline started (`runHome()`). Only tests read it.
  @ObservationIgnored private(set) var homeRuns = 0
  @ObservationIgnored let session: AccountSession

  init(session: AccountSession) {
    self.session = session
    home = HomeTimelineModel(session: session)
    profile = ProfileTimelineModel(session: session, author: session.account)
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

  /// Runs the account's profile for the sync running now, until the task is cancelled (with Home's run: a restart
  /// with new settings builds it again).
  func runProfile() async {
    guard session.homeStarts > 0 else { return }
    await profile.run()
  }
}
