// swift-tools-version: 6.2

import PackageDescription

let package = Package(
  name: "AstrenzaKit",
  platforms: [
    .iOS(.v26),
    .macOS(.v26),
  ],
  products: [
    .library(name: "AstrenzaCore", targets: ["AstrenzaCore"])
  ],
  targets: [
    .target(name: "AstrenzaCore"),
    .testTarget(name: "AstrenzaCoreTests", dependencies: ["AstrenzaCore"]),
  ]
)
