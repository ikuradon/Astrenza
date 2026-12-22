# Astrenza v1 plan

Status: accepted by the owner on 2026-12-06. The owner accepted the recommendations in section 10 as written, chose a free Apple personal team (D18) and made the repository public (D8). Sections that still say **Decision** or show options keep them for the record; the recommendation is what applies. Items marked **PROPOSED, pending owner** are still open. Updated 2026-12-08 with the owner's M2b decisions (`docs/decisions/0002-m2b-core-sync-and-timeline-policies.md`) and 2026-12-12 with the state, timeline definition and query layer decisions (`docs/decisions/0005-state-timeline-definitions-and-query-layer.md`).

**UX status:** the owner decided the v1 UX behaviours on 2026-12-06 (section 1.1, requirements UX-1 to UX-7). The exact gesture mapping and all visuals are still **PROPOSED, pending owner**. The skeleton contains none of them. The design is original: Astrenza takes the spirit of a fast, gesture-driven client, not another app's name, look or assets.

## 1. Goal

Astrenza is a Nostr client for iOS in the spirit of Tweetbot (spirit only, no shared name, look or assets): a fast, gesture-driven timeline, multiple accounts, strong mute filters, and a polished native feel.

Platform baseline: iOS 26 minimum, Swift 6 language mode with complete strict concurrency, SwiftUI first. UIKit is used only where SwiftUI cannot do the job, and each use is justified in section 4.3.

### v1 scope

| Area | NIPs | Notes |
| --- | --- | --- |
| Post, reply, repost, reaction | NIP-01, NIP-10, NIP-18, NIP-25 | Replies use marked `e`/`p` tags (NIP-10). Quote posts via `q` tag (NIP-18). |
| Follow | NIP-02 | Kind 3 contact list, read-modify-write with conflict guard (section 5.4). |
| Identity | NIP-05, NIP-19, NIP-21 | NIP-05 verification badge; `npub`/`nevent`/`nprofile`/`naddr` parsing and `nostr:` links. |
| Relay settings | NIP-65 | Kind 10002 read/write relays per account; outbox-model reading (section 5.2). |
| Mute list | NIP-51 | Kind 10000 public + private (encrypted) items: pubkeys, words, hashtags, threads. Local-only filters on top (section 6). |
| Remote signing | NIP-46 | Bunker URL and `nostrconnect://` flows. |
| Direct messages | NIP-17 (+NIP-44, NIP-59) | Recommendation in section 7. |
| Zaps | NIP-57, NIP-47 | Recommendation in section 8. |
| Multiple accounts | — | Per-account keys, relays, mutes, caches; fast switching (UX-5). Switcher placement is PROPOSED, pending owner. |

### 1.1 UX requirements (owner decision, 2026-12-06)

| ID | Requirement | Still PROPOSED, pending owner |
| --- | --- | --- |
| UX-1 | Swipe left/right on a post for reply, repost and open conversation | Which direction does what, thresholds, visuals, haptics |
| UX-2 | Remember the timeline reading position and resume there | How the position is shown (e.g. unread count, marker) |
| UX-3 | Gap detection with load-more for missing ranges | Look of the gap row, load direction |
| UX-4 | Fine-grained mutes: users, words, hashtags, regex, timed mutes | Editor screens; which filter kinds beyond these (e.g. client, kind) |
| UX-5 | Fast account switching | Where the switcher lives and how it is invoked |
| UX-6 | User-reorderable bottom tabs | Default tab set and order, editor UI |
| UX-7 | Long-press quick actions | Action set and order |

iPad multi-column layout is deferred past v1 (owner decision).

Not yet decided (owner, D14-D16): search (NIP-50), media upload (NIP-96/Blossom), deletion (NIP-09).

Out of v1 (candidates for later): iPad multi-column layout, long-form (NIP-23), lists other than mutes, communities, zap splits (NIP-57 Appendix G), push notifications via a server, Mac/iPad-specific layouts beyond what adaptive SwiftUI gives for free.

## 2. Success criteria for v1

Criteria V1-2 and V1-3 measure the owner-decided requirements UX-2 and UX-5; the thresholds themselves are proposals.

