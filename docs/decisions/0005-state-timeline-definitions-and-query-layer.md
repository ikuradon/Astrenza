# 0005: Two places for state, timelines as definitions, and the local-first query layer

Status: accepted (owner decisions 2026-12-12: the principles of sections 1 to 9, and the nine questions under
"Owner decisions", each with the recommended answer).
Date: 2026-12-12. Applies to the local-first query layer and to every timeline built after Home. Changes plan
sections 4.5, 5.2, 5.3 and 6 here, and decision 0002 with the code that follows it, as listed under "Changes to other
documents".

## Owner requirement (verbatim)

> HARD requirement: timeline rows change height after async resolve. Owner, with emphasis: in the previous attempt this failed 10+ times. Timeline row heights change after the row is shown, because data resolves later (author profile/name/avatar, NIP-05, custom emoji, images and video, link previews, quoted/referenced notes, reactions/zap counts, mute evaluation). Treat this as a first-class architecture concern, not polish. Required in the plan and proven early: (a) layout policy that reserves space up front where possible (fixed avatar/name line; media boxes sized from NIP-92 imeta dim or a fixed aspect before load; fixed-height link-preview and quote placeholders) and states which parts can still grow; (b) scroll anchoring: when any row above or inside the viewport changes height, the post the user is reading must not move (and reading-position restore must land exactly); also while new posts are inserted at the top and during gap load-more; (c) batching of resolves so heights settle without visible jumping or scroll stutter. (d) A spike milestone BEFORE feature work: a timeline prototype with synthetic delayed resolves (random delays, random height growth, inserts at top) plus an automated check that the anchored post stays within 1pt and scrolling stays smooth. Evaluate SwiftUI (ScrollView/List with scrollPosition anchoring) against UICollectionView with offset compensation in this spike; if SwiftUI cannot pass, that is the justified UIKit exception the owner allowed.

For this record the owner adds: every caller that draws rows keeps line breaks identical before and after data
arrives. Rows size to their content (owner decision 2026-12-14, decision 0002 "Content-sized rows"): a resolve that
changes a row's height is a declared, anchor-compensated height change, never applied during momentum, with the post
being read within 1 pt; a height change no batch declares fails. The link card and a single picture without `imeta
dim` size to their content, and a repost to its stored target; grids and media with `dim` are sized from the event,
and a quote card sizes to the note it draws.

## Context

Home already reads locally first: its first frame comes from the store, the sync machine asks each relay only for what
coverage lacks, and every event reaches the timeline through the verified ingest and the store (decision 0002). That
machinery serves one long-running plan. The next features read other slices of the same data: a profile's posts, a
quoted note by id, a thread's parents and replies, hashtags, search, another user's home, media-only or links-only
views, and mutes over all of them. Built one by one, each would bring its own fetch path, its own notion of what is
loaded and its own row rules, as a pager with its own loaded depth kept per screen does.

An earlier attempt at this app (outside this repository) built a projection layer for fast timeline restore: a
stored, precomputed timeline kept next to the events. Every change to the events had to be applied twice, once to the
events and once to the projection: a deletion, a late event sorting into the middle, a follow change, a mute. Each
case the projection missed showed wrong rows after a restore, and the two could not be told apart after the fact
because both were written as truth. This record forbids that shape.

## Decisions

### 1. State lives in exactly two places

**(a) The store is the single source of truth.** One GRDB database per account (`Schema.swift`). What it holds, or
will hold:

| Truth | Where |
| --- | --- |
| Events (raw JSON and the columns read by queries); the newest replaceable or addressable version only | `event` |
| Which relay sent an event (a routing hint, not proof) | `event_seen` |
| What each relay answered: the filter shapes sent and the completed ranges | `filter_shape`, `coverage` |
| Reading position (anchor) and read marker per timeline | `timeline_anchor`, `read_marker` |
| Settings | `account_settings` (named JSON blobs; `sync` and `mutes` today) |
| Relay limits learned from refusals (disposable: losing them only means learning again) | `learned_limit` |
| When a replaceable kind of an author was last checked on a relay (disposable, like `learned_limit`) | a new table, added with the query layer (a schema change) |
| Direct messages | the wraps and older messages in `event` (kinds 1059 and 4); decrypted: `message`, on their way: `message_outgoing`, unread marks and drafts: `account_settings`, name `messages`, all three sealed (decision 0006) |
| Mutes | kind 10000 events in `event` (NIP-51); those made on this device: `account_settings`, name `mutes` (owner decision 1) |
| An author's relays found through their NIP-05 address (route source `nip05`), which no stored event holds | not stored on `main` (the discovery result in memory); see "How today's code maps", 3 |
| Events the user signed and has not yet sent (plan 5.4, with signing) | stored as pending events |
| AUTH answers remembered per relay and account (R13, with signing) | the account's settings |

Outside the per-account store, by necessity: secrets (private keys, signer secrets) live in the Keychain, because the
store is not encrypted and is not the place for credentials; app-wide state (the account registry and, later, the one
tab order for the whole app) has no per-account store to live in (owner decision 3).

**Adding and removing an account.** The list of accounts, in the order of adding, is in the user defaults. A store's file
is made only for an account on that list or one the entry screen looks up. Removing deletes the Keychain key first (when
the Keychain refuses, nothing is deleted), then takes the account off the list, then closes the database and deletes its
files. The list decides: files of an account not on it are deleted at the next launch, and whoever still holds the
closed store gets errors, so a late read brings no file back.

