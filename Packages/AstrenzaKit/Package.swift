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
    // Judges the drags and flings of a probe report again (the strict candidate checker runs it).
    .executable(name: "spike-rejudge", targets: ["SpikeRejudge"]),
  ],
  targets: [
    .target(name: "AstrenzaCore"),
    .target(name: "NostrKit"),
    .testTarget(name: "NostrKitTests", dependencies: ["NostrKit"]),
    .testTarget(name: "AstrenzaCoreTests", dependencies: ["AstrenzaCore"]),
    // Synthetic data, scenarios and pure checks for the timeline row-stability spike (plan 4.5 d).
    .target(name: "TimelineSpikeKit"),
    .testTarget(name: "TimelineSpikeKitTests", dependencies: ["TimelineSpikeKit"]),
    .executableTarget(name: "SpikeRejudge", dependencies: ["TimelineSpikeKit"]),
  ]
)
