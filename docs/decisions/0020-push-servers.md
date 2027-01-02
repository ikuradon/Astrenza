# 0020: Push servers: any of them, chosen by the user

Status: accepted (docs/spec.md, "Push servers").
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

Who comes after the last of them left is a stranger to the server, also while it did not confirm that end: the record gets
new keys before it registers again (`renewKeys`), and the address the others had is never used once more. A registration
whose answer got lost is still there, so the next try sends the same keys. One that was on its way with the others' address
when the last of them left keeps it: with another one it would have to move the next day, and at a server that cannot keep
from the bridge whose phone it is, sign once more.

**The server's `api` has to be at its own origin.** The protocol does not ask for that. But a document could name the API of
another server, have the account register there, name its own address the next day, and be handed the other server's token
with the next list. The reference server always serves both from one origin. One that does not counts as no push server.

## The machine

`PushRun` is sans-I/O like the others. It takes one account through the steps: iOS's permission, Apple's device token, the
bridge's handle, the code of a silent push that shows that token and phone belong together, the bridge's proof, one
signature, the server's answer.

- **The id of a registration is made and kept before it is sent** (`create_id`). When the answer is lost, the next try sends
  the same one and gets the registration that is there, not a second one.
- **Everything is kept before what comes after it**: a handle before its code is waited for, a token before "on" is shown.
- **A refused signature is made anew once**, with the server's clock where it says it, and never in a loop.
- **The code of a server's first push may come before its answer does.** The extension cannot say then what it is for, so the
  app looks for it before it takes the answer.
- **One registration at a time has the phone's part.** The silent push does not say which handle it is for. Who waits for a
  signer is past that, and a signer may take hours.
- **What a stranger wrote is bounded before it counts**: JSON nested deeper than 32 levels is none (`PushJSON`), since each
  level takes stack and a thread in the background has little of it; and a number that is counted with is cut to what a
  date can be (`counted`).
- **Every way out ends a run** (`PushServers.leave`): "Turn off", another way, the account switched off or removed. Before the
  server was asked it is dropped at once, and a signature that still comes is not sent. After that only the answer has the
  token that ends the registration, so the run stays for it, without a page, and does nothing else any more: it signs
  no refused request again and waits for no push.
- **Nothing is asked of a signer but by a tap**: "Turn on", "Turn on again", "Save", "Try again". So a change of what an
  account is told of waits for Save on the server's page, though it counts for the app itself at once.

## What goes on without a signature

A server gives each registration a token that can do everything but read and change its settings, so that no signer is
asked for what is routine. A remote signer would light up another device, at night too. `PushServers+Upkeep.swift` has all
of it in one place and holds no way to sign.

- **What is due is decided by `PushRegistration.upkeep`**, from what the record says and what the store has: the time is
  extended at half of it, each of the account's lists goes when it is newer than the server's, and the chosen people go when
  they are others. The record notes only a hash of these people, as the server does not say whom it has. An answer that
  says nothing for good (a silence, an error of something in between) leaves it due for the next time. A refusal is for
  good only by a word of the protocol that says so, or when the list is too large (413).
- **When**: the app is opened, left, or woken by iOS. Nothing is asked when nothing is due, but for one case: where an
  account chose more people than a server takes, what the server says of itself is read once while the app runs, as it may
  take more by now.
- **The way to this phone is looked after in front alone** (`PushRun.Purpose.mend`), once a day, since it may need the silent
  push. The bridge forgets a handle it does not hear of for 90 days, Apple may name the phone otherwise, and a server may
  change its key. An address is for one key, so the bridge gives out another one then; the old one goes back to it once no
  registration is sent there any more, and not before, or pushes would get lost in between (`PushRecord.unused`). Where the
  address is another one in the end, the server gets it with `PUT /endpoint`, which also revives a registration it gave up
  on. That run is the same machine as for registering, without the steps that ask somebody. It makes room for whatever the
  user taps, and no page shows it.
- **What needs a signature ends there**: `not_found` and `invalid_token` mean that the server has no such registration, or not
  for this phone. The registration stays in the record as `ended`, so that the page can say so. So does one whose server
  would now have to tell the bridge whose phone it is, which its page has to say before.
- **A server's answer counts only by the protocol's own word**, and so does the bridge's. A bare 404 may come from a page in
  between, and would end what works. An error that will pass (429, 500 and above) in the place of its document is no answer
  at all: a server that is being started again would else be none.

## How it ends

Off is off at once. The registration leaves the record, so that the extension shows nothing of it any more, and what is
left is a `PushLeaving`: the registration's id, its token, and the day the server forgets it by itself. It does not say whose
it was. At each launch the app tries again until the server confirmed it or that day is over: 30 days where the server named
none, and never more than a year, or a server could have this phone call for ever. So removing an account waits for
nobody, and nothing of it stays but that.

Confirmed is `204` or `not_found`. `invalid_token` is no end: the server may have given out another token in an answer that
got lost, and go on. A handle is back with `204`, `revoked`, or `auth`, which is the bridge's word for one it does not know.

**The handle goes back to the bridge as soon as no account uses it**, whether the server answers or not: then the bridge
hands nothing on from there, whatever the server still sends. The keys go last.

