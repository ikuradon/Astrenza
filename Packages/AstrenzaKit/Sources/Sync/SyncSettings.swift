import AstrenzaCore
import Foundation
import NostrKit
import RelayCore
import Store
import SyncCore

/// The sync settings of one account, with their defaults (decision 0002: S1, R7-R10; plan 5.2, 5.7). Persisted per
/// account as JSON in the store's `account_settings` table (migration v2), outside the event tables: decoding fills a
/// missing field with its default, so adding a setting later needs no schema change (decision 0004).
public struct SyncSettings: Hashable, Sendable, Codable {
  /// How the home timeline reads (R8/R9).
  public enum Mode: String, Hashable, Sendable, Codable {
    case outbox
    case ownRelays
  }

  /// The user limits how many relays are read, to `outboxBudget`, and to `mobileDataBudget` in mobile data mode. Without
  /// that as many are read as it takes for everybody to have two (`OutboxBudget`).
  public var limitsRelays = false
  /// The limit: outbox relays plus the account's own read relays.
  public var outboxBudget = Self.usualLimit.relays
  public var mobileDataBudget = Self.usualLimit.mobileData
  /// Relays each author is read from, where possible.
  public var redundancy = 2
  /// Relays a resume burst pages at once.
  public var resumeBudget = 4
  /// Sockets the pool may hold in all (plan 5.2), the discovery plan's included. Not saved.
  public var socketCap = OutboxBudget().socketCap
  /// Ranges a relay's resume may page at once.
  public var resumeGroups = 4
  /// Time limits of a resume range and of a gap fill range, in seconds.
  public var resumeTimeLimitSeconds = 30
  public var gapTimeLimitSeconds = 120
  /// Mobile data mode (R7): automatic (on while the network path is constrained or expensive), or on or off by hand.
  public enum MobileDataMode: String, Hashable, Sendable, Codable, CaseIterable {
    case automatic
    case on
    case off
  }

  public var mobileDataMode = MobileDataMode.automatic

  /// Mobile data mode before the network path is known: on only when it is set on by hand. Setting it sets the mode
  /// on or off by hand.
  public var mobileData: Bool {
    get { mobileDataMode == .on }
    set { mobileDataMode = newValue ? .on : .off }
  }

  /// Whether mobile data mode is on under this setting on the path (an unknown path counts as neither constrained nor
  /// expensive).
  public func mobileData(constrained: Bool, expensive: Bool) -> Bool {
    switch mobileDataMode {
    case .automatic: constrained || expensive
    case .on: true
    case .off: false
    }
  }
  public var mode = Mode.outbox
  /// A post known by its id only is also asked for on the relays that other people's posts name for it, and a list on
  /// those its address names. Such a relay is nobody's the account chose, and it sees the device's IP address (decision
  /// 0005, owner decision 4).
  public var asksNamedRelays = true
  /// The bootstrap relays for discovery (R10), editable; at least one that is not an index relay stays, and of those
  /// at least one non-Japanese.
  public var bootstrapRelays = BootstrapRelays.defaults.map(\.string)
  /// The relay searches go to, entered on this device for an account without a search list (`SearchRelays`). The sync
  /// does not read it.
  public var searchRelay: String?
  /// What folds in a list of anybody's posts (docs/spec.md, "Search and hashtags").
  public enum SpamFolding: String, Hashable, Sendable, Codable {
    case off
    case standard
    /// Many posts by one person as well.
    case strong
  }

  /// The sync does not read it either.
  public var spamFolding = SpamFolding.standard

  public init() {}

  /// The group name in the store.
  public static let storeName = "sync"

  /// What the limit starts with, and what counts without one in Low Data Mode and with "My relays only".
  static let usualLimit = (relays: OutboxBudget().relays, mobileData: OutboxBudget().mobileData)

  /// Relays the bootstrap list may hold.
  public static let maximumBootstrapRelays = 16

  // MARK: - Validation

  public enum Problem: Hashable, Sendable, CustomStringConvertible {
    case notPositive(String)
    /// The mobile data budget is larger than the normal one.
    case budgetsOutOfOrder
    case noBootstrapRelays
    case tooManyBootstrapRelays
    /// Not a usable relay URL (wss, a public host name).
    case unusableRelay(String)
    case duplicateRelay(String)
    /// Every bootstrap relay is an index relay (purplepag.es, directory.yabu.me): they are never read from, so authors
    /// without a relay list of their own would have no fallback route.
    case onlyIndexRelays
    /// Every bootstrap relay that can be a fallback route is Japanese (R10: at least one non-Japanese relay stays).
    case noNonJapaneseRelay

    public var description: String {
      switch self {
      case .notPositive(let name): "\(name) must be at least 1"
      case .budgetsOutOfOrder: "the mobile data budget must not exceed the relay budget"
      case .noBootstrapRelays: "at least one bootstrap relay is needed"
      case .tooManyBootstrapRelays: "at most \(SyncSettings.maximumBootstrapRelays) bootstrap relays"
      case .unusableRelay(let text): "not a usable relay: \(RelayURL.displayForm(of: text))"
      case .duplicateRelay(let text): "listed twice: \(RelayURL.displayForm(of: text))"
      case .onlyIndexRelays: "keep at least one relay that is not an index relay (index relays only answer lookups)"
      case .noNonJapaneseRelay: "keep at least one relay outside Japan, other than an index relay"
      }
    }
  }

