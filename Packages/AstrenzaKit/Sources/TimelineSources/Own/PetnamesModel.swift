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
/// outside a list reads `shown`; a list is told (`follow(_:)`), since a name can change the height of a row. What acts on
/// somebody, or is about money or a message, reads `names`.
@MainActor @Observable
public final class PetnamesModel {
  /// Under no mask.
  public private(set) var names = Petnames.none
  /// The same, with everybody masked while the user has that on.
  public private(set) var shown = Petnames.none

  @ObservationIgnored private let mask: @MainActor () -> PeopleMask?
  @ObservationIgnored private let read: () async throws -> Data?
  @ObservationIgnored private let save: (Data) throws -> Void
  /// They were read: before, a new one would be saved over the others.
  @ObservationIgnored private var isRead = false
  @ObservationIgnored private var loading: Task<Void, Never>?
  @ObservationIgnored private var lists: [Listener] = []

  private struct Listener {
    weak var list: (any NamesPeople)?
    let known: PublicKey?
  }

  /// `read`: what `save` was given last; nil when that was never. `mask` is asked again when something observable it
  /// reads changes.
  public init(
    read: @escaping () async throws -> Data?, save: @escaping (Data) throws -> Void,
    mask: @escaping @MainActor () -> PeopleMask? = { nil }
  ) {
    (self.read, self.save, self.mask) = (read, save, mask)
    followMask()
  }

  private func followMask() {
    let mask = withObservationTracking(mask) { [weak self] in
      // It is told before the value is the new one.
      Task { @MainActor in self?.followMask() }
    }
    show(names, under: mask)
  }

  /// Reads what is stored, once. The first rows wait for it, or they would show other names for a moment.
  public func load() async {
    let running = loading ?? Task { await readNames() }
    loading = running
    await running.value
    if !isRead { loading = nil }
  }

  private func readNames() async {
    guard let stored = try? await read().map({ try Petnames(stored: $0) }) ?? Petnames.none else { return }
    isRead = true
    show(stored, under: shown.mask)
  }

  /// Gives the person this name, or takes theirs away when it is empty. False when that could not be saved: then nothing
  /// changed.
  public func give(_ name: String, to person: PublicKey) -> Bool {
    guard isRead else { return false }
    var new = names
    new.give(name, to: person)
    guard new != names else { return true }
    do { try save(new.storedForm()) } catch { return false }
    show(new, under: shown.mask)
    return true
  }

  /// The list shows the names now, and every later change as long as it lives. `known`: whose own page it is, where the
  /// user looks up who somebody is; they are never masked there.
  public func follow(_ list: some NamesPeople, knowing known: PublicKey? = nil) {
    lists = lists.filter { $0.list != nil } + [Listener(list: list, known: known)]
    list.setPetnames(shown(knowing: known))
  }

  private func show(_ new: Petnames, under mask: PeopleMask?) {
    var masked = new
    masked.mask = mask
    guard masked != shown else { return }
    (names, shown) = (new, masked)
    for listener in lists { listener.list?.setPetnames(shown(knowing: listener.known)) }
  }

  private func shown(knowing known: PublicKey?) -> Petnames {
    var shown = shown
    if let known { shown.mask?.besides.insert(known) }
    return shown
  }
}

extension HomeTimelineSource: NamesPeople {
  /// A name that wraps the text of a shown row anew is a declared change, as what a late profile changes.
  public func setPetnames(_ petnames: Petnames) {
    resolved(materializer.name(petnames))
    updateHeader { $0.name(petnames) }
  }
}
