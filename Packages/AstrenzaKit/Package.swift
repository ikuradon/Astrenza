// swift-tools-version: 6.4

import PackageDescription

let crypto: [Target.Dependency] = [
  .product(name: "P256K", package: "swift-secp256k1"),
  // It brings the module `Crypto` along. Named beside it, the product `Crypto` is a framework without a binary in
  // Xcode's build of the app, which then does not link.
  .product(name: "CryptoExtras", package: "swift-crypto"),
]

// Pure targets: Foundation, Dispatch, Synchronization, Observation and the two crypto packages only, no Apple-only
// framework. They build and test on macOS and in the Linux CI job (decision 0002, R2), where an Apple-only import fails
// the build.
var products: [Product] = [
  .library(name: "AstrenzaCore", targets: ["AstrenzaCore"]),
  // Nostr protocol types and codecs: pure, no I/O (decision 0002, R1).
  .library(name: "NostrKit", targets: ["NostrKit"]),
  // Event ids, BIP-340 signatures, and an account's private key (decision 0006).
  .library(name: "NostrCrypto", targets: ["NostrCrypto"]),
  // Pure relay state machines (connection, REQ planning, responses, paging, AUTH); sans-I/O (R1).
  .library(name: "RelayCore", targets: ["RelayCore"]),
  // Store protocols (events, filter shapes, coverage) and an in-memory store; pure, so it also runs on Linux.
  .library(name: "StoreCore", targets: ["StoreCore"]),
  // Pure sync decisions: routes, the outbox plan, live and backfill, coverage, gaps and resume; sans-I/O (R1).
  .library(name: "SyncCore", targets: ["SyncCore"]),
  // A remote signer (NIP-46): its addresses, messages and state machine; pure, sans-I/O (decision 0006).
  .library(name: "SignerCore", targets: ["SignerCore"]),
  // Zaps (NIP-57): invoices, address servers' answers, which receipts count, the record of a payment; pure.
  .library(name: "ZapCore", targets: ["ZapCore"]),
  // The user's wallet (NIP-47): its messages, and the state machine that sends a payment once; pure (decision 0006).
  .library(name: "WalletCore", targets: ["WalletCore"]),
  // The user's preview server: its requests, answers and sign-in, and how a picture loads; pure (decision 0010).
  .library(name: "MediaServerCore", targets: ["MediaServerCore"]),
  // The home timeline's rows from stored events: order, inserts, deletions, profiles (0002, M2b-6b); pure.
  .library(name: "HomeTimeline", targets: ["HomeTimeline"]),
  // A note's content split once into its parts, and a draft's tags from them (0002, "Content parser"); pure.
  .library(name: "ContentParser", targets: ["ContentParser"]),
  // The events the app writes, before they are signed, direct messages included; a post's address to share. Pure.
  .library(name: "Compose", targets: ["Compose"]),
  // When the resolvers fetch, NIP-05 verdicts, the Open Graph reader and the blurhash (0002, "Resolvers"); pure.
  .library(name: "ResolverCore", targets: ["ResolverCore"]),
  // The timeline logic the list drives, without UIKit or SwiftUI (decision 0002, "Timeline sources"); pure.
  .library(name: "TimelineSources", targets: ["TimelineSources"]),
  // What a notification tells of and says, and what an account keeps of its notifications (decision 0017); pure.
  .library(name: "AlertCore", targets: ["AlertCore"]),
  // Push servers (NIP-WP), from an address to a registration, and what is kept of them (decision 0020); pure.
  .library(name: "PushCore", targets: ["PushCore"]),
  // Drawn from a public key: a small planet for people without a picture (stellarid's), a landscape on it as banner; pure.
  .library(name: "Stellarid", targets: ["Stellarid"]),
]

var dependencies: [Package.Dependency] = [
  // Version policy and what the vectors verify: docs/decisions/0003-crypto-dependencies.md.
  .package(url: "https://github.com/21-DOT-DEV/swift-secp256k1.git", .upToNextMinor(from: "0.25.1")),
  .package(url: "https://github.com/apple/swift-crypto.git", .upToNextMajor(from: "5.2.0")),
]

let timelineSourcesDependencies: [Target.Dependency] = [
  "AlertCore", "ContentParser", "HomeTimeline", "NostrKit", "RelayCore", "ResolverCore", "StoreCore", "SyncCore",
  "TimelineRows", "ZapCore",
]

