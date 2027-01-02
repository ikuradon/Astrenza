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
- **`EventSigner` is the only way to a signature.** A remote signer (NIP-46, "Remote signers", below) implements the same
  protocol: it may take as long as a person needs, or fail, and its accounts have no private key on the device. What any
  signer returns is checked with `EventDraft.isSigned(as:by:)` before it is stored or sent.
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
- Nothing writes NIP-04: it has no MAC, and what is in it can be changed on the way. The one exception is a request to a
  wallet that reads nothing else ("A wallet's connection", below). `NIP04.encrypt` stands beside the reading half, is not
  visible outside the package, and `WalletCipher` is its only caller there but for the tests.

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
  still holds it. So a remote signer's answer that comes after the account was left goes nowhere.

## Remote signers

`RemoteSigner` is an `EventSigner`, a `SelfDecrypter` and a `MessageCipher` whose key is in another app or on another
device (NIP-46). The screens, the writer, the messages and the sync learn one thing about it: `mayTakeLong`.

- **`SignerCore` decides, `RemoteSigner` runs it.** `SignerMachine` is a pure state machine: which answers count, what is
  asked again, when waiting ends. The shell has a `RelayPool` of its own: other relays than the account's sync, another
  key, no store. It connects when something is asked and ends with `close()`.
- **Each connection has a client key made for it**, which signs no post. It is kept with the signer's public key and the
  relays in one Keychain item per account (`SignerConnectionStore`), under the rules an account's key has and a service
  name of its own. The secret of an address is never kept: it lives in memory until the signer has answered. Neither has
  a text form, and no error repeats an address.
- **Only the signer's own key counts.** An answer by another key, with a bad signature, that does not decrypt, or to a
  request nobody waits for is ignored. A code is answered only by a `connect` answer that returns its secret. The
  signer's key is not the account's: the account is asked for (`get_public_key`), shown, and confirmed before anything
  is kept. A signature by another account later is not used, and the app says so.
- **Asked again only where twice does no harm.** Relays do not keep these events, so an answer sent while the connection
  was down is lost. After a reconnect a request goes out again with the same id, three times at most; the first
  valid answer counts. Each time is one event for all relays: a relay that comes back gets the next one only when it had
  the last one, so two relays that drop together are one more time and not two. The older event is taken back from
  the relays that have not taken it yet. `connect` never goes out again: its secret counts once. Whether it arrived
  shows by asking for the account.
- **Limits:** 120 seconds for an answer, 20 for what a signer answers by itself, 25 to reach a relay (10 on this
  device), 5 minutes for a page.
- **Leaving closes the connection before the sync stops:** everything that waits for the signer ends then. What a tap
  began has 30 seconds behind the next account's screen first (`AccountWriter.finishTaps`). Going back to the account or
  removing it ends that at once, so a silent signer holds up neither.
- **The mute list's private part is one question at a time,** and nobody waits for it (`MuteModel`). A signer that said no
  or nothing is asked again at a pull or the next launch only; one that was not reached, when the app comes to the front.
  What it decrypted is kept, sealed like messages and gone with them when the signer is disconnected (`AccountMutes`): a
  signer is asked once for each version of the list, and a look for notifications can leave out who is muted.
- **Messages are read one question at a time too** (`MessageBox.askNext`), because its user may have to confirm each. Three
  in a row without an answer end it, and that is kept: the next launch does not start over, only the user's tap does. A
  refusal is kept by the event's id beside the drafts, sealed like them; silence only in memory, and "not reached" is
  neither. NIP-46 has no error codes, so `SignerFailure.saysUnreadable` looks for the words of a damaged text, and
  anything it does not know is a refusal: a message given up by mistake would be lost, one asked about again is not. What
  no key can open by its form alone is never sent to the signer.
- **What a signer returns as encrypted is checked for its form** (NIP-44, version 2) before it is sent anywhere, or a
  broken signer could give back the plain text.
- **The wrap of a message is made here,** with a key for it alone. The signer encrypts and signs the seal only.
- **The permission for an upload may get old while the signer's user decides.** One that took more than half of its five
  minutes is not used, and the signer is asked for another, once.
- **What says nothing about the signer changes nothing in Settings:** no answer to `switch_relays`, which many signers do
  not know, or to a request that may have been too long.
- **The permissions asked for stand in one place** (`SignerPermissions`): the kinds the app signs, encrypting and
  decrypting. Whoever teaches the app another kind adds it there. They are asked for once, when the signer is connected:
  a connection made before a permission was added does not have it, and only another connection gets it. Until then the
  signer asks its user each time, or refuses, which the app says where the change was made.
