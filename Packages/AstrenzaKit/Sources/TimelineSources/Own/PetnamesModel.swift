import Foundation
import HomeTimeline
import NostrKit
import Observation

/// A list whose rows show people by the names the user gave them.
@MainActor
public protocol NamesPeople: AnyObject {
  /// What shows draws them from now on, as it takes a profile that comes late.
  func setPetnames(_ petnames: Petnames)
}

/// The names an account gave people (docs/spec.md, "Profile"): kept on this device and never sent. What shows somebody
/// outside a list reads `names`; a list is told (`follow(_:)`), since a name can change the height of a row.
@MainActor @Observable
public final class PetnamesModel {
  public private(set) var names = Petnames.none

  @ObservationIgnored private let read: @Sendable () throws -> Data?
  @ObservationIgnored private let save: (Data) throws -> Void
  /// They were read: before, a new one would be saved over the others.
  @ObservationIgnored private var isRead = false
  @ObservationIgnored private var loading: Task<Void, Never>?
  @ObservationIgnored private var lists: [Listener] = []

  private struct Listener {
    weak var list: (any NamesPeople)?
  }

  /// `read`: what `save` was given last; nil when that was never.
  public init(read: @escaping @Sendable () throws -> Data?, save: @escaping (Data) throws -> Void) {
    (self.read, self.save) = (read, save)
  }

  /// Reads what is stored, once. The first rows wait for it, or they would show other names for a moment.
  public func load() async {
    let running = loading ?? Task { await readNames() }
    loading = running
    await running.value
    if !isRead { loading = nil }
  }

  private func readNames() async {
    let read = read
    let stored = try? await Task.detached { try read().map { try Petnames(stored: $0) } ?? Petnames.none }.value
    guard let stored else { return }
    isRead = true
    show(stored)
  }

  /// Gives the person this name, or takes theirs away when it is empty. False when that could not be saved: then nothing
  /// changed.
  public func give(_ name: String, to person: PublicKey) -> Bool {
    guard isRead else { return false }
    var new = names
    new.give(name, to: person)
    guard new != names else { return true }
    do { try save(new.storedForm()) } catch { return false }
    show(new)
    return true
  }

  /// The list shows the names now, and every later change as long as it lives.
  public func follow(_ list: some NamesPeople) {
    lists = lists.filter { $0.list != nil } + [Listener(list: list)]
    list.setPetnames(names)
  }

  private func show(_ new: Petnames) {
    guard new != names else { return }
    names = new
    for listener in lists { listener.list?.setPetnames(new) }
  }
}

extension HomeTimelineSource: NamesPeople {
  /// A name that wraps the text of a shown row anew is a declared change, as what a late profile changes.
  public func setPetnames(_ petnames: Petnames) {
    resolved(materializer.name(petnames))
    updateHeader { $0.name(petnames) }
  }
}