**(b) Per-screen windows.** A window is everything one screen shows and remembers while it lives: the rows built from
the store by a timeline definition (section 3), their measured heights, and the screen's own state: changes waiting
under R11 or the hold, the unread pill, rows dimmed by a mute made while they were shown, a search result id list
(section 4), a profile's open tab. All of it is lost when the window is dropped, and nothing in it is truth. Building
a window again from the store and the current anchor gives the rows the store holds for that definition now; the
screen's own state starts empty.

A window is rebuilt only where decision 0002 and the owner already allow it: a relaunch (from the saved anchor), an
account switch, a restart of the home sync with new settings, and for Home a follows change while Home is off screen
or at the next pull (owner decision 2026-12-12: a follows change found while Home is shown waits until Home leaves the
screen or the next pull). A rebuild while the app runs reads the list's current anchor just before it, not the last
saved one. A pull to refresh otherwise applies the waiting changes in place (R11 inserts and removals, the collapse
of rows dimmed by a mute) and is not a rebuild. Switching tabs keeps each tab's window (decision 0002, "Switching
tabs"), except that leaving Home takes a waiting follows change. A pushed screen that is closed drops its window, and
opening it again builds a new one. So a rebuild never moves a post the user is reading.

The rules that say when shown rows may change (decisions 0001 and 0002) are unchanged by this record.

**No third source of truth.** Indexes and caches added for speed are derivations: each can be deleted at any time and
rebuilt from the store, is never written back as truth, and never decides anything the store would decide differently.
Today's derivations: `event_tag` and `deletion_target` (from the events), the sync machine's `CoverageSnapshot` (from
`coverage`), the list's `RowHeightCache` (from measuring). Decrypted content (private mute items, DM plaintext) is a
derivation too: it is rebuilt by decrypting the stored event again.

**Network caches are not state.** Picture bytes (`ImageCache`), the checks of NIP-05 addresses and link previews
(`ResolverMemory`), the link pages, picture sizes and checks of addresses an account keeps for its next lists and
launches (`HomeLinkMemory`, a file in the caches directory) and NIP-11 documents (`RelayPages`, a file there too, and
each pool's `RelayPool.information`) hold what was fetched from outside Nostr events. They can be dropped at any time and only change what a reserved box draws (a link
page and a picture's size also the layout of the card or the box, which the timeline keeps for its life once applied, a
declared height change; or, for NIP-11, a hint the relay limits also learn from refusals); they never decide which posts
a timeline holds or which relays are read. A network fact that does decide something (an author's NIP-05 relays, which
feed routes) is written to the store. Whether this category is accepted (owner decision 2).

**Why this prevents the projection failure.** Nothing besides the store records which posts a timeline holds or in
which order. A deletion, a late event, a follow change or a mute is written once, to the store, and the next
materialization sees it, because there is no second copy to update. Restore keeps only the anchor and the read marker
(section 6), which name a post, an offset and a time, never a list of posts.

### 2. Layers, one line each

| Layer | Responsibility |
| --- | --- |
| Store | Holds the truth; events come only through the verified ingest, and each batch of inserted events is announced |
| Fetch: sync machine | Keeps the relays of live definitions live (Home today) and fills their coverage gaps, writing only to the store |
| Fetch: query layer | `query(filters, policy)`: the local result at once, relays fill only what coverage lacks, writing only to the store |
| Timeline definition | A value naming what a timeline shows and in which order |
| Materializer | Reads the store by a definition, applies its predicate and the mutes, and produces the window's rows |
| List container (UIKit) | Lays out the rows: reserved heights, anchoring, R6, R11 and the hold (decisions 0001 and 0002) |

The fetch layer never feeds events to the UI. The UI learns of new events only from the store's announcement of the
events it inserted, and only through a materializer; what the fetch layer reports besides (gap ranges, relay states,
the end of a query) is status, never events. Resolvers (decision 0002, "Resolvers") are not a layer of their own:
quoted notes and repost targets are read by id into the store beside the query layer, on its sessions; the kind 0
lookups for rows stay on `ProfileLookups` (open sessions only) until the query layer pull request decides whether to
move them; HTTP results are network caches that fill reserved boxes.

**Requirements for the query layer.** This record fixes the principles. The query layer pull request designs the
details, meets the requirements below, and records its rules in decision 0002:

- `query(filters, policy)` returns a stream: the local result first (what the store holds, at once), then each batch
  the store writes that matches the filters, then an end state: complete, or partial with its reasons (no relay,
  relays failed, deadline, mobile data mode, local only). Identical running queries share one fetch; cancelling the
  last subscriber cancels its requests.
- **What is fetched is more than what is shown.** A definition names the kinds its rows show; the fetch asks for what
  those rows need with them: the deletions of the same authors (kind 5, as Home fetches `[1, 5, 6]` today,
  `SyncConfig.kinds`) or, for results by other authors such as a hashtag, deletions by `#e`; the authors' kind 0;
  repost and quote targets by id. Coverage records the shape actually fetched, so Home's coverage keeps its kinds.
  Predicates (section 3) read a repost's stored target, never the kind 6 event's own content (a post in there counts
  once it was checked and stored; decision 0002).
