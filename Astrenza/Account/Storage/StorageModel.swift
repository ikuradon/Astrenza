import Foundation
import NostrKit
import Observation
import Store

/// What the app takes on this device, for what and for which account, how long it is kept, and what cleans it
/// (docs/spec.md, "Storage"). One for the app: a clean-up goes on when the page closes.
@MainActor @Observable
final class StorageModel {
  /// What one account takes.
  struct AccountUse: Identifiable, Sendable {
    let account: PublicKey
    let use: AccountStorage.Use
    var id: PublicKey { account }
    var bytes: Int64 { use.size.file + use.files }
  }

  /// What runs. One thing at a time.
  enum Work: Hashable {
    case counting
    case deletingPictures
    /// So many posts are gone so far.
    case deletingPosts(Int)
    case makingRoom
  }

  /// Posts are to be deleted for their age: the user hears how many before it happens.
  struct Question: Hashable {
    let days: Int
    let count: Int
    let bytes: Int64
  }

  /// What is too old in all accounts together, and about how much it takes.
  struct OldPosts {
    let posts: Int
    let bytes: Int64
    var isEmpty: Bool { posts == 0 }

    init(_ estimates: [RetentionEstimate]) {
      posts = estimates.reduce(0) { $0 + $1.count }
      bytes = estimates.reduce(0) { $0 + $1.bytes }
    }
  }

  /// What a clean-up the user asked for did.
  struct Outcome: Hashable {
    var deleted = 0
    var freed: Int64 = 0
    /// Something is left: a store could not be cleaned now.
    var isIncomplete = false
    /// A store could not be written anew: the device needs so many bytes free for it.
    var needsRoom: Int64?
  }

  /// `nil` until they were read.
  private(set) var accounts: [AccountUse]?
  private(set) var pictures: Int64 = 0
  private(set) var limits: StorageLimits
  var work: Work?
  var question: Question?
  var outcome: Outcome?
  @ObservationIgnored let backend: any AccountBackend
  @ObservationIgnored weak var app: AppModel?
  /// The time now. Tests set it.
  @ObservationIgnored var now: () -> Date = { .now }
  /// After the app came to the front, before it cleans by itself: the timeline comes first.
  @ObservationIgnored var patience = Duration.seconds(30)
  /// Nobody asked for the clean-up that runs, so it makes way for a Home that opens meanwhile.
  @ObservationIgnored var makesWay = false
  @ObservationIgnored private var reads = 0

  init(backend: any AccountBackend) {
    self.backend = backend
    limits = backend.storageLimits
  }

  // MARK: - What there is

  /// Everything together.
  var total: Int64 { pictures + (accounts ?? []).reduce(0) { $0 + $1.bytes } }

  func bytes(of part: StoragePart) -> Int64 {
    let accounts = accounts ?? []
    func inStores(_ part: StoreSize.Part) -> Int64 { accounts.reduce(0) { $0 + ($1.use.size.parts[part] ?? 0) } }
    return switch part {
    case .posts: inStores(.posts)
    case .profilesAndLists: inStores(.profilesAndLists)
    case .pictures: pictures
    case .messages: inStores(.messages)
    case .other: inStores(.other) + accounts.reduce(0) { $0 + $1.use.files }
    case .unused: accounts.reduce(0) { $0 + $1.use.size.unused }
    }
  }

  /// The posts older than the limit now.
  var old: OldPosts { OldPosts((accounts ?? []).map(\.use.old)) }

  /// Reads it all again.
  func read() async {
    reads += 1
    let read = reads
    let bytes = Int64(await backend.pictureCache.diskSize())
    let uses = await uses(days: limits.postDays)
    // A newer one reads what is so now.
    guard read == reads, !Task.isCancelled else { return }
    (pictures, accounts) = (bytes, uses)
  }

  /// What every account takes, and how much of it is older than `days`.
  func uses(days: Int) async -> [AccountUse] {
    var uses: [AccountUse] = []
    for account in backend.accounts {
      guard let storage = try? backend.storage(of: account) else { continue }
      var policy: RetentionPolicy?
      if days > 0 {
        policy = await self.policy(
          for: account, before: await storage.before(days: days, now: now()), keeping: await storage.draftTargets())
      }
      guard let use = await storage.use(policy) else { continue }
      uses.append(AccountUse(account: account, use: use))
    }
    return uses
  }

  /// What may go of the account now, read by the screens it has when it is the one shown.
  func policy(
    for account: PublicKey, before second: Int64, keeping drafts: Set<EventID>, from: Int64 = .min
  ) async -> RetentionPolicy {
    if let tabs = app?.tabs, tabs.session.account == account {
      return await tabs.retentionPolicy(before: second, keeping: drafts, from: from)
    }
    return RetentionPolicy(
      before: second, accounts: [account], keptEvents: drafts.union(backend.draftKeepers.targets(of: account)),
      from: from)
  }

  // MARK: - Pictures

  /// How much the pictures may take, and how long one stays that is not shown. Counts at once.
  func limitPictures(bytes: Int? = nil, days: Int? = nil) async {
    var new = limits
    new.pictureBytes = bytes ?? new.pictureBytes
    new.pictureDays = days ?? new.pictureDays
    guard new != limits else { return }
    keep(new)
    await backend.pictureCache.setLimits(new.pictures)
    await read()
  }

  func deletePictures() async {
    guard work == nil else { return }
    work = .deletingPictures
    outcome = nil
    await backend.pictureCache.deletePictures()
    await read()
    work = nil
  }

  func keep(_ limits: StorageLimits) {
    self.limits = limits
    backend.storageLimits = limits
  }
}

/// What the page tells apart, in the order of its bar.
enum StoragePart: Hashable, CaseIterable {
  case posts
  case profilesAndLists
  case pictures
  case messages
  case other
  /// Of the stores: room that what comes next fills before they grow.
  case unused
}