// The world scenarios run against the in-memory store everywhere and, on macOS, also against the GRDB store below.
var relayWorldTestDependencies: [Target.Dependency] = [
  "RelayWorld", "AstrenzaCore", "NostrKit", "RelayCore", "StoreCore", "SyncCore", "FakeRelay", "NostrTestSupport",
]
#if !os(Linux)
  relayWorldTestDependencies.append("Store")
#endif

// The home rows' differential test also reads the content of the seeded home worlds, which are macOS-only.
var homeTimelineTestDependencies: [Target.Dependency] = [
  "AstrenzaCore", "HomeTimeline", "NostrKit", "RelayCore", "ResolverCore", "SyncCore", "NostrTestSupport",
]
#if !os(Linux)
  homeTimelineTestDependencies.append("DebugTimelineWorld")
#endif

var targets: [Target] = [
  .target(name: "AstrenzaCore"),
  .testTarget(name: "AstrenzaCoreTests", dependencies: ["AstrenzaCore"]),
  .target(name: "NostrKit"),
  .testTarget(name: "NostrKitTests", dependencies: ["NostrKit"]),
  .target(name: "NostrCrypto", dependencies: ["NostrKit"] + crypto),
  .testTarget(
    name: "NostrCryptoTests",
    dependencies: ["NostrCrypto", "NostrKit", "NostrTestSupport"] + crypto,
    exclude: ["Fixtures"]),
  .target(name: "RelayCore", dependencies: ["AstrenzaCore", "NostrCrypto", "NostrKit"]),
  .testTarget(
    name: "RelayCoreTests",
    dependencies: ["RelayCore", "AstrenzaCore", "NostrCrypto", "NostrKit", "NostrTestSupport"]),
  .target(name: "StoreCore", dependencies: ["NostrKit", "NostrCrypto", "RelayCore"]),
  // The behaviour every store must show; the GRDB store (M2b-4) runs the same cases. In no product.
  .target(name: "StoreConformance", dependencies: ["StoreCore", "NostrKit", "RelayCore", "NostrTestSupport"]),
  .testTarget(
    name: "StoreCoreTests",
    dependencies: ["StoreCore", "StoreConformance", "NostrKit", "RelayCore", "NostrTestSupport"]),
  .target(name: "SyncCore", dependencies: ["AstrenzaCore", "NostrKit", "RelayCore", "StoreCore"]),
  .testTarget(
    name: "SyncCoreTests",
    dependencies: ["SyncCore", "AstrenzaCore", "NostrKit", "RelayCore", "StoreCore", "NostrTestSupport"]),
  .target(
    name: "SignerCore", dependencies: ["AstrenzaCore", "NostrCrypto", "NostrKit", "RelayCore", "SyncCore"] + crypto),
  .testTarget(
    name: "SignerCoreTests",
    dependencies: [
      "SignerCore", "AstrenzaCore", "Compose", "NostrCrypto", "NostrKit", "NostrTestSupport", "PushCore", "RelayCore",
    ]),
  .target(name: "ZapCore", dependencies: ["NostrCrypto", "NostrKit", "RelayCore", "SyncCore"] + crypto),
  .testTarget(name: "ZapCoreTests", dependencies: ["ZapCore", "NostrCrypto", "NostrKit", "NostrTestSupport"]),
  .target(
    name: "WalletCore",
    dependencies: ["AstrenzaCore", "NostrCrypto", "NostrKit", "RelayCore", "SignerCore", "ZapCore"] + crypto),
  // A wallet for the tests: a throwaway key that pays nothing. In no product.
  .target(
    name: "WalletTestSupport", dependencies: ["NostrCrypto", "NostrKit", "NostrTestSupport", "WalletCore", "ZapCore"]),
  .testTarget(
    name: "WalletCoreTests",
    dependencies: [
      "WalletCore", "WalletTestSupport", "AstrenzaCore", "NostrCrypto", "NostrKit", "NostrTestSupport", "RelayCore",
      "ZapCore",
    ]),
  .target(
    name: "MediaServerCore", dependencies: ["AstrenzaCore", "NostrCrypto", "NostrKit", "ResolverCore", "SyncCore"]),
  .testTarget(
    name: "MediaServerCoreTests",
    dependencies: ["MediaServerCore", "AstrenzaCore", "NostrCrypto", "NostrKit", "NostrTestSupport", "ResolverCore"]),
  .target(name: "ContentParser", dependencies: ["NostrKit"]),
  .testTarget(name: "ContentParserTests", dependencies: ["ContentParser", "NostrKit", "NostrTestSupport"]),
  .target(name: "Compose", dependencies: ["ContentParser", "NostrCrypto", "NostrKit", "RelayCore", "SyncCore"]),
  .testTarget(
    name: "ComposeTests",
    dependencies: ["Compose", "HomeTimeline", "NostrCrypto", "NostrKit", "NostrTestSupport", "RelayCore"]),
  .target(name: "HomeTimeline", dependencies: ["ContentParser", "NostrKit", "ResolverCore", "ZapCore"]),
  .testTarget(name: "HomeTimelineTests", dependencies: homeTimelineTestDependencies),
  .target(name: "AlertCore", dependencies: ["HomeTimeline", "NostrKit", "ZapCore"]),
  .testTarget(name: "AlertCoreTests", dependencies: ["AlertCore", "NostrKit", "NostrTestSupport"]),
  .target(
    name: "PushCore",
    dependencies: ["AlertCore", "NostrCrypto", "NostrKit", "RelayCore", "SyncCore", "ZapCore"] + crypto),
  .testTarget(
    name: "PushCoreTests",
    dependencies: ["PushCore", "AlertCore", "NostrCrypto", "NostrKit", "NostrTestSupport", "RelayCore"] + crypto,
    exclude: ["Fixtures"]),
  .target(name: "ResolverCore", dependencies: ["AstrenzaCore", "NostrKit"]),
  .testTarget(
    name: "ResolverCoreTests", dependencies: ["ResolverCore", "AstrenzaCore", "NostrKit", "NostrTestSupport"]),
  // The rows' ids, their resolve state and the synthetic rows (decision 0002, "Timeline rows"): what the timeline
  // logic shares with the spike's synthetic timeline (`TimelineSpikeKit` re-exports it); pure.
  .target(name: "TimelineRows"),
  .testTarget(name: "TimelineRowsTests", dependencies: ["TimelineRows"]),
  .target(name: "TimelineSources", dependencies: timelineSourcesDependencies),
  .testTarget(
    name: "TimelineSourcesTests", dependencies: ["TimelineSources", "NostrTestSupport"] + timelineSourcesDependencies),
  .target(name: "Stellarid"),
  .testTarget(name: "StellaridTests", dependencies: ["Stellarid"] + crypto),
  // In-memory NIP-01 relay with fault injection (test support, decision 0002). No product of its own; it reaches the
  // app project only inside the debug harness product (`DebugTimelineWorld`, test bundles only).
  .target(name: "FakeRelay", dependencies: ["NostrKit", "NostrCrypto", "RelayCore"]),
  .testTarget(name: "FakeRelayTests", dependencies: ["FakeRelay", "NostrKit", "RelayCore", "NostrTestSupport"]),
  // The deterministic world loop: virtual time, one queue, fake relays, sessions, pagers, the sync and discovery
  // machines, a store written inline. No product of its own; it reaches the app project as `FakeRelay` does.
  .target(
    name: "RelayWorld",
    dependencies: [
      "AstrenzaCore", "NostrKit", "NostrCrypto", "RelayCore", "StoreCore", "SyncCore", "FakeRelay", "NostrTestSupport",
    ]),
  .testTarget(name: "RelayWorldTests", dependencies: relayWorldTestDependencies + ["TimelineRows", "TimelineSources"]),
  // Throwaway-key BIP-340 signer for synthetic fixtures (R12). Its keys are derived from labels and seeds; they are
  // never offered for a real account, and in a keychain only while the simulator test of the key store runs. No product
  // of its own; it reaches the app project only inside the debug harness product (`DebugTimelineWorld`), which only the
  // test bundles link (`AstrenzaTests`, `AstrenzaUITests`; decision 0002, M2b-6b), never the app target.
  .target(name: "NostrTestSupport", dependencies: ["NostrKit", "NostrCrypto"] + crypto),
]