- V1-1 On an iPhone 17 Pro class device (manual run from Xcode on the owner's iPhone, D18; the simulator only as a local smoke check, never a CI verdict): cold start to first cached timeline frame under 1 s (median of 10 launches, `os_signpost`), and scrolling a 5,000-event home timeline has an Instruments hitch ratio under 5 ms/s.
- V1-2 (UX-2) New events never move the visible post: the top visible event id and its offset (within 1 pt) are unchanged after newer posts are inserted, and are restored after a relaunch (deterministic simulation in CI, live probe on the local simulator). The restore is also checked on real data: the simulation's real-data workload relaunches in every seed, the local gate's real-data mode ends each seed with an in-process relaunch from the same in-memory store, and a UI test relaunches the app on its fixture backend with its positions in a store file (decision 0002, "Reading position and unread badge").
- V1-3 (UX-5) Switching account shows that account's cached timeline in under 300 ms (signpost, same manual device run as V1-1).
- V1-4 Muted content never renders, including in replies, reposts, quotes, notifications and DMs from muted users (mute engine unit tests plus a UI test per surface).
- V1-5 No private key leaves the Keychain except through an explicit export action; NIP-46 accounts never hold a private key on device.
- V1-6 BIP-340 and NIP-44 pass their official test vectors. NIP-59/NIP-17 (which have no official vectors) pass round-trip tests and interop with at least two other maintained clients, chosen at M6 start by current NIP-17 support and recorded in `docs/decisions/`.
- V1-7 (TL-1, hard requirement) Row stability: while rows resolve late and grow, while posts are inserted at the top and during gap load-more, the anchored post moves at most 1 pt on every rendered frame (in-process probe, section 4.5 d), and reading-position restore lands within 1 pt. Regression-tested in three tiers from M2 on (section 4.5 d, owner decision 2026-12-07): a deterministic frame-stepped simulation of the container and the judges on recorded traces in CI (blocking); the live probe over 20 seeds on the local simulator before every pull request that touches the timeline, its summary in the pull request; smoothness on the owner's iPhone.

## 3. Repository layout

```
Astrenza.xcodeproj          App target + unit test target (thin)
Astrenza/                   SwiftUI app: scenes, navigation, feature views
AstrenzaTests/              App-level tests (Swift Testing)
Packages/AstrenzaKit/       Local Swift package with all non-UI logic
  Sources/
    AstrenzaCore/           Shared value types, utilities (exists in skeleton)
    NostrKit/               Events, tags, NIP-19, NIP-10 threading, filters and local matching, message codec (pure Swift, no I/O)
    NostrCrypto/            Schnorr (secp256k1), NIP-44, NIP-59, NIP-04 decrypt-only
    Negentropy/             NIP-77 codec and reconciler (pure, M2c)
    RelayCore/              Pure relay state machines: connection and backoff, health, REQ planning, EOSE/CLOSED/NOTICE/AUTH
    RelayPool/              Actor shell: WebSocket transport, NIP-11, ping, app lifecycle and network path inputs
    Signer/                 Signer protocol, LocalKeySigner (Keychain), RemoteSigner (NIP-46)
    Store/                  Event store, indexes, filter shapes and coverage (SQLite via GRDB)
    StoreCore/              Store protocols, an in-memory store and the conformance suite both stores run (pure)
    SyncCore/               Pure sync decisions: timelines, outbox routes, live/backfill plans, coverage and gaps
    Sync/                   Shell that runs SyncCore against RelayPool and Store
    ContentParser/          Pure: a note's content split once into text, URLs, nostr: references, hashtags, emoji; a draft's tags
    ResolverCore/           Pure resolver decisions: scheduling, NIP-05 verdict expiry, Open Graph parsing
    Resolvers/              Profiles (written to the Store), NIP-05, a picture cache outside the Store, custom emoji, link previews
    Timeline/               Materialiser: store snapshot to ordered rows, gaps, layout inputs and mute verdicts
    Accounts/               Account registry, per-account settings, mute engine
    Wallet/                 NWC client (NIP-47), LNURL, zap requests (NIP-57)
    FakeRelay/              In-memory NIP-01 relay with fault injection (test support, also usable in debug builds)
    Features/*              View models per feature (Timeline, Thread, Profile, Compose, DMs, Settings)
docs/                       Plans, decisions, NIP notes
```

Pure-logic modules target iOS 26 and macOS 26 so they test with `swift test` on macOS: faster CI and no simulator needed. Only the app target and UI tests need the simulator. The pure targets (`AstrenzaCore`, `NostrKit`, `NostrCrypto`, `Negentropy`, `RelayCore`, `SyncCore`, `FakeRelay`) also build and test on Linux in a blocking CI job, so an Apple-only import in them fails the build (owner decision R2, `docs/decisions/0002-m2b-core-sync-and-timeline-policies.md`); they use swift-crypto, never CryptoKit or URLSession. `Store` (GRDB) and the shells are tested on macOS only.

Dependency direction: `Features → Timeline/Accounts/Sync/Resolvers/Signer/Wallet → Store/RelayPool/SyncCore → RelayCore/Negentropy → NostrKit/NostrCrypto → AstrenzaCore`. `SyncCore` depends on store protocols, not on GRDB. Features never talk to a WebSocket directly.

## 4. Architecture

### 4.1 Concurrency model

- Swift 6 complete strict concurrency from day one.
- Sans-I/O core (owner decision R1, decision 0002): every decision (connection lifecycle, backoff, REQ planning, completeness, coverage, gaps, resolver batching) is a pure state machine `(state, input, now) -> (state, [command])`. Machines return timer requests as commands; they never read a clock or sleep.
- Thin shells own the I/O: `RelayPool`, each relay connection, the `Store` ingest and each `Signer` are actors that feed inputs in arrival order and execute commands. Each piece of state has exactly one owner. View models are `@MainActor @Observable`.
- Time comes from an own `ManualClock`/`TimerDriver` (R3): production sleeps on a real clock, tests fire timers by hand.
- Events are immutable `Sendable` value types. Raw JSON is kept alongside the parsed event so signatures verify on the exact bytes and re-broadcast is lossless.
- Signature verification and decoding run off the main actor in batches; the UI only receives verified, deduplicated, mute-filtered rows.

### 4.2 Data flow

```
Relays ⇄ RelayPool (actor) → dedupe + verify → Store (SQLite, per account DB + shared event DB)
                                                     ↓ change stream (AsyncSequence)
                                  Timeline materialiser (mute filter, thread context)
                                                     ↓ snapshots/diffs
                                        @MainActor view models → SwiftUI
```

The UI reads only from the Store. Network results land in the Store first. This makes offline start instant, makes account switch a query, and keeps gap handling in one place.

### 4.3 UI and the SwiftUI/UIKit line

SwiftUI for everything by default: navigation, compose, profiles, settings, DMs, sheets, gestures on rows.

UIKit exception (confirmed by the M1 spike; owner decision 2026-12-07, `docs/decisions/0001-timeline-row-stability-spike.md`):

- **Timeline list.** To meet UX-2, UX-3 and the hard requirement TL-1 (section 4.5) the timeline needs (a) inserting newer posts above the viewport without moving the visible post, (b) restoring an exact scroll position by event id + offset, (c) gap rows that load more in place, (d) stable 120 Hz with variable-height rich rows. SwiftUI `List`/`LazyVStack` with `scrollPosition(id:)` and `defaultScrollAnchor` cover part of this on iOS 26, but prepend-without-jump and precise restoration have historically been unreliable. Plan: build the timeline behind a `TimelineListView` SwiftUI API; spike both a pure SwiftUI implementation and a `UICollectionView` (compositional layout + diffable data source) host with SwiftUI cells via `UIHostingConfiguration`. The full requirement, layout policy and spike are in section 4.5 (TL-1); pick by its automated checks plus V1-1 and V1-2. If UIKit wins, it is confined to that one container; cells stay SwiftUI. Outcome: pure SwiftUI failed the spike; the owner chose the `UICollectionView` container (custom stack layout fed by measured heights, same-frame offset compensation, everything that moves rows held while the list decelerates; decisions 0001 and 0002) as the justified UIKit exception; cells stay SwiftUI.
- Anything else that needs UIKit is recorded in `docs/decisions/` with the reason before it is merged.

### 4.4 Navigation and gestures

Decided (owner): swipe actions on posts (UX-1), long-press quick actions (UX-7), user-reorderable bottom tabs (UX-6), fast account switching (UX-5). The items below are **PROPOSED, pending owner**:

- Default tabs: Home, Mentions, DMs, Search (if D14 keeps search in v1), Profile; the order is stored once for the whole app and edited in an editor of the app's own (decided, see decision 0002, "Tabs and settings (M2b-7a)"). Each tab has a `NavigationStack` with typed routes (event id, pubkey, hashtag, naddr). A reorderable tab bar may need a custom tab bar instead of `TabView` customization; the M2 work checks iOS 26 `TabView` tab customization first and records any UIKit use in `docs/decisions/`.
- Swipe mapping: swipe right = reply; swipe left = repost; a full or second swipe stage = open conversation. Implemented as a SwiftUI gesture on the row (or `UIContextualAction`-style swipe actions if the timeline ends up in UIKit, section 4.3).
- Long-press quick actions: reply, repost, quote, react, zap, copy link, mute author/thread, share (SwiftUI `contextMenu` with preview).
- Account switcher: long-press on the Profile tab plus a switcher in the Profile header.

### 4.5 Timeline row stability (TL-1, hard requirement, owner 2026-12-06)

Owner requirement, verbatim:

> HARD requirement: timeline rows change height after async resolve. Owner, with emphasis: in the previous attempt this failed 10+ times. Timeline row heights change after the row is shown, because data resolves later (author profile/name/avatar, NIP-05, custom emoji, images and video, link previews, quoted/referenced notes, reactions/zap counts, mute evaluation). Treat this as a first-class architecture concern, not polish. Required in the plan and proven early: (a) layout policy that reserves space up front where possible (fixed avatar/name line; media boxes sized from NIP-92 imeta dim or a fixed aspect before load; fixed-height link-preview and quote placeholders) and states which parts can still grow; (b) scroll anchoring: when any row above or inside the viewport changes height, the post the user is reading must not move (and reading-position restore must land exactly); also while new posts are inserted at the top and during gap load-more; (c) batching of resolves so heights settle without visible jumping or scroll stutter. (d) A spike milestone BEFORE feature work: a timeline prototype with synthetic delayed resolves (random delays, random height growth, inserts at top) plus an automated check that the anchored post stays within 1pt and scrolling stays smooth. Evaluate SwiftUI (ScrollView/List with scrollPosition anchoring) against UICollectionView with offset compensation in this spike; if SwiftUI cannot pass, that is the justified UIKit exception the owner allowed.

How the plan meets it:

**(a) Layout policy: reserve space up front.**

| Part | Before it resolves | Can it still grow? |
| --- | --- | --- |
| Avatar and name line | Fixed height; placeholder avatar circle and a name skeleton of the same height. The npub short form is shown until kind 0 arrives | No |
| NIP-05 badge | Fixed slot on the name line, empty until verified | No |
| Reply context ("replying to @name") | One fixed line; shows the short npub until the parent author's kind 0 arrives, then truncates the name to fit | No |
| Repost (kind 6) | A strip of one fixed line: the reposter's small avatar and name, "reposted" and the time of the repost (the repost event's `created_at`; owner, 2026-12-17), the name truncated before it. Under it the stored target drawn as a full post, with its own time on its name line; until it is stored, and when it cannot be drawn, a fixed-height placeholder with one status line (owner decision 2026-12-07: the row is not held back until the target resolves; decision 0002, "Reposts") | The strip: no. Under it: yes, a declared, compensated change, held during momentum, when the target is stored, changes its layout as a note's row would, or is deleted |
| Text body | Laid out from the event content at once. Custom emoji (NIP-30) render in a fixed box sized to the line height, so the line height does not change when the image loads | Only when "show more" expands it, which the user starts |
| Inline `nostr:npub`/`nprofile` mentions | Shown as `@` plus the short npub; when kind 0 arrives, the display name is truncated to the same width, so lines do not rewrap | No |
| Inline `nostr:note`/`nevent`/`naddr` references | Rendered as the same quote card (row below), at most one card per post; further references stay inline links | The card, as below |
| Content warning (NIP-36) | Known from the event's own tags, so the collapsed cover is laid out at once | Only when the user reveals it |
| Images and video | Single picture: its NIP-92 `imeta` `dim` aspect, clamped to 0.57:1 through 3:1, at the column's width up to a cap height (the column's width / 1.14), narrower below it, cropped past the clamps; without `dim`, the cap box until the picture has loaded, then the picture's own aspect (decision 0002 "Content-sized rows"). Video: `dim` or 16:9, at the column's width | A single picture without `dim`: yes, once, a declared, compensated change, held during momentum. Otherwise no; a box never takes its size from the picture cache |
| Several images (gallery) | A 16:9 grid of the column's width: two side by side, three as one large and two small (one on top when all are landscape), four as 2x2, five and more with "+N" on the fourth tile; two pictures that `dim` shows both landscape are stacked at their heights, up to the cap. Tiles crop to fit; an ALT badge and the "+N" are overlays | No |
| Link preview | A card with the URL shown as soon as a URL is detected; a failed fetch keeps the card with the bare URL. The card sizes to the page's preview once it is read, then to its picture's size (owner decision 2026-12-14, decision 0002 "Content-sized rows") | Yes, a declared, compensated change, held during momentum |
| Quoted or referenced note | A bordered card at the column's width, sized to the note it draws (decision 0002, "Quote cards"): one fixed status line until the note is stored and when it cannot be drawn; then the note's author line of a fixed height (a small avatar, the name, `@handle` and the time), its text up to six lines then an ellipsis, its media at the card's width (as a post's: one to three pictures in their layouts, four or more as the 2x2 grid with "+N" past four) and its own quote as one fixed line; under the note's content warning, the author line and one fixed line with the warning and "Show" until the user reveals it. If the quoted author turns out to be muted, the card keeps its size and shows "muted quote" | Yes, a declared, compensated change, held during momentum, when the note is stored, its picture's size is learned, it is deleted after it showed, or the user reveals it |
| Reaction / repost / zap counts | Fixed-height action bar always present; counts change text only | No |
| Mute evaluation | Done by the materialiser when a window is built and for every event a row draws (a repost target, a quote, a parent), never while drawing; a verdict computed at ingest for notifications is never stored (decision 0005) | A row is never added or removed for mute reasons while it is visible; a mute added by the user dims the affected rows at once at the same size, and collapses them on the next pull to refresh or relaunch, as does a timed mute's expiry (owner decisions 2026-12-07 and 2026-12-12) |

