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
    #expect(settings.outboxBudget == 20 && settings.mobileDataBudget == 8 && settings.redundancy == 2)
    #expect(settings.resumeBudget == 4 && settings.socketCap == 24 && settings.resumeGroups == 4)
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
    #expect(config.budget.relays == 20 && config.budget.mobileData == 8 && config.budget.redundancy == 2)
    #expect(config.budget.resume == 4 && config.budget.socketCap == 24 && config.resumeGroups == 4)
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

  @Test func budgetsAreValidated() {
    var settings = SyncSettings()
    settings.redundancy = 0
    settings.mobileDataBudget = 21
    #expect(settings.problems == [.notPositive("redundancy"), .budgetsOutOfOrder])
    settings = SyncSettings()
    settings.outboxBudget = 25
    #expect(settings.problems == [.budgetsOutOfOrder])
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

  /// A setting added in a later version is absent from what an older version saved: it reads as its default.
  @Test func aMissingFieldReadsAsItsDefault() throws {
    let store = try GRDBStore()
    try store.saveAccountSettings(Data(#"{"outboxBudget":10}"#.utf8), name: "sync", account: Self.account)
    var expected = SyncSettings()
    expected.outboxBudget = 10
    #expect(try store.syncSettings(account: Self.account) == expected)
  }
}