**"Notify me about this account" ends the registrations too**, where other choices wait for Save. A switch that says off while
notifications go on would be a lie, and telling the server by its settings needs a signature, perhaps of another device. The
price is a signature for turning the server on again. The kinds are different: with all of them off, Save stores an empty
list, and the registration stays.

Waiting for the server before the account's store goes was the other way. It needs a time limit, and after that the same
record; and the token needs nothing of the store.

## What needs a yes of its own

Two things tell a server more than its page says for everything else, so each has a switch there that is off until it is
tapped. The registration keeps which of them the account signed for and the server took (`PushRegistration.agreed`), and
only that decides what is handed over. What the server says it stored is no yes, and not only when it lies: to a second try
after a lost answer it says what the first one asked for, by the protocol. The page then shows the switch as it was
signed for and "Not saved". A yes that is taken back is gone with the tap on Save or "Turn on again", before the server
heard of it: a registration may come back by itself after a try that failed.

- **Messages.** A server sees them closed, and by the protocol it announces each one addressed to the account, so the
  account's own copies too. Before the app gives its own copy to a relay it tells the server its id (`/suppress`,
  `QuietCarrier`), and waits three seconds at most. By that the server learns which copies are the account's own, and when it
  writes, which the switch says. One written on another device rings, which it says too. The app
  cannot keep that back: the extension cannot open messages, since it has no account's key.
- **New posts of chosen people.** The list goes to `PUT /authors` with the token, so a bell in a profile costs no signature.
  Servers that do not offer this, and those nobody allowed it, never see it: the looks go on for them.

## The honest number

"Its relays had 93 of your last 100 notifications." The store knows which relays it saw each event on, so the app can say
it without asking anybody, before a server is turned on too. It counts the relays the server watches now, whether it was
there then or not. Below 20 it says nothing. Zaps are left out, since each would have to be checked again for it.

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
| `names.json` | the app, when it is left | for each registered account: names, whom it muted and until when, and its own name where there are several |
| `told.json` | the app | the events its looks told of, and those that came by push while it was in front |
| `pushed.json` | the extension | the events it showed, and the codes of servers that wait for one |

No message, list of follows, draft or post is in them. The names are of people followed, mixed with those of the last
notifications and not marked, and the user's own names for people are among them.

**Whom the account muted privately is in `names.json`** as readable as the rest. Without it a push would name just those people
on the lock screen. What a remote signer read last counts here, also of an older list (`AlertCheck.muteModel`). And while the
private part cannot be read, as on a phone that is locked when the app is left, the people it named the last time stay:
they are marked in the file for that, so that somebody who was muted for everybody to see and is not any more does not
stay with them. Somebody whose mute is paused here keeps the mark, and counts as muted again when the pause is over.

**There is room for 5,000 muted people of an account**, and with more than three accounts for 15,000 of all of them: a list of
so many is larger than most relays take. What is beyond that is not in the file, and the file says that something is missing
(`isCut`). The muted people who have a name there are the first to be kept, so that a name is never one of a muted person.
Whoever has no name there then may be muted, and may as well be followed, as only 1,000 people have one. So a push from them
says that something came, and no more: no name, no text, no sound, and no word of a mute (`PushCard.Words.unsure`). It is not
noted as shown, so that the next look, which has the whole list, tells of it. While the private part cannot be read after
that, nobody gets a name who had none before.

## Told once

Each side asks the other's log before it makes a sound.

- **The extension** makes no sound for what is in `told.json` or in its own file, and takes away the notification of the same
  event or, for messages, of any message of the account. iOS gives a push an id nobody can choose here, so the new one takes the
  place of the old one and not the other way round.
- **A look** takes what `pushed.json` has into the account's `AlertBook` right before it tells of anything, and is silent about
  it. What a push left open is not in there (`unsure`, above): the look tells of it, and takes away what the push showed.
- **In front** the extension runs all the same and notes the push, but iOS shows nothing. The app then writes the event down as
  hidden. Until it is shown after that, it counts as not told.

## Memory

iOS ends an extension of this sort at some 24 MB. A Release build of the code that opens a push, run on a Mac with the largest
files there can be and the largest push, took 10 MB after sixty pushes in a row, and 8 with one account. Most of that are the
names: ten accounts of 1,000 people each took 17 after three. So all accounts share the room of three (`PushNames.limit`).
Whom they muted is kept as bytes, one key after the other, and looked up as it stands (`PushPeople`): 5,000 take less than
2,000 did as words in a dictionary. Twice as many would be 17 MB with three accounts. What the Keychain and the
notification centre take on a phone comes on top and was not measured. Measure again before more goes into a file, or a
picture into a notification.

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
- **None of it met a real server, bridge or Apple yet**: the protocol's own examples and made-up servers stand in for them.
- A registration is extended only when the app runs. Who neither opens it for the whole time nor is given a look by iOS gets
  the server's "ends soon" first.
- A registration whose answer never came, when its account leaves or is turned off after that, is not known here and cannot be
  ended. With the handle given back nothing of it arrives, and its server forgets it in time.