Rule (owner decision 2026-12-14, decision 0002 "Content-sized rows"): rows size to their content. What is known when a row is first measured is in that measure. A resolve that changes a shown row's layout is a declared height change, compensated in the same update: at rest or during a drag it applies at once; while the list decelerates it waits and applies when the list stops or a touch begins. Every other resolve draws inside the sizes the row has. Of the parts in this table, the link card, a single picture without `dim`, a repost's target and a quote card's note are sized to what resolves; the gallery grid and a picture or video with `dim` are sized from the event at the first measure; a quote card's text is clamped to six lines. User-started expands, Dynamic Type changes and rotation are declared, compensated changes as well, handled by the anchor rule in (b), never by accepting a jump.

On real events (decision 0002, "Home timeline on real data"), the home post row follows this table. The text is clamped to 12 lines with no expand in the timeline, and the full note opens in its thread (M2b-7). A newer kind 0 changes content only. A repost target that arrives later, and a shown target's deletion, change what the repost draws under its strip, each a declared height change; a target's content warning is known from the event, so its cover is in the first measure. The real-data workload in the simulation checks that no resolve changes a row's height undeclared. The Home tab adds nothing that can grow a row: its problem banner, the pill and the empty-timeline text are overlays. The avatar, the NIP-05 badge, custom emoji and media pictures load into these boxes (decision 0002, "Resolvers"); a layout test per resolver and the real-data workload's frame checks show that none of them changes a row's height. A link card sizes to its page and its picture, a single picture without `dim` to its loaded picture, a repost to its stored target and a quote card to its stored note and the user's reveal, each change a declared height change, compensated and held during momentum, which the same tests and the workload's growth checks cover. What else can change a shown row's height is a Dynamic Type change and user-started expands, each compensated.

**(b) Scroll anchoring.** The timeline keeps an anchor: the top visible event id plus its offset from the viewport top. After any change in height, insertion or gap fill, the list restores the anchor before the frame is shown. In UIKit this means adjusting `contentOffset` by the height delta of the rows above the anchor, inside the same layout pass. In SwiftUI it means `ScrollPosition`/`scrollPosition(id:anchor:)` for row-level anchoring plus `onScrollGeometryChange` and `ScrollPosition.scrollTo(y:)` for pixel-level offset compensation inside the row (`scrollPosition(id:anchor:)` alone restores to a row and a unit point, not to an exact offset). Reading-position restore uses the same anchor, persisted per timeline and per account. The same rule applies to height changes that are not resolves: Dynamic Type changes, rotation and user-started expands.

Height changes during a drag or deceleration are the classic failure: changing `contentOffset` during momentum can stop the momentum or jump. The spike must show the chosen implementation compensates without either.

When the user went to the very top and new posts arrive, the list follows them ([spec](../spec.md) H6; it replaces the owner decision of 2026-12-07, which kept the anchor there too). After a launch it keeps the anchor also at the top, until the user goes there.

Which row is the anchor (owner decision R6, decision 0002): the ruler is the top edge of the visible area; the row that contains the ruler is the anchor while it is more than half visible (its visible part is more than half of its own height, or more than half of the viewport height); otherwise the next row is, and if no later row is visible the containing row stays the anchor. A tall post filling the screen therefore stays the anchor when a sliver of the next row shows, and a top row scrolled almost past does not push the post below it. The picker, the container, the probe, the simulation and the restore use the same rule.

Late inserts and removals inside the visible range (owner decision R11): with real relays, older events arrive late and sort into the middle of rows already on screen (several relays answering at different times, backfill overlapping the viewport), and rows can be removed (a deletion, a late mute verdict on a new event). An insert or removal whose position is outside the viewport applies at once, compensated on the anchor. One whose position is on screen, including between a partly visible top row and the anchor, waits until that position is off screen, the user pulls to refresh, or the user taps the unread pill. No visible post moves without a user action.

