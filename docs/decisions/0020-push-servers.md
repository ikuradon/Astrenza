# 0020: Push servers: any of them, chosen by the user

Status: accepted (docs/spec.md, "Push servers"). Finding one and registering is built. The extension that opens what
arrives, renewing, and direct messages follow.
Date: 2027-01-02.

iOS wakes the app when it likes (decision 0017). A notification within seconds needs a server that watches the relays while
the app does not run, and Apple takes pushes for an app only from whoever holds the app's own key. So there are two
servers:

- **The push server** watches relays for its users and encrypts what it found for their phones (Web Push, RFC 8291). Anybody
  can run one; a relay can name the one beside it in its NIP-11 document (`push_gateway`).
- **The bridge** holds the key for Apple, belongs to whoever builds the app, and hands on what it cannot read.

The protocol between them is open and written down elsewhere. `PushCore` speaks it and is tested against the protocol's own
examples (`PushCoreTests/Fixtures`).

## Why any push server

One server for everybody would know who uses the app, whom they follow and who writes to them. A list of good ones in the
app would be the same with more steps. So the app names none in its code: it finds those the account's own relays name, which
see most of this already, and takes an address that is typed.

It asks only the relays the account reads on, for the document it reads at every connection anyway, and a server only once
the page of the account's servers is open. Whether a server watches a relay is a claim of both: a relay could name any
server to send people there, and a server could say that it watches every relay.

## Why the bridge and the suggested server are build settings

Apple's key belongs to a team, and so does the bridge that holds it. Whoever builds the app with their own team needs their
own bridge, and no address of anybody's server belongs in a public repository. `Config/Signing.xcconfig` has the settings
with push switched off, and `Config/Local.xcconfig` may say otherwise:

| Setting | What it says |
| --- | --- |
| `ASTRENZA_PUSH` | `YES`: this build can receive push. It chooses the entitlements |
| `ASTRENZA_PUSH_BRIDGE` | the bridge's host |
| `ASTRENZA_PUSH_GATEWAY` | a push server to suggest, or nothing |
| `ASTRENZA_PUSH_ONE_OPERATOR` | `YES`: that server and the bridge are in one hand, which its page then says |

They reach the app through its Info.plist (`PushBuild`). Without `YES` and a bridge the second way is not listed.

**Two files of entitlements**, because a free team cannot sign one that has `aps-environment`, not even an empty one.
`Astrenza.entitlements` is empty: a build without push is signed as before. `AstrenzaPush.entitlements` has the push
entitlement, the group for files and the two Keychain groups. Another feature that needs the group for files adds it to the
first file.

**Sandbox or production** is read from the profile inside the app, not from the configuration: a Release build that was put on
a phone from Xcode is known to Apple's sandbox alone. An app from the App Store has no profile and is production.

## Two Keychain groups

The extension that opens a push reads bytes of strangers, without the app, on a locked phone. It gets what it needs for that
and nothing that signs: decision 0006, "The keys of push servers". It reads the group for push and never writes it, so the
app and the extension cannot overwrite each other's changes.

## One address for each server

The app has one record for each push server (`PushRecord`): keys, the bridge's handle, the registrations. Two servers that
compare what they have find nothing in common but the account, and the bridge will not take a push from one under the other's
handle. Accounts at the same server share the record. A handle for each account would hide from the server that they are on
one phone, but the times of their registrations would tell it all the same, and the bridge would count phones that are not
there. So the page says it.

## The machine

`PushRun` is sans-I/O like the others. It takes one account through the steps: iOS's permission, Apple's device token, the
bridge's handle, the code of a silent push that shows that token and phone belong together, the bridge's proof, one
signature, the server's answer.

- **The id of a registration is made and kept before it is sent** (`create_id`). When the answer is lost, the next try sends
  the same one and gets the registration that is there, not a second one.
- **Everything is kept before what comes after it**: a handle before its code is waited for, a token before "on" is shown.
- **A refused signature is made anew once**, with the server's clock where it says it, and never in a loop.
- **One registration at a time has the phone's part.** The silent push does not say which handle it is for. Who waits for a
  signer is past that, and a signer may take hours.
- **Nothing is asked of a signer but by a tap**: "Turn on", "Save", "Try again". So a change of what an account is told of
  waits for Save on the server's page, though it counts for the app itself at once.

## Why the looks go on

A server may watch one of five relays, may know no zaps, may be gone tomorrow, and iOS drops pushes of an app that was
closed by force on some days and not on others. The app cannot tell silence from a broken chain. So every look of decision
0017 goes on with push servers too, and finds what they left out.

## Known limits

- Until the extension is there, a push that arrives shows the text the bridge puts on it, and the look tells of the same
  thing again.
- A server that first sends a code of its own (`activation`) stays at "the first push did not arrive yet": only the
  extension can read that code.
- A registration is not renewed yet and ends when the server says. One that could not be ended is not tried again by itself.
