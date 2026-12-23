import NostrKit
import ZapCore

extension AccountSession {
  /// What makes the zaps of a person count: the address in their newest profile, and the key its server names. Nil
  /// without an address, and while its server does not answer.
  func zapReceiver(of person: PublicKey) async -> ZapReceiver? {
    let subject = ZapSubject(person: person, post: nil)
    var known = await writer.zapPerson(subject)
    if known.profile == nil {
      await writer.askForZapPerson(person)
      known = await writer.zapPerson(subject)
    }
    guard let address = known.address else { return nil }
    if receiptKeys[address] == nil {
      receiptKeys[address] = try? await writer.backend.zaps.servers.service(of: address).receiptKey
    }
    return receiptKeys[address].map { ZapReceiver(person, address: address, receiptKey: $0) }
  }
}