  /// What is wrong with these settings; empty when they can be used and saved.
  public var problems: [Problem] {
    var problems: [Problem] = []
    let counts = [
      ("outbox budget", outboxBudget), ("mobile data budget", mobileDataBudget), ("redundancy", redundancy),
      ("resume budget", resumeBudget), ("socket cap", socketCap), ("resume groups", resumeGroups),
      ("resume time limit", resumeTimeLimitSeconds), ("gap time limit", gapTimeLimitSeconds),
    ]
    problems += counts.filter { $0.1 < 1 }.map { .notPositive($0.0) }
    if mobileDataBudget > outboxBudget { problems.append(.budgetsOutOfOrder) }
    problems += bootstrapProblems
    if let searchRelay, RouteDiscovery.usableRelay(searchRelay) == nil { problems.append(.unusableRelay(searchRelay)) }
    return problems
  }

  private var bootstrapProblems: [Problem] {
    guard !bootstrapRelays.isEmpty else { return [.noBootstrapRelays] }
    var problems: [Problem] = []
    if bootstrapRelays.count > Self.maximumBootstrapRelays { problems.append(.tooManyBootstrapRelays) }
    var seen: Set<RelayURL> = []
    var relays: [RelayURL] = []
    for text in bootstrapRelays {
      guard let relay = RouteDiscovery.usableRelay(text) else {
        problems.append(.unusableRelay(text))
        continue
      }
      if seen.insert(relay).inserted {
        relays.append(relay)
      } else {
        problems.append(.duplicateRelay(text))
      }
    }
    // The rules hold for the relays that can be a fallback route: index relays never are.
    let fallback = relays.filter { !BootstrapRelays.isIndex($0) }
    if !relays.isEmpty, fallback.isEmpty {
      problems.append(.onlyIndexRelays)
    } else if fallback.allSatisfy(Self.isJapanese), !fallback.isEmpty {
      problems.append(.noNonJapaneseRelay)
    }
    return problems
  }

  /// Japanese relays the defaults name.
  static let knownJapaneseHosts: Set<String> = [
    "yabu.me", "relay-jp.nostr.wirednet.jp", "r.kojira.io", "directory.yabu.me",
  ]

  /// Best effort, since the app cannot tell where a relay runs: the Japanese default relays, a `.jp` domain, or a host
  /// with a `jp` label (`jp`, `jp-…`, `…-jp`) count as Japanese; any other relay counts as non-Japanese.
  public static func isJapanese(_ relay: RelayURL) -> Bool {
    guard let host = URLComponents(string: relay.string)?.host?.lowercased() else { return false }
    if knownJapaneseHosts.contains(host) || host.hasSuffix(".jp") { return true }
    return host.split(separator: ".").contains { $0 == "jp" || $0.hasPrefix("jp-") || $0.hasSuffix("-jp") }
  }

  // MARK: - What the sync runs with

  /// The bootstrap relays, normalised, each once (unusable entries left out).
  public var bootstrap: [RelayURL] {
    var seen: Set<RelayURL> = []
    return bootstrapRelays.compactMap(RouteDiscovery.usableRelay).filter { seen.insert($0).inserted }
  }

  /// The sync machine's configuration under these settings.
  public var syncConfig: SyncConfig {
    var config = SyncConfig()
    if limitsRelays {
      (config.budget.relays, config.budget.mobileData, config.budget.isLimited) = (outboxBudget, mobileDataBudget, true)
    }
    config.budget.redundancy = redundancy
    config.budget.resume = resumeBudget
    config.budget.socketCap = socketCap
    config.resumeGroups = resumeGroups
    config.resumeTimeLimit = .seconds(Int64(resumeTimeLimitSeconds))
    config.gapTimeLimit = .seconds(Int64(gapTimeLimitSeconds))
    config.mobileData = mobileData
    config.looks = true
    config.mode = mode == .outbox ? .outbox : .ownRelays
    return config
  }

  // MARK: - Coding

  private enum Key: String, CodingKey {
    case limitsRelays, outboxBudget, mobileDataBudget, redundancy, resumeBudget, resumeGroups, resumeTimeLimitSeconds
    case gapTimeLimitSeconds, mobileData, mobileDataMode, mode, bootstrapRelays, searchRelay, spamFolding
    case asksNamedRelays
  }

