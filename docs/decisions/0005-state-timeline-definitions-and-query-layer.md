# 0005: Two places for state, timelines as definitions, and the local-first query layer

Status: proposed, pending owner. The owner agreed the principles in sections 1 to 8 in principle; this record states
them against the code and lists what conflicts with them.
Date: 2026-12-12. Before the query layer (the next pull request after M2b-7b and the launch snapshot); applies to
every later milestone. Changes, once accepted, plan sections 4.5, 5.3 and 6 and decision 0002 ("Reading position and
unread badge"), as listed under "Changes to other documents".

## Owner requirement (verbatim)

> HARD requirement: timeline rows change height after async resolve. Owner, with emphasis: in the previous attempt this failed 10+ times. Timeline row heights change after the row is shown, because data resolves later (author profile/name/avatar, NIP-05, custom emoji, images and video, link previews, quoted/referenced notes, reactions/zap counts, mute evaluation). Treat this as a first-class architecture concern, not polish. Required in the plan and proven early: (a) layout policy that reserves space up front where possible (fixed avatar/name line; media boxes sized from NIP-92 imeta dim or a fixed aspect before load; fixed-height link-preview and quote placeholders) and states which parts can still grow; (b) scroll anchoring: when any row above or inside the viewport changes height, the post the user is reading must not move (and reading-position restore must land exactly); also while new posts are inserted at the top and during gap load-more; (c) batching of resolves so heights settle without visible jumping or scroll stutter. (d) A spike milestone BEFORE feature work: a timeline prototype with synthetic delayed resolves (random delays, random height growth, inserts at top) plus an automated check that the anchored post stays within 1pt and scrolling stays smooth. Evaluate SwiftUI (ScrollView/List with scrollPosition anchoring) against UICollectionView with offset compensation in this spike; if SwiftUI cannot pass, that is the justified UIKit exception the owner allowed.

For this record the owner adds: every caller that draws rows must keep line breaks and row height identical before
and after data arrives.

## Context

Home already reads locally first: its first frame comes from the store, the sync machine asks each relay only for what
coverage lacks, and every event reaches the timeline through the verified ingest and the store (decision 0002). That
machinery serves one long-running plan. The next features read other slices of the same data: a profile's posts, a
quoted note by id, a thread's parent and replies, hashtags, search, another user's home, media-only or links-only
views, and mutes over all of them. Built one by one, each would bring its own fetch path, its own notion of what is
loaded and its own row rules; the profile pager in M2b-7b already does (`AuthorPages`, its bound kept per screen).

An earlier attempt at this app (outside this repository) built a projection layer for fast timeline restore: a
stored, precomputed timeline kept next to the events. Every change to the events had to be applied twice, once to the
events and once to the projection: a deletion, a late event sorting into the middle, a follow change, a mute. Each
case the projection missed showed wrong rows after a restore, and the two could not be told apart after the fact
because both were written as truth. This record forbids that shape.

## Decisions

### 1. State lives in exactly two places

**(a) The store is the single source of truth.** One GRDB database per account (`Schema.swift`). What it holds:

| Truth | Where today |
| --- | --- |
| Events (raw JSON and the columns read by queries); the newest replaceable or addressable version only | `event` |
| Which relay sent an event (a routing hint, not proof) | `event_seen` |
| What each relay answered: the filter shapes sent and the completed ranges | `filter_shape`, `coverage` |
| Reading position and read marker per timeline | `timeline_anchor`, `read_marker` |
| Settings | `account_settings` (named JSON blobs; `sync` today) |
| Relay limits learned from refusals (disposable: losing them only means learning again) | `learned_limit` |
| Mutes | kind 10000 events in `event` (NIP-51); local-only items: open question 1 |
| Discovery results that no stored event holds: NIP-05 relays and verdicts used for routes | not stored yet (see "How today's code maps", 3 and 4) |

**(b) Per-screen windows materialized from the store.** A window is the rows one screen shows, built from the store by
a timeline definition (section 3), with the row heights the list measured. It is ephemeral: dropping it loses
nothing, and building it again from the store and the saved anchor gives the same rows.

**No third source of truth.** Indexes and caches added for speed are derivations: each can be deleted at any time and
rebuilt from the store, is never written back as truth, and never decides anything the store would decide differently.
Today's derivations: `event_tag` and `deletion_target` (from the events), the sync machine's `CoverageSnapshot` (from
`coverage`), the list's `RowHeightCache` (from measuring).

**Network caches are not state.** Picture bytes (`ImageCache`), fetched link pages and NIP-05 documents
(`ResolverMemory`) and NIP-11 documents (`RelayPool.information`) hold bytes from outside Nostr events. They can be
dropped at any time and only change what a reserved box draws; they never decide which posts a timeline holds or which
relays are read. A network fact that does decide something (an author's NIP-05 relays, which feed routes) is written
to the store. Whether this category is acceptable is open question 2.

**Why this prevents the projection failure.** Nothing besides the store records which posts a timeline holds or in
which order. A deletion, a late event, a follow change or a mute is written once, to the store or to the definition's
inputs, and the next materialization sees it, because there is no second copy to update. Restore keeps only the anchor
(section 6), which names a post and an offset, never a list of posts.

### 2. Layers, one line each

| Layer | Responsibility |
| --- | --- |
| Store | Holds the truth; writes only what the verified ingest hands it, and announces each committed write |
| Fetch: sync machine | Keeps Home's relays live and fills Home's coverage gaps, writing only to the store |
| Fetch: query layer | `query(filters, policy)`: the local result at once, relays fill only what coverage lacks, writing only to the store |
| Timeline definition | A value naming what a timeline shows: a source and a predicate |
| Materializer | Reads the store by a definition, applies its predicate and the mutes, and produces the window's rows |
| List container (UIKit) | Lays out the rows: reserved heights, anchoring, R6, R11 and the hold (decisions 0001 and 0002) |

The fetch layer never feeds the UI. The UI learns of new events only from the store's announcement of a committed
write, and only through a materializer. Resolvers (decision 0002, "Resolvers") are not a layer of their own: the
events they need (kind 0, quoted notes) come through the query layer into the store, and their HTTP results are
network caches that fill reserved boxes.

The query layer, as designed for its pull request:

- `query(filters, policy)` returns a stream: the local result first (what the store holds, at once), then each batch
  the store writes that matches the filters, then an end state: complete, or partial with its reasons (no relay,
  relays failed, deadline, mobile data mode, local only).
- A pure planner in `SyncCore` decides per filter which relays to ask (authors: their write relays; ids: the relay
  hints of `e` and `q` tags and `nevent`, the relays the store saw the event on, the author's write relays, then the
  account's read relays), what is missing (time ranges not covered for that shape on that relay, ids not stored,
  replaceable kinds older than a freshness rule, never refreshed in mobile data mode), batching and a deadline.
- The shell runs the plan on the account's pool within the socket cap, records coverage only as decision 0002 allows
  (EOSE, stored, the completeness rule), and writes through the same verified ingest. Identical running queries share
  one fetch; cancelling the last subscriber cancels its requests.
- Coverage correctness is the sharp point: a wrong "covered" claim hides events silently and no later read finds them.
  The query layer's tests keep mutants of every coverage claim (claim without EOSE, claim past a failed store write,
  claim of a cut range, claim from fewer events than the limit), and its review has coverage as a named focus.

### 3. A timeline is a definition

A definition is a plain value: a **source** and a **predicate**.

```swift
struct TimelineDefinition: Hashable, Sendable, Codable {
  var source: TimelineSource
  var predicate: Predicate  // .all when the source says everything
}

struct TimelineSource: Hashable, Sendable, Codable {
  var filters: [SourceFilter]  // a union, as in one REQ
  var fetch: Fetch             // .relays: the query layer or the sync machine fills it; .localOnly: the store only
}

/// A NIP-01 filter without since, until and limit (those belong to a window read or a page).
struct SourceFilter: Hashable, Sendable, Codable {
  var ids: [EventID]?
  var authors: AuthorSet?
  var kinds: [Int]
  var tags: [TagName: [String]]
}

enum AuthorSet: Hashable, Sendable, Codable {
  case keys([PublicKey])
  case follows(of: PublicKey)  // the stored kind 3 of that key, read when the window is materialized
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

- **The source narrows the set and is what relays are asked for.** Its filters are NIP-01 filters, so the fetch layer
  sends them as they are (with `AuthorSet` resolved to keys and routed by the outbox rules). A `localOnly` source reads
  the store and asks no relay.
- **The predicate is evaluated locally.** The materializer compiles what the store's indexes can serve (kinds,
  authors, single-letter tags, time) into the SQL of the window read (`FilterSQL`), and evaluates the rest in memory
  over the rows the source narrowed. A window read has a scan budget: when the in-memory part rejects so many rows that
  the budget runs out before the window is full, the window ends with a gap row that loads more, never a stall.
- **References resolve at read time.** `follows(of:)` reads the stored kind 3 when the window is materialized, so a
  follow change needs no edit of the definition, and the same value with another key is another user's home.
- **No per-timeline-type code paths.** Where timelines behave differently (whether a post newer than every shown post
  is a top insert or waits under R11, whether an unread badge is kept, whether a header is shown), the difference is a
  property of the definition (a live source or a bounded one) or of the screen that hosts it, never a check of which
  timeline it is.

| Timeline | Source | Predicate |
| --- | --- | --- |
| Home | `authors: follows(of: account), kinds: [1, 6]`, relays (sync machine) | `.all` |
| Profile, posts | `authors: keys([p]), kinds: [1, 6]`, relays (query layer) | `.not(.isReply)` |
| Profile, posts and replies | the same | `.all` |
| Another user's home | `authors: follows(of: p), kinds: [1, 6]`, relays (query layer) | `.all` |
| Hashtag | `kinds: [1], tags: [t: [tag]]`, relays (query layer) | `.all` |
| Home, media only / links only / reposts only | Home's source | `.hasMedia` / `.hasLink` / `.kinds([6])` |

**Mutes are the same mechanism, negated, applied at read time.** The account's mutes compile to one predicate
(`authorIn`, `textContains` for words, `hashtag`, `regex`, `language`, `spamScore`, `thread`), and every
materialization applies `.and([definition.predicate, .not(mutes)])`. A mute never rewrites or deletes stored events,
so unmuting needs no refetch. A mute verdict is never stored. Counts that must leave muted posts out (the unread
badge, later notifications) are computed from the materialized result, not from a verdict made at ingest. How a mute
shows on rows already on screen keeps the plan's rule (section 4.5: the affected rows dim at once at the same size and
collapse on the next refresh), so a mute never moves a visible row.

### 4. Search is the one exception

The order of NIP-50 search results is the relay's; no local predicate reproduces its ranking. A search screen holds
only the ordered list of result ids, in its window (place (b)), for as long as the screen lives. The events themselves
go through the verified ingest into the store like every other event, and the rows are drawn from the store. The id
list is never stored.

### 5. Derived per-event attributes

`hasMedia`, `hasLink` and `hasQuote` come from the shared content parser (today `HomeText` in `HomePost.swift`);
language from the on-device recognizer (Apple's NaturalLanguage, so in a shell, not in a pure core); a spam score from
an on-device model, later. They are computed when a predicate needs them. If computing them per read is too slow,
they are stored keyed by event id plus the deriver's name and version (for example a table
`event_attribute(event_id, deriver, version, value)`), recomputed when the version changes, and droppable at any time.
They are derivations (section 1), never truth: no rule reads a stored attribute in place of the event it came from.

### 6. Restore is an anchor plus a window read around it

Restore stores only the anchor (event id and offset, `timeline_anchor`) and re-materializes a window around it through
indexed store queries: the posts at and below the anchor (newest first from the anchor down) and the posts above it
(oldest first from the anchor up), each a page, with a gap row where a read was cut. If that is too slow, the fix is
an index (a derivation), never a stored projection.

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
materializer and the container (late inserts under R11, declared height changes, the hold); a quote or parent still
missing fills a reserved placeholder whose "not found" state has the loading state's height; a query ending never
resizes a row; line breaks and row height are identical before and after data arrives.

## How today's code maps

Read on `main` and the two open pull requests (M2b-7b profiles, the launch snapshot).

**Already fits:**

- Every network event is verified, then stored, then announced (`IngestPipeline.swift`, `StoreWriter.store` in
  `SyncEnvironment.swift`). The announcement carries the inserted events themselves, yielded only after the insert
  committed and only those inserted (not duplicates or superseded versions); that is the store's write, not a second
  path, and stays.
- No timeline is stored: only the anchor and the read marker per timeline (`HomeReadingPosition.swift`).
- `HomeMaterializer` and `HomeTimelineSource` already build Home's rows from store reads plus announced batches; the
  profile pull request reuses them for an author. They are the seed of the materializer.
- Kind 0 lookups (`ProfileLookups`) write to the store only. Coverage and the store tables are already generic over
  filter shapes (`CoverageStore`), so the query layer needs no schema change for coverage.
- Muted events stay in the store and the materializer applies the verdict (decision 0002, "Store"); mutes themselves
  do not exist yet.

**Must move** (where each goes):

1. **Home's membership is spread out.** The authors come from `Sync.homeAuthors()` (discovery's follows), the read
   kinds `[1, 6]` are written in `HomeStoreReads` and in `HomeMaterializer` (`kind == 1 || kind == 6`), the fetch
   kinds in `SyncConfig.kinds`. They become Home's definition, which the materializer and the sync machine both read.
   In the query layer pull request or the one after it.
2. **Profiles (M2b-7b) branch on the timeline type.** `HomeTimelineSource.isProfile` decides the header, the gap row's
   action, the top-insert rule and the unread badge in seven places. These become properties of the definition or the
   screen. `AuthorPages` and the page bound kept per screen (`ProfileTimelineModel.bound`, no coverage) become a query
   with coverage, so a reopened profile asks only for what is missing. First user of the query layer.
3. **The launch snapshot holds derivable data.** The `discovery` settings blob (launch snapshot pull request) stores
   follows, own read relays and routes. Follows, own read relays and the routes from kind 10002 and kind 3 can be
   computed from the stored events at launch; only the NIP-05 results (relays and verdicts) cannot, and stay stored.
   The follow-up after the query layer (the owner's order).
4. **NIP-05 verdicts live in memory only** (`ResolverMemory`) and are lost on relaunch. Those that feed routes are
   written to the store with item 3; the ones that only draw a badge stay network caches (open question 2).
5. **Quotes and repost targets are read from the store only;** nothing fetches an event by id. They become by-id
   queries with relay hints. First user of the query layer.
6. **Restore reads down to the saved post with a cap.** `HomeStoreReads.firstPage(_:authors:through:)` reads the posts
   newer than the saved one newest first, at most 500 (decision 0002, "Reading position": "every post down to the
   saved one ... at most the 500-row cap"). By reading the code, with more than 500 newer posts stored the read stops
   before the saved post and the restore falls back to the nearest older shown post. Section 6's window read around
   the anchor (oldest first upward) removes the cap's effect. Checked by a test in the pull request that changes it.
7. **The account registry is outside the store.** The current and confirmed accounts are in `UserDefaults`
   (`LiveAccountBackend.swift`). Open question 3.

## Changes to other documents (made in this pull request once the owner accepts)

- Plan section 5.3: "per-account tables for timelines" becomes "no timeline tables: only anchors and read markers";
  the DM plaintext cache is a derivation keyed by event id (rebuilt by decrypting again).
- Plan sections 4.5 (the "Mute evaluation" row) and 6: the mute engine is applied by the materializer at read time; a
  verdict computed at ingest (for notifications) is never stored, and unread counts come from the materialized result.
- Decision 0002, "Reading position and unread badge": the restore read becomes section 6's window around the anchor.
- `AGENTS.md`: this record in the decisions list.

## Open questions for the owner

1. **Local-only mute items** (regex, timed mutes; plan section 6, D11 device-local in v1) have no NIP-51 form, so
   they cannot be kind 10000 events. Recommendation: store them in the store as an account settings entry, next to
   the kind 10000 event, and compile both into the one mute predicate. Alternatives: an unsigned local event of kind
   10000's shape (mixes unsigned data into the event table), or private NIP-51 items with non-standard tags (D11 said
   no for v1).
2. **Network caches as a category** (pictures, link pages, NIP-05 and NIP-11 documents). Recommendation: accept them
   as caches outside the two places, allowed only to change what a reserved box draws; anything that decides what a
   timeline holds or which relays are read goes into the store. Alternative: persist link previews and NIP-05
   verdicts in the store too (they would survive relaunch, at some database size).
3. **The account registry.** Recommendation: keep it in `UserDefaults` until multiple accounts (M4), then move it into
   a small app-level database, which the store rule then covers. Alternative: move it now.

## Not adopted

- A stored projection or precomputed timeline for restore or speed.
- A source, materializer or fetch path per timeline type.
- Mute verdicts written to the store, or mutes that delete or rewrite events.
- A stored search result list.
- A full-text index as truth (a full-text index, if added, is a derivation of `event`).

## Consequences

- The query layer pull request implements section 2's query layer with two first users (quotes and repost targets by
  id; the profile author pages), and section 3's definition at least for Home and profiles.
- Threads (7c), hashtags, search, mutes and other timelines are definitions on that layer, not new paths.
- Every new state proposal names which of the two places it lives in, or which derivation or network cache it is.