- **An `auth_url` is a page a stranger chose.** `https` and a public host only, one question at a time with the host in
  it, opened in the browser sheet over the app after a yes.
- **A signer on this phone** is confirmed in its own app, with this one behind it. The system's time for expiring
  activities (`ProcessInfo.performExpiringActivity`) keeps the connection open for some 30 seconds then. A request whose
  answer comes later goes out again when the app is back. A code cannot be asked for again, because the app does not
  know its signer yet. It goes on waiting with the same code, and the screen says to open the signer again if it already
  agreed: it then returns the same secret.
- **Its address may name this device,** and nobody else's may: `wss`, exactly `127.0.0.1` or `localhost`, a port. The rule
  against the local network (`RouteDiscovery.usableRelay`) is for addresses that strangers write. `SignerRelays` makes the
  one exception, for an address the user entered (`BunkerAddress`) and the connection kept from it. The function that
  makes it is not visible outside `SignerCore`, and the relays a signer names later go through the strict rule. A crafted
  address that its user pastes can make the app open a TLS connection to a port of the same device and send one message
  encrypted under a throwaway key, no more.
- **The system decides whether its certificate is trusted.** There is no delegate that accepts another one: that trust is
  what keeps a third app from posing as the signer on its port. The app cannot tell "not trusted" from "not running",
  because the transport reports a closed connection only, so one failure (`SignerFailure.notRunning`) names both.
- **It is asked without a network path:** the link does not follow the path when one of its relays is on this device. So no
  change of the network ends the wait between two tries. That wait is two seconds at most there, not the thirty other
  relays get: the user opens the signer because the app says so, and a longer wait would outlast the request.
- **It stays when the signer names other relays** (`switch_relays`): those are asked beside it. A signer that names both
  loses its own address in the strict rule, and the only way to it without a network would go with it.
- **It gets the same event again after a reconnect,** where another signer gets a new one. Such a signer is the relay too:
  it sees that it has the event already and does not ask its user a second time. That holds for `connect` too. After five
  minutes it gets a new event, since signers refuse old ones.
- UIKit is used for two calls: `canOpenURL` and `open` for `nostrconnect://`, which SwiftUI's `openURL` cannot ask about.
  The scheme is named in `Config/Info.plist`, the one key Xcode cannot generate.

Known limits: `logout` is not sent, so a connection that was dropped here stays on the signer's list until its user
removes it. An account that is not shown cannot ask about a page while it finishes sending. A follow list of more than
some 800 people makes a request of more than 65,535 bytes, all that NIP-44 allowed before June 2026: older signers cannot
read it, and some relays do not take it. There is no other way to ask, so the change fails, and the app says that the
length may be why. The same holds for reading a very long private mute list. A signer on this device that ignores an
event it saw before would not answer after a lost connection until the time limit; none is known.

## A wallet's connection

A wallet with Nostr Wallet Connect (NIP-47) gives its user an address with a secret in it, a private key whose holder can
spend what the wallet allows. `WalletCore` decides and `Zaps` runs it, as `SignerCore` and `RemoteSigner` do.

- **The secret is kept like an account's key:** one Keychain item per account (`WalletConnectionStore`) under the same
  rules and a service name of its own. `WalletConnection` has no text form and gives it to nobody outside the package; a
  refused address is never repeated. The store knows the wallet's public key only. It goes with "Disconnect" and with the
  account, before the account's own key does; removing that key alone leaves it.
- **It signs what the wallet is asked, and nothing else.** The wish to zap (kind 9734) is the account's, and goes through
  `AccountWriter.signed(_:)` like a post, to a remote signer too. It goes to the address server and to no relay.
- **A payment is asked for once.** One relay gets one event with an expiry, and neither the machine nor the relay pool
  sends it again (`publishAttempts = 1` there). Only an answer the wallet gives before it begins, or a request that never
  left, counts as "not paid", and "paid" only with the preimage of the invoice. Everything else is unknown: it is looked
  up (`lookup_invoice`), which can be repeated.