  /// A missing field takes its default.
  public init(from decoder: any Decoder) throws {
    self.init()
    let container = try decoder.container(keyedBy: Key.self)
    func read<T: Decodable>(_ key: Key, into value: inout T) throws {
      if let decoded = try container.decodeIfPresent(T.self, forKey: key) { value = decoded }
    }
    try read(.outboxBudget, into: &outboxBudget)
    try read(.mobileDataBudget, into: &mobileDataBudget)
    // Settings from before the switch always hold both numbers: the usual ones say that nobody touched them.
    limitsRelays =
      try container.decodeIfPresent(Bool.self, forKey: .limitsRelays)
      ?? ((outboxBudget, mobileDataBudget) != Self.usualLimit)
    try read(.redundancy, into: &redundancy)
    try read(.resumeBudget, into: &resumeBudget)
    try read(.resumeGroups, into: &resumeGroups)
    try read(.resumeTimeLimitSeconds, into: &resumeTimeLimitSeconds)
    try read(.gapTimeLimitSeconds, into: &gapTimeLimitSeconds)
    // An earlier form stored only a flag, false by default. True was a choice (on); false says no choice was made, so
    // it keeps today's default (automatic).
    if try container.decodeIfPresent(Bool.self, forKey: .mobileData) == true { mobileDataMode = .on }
    try read(.mobileDataMode, into: &mobileDataMode)
    try read(.mode, into: &mode)
    try read(.bootstrapRelays, into: &bootstrapRelays)
    bootstrapRelays = Self.droppingRepeats(Self.droppingUnencrypted(bootstrapRelays))
    searchRelay = try container.decodeIfPresent(String.self, forKey: .searchRelay)
    try read(.spamFolding, into: &spamFolding)
    try read(.asksNamedRelays, into: &asksNamedRelays)
  }

  /// The stored list without the `ws://` relays that earlier versions took. iOS connects to none of them, and the save
  /// refuses them, so the settings screen could save nothing until they were removed by hand. Where the rest could not
  /// be saved, defaults take their place.
  static func droppingUnencrypted(_ entries: [String]) -> [String] {
    let kept = entries.filter { RelayURL(normalizing: $0)?.string.hasPrefix("ws://") != true }
    guard kept.count < entries.count else { return entries }
    guard !kept.isEmpty else { return BootstrapRelays.defaults.map(\.string) }
    var settings = SyncSettings()
    settings.bootstrapRelays = kept
    guard !Set(settings.bootstrapProblems).isDisjoint(with: [.onlyIndexRelays, .noNonJapaneseRelay]) else {
      return kept
    }
    return kept
      + BootstrapRelays.defaults.filter { !BootstrapRelays.isIndex($0) && !isJapanese($0) }.prefix(1).map(\.string)
  }

  /// The stored list without an entry that names a relay an earlier entry names. A stored list with both spellings of
  /// one relay (a default port written out and left out) would hold a duplicate the save refuses, so the settings
  /// screen could save nothing until it was removed by hand. Dropping it loses no relay, and the stored list itself is
  /// rewritten only by the next save. An entry the rule refuses stays, so the screen shows it with its reason; the sync
  /// leaves it out (`bootstrap`).
  static func droppingRepeats(_ entries: [String]) -> [String] {
    var seen: Set<RelayURL> = []
    return entries.filter { entry in RouteDiscovery.usableRelay(entry).map { seen.insert($0).inserted } ?? true }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: Key.self)
    try container.encode(limitsRelays, forKey: .limitsRelays)
    try container.encode(outboxBudget, forKey: .outboxBudget)
    try container.encode(mobileDataBudget, forKey: .mobileDataBudget)
    try container.encode(redundancy, forKey: .redundancy)
    try container.encode(resumeBudget, forKey: .resumeBudget)
    try container.encode(resumeGroups, forKey: .resumeGroups)
    try container.encode(resumeTimeLimitSeconds, forKey: .resumeTimeLimitSeconds)
    try container.encode(gapTimeLimitSeconds, forKey: .gapTimeLimitSeconds)
    try container.encode(mobileDataMode, forKey: .mobileDataMode)
    try container.encode(mode, forKey: .mode)
    try container.encode(bootstrapRelays, forKey: .bootstrapRelays)
    try container.encodeIfPresent(searchRelay, forKey: .searchRelay)
    try container.encode(spamFolding, forKey: .spamFolding)
    try container.encode(asksNamedRelays, forKey: .asksNamedRelays)
  }
}

/// Settings that failed validation; nothing was saved.
public struct InvalidSyncSettings: Error, Hashable, Sendable {
  public let problems: [SyncSettings.Problem]
}

extension GRDBStore {
  /// The account's sync settings: the saved ones, or the defaults when none were saved.
  public func syncSettings(account: PublicKey) throws -> SyncSettings {
    guard let data = try accountSettings(name: SyncSettings.storeName, account: account) else { return SyncSettings() }
    return try JSONDecoder().decode(SyncSettings.self, from: data)
  }

  /// Saves the account's sync settings after validating them.
  public func save(_ settings: SyncSettings, account: PublicKey) throws {
    let problems = settings.problems
    guard problems.isEmpty else { throw InvalidSyncSettings(problems: problems) }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    try saveAccountSettings(try encoder.encode(settings), name: SyncSettings.storeName, account: account)
  }
}
