import AstrenzaDesign
import Foundation
import SwiftUI

/// Code of others in the app and the notice it comes with, as its authors wrote it (`Licences/`).
struct Licence: Hashable, Identifiable {
  let name: String
  /// The names of the files, without "licence-" and ".txt".
  let files: [String]
  var id: String { name }

  /// Every package the app links (`Package.resolved`), and what they carry in turn.
  static let packages = [
    Licence(name: "BoringSSL", files: ["boringssl", "apache-2.0"]),
    Licence(name: "GRDB.swift", files: ["grdb"]),
    Licence(name: "libsecp256k1", files: ["libsecp256k1"]),
    Licence(name: "SwiftASN1", files: ["swift-asn1", "apache-2.0"]),
    Licence(name: "SwiftCrypto", files: ["swift-crypto", "apache-2.0"]),
    Licence(name: "swift-secp256k1", files: ["swift-secp256k1"]),
  ]
  /// What the planets of people without a picture were ported from (`Stellarid`).
  static let ported = [
    Licence(name: "Alea", files: ["alea"]),
    Licence(name: "astraea", files: ["astraea"]),
    Licence(name: "poisson-disk-sampling", files: ["poisson-disk-sampling"]),
    Licence(name: "simplex-noise", files: ["simplex-noise"]),
    Licence(name: "stellarid", files: ["stellarid"]),
  ]
  /// Where the emoji and their names come from (`UnicodeEmoji`).
  static let names = [
    Licence(name: "Unicode CLDR", files: ["unicode-cldr"]),
    Licence(name: "Unicode emoji data", files: ["unicode"]),
  ]

  var texts: [String] {
    files.compactMap { file in
      Bundle.main.url(forResource: "licence-\(file)", withExtension: "txt").flatMap {
        try? String(contentsOf: $0, encoding: .utf8)
      }
    }
  }
}

/// The last row of the settings.
struct LicencesView: View {
  var body: some View {
    List {
      Section("Packages") { rows(Licence.packages) }
      Section {
        rows(Licence.ported)
      } header: {
        Text("The planets")
      } note: {
        Text("The pictures of people who have none are drawn by code that was ported from these.")
      }
      Section {
        rows(Licence.names)
      } header: {
        Text("Emoji")
      } note: {
        Text("The list of emoji and the names the search knows come from here.")
      }
    }
    .navigationTitle("Licences")
    .navigationBarTitleDisplayMode(.inline)
  }

  private func rows(_ licences: [Licence]) -> some View {
    ForEach(licences) { licence in
      NavigationLink {
        LicenceView(licence: licence)
      } label: {
        Text(verbatim: licence.name)
      }
      .accessibilityIdentifier("licences.\(licence.name)")
    }
  }
}

private struct LicenceView: View {
  let licence: Licence

  var body: some View {
    List(licence.texts, id: \.self) { Text(verbatim: $0).font(.role(.detail)) }
      .navigationTitle(licence.name)
      .navigationBarTitleDisplayMode(.inline)
  }
}
