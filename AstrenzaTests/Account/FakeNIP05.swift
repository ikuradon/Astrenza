import NostrKit
import Sync

@testable import Astrenza

struct FakeNIP05: NIP05Resolving {
  var answer: Result<PublicKey, NIP05LookupError> = .success(FixtureData.account)

  func resolve(_ address: NIP05Address) async throws(NIP05LookupError) -> NIP05Resolution {
    switch answer {
    case .success(let key): NIP05Resolution(address: address, publicKey: key, relays: [])
    case .failure(let error): throw error
    }
  }
}