// The timeline spike targets serve the iOS app's probe and the local gate tooling, which run on macOS only. They were
// never built on Linux, and their replay tests compare floating-point verdicts another libm could move.
#if !os(Linux)
  products += [
    // The actor shell around the RelayCore machines: URLSession WebSockets, NIP-11, timers, lifecycle and network
    // path inputs, verification batches (decision 0002, R1). Apple-only (URLSession WebSockets, Network), so it stays
    // out of the Linux job (R2).
    .library(name: "RelayPool", targets: ["RelayPool"]),
    // The local live relay probe (`make probe-relays`; local tier only, never in CI).
    .executable(name: "relay-probe", targets: ["RelayProbe"]),
    .library(name: "TimelineSpikeKit", targets: ["TimelineSpikeKit"]),
    // The debug timeline harness, linked by the test bundles only, never the app target (see the target below).
    .library(name: "DebugTimelineWorld", targets: ["DebugTimelineWorld"]),
    // Judges the drags and flings of a probe report again (the strict candidate checker runs it).
    .executable(name: "spike-rejudge", targets: ["SpikeRejudge"]),
  ]
  targets += [
    .target(
      name: "RelayPool",
      dependencies: ["AstrenzaCore", "HTTPFetch", "NostrKit", "NostrCrypto", "RelayCore", "StoreCore"]),
    .executableTarget(name: "RelayProbe", dependencies: ["HTTPFetch", "NostrKit", "RelayCore", "RelayPool"]),
    // Fake transport, manual clocks and timer host for the shell's tests. In no product.
    .target(name: "RelayPoolTestSupport", dependencies: ["RelayPool", "AstrenzaCore"]),
    .testTarget(
      name: "RelayPoolTests",
      dependencies: [
        "RelayPool", "RelayPoolTestSupport", "AstrenzaCore", "HTTPFetch", "NostrKit", "NostrCrypto", "RelayCore",
        "StoreCore", "SyncCore", "NostrTestSupport",
      ],
      // Hand-written relay traces, read from the source tree by the replay test.
      exclude: ["Traces"]),
    // Synthetic data, scenarios and pure checks for the timeline row-stability spike (plan 4.5 d).
    .target(name: "TimelineSpikeKit", dependencies: ["TimelineRows"]),
    .testTarget(name: "TimelineSpikeKitTests", dependencies: ["TimelineSpikeKit"]),
    .executableTarget(name: "SpikeRejudge", dependencies: ["TimelineSpikeKit"]),
    // The debug timeline harness: the world loop (fake relays, sessions, the sync machine, an in-memory store) and the
    // throwaway-key signer, for the real-data timeline workload in the app's unit test simulation, and the recorder of
    // the replay traces the UI test runner writes for the app's debug replay mode. Only the test bundles (`AstrenzaTests`
    // and `AstrenzaUITests`) link it; the app target does not, so it is no Release link input. As a second layer,
    // the code-bearing declarations of its modules compile only under `DEBUG`; this wrapper still re-exports the
    // modules in Release, with nothing of them linked into the app. CI runs `make check-release-symbols`, which
    // searches the Release app bundle and the app's link file lists for the four module names and fails closed when it
    // cannot inspect them in full; a pass means it finds no artifact that names the four modules.
    .target(
      name: "DebugTimelineWorld",
      dependencies: [
        "RelayWorld", "FakeRelay", "NostrTestSupport", "AstrenzaCore", "NostrKit", "RelayCore", "StoreCore", "SyncCore",
        "HomeTimeline",
      ]),
    .testTarget(
      name: "DebugTimelineWorldTests",
      dependencies: ["DebugTimelineWorld", "HomeTimeline", "NostrKit", "StoreCore", "AstrenzaCore"]),
  ]
