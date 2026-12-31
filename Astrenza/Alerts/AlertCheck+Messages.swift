import AccountKeys
import AlertCore
import DirectMessages
import NostrCrypto
import NostrKit
import TimelineSources

/// Direct messages in a look for news (docs/spec.md, "Notifications"). An event only says that something is for the
/// account: it may be the account's own copy, or from somebody muted. So nothing is told, and nothing noted as told, but
/// what could be opened, with a key that is on this device and can be read now.
extension AlertCheck {
  /// What the badge of the Messages tab counts, and was not told yet.
  func messages(to account: PublicKey) async -> [Alert] {
    guard !isOver, let book = books.book(of: account, at: now()), book.choices.kinds.contains(.message),
      backend.keys.canSign(for: account)
    else { return [] }
    let new =
      if let tabs = app()?.tabs, tabs.session.account == account {
        await tabs.messages.newMessages { self.isOver }
      } else {
        await openMessages(of: account)
      }
    let (time, begin) = (now(), book.newsBegins(at: now()))
    return new.filter { $0.time > begin && !book.isAnnounced($0.event) }
      .map { Alert(messageIn: $0.event, to: account, seenAt: time) }
  }

  /// Of an account without a screen: its messages have a box for this look only.
  private func openMessages(of account: PublicKey) async -> [NewMessage] {
    guard let signer = try? backend.keys.signer(for: account), let box = try? backend.messageBox(for: account)
    else { return [] }
    let isOpen = await openAll(in: box, by: signer)
    let summaries = isOpen ? await box.summaries(without: mutes(of: account).people) : []
    await box.close()
    guard !summaries.isEmpty, let store = try? backend.timelineStore(for: account) else { return [] }
    let follows = await AccountSession.follows(of: account, in: store) ?? []
    return summaries.filter { !$0.isRequest(to: account, following: follows) }.flatMap(\.new)
  }

  /// False: it cannot be read, or the look ended before.
  private func openAll(in box: MessageBox, by signer: any AccountSigner) async -> Bool {
    do {
      try await box.load()
      var opened = 0
      while !isOver, opened < MessagesModel.openLimit {
        let count = try await box.openNext(by: signer)
        guard count > 0 else { break }
        opened += count
      }
      return !isOver
    } catch { return false }
  }
}
