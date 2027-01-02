import HomeTimeline
import NostrKit
import Observation
import Store
import StoreCore
import TimelineSources

/// Who posts what is written in a composer (docs/spec.md, "The composer"): the account it was opened for, or another one
/// of this device that was chosen for this draft.
@MainActor @Observable
final class ComposerAuthor {
  /// The account the composer was opened for: what is written and its pictures stay its draft, whoever posts them.
  @ObservationIgnored let home: AccountWriter
  /// Signs, uploads and sends.
  private(set) var writer: AccountWriter
  private(set) var suggestions: ComposerSuggestions
  /// Nil until it was read; one that is not stored is an empty one.
  private(set) var profile: HomeProfile?
  /// Another account is being opened, which may wait for what it was sending.
  private(set) var isChanging = false
  @ObservationIgnored private var borrowed: BorrowedWriter?
  @ObservationIgnored private var isClosed = false

  init(_ home: AccountWriter) {
    (self.home, writer) = (home, home)
    suggestions = ComposerSuggestions(writer: home, petnames: home.petnames)
  }

  /// The accounts that can post it, in the order of the list; empty when there is no choice.
  var choices: [AccountListEntry] {
    guard let signing = home.others?.signingAccounts, signing.contains(where: { $0.account != writer.account }) else {
      return []
    }
    // The list may not know yet that the one that writes can.
    return signing.contains { $0.account == writer.account }
      ? signing : [AccountListEntry(account: writer.account, name: profile?.name)] + signing
  }

  /// As the list of accounts has it, on one line.
  var name: String { ownName ?? HomeKeyLabel.short(writer.account) }

  /// Nil: it has none, and its key stands for it.
  var ownName: String? {
    let entry = home.others?.signingAccounts.first { $0.account == writer.account }
    return (entry?.shownName ?? profile?.name).map(NotSentSection.line)
  }

  /// False: it cannot be opened or cannot sign, and nothing changed; or the composer closed meanwhile. The profile is to
  /// be read after it.
  func change(to account: PublicKey, for place: DraftPlace) async -> Bool {
    guard !isChanging, account != writer.account else { return account == writer.account }
    isChanging = true
    defer { isChanging = false }
    var new: BorrowedWriter?
    if account != home.account {
      new = await home.others?.borrow(account, for: place, of: home)
      guard new != nil, !isClosed else {
        new?.giveBack()
        return false
      }
    }
    borrowed?.giveBack()
    borrowed = new
    writer = new?.writer ?? home
    suggestions = ComposerSuggestions(writer: writer, petnames: home.petnames)
    profile = nil
    return true
  }

  func readProfile() async {
    guard profile == nil else { return }
    let asked = writer
    let read = await asked.read { [account = asked.account] in try ComposerModel.profile(of: account, in: $0) }
    // Another account was chosen meanwhile.
    if asked === writer { profile = read ?? HomeProfile(name: nil, picture: nil) }
  }

  /// The composer is gone and nothing of it is being posted: the other account goes on with what it sends and ends.
  func close() {
    isClosed = true
    borrowed?.giveBack()
    borrowed = nil
  }
}