- **Relay choice.** A pure planner in `SyncCore` decides per filter: authors are read from their write relays (the
  outbox routes); ids from the relay hints of `e` and `q` tags and `nevent`, the relays the store saw the referencing
  event on, the author's write relays, the account's read relays, then the bootstrap relays (R10, links without
  hints). Every hint comes from an untrusted event: it passes the relay URL and public-host rules and is never an
  index relay. In "own relays" mode (R8, R9) the query layer follows the mode too: it reads only the account's read
  relays, and what is not there stays "not found" (owner decision 9). In mobile data mode it keeps the mode's smaller
  budget. What the write relays of its authors lack can be asked for a second time, from the account's own read relays
  (`QuerySpec.asksOwnRelays`, for sets of emoji): the planner picks those too, and nobody in "own relays" mode.
  **The account's own lists** are replaced as a whole and can be newest on any one of its relays, where another app
  wrote them. Three relays that all hold an old version make that the app's, and a mute, a set of emoji or a person
  added elsewhere is missing for good. `QuerySpec.ownLists` therefore asks every relay the account writes to or reads
  from, in both modes: one question for all kinds, once per relay (`QueryPlanner.ownListRelays`; decision 0002, "Query
  layer"). The store keeps the newest version, so nobody compares, and nobody waits for the last relay: each batch is
  there when it is stored. Not chosen: asking more relays only where the first ones disagree, because three relays that
  agree on an old version look the same as three that are right. Replaceable kinds (kind 0, 3, 10002, 10000) are
  refreshed when their last check on that relay is older than a freshness rule, never in mobile data mode. A lookup of
  one replaceable event returns fewer events than its limit, so it never completes a coverage range; its check time is a
  record of its own (section 1), not coverage.
- **Route resolution is one step for every author set.** `keys` routes each key by the outbox rules (decision 0002)
  from its stored relay lists. `follows(of: p)` first needs p's kind 3 and its follows' relay lists (kind 10002, the
  kind 3 relay map): what the store lacks is fetched as a bounded query the way discovery fetches the account's today
  (p's lists from p's write relays or the index relays; the follows' lists from the index relays, then the bootstrap
  relays), and the routes are computed with the same pure route rules. Index relays serve these lookups only, never
  posts. Asking the index relays for another user's follows is a use beyond R10 (today: discovery for the account
  only); it is limited to one bounded batch per opened screen, and the NIP-05 route step does not run for another
  user's follows (they fall back to the bootstrap relays). Another user's routes are computed per screen and not
  stored beyond the relay lists themselves.
- **Priority.** The query layer runs within the account's socket cap after the home plan, on its own sessions or on
  open ones; on a relay whose only slot the live stream holds, it waits for the stream to yield the slot, as
  background discovery does.
- **Coverage, the sharp point.** A wrong "covered" claim hides events silently, and no later read finds them. Every
  claim goes through one recorder shared with the sync machine and keeps 0002's rules: only after EOSE and a stored
  batch, never after CLOSED or a timeout, never from fewer events than the limit (only a NIP-67 `finish` hint or two
  empty pages complete a range), a cut range records at most its top, and retention stays serialized with every pager:
  today's retention slot waits only for the sync machine's own ranges (`SyncMachine.swift`, `startRetentionIfIdle`),
  so it must also wait for the query layer's, or a query could claim a range over events retention just evicted.
  `CoverageSnapshot.covers` judges author shapes with the home kinds only (`Coverage.swift`); the layer extends it to
  other kinds and to tag shapes (ids need no coverage: an event is stored or not). The query layer's tests keep a
  mutant for each forbidden claim (no EOSE, CLOSED, timeout, failed store write, evicted events, cut range, fewer
  events than the limit, a relay's `max_limit` below the request), and its review has coverage as a named focus.
- **The Search tab records nothing.** Its NIP-50 requests (section 4) record no filter shape and no coverage: each is
  one page in the relay's own order, which covers no stretch of time. A mutant that records a search's shape must fail.
  A timeline of a search records under a shape of its own (section 4).

### 3. A timeline is a definition

A definition is a plain value: a **source**, a **predicate**, an **order** and how it **updates**.

```swift
struct TimelineDefinition: Hashable, Sendable, Codable {
  var source: TimelineSource
  var predicate: Predicate  // .all when the source says everything
  var order: TimelineOrder  // .newestFirst, or .thread(focused:): parents above it, oldest first; replies below
  var updates: Updates      // .live: newer posts insert at the top; .bounded: pages only, a newer post waits (R11)
}

struct TimelineSource: Hashable, Sendable, Codable {
  var filters: [SourceFilter]  // a union, as in one REQ
  var fetch: Fetch             // .relays: filled by the sync machine (live) or the query layer (bounded); .localOnly
}

/// A NIP-01 filter without since, until and limit (those belong to a window read or a page).
struct SourceFilter: Hashable, Sendable, Codable {
  var ids: EventSet?
  var authors: AuthorSet?
  var kinds: [Int]
  var tags: [TagName: TagValues]  // values, or .rootOf(focused) for a thread's replies
}

enum AuthorSet: Hashable, Sendable, Codable {
  case keys([PublicKey])
  case follows(of: PublicKey)  // the stored kind 3 of that key
}

enum EventSet: Hashable, Sendable, Codable {
  case ids([EventID])
  case threadOf(EventID)  // the focused post, then its root and parents read from its NIP-10 tags
}

indirect enum Predicate: Hashable, Sendable, Codable {
  case all
  case and([Predicate]), or([Predicate]), not(Predicate)
  case kinds(Set<Int>), authorIn(AuthorSet), hashtag(String), thread(root: EventID)
  case textContains(String), regex(String)
  case hasMedia, hasLink, hasQuote, isReply
  case language(Set<String>), spamScore(below: Double)
}
```

The names are illustrative; the shape is the decision.

- **The source narrows the set and is what relays are asked for,** with the companions of section 2. A `localOnly`
  source reads the store and asks no relay (a local search is a `localOnly` definition with `textContains`).
- **The predicate is evaluated locally.** The materializer compiles what the store's indexes can serve (kinds,
  authors, single-letter tags, time) into the SQL of the window read (`FilterSQL`), and evaluates the rest in memory
  over the rows the source narrowed. A window read has a scan budget: when the in-memory part rejects so many rows that
  the budget runs out before the window is full, the window ends with a row that reads further in the store.