#endif

// The GRDB store is not a pure target (decision 0002, R2): it and GRDB stay out of the Linux build, and no pure target
// depends on it. Tested on macOS with in-memory databases.
#if !os(Linux)
  dependencies += [
    // Version policy: docs/decisions/0004-grdb.md.
    .package(url: "https://github.com/groue/GRDB.swift.git", .upToNextMajor(from: "7.12.1"))
  ]
  products += [
    // Events, filter shapes, coverage, read markers and the anchor in SQLite, implementing the store protocols.
    .library(name: "Store", targets: ["Store"])
  ]
  targets += [
    .target(
      name: "Store",
      dependencies: [
        "AstrenzaCore", "Compose", "NostrKit", "NostrCrypto", "RelayCore", "StoreCore",
        .product(name: "GRDB", package: "GRDB.swift"),
      ]),
    .testTarget(
      name: "StoreTests",
      dependencies: [
        "Store", "StoreCore", "StoreConformance", "AstrenzaCore", "Compose", "NostrKit", "RelayCore",
        "NostrTestSupport",
      ]),
  ]
#endif

// The loader for untrusted URLs (avatars, images, NIP-05 and NIP-11 documents) runs on URLSession and decodes with ImageIO, so it
// is Apple-only (R2); the rules it applies (public host names and addresses) are pure, in SyncCore.
#if !os(Linux)
  products += [
    // HTTPS loads from public hosts only, every redirect refused, capped, no cookies or shared cache (decision 0002,
    // "Loads from untrusted URLs").
    .library(name: "HTTPFetch", targets: ["HTTPFetch"]),
    // How the app looks (docs/design-system.md): SwiftUI, and no other module of ours.
    .library(name: "AstrenzaDesign", targets: ["AstrenzaDesign"]),
  ]
  targets += [
    .target(name: "HTTPFetch", dependencies: ["RelayCore", "SyncCore"]),
    .testTarget(name: "HTTPFetchTests", dependencies: ["HTTPFetch", "RelayCore", "SyncCore"]),
    .target(name: "AstrenzaDesign"),
    .testTarget(name: "AstrenzaDesignTests", dependencies: ["AstrenzaDesign"]),
  ]

  // What an account has of its own, all Apple-only (R2). The Keychain code compiles for iOS only: package tests run on a
  // developer's Mac and must not reach its keychain, so the app's unit tests cover it in the simulator (decision 0006).
  products += [
    // Pictures for a post: redrawn on the device, kept with the draft and uploaded to a Blossom server.
    .library(name: "Pictures", targets: ["Pictures"]),
    // Where accounts keep keys and connections (signer, wallet, preview server), and the signer that reads a key.
    .library(name: "AccountKeys", targets: ["AccountKeys"]),
    // Where the keys of push servers are kept. Nothing else: the notification extension links it (decision 0006).
    .library(name: "PushStore", targets: ["PushStore"]),
    // Direct messages opened, kept sealed beside their events, and written; the pure part is in Compose.
    .library(name: "DirectMessages", targets: ["DirectMessages"]),
  ]
  targets += [
    .target(
      name: "Pictures",
      dependencies: ["Compose", "ContentParser", "HTTPFetch", "NostrKit", "ResolverCore", "Store", "SyncCore"]),
    .testTarget(
      name: "PicturesTests",
      dependencies: [
        "Pictures", "Compose", "HTTPFetch", "NostrCrypto", "NostrKit", "NostrTestSupport", "ResolverCore", "Store",
      ]),
    .target(
      name: "AccountKeys", dependencies: ["MediaServerCore", "NostrCrypto", "NostrKit", "SignerCore", "WalletCore"]),
    .testTarget(
      name: "AccountKeysTests",
      dependencies: [
        "AccountKeys", "MediaServerCore", "NostrCrypto", "NostrKit", "NostrTestSupport", "RelayCore", "SignerCore",
        "WalletCore",
      ]),
    .target(name: "PushStore", dependencies: ["AlertCore", "NostrKit", "PushCore"]),
    .target(
      name: "DirectMessages",
      dependencies: [
        "AccountKeys", "Compose", "ContentParser", "NostrCrypto", "NostrKit", "RelayCore", "SignerCore", "Store",
        "StoreCore", "SyncCore",
      ]),
    .testTarget(
      name: "DirectMessagesTests",
      dependencies: [
        "DirectMessages", "AccountKeys", "Compose", "NostrCrypto", "NostrKit", "NostrTestSupport", "RelayCore",
        "SignerCore", "Store", "StoreCore", "SyncCore",
      ]),
  ]