During momentum (owner decision 2026-12-07, extends decision 0001): while the list decelerates, every height change, top insert, gap load and late insert or removal waits. In the first frame after the list stops or a touch begins they apply, compensated, in one batch, except that a late insert or removal whose position is then on screen keeps waiting as above. Not held (accepted by the owner 2026-12-08, decision 0002): an older page appended below the last row, the unread count, and a row measured for the first time just before it scrolls into view.

**(c) Batching.** Resolvers (profiles, NIP-05, previews, quotes, counts) write to the Store. The materialiser combines changes into one snapshot per display frame (or a 100 ms window under load) and applies one diff to the list. Rows within a few screens of the viewport are resolved and measured before they scroll into view (prefetch). Paging prefetch stops while fetched rows wait to be shown, and an older page is released only when its window is loaded from the fastest route or after a deadline, so older rows never trickle into the visible range. No row changes height during a drag unless the anchor compensates in that same frame (and nothing that moves rows applies during momentum), nothing animates while the list scrolls, and debug builds keep a log of every batch (anchor id, offset, content height, reason) so a jump seen on a device can be traced.

**(d) Spike first (milestone M1, before any feature work).** Build a timeline prototype with synthetic data:
- 10k events of varied heights;
- random resolve delays (0-3 s) and random height growth inside the allowed limits, plus deliberately unclamped growth to test anchoring;
- inserts at the top at random intervals;
- a gap row that loads more in the middle;
- every late-growth case from the table in (a): unresolved repost targets, inline mentions that change to names, inline note references, reply context, galleries, content warnings, and a quote whose author turns out to be muted;
- height changes above the viewport during a drag and during deceleration;
- a Dynamic Type size change while scrolled into the middle.

Build two implementations behind the same `TimelineListView` API, driven by the same synthetic data source and the same test harness, each with the same time box (proposed: 5 working days):
- SwiftUI (`ScrollView` + `LazyVStack` and `List`) with `ScrollPosition`, `onScrollGeometryChange` and `scrollTo(y:)` compensation;
- `UICollectionView` with `contentOffset` compensation and SwiftUI cells via `UIHostingConfiguration`.

Automated checks:
- **Anchor probe (in process).** In a test build, a `CADisplayLink` observer records the anchored row's frame in window coordinates on every rendered frame. The test fails if the maximum deviation over all frames, transient ones included, exceeds 1 pt. Settling at the end does not count as passing. The same probe checks that reading-position restore after relaunch lands within 1 pt.
- **Smoothness.** A performance test with `XCTOSSignpostMetric.scrollingAndDecelerationMetric` asserts a hitch time ratio under 5 ms/s during scripted scrolling, with the synthetic late resolves, top inserts and gap loads active during the scroll (not a static list).
- **Reproducibility.** All randomness comes from a seeded generator. Each run covers N seeds (proposed: 20), and a failure logs its seed.
- **Where it runs** (owner decision 2026-12-07, replacing the M1 setup where the probe ran in CI: "A test that becomes flaky depending on performance is not a test"). CI runs deterministic checks only and they block: lint, the strict report checker's fixtures, the probe's judges on synthetic and recorded traces, and app unit tests including a frame-stepped simulation of the real container (test clock, offsets set directly, momentum state injected; every workload kind over 20 seeds; compensation and hold mutants must fail). The live anchor probe with real drags, flings and cold restores runs on the local simulator (`make gate-local`) before every pull request that touches the timeline, and the pull request carries its summary; it must pass 20/20 under the strict checker, in the synthetic mode and in the real-data mode. Hitch numbers are only meaningful on a device, so the smoothness test is run by hand from Xcode on the owner's iPhone, installed with the free personal team (D18), with the simulator result reported only as a smoke check.

Decision rule: if both implementations pass, SwiftUI is used. If only the UICollectionView container passes, it is the justified UIKit exception; cells stay SwiftUI. If neither passes within the time box, stop and take options to the owner. The spike report goes to `docs/decisions/`, with measurements for both implementations.

Outcome (owner decision 2026-12-07): neither candidate passed every seed of the strict gate. The owner chose the UICollectionView container with the momentum hold (growth of rows within 50 pt of the visible region waits while the list decelerates and applies, compensated, when it stops). Three items from the final independent review stay open and are the first M2 work: (1) the fling judge still passes near-stalls next to a height change (a late frame that moves one pixel, a stall two frames after the change); (2) the strict report checker still accepts reports missing evidence the verdict used (fling trajectories, secondary positions, the saved offset, restored-row visibility); (3) the hold must latch held growth until the deceleration ends instead of releasing it when a row leaves the 50 pt band, and the fling verdict must require that held growth was released within the phase. Until they are fixed, the strict candidate gate runs in CI as a tracked, known-failing job that does not block merges; it is made blocking again when they are fixed, and no timeline feature is built on the container before it is green.

M2 outcome (2026-12-07): the three items are fixed (`docs/decisions/0001-timeline-row-stability-spike.md`, "M2"). By owner decision the hold covers all row growth while the list decelerates (growth of off-screen rows applied mid-deceleration was followed by a stall of the deceleration), and the checks moved to the three tiers above; the known-failing CI job is gone.

M2b (2026-12-08, decision 0002): the anchor rule (R6) and the extended hold change the container, the probe, the simulation and `make gate-local` together before the container takes real data (M2b-1a), and the late insert and removal policy (R11) gets its own simulation and `gate-local` workloads (M2b-6a); a real-data workload from the deterministic world loop joins the simulation in M2b-6b (done in M2b-6b part 1: seeds 1-6 within 1 pt with the hold and R11 rules, deletions, reposts, an appended page and profile resolves included; decision 0002, "Home timeline on real data"), and `gate-local` gets a real-data mode in M2b-6b part 2. The UI test runner records each seed's world-loop trace and the app replays it into the home timeline, with its own strict checker (`GATE_MODE`; decision 0002, "Real-data mode of the local gate").

Every task and pull request that touches the timeline quotes the owner requirement above verbatim.

## 5. Nostr layer

### 5.1 Library choice — **Decision**

| Option | For | Against |
| --- | --- | --- |
| A. rust-nostr `nostr-sdk-swift` (UniFFI bindings to the Rust SDK) | Broad, maintained NIP coverage incl. NIP-17/44/59, NIP-46, NIP-47, NIP-57; one implementation shared by many apps | Binary XCFramework adds size and a Rust toolchain dependency for debugging; 0.x API churn; UniFFI types fight Swift 6 `Sendable`/actors; its own relay pool and database overlap with ours, so we would use it partly or wrap it heavily |
| B. Own pure-Swift layer + `swift-secp256k1` (Schnorr) + `swift-crypto` (HKDF, HMAC) + raw ChaCha20 | Full control of the hot path (relay pool, store, timeline), native Swift 6 concurrency, small binary, easy debugging | We own correctness of every NIP; more work for NIP-46/17/57/47 |
| C. Other pure-Swift Nostr libraries (e.g. `nostr-sdk-ios`, `swift-nostr`) | Less to write than B | Smaller communities, uneven NIP coverage; same lock-in risk as A without A's breadth |

