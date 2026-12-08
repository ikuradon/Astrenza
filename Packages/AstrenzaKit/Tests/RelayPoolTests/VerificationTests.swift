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

  @Test func anIdVerifiedInAnEarlierBatchIsNotVerifiedAgain() async {
    var cache = VerificationCache(capacity: 100)
    _ = await cache.verify([Fixtures.note1])
    let outcomes = await cache.verify([Fixtures.forged(Fixtures.note1), Fixtures.note1])
    let genuine = VerifiedEvent(verifying: Fixtures.note1)
    #expect(outcomes == [genuine, genuine].compactMap { $0.map(VerificationCache.Outcome.duplicate) })
    #expect(cache.verifications == 1)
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