- **Gaps.** Home keeps decision 0002's gap rows: per author, from coverage, anywhere in the list, with stored posts
  below them. A row once shown is never removed because coverage turned out shorter. How a bounded list (a profile, a
  hashtag) shows its stored posts before its first page has answered is owner decision 7, the local-first form: the
  stored matches show at once, and a range that a later page proves missing gets a gap row in the list at that point,
  placed like any late insert (R11). A thread shows what the store holds of it at once; its parents and replies arrive
  as inserts under decision 0002's thread rule, with no coverage gap rows. The scan-budget row and the gap row are
  different rows with the same fixed height. A `localOnly` window has no coverage gaps.
- **References resolve when a window is built.** `follows(of:)` reads the stored kind 3, and `threadOf(focused)` and
  `rootOf(focused)` read the stored focused post's NIP-10 tags (the focused post is fetched by id first when it is
  not stored), when the window is built; `.thread(focused:)` orders the parent chain above the focused post and its
  replies below it. Which replies a thread shows (direct replies only, or the branches below them) is decided with
  the thread screen. So the same value with another key is another user's home. A newer kind 3
  does not change a shown window: it applies at the next rebuild the rules allow (section 1).
- **Live or bounded is the definition's `updates` field.** A live definition gets a live subscription from the sync
  machine (Home today; mentions later); a bounded one is filled by query pages, and newer events reach it through the
  store's announcements.
- **The anchor and the read marker are kept per definition** whose screen saves a reading position, under a stable
  key derived from the definition's canonical encoding; Home keeps its key `home`. Whether a screen saves its position
  is the screen's choice: Home does, a profile does not (decision 0002).
- **No per-timeline-type code paths.** Where timelines behave differently, the difference is a field of the definition
  (`order`, `updates`) or a property of the screen that hosts the window (a header above the rows, an unread badge on
  the tab), never a check of which timeline it is.

| Timeline | Source | Predicate | Order, updates |
| --- | --- | --- | --- |
| Home | `authors: follows(of: account), kinds: [1, 6]`, relays (sync machine) | `.all` | newest first, live |
| Profile, posts | `authors: keys([p]), kinds: [1, 6]`, relays (query layer) | `.not(.isReply)` | newest first, bounded |
| Profile, posts and replies | the same | `.all` | newest first, bounded |
| Another user's home | `authors: follows(of: p), kinds: [1, 6]`, relays (query layer, with route resolution) | `.all` | newest first, bounded |
| Hashtag | `kinds: [1], tags: [t: [tag]]`, relays (query layer) | `.all` | newest first, bounded |
| Thread | `ids: threadOf(focused)` and `kinds: [1], tags: [e: rootOf(focused)]`, relays (query layer) | `.all` | `.thread(focused:)`, bounded |
| Home, media only / links only / reposts only | Home's source | `.hasMedia` / `.hasLink` / `.kinds([6])` | as Home |

**Mutes are applied at read time.** The account's mutes compile to one value, `MuteRules` (people, words, hashtags,
regular expressions, conversations), which says of stored events which are muted. The definitions above have no
predicates in code yet, so it stands beside them. `MuteModel` compiles it from the device's items and the account's
kind 10000 list, whose private items are decrypted into memory only, when either changes, at launch and at a pull to
refresh. Every window build leaves out what the rules mute, and asks them about each event a row draws inside it (a
repost target, a quote, a parent): a muted quote's card says "Muted". For a repost, the rules read the tags and the
stored target, not the kind 6 event's content. In a thread and on a muted author's profile, which the user opened by name, muted posts show as fixed-height collapsed rows ("muted", tap to show; a
declared, user-started height change); everywhere else they are left out (owner decision 8). A mute never rewrites or
deletes stored events, so unmuting needs no refetch, and a mute verdict is never stored. A mute change does not rebuild
a shown window: the rows it affects dim at once at the same size (window state) and collapse on the next pull to refresh
or relaunch, as plan section 4.5 decides. A timed mute that expires changes nothing on screen until then either. A mute,
an expired timed mute and a kind 3 change seen in another window apply only at a pull to refresh or a relaunch, never on
leaving a screen (owner decision 5).

**Unread counts keep decision 0002's single count.** The unread pill counts the posts newer
than the read marker that the window shows or holds; deleted posts are not
counted (the materializer applies deletions, the store does not), and muted posts the window read are not counted
(dimmed rows stop counting when the mute is made). A count read from the store alone leaves out muted people only; from
the unread range's the other muted posts the window read are taken off. When
the window was cut above the anchor (section 6), the posts between its two
pages count too, read from the store: a capped count of the span's posts newer than the marker, read again after every
change to the span or move of the marker across it, never incremented. Passing the scan row reads none of them: when
the marker moves across the span they become the unread range beside the marker (decision 0002, "Unread badge"), read
one by one as each is the reading position and counted with one capped store count wherever the window has them. The
pill shows the exact number up to 999, then "999+".

### 4. Search is the one exception

The results of the Search tab are not a definition: their order is the relay's ranking, which no `TimelineOrder` and no
local predicate reproduces. The screen holds only the ordered list of result ids, in its window, for as long as it
lives, and its requests record no coverage (section 2). The events themselves go through the verified ingest into the
store like every other event, and the rows are drawn from the store. The id list is never stored.