**Recommendation: B (hybrid)**: our own event model, relay pool, store and subscription scheduler in Swift, with crypto only from vetted code (`swift-secp256k1` wraps Bitcoin Core's libsecp256k1 for BIP-340; NIP-44 is built from `swift-crypto` primitives (HKDF, HMAC-SHA256; it runs on Linux too, unlike CryptoKit) plus a raw ChaCha20 implementation, because CryptoKit's ChaChaPoly is the AEAD and not the raw stream cipher NIP-44 needs; the conversation key uses the unhashed x-only ECDH shared secret; all checked against the NIP-44 vectors). A strict rule applies: crypto is tested against the official vectors where they exist (BIP-340, NIP-44) and with round-trip and interop tests where they do not (NIP-59/17, see V1-6), and the protocol layer (`NostrKit`, `NostrCrypto`) stays I/O-free so it is cheap to test. The relay pool, store and timeline are exactly where a fast, gesture-driven client differentiates, and A gives us the least control there. Revisit if M1 shows crypto work slipping: A can replace `NostrCrypto` alone behind the same interface. If the owner picks A, M1 adds a spike to check its UniFFI types under Swift 6 strict concurrency (expect `@unchecked Sendable` wrappers behind an actor facade) and to measure the binary size.

### 5.2 Relay pool and outbox model

- One `RelayConnection` actor per (relay URL, account) by default. Sharing one socket per relay across accounts saves connections but lets a relay link a user's accounts; **Decision (owner, D17):** shared vs per-account connections. Recommendation: per-account, with sharing only for anonymous discovery lookups. NIP-42 auth is always per account.
- `URLSessionWebSocketTask` has a maximum message size (default 1 MiB, raised where relays send large events) and the OS limits concurrent connections; the pool caps total sockets (M2b-5b: a socket cap setting, default 24, enforced in the pool together with the relay budget). The HTTP upgrade identifies the app in `User-Agent`.
- Outbox model: read each followed author from that author's NIP-65 write relays; write to own write relays plus the read relays of mentioned users. Relay lists are cached and refreshed lazily. A relay selection step picks a covering set under a budget instead of connecting to every relay of every follow: the budget is a setting, default 20 relays (8 in mobile data mode), each author read from 2 relays where possible, a smaller budget for resume bursts; relay diagnostics shows the share of follows covered (owner decision S1; the defaults were kept after a local measurement in M2b-5). The account's own read relays take at most half the budget, the ones covering the most follows first, and the outbox cover gets the rest; ties in coverage go to relays already open; a relay that keeps failing to connect is left out for a cooldown and its authors are replanned to other relays (owner decisions 2026-12-08). Each author's route comes from the first of: its kind 10002 write relays, the write entries of its kind 3 legacy relay map, its verified NIP-05 relays, and the bootstrap relays without the index relays (owner decision 2026-12-08).
- Bootstrap relays for discovery (owner decision R10): yabu.me, relay-jp.nostr.wirednet.jp, r.kojira.io, relay.damus.io, nos.lol, relay.primal.net, purplepag.es, directory.yabu.me, editable in settings, with at least one non-Japanese relay kept. They find kind 10002, 3 and 0 for a newly entered npub, followees' kind 10002 (through the index relays), are the last step of the route order above (authors with no usable kind 10002, kind 3 map or NIP-05 relays) and serve links without relay hints; they are not used for normal outbox reads or writes. purplepag.es and directory.yabu.me are index relays, never a route (also when an author's own list names them): discovery asks purplepag.es first, then directory.yabu.me for its misses, then the other bootstrap relays. Known kind 0, 3 and 10002 versions are refetched with `since` just after them (owner decisions 2026-12-08).
- Transport behaviour (decision 0002, "Transport"): keep connections to the account's own relays and lazy ones elsewhere; capped backoff with jitter, reset only after a connection proved healthy; health suppression; ping and a dead-socket probe after resume; REQ queue by `max_subscriptions`; batching, chunking by `max_message_length` and clamping to `max_limit`; limits learned from refusals; EOSE idle timeout on relay progress; NOTICE and `CLOSED` reasons handled explicitly and surfaced in a relay diagnostics screen; filters always name their kinds, and NEG/COUNT filters never match DM kinds.
- AUTH (NIP-42, owner decisions R13, S3): the account's own relays authenticate automatically, other relays ask once and the answer is remembered per relay and account; AUTH is answered only after an `auth-required` refusal, with the refused messages replayed once. Read-only accounts cannot authenticate, so relays that require AUTH to read are skipped for them and listed in diagnostics.
- Subscriptions: one long-lived "live" subscription per live timeline (Home; later the mentions and notifications feeds), re-sent after a reconnect with `since` = the upper end of the synced range minus an overlap, and paged "backfill" requests (until = oldest loaded) for gaps and older history. EOSE ends a request but does not prove a range complete (section 5.3). Bounded timelines (profiles, threads, hashtags, another user's home) are filled by the local-first query layer's pages and get newer events through the store, with no live subscription of their own (decision 0005).

### 5.3 Storage and cache

- SQLite (via a thin wrapper, GRDB.swift or direct `sqlite3`; **Decision** in section 10) in the app's container. Raw event JSON + extracted columns (id, pubkey, kind, created_at) + tag index table for `e`/`p`/`t`/`a`/`q`.
- Shared event table across accounts (events are public and identical); per-account tables for read markers and reading anchors, coverage, a DMs plaintext cache (a derivation, rebuilt by decrypting again; encrypted at rest with a per-account key from the Keychain), and mute state. No timeline is stored: a timeline is materialized from the store by its definition, and restore keeps only the anchor and the read marker (decision 0005).
- Coverage instead of a gap table (decision 0002, "Sync, coverage and gaps"): every REQ sent records its filter shape (the filter without `since`/`until`/`limit`) and, after EOSE, the completed range per relay; a live stream records the span it was served without interruption, up to the last message heard from the relay (owner decision 2026-12-13). A range is complete only on a NIP-67 `finish` hint, or when a page brings nothing new **and** one more request with `until` = oldest − 1 s brings nothing; fewer events than `limit`, a timeout or CLOSED never prove it. Coverage is judged per author, so a new follow fetches only the delta. Gaps are derived per timeline from coverage: a range where a followed author is not covered by any usable route shows a gap row (UX-3), and a temporary outage keeps it; the rows are derived on every launch from the stored coverage, from the window's start or, below it, from the author's oldest stored coverage within 7 days, so a row not yet loaded survives a relaunch, except a row below the author's oldest stored coverage once the window no longer reaches it (owner decision 2026-12-13, decision 0002); authors whose routes cannot serve the account are listed in relay diagnostics instead. The gap row's look and load direction were decided by the owner (M2b-0u) and built in M2b-6c (decision 0002, "Gap load").
- Per-account settings (M2b-5b: the sync settings) are stored in their own `account_settings` table, outside the event tables (decision 0002, "Settings").
- `event_seen` records which relay sent an event; it is a hint, not proof, and the rows of events no longer stored are swept in the retention slot (M2b-5b). Muted events stay in the store (the materialiser applies the verdict), so unmuting needs no refetch.
- Retention: keep followed authors' events for N days, everything referenced by visible rows, own events forever, deletion requests (kind 5) forever; periodic compaction on app background; evicting events shrinks coverage to match. Target DB size cap configurable.
- Replaceable events (kinds 0, 3, 10000-19999, 30000-39999) store only the newest by `created_at` per (pubkey, kind, d-tag).

### 5.4 Writing

- Optimistic send (PROPOSED, pending owner): a signed event goes to the Store as "pending" and shows immediately; it becomes "sent" after at least one `OK true` from a write relay. Failures are visible and retryable.
- Replaceable list updates (contacts kind 3, mutes kind 10000, relays kind 10002): fetch the newest version from the account's write relays before modifying; refuse to publish if we cannot confirm we hold the latest (prevents wiping someone's follow list — a classic Nostr client bug).

### 5.5 Signer abstraction

```swift
protocol Signer: Sendable {
  var publicKey: PublicKey { get async }
  func sign(_ draft: UnsignedEvent) async throws -> SignedEvent
  func nip44Encrypt(_ plaintext: String, to: PublicKey) async throws -> String
  func nip44Decrypt(_ ciphertext: String, from: PublicKey) async throws -> String
  func nip04Decrypt(_ ciphertext: String, from: PublicKey) async throws -> String
}
```

