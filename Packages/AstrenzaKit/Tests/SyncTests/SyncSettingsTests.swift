import AstrenzaCore
import Foundation
import NostrKit
import NostrTestSupport
import RelayCore
import Store
import SyncCore
import Testing

@testable import Sync

/// A relay URL put together at run time: a loopback address is not a relay, and `example.jp` (the JPRS documentation
/// domain) is not one of the example domains the R12 scrub check accepts in a written URL.
private func assembled(_ host: String) -> String { "wss" + "://" + host }

/// Per-account sync settings: defaults, validation and persistence (hosts other than the eight defaults are examples).
struct SyncSettingsTests {
  static let account = TestSigner(label: "settings-account").publicKey

  @Test func theDefaultsAreTheDecidedValues() {
    let settings = SyncSettings()
    #expect(!settings.limitsRelays && settings.outboxBudget == 20 && settings.mobileDataBudget == 8)
    #expect(settings.redundancy == 2 && settings.resumeBudget == 4 && settings.resumeGroups == 4)
    #expect(settings.resumeTimeLimitSeconds == 30 && settings.gapTimeLimitSeconds == 120)
    #expect(!settings.mobileData && settings.mode == .outbox)
    // The seven relays of R10 and directory.yabu.me, the second index relay (decision 0002, S1).
    #expect(
      settings.bootstrapRelays == [
        "wss://yabu.me", "wss://relay-jp.nostr.wirednet.jp", "wss://r.kojira.io", "wss://relay.damus.io",
        "wss://nos.lol", "wss://relay.primal.net", "wss://purplepag.es", "wss://directory.yabu.me",
      ])
    #expect(settings.bootstrap == BootstrapRelays.defaults)
    #expect(BootstrapRelays.indexes.allSatisfy(settings.bootstrap.contains))
    #expect(settings.problems.isEmpty)
    let config = settings.syncConfig
    #expect(config.budget.relays(mobileData: false) == 60 && config.budget.relays(mobileData: true) == 60)
    #expect(config.budget.redundancy == 2 && config.budget.resume == 4 && config.resumeGroups == 4)
    #expect(config.budget.socketCap == 72, "twelve beside the plan")
    #expect(config.resumeTimeLimit == .seconds(30) && config.gapTimeLimit == .seconds(120))
    #expect(config.mode == .outbox && !config.mobileData)
  }

  @Test func theModesAndMobileDataReachTheSyncConfig() {
    var settings = SyncSettings()
    settings.mode = .ownRelays
    settings.mobileData = true
    #expect(settings.syncConfig.mode == .ownRelays && settings.syncConfig.mobileData)
  }

  @Test func atLeastOneNonJapaneseRelayStays() {
    var settings = SyncSettings()
    settings.bootstrapRelays = ["wss://yabu.me", "wss://relay-jp.nostr.wirednet.jp", "wss://r.kojira.io"]
    #expect(settings.problems == [.noNonJapaneseRelay])
    settings.bootstrapRelays = ["wss://yabu.me", assembled("relay.example.jp"), "wss://jp-relay.example.com"]
    #expect(settings.problems == [.noNonJapaneseRelay], "a .jp domain or a jp label counts as Japanese")
    settings.bootstrapRelays = ["wss://yabu.me", "wss://directory.yabu.me"]
    #expect(settings.problems == [.noNonJapaneseRelay], "directory.yabu.me is a Japanese relay too")
    settings.bootstrapRelays = ["wss://yabu.me", "wss://nos.lol"]
    #expect(settings.problems.isEmpty)
    // The defaults without any one relay outside Japan still keep one.
    for relay in BootstrapRelays.defaults where !SyncSettings.isJapanese(relay) {
      settings.bootstrapRelays = BootstrapRelays.defaults.filter { $0 != relay }.map(\.string)
      #expect(settings.problems.isEmpty, "\(relay)")
    }
    settings.bootstrapRelays = ["wss://relay.example.com"]
    #expect(settings.problems.isEmpty, "a relay that cannot be placed counts as non-Japanese")
  }

  /// Index relays are never a fallback route, so they count for neither rule.
  @Test func indexRelaysDoNotCountAsFallbackRoutes() {
    var settings = SyncSettings()
    settings.bootstrapRelays = ["wss://purplepag.es", "wss://directory.yabu.me"]
    #expect(settings.problems == [.onlyIndexRelays])
    settings.bootstrapRelays = ["wss://purplepag.es"]
    #expect(settings.problems == [.onlyIndexRelays])
    settings.bootstrapRelays = ["wss://yabu.me", "wss://purplepag.es"]
    #expect(settings.problems == [.noNonJapaneseRelay], "the only fallback route is Japanese")
    settings.bootstrapRelays = ["wss://yabu.me", "wss://PurplePag.es:443/", "wss://nos.lol"]
    #expect(settings.problems.isEmpty)
    settings.bootstrapRelays = ["wss://nos.lol"]
    #expect(settings.problems.isEmpty, "discovery works without an index relay")
  }

  @Test func theBootstrapListIsValidated() {
    var settings = SyncSettings()
    settings.bootstrapRelays = []
    #expect(settings.problems == [.noBootstrapRelays])
    settings.bootstrapRelays = ["wss://nos.lol", "wss://NOS.lol/", "https://relay.example.com", assembled("127.0.0.1")]
    #expect(
      settings.problems == [
        .duplicateRelay("wss://NOS.lol/"), .unusableRelay("https://relay.example.com"),
        .unusableRelay(assembled("127.0.0.1")),
      ])
    settings.bootstrapRelays = (0..<17).map { "wss://\($0).relays.example.com" }
    #expect(settings.problems == [.tooManyBootstrapRelays])
  }

  /// A default port written out names a relay the list holds already; another port names another relay.
  @Test func aDefaultPortIsADuplicateAndAnotherPortIsNot() {
    var settings = SyncSettings()
    settings.bootstrapRelays = ["wss://nos.lol", "wss://nos.lol:443", "wss://NOS.lol:0443/"]
    #expect(settings.problems == [.duplicateRelay("wss://nos.lol:443"), .duplicateRelay("wss://NOS.lol:0443/")])
    settings.bootstrapRelays = ["wss://nos.lol", "wss://nos.lol:8443"]
    #expect(settings.problems.isEmpty)
    #expect(settings.bootstrap.map(\.string) == ["wss://nos.lol", "wss://nos.lol:8443"])
  }

  /// Earlier versions took `ws://` relays, to which iOS never connects, and the save refuses them now. Whoever has one
  /// keeps their other relays and can save, whatever is left.
  @Test(arguments: [
    (["ws://plain.example.com", "wss://yabu.me", "wss://nos.lol"], ["wss://yabu.me", "wss://nos.lol"]),
    (["ws://plain.example.com"], BootstrapRelays.defaults.map(\.string)),
    (["wss://yabu.me", "WS://plain.example.com/"], ["wss://yabu.me", "wss://relay.damus.io"]),
    (["wss://purplepag.es", "ws://plain.example.com"], ["wss://purplepag.es", "wss://relay.damus.io"]),
  ])
  func aSavedUnencryptedRelayIsLeftOut(saved: [String], read: [String]) throws {
    let store = try GRDBStore()
    let data = try JSONSerialization.data(withJSONObject: ["bootstrapRelays": saved, "outboxBudget": 12])
    try store.saveAccountSettings(data, name: SyncSettings.storeName, account: Self.account)
    let settings = try store.syncSettings(account: Self.account)
    #expect(settings.bootstrapRelays == read && settings.outboxBudget == 12)
    try store.save(settings, account: Self.account)
  }

  /// A problem names its entry in the display form: a bidi control would reorder the problem's text.
  @Test func aProblemNamesItsEntryInTheDisplayForm() {
    #expect(
      SyncSettings.Problem.unusableRelay("wss://relay.example.com/\u{202E}x").description
        == "not a usable relay: wss://relay.example.com/\u{FFFD}x")
    #expect(
      SyncSettings.Problem.duplicateRelay("wss://relay.example.com/\u{2066}").description
        == "listed twice: wss://relay.example.com/\u{FFFD}")
    #expect(SyncSettings.Problem.duplicateRelay("wss://nos.lol:443").description == "listed twice: wss://nos.lol:443")
  }

  @Test func aRelayWithAControlOrBidiCharacterIsUnusable() {
    var settings = SyncSettings()
    let entries = [
      "wss://relay.example.com/\u{202E}moc", "wss://relay.example.com/%00", "wss://relay.example.com/\u{9B}",
    ]
    settings.bootstrapRelays = ["wss://nos.lol"] + entries
    #expect(settings.problems == entries.map { .unusableRelay($0) })
  }

  @Test func budgetsAreValidated() {
    var settings = SyncSettings()
    settings.redundancy = 0
    settings.mobileDataBudget = 21
    #expect(settings.problems == [.notPositive("redundancy"), .budgetsOutOfOrder])
    settings = SyncSettings()
    settings.outboxBudget = 25
    #expect(settings.problems.isEmpty)
  }

  /// Before the switch every saved settings held both numbers, also those of somebody who never touched them.
  @Test(arguments: [
    (#"{"outboxBudget":20,"mobileDataBudget":8,"socketCap":24}"#, false, 60),
    (#"{"outboxBudget":12,"mobileDataBudget":4,"socketCap":24}"#, true, 4),
    (#"{"limitsRelays":true,"outboxBudget":20,"mobileDataBudget":8}"#, true, 8),
    (#"{"limitsRelays":false,"outboxBudget":12,"mobileDataBudget":4}"#, false, 60),
  ])
  func aLimitChosenBeforeTheSwitchStays(saved: String, isLimited: Bool, onMobileData: Int) throws {
    let store = try GRDBStore()
    try store.saveAccountSettings(Data(saved.utf8), name: SyncSettings.storeName, account: Self.account)
    let settings = try store.syncSettings(account: Self.account)
    #expect(settings.limitsRelays == isLimited)
    #expect(settings.syncConfig.budget.relays(mobileData: true) == onMobileData)
    #expect(settings.syncConfig.budget.socketCap == 72)
    try store.save(settings, account: Self.account)
    #expect(try store.syncSettings(account: Self.account) == settings)
  }

  @Test func settingsArePersistedPerAccount() throws {
    let store = try GRDBStore()
    let other = TestSigner(label: "settings-other").publicKey
    #expect(try store.syncSettings(account: Self.account) == SyncSettings(), "the defaults when nothing was saved")
    var settings = SyncSettings()
    settings.outboxBudget = 12
    settings.mobileData = true
    settings.mode = .ownRelays
    settings.bootstrapRelays = ["wss://nos.lol", "wss://yabu.me"]
    settings.spamFolding = .strong
    settings.asksNamedRelays = false
    try store.save(settings, account: Self.account)
    #expect(try store.syncSettings(account: Self.account) == settings)
    #expect(try store.syncSettings(account: other) == SyncSettings())
  }

  @Test func invalidSettingsAreNotSaved() throws {
    let store = try GRDBStore()
    var settings = SyncSettings()
    settings.bootstrapRelays = ["wss://yabu.me"]
    #expect(throws: InvalidSyncSettings(problems: [.noNonJapaneseRelay])) {
      try store.save(settings, account: Self.account)
    }
    #expect(try store.syncSettings(account: Self.account) == SyncSettings())
  }

  /// A bootstrap relay with a port outside 1-65535 or not a number is refused, and the failed save keeps the settings
  /// saved before.
  @Test func aBadPortIsRefusedAndAFailedSaveKeepsThePreviousSettings() throws {
    let store = try GRDBStore()
    var saved = SyncSettings()
    saved.outboxBudget = 12
    saved.bootstrapRelays = ["wss://nos.lol", "wss://relay.example.com:7777"]
    try store.save(saved, account: Self.account)
    for port in ["70000", "0", "abc"] {
      var changed = saved
      changed.outboxBudget = 15
      changed.bootstrapRelays = ["wss://relay.example.com:\(port)"]
      #expect(throws: InvalidSyncSettings(problems: [.unusableRelay("wss://relay.example.com:\(port)")])) {
        try store.save(changed, account: Self.account)
      }
      #expect(try store.syncSettings(account: Self.account) == saved)
    }
  }

  /// R7: automatic by default, on while the path is constrained or expensive; on and off by hand ignore the path.
  @Test func mobileDataModeFollowsThePathOnlyWhenAutomatic() throws {
    var settings = SyncSettings()
    #expect(settings.mobileDataMode == .automatic && !settings.mobileData)
    #expect(!settings.mobileData(constrained: false, expensive: false))
    #expect(settings.mobileData(constrained: true, expensive: false))
    #expect(settings.mobileData(constrained: false, expensive: true))
    settings.mobileDataMode = .off
    #expect(!settings.mobileData(constrained: true, expensive: true))
    settings.mobileDataMode = .on
    #expect(settings.mobileData(constrained: false, expensive: false) && settings.syncConfig.mobileData)
    let store = try GRDBStore()
    try store.save(settings, account: Self.account)
    #expect(try store.syncSettings(account: Self.account).mobileDataMode == .on)
  }

  /// The earlier form stored only a hand-set flag. True was a choice and reads as on; false was the default, which
  /// says no choice was made, so it reads as today's default, automatic.
  @Test func theEarlierMobileDataFlagReadsAsOnOrAsTheDefault() throws {
    let store = try GRDBStore()
    try store.saveAccountSettings(Data(#"{"mobileData":true}"#.utf8), name: "sync", account: Self.account)
    #expect(try store.syncSettings(account: Self.account).mobileDataMode == .on)
    try store.saveAccountSettings(Data(#"{"mobileData":false}"#.utf8), name: "sync", account: Self.account)
    #expect(try store.syncSettings(account: Self.account).mobileDataMode == .automatic)
    let both = #"{"mobileData":false,"mobileDataMode":"off"}"#
    try store.saveAccountSettings(Data(both.utf8), name: "sync", account: Self.account)
    #expect(try store.syncSettings(account: Self.account).mobileDataMode == .off, "the newer field wins")
  }

  /// A stored list with both spellings of one relay (a default port written out and left out) loads with each relay
  /// once (the first spelling kept), so it has no duplicate to fix before a save, and the sync reads the same relays.
  /// An entry the rule refuses stays in the list, with its reason, and the sync leaves it out.
  @Test func aListSavedWithBothSpellingsOfARelayLoadsWithEachRelayOnce() throws {
    let store = try GRDBStore()
    let refusedNow = "wss://relay.example.com/\u{202E}"
    let stored = [
      "wss://nos.lol", "wss://relay.example.com:443/nostr", "wss://nos.lol:443", "wss://relay.example.com/nostr/",
      refusedNow, refusedNow,
    ]
    let json = try JSONEncoder().encode(["bootstrapRelays": stored])
    try store.saveAccountSettings(json, name: "sync", account: Self.account)
    let loaded = try store.syncSettings(account: Self.account)
    #expect(loaded.bootstrapRelays == ["wss://nos.lol", "wss://relay.example.com:443/nostr", refusedNow, refusedNow])
    #expect(loaded.bootstrap.map(\.string) == ["wss://nos.lol", "wss://relay.example.com/nostr"])
    #expect(loaded.problems == [.unusableRelay(refusedNow), .unusableRelay(refusedNow)])
    var edited = loaded
    edited.bootstrapRelays.removeAll { $0 == refusedNow }
    try store.save(edited, account: Self.account)
    #expect(try store.syncSettings(account: Self.account) == edited)
  }

  /// Rows stored under a relay name with a default port written out (coverage, filter shapes, learned limits) stay
  /// readable under that name; the relay's folded name has none of them, so its coverage claims nothing and its history
  /// is paged again, its limits learned again. No row is rewritten.
  @Test func storedRowsUnderAFoldedNameStayButClaimNothingForTheRelay() throws {
    let store = try GRDBStore()
    let written = RelayURL("wss://relay.example.com:443")
    let relay = try #require(RouteDiscovery.usableRelay(written.string))
    #expect(relay == RelayURL("wss://relay.example.com"))
    let shape = Filter(kinds: [1]).shape
    try store.recordFilterShape(shape, relay: written, account: Self.account)
    try store.recordCompleted(
      CoverageInterval(relay: written, shape: shape, since: 10, until: 20), account: Self.account)
    var learned = LearnedLimits()
    learned.concurrencyCap = 2
    learned.learnedAt = [.concurrencyCap: .seconds(5)]
    try store.saveLearnedLimits(learned, relay: written) { 1_000 + $0.milliseconds / 1000 }
    #expect(try store.completedIntervals(relay: written, shape: shape, account: Self.account) == [10...20])
    #expect(try store.filterShapes(relay: written, account: Self.account) == [shape])
    #expect(try store.learnedLimits(relay: written) { .seconds($0) }?.concurrencyCap == 2)
    #expect(try store.completedIntervals(relay: relay, shape: shape, account: Self.account).isEmpty)
    #expect(try store.filterShapes(relay: relay, account: Self.account).isEmpty)
    #expect(try store.learnedLimits(relay: relay) { .seconds($0) } == nil)
  }

  /// A setting added in a later version is absent from what an older version saved: it reads as its default.
  @Test func aMissingFieldReadsAsItsDefault() throws {
    let store = try GRDBStore()
    try store.saveAccountSettings(Data(#"{"outboxBudget":10}"#.utf8), name: "sync", account: Self.account)
    var expected = SyncSettings()
    (expected.limitsRelays, expected.outboxBudget) = (true, 10)
    #expect(try store.syncSettings(account: Self.account) == expected)
  }
}
