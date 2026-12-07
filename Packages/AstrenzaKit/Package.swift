// swift-tools-version: 6.2

import PackageDescription

let package = Package(
  name: "AstrenzaKit",
  platforms: [
    .iOS(.v26),
    .macOS(.v26),
  ],
  products: [
    .library(name: "AstrenzaCore", targets: ["AstrenzaCore"]),
    .library(name: "TimelineSpikeKit", targets: ["TimelineSpikeKit"]),
    // Nostr protocol types and codecs: pure, no I/O (decision 0002, R1).
    .library(name: "NostrKit", targets: ["NostrKit"]),
    // Event id and BIP-340 signature verification. No signing API (keys arrive with the signer, plan M3).
    .library(name: "NostrCrypto", targets: ["NostrCrypto"]),
    // Judges the drags and flings of a probe report again (the strict candidate checker runs it).
    .executable(name: "spike-rejudge", targets: ["SpikeRejudge"]),
  ],
  dependencies: [
    // Version policy and what the vectors verify: docs/decisions/0003-crypto-dependencies.md.
    .package(url: "https://github.com/21-DOT-DEV/swift-secp256k1.git", .upToNextMinor(from: "0.25.1")),
    .package(url: "https://github.com/apple/swift-crypto.git", .upToNextMajor(from: "5.2.0")),
  ],
  targets: [
    .target(name: "AstrenzaCore"),
    .testTarget(name: "AstrenzaCoreTests", dependencies: ["AstrenzaCore"]),
    .target(name: "NostrKit"),
    .testTarget(name: "NostrKitTests", dependencies: ["NostrKit"]),
    .target(
      name: "NostrCrypto",
      dependencies: [
        "NostrKit",
        .product(name: "P256K", package: "swift-secp256k1"),
        .product(name: "Crypto", package: "swift-crypto"),
      ]),
    .testTarget(
      name: "NostrCryptoTests", dependencies: ["NostrCrypto", "NostrKit", "NostrTestSupport"], exclude: ["Fixtures"]),
    // Throwaway-key BIP-340 signer for synthetic fixtures (R12). In no product, so the app cannot link it.
    .target(
      name: "NostrTestSupport",
      dependencies: [
        "NostrKit", "NostrCrypto",
        .product(name: "P256K", package: "swift-secp256k1"),
        .product(name: "Crypto", package: "swift-crypto"),
      ]),
    // Synthetic data, scenarios and pure checks for the timeline row-stability spike (plan 4.5 d).
    .target(name: "TimelineSpikeKit"),
    .testTarget(name: "TimelineSpikeKitTests", dependencies: ["TimelineSpikeKit"]),
    .executableTarget(name: "SpikeRejudge", dependencies: ["TimelineSpikeKit"]),
  ]
)