- **LocalKeySigner:** the private key is stored as a Keychain generic password item, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, not synchronised to iCloud, one item per account. Optional "require Face ID to sign" uses an access control flag (`.userPresence`). Key material is loaded only for the duration of an operation. Import via `nsec`/hex; generate new keys; export only behind an explicit confirmation.
- **RemoteSigner (NIP-46):** bunker URL and `nostrconnect://` QR/deep link. Client keypair per account in the Keychain. Uses NIP-44 for the transport. Protocol points the implementation must cover:
  - `remote-signer-pubkey` and `user-pubkey` are different keys; call `get_public_key` after `connect` and use its answer as the account pubkey.
  - For `nostrconnect://`, generate a random `secret` and accept only a `connect` response that returns it.
  - Handle `auth_url` responses by opening the URL (in-app browser) and waiting for the real response.
  - Send `switch_relays` after connecting and follow the relays the signer returns.
  - Bunker relays may be down: show the signer's relays and allow re-pairing. Requests are queued and timed out; the UI shows "waiting for signer" states. On iOS the connection lives only while the app is in the foreground; reconnect on activation. Batch decrypts (DMs, private mutes) are slow over NIP-46, so they are cached once decrypted.
- NIP-46 signers must support `nip44_encrypt`/`nip44_decrypt`, or NIP-17 DMs and private mutes are unavailable for that account; the UI says so instead of failing silently.
- **Keychain access group:** the owner uses a free personal team (D18), so the app uses its default keychain access group and adds no keychain-sharing or App Group entitlements. No app extension shares keys or data in v1. If a paid account is added later, moving items to a shared access group is a planned migration (read from the old group, write to the new one, delete the old item), tested before release. Items are `ThisDeviceOnly` and keyed by account pubkey. Nothing secret goes into UserDefaults, SQLite or logs.
- Read-only accounts (npub only) are supported for free by the same abstraction (signer = nil).
- **Decision (owner): default key handling.** Options: (1) NIP-46 first, local key as an "advanced" option; (2) local key first with Keychain, NIP-46 as an alternative; (3) equal choice on onboarding. Recommendation: (3) with clear copy, because many users already have an `nsec` and iOS has no NIP-55 style signer app ecosystem; NIP-46 bunkers (e.g. nsec.app, Amber via relay) work but add latency.

### 5.6 Multiple accounts

- Account registry stores pubkey, signer type, display cache, and per-account settings. Per-account relay lists, mutes, timelines, read markers.
- Only the active account keeps live subscriptions; inactive accounts keep a lightweight mentions subscription for unread badges (capped). Gift-wrapped DMs for inactive NIP-46 accounts are fetched but not decrypted until that account is opened, because each decrypt is a remote signer round trip; local-key accounts decrypt in the background as usual.
- Switching accounts is a Store query plus subscription swap; no relaunch. Fast switching is required (UX-5); where the switcher lives is PROPOSED, pending owner (section 4.4).

### 5.7 Sync and modes