#endif

// Signing with a key that is somewhere else (NIP-46), and zaps (NIP-57) with the user's wallet (NIP-47): SignerCore and
// WalletCore, each over a RelayPool of its own, so Apple-only (R2).
#if !os(Linux)
  products += [
    .library(name: "RemoteSigner", targets: ["RemoteSigner"]),
    .library(name: "Zaps", targets: ["Zaps"]),
  ]
  let relayPeers: [Target.Dependency] = [
    "AstrenzaCore", "NostrCrypto", "NostrKit", "RelayCore", "RelayPool", "SignerCore",
  ]
  let relayPeerTests: [Target.Dependency] =
    relayPeers + ["FakeRelay", "NostrTestSupport", "RelayPoolTestSupport", "RemoteSigner", "RemoteSignerTestSupport"]
  targets += [
    .target(name: "RemoteSigner", dependencies: relayPeers),
    .target(name: "Zaps", dependencies: relayPeers + ["HTTPFetch", "RemoteSigner", "WalletCore", "ZapCore"]),
    // A signer or a wallet and its relays for the tests: a throwaway key behind fake relays, never a real one. In no
    // product.
    .target(
      name: "RemoteSignerTestSupport", dependencies: relayPeers + ["FakeRelay", "NostrTestSupport", "RemoteSigner"]),
    .testTarget(name: "RemoteSignerTests", dependencies: relayPeerTests),
    .testTarget(
      name: "ZapsTests",
      dependencies: relayPeerTests + ["Zaps", "HTTPFetch", "SyncCore", "WalletCore", "WalletTestSupport", "ZapCore"]),
  ]

  // The sync shell runs SyncCore over RelayPool and the GRDB store, and the resolver shell over the public loader, the disk
  // and Apple's language recogniser, so both are Apple-only (R2).
  products += [
    // The sync shell (decision 0002, R1; plan 3): SyncCore and discovery over RelayPool and the GRDB store, NIP-05
    // lookups, per-account sync settings, and an observable state for the app.
    .library(name: "Sync", targets: ["Sync"]),
    // The local live sync probe (`make probe-sync`; local tier only, never in CI).
    .executable(name: "sync-probe", targets: ["SyncProbe"]),
    // Profiles, NIP-05 badges, pictures (also by the user's server) and planets, emoji, link previews, languages.
    .library(name: "Resolvers", targets: ["Resolvers"]),
  ]
  targets += [
    .target(
      name: "Sync",
      dependencies: [
        "AstrenzaCore", "HTTPFetch", "NostrKit", "NostrCrypto", "RelayCore", "RelayPool", "StoreCore", "Store",
        "SyncCore",
      ]),
    .executableTarget(name: "SyncProbe", dependencies: ["NostrKit", "RelayCore", "Store", "Sync", "SyncCore"]),
    .testTarget(
      name: "SyncTests",
      dependencies: [
        "Sync", "AstrenzaCore", "HTTPFetch", "NostrKit", "NostrCrypto", "RelayCore", "RelayPool",
        "RelayPoolTestSupport", "StoreCore", "Store", "SyncCore", "FakeRelay", "NostrTestSupport",
        .product(name: "GRDB", package: "GRDB.swift"),
      ]),
    .target(
      name: "Resolvers",
      dependencies: [
        "AccountKeys", "AstrenzaCore", "HomeTimeline", "HTTPFetch", "MediaServerCore", "NostrCrypto", "NostrKit",
        "RelayCore", "ResolverCore", "Stellarid", "Sync", "SyncCore",
      ]),
    .testTarget(
      name: "ResolversTests",
      dependencies: [
        "Resolvers", "AccountKeys", "AstrenzaCore", "HTTPFetch", "HomeTimeline", "MediaServerCore", "NostrCrypto",
        "NostrKit", "ResolverCore", "Stellarid", "Sync", "SyncCore", "NostrTestSupport",
      ]),
  ]
#endif

// A warning fails the build of every target here, tests included, with `ASTRENZA_WARNINGS_AS_ERRORS=1` (`make
// test-package` and the Linux job), as it does in the app target. Not always: Xcode 27 builds this package as the app's
// dependency with `-suppress-warnings`, which conflicts with it. Never the package's own dependencies.
if Context.environment["ASTRENZA_WARNINGS_AS_ERRORS"] == "1" {
  let warningsAsErrors: [SwiftSetting] = [.treatAllWarnings(as: .error)]
  for target in targets {
    target.swiftSettings = (target.swiftSettings ?? []) + warningsAsErrors
  }
}

let package = Package(
  name: "AstrenzaKit",
  platforms: [.iOS(.v27), .macOS(.v27)],
  products: products,
  dependencies: dependencies,
  targets: targets
)
