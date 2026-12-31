import Testing

@testable import Astrenza

/// The notices the licences ask for are in the app, each with its text.
@MainActor
struct LicenceTests {
  @Test func everyLicenceHasItsTexts() {
    for licence in Licence.packages + Licence.ported + Licence.names {
      #expect(licence.texts.count == licence.files.count, "\(licence.name)")
      #expect(licence.texts.allSatisfy { $0.localizedCaseInsensitiveContains("copyright") }, "\(licence.name)")
    }
  }
}