**A search as a timeline.** Some relays that search answer newest first and go on sending what is new, and there a
search pages, resumes and has gaps as any filter does. It is a definition, `newestFirst`, of the user's own timelines.
One thing is missing: whether an event answers a search only the relay can tell, and `Filter.matches` stays false for
one. So the store keeps which events a relay found for it.

- **The key** is `TimelineSearch`, the account and the filter's shape with the words byte for byte, and the relay.
  `search` holds the searches the user's timelines have, `search_found` the events noted for each: a reference to the
  event, not a copy, and no order. A note is written in the transaction that stores the event, also when the event was
  stored before by another way. This is what relays said, like `event_seen`; the timeline is read from `event` through
  it.
- **`FilterShape` has the words**, so coverage, gaps and resume of a search are its own. Neither does the filter without
  the words imply it, nor the other way round, and coverage is by relay as always. It is claimed only while the search
  is in `search`: what was not noted would be skipped for good otherwise.
- **The notes go** with the event (clean-up by age, a deletion), and with the last timeline that has the search, its
  coverage with them. That is decided from all the timelines the account keeps, at every change to them.
- **The order is judged by the answers** (`SyncMachine.isNewestFirst`), since no NIP says how a relay sorts. An answer
  that is not newest first claims nothing, and the relay is left out with the reason until the next pull, return or
  start. Lifting degradations does not ask it again: that happens at each failed connection while the timeline's other
  relays are down.
- **CLOSED after EOSE is no refusal.** A relay may answer and end the request. The machine takes that for "sends no new
  posts by itself" and asks again after a minute, doubled up to an hour. CLOSED before EOSE sets the relay aside with
  its words, but for `rate-limited`, which passes. Neither teaches the relay's limits, which would hold for the other
  requests too. The time since such a relay last answered is no gap, also while it is asked again: only an answer says
  that something is missing. When it closes the connection as well, no stream is queued to bring that back before the
  next look, and the close does not count towards degrading it.
- **The words go nowhere else.** Such a timeline has the relays it names and no write relays of people, and no words go
  to a relay before its NIP-11 document says that it searches or turned out unreadable. A try without a network path does
  not count, and each start of the timeline tries again, as often as the document is asked for at all: one that cannot
  be read is asked for once a day (decision 0002). A document read later that names no searches ends it: the relay
  is left out, and its notes and coverage for the search go, since it may have sent whatever it has.

### 5. Derived per-event attributes

`hasMedia`, `hasLink` and `hasQuote` come from the shared content parser (today `HomeText` in `HomePost.swift`);
language from the on-device recognizer (Apple's NaturalLanguage, so in a shell, not in a pure core); a spam score from
an on-device model, later. They are computed when a predicate needs them. If computing them per read is too slow,
they are stored keyed by event id plus the deriver's name and version (for example a table
`event_attribute(event_id, deriver, version, value)`), recomputed when the version changes, and droppable at any time.
They are derivations (section 1), never truth: no rule reads a stored attribute in place of the event it came from.

### 6. Restore is an anchor plus a window read around it

Restore stores the anchor (event id and offset, `timeline_anchor`) and the read state (the read marker, event id and
time, and the unread range's two ends, `read_marker` rows written in one transaction), and builds the window again
through indexed store reads around the anchor, in one call off the main actor, each read its own read transaction: the
posts at and below the anchor (newest first from the anchor down, 100, the anchor included) and the posts above it
(oldest first from the anchor up, 500). When the read above is cut, the window also holds the newest page (100), and the
stored posts strictly between the two pages are counted after the pages: the span's total, and of it the posts newer
than the read marker. A total of 0 (the pages touch or overlap) makes one stretch. No read has a time floor. When the
saved post is gone, the read marker's place is read around; a rebuild while a fallback holds reads around the post the
list shows. No snapshot read is added (below).

Between the newest page and the anchor's posts the window shows one **scan row**: the span's posts are stored and
covered, so it is not a sync gap. It has the gap row's fixed height, says "Show N more posts" (N the span's total,
"999+" past 999) and loads on a tap only, 100 posts per tap, from the end the row's place names (decision 0002,
"Gap load", "Which end": the half-screen rule): from the newer end, the posts below the newest page, which land above
the row; from the older end, the posts above the anchor's posts, which land between the row and its lower neighbour.
Each page is cut at the span's far edge (a page has no upper bound), and the counts are read again after it, in the
same call. When the row itself is the R6 anchor, an older end keeps the row's lower neighbour in place and a newer
end the row above it (decision 0002, "Gap load", "Anchoring"). Live top inserts still land at the top, and Jump to
newest still goes there. If a read is too slow, the fix is an index (a derivation), never a stored projection.

**The window's shape.** The window is a top stretch, then, when the read above was cut, a span and a lower stretch,
then the tail below the lowest stretch (`HomeWindowShape`). There is never more than one span. The top stretch's
upper edge is live (the newest post ever accepted, deletions lingering until their removal applied); every edge that
faces an unloaded part is a read cursor: the last post a read returned there, whether the materializer accepted it or
not, so a page of posts their authors deleted still moves the cursor. The tail is unloaded when the read at and below
the anchor reached its limit, else exhausted. A stored post is classified against this shape: inside the span (between
its read cursors, tested first, so a top stretch whose posts were all deleted changes nothing), no row, and the span's
counts are read again; newer than the top edge, a top insert; inside a stretch, a late insert (R11);
older than the lowest stretch, appended while the tail is exhausted, else no row (the tail becomes unloaded). One
between the oldest post accepted and the lowest read cursor (the posts read last were deleted or muted) is appended
either way: the next read starts below the cursor and would never return it. A
deletion of a post the window does not hold, with a span, reads the counts again too.

