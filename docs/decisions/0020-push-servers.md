# 0020: Push servers: any of them, chosen by the user

Status: accepted (docs/spec.md, "Push servers"). Finding one, registering, and the extension that opens what arrives are
built. Renewing and direct messages follow.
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

## The extension

`NotificationService` is a target of its own, which iOS starts for each push before it is shown. It is a hull: `PushCore`
opens and reads (`PushKeys.open`, `PushMessage`, `PushReader`) and says what to show (`PushCard`), `PushStore` has the files
(`PushFolder`), and the words are the app's (`AlertWords` and `PushCardWords`, built into both, with the String Catalog). It
links no database, no SwiftUI, nothing that connects to a relay and nothing that reads the accounts' keys. It asks nobody, so
nobody learns when a phone got a push.

- **The key that opens a push says who sent it.** Each server has a pair of keys of its own, so they are tried in turn. What
  the push says of its account and its registration counts only when that very server has that registration.
- **Something is shown for everything**: iOS would otherwise show what the bridge wrote. What is not understood is "New
  notification". So it is for a newer version of the protocol, for a kind of event this version does not tell of, and for bytes
  that no key opens.
- **Words, names and dates are a stranger's.** A text goes through the same filter as a post's (`ShownText`), a date cannot be
  later than now, and a relay the server names is not asked: the app asks the account's own.
- **Nothing of the push stays in the notification** but the account, the event and the registration (`AlertLink`), which a tap
  needs. The sealed body is dropped.
- **It is in every build**, also in one without push and in the Release app. There its entitlements are empty and it is never
  started. A target that is there only sometimes would be a second project to keep working.

## What the app and the extension leave each other

Three files in the group's folder (`PushFolder`). The app writes two and the extension one, so neither overwrites the other,
and no lock is held that iOS would end a sleeping app for. They are written whole and moved into place, readable from the
first unlock on (`completeUntilFirstUserAuthentication`, as a push comes to a locked phone), and in no backup. They go when no
account is registered any more, and what is in them of an account goes with it.

| File | Written by | What is in it |
| --- | --- | --- |
| `names.json` | the app, when it is left | for each registered account: names, whom it muted, and its own name where there are several |
| `told.json` | the app | the events its looks told of, and those that came by push while it was in front |
| `pushed.json` | the extension | the events it showed, and the codes of servers that wait for one |

No message, list of follows, draft or post is in them. The names are of people followed, mixed with those of the last
notifications and not marked, and the user's own names for people are among them.

**Whom the account muted privately is in `names.json`** as readable as the rest. Without it a push would name just those people
on the lock screen. A phone that is locked when the app is left cannot read the private part of the list: the people of the
last time stay then.

## Told once

Each side asks the other's log before it makes a sound.

- **The extension** makes no sound for what is in `told.json` or in its own file, and takes away the notification of the same
  event or, for messages, of any message of the account. iOS gives a push an id nobody can choose here, so the new one takes the
  place of the old one and not the other way round.
- **A look** takes what `pushed.json` has into the account's `AlertBook` right before it tells of anything, and is silent about
  it.
- **In front** the extension runs all the same and notes the push, but iOS shows nothing. The app then writes the event down as
  hidden. Until it is shown after that, it counts as not told.

## Memory

iOS ends an extension of this sort at some 24 MB. A Release build of the code that opens a push, run on a Mac with the largest
files there can be and the largest push, took 9.4 MB after sixty pushes in a row. Most of that are the names: with those of one
account it was 7.3 MB, and with ten accounts of 1,000 people each 17 after three. So all accounts share the room of three
(`PushNames.limit`). What the Keychain and the notification centre take on a phone comes on top and was not measured. Measure
again before more goes into a file, or a picture into a notification.

## Why the looks go on

A server may watch one of five relays, may know no zaps, may be gone tomorrow, and iOS drops pushes of an app that was
closed by force on some days and not on others. The app cannot tell silence from a broken chain. So every look of decision
0017 goes on with push servers too, and finds what they left out.

## Known limits

- **The extension has not run on a phone yet.** The simulator starts none without Apple, and `simctl push` shows a push as it
  is. Everything it calls is tested, the hull around it only built, signed and read.
- Two servers that send the same at the same moment can both be seen: the second makes no sound, but the first is not in the
  notification centre yet when it looks for it.
- A push about something a look told of in one line with others ("Alice and 3 others liked your post", "8 more") stands beside
  that line, without a sound.
- A registration is not renewed yet and ends when the server says. One that could not be ended is not tried again by itself.
