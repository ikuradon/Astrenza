import Foundation
import HomeTimeline
import NostrKit

/// How long a mute made on this device lasts.
public enum MuteLength: CaseIterable, Hashable, Sendable {
  case sixHours
  case day
  case week
  case month
  case forGood

  func end(from now: Int64) -> Int64? {
    switch self {
    case .sixHours: now + 6 * 3_600
    case .day: now + 86_400
    case .week: now + 7 * 86_400
    // Of any length: the day of the month is nothing anybody waits for.
    case .month: now + 30 * 86_400
    case .forGood: nil
    }
  }
}

/// The person the user is told about: the account's list from other apps mutes them, which is never changed here.
public struct MuteNotice: Hashable, Sendable {
  public let person: PublicKey
  public let name: String
}

/// A mute that was ended, as it was, to be put back where it stood.
public struct LiftedMute: Equatable, Sendable {
  let item: MuteItem
  /// How many stood before it.
  let place: Int
}

/// The mutes made on this device, and what is paused on it.
extension MuteModel {
  /// Mutes something typed in or a person. False when it could not be saved.
  @discardableResult
  public func mute(_ kind: MuteItem.Kind, _ entry: String, for length: MuteLength) throws(MuteRefusal) -> Bool {
    let item = try MuteItem.checked(kind, entry, until: length.end(from: now()))
    return save(items.filter { !$0.isSame(as: item) } + [item])
  }

  /// Nil when there was none, or it could not be saved.
  @discardableResult
  public func remove(_ item: MuteItem) -> LiftedMute? {
    guard let place = items.firstIndex(where: item.isSame) else { return nil }
    let lifted = LiftedMute(item: items[place], place: place)
    return save(items.filter { !$0.isSame(as: item) }) ? lifted : nil
  }

  /// It goes on as before it was lifted, paused and until when it was. Not when the same is muted anew meanwhile, nor
  /// when its time is over.
  public func putBack(_ lifted: LiftedMute) {
    guard !items.contains(where: lifted.item.isSame), !lifted.item.hasEnded(at: now()) else { return }
    var new = items
    new.insert(lifted.item, at: min(lifted.place, new.count))
    save(new)
  }

  /// The user hid one post (docs/spec.md, "Mutes"), on this device and for this account alone. False when it could not be
  /// saved.
  @discardableResult
  public func hide(_ post: PostName) -> Bool {
    isHidden(post) || save(items + [MuteItem(kind: .post, value: post.tagValue)])
  }

  public func showAgain(_ post: PostName) {
    save(items.filter { $0.kind != .post || PostName(tagValue: $0.value) != post })
  }

  public func isHidden(_ post: PostName) -> Bool { rules.posts.contains(post) }

  /// The hidden posts, the one hidden last first.
  public var hiddenPosts: [PostName] {
    items.reversed().filter { $0.kind == .post }.compactMap { PostName(tagValue: $0.value) }
  }

  public func isMuted(_ person: PublicKey) -> Bool { rules.people.contains(person) }

  /// "Unmute" was tapped for a person: unmutes them, or says why it cannot. Returns the mute that is over, if they are
  /// heard again.
  @discardableResult
  public func unmute(_ person: PublicKey, name: String) -> LiftedMute? {
    let item = MuteItem(kind: .person, value: person.hex)
    let lifted = remove(item)
    guard !items.contains(where: item.isSame) else { return nil }
    guard isMuted(person) else { return lifted }
    notice = MuteNotice(person: person, name: name)
    return nil
  }

  /// Pauses a mute, of this device or of the account's list, on this device alone: what it mutes comes back as after its
  /// end, and the mute is still there.
  public func pause(_ item: MuteItem) {
    var paused = items.first(where: item.isSame) ?? item
    paused.isPaused = true
    // The list's goes on without an end.
    if isListed(item) { paused.until = nil }
    save(items.contains(where: item.isSame) ? items.map { $0.isSame(as: item) ? paused : $0 } : items + [paused])
  }

  /// It mutes again, as long as it did.
  public func resume(_ item: MuteItem) {
    // One of the list is on this device only for its pause.
    guard !isListed(item) else {
      remove(item)
      return
    }
    save(items.map { $0.isSame(as: item) ? MuteItem(kind: $0.kind, value: $0.value, until: $0.until) : $0 })
  }

  public func isPaused(_ item: MuteItem) -> Bool { items.contains { $0.isPaused && $0.isSame(as: item) } }

  private func isListed(_ item: MuteItem) -> Bool { (publicItems + privateItems).contains(where: item.isSame) }

  /// The mutes made here, without the hidden posts and what only pauses one of the list.
  public var ownItems: [MuteItem] { items.filter { $0.kind != .post && !($0.isPaused && isListed($0)) } }

  @discardableResult
  private func save(_ new: [MuteItem]) -> Bool {
    do {
      guard readItems else { throw CocoaError(.fileReadUnknown) }
      try source.save(try MuteItem.storedForm(of: new))
    } catch {
      couldNotSave = true
      return false
    }
    items = new
    recompile()
    return true
  }
}
