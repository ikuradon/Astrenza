import Foundation
import NostrKit

/// The name of the planet that stands for somebody while people are masked (`PeopleMask`): "Zephyron-418c", always the
/// same for the same key. Invented words, as no person has one of them, with a number and a letter as the planets of
/// other stars are named. Two people can get the same one, so it never stands for the key.
enum PlanetName {
  /// In Japanese they are written as they are spoken, which is why each is a text of the catalog. Their order is part of
  /// everybody's name: nothing may be added, taken out or moved.
  private static let stars = [
    String(localized: "Aetheron"),
    String(localized: "Argonis"),
    String(localized: "Astravon"),
    String(localized: "Auralon"),
    String(localized: "Auroxis"),
    String(localized: "Basaltis"),
    String(localized: "Borealon"),
    String(localized: "Cinderon"),
    String(localized: "Cirronix"),
    String(localized: "Cobaltor"),
    String(localized: "Cometar"),
    String(localized: "Crateron"),
    String(localized: "Cryonis"),
    String(localized: "Cyclonar"),
    String(localized: "Dracovar"),
    String(localized: "Eclipson"),
    String(localized: "Elunaris"),
    String(localized: "Emberon"),
    String(localized: "Equinoxar"),
    String(localized: "Ferronis"),
    String(localized: "Fluxaris"),
    String(localized: "Frostara"),
    String(localized: "Garnetis"),
    String(localized: "Glacion"),
    String(localized: "Gravitar"),
    String(localized: "Halovar"),
    String(localized: "Heliorix"),
    String(localized: "Hydronar"),
    String(localized: "Ignivar"),
    String(localized: "Iridonis"),
    String(localized: "Krystalon"),
    String(localized: "Lumivar"),
    String(localized: "Lunavex"),
    String(localized: "Magmaris"),
    String(localized: "Meteorix"),
    String(localized: "Mistralon"),
    String(localized: "Nebularis"),
    String(localized: "Neonara"),
    String(localized: "Nimbaron"),
    String(localized: "Noctarion"),
    String(localized: "Obsidar"),
    String(localized: "Opalion"),
    String(localized: "Orbitar"),
    String(localized: "Perihelor"),
    String(localized: "Photarion"),
    String(localized: "Plasmora"),
    String(localized: "Pulsarion"),
    String(localized: "Pyralon"),
    String(localized: "Quasaron"),
    String(localized: "Rubidar"),
    String(localized: "Selenix"),
    String(localized: "Solarion"),
    String(localized: "Solstaris"),
    String(localized: "Stellarox"),
    String(localized: "Tempestor"),
    String(localized: "Terranox"),
    String(localized: "Thundaron"),
    String(localized: "Tundrax"),
    String(localized: "Umbrion"),
    String(localized: "Ventaris"),
    String(localized: "Vortexia"),
    String(localized: "Vulcanor"),
    String(localized: "Zenithar"),
    String(localized: "Zephyron"),
  ]
  /// A star has the letter a, and its planets those after it.
  private static let planets = Array("bcdefgh")
  private static let highestNumber: UInt64 = 999

  /// From the key's last bytes: many choose a key by how it begins.
  static func of(_ person: PublicKey) -> String {
    let seed = person.bytes.suffix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    let (rest, star) = seed.quotientAndRemainder(dividingBy: UInt64(stars.count))
    let (last, number) = rest.quotientAndRemainder(dividingBy: highestNumber)
    return "\(stars[Int(star)])-\(number + 1)\(planets[Int(last % UInt64(planets.count))])"
  }
}

#if !canImport(Darwin)
  extension String {
    /// As `TimelineSources` has it: Foundation lacks it on Linux, where only the tests run.
    fileprivate init(localized text: String) { self = text }
  }
#endif