**Reads while the sync stores.** The window's reads are separate transactions while the sync keeps storing, and no
single-snapshot read is added: every batch stored after the run subscribed reaches the source after the window
applied, and is placed against it by the classification above, so a post stored between a page and the counts is
either counted in the span and classified into it (a recount gives the same number), or in a stretch (a late insert),
or above the top (a top insert); none is in a row and a count at once, and none in neither. What would break this is
an incremental count, so every change to the span reads its counts again, capped; and a count read asked before a
change to the span is dropped when it answers (the change asked again), since it may not count what the change
stored: a count of 0 read before a post was stored in the span would merge the stretches over it.

**Arrivals while a read is out.** While a read of the span runs, posts classified into the span are parked by id with
their batch's context. When the read applies, each parked post inside the range the read covered and not in its result
joins the load; the others are dropped (the store keeps them, and the counts include them). A failed read drops them
all. The window's first read needs no parking.

**The bound.** A trim of the window keeps the newest posts and the reader's neighbourhood, cut at the unloaded parts,
so the shape keeps at most one span (`HomeWindowTrim`): it keeps the newest 100 rows and 500 above and below the reader
inside the reader's stretch, widened to the rows on screen and those with waiting or held work, and waits when no
shape with one span keeps them all. The trim is not wired to the list yet.

**The store reads of a window.** `EventStore` has two reads for it, and both stores (GRDB and in memory) give the
same answers (`StoreConformance`, and a seeded comparison of the two):

- `timelinePage(matching:from:direction:inclusive:limit:)` reads one page from a place in the order (keyset paging):
  below a cursor (`created_at`, id) newest first, or above it oldest first, the cursor's own post included or not.
  Ties on `created_at` page by the id's bytes, so pages that end inside one second lose and repeat no post (700 posts
  in one second are checked). The GRDB store reads the time index (`event_by_time`) with a plain bound on
  `created_at` beside the keyset condition: older `created_at <= ? AND (created_at < ? OR id > ?)`, newer
  `created_at >= ? AND (created_at > ? OR id < ?)` in the reverse order `created_at ASC, id DESC`. The plain bound
  makes SQLite seek the index at the cursor (the keyset condition alone makes it scan), and the reverse order is the
  index's own read backwards, so no page sorts; plan tests pin both. A page lists posts their author deleted, so a
  cursor moved by what a page returned moves past them.
- `timelineCount(matching:between:newerThan:unreadRange:cap:)` counts the stored posts strictly between two places,
  leaving out those their own author deleted (a deletion by anyone else keeps them, as the materializer applies
  deletions), and, when given, only those newer than the read marker or inside the unread range. The GRDB store counts
  on the author index (`event_by_author`) as `SELECT COUNT(*) FROM (... LIMIT cap)`, which stops at `cap` counted
  posts; on the time index a count walks every newer post of other authors. A plan test pins the index, also under
  the statistics `ANALYZE` would collect.

The read marker and the unread range (the posts between two places that the reader has not been shown) are saved
together in one write, the range's two ends as two more `read_marker` rows named after the timeline, and removed in the
same write when the range ends (`ReadStateStore`); no schema change. Mutes are not part of these reads: they are
predicates applied when the window is built (section 3).

### 7. Query language later, not now

A future advanced query language in the style of "from <sources> where <predicate>" (as in KQ, the query language of
the Krile client) is only syntax over a definition: `from` maps to the source's filters, `where` to the predicate
tree. The definition is a plain value with a closed predicate tree and a union of filters, so the language needs no
redesign of it. The language is not built now.

### 8. Guard rails against over-separation

- Adding a timeline type means writing one definition (and, if a predicate is new, one predicate case with its
  evaluation and tests). It never means a new source class, materializer, fetch path or store table.
- The places that hold state never grow beyond the two of section 1.
- Every layer keeps the one-line responsibility of section 2. A layer whose description needs "and also" is split or
  merged back.

### 9. TL-1 for every caller that draws rows

The query layer only delivers data. Its pushes come in the store writer's batches. Every caller that draws rows keeps
the rules of decisions 0001 and 0002: the first frame is the local result; network additions go through the
materializer and the container (late inserts under R11, declared height changes, the hold); line breaks are
identical before and after data arrives, and so is row height except for a layout change the timeline declares
(decision 0002, "Content-sized rows"). In particular:

- a quote, repost target or parent still missing fills a reserved placeholder, and its "not found" and "muted" states
  have the loading state's height; a query ending never resizes a row;
