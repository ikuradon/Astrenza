# 0002: M2b core layering, sync and timeline policies

Status: accepted (owner decisions 2026-12-07 and 2026-12-08).
Date: 2026-12-08. Milestone M2b (plan section 9). Changes plan sections 3, 4.1, 4.5, 5.2, 5.3, 5.7 (new), 9, 10 and 12.

## Owner requirement (verbatim)

> HARD requirement: timeline rows change height after async resolve. Owner, with emphasis: in the previous attempt this failed 10+ times. Timeline row heights change after the row is shown, because data resolves later (author profile/name/avatar, NIP-05, custom emoji, images and video, link previews, quoted/referenced notes, reactions/zap counts, mute evaluation). Treat this as a first-class architecture concern, not polish. Required in the plan and proven early: (a) layout policy that reserves space up front where possible (fixed avatar/name line; media boxes sized from NIP-92 imeta dim or a fixed aspect before load; fixed-height link-preview and quote placeholders) and states which parts can still grow; (b) scroll anchoring: when any row above or inside the viewport changes height, the post the user is reading must not move (and reading-position restore must land exactly); also while new posts are inserted at the top and during gap load-more; (c) batching of resolves so heights settle without visible jumping or scroll stutter. (d) A spike milestone BEFORE feature work: a timeline prototype with synthetic delayed resolves (random delays, random height growth, inserts at top) plus an automated check that the anchored post stays within 1pt and scrolling stays smooth. Evaluate SwiftUI (ScrollView/List with scrollPosition anchoring) against UICollectionView with offset compensation in this spike; if SwiftUI cannot pass, that is the justified UIKit exception the owner allowed.

## Context

