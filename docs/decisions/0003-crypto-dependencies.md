# 0003: Crypto dependencies (swift-secp256k1, swift-crypto)

Status: accepted (plan 5.1, option B, and decision 0002 name both packages for M2b-1).
Date: 2026-12-08. Milestone M2b-1, plan sections 5.1 and 12.

## Decision

`NostrCrypto` uses two packages and nothing else:

| Package | Product | Used for | Pin |
| --- | --- | --- | --- |
| [swift-secp256k1](https://github.com/21-DOT-DEV/swift-secp256k1) (21-DOT-DEV, MIT; vendors Bitcoin Core's libsecp256k1) | `P256K`, default traits | BIP-340 Schnorr verification (`NostrCrypto`); BIP-340 signing in the test-only `NostrTestSupport` | `.upToNextMinor(from: "0.25.1")` |
| [swift-crypto](https://github.com/apple/swift-crypto) (Apple, Apache-2.0) | `Crypto` | SHA-256 of the NIP-01 serialization (event ids); later HKDF and HMAC for NIP-44 | `.upToNextMajor(from: "5.2.0")` |

swift-crypto pulls in swift-asn1 (Apple, Apache-2.0). `Package.resolved` of the package and of the app project pin all
three to exact revisions (0.25.1 `ba04e9d`, 5.2.0 `b0b1963`, swift-asn1 1.7.6 `811e7af`, checked against the tags on
GitHub).

## Why

- libsecp256k1 is the reference implementation of BIP-340 and the most reviewed secp256k1 code there is; we do not
  write curve arithmetic ourselves (plan 5.1). swift-secp256k1 is the maintained Swift wrapper, builds on Linux, and
  verifies messages of any length, so every BIP-340 vector runs through it.
- swift-crypto gives the CryptoKit API on Linux too (backed by BoringSSL there, by CryptoKit on Apple platforms), so
  the pure targets stay testable in the Linux job (decision 0002, R2), unlike CryptoKit itself.

## Version policy

- swift-secp256k1 is 0.x and warns that its API may change, so it moves only within a minor version (0.25.x).
  A minor update is a deliberate change: read the release notes, rerun the vectors on macOS and Linux, update
  `Package.resolved`.
- swift-crypto follows semantic versioning; updates within major 5 are allowed, a new major is a deliberate change.
- No other crypto dependency without a new record.

## What the tests verify

- All 19 rows of the official BIP-340 `test-vectors.csv` through the verifier, including the 10 that must fail and the
  messages of 0, 1, 17 and 100 bytes; the 8 signing rows through the test signer, which must reproduce each signature
  exactly.
- Event ids: SHA-256 of a hand-written serialization checked against an independent hash; 14 events signed by
  nostr-tools 2.26.1 give the same serialization bytes, id and a valid signature; tampering with any field, the
  signature or the key fails.
- The same tests run on macOS (`make test-package`) and in the Linux job (`swift:6.4.3-noble`).

## Boundaries

- The app-facing products (`NostrKit`, `NostrCrypto`) have no signing API and hold no keys. Signing lives only in
  `NostrTestSupport`, which is in no product; key storage and signing arrive with the signer in M3 (plan 5.5).
- Event id serialization follows NIP-01 to the letter: only the seven listed characters are escaped. Clients that
  serialize with `JSON.stringify` escape the other control characters as `\u00XX` and get a different id, so their
  events containing such characters fail verification here. A test pins this; accepting both forms would be a separate
  decision.
