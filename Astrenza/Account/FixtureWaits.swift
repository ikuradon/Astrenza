#if DEBUG
  import Foundation
  import RelayCore
  import ResolverCore
  import SyncCore

  /// What the fixture's relays and pictures say while they are waited for, for the planet's orbit.
  enum FixtureWaits {
    static let relays = (1...6).map { RelayURL("wss://relay-\($0).example.com") }

    static func answers(_ count: Int) -> RelayAnswers {
      RelayAnswers(asked: Set(relays), answered: Set(relays.prefix(count)))
    }

    /// Of the first start: the relays answer what they are asked first, and more is asked after it.
    static func discovery(_ count: Int) -> RelayAnswers {
      RelayAnswers(asked: Set(relays), answered: Set(relays.prefix(count)), reached: Double(count) / 10)
    }

    /// Of the pictures that never load: two get so far, and nobody says how large the others are.
    @MainActor static func picturesCome() {
      for (name, part) in [("hills.jpg", 0.6), ("leaves.jpg", 0.25)] {
        for use in [ImageUse.media, .mediaCell] {
          PictureArrivals.shared.tell("https://media.example.com/\(name)", use, part, by: UUID())
        }
      }
    }
  }
#endif
