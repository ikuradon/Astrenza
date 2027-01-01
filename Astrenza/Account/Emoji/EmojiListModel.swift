import Accessibility
import Compose
import HomeTimeline
import NostrKit
import Observation
import RelayCore
import SwiftUI

/// What the user changes in the account's list of custom emoji (docs/spec.md, "Custom emoji"). Each change is made on
/// top of the newest version, like those of the bookmarks: a list is replaced as a whole, and an old one would take
/// back what another app added since.
@MainActor @Observable
final class EmojiListModel {
  /// Those that are not in the list yet, in the order they were made. What shows has them already.
  private(set) var waiting: [EmojiListChange] = []
  /// Why the last one was not written.
  private(set) var problem: WriteProblem?
  /// The screens that say so. Without one the app says it itself.
  @ObservationIgnored private var pages = 0
  @ObservationIgnored private weak var writer: AccountWriter?
  @ObservationIgnored private var isWriting = false
  /// "Edit" is on: whoever puts ten sets into another order changes the list once.
  @ObservationIgnored private var isEditing = false

  init(writer: AccountWriter) { self.writer = writer }

  var canWrite: Bool { writer?.canWrite == true }
  var remote: RemoteSignerModel? { writer?.remote }

  // MARK: What shows

  var sets: [EmojiLists.Named] {
    var sets = writer?.emoji.lists.named ?? []
    for change in waiting {
      switch change {
      case .leave(let set): sets.removeAll { $0.address == set }
      case .order(let order): sets = EmojiListChange.sorted(sets, by: order) { $0.address }
      case .add, .remove: break
      }
    }
    return sets
  }

  /// The single emoji of the list, those of no set.
  var own: [ReactionEmoji] {
    let own = writer?.emoji.lists.sections.first { $0.id.isEmpty }?.emoji ?? []
    let removed = Set(waiting.compactMap { if case .remove(let picture) = $0 { picture } else { nil } })
    return own.filter { emoji in emoji.custom.map { !removed.contains($0.imageURL) } ?? true }
  }

  func has(_ set: EventCoordinate) -> Bool { writer?.emoji.lists.named.contains { $0.address == set } == true }

  /// It is being added or left.
  func isChanging(_ set: EventCoordinate) -> Bool {
    waiting.contains { change in
      switch change {
      case .add(let other, _), .leave(let other): other == set
      case .remove, .order: false
      }
    }
  }

  // MARK: Changes

  func opened() {
    if pages == 0 { problem = nil }
    pages += 1
  }

  func closed() { pages -= 1 }

  func edits(_ isOn: Bool) async {
    isEditing = isOn
    if !isOn, !waiting.isEmpty { await write() }
  }

  /// What is changed while another change is under way goes with the next one, all in one: two made from the same list
  /// would take one of them back.
  func change(_ change: EmojiListChange) async {
    guard canWrite else { return failed(.readOnly) }
    problem = nil
    waiting.append(change)
    if !isEditing { await write() }
  }

  private func write() async {
    guard let writer, !isWriting else { return }
    isWriting = true
    defer { isWriting = false }
    do {
      try await writer.taps.carryOut { () async throws(WriteProblem) in
        while !waiting.isEmpty { try await writeWaiting(by: writer) }
      }
    } catch {
      // All of them: what shows is what the list holds.
      waiting = []
      failed(error)
      await writer.emoji.readLists()
    }
  }

  private func writeWaiting(by writer: AccountWriter) async throws(WriteProblem) {
    let list = try await writer.newest(.emoji)
    let taken = waiting
    var changes: [EmojiListChange] = []
    for change in taken {
      if case .add(let set, _) = change {
        // Where its maker writes, never where it happened to be found: the list is public.
        changes.append(.add(set, relay: await writer.relayHint(for: set.pubkey)))
      } else {
        changes.append(change)
      }
    }
    try await writer.publish { [changes] createdAt in .emojiList(list, changes, createdAt: createdAt) }
    await writer.emoji.readLists()
    waiting.removeFirst(taken.count)
  }

  private func failed(_ new: WriteProblem) {
    guard pages > 0 else {
      writer?.tell(new)
      return
    }
    problem = new
    AccessibilityNotification.Announcement(new.message).post()
  }
}

/// A set to open: one of the account's list, of a reaction or of an address somebody typed.
struct EmojiSetAddress: Hashable, Identifiable {
  let set: EventCoordinate
  /// The relays an address names, where a set may be that its maker's do not have.
  var hints: [RelayURL] = []
  var id: EventCoordinate { self.set }

  /// What the field takes: nil for everything that is no address of a set of emoji.
  init?(typed text: String) {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard case .naddr(let pointer)? = NostrURI.entity(typed: text), pointer.coordinate.kind == EmojiList.setKind else {
      return nil
    }
    self.init(set: pointer.coordinate, hints: TimelineListChoice.hints(of: pointer))
  }

  init(set: EventCoordinate, hints: [RelayURL] = []) { (self.set, self.hints) = (set, hints) }
}
