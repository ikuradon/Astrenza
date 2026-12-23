# 0006: Keys and signing

Status: accepted (docs/spec.md, "Writing"; plan 5.5 with the differences named below).
Date: 2026-12-23.

## Decision

- **A private key is a `SecretKey`** (`NostrCrypto`), and nothing else holds one. It is made from an `nsec` by
  `SecretKey(nsec:)`, the one place that decodes an `nsec`: `NIP19Entity`, `nostr:` links and the content parser keep
  refusing them. It signs whole events (`sign(_:)`: BIP-340 over the NIP-01 id, with fresh auxiliary randomness), not
  bytes. libsecp256k1 does the arithmetic (decision 0003).
- **It is kept in the device's Keychain** (`AccountKeys`, `KeychainKeyStore`): one generic password item per account
  under a service name of its own, `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, never synchronizable, in the app's
  own access group. Saving again changes the item in place. A key is saved only for the account it belongs to.
- **It is read for each event and dropped after it** (`KeychainSigner`). No screen, model or sync holds a key; they
  hold an `EventSigner`, which knows only the public key and how to sign. One exception: the entry's model holds the key
  just typed until the account is confirmed, which saves it, or the entry changes, which drops it.
- **`EventSigner` is the only way to a signature.** A remote signer (NIP-46) implements the same protocol later: it
  may take as long as a person needs, or fail, and its accounts have no private key on the device. What any signer
  returns is checked with `EventDraft.isSigned(as:by:)` before it is stored or sent.
- **What is signed is built in one pure place** (`Compose`): the tags, and what is refused.
- **The permission for an upload is signed like a post, and is none.** A Blossom server takes a picture with a signed
  kind 24242 event (`EventDraft.uploadAuthorization`). It names one file by its hash, one server and an end five minutes
  away, so whoever gets hold of it can do nothing else with it. It goes into that request's header, never into the store
  or to a relay.
- **What the account encrypted to itself is read the same way** ("Reading what the account encrypted", below): the key
  store's signer is also a `SelfDecrypter`, which takes a payload and gives its text.

## Reading what the account encrypted

The private part of a NIP-51 list, such as the mute list, is the content of the account's own event, encrypted by the
account to itself. `SelfDecrypter.decryptOwn(_:)` reads it. `KeychainSigner` takes the key from the Keychain for the
call, as for a signature; a remote signer answers over the network, so it is async and can fail.

- `SecretKey.decrypt(_:from:)` takes NIP-44 version 2 and, by its `?iv=`, the NIP-04 older clients wrote. The arithmetic
  is libsecp256k1's, everything else swift-crypto's (`Crypto` and `CryptoExtras`, decision 0003).
- **Lists are only read.** `SelfDecrypter` has no function that encrypts, and nothing in the app writes such a list: one
  written back wrongly loses entries nobody else can see. The app can encrypt otherwise ("Encrypting", below); changing
  a private list still needs a decision of its own.
- The payload is untrusted: its length, base64, version, MAC (before anything is decrypted, in constant time), padding
  and UTF-8 are checked, and a `DecryptionError` names the step that failed and nothing of the text or the key.
- NIP-04 has no MAC. Here the text comes out of an event the account signed, whose signature was verified, and that
  covers it; it would not cover a message from somebody else.
- NIP-44 has allowed texts of 64 KiB and more since June 2026, with a longer length in front. They are read: a list of
  some 900 people is that long. The limit is ours, a text of 1 MiB, as the NIP leaves it to the reader.

## Encrypting

`SecretKey.encryptNIP44(_:to:)` writes a NIP-44 version 2 payload to one other key. What a remote signer is asked goes
through it, and direct messages do ("Messages to and from others").

- The nonce is 32 fresh random bytes for each call. No caller outside the package can choose it: two texts under one
  nonce give both away. Inside the package only the tests do, for the published vectors.
- A text has 1 byte to 1 MiB, the limit of the reading half, so the app can read all it writes.
- Nothing writes NIP-04: it has no MAC, and what is in it can be changed on the way.

## Messages to and from others

A direct message (NIP-17) is encrypted twice: in a seal (kind 13) with the account's key, and in a wrap (kind 1059) with a
key made for that wrap alone. `Compose` builds and opens both (`GiftWrap`), `DirectMessages` keeps and sends them.

- **`MessageCipher` is a protocol of its own** beside `SelfDecrypter`: one text to or from one person for each call,
  async and throwing, since a remote signer answers each over the network. An answer that a payload is damaged is a
  `DecryptionError` and final; any other error means that nobody could be asked, and the message is opened later.
- **The seal says who wrote a message.** Its signature is verified before the text in it is decrypted, and the message
  must name the seal's signer as its writer. The wrap's signature only says that the wrap is whole.
- **The account signs the seal**, checked as every signed event is. The wrap's key is made in `GiftWrap.wrap`, signs once
  and is gone.
- **NIP-04 is read only as a kind 4 event**, whose signature was verified and covers the payload. In a wrap it is refused:
  nothing there would show a change.
- **What was decrypted is sealed again** before it is written (`MessageVault`, ChaCha20-Poly1305), under the name of its
  row, so that no row opens in another's place. The key is 32 random bytes in the Keychain, one for each account, as
  strictly kept as the account's own. It is not derived from the account's key, which a remote signer never gives.
  When the account is removed it goes before the files, and when only the account's key is removed it goes before that,
  with the cache: nothing decrypted outlives the key. Without it the cache is made again from the wraps, and what was
  written and not handed over is lost.
- **One box for an account at a time.** A box that was let go of (`MessageBox.close`) writes nothing any more, whoever
  still holds it.

## What never happens with a key

- It is never shown, copied, exported or logged. `SecretKey` has no `Codable`, no text form and no bytes outside the
  package; printed, dumped or mirrored it says `SecretKey(hidden)`. `SecretKey(nsec:)` gives nil without a reason, so
  no error can carry what was typed.
- It never goes into the store, the settings or a file, and no other device can read it, not even from a backup of this
  one. A key written into a post is left out of the draft that is kept (`DraftTags.withoutPrivateKeys`).
- It never goes into an event: a text or tag that holds an `nsec` is refused (`DraftTags`). A key written as 64
  hexadecimal characters cannot be told from an event id and is not recognised.
- No package test touches a developer's own keychain: the Keychain code compiles for iOS only, and the app's unit tests
  run it in the simulator with throwaway keys under a service name of their own.

## Why

- **Only while unlocked**, where the plan had "after first unlock": an event is signed when the person writes it, with
  the device in their hand. What is sent later in the background is signed already.
- **This device only, never synchronised:** a key cannot be changed once it has leaked, so it goes where its owner puts
  it and nowhere else. A new phone asks for it again.
- **The Keychain, not the Secure Enclave:** the Enclave has no secp256k1.
- **A key of its own type, not a string or bytes:** those are logged, compared and passed around by accident.

## Known limits

- The bytes are zeroed when a `SecretKey` is freed. The text it was typed as, the decoder's copies, the data the
  Keychain hands over and the copy a decryption computes with are ordinary memory until it is used again.
- iOS keeps Keychain items when an app is deleted. After installing the app again, an account whose key was not removed
  in the settings can write again without entering it.

## Signing the simulator's app

The Keychain answers an app without an identity `errSecMissingEntitlement`, and the `make` targets built everything
with signing off. They now sign simulator builds ad hoc (`CODE_SIGN_IDENTITY=-`, with an empty `DEVELOPMENT_TEAM`), so
Xcode gives the app its `application-identifier`. That needs no certificate, account or team: on a machine without any,
CI's included, Xcode puts a placeholder where the team would be. Device builds from `make` and the Release check stay
unsigned, and signing for a device from Xcode through `Config/Local.xcconfig` is as before. Entitlements written by hand
or passed through the linker would have been a second place that says who the app is.