Before building M2 beyond the timeline container (relay pool, store, read-only account, home timeline, resume position, gap load-more, tabs, profiles, threads, NIP-05), the design was researched (rx-nostr's transport model, NIP-01/11/42/65/67/77, relay behaviour probed on 2026-12-07) and eleven existing clients and libraries were surveyed for what to adopt and what to avoid (NDK, Damus, Amethyst, Streets (eyemono-moe/streets), nostter, lumilumi, Primal, Coracle/welshman, noStrudel/applesauce, Nostur, Nos). No code was copied; GPL, AGPL and MPL projects were read for ideas only. The owner decided every open item below.

Two corrections to the plan came out of the research: `NostrKit` and `NostrCrypto` do not exist yet (plan section 9 said the M1 vectors pass; the M1 work did not include them), and decision 0001 left the anchor rule for a tall row with a sliver of the next row open.

## Decisions

### Core and testing

| # | Decision |
| --- | --- |
| R1 | **Sans-I/O core in thin actor shells.** Every decision (connection lifecycle, backoff, REQ planning, completeness, coverage, gaps, resolver batching) is a pure state machine `(state, input, now) -> (state, [command])`. Actors only own sockets, the database and timers, feed inputs in arrival order and execute commands. Targets as in plan section 3 (`NostrKit`, `NostrCrypto`, `Negentropy`, `RelayCore`, `RelayPool`, `Store`, `SyncCore`, `Sync`, `Resolvers`, `Timeline`, `Accounts`, `FakeRelay`). Each piece of state has exactly one owner. |
| R2 | **Linux CI job, blocking, for the pure targets** (`NostrKit`, `NostrCrypto`, `Negentropy`, `RelayCore`, `SyncCore`, `FakeRelay`): an Apple-only import in a pure target fails the build. `Store` (GRDB) and the shells stay macOS-tested. |
| R3 | **Own test clock** (`ManualClock` and a `TimerDriver` protocol); no clock dependency. |
| R12 | **Synthetic test data only.** Fixtures and recorded relay traces in the repository use throwaway identities and synthetic, re-signed content and pass a scrub check before commit. The owner's account, keys, public key and follow graph never enter the repository. |

Deterministic-tier harness rules (part of R1): seeded multi-component scenarios run in one single-threaded "world loop" that owns virtual time and the message queue (no actor shells, task groups or database observation inside it; the store is an in-memory database written by the loop); shell tests assert order-independent outcomes only; quiescence is explicit (`drain()`, "await N registered sleepers" before advancing the clock); no test waits on wall time, and a hang fails at a generous cap.

### Transport (RelayCore, RelayPool)

Adopted from rx-nostr's model (ideas only) and the survey:

- Connections: **keep** for the account's own relays, **lazy** (closed after an idle grace) for outbox and discovery relays; everything closes on background and reconnects on foreground. Close code 4000: no reconnect.
- Reconnect: capped exponential backoff with jitter (1 s to 30 s, ±20 %), seeded in tests; immediate retry on a network path change. The backoff resets only after a connection proved healthy (open 30-60 s and answered EVENT, EOSE or OK), not on open. If most relays fail at once, the cause is our network: backoffs reset when the path returns. Relay health suppression after sustained failure (5 min growing to 1 h), with reconnects continuing under suppression.
- Drop detection: WebSocket ping (120 s interval) with a timeout, and after resume a dead-socket probe (a REQ that matches nothing, closed when no answer arrives in 10 s).
- Requests: live (`stream`) and one-shot (`fetch`, ended by EOSE) never share a REQ. A REQ queue respects NIP-11 `max_subscriptions` (default 10 when absent) and releases a slot only after CLOSE. Batching windows have an at-least delay and an uncancellable at-most bound; lookups (kind 0, kind 10002, quoted ids) are merged into `authors`/`ids` unions and deduplicated in flight. Filters are chunked by `max_message_length` and a relay's `max_filters` when advertised, clamped to `max_limit`; authors are sorted so a filter has a stable identity; home filters are split into kind classes so one busy kind cannot starve the others.
- Limits are also learned from refusals: a concurrency ladder on "too many subscriptions", a rate ladder on `rate-limited` (honouring its delay), a per-filter memory that stops replaying a filter a relay keeps closing, and relay classes ("search-only", "write-only") that leave read plans. Learned limits persist per relay.
- EOSE idle timeout counts only relay progress (10-15 s on mobile) and pauses while our own handler runs. A timed-out page is partial and never marks a range complete.
- Messages from one connection are processed in wire order, so EOSE never overtakes the EVENTs before it (tested with the fake relay).
- `NOTICE` is handled explicitly: surfaced in relay diagnostics, and a NOTICE that names a request we sent ends that request as refused instead of waiting for a timeout.
- `CLOSED` reasons: `auth-required` goes to the AUTH state machine; `rate-limited` backs off that message type; other reasons go to diagnostics without blind retry.
- Filters always name their kinds. NEG-* and COUNT filters never match DM kinds (4, 1059): relays reject them (yabu.me since 2026-12-08, also for filters without `kinds`).
- `URLSessionWebSocketTask` maximum message size is raised; the HTTP upgrade identifies the app in `User-Agent`.
- Events are verified once even when several relays send them (deduplicated before verification), in batches off the main actor. Every event is verified; no sampling.

### AUTH (NIP-42)

| # | Decision |
| --- | --- |
| R13 | The account's own NIP-65 relays (and its DM relays later) authenticate automatically. Any other relay asks the user first and remembers the answer per relay and account. |
| S3 | AUTH is answered only after a relay refuses a request with `auth-required`, never just because it sent a challenge. Messages are held while AUTH runs and replayed once after it (an explicit buffering state). A silent re-authentication after an `auth-required` refusal on an already allowed relay is separate from a first challenge, which may ask. |

Read-only npub accounts (M2b) have no signer, so AUTH cannot complete: the state machine is built and tested in M2b and becomes active with the signer in M3. Relays that require AUTH for reading are skipped for read-only accounts and listed in relay diagnostics.

### Sync, coverage and gaps (SyncCore, Store)

- **Completeness.** Fewer events than `limit` does not prove a range complete. A range of one relay is complete only on a NIP-67 `finish` hint, or when paging with `until` = the oldest received (inclusive, deduplicated) returns nothing new **and** a follow-up request with `until` = oldest − 1 s returns nothing. NIP-67 `more` and `auth` hints never mean complete. A second holding more events than the relay's cap stays partial and is reported in diagnostics. A completed interval is recorded per relay and filter shape and merged into coverage only after EOSE (never after CLOSED or a timeout).
- **Coverage per author.** Each REQ actually sent records its filter shape (the filter without `since`/`until`/`limit`: authors and kinds). Coverage is judged per author: an author is covered on a relay for a range if a complete coverage row of that relay has a filter shape that covers the author and kinds. A new follow or a changed kind 10002 fetches only the delta; other authors' ranges stay. The ids at a boundary second are kept so same-second events are neither lost nor fetched forever.
- **Paging per relay.** Each relay pages on its own and reports "done" or "stalled" (auth, unreachable, silent). The safe `until` across relays is the newest of each relay's own oldest event, so a relay that returned fewer than `limit` is never skipped by another relay's older event; in the newer direction no cursor moves past a relay that filled `limit`.
- **Gaps.** An author is covered for a range if any relay routed for that author completed it. A gap row is shown for a range where a followed author is not covered, unless every route for that author cannot serve this account (AUTH without a signer, paid, outside the relay budget, or dead for a long period). Temporary unreachability (offline, suppression, transient errors) keeps the gap row. Authors whose routes cannot serve the account are listed in relay diagnostics instead, and become gaps again when a route becomes usable.
- **Live REQ after reconnect** uses `since` = the upper end of the range synced for that relay minus an overlap (60 s), not the newest stored `created_at`; `created_at` more than a small skew in the future is clamped.
- **Resume after a long absence (S2):** fetch the newest page per route (bounded by `max_limit` and a time budget) and show a gap row from that page down to the previous coverage, loaded on demand. The reading position is untouched.
- **Store.** Shared events with raw JSON; `event_seen` (event, relay); per-account filter shapes, coverage, read markers and the anchor. Muted events are kept in the store and the verdict is applied by the materializer, so unmute needs no refetch. Deletion requests (kind 5) are kept forever, even when retention evicts their targets. Retention that evicts events shrinks coverage to match. The first frame comes from the store; local and network completion are separate signals.

### Outbox, relays and modes

| # | Decision |
| --- | --- |
| R10 | **Default bootstrap relays:** yabu.me, relay-jp.nostr.wirednet.jp, r.kojira.io, relay.damus.io, nos.lol, relay.primal.net, purplepag.es (at least one non-Japanese relay stays in the defaults). They are used for discovery only: kind 10002, 3 and 0 of a newly entered npub, followees' kind 10002 through the purplepag.es index, a fallback for authors without kind 10002, and links without relay hints. They are not used for normal outbox reads or for writes. The user can edit the list in settings. |
| S1 | **Outbox relay budget is a setting:** default 20 relays, 8 in mobile data mode, each followed author read from 2 relays where possible (greedy set cover under the budget), a smaller budget for resume bursts. Relay diagnostics shows the share of follows covered. Before the default is fixed, coverage is measured locally in M2b-5 on a real follow list chosen with the owner; only the resulting numbers are recorded, no data is committed. |
| R7 | **Mobile data mode:** automatic when iOS reports the network path as constrained (Low Data Mode) or expensive, plus a manual setting (auto / on / off). It lowers the relay budget, does not autoload media or link previews (tap to load), fetches fewer kinds and smaller pages, and does not refetch cached profiles. Placeholders keep their exact reserved size, so switching modes or tapping to load never changes a row's height. The settings screen shows the cost of each option. |
| R8, R9 | **Own-relays mode** beside the outbox model: read everything only from the account's own kind 10002 relays. This is also what the owner calls "10003 mode". The settings screen says that authors who never publish to those relays are not shown. Authors outside the relay budget or the chosen mode are listed in relay diagnostics, not as gaps. |
| R4, R5 | **NIP-77 (Negentropy) in M2c**, after REQ sync works: our own multi-round implementation (fingerprint mode included, not just one round of id lists), checked against fixtures from the reference implementation. Support is probed per relay (NIP-11 is wrong in both directions) and cached; the REQ path always stays. `NEG-ERR` (`blocked`) and `CLOSED` are treated as signals to retry or narrow the window, not as permanent; ids are deduplicated across rounds and fetched in small chunks (about 50 per `REQ {ids}`); a relay's sync cap learned from a refusal is persisted. The live REQ starts at the reconciliation start time. |
| R14 | The modes are in v1. M2c may run in parallel with M3 and finishes before M8. |

### Timeline

| # | Decision |
| --- | --- |
| R6 | **Anchor rule.** The ruler is the top edge of the visible area. The row that contains the ruler is the top anchor while it is more than half visible: its visible part below the ruler is more than half of its own height, or more than half of the viewport height (so a post taller than the screen that fills most of it stays the anchor). Otherwise the next row is the anchor. This replaces the rule "first row whose top is at or below the ruler" in the picker, the container, the probe, the simulation and the restore, which change together, with one test per failure case: a tall post filling the screen with a sliver of the next row visible, and a top row scrolled almost past. |
| R11 | **Late inserts and removals inside the visible range** (multi-relay merge, backfill overlapping the viewport, a deletion, a late mute verdict on a new event): an insert or removal whose position is outside the viewport applies at once with anchor compensation. One whose position is on screen, including between a partly visible top row and the anchor, waits until that position is off screen, the user pulls to refresh, or the user taps the "N new"/"N more" indicator. No visible post moves without a user action. |
| Hold | **Everything that moves rows waits during momentum** (extends decision 0001): while the list decelerates, all height changes, top inserts, gap loads and the R11 inserts and removals wait and apply, compensated, in the first frame after the list stops or a touch begins. The only exception is a row measured for the first time just before it scrolls into view, which must have its height before it shows; measuring ahead keeps this rare. |
| Media | Images, video and link previews always render inside their fixed reserved boxes (plan 4.5 a): NIP-92 `dim`, else 4:3 images and 16:9 video, aspect-fill. A loaded image never resizes its box, and a cached image size is never used to choose a box. |

Also adopted for the timeline: resolves (profiles, quotes, emoji), not only measurement, are prefetched for rows within a few screens of the viewport; paging prefetch stops while rows are buffered and not yet shown, and an older page is released when the window is loaded from the fastest route or after a deadline, so older rows never trickle into the visible range; no animation for inserts, removals or height changes while scrolling; debug builds keep a jump log per batch (anchor id, offset, content height, reason); the "N new" indicator is pure state (count set at arrival, falling as the user reads up). Its look and the other visuals are proposals the owner reviews before M2b-6c (plan D13).

### Not adopted

- Holding a row until its parent, quote or repost target resolves: the fixed placeholder and resolver prefetch reach the same goal (owner decision 2026-12-07, repost placeholder).
- Verifying only a sample of events.
- Choosing a media box from the cached image size.
- Random relay choice; connecting to every relay of every follow without a budget; leaving anchoring to a library or to corrections after rendering; evaluating mutes while drawing a row; sharing sockets across accounts (D17 stays per account).

## M2b breakdown

Each step is one pull request (or a few), with the deterministic CI tier green. Every step that touches the timeline runs `make gate-local` 20/20 under the strict checker, puts the summary in the pull request, and quotes the owner requirement above.

| Step | Content | Exit |
| --- | --- | --- |
| M2b-0 | This record and the plan changes | merged by the owner |
| M2b-0u | Proposals for the owner on what M2b shows (gap row look and load direction, position indicator, "N new"/"N more" indicator, default tabs) | owner answers; needed before M2b-6c and M2b-7 |
| M2b-1 | `NostrKit` (event with raw JSON, id, tags, filters and local matching, NIP-19, NIP-21, NIP-10, NIP-18, NIP-30, NIP-36, NIP-92 imeta, message codec for NIP-01/42/67 and the NIP-77 messages) and `NostrCrypto` verification (BIP-340); Linux CI job | BIP-340 and NIP-19 vectors; Linux job green |
| M2b-1a | Anchor rule R6 in the picker, container, probe, simulation and restore; the hold extended to top inserts and gap loads | one simulation test per R6 failure case; `gate-local` 20/20 |
| M2b-2 | `RelayCore` machines, `FakeRelay`, world loop, seeded scenarios; AUTH state machine | invariants over 20 seeds |
| M2b-3 | `RelayPool` shell (URLSession transport, NIP-11, ping, lifecycle and path inputs); local live relay probe; synthetic trace replay | replays pass in CI; live probe in the local tier |
| M2b-4 | `Store` (GRDB: schema, ingest with dedupe and batch verify, batched writes, filter shapes and coverage, retention hook) | in-memory database tests |
| M2b-5 | `SyncCore`/`Sync` and the read-only npub account (entry screen, kind 3 follows, kind 10002 routes, outbox budget, live and backfill, coverage and gaps); relay budget measured locally (S1) | world-loop scenarios; live probe locally |
| M2b-6a | Container on a `TimelineSource` protocol with a row model not tied to synthetic events; mid-list insert and removal workloads (R11) in the simulation and `gate-local` | simulation; `gate-local` 20/20 on the synthetic source |
| M2b-6b | `Timeline` materializer on real data; layout policy on real events; real-data workload from the world loop in the simulation | 1 pt and hold invariants with the real-data workload; `gate-local` 20/20 |
| M2b-6c | Resume position (UX-2) and gap load-more (UX-3) on real data, long-absence resume (S2) | V1-2 and V1-7 in the simulation; `gate-local`; V1-1 on the owner's iPhone |
| M2b-R | `Resolvers`: kind 0, NIP-05 (redirects refused), avatar and image cache, NIP-30 emoji images, link previews, all inside reserved boxes | unit tests; layout test that growth never exceeds the reserved size |
| M2b-7 | Profiles, threads (NIP-10), NIP-05 badge, reorderable tabs (UX-6, iOS 26 `TabView` customization first) | unit and simulation tests in CI; UI tests locally; a decision record if UIKit is needed |
| M2c | NIP-77, mobile data mode, own-relays mode | same store with and without NIP-77 in world-loop scenarios |

Dependencies, recorded with each change in its own pull request (plan section 12): `swift-secp256k1` and `swift-crypto` (M2b-1), GRDB.swift (M2b-4).

## Consequences

- The deterministic tier grows with the core: every new state machine is tested with explicit times, and multi-component behaviour in the world loop; nothing in CI waits on wall time.
- A Linux job joins CI. It covers only the pure targets.
- The timeline container gains two behaviours before it takes real data (M2b-1a, M2b-6a): the R6 anchor rule and the extended hold, then the R11 policy. Each changes the probe, the simulation and `gate-local` in the same pull request.
- Relay behaviour that the plan treated as reliable is not: EOSE does not mean complete, NIP-11 does not tell NIP-77 support, and relays answer unknown messages with a NOTICE. The design assumes neither.
