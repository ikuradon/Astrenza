import HomeTimeline
import NostrKit

@testable import Astrenza
@testable import TimelineSources

/// The sources the tests build, on the host the app's models pass (`HomeSourceHost.display()`), so a source in a test
/// starts from the app's clock like the app's.
extension HomeTimelineSource {
  convenience init(
    authors: Set<PublicKey>, diagnosticsName: String = "home", rowCap: Int = HomeMaterializer.defaultRowCap,
    mutant: HomeTimelineMutant? = nil
  ) {
    self.init(authors: authors, diagnosticsName: diagnosticsName, rowCap: rowCap, mutant: mutant, host: .display())
  }

  convenience init(
    profile header: ProfileHeader, tab: ProfileListTab, rowCap: Int = HomeMaterializer.defaultRowCap,
    mutant: HomeTimelineMutant? = nil
  ) {
    self.init(profile: header, tab: tab, rowCap: rowCap, mutant: mutant, host: .display())
  }
}