- rows dimmed by a mute keep their height until a rebuild the rules allow removes them;
- thread parents that arrive load above the focused post while it stays put (decision 0002);
- search results that arrive later append below the shown rows, never between them;
- a header above the rows (a profile's) has fixed boxes, and a change of its height is declared and compensated.

## How today's code maps

Read on `main`, which includes the profile screen (the "Profiles" entry of 0002) and the launch snapshot (the
`discovery` blob and its entry of 0002).

**Already fits:**

- Every network event is verified, then stored, then announced (`IngestPipeline.swift`, `StoreWriter.store` in
  `SyncEnvironment.swift`). The announcement carries the inserted events themselves, yielded only after the insert
  committed and only those inserted (not duplicates or superseded versions); that is the store's write, not a second
  path, and stays.
- No timeline is stored: only the anchor and the read marker per timeline (`HomeReadingPosition.swift`).
- `HomeMaterializer` and `HomeTimelineSource` already build Home's rows from store reads plus announced batches; the
  profile screen reuses them for one author. They are the seed of the materializer, which also applies the mutes.
- Kind 0 lookups (`ProfileLookups`) write to the store only. The coverage tables already take any filter shape, so
  the query layer needs no schema change for coverage.
- Muted events stay in the store and the materializer applies the verdict (decision 0002, "Store").

**Must move** (where each goes):

1. **Home's membership is spread out.** The authors come from `Sync.homeAuthors()` (the discovery result's follows
   and the account, not the stored kind 3), the shown kinds `[1, 6]` are written in `HomeStoreReads` and in
   `HomeMaterializer` (`kind == 1 || kind == 6`), the fetched kinds `[1, 5, 6]` in `SyncConfig.kinds`. They become
   Home's definition, with the fetch companions of section 2, which the materializer and the sync machine both read.
2. **The profile screen differs by its `updates` and its screen.** `HomeTimelineSource` checks no timeline type.
   It takes the definition's `updates` (`TimelineUpdates`: Home `.live`, a profile `.bounded`), which
   decides the newer post's insert rule (a top insert, or a late insert under R11), the end row (it asks for the next
   older page, an older page names it as the row it fills, the row cap caps it) and whether the gap rows on screen are
   told to the backfill. The screen's properties decide the rest: whether it counts unread posts
   (`TimelineScreen.countsUnread`) and the header above the rows. Only a bounded list has a header, since a live
   list's newer posts would land between two shown rows. The profile's posts are a query with coverage
   (`ProfileTimelineModel`, `ProfileCoverage`), so a reopened profile asks each relay from the top of what its
   coverage lacks, and once anything is covered it shows stored posts only from the second below the lowest covered
   point.
3. **The launch snapshot holds derivable data.** The launch snapshot stores the result of the last complete discovery
   (follows, own read relays, routes) in the `discovery` settings blob, and a background run cut short is neither used
   nor saved, because a list it did not reach would read as absent. Follows, own read relays and the routes from kind
   10002 and kind 3 can be computed from the stored events; only the routes found through NIP-05 (relays from HTTP
   documents, `Sync+Discovery.swift`, NIP-05 lookups) cannot. The owner's direction (2026-12-12) is to compute routes
   from the stored lists and keep only the NIP-05 results in the snapshot. To keep the cut-short rule, the snapshot also
   keeps the time of the last complete discovery and the authors whose lists it reached. An author with a stored relay
   list uses it; an author with none stored and outside that set counts as not yet known (bootstrap route until a
   complete run reaches it), never as having no list. Owner decision 6. Home's follows then come from the stored kind 3
   (item 1).
4. **The checks of NIP-05 addresses only draw**, so they stay network caches (owner decision 2), like link pages and
   picture sizes, which size rows too. The account keeps all three in a file beside the picture cache, outside the store
   (0002, "Link previews" and "NIP-05 address").
5. **Quotes and repost targets are read by id** (decision 0002, "Resolvers", by-id reads). A card whose note is not
   stored asks for it by id with the relay hints of the events that reference it, beside the query layer on sessions
   within the socket cap, and the note reaches the card from the store; a read by id records no coverage. Still read
   from the store only: `a`-tag references, a reply's parents (the thread definition) and the event a kind 6 embeds.
6. **Restore reads down to the saved post with a cap** (done: Home reads the window of section 6). `HomeStoreReads.firstPage(_:authors:through:)` reads the posts
   at or newer than the saved one's second newest first, at most 500 (decision 0002, "Reading position": "every post
   down to the saved one ... at most the 500-row cap"). By reading the code, with 500 or more posts sorting ahead of
   the saved one the read stops before it, and `HomeRestore.anchor(in:)` finds no shown post older than it and lands
   on the oldest post shown, newer than the saved one: the reader lands at the bottom of the newest 500. Section 6's
   window read replaces it; the pull request that changes it adds a test that fails on today's read.
7. **The account registry is outside the store.** The current and confirmed accounts are in `UserDefaults`
   (`LiveAccountBackend.swift`). Owner decision 3.

## Changes to other documents

The plan and the list of decisions in `AGENTS.md` change in this pull request. Decision 0002 and the pitfalls in
`AGENTS.md` record how the code works, so each item below for them changes in the pull request that changes that code
(the query layer, the restore window, the launch snapshot follow-up).

- Plan section 4.5 (the "Mute evaluation" row) and section 6: the mute predicate is applied when a window is built
  and to what a row draws; a verdict computed at ingest (for notifications) is never stored; a timed mute's expiry
  waits, like a new mute's collapse, for the next pull to refresh or relaunch; local-only mute items are an account
  settings entry; muted posts in a thread and on a muted author's profile are collapsed rows (owner decisions 1, 8).
- Plan section 5.2: "one long-lived live subscription per timeline" becomes: Home (and later the mentions and
  notifications feeds) keeps a live subscription; a bounded definition is filled by query pages, and newer events
  reach it through the store's announcements.
- Plan section 5.3: "per-account tables for timelines" becomes "no timeline tables: only anchors and read markers";
  the DM plaintext cache is a derivation keyed by event id (rebuilt by decrypting again).
