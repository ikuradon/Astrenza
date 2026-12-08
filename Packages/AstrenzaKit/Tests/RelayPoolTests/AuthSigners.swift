import NostrKit
import NostrTestSupport
import RelayCore
import Synchronization

@testable import RelayPool

/// The test signer behind the pool's internal signing protocol (tests only; no production signer exists in M2b).
struct TestAuthSigner: AuthEventSigning {
  let signer: TestSigner
  /// Signs with this key instead while claiming `signer`'s public key (a confused signer).
  var signingKey: TestSigner?
  /// Returns `signer`'s event (its pubkey and id) with a signature over that id by this key (a lying signer).
  var signatureKey: TestSigner?

  init(_ signer: TestSigner, signingKey: TestSigner? = nil, signatureKey: TestSigner? = nil) {
    self.signer = signer
    self.signingKey = signingKey
    self.signatureKey = signatureKey
  }

  var publicKey: PublicKey { signer.publicKey }

  func signAuth(_ template: AuthTemplate) async throws -> Event {
    let event = (signingKey ?? signer).sign(
      createdAt: template.createdAt, kind: template.kind, tags: template.tags, content: template.content)
    guard let signatureKey else { return event }
    return Event(
      id: event.id, pubkey: event.pubkey, createdAt: event.createdAt, kind: event.kind, tags: event.tags,
      content: event.content, sig: signatureKey.signature(of: event.id))
  }
}

/// A test signer that holds every request until the test releases it, so results can come back late, out of order,
/// after a reconnect or after the session closed.
final class GatedAuthSigner: AuthEventSigning, Sendable {
  struct Waiting {
    let template: AuthTemplate
    let continuation: CheckedContinuation<Void, Never>
  }

  private let signer: TestSigner
  private let state = Mutex<(waiting: [Waiting], watchers: [(Int, CheckedContinuation<Void, Never>)])>(([], []))

  init(_ signer: TestSigner) {
    self.signer = signer
  }

  var publicKey: PublicKey { signer.publicKey }

  func signAuth(_ template: AuthTemplate) async throws -> Event {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      state.withLock { state in
        state.waiting.append(Waiting(template: template, continuation: continuation))
        let count = state.waiting.count
        for watcher in state.watchers where watcher.0 <= count { watcher.1.resume() }
        state.watchers.removeAll { $0.0 <= count }
      }
    }
    return signer.sign(
      createdAt: template.createdAt, kind: template.kind, tags: template.tags, content: template.content)
  }

  /// Returns once `count` requests are held (explicit quiescence, no wall-time wait).
  func waitForRequests(_ count: Int) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      state.withLock { state in
        if state.waiting.count >= count {
          continuation.resume()
        } else {
          state.watchers.append((count, continuation))
        }
      }
    }
  }

  var templates: [AuthTemplate] { state.withLock { $0.waiting.map(\.template) } }

  /// Lets every held request finish, the newest first.
  func releaseAllNewestFirst() {
    let waiting = state.withLock { state -> [Waiting] in
      defer { state.waiting = [] }
      return state.waiting
    }
    for item in waiting.reversed() { item.continuation.resume() }
  }
}
