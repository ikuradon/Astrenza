import NostrCrypto
import NostrKit
import NostrTestSupport
import StoreCore
import Testing

@testable import RelayPool

/// Verification batches: verified once, deduplicated only after verification within a batch (M2b-4 review).
struct VerificationTests {
  typealias Fixtures = PoolFixtures

  @Test func aForgedCopyAheadOfTheGenuineEventInOneBatchDoesNotHideIt() async {
    var cache = VerificationCache(capacity: 100)
    let forged = Fixtures.forged(Fixtures.note1)
    let outcomes = await cache.verify([forged, Fixtures.note1, Fixtures.note1, Fixtures.note2])
    let genuine = VerifiedEvent(verifying: Fixtures.note1)
    #expect(outcomes[0] == .rejected(.invalidSignature))
    #expect(outcomes[1] == genuine.map(VerificationCache.Outcome.verified))
    #expect(outcomes[2] == genuine.map(VerificationCache.Outcome.duplicate), "a later copy is not verified again")
    #expect(outcomes[3] == VerifiedEvent(verifying: Fixtures.note2).map(VerificationCache.Outcome.verified))
    #expect(cache.verifications == 3)
  }

  /// A genuine copy from a second relay carries the remembered signature and recomputes to its id: no second Schnorr
  /// check. A copy with another signature under that id is verified in full and rejected.
  @Test func aKnownSignatureSparesTheSchnorrCheckButAForgedSignatureIsVerified() async {
    var cache = VerificationCache(capacity: 100)
    _ = await cache.verify([Fixtures.note1])
    let outcomes = await cache.verify([Fixtures.forged(Fixtures.note1), Fixtures.note1])
    #expect(outcomes[0] == .rejected(.invalidSignature))
    #expect(outcomes[1] == VerifiedEvent(verifying: Fixtures.note1).map(VerificationCache.Outcome.duplicate))
    #expect(cache.verifications == 2, "the genuine copy was not checked again; the forged one was")
  }

  /// The M2b-3 review's R1: other fields under a verified id with the verified signature. The fields do not hash to
  /// the id, so the copy is verified in full and rejected, never taken for the remembered event.
  @Test func otherFieldsUnderAKnownIdAndSignatureAreRejected() async {
    var cache = VerificationCache(capacity: 100)
    _ = await cache.verify([Fixtures.note1])
    let impostor = Fixtures.impostor(of: Fixtures.note1, author: Fixtures.account)
    let outcomes = await cache.verify([impostor])
    #expect(outcomes == [.rejected(.idMismatch(computed: EventVerifier.computedID(of: impostor)))])
  }

  /// `VerifiedEvent(_:knownSignature:)` takes a copy only with the same signature and fields that recompute to its id,
  /// under strict NIP-01 or the `JSON.stringify` form (decision 0003).
  @Test func aKnownSignatureAcceptsOnlyACopyWhoseFieldsRecomputeToItsID() throws {
    let note = Fixtures.note1
    #expect(VerifiedEvent(note, knownSignature: note.sig)?.event == note)
    #expect(VerifiedEvent(note, knownSignature: Fixtures.note2.sig) == nil, "another signature")
    #expect(VerifiedEvent(Fixtures.impostor(of: note, author: Fixtures.account), knownSignature: note.sig) == nil)
    // An event whose id is its JSON.stringify id (a control character in the content).
    let author = Fixtures.author
    let draft = author.sign(createdAt: 1_700_000_300, kind: 1, content: "a\u{01}b")
    let id = try #require(EventVerifier.jsonStringifyID(of: draft))
    let stringified = Event(
      id: id, pubkey: author.publicKey, createdAt: draft.createdAt, kind: 1, tags: [], content: draft.content,
      sig: author.signature(of: id))
    #expect(stringified.verify() == .valid)
    #expect(VerifiedEvent(stringified, knownSignature: stringified.sig)?.event == stringified)
    let altered = Event(
      id: id, pubkey: author.publicKey, createdAt: draft.createdAt, kind: 1, tags: [], content: "a\u{02}b",
      sig: stringified.sig)
    #expect(VerifiedEvent(altered, knownSignature: stringified.sig) == nil)
  }

  /// Only `id -> sig` is remembered, at most `capacity` of them, whatever the events' size.
  @Test func theCacheStaysAtItsCapacity() async {
    var cache = VerificationCache(capacity: 16)
    let large = String(repeating: "x", count: 64 * 1024)
    for batch in 0..<4 {
      let events = (0..<20).map {
        Fixtures.author.sign(createdAt: 1_700_000_000 + Int64(batch * 100 + $0), kind: 1, content: large)
      }
      _ = await cache.verify(events)
      #expect(cache.rememberedCount <= 16)
    }
    #expect(cache.rememberedCount == 16)
    #expect(cache.verifications == 80)
  }

  @Test func everyEventOfALargeBatchIsVerifiedAcrossTasks() async {
    let events = (0..<300).map {
      Fixtures.author.sign(createdAt: 1_700_000_000 + Int64($0), kind: 1, content: "batch \($0)")
    }
    var tampered = events
    tampered[150] = Fixtures.forged(events[150])
    var cache = VerificationCache(capacity: 1000)
    let outcomes = await cache.verify(tampered)
    #expect(cache.verifications == 300)
    for (index, outcome) in outcomes.enumerated() {
      if index == 150 {
        #expect(outcome == .rejected(.invalidSignature))
      } else {
        #expect(outcome == VerifiedEvent(verifying: events[index]).map(VerificationCache.Outcome.verified))
      }
    }
  }

  @Test func theOldestIdsAreForgottenWhenTheCacheIsFull() async {
    var cache = VerificationCache(capacity: 2)
    let third = Fixtures.author.sign(createdAt: 1_700_000_200, kind: 1, content: "third")
    _ = await cache.verify([Fixtures.note1, Fixtures.note2, third])
    _ = await cache.verify([Fixtures.note1])
    #expect(cache.verifications == 4, "the first id was forgotten and verified again")
    _ = await cache.verify([third])
    #expect(cache.verifications == 4)
  }
}
