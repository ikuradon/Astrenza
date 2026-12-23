# 0003: Crypto dependencies (swift-secp256k1, swift-crypto)

Status: accepted (plan 5.1, option B, and decision 0002 name both packages for M2b-1).
Date: 2026-12-08. Milestone M2b-1, plan sections 5.1 and 12.

## Decision

`NostrCrypto` uses two packages and nothing else:

| Package | Product | Used for | Pin |
| --- | --- | --- | --- |
| [swift-secp256k1](https://github.com/21-DOT-DEV/swift-secp256k1) (21-DOT-DEV, MIT; vendors Bitcoin Core's libsecp256k1) | `P256K`, default traits | BIP-340 Schnorr verification and, with an account's key, signing and the unhashed ECDH secret that NIP-44 and NIP-04 start from (`NostrCrypto`; decision 0006); BIP-340 signing with throwaway keys in the test support target `NostrTestSupport` (package tests; the app's test bundles through the debug harness product, see Boundaries) | `.upToNextMinor(from: "0.25.1")` |
| [swift-crypto](https://github.com/apple/swift-crypto) (Apple, Apache-2.0) | `Crypto` | SHA-256 of the NIP-01 serialization (event ids); HKDF and HMAC-SHA256 for NIP-44 | `.upToNextMajor(from: "5.2.0")` |
| the same package | `CryptoExtras` | The ciphers CryptoKit does not offer: raw ChaCha20 from counter 0 (`Insecure.ChaCha20CTR`, NIP-44) and AES-256-CBC (`AES._CBC`), to read the NIP-04 older clients wrote | as above |

swift-crypto pulls in swift-asn1 (Apple, Apache-2.0). `Package.resolved` of the package and of the app project pin all
three to exact revisions (0.25.1 `ba04e9d`, 5.2.0 `b0b1963`, swift-asn1 1.7.6 `811e7af`, checked against the tags on
GitHub).

## Why

- libsecp256k1 is the reference implementation of BIP-340 and the most reviewed secp256k1 code there is; we do not
  write curve arithmetic ourselves (plan 5.1). swift-secp256k1 is the maintained Swift wrapper, builds on Linux, and
  verifies messages of any length, so every BIP-340 vector runs through it.
- swift-crypto gives the CryptoKit API on Linux too (backed by BoringSSL there, by CryptoKit on Apple platforms), so
  the pure targets stay testable in the Linux job (decision 0002, R2), unlike CryptoKit itself.
- Our targets name the product `CryptoExtras` only; the module `Crypto` comes with it. With both products named, Xcode
  makes `Crypto` a framework of its own and leaves the product of that name without a binary: the app does not link.
- `CryptoExtras` runs on BoringSSL everywhere, so the app carries BoringSSL's code too and its first build takes longer.
  The alternatives were ciphers written by hand, which we do not do, and CommonCrypto, which has no ChaCha20 and is not
  on Linux.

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
  signature or the key fails. The 2 nostr-tools events with control characters verify through the second candidate
  (see "Event ids"); an id that matches neither form, a mix of the two forms, another escape spelling, and any
  `\u00XX` spelling in an event without such characters fail.
- NIP-44 (decision 0006): the official vectors for conversation keys, message keys, padded lengths, payloads written and
  read, and the 12 payloads that must fail, each for its reason; the long texts, and the three lengths around the longer
  length prefix from the text of the NIP, by their checksums. NIP-04 has no official vectors: a text encrypted in the
  test with `AES._CBC` is read back.
- The same tests run on macOS (`make test-package`) and in the Linux job (`swift:6.4.3-noble`).

## Boundaries

- An account signs with a `SecretKey` (`NostrCrypto`), kept in the Keychain (decision 0006). Signing with throwaway keys
  lives only in `NostrTestSupport`, which has no product of its own. Since M2b-6b it is part of the debug harness product
  `DebugTimelineWorld`, which only the app's test bundles (`AstrenzaTests`, `AstrenzaUITests`) link, never the app
  target, so it is no input of the Release app. CI builds Release and runs `make check-release-symbols`, which searches
  the Release app bundle and the app's link file lists for the four module names (this one among them) and fails closed
  when it cannot inspect them in full; a pass means it finds no artifact that names the four modules (decision 0002,
  "Debug harness", lists what it inspects and when it fails closed).
- Ids built here (`EventVerifier.id`, `computedID(of:)`, the test signer) follow NIP-01 to the letter. The second
  candidate below exists only in verification.

## Event ids

Decision (M2b-1): verification accepts a second id candidate for one case only.

- NIP-01 escapes seven characters in the id serialization and writes every other byte verbatim. `JSON.stringify`,
  which nostr-tools and other implementations use, also writes U+0000 to U+001F outside those seven as lowercase
  `\u00XX`. For events containing such a character the two serializations differ, and so do the ids.
- When the NIP-01 id does not equal `id` and the event contains such a character, `EventVerifier.verify` hashes the
  `JSON.stringify` form (`Event.jsonStringifySerialization`: those characters as lowercase `\u00XX`, nothing else
  changed, DEL and above verbatim). The event is valid if that hash equals `id` and the signature over `id`
  verifies. Otherwise the result is `idMismatch` with the NIP-01 id.
- `EventVerifier.computedID(of:)` stays strict NIP-01; `EventVerifier.jsonStringifyID(of:)` is the separate,
  documented second candidate and is nil for events without such characters.

Why:

- Other implementations hash the `\u00XX` form, so a strict-only verifier would reject their genuine events that
  contain these characters, and those events cannot be re-signed by anyone but their author.
- The signature still covers one 32-byte id, which is SHA-256 of one exact byte string; accepting a second
  serialization of the same fields does not let anyone change what was signed.
- There is no preimage ambiguity: each form is a fixed function of the fields, so the two candidates are two specific
  hashes, not a family of spellings. Mixed forms, upper-case hex, `\u00XX` for the seven listed characters or for any
  other character are not accepted, and events without these characters have exactly one candidate.
