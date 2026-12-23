import Compose
import DirectMessages
import NostrKit
import StoreCore
import Sync

/// What the account writes (`MessageBox`): taken at once, sealed and sent in the background.
extension MessagesModel {
  /// Takes a message. False: it was not taken, an alert says why, and the text stays where it was written.
  func send(_ text: String, to conversation: Conversation) async -> Bool {
    let writer = session.writer
    do throws(WriteProblem) {
      guard writer.canWrite else { throw .readOnly }
      guard let box else { throw .notReady }
      try await writer.taps.carryOut { () async throws(WriteProblem) in
        do { try await box.write(text, to: conversation) } catch let refusal as ComposeRefusal {
          throw .refused(refusal)
        } catch {
          throw .notStored
        }
      }
    } catch {
      writer.problem = error
      return false
    }
    await refresh()
    Task { await deliver() }
    return true
  }

  /// Brings what was written as far as it goes now. Without its relays known it would only learn that nobody answers.
  func deliver() async {
    guard isReady, let box, let sync else { return }
    await box.deliver(by: session.writer.cipher, through: sync)
    await refresh()
  }

  /// Try again, for everybody who did not get the message.
  func retry(_ message: EventID) async {
    guard let box, let sync else { return }
    await sync.retryAuth()
    try? await box.retry(message, through: sync)
    await refresh()
    await deliver()
  }

  /// Drops a message nobody got.
  func discard(_ message: EventID) async {
    guard let box, let sync else { return }
    try? await box.discard(message, through: sync)
    await refresh()
  }

  /// The outbox said something new of a message on its way.
  func follow(_ outbox: [EventID: OutboxItem]) {
    let wraps = outbox.filter { $0.value.kind == GiftWrap.kind }.mapValues(\.status)
    guard wraps != onTheirWay else { return }
    onTheirWay = wraps
    Task { await deliver() }
  }
}
