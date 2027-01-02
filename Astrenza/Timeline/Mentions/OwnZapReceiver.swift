import NostrKit
import TimelineSources
import ZapCore

/// What makes a zap of the account count (NIP-57): the lightning address in its profile, and the key its server signs
/// receipts with. The key is kept on the device, so that a launch lists the zaps without asking.
@MainActor
final class OwnZapReceiver {
  private let writer: AccountWriter

  init(writer: AccountWriter) { self.writer = writer }

  /// From what the device holds; nil until the server was asked once, and without an address.
  func known() async -> ZapReceiver? {
    guard ZapFeature.isOn, let address = await address() else { return nil }
    return try? book()?.receiptKey(of: address).map { receiver(address, $0) }
  }

  /// Asks the server; what is known when it does not answer.
  func asked() async -> ZapReceiver? {
    guard ZapFeature.isOn, let address = await address() else { return nil }
    guard let service = try? await writer.backend.zaps.servers.service(of: address) else { return await known() }
    try? book()?.save(receiptKey: service.receiptKey, of: address)
    return receiver(address, service.receiptKey)
  }

  private func address() async -> LightningAddress? {
    await writer.zapPerson(ZapSubject(person: writer.account, post: nil)).address
  }

  private func book() -> ZapBook? {
    (try? writer.backend.records(for: writer.account)).map { ZapBook(records: $0, account: writer.account) }
  }

  private func receiver(_ address: LightningAddress, _ key: PublicKey) -> ZapReceiver {
    ZapReceiver(writer.account, address: address, receiptKey: key)
  }
}

extension MentionsTimelineModel {
  /// Asks the server of the account's address which key signs its receipts, at a launch, a pull and a new profile. When it
  /// is another one than was known, the zaps in the store are looked at again.
  func askForZapKey() {
    guard ZapFeature.isOn else { return }
    askingForZapKey?.cancel()
    askingForZapKey = Task { [weak self] in
      guard let zaps = self?.zaps else { return }
      let receiver = await zaps.asked()
      guard let self, !Task.isCancelled, let feed, receiver != zapReceiver else { return }
      zapReceiver = receiver
      await takeZaps(receiver, into: feed)
      await count()
    }
  }

  /// The list as it is under what makes a zap count now: those that count come, and those that do no more go.
  func takeZaps(_ receiver: ZapReceiver?, into feed: MentionsFeed) async {
    await feed.setZaps(receiver)
    await readNewest(feed)
    guard self.feed === feed, let listed = source?.materializer.entriesRead else { return }
    let gone = try? await feed.zapsGone(among: listed)
    guard self.feed === feed, let gone else { return }
    source?.withdraw(gone)
  }
}