- Decision 0002:
  - "Reading position and unread badge": section 6's window around the anchor, and the span's counts of a cut window
    (done);
  - "Sync, coverage and gaps": the shared coverage recorder and the retention rule of section 2;
  - "Home kinds": the fetch companions;
  - "Resolvers": kind 0 lookups for rows stay on open sessions, but by-id reads of quotes and repost targets run
    beside the query layer, on its sessions (opened within the socket cap, owner decision 4), outside its
    pagers and with no coverage, and never make a live stream yield its slot;
  - "Profiles": the profile's pages move onto the query layer and write coverage (the profile entry says nothing is
    written to coverage);
  - the launch snapshot entry: routes computed from the stored lists, the snapshot keeping the NIP-05 routes, the last
    complete discovery's time and the authors it reached (owner decision 6);
  - "Gap load": the store-read row of section 6 loads the end its place names, and keeps the post below it when it is
    the anchor and loads its older end (done);
  - "Outbox, relays and modes" (R10): the index relays may also answer the bounded follow-list lookups of another
    user's home (section 2), and "own relays" mode also limits the query layer (owner decision 9);
  - the query layer pull request records its own rules there (section 2).
- `AGENTS.md`, "Pitfalls": the gap-load bullet names the store-read row's opposite anchoring (done).
- `AGENTS.md`: this record in the decisions list.

## Owner decisions (2026-12-12)

The owner chose the recommended answer to each question; the alternatives are kept for the record.

1. **Local-only mute items** (regex, timed mutes; plan section 6, D11 device-local in v1) have no NIP-51 form, so
   they cannot be kind 10000 events. Decided: store them in the store as an account settings entry, next to
   the kind 10000 event, and compile both into the one mute predicate. Alternatives: an unsigned local event of kind
   10000's shape (mixes unsigned data into the event table), or private NIP-51 items with non-standard tags (D11 said
   no for v1).
2. **Network caches as a category** (pictures, the checks of NIP-05 addresses, link previews, NIP-11 documents).
   Decided: accept them as caches outside the two places, allowed only to change what a reserved box draws;
   anything that decides what a timeline holds or which relays are read goes into the store. Alternative: persist
   the checks and link previews in the store too, at some database size.
3. **The account registry.** Decided: keep it in `UserDefaults` until multiple accounts (M4), then move it into
   a small app-level database, which the store rule then covers. Alternative: move it now.
4. **Relay hints from other people's notes.** Fetching a quoted note from the relay its hint names connects to a relay
   the user never chose, which sees the user's IP address. Decided: allow it for by-id reads only, after the
   relay URL and public-host rules, on short-lived sessions within the socket cap, and add a setting to turn it off
   later (built since: "Ask relays named in posts"). Alternative: read by id only from known routes, the account's
   relays and the bootstrap relays (more quotes stay "not found").
5. **When a follow or mute change may move rows.** Today a follows change found while Home is shown waits until Home
   leaves the screen or the next pull (owner, 2026-12-12), and a new mute dims rows at once and collapses them on the
   next refresh (plan 4.5); switching tabs keeps every list (0002). The question was whether a mute, an expired timed
   mute and a kind 3 change seen in another window (another user's home) also apply when a screen is left. Decided: no;
   keep the pull to refresh and the relaunch as the only points for mutes and other windows, so a tab switch never
   changes a list behind the user's back. Alternative: apply them on leaving the screen, like Home's follows.
6. **The launch snapshot after the query layer** (Must move 3), to confirm the direction already given. Decided:
   compute routes from the stored lists, keeping in the snapshot the NIP-05 routes, the last complete discovery's time
   and the authors it reached, so a cut-short run is still never read as "no list". Alternative: keep the whole
   snapshot as the recorded result of a complete discovery, as now (simpler, but follows and routes stay a second copy
   of what kind 3 and 10002 say).
7. **How a profile or hashtag list shows before its first page answers.** (a) Local first (decided): the stored
   matches show at once; a range a later page proves missing gets a gap row at that point, placed like a late insert,
   and no shown row is removed. Opening a profile is instant and works offline; a gap row can appear mid-list after
   the first page. (b) Wait for the first page, as the profile screen does now: nothing shows until the first page
   ends (up to the page deadline, a few seconds on a slow link), then the stored posts down to what it proved, so no
   gap row is needed at first. Offline, (b) shows the stored posts once the page has failed.
8. **Muted content where the user asked for it by name.** (a) Decided: in a thread and on a muted author's
   profile, muted posts show as fixed-height collapsed rows ("muted", tap to show), a declared, user-started height
   change; everywhere else they are left out. (b) Leave them out everywhere (a muted author's profile shows an empty
   list with a note). (c) Show them normally on the muted author's own profile, collapsed in threads.
9. **"Own relays" mode for the query layer.** The mode reads timelines only from the account's own read relays and
   says that authors who never publish there are not shown (R8, R9). (a) Decided: the query layer follows it too:
   profiles, quotes, threads and hashtags read only the account's read relays, and what is not there stays "not
   found". (b) The mode limits the timelines only; profile pages, quotes and threads still use the authors' relays
   and relay hints. (c) Ask per screen.

## Not adopted

- A stored projection or precomputed timeline for restore or speed.
- A source, materializer or fetch path per timeline type.
- Mute verdicts written to the store, or mutes that delete or rewrite events.
- A stored search result list. What relays found for a timeline of a search is noted by event, without an order
  (section 4).
- A full-text index as truth (a full-text index, if added, is a derivation of `event`).

## Consequences

- The query layer is built first with the profile's posts as its user, the by-id reads of quotes and repost targets
  beside it on its sessions, and section 3's definition at least for Home and profiles.
- Threads, hashtags, mutes and other timelines are definitions on that layer, not new paths; the Search tab uses the
  same fetch and store and holds only its result ids (section 4).
- Every new state proposal names which of the two places it lives in, or which derivation or network cache it is.
