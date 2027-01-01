# 0017: Notifications without a server: iOS wakes the app, and it looks itself

Status: accepted (docs/spec.md, "Notifications").
Date: 2026-12-31.

iOS lets an app run for about 30 seconds now and then (`BGAppRefreshTask`), when it sees fit. In that time Astrenza asks
some relays for what names its accounts and shows the news as local notifications. No server is involved and nobody learns
anything new: the relays are the account's own, which the app asks anyway. A push server that sees the relays for the app
is the second way (decision 0020); `AlertCore` holds what both must agree on, and the looks go on beside it.

## One rule for the badge and for what is told

`MentionsFeed.newEntries` gives the entries after the mark the tab keeps. The badge counts them, and `MentionsFeed.news`
picks from them what is told: what the account chose, dated after notifications were turned on, not told before. What a
hashtag's list folds as spam is not told; Mentions shows it, and its badge counts it as before.

What was told is kept with the account's settings (`AlertBook`), 14 days and 500 ids at most. The second below which
nothing is news moves up with what is forgotten, so an id that is not kept any more cannot ring again. It moves to now
with every change of a choice, too: whoever changes one has the app before them.

## A look of its own

`AlertCheck` and `AlertLook` are made like `OutboxSender`: a `Sync` that is never launched, so it runs no discovery, no
Home and no outbox. It does not follow the app's lifecycle either, which would close it at once.

- **Not the session.** A session starts discovery, plans the relays of everybody the account follows, resumes Home and
  fills its gaps. That does not end in 30 seconds, and a cut there costs the next launch more than it gave.
- **What is asked.** One question to three relays: the first two the account reads on, and one of the next six in turn.
  It is the question of the Mentions tab, one page, from ten minutes before the time up to which the app asked that relay
  last. The relays are those of the stored kind 10002; without one nothing is asked.
- **A look leaves no coverage.** The tabs ask a relay for what lies above its coverage and for a fixed stretch below:
  three days for mentions, five for messages. That stretch is measured from the last time the app was open, and catches
  what reached the relay late. Were a look to move the coverage, each would start the stretch anew, and an event that came
  after one look and is dated before the stretch of the next would never be asked for again, by nobody. So every look and
  then the tab ask again for all since the app was open. That costs a page for each relay at most (four for messages), and
  what came late is told, too.
- **Time.** 8 seconds for an account, no new account after 20, and everything ends after 25. The account asked longest
  ago comes first.
- **The signer** is set when the account's key is in this Keychain and can be read now. A remote signer is never asked: it
  would light up somebody's other device at night. A relay that wants to know who is reading is left out then. The
  account's sender, which would have the signer encrypt a message still to be sent, starts after a look only once the app
  is in front (`AppModel.sendInFront`): before, it could send nothing anyway.
- **Whom the private part of the mute list names** only the account's key or its signer can say. What the signer said last
  is kept sealed under the vault's key (`AccountMutes`, decision 0006), so that a look knows it without asking. Both keys
  are out of reach while the phone is locked: the spec says who can come through then.
- **Not in Low Data Mode.** What is in the store already is told all the same.

## New posts of chosen people

The bells are kept on the device (`AlertChoices.people`), 20 for an account: all of them go into one question to each
relay. The posts are news after the app was left (`AlertBook.leftAt`), not after a mark of their own: no tab lists them,
and whoever has the app in front has Home.

A person who is not followed is in no plan, so nobody knows whether the account's own relays have their posts. Whoever
names none of the three relays that are asked anyway is looked for on two of the relays they write to, chosen to reach
most of these people (`AlertBook.relays(beside:reaching:)`). Two connections more is what 8 seconds and the relays'
patience allow.

## Messages

An event of kind 1059 says for whom it is and nothing else. Told of unopened, the account's own copies would ring, and
whoever is muted, and any stranger. So a look asks for messages only while the account's key is in this Keychain and can
be read, opens them (`AlertCheck+Messages`), and tells of what the badge of Messages counts. What could not be opened is
not noted either: the next look has it.

- **One box.** The messages of the account shown are opened by the box its tab holds. Another account gets one for the
  look, closed before anything else of the account starts: two would write over each other's marks.
- **Nothing decrypted leaves the box.** The notification says "New message". Its identifier, its thread and its payload
  have the account's own key and the tab. What was told is kept unsealed, so the book has the id of the wrap, which every
  relay has, with the time of the look: not the message's own id and time.
- **A conversation left open** is not read while the app is away (`MessagesModel.appLeft`), or what comes there would
  never be told of.

## Why there may be two syncs of an account

`AppModel` kept to one: two would send the outbox twice and fight over the coverage of Home. The look
has neither. It writes to the store, which takes each event once, and leaves the coverage as it is.

But an event is new only once: what the look stored, no relay would bring to the lists of the paused session, and Home
would lack a reply until the next launch. So the look hands what it stored to that sync (`Sync.tell(stored:)`), which
tells its timelines as if it had stored it. An account that is not shown has no lists, only perhaps a sender, which stops
for the look (`AppModel.free`) and starts again.

No session starts, and no account is left or removed, while a look runs (`Alerts.lookEnded`). In front of the app it ends
at once.

A look that iOS wants seconds after the app was left waits until the connections of the paused session are closed, which
stay for 15 seconds (`LingeringLifecycle`, `ApplicationLifecycleSource.hasLeft`): two sets of them would be up to twice
60. The wait counts in the look's own time.

## iOS may start the app without a window

So the accounts and the notifications are there once for the process (`AppParts`), and a window, when it comes, takes
them over. Two `LiveAccountBackend`s would open each store twice.

Before the phone is unlocked for the first time after it started, the app cannot read anything. The list of accounts
looks empty then, and the stores nobody seems to want are not deleted when they cannot be read
(`LiveAccountBackend.canReadStores`).

## No number on the icon

The number would have to be right. With looks that iOS allows a few times a day it would be too low most of the time, and
without Mentions being read on this phone it would never go. The tab has it.

## What UIKit is needed for

A tap on a notification is only told to a delegate that stands before the launch ends, which SwiftUI has no place for.
`AppDelegate` is there for that, and for the device token and the silent push of the second way (decision 0020), which iOS
hands to nobody else. It does nothing else.
