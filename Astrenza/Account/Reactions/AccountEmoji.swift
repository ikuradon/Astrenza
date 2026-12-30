import HomeTimeline
import NostrKit
import Observation
import StoreCore
import SyncCore
import TimelineSources

/// The account's own custom emoji (NIP-51): its emoji list, which comes with its other lists, and the sets that names,
/// asked from the relays of whoever made them when a sheet to choose an emoji opens, once while the app runs.
@MainActor @Observable
final class AccountEmoji {
  private(set) var lists = EmojiLists(list: nil, sets: [])
  @ObservationIgnored private weak var writer: AccountWriter?
  /// The sets the relays were asked for.
  @ObservationIgnored private var asked: Set<EventCoordinate> = []

  init(writer: AccountWriter) { self.writer = writer }

  func open() async {
    let wanted = await read().filter { !asked.contains($0) }
    guard !wanted.isEmpty, let sync = writer?.sync else { return }
    let makers = Set(wanted.map(\.pubkey)).sorted()
    async let sets = answers(
      QuerySpec(
        authors: makers, kinds: [EmojiLists.setKind], tags: ["d": Set(wanted.map(\.identifier)).sorted()], pages: 1,
        recordsCoverage: false), from: sync)
    // A relay may go on sending a set its maker deleted.
    async let deletions = answers(
      QuerySpec(
        authors: makers, kinds: [5], tags: ["a": wanted.map(\.description).sorted()], pages: 1, recordsCoverage: false),
      from: sync)
    if await (sets, deletions) == (true, true) { asked.formUnion(wanted) }
    _ = await read()
  }

  /// False: nobody answered, and it is worth asking again.
  private func answers(_ spec: QuerySpec, from sync: any AccountSync) async -> Bool {
    for await case .ended(let end) in await sync.query(spec, readsLocal: false) {
      return !PostDetailModel.isUnanswered(end)
    }
    return false
  }

  /// Asks nobody.
  func readLists() async { _ = await read() }

  /// What the store has; returns the sets the list names.
  private func read() async -> [EventCoordinate] {
    guard let writer else { return [] }
    let account = writer.account
    let read = await writer.read { store in
      let list = try store.events(matching: Filter(authors: [account], kinds: [EmojiLists.listKind], limit: 1)).first
      let named = EmojiLists.sets(in: list)
      let sets =
        named.isEmpty
        ? []
        : try store.events(
          matching: Filter(
            authors: named.map(\.pubkey), kinds: [EmojiLists.setKind], tagValues: ["d": named.map(\.identifier)]))
      let deleted = try store.deleted(among: sets)
      return (
        named,
        EmojiLists(
          list: list, sets: sets.filter { !deleted.contains($0.id) }, loadable: HomeTimelineSource.isLoadable)
      )
    }
    guard let (named, found) = read else { return [] }
    if found != lists { lists = found }
    return named
  }
}
