import NostrKit

/// "Show people as planets" (docs/spec.md, "Display"): what shows somebody draws the planet of their key and its name in
/// place of their own. `Petnames` carries it, as every list of people asks it for the name.
public struct PeopleMask: Hashable, Sendable {
  /// Those who stay who they are, such as the phone's own accounts.
  public var besides: Set<PublicKey>

  public init(besides: Set<PublicKey> = []) { self.besides = besides }

  /// Nil for somebody who is not masked.
  public func name(of person: PublicKey) -> String? { besides.contains(person) ? nil : PlanetName.of(person) }
}

extension HomeProfile {
  /// A planet and its name stand for them: nothing here says who they are but `unmasked`.
  public var isMasked: Bool { mask != nil }

  /// Who they are, for what must not take one person for another: a mute, a follow, a list, a zap.
  public var unmasked: HomeProfile {
    var profile = self
    profile.mask = nil
    return profile
  }
}