- **It is written down first** (`ZapBook`, in the account's store), and struck out when its end is known. What a launch
  finds there was cut off. A payment that cannot be written down is not made.
- **`WalletModel.pay` is the only caller,** and takes a `ZapInvoice`, which exists only after the checks against the tap's
  amount and the signed request. `Bolt11` leaves the invoice's own signature to the wallet, which checks it before it
  pays.
- **NIP-44 where the wallet says that it reads it, NIP-04 where it does not.** Many wallets still know only that. Its
  missing MAC is made up for here: a request and an answer are signed events, their signatures are verified before
  anything is decrypted, and only the wallet's key counts. AES-CBC is swift-crypto's, as for reading. Nothing else may
  call it.
- **The address servers are strangers.** They are asked through `PublicHTTPSLoader`, with two redirects, each checked, and
  256 KiB at most.

Known limits: a wallet whose relay drops an answer while the app is away is asked again with `lookup_invoice`, which not
every wallet has; then the end stays unknown until the user looks. Budgets are the wallet's.

## The keys of push servers

What opens the pushes of a push server (decision 0020) is no account's key: a pair of keys and a secret made for that one
server, the handle the bridge gave out for it with its secret, and for each account there the token that renews and ends
its registration. Whoever had them could read the notifications of that server and end them, and could sign nothing.

- **One Keychain item for each server** (`PushStore`, `KeychainPushRecordStore`) holds all of it as one `PushRecord`, so
  none of it is ever there without the rest. The app alone writes it.
- **In a Keychain group of its own** (`<the app's id>.push`), which the app shares with its notification extension and
  nothing else. That extension opens what comes while the app does not run, and its own entitlements name this group and the
  one for files alone (`Config/NotificationServicePush.entitlements`). The accounts' keys, connections and vaults stay
  in the app's own group, which the extension has no part in: a fault in the code that reads strangers' bytes reaches
  nothing that is kept there. So that new items without a group still land in the app's own, that one is the first in the
  entitlements. What this does not cover stands below ("What is left").
- **Readable from the first unlock on, on this device only** (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`), where the
  accounts' keys need an unlocked phone: a push comes to a locked one.
- **Files beside them** (`PushFolder`, decision 0020) hold no key and no token. One has the people an account muted, privately
  too, readable from the first unlock on like these keys: the vaults that hold such things otherwise need an unlocked phone.
- **Printed it says "hidden"**, as do the requests to both servers and their answers. Nothing of them goes into a log or a
  message: an error names the step, and never an address, a token or a code.
- **A launch forgets who is not on this device** (`forgetOthers`): the Keychain outlives the app. What stays of an account that
  went, in whatever way, is what ends its registration: an id, its token and a day, without the account's key
  (`PushLeaving`; decision 0020, "How it ends"). That and the server's keys go when the server confirmed it, or when it
  forgot it by itself, after 30 days where it named no day and after a year at most.
- **The tokens are used without asking anybody**: what they can do is extend, feed and end a registration, and give it
  another address of this phone. The code for that (`PushServers+Upkeep.swift`) has no way to a signer.
- **What the account signs is one request** (kind 27235, NIP-98), with its address, its method, the hash of its body and a
  random mark, by a tap. It goes into the header of that request, never into the store or to a relay. A remote signer is
  asked for that kind by name when it is connected (`SignerPermissions`).
- **The bridge is not told whose phone it is** where the server takes the proof that hides it: it signs a hash of the
  account's key with 32 random bytes, and only the server gets these.

**What is left.** iOS gives no group to read alone, so whoever could run code of their own in the extension could also write
into the group it shares with the app. The app names no group when it looks for its other items. One planted there under
the name of an account's key, a connection to a signer or a wallet, or a vault would be found in the place of the real
one: the next such secret that is saved would be written into it, where the extension can read it. No way to run code there
is known, and what is in the app's own group already stays out of reach. The remedy is to name the app's own group in
those queries too (`KeychainItems`, `KeychainVaultStore`). It waits until it was tried on an iPhone over an existing
installation, in a build with push and in one without: where the group named is not exactly the one the items are in, every
account's key would be gone for the app.

**Whoever did not write this part checks it by itself before it is in a release**: the two groups in the entitlements of the
built app and its extension, what is written where, what each of the two servers is sent, and that nothing of it is printed.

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
  in the settings can write again without entering it. Its connections to a signer, a wallet and a preview server come
  back with it in the same way, also when only its npub was entered.

## Signing the simulator's app

The Keychain answers an app without an identity `errSecMissingEntitlement`, and the `make` targets built everything
with signing off. They now sign simulator builds ad hoc (`CODE_SIGN_IDENTITY=-`, with an empty `DEVELOPMENT_TEAM`), so
Xcode gives the app its `application-identifier`. That needs no certificate, account or team: on a machine without any,
CI's included, Xcode puts a placeholder where the team would be. Device builds from `make` and the Release check stay
unsigned, and signing for a device from Xcode through `Config/Local.xcconfig` is as before. Entitlements written by hand
or passed through the linker would have been a second place that says who the app is. The file for push (decision 0020)
names its groups by the same setting as the id for that reason, and a build without push has an empty one.