- **First load** of a timeline: the first frame comes from the Store; the network fills in. Local and network completion are separate signals.
- **Resume** (foreground, relaunch): live REQs restart from the synced range. On every resume, each route fetches its newest page only; if the completeness checks of that page do not reach the previous coverage, a gap row covers the rest, loaded on demand; the reading position is untouched (owner decision S2, applied to every resume in M2b).
- **Gap fill** (UX-3): backfill pages for the gap's range per relay until the range is complete or the relay stalls. A fill that stops because a relay went away or silent, or because the app paused, keeps the pages that ended with EOSE; a tap on the gap row loads from the newer side with the row in the lower half of the screen, and the post being read above it does not move, or with the row in the upper half a slice from the older side, applied in one batch, and the post being read below it does not move (decision 0002, "Gap load"). After a return on a path that is neither expensive nor constrained, outside mobile data mode, the sync loads the gap rows of the 24 hours before it itself, newest first, up to 1,000 posts per absence (the time since the previous return), nothing older than those 24 hours (older parts stay gap rows for a tap), leaving rows on screen to the user (owner decision 2026-12-13, decision 0002 "Backfill after an absence").
- **Sync shell** (M2b-5b, decision 0002 "Sync shell"): one `Sync` actor per account runs discovery and the home sync over the pool and the store, serializes retention with paging and ingest, and publishes discovery progress, the plan, per-relay diagnostics, notes and gaps for the app. The app (M2b-5c) keeps one store per account, follows the lifecycle and the network path, sets mobile data mode from the path or the setting (automatic, on, off), and shows the entry screen, the settings and relay diagnostics. Since M2b-6b part 2 the Home tab shows the home timeline (store reads off the main actor, pull-to-refresh running the sync's resume); the sync status is the first section of relay diagnostics, and a sync problem shows in a banner over the bottom of the timeline. Since M2b-L a launch shows Home from the stored discovery result at once and runs discovery again in the background, swapping in a result that differs (decision 0002 "Launch from the stored discovery snapshot").
- **NIP-77 (Negentropy), M2c** (owner decisions R4, R5): our own multi-round implementation, used for resume and gap verification on relays where a probe shows support (NIP-11 is not trusted for this); the REQ path always remains. Filters name their kinds and never match DM kinds.
- **Modes, in v1** (owner decisions R7-R9, R14): outbox reading is the default. "Own relays" mode (the owner's "10003 mode") reads only from the account's own kind 10002 read relays (marked `read` or unmarked) and says in settings that authors who never publish there are not shown. Mobile data mode turns on automatically on a constrained or expensive network path, or by hand, and lowers the relay budget, stops media and link-preview autoload (tap to load, same reserved box), fetches fewer kinds and smaller pages, and reuses cached profiles. Authors left out by the budget or the mode appear in relay diagnostics, not as gaps.

## 6. Mute filters

Two layers:

1. **NIP-51 mute list (kind 10000)**: pubkeys, words, hashtags, event threads; public tags and private (NIP-44 encrypted content, NIP-04 accepted on read for older clients, detected by the `iv` suffix) items. Synced across clients.
2. **Local filters (not published)**: required by the owner (UX-4): users, words, hashtags, regex, and timed mutes (e.g. 1 day / 1 week / forever). Words and hashtags that the NIP-51 list can hold are synced through it; regex and timed mutes have no standard NIP-51 form and are stored per account in the store as an account settings entry, compiled with the kind 10000 items into one mute predicate (decision 0005). Extra kinds (client tag, event kind, "mute reposts from", per-timeline scope) are PROPOSED, pending owner.

The mute engine is a pure function `(Event, Context) -> MuteVerdict` in `Accounts`. The timeline materialiser applies it when a window is built and to every event a row draws (so a new mute takes effect on content already stored, and unread counts, which count the materialized window, leave muted posts out); a verdict computed at ingest for notifications is never stored, and a mute never rewrites or deletes stored events (decision 0005). It is unit-tested heavily. Mutes apply to reposts/quotes of muted content and to replies inside threads (owner decision 2026-12-12: in a thread and on a muted author's profile, muted posts show as fixed-height collapsed rows with tap to show; everywhere else they are left out).

**Decision (owner):** whether local filters may be published as private items in the NIP-51 list for cross-device sync (non-standard tags) or stay device-local in v1. Recommendation: device-local in v1; standard NIP-51 items are synced.

## 7. Direct messages — **Decision**

| | NIP-17 (NIP-44 + NIP-59: rumor kind 14 → seal kind 13 → gift wrap kind 1059; relays from kind 10050) | NIP-04 (kind 4) |
| --- | --- | --- |
| Status | Current recommended DM standard | Marked unrecommended/deprecated in the NIPs repo |
| Metadata privacy | Hides sender, content and real timing (randomised `created_at`); the recipient is visible to relays through the wrap's `p` tag | Leaks sender, recipient and timing |
| Crypto | NIP-44 v2 (audited) | AES-CBC without authentication |
| Interop | Supported by the major current clients | Still found in older clients and history |
| Cost | Fetching gift wraps for a pubkey, decrypt each (slow over NIP-46) | Simple |

**Recommendation:** NIP-17 for sending and receiving. NIP-04: read-only for existing history, no sending in v1.

NIP-17 flow: the message is an unsigned rumor (kind 14) → sealed (kind 13, NIP-44 encrypted, signed by the user) → gift-wrapped (kind 1059, NIP-44 encrypted, signed by a fresh random key) once per recipient and once more to the sender (self-copy, so the sender's other devices see it). Wraps go to each recipient's kind 10050 relays; if a recipient has no kind 10050 list, the app does not send and says why. On receive, unwrap, unseal and reject the message unless the seal's pubkey equals the rumor's pubkey (otherwise anyone could impersonate a sender).

PROPOSED, pending owner: labelling legacy NIP-04 threads as less private; offering to publish a kind 10050 list during onboarding; a "message requests" inbox for DMs from people the user does not follow (anyone can gift-wrap a message to anyone, so spam needs a place to go).

Notifications: there is no push server in v1 (no paid services). iOS allows no long-lived WebSocket in the background, and Background App Refresh runs when the OS decides (minutes to hours). So DMs and mentions arrive when the app is open, plus best-effort refresh. **Decision (owner, D10):** recommendation is to accept this limit for v1 and decide on a push relay or notification service later. Push notifications also need a paid Apple account, which the owner does not have (D18).

## 8. Zaps — **Decision**

Flow (NIP-57): resolve recipient `lud16`/`lud06` → LNURL-pay endpoint → check `allowsNostr` and `nostrPubkey` → build and sign zap request (kind 9734, always with an `amount` tag in millisats, because Appendix F checks the amount only when the tag is present) → request invoice with the zap request → pay the BOLT11 invoice → fetch the zap receipt (kind 9735) from the relays listed in the zap request's required `relays` tag (the sender's read relays plus the recipient's NIP-65 read relays, capped).

Receipt validation (NIP-57 Appendix F), all required before a zap is counted or shown:
- the receipt's pubkey equals the recipient's LNURL `nostrPubkey`;
- the receipt's `bolt11` invoice amount equals the zap request's `amount` tag;
- SHA-256 of the receipt's `description` (the zap request JSON) equals the invoice's description hash;
- the embedded zap request is a valid signed kind 9734 whose `lnurl` tag (when present) matches the recipient's LNURL.

Zap splits (Appendix G `zap` tags) are out of v1.

Paying the invoice:

| Option | For | Against |
| --- | --- | --- |
| A. NWC (NIP-47) | One-tap zaps in-app; works with many wallets (Alby Hub, Coinos, Primal, etc.) | Connection secret is a spending credential: Keychain storage, budget limits shown to the user |
| B. External wallet via `lightning:` URL | Zero credential handling | Leaves the app per zap; slow; no confirmation flow back |
| C. Both: NWC if connected, else external wallet | Best UX with a fallback | More UI states |

**Recommendation: C**, with all zap UI behind a feature flag so it can be switched off without a code change. A smaller alternative is B first and NWC in v1.x. The NWC connection string is stored in the Keychain per account and never logged. NWC supports both encryption modes the wallet advertises in its info event `encryption` tag: `nip44_v2` preferred, `nip04` as fallback. PROPOSED, pending owner: per-zap amount presets and a confirmation above a user-set amount.

App Store note: in 2023 Apple told Damus that zaps on posts break guideline 3.1.1 (tips tied to digital content must use in-app purchase); Apple's current stance has not been re-checked. This plan ships nothing to the App Store in v1; the owner should revisit before any distribution.

## 9. Milestones

| M | Content | Exit criteria |
| --- | --- | --- |
| M0 | Skeleton: app + test targets, local package, lint/format, CI | Builds, launches on iOS 26.5 simulator, CI green |
| M1 | Timeline row-stability spike (section 4.5 d), before any feature work. NostrKit + NostrCrypto (events, NIP-19, BIP-340, NIP-44 vectors) may run in parallel because they touch no UI | Anchor probe passes for the chosen implementation over all seeds (V1-7) in simulator CI, and the hitch test passes on the owner's iPhone (manual run); spike report and UIKit decision in `docs/decisions/`. Outcome: the spike report and the UIKit decision are recorded; by owner decision (2026-12-07) M1 closes with the strict gate not yet green, and the all-seeds gate moves to the start of M2 (section 4.5 d). NostrKit and NostrCrypto were not built in M1: BIP-340 and NIP-19 vectors move to M2b-1, NIP-44 vectors to M4, the first milestone that decrypts (private mute items) |
| M2 | Fix the three open review items (section 4.5 d), with the deterministic tier green in CI and the local live gate 20/20 under the strict checker (done 2026-12-07, decision 0001 "M2"). The rest of the former M2 scope is M2b | Done |
| M2b | Read-only account (npub) with a home timeline from real relays on the M1 container, in steps that are each one pull request (decision 0002, "M2b breakdown"): M2b-0 plan and decisions; M2b-0u UX proposals for the owner; M2b-1 NostrKit and NostrCrypto verification; M2b-1a anchor rule and extended hold; M2b-2 RelayCore, FakeRelay and the world loop; M2b-3 RelayPool shell; M2b-4 Store; M2b-5 Sync and the read-only account; M2b-6a container on a timeline source with the late insert policy; M2b-6b real data in the container; M2b-6c resume position (UX-2) and gap load-more (UX-3); M2b-R resolvers; M2b-7 profiles, threads, NIP-05, reorderable tabs (UX-6) | Deterministic checks in CI for V1-2 and V1-7 (simulation with the real-data workload, world-loop scenarios, vectors), blocking; `make gate-local` 20/20 for every step that touches the timeline; V1-1 timings on the owner's iPhone (manual run) |
| M2c | NIP-77 (own Negentropy), mobile data mode, own-relays mode; may run in parallel with M3 and finishes before M8 | The same store with and without NIP-77 in world-loop scenarios; Negentropy fixtures from the reference implementation |
| M3 | LocalKeySigner, compose/post/reply/repost/react, follow, NIP-65 editor, outbox writes, swipe actions (UX-1) and long-press quick actions (UX-7) | Events accepted by relays; contact list safety test |
| M4 | Multiple accounts with fast switching (UX-5), NIP-51 mute list + fine-grained local mutes (UX-4) | V1-3, V1-4 |
| M5 | NIP-46 RemoteSigner | Bunker and nostrconnect flows against at least two signers chosen at M5 start; `get_public_key`, `secret` check, `auth_url` and `switch_relays` covered by tests |
| M6 | DMs (NIP-17, NIP-04 read) | V1-6 interop with two other clients; seal/rumor pubkey check tested |
| M7 | Zaps (NIP-57 + NWC + external wallet) | Appendix F validation unit tests; zap receipt round trip on mainnet with small amounts paid by the owner's own wallet, owner approval required |
| M8 | Polish: gesture tuning, haptics, accessibility, performance pass | Accessibility audit, Instruments traces |

M5-M7 can run in parallel after M4 since they touch separate modules.

## 10. Other decisions for the owner

Owner, 2026-12-06: the recommendations below are accepted as written, except D18 (free personal team) and D8 (public repository), which are updated in place.

| # | Question | Options | Recommendation |
| --- | --- | --- | --- |
| D1 | Indentation | 2 spaces (swift-format default) / 4 spaces (Xcode default, Apple sample code) | 2 spaces (current default in the skeleton) |
| D2 | Nostr library | A / B / C (section 5.1) | B |
| D3 | DM NIP | NIP-17 only / NIP-17 + NIP-04 read / both send | NIP-17 + NIP-04 read-only |
| D4 | Zap wallet | NWC / external / both | Both |
| D5 | Key handling default | NIP-46 first / local first / equal | Equal choice at onboarding |
| D6 | SQLite access | GRDB.swift (mature, MIT, observation built in) / own thin `sqlite3` wrapper / SwiftData | GRDB.swift; SwiftData lacks the control over indexes and batch writes the timeline needs |
| D7 | secp256k1 | `swift-secp256k1` (21-DOT-DEV, wraps libsecp256k1) / vendored libsecp256k1 | `swift-secp256k1` |
| D8 | CI cost | Decided: the repository is public, and GitHub-hosted runners (macOS included) are free for public repositories | Run the full CI (lint, package tests, app build and tests) on every pull request and push to `main`, except that a pull request into `main` that changes only documentation (`docs/`, or Markdown outside the code folders) runs lint only (pushes to `main` still run everything); keep timeouts and cancel superseded runs so failures surface fast, not to save minutes. Linux jobs for the pure-Swift package stay an option for speed |
| D9 | Bundle id | `io.github.ikuradon.astrenza` placeholder | Owner to confirm before any signing |
| D10 | Background delivery | Accept foreground-only DMs/mentions in v1 / plan a push service | Accept for v1 (section 7) |
| D11 | Local mute filters sync | Device-local / private NIP-51 items | Device-local in v1 (section 6) |
| D12 | Default bootstrap relays | Owner's list / proposal in M2 | Decided 2026-12-08 (R10): yabu.me, relay-jp.nostr.wirednet.jp, r.kojira.io, relay.damus.io, nos.lol, relay.primal.net, purplepag.es; directory.yabu.me added as a second index after S1 (section 5.2) |
| D13 | Exact gesture mapping and visuals for UX-1 to UX-7, plus other items marked PROPOSED | Proposals in sections 4.4, 5.4, 6, 7, 8 | Owner reviews before M2 UI work starts; what M2b shows is proposed in M2b-0u |
| D14 | Search | Out of v1 / NIP-50 search against relays that support it / local search of the store only | Local store search + NIP-50 on relays that advertise it (NIP-11) |
| D15 | Media upload | Out of v1 (paste URLs only) / NIP-96 or Blossom to a free server the user picks | Out of v1; avoids choosing or paying for a provider |
| D16 | Deletion (NIP-09 kind 5) | In v1 / out | In v1: small, and users expect to delete their own posts |
| D17 | Relay connections across accounts | Shared socket per relay / per account | Per account (section 5.2) |
| D18 | Apple developer account | Decided: free personal team, no paid account | Simulator first: CI and all automated tests run on the simulator. Device runs are manual installs from Xcode, which expire after a few days and must be reinstalled. No App Groups, keychain sharing, push notifications or other capabilities that need a paid account; no app extensions in v1. Nothing is distributed (no TestFlight or App Store) |

Decided 2026-12-07/08 before M2b (R1-R14, S1-S4) and recorded in `docs/decisions/0002-m2b-core-sync-and-timeline-policies.md`: sans-I/O core (R1), Linux CI for pure targets (R2), own test clock (R3), NIP-77 in M2c with our own implementation (R4, R5), the anchor rule (R6), mobile data mode (R7), own-relays mode, which is also the "10003 mode" (R8, R9), bootstrap relays (R10), late inserts and removals in the visible range (R11), synthetic test data only (R12), AUTH policy (R13, S3), modes in v1 and M2c beside M3 (R14), the outbox relay budget (S1) and resume after a long absence (S2).

## 11. Risks

| Risk | Impact | Mitigation |
| --- | --- | --- |
| Rows change height after async resolve and the timeline jumps (failed 10+ times in a previous attempt) | Core UX; hard requirement TL-1 | Section 4.5: reserved layout, anchor compensation, batched resolves, M1 spike with an automated 1 pt check before feature work; deterministic regression tests in CI and the live gate locally before every timeline pull request |
| Crypto bugs in own implementation | Security, interop | Official test vectors, fuzz round trips, interop tests with other clients; option to swap in rust-nostr for crypto only |
| Outbox model connects to too many relays | Battery, data, speed | Relay set cover with a cap, health scoring |
| Overwriting kind 3 / 10000 / 10002 with stale data | Users lose follows/mutes | Fetch-before-write guard (5.4) and tests |
| NIP-46 latency and iOS background suspension | Slow or failed signing | Foreground-only connection, queue with timeouts, decrypt cache |
| DMs without push | Missed messages | Clear UX; background refresh best-effort; push service is a later decision |
| Store growth | Disk, launch time | Retention policy and compaction |
| Keychain access group changed after release | Every key needs migrating | Default app access group under D18; a later move to a shared group is a tested migration (section 5.5) |
| GitHub Actions macOS runner may not carry Xcode 27 or the iOS 26.5 simulator | CI red for tooling, not code | CI selects Xcode and simulator dynamically and prints what it found; project avoids Xcode-27-only project features |
| App Store policy on zaps | Distribution | Out of scope for v1; revisit before any distribution |
| Free personal team only (D18) | Device installs expire after a few days; capabilities that need a paid account are unavailable; device performance is checked by hand, not in CI | Simulator-first testing in CI; manual device runs for timing criteria; design avoids paid-only capabilities |
| DM spam (anyone can gift-wrap to anyone) | Noisy inbox | Message requests for non-follows (PROPOSED), mutes apply to DMs |
| NWC secret leaked from a compromised device | Wallet funds spent up to the connection's budget | Keychain `ThisDeviceOnly`, recommend wallet-side budgets, easy revoke |
| NIP-46 bunker relays unavailable | Cannot sign | Show signer relays, `switch_relays`, re-pair flow |
| WebSocket message size and OS connection limits | Dropped events | Raise max message size, cap sockets (5.2) |
| Relays cap results silently, and EOSE or a short page does not mean a range is complete | Posts missing without a gap row | Completeness rule and per-author coverage (5.3); fake relay with silent caps and same-second ties in the deterministic tier |
| Late events from many relays sort into the visible range | Visible posts move | Late inserts and removals on screen wait (R11, 4.5 b), with their own simulation and `gate-local` workloads |

## 12. Working agreements

- Formatting: `xcrun swift-format` (config in `.swift-format`), SwiftLint (`.swiftlint.yml`), both strict in CI.
- Tests: Swift Testing. Protocol and crypto code lives in the package and is tested on macOS without a simulator.
- Each UIKit use and each new dependency gets a short record in `docs/decisions/`.
- CI tests must give the same verdict on every run, whatever the runner's speed. Timing-dependent checks run locally or on a device. A pull request that touches the timeline runs `make gate-local` and puts its summary in the description.
- Deterministic tests never wait on wall time: state machines take time as an input, multi-component scenarios run in the single-threaded world loop, quiescence is explicit, and a hang fails at a generous cap.
- Test data is synthetic (R12): throwaway identities and synthetic, re-signed content only, checked by a scrub check in CI. No real account, key, public key or follow graph of the owner goes into the repository. Official specification vectors are exempt.
- Commits and PRs are written as if public: no host names, local paths or internal details.
