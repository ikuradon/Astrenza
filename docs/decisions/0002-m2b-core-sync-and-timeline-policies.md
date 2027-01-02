# 0002: M2b core layering, sync and timeline policies

Status: accepted (owner decisions 2026-12-07 and 2026-12-08).
Date: 2026-12-08. Milestone M2b (plan section 9). Changes plan sections 2, 3, 4.1, 4.3, 4.5, 5.2, 5.3, 5.7 (new), 9, 10, 11 and 12.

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
| R2 | **Linux CI job, blocking, for the pure targets** (`AstrenzaCore`, `NostrKit`, `NostrCrypto`, `Negentropy`, `RelayCore`, `SyncCore`, `FakeRelay`): an Apple-only import in a pure target fails the build. `Store` (GRDB) and the shells stay macOS-tested. |
| Timeline rows | **The rows' ids and the synthetic rows are a pure target** (`TimelineRows`: `TimelineRowID`, the resolve state and resolvable parts, the action counts, the synthetic events and their resolve schedules, the seeded generator; no import, built and tested on Linux). `TimelineSpikeKit` depends on it and re-exports it, so its users import nothing new. A warning in any target of the package fails `make test-package` and the Linux job (`ASTRENZA_WARNINGS_AS_ERRORS=1`), as one in the app target fails its build; Xcode's builds of the package as the app's dependency leave it out, since Xcode 26 passes `-suppress-warnings` there and the two conflict. |
| Timeline sources | **The timeline logic that needs neither UIKit nor SwiftUI is a pure target** (`TimelineSources`: the source protocol and row model, the batch, anchor and viewport types, the change owner and the momentum hold's types, the home source and its rules, and the gap, restore, unread, link memory, store read and profile list models; Foundation, Dispatch, Synchronization, Observation and pure targets only, built and tested on Linux). The app's list, rows and models use it as a library: it is product code and ships in Release, so the release check's source tests apply the app's harness naming and key rules to it. It takes what it needs from the app through seams: its frames, their clock, the picture cache and one layout constant from a host the models pass (`HomeSourceHost`; the app's is the display link, `HomeSourceHost.display()`; the package tests tick a manual driver), and the loadable URL rule from `SyncCore` (`PublicURL.loadable`, which `PublicHTTPSLoader` applies too). Its public API is what the app and the debug harness use; the app's tests reach the rest with `@testable import`. Its tests (`TimelineSourcesTests`) run under `swift test`; the suites that drive the collection view, own a session or draw a view stay in the app's tests. The synthetic store (`TimelineStore`, its `TimelineMutation` and hold extensions) and the replay feed stay in the app with the debug harness. Linux Foundation has no `String(localized:)`: there the target defines one that returns the text as written (only the tests run there); Apple platforms call Foundation's. |
| R3 | **Own test clock** (`ManualClock` and a `TimerDriver` protocol); no clock dependency. |
| Debug harness | **The test signer reaches the app's test bundles only** (M2b-6b; relaxes the M2b-1 rule that it stays outside every app product). The real-data timeline workload runs the world loop in the app's unit test simulation, so the package has one debug harness product (`DebugTimelineWorld`: the world loop, the fake relays and the throwaway-key test signer), and only the test bundles link it: the unit test bundle (`AstrenzaTests`) and, for the real-data mode of the local gate (M2b-6b part 2), the UI test bundle (`AstrenzaUITests`), whose runner records the traces the app replays. The app target does not link it in any configuration, so none of it is a link input of the Release app. (SwiftPM has no build-configuration condition for a target dependency, only platforms and traits, so a Debug-only link from the app target is not available. With the product on the test bundle, Xcode builds the modules the app and the tests share as dynamic package frameworks in test builds, so no shared type exists twice; a Release build has no test target and stays static.) The signer's keys are derived from labels and seeds; they are never offered for a real account, and are in a keychain only while the simulator test of the key store runs (decision 0006). As a second layer, the code-bearing sources of the signer, the fake relays and the world loop compile only under `DEBUG` (Swift type metadata keeps a linked module alive through dead stripping); the wrapper file `DebugTimelineWorld.swift` only re-exports modules, unconditionally (the module's other sources, `HomeWorld.swift` and `HomeWorld+Trace.swift`, declare their types under `DEBUG`). A deterministic CI step builds Release and runs `make check-release-symbols`, which searches the Release app bundle and the app's link file lists for the four module names (`NostrTestSupport`, `FakeRelay`, `RelayWorld`, `DebugTimelineWorld`). It inspects the app bundle (the bytes of every file; the name of every file and directory; `nm -a` and `otool -L` of every architecture slice of every Mach-O file, thin or universal) and every `*.LinkFileList` under the app target's build directory, and nothing else. It fails (exit 1) when one of the four names, bare or inside a mangled name, is in any of those. It fails closed (exit 2), never passing, when it cannot inspect them in full: a missing bundle or build directory; either one that is a symbolic link, or that holds a symbolic link (to a file or a directory), anything other than regular files and directories, a directory it cannot list, or an entry whose status (`lstat`) it cannot read (links are rejected, not followed); a bundle file or a `*.LinkFileList` whose bytes it cannot read (other files of the build directory are listed, never read, so one of them that cannot be read does not fail the check); an Info.plist that cannot be parsed, or a CFBundleExecutable that is missing or not a plain file name; a main executable that is not a regular Mach-O file at the bundle's top level, whose Mach-O file type (`otool -hv`) is not EXECUTE on every architecture slice, or that was not inspected; no Mach-O file inspected; a Mach-O file whose architectures `lipo -archs` does not list once per slice of its header; a slice whose `nm -a` symbol table is empty; a failing or missing `lipo`, `nm` or `otool`; a `*.LinkFileList` that is not a regular file, or no non-empty one; any other error. A pass means it finds no artifact that names the four modules; it does not show that no harness code could reach the app under another name. The real-data mode of the local gate keeps this boundary and the check unchanged: the app replays recorded traces and starts no harness ("Real-data mode of the local gate", M2b-6b part 2). |
| Release harness | **The app's spike harness, anchor probe and home replay are Debug only** (M2b-R). The Release configuration of the app target excludes their sources (`EXCLUDED_SOURCE_FILE_NAMES`: `Timeline/Harness`, `Timeline/Probe`, `Timeline/Naive`, `Timeline/SwiftUI`, `TimelineSpikeScreen`, `TimelineListView`, `TimelineImplementation`, `HomeReplayFeed`), and `ContentView` opens them only under `DEBUG`, so a Release app has no launch argument that opens the harness or the probe. Excluding the sources is the boundary, not `#if DEBUG` alone: an excluded file is not compiled, so nothing of it can be linked, and a Release reference to it fails the build. In the product sources, only `DEBUG` reads the launch arguments of the list's probe mutants (`-TimelineCollectionMutant`) and its diagnostics log, so in Release both stay off although their types and logging code compile; and only `DEBUG` compiles the list's measurement check, the fixture account the UI tests open, and the synthetic `TimelineStore`'s growth gate (the hook the spike's scenarios hold growth with). `TimelineSpikeKit` is linked by the app, and a package target cannot leave files out per configuration, so the probe's judges, the samples and results they judge, the decay calibration and the spike scenarios compile only under `DEBUG` (`#if DEBUG` around each of those files; `spike-rejudge` and the package tests build in debug): code that is not compiled cannot be linked. Kept in Release: from `TimelineSpikeKit`, the anchor picker and its viewport type (`AnchorPicker`, `RowFrame`, `ProbeViewport`), which the product list uses, and the resolve coalescer and synthetic timeline (`ResolveCoalescer`, `SyntheticTimeline`), with all of `TimelineRows`, which it re-exports (the row ids, resolves, synthetic events and the seeded generator); and the synthetic `TimelineStore`; nothing in Release reaches the store. The UI tests, the probe and `gate-local` build Debug and are unchanged. `make check-release-symbols` also fails when a Release artifact names the harness: every type the excluded sources declare at top level, every file name they compile to, every launch argument key longer than 15 bytes that they or the `DEBUG` code of the other app sources read, and every type the Debug-only files of `TimelineSpikeKit` declare at top level but `LateChange`, which the product's late change types (`TimelineLateChange`, `LateChangeLog`) repeat as a word of their mangled names (a key of at most 15 bytes is a Swift small string kept inside instructions, so the configuration type that reads it is what the check finds). Names count where an identifier starts, so `TimelineSpikeKit` and mangled abbreviations of it are not findings. A script test derives these names and fails when the check misses one. From the excluded sources: types declared at top level (any access level, `package` and `open` included, inside `#if` blocks too), file names, and keys read with `forKey:` as a string literal without escapes or interpolation (any characters, dots included) or through a `let` constant set to one, and launch arguments written as a literal (`"-Name"`); a key read through any other name, or an interpolated literal, fails the test, and a key a call makes at run time is not derived (the check finds the type that reads it). From the other app sources: the same key reads, split by whether only `DEBUG` compiles them; a long key read in `DEBUG` code must be in the check, a long key read elsewhere ships and must be listed in the test as a Release key (the confirmed accounts), and a name whose key is made at run time must be listed as one (the synthetic store's reading position); the types their `DEBUG` code declares are not derived. From `TimelineSpikeKit`: the top-level types of every file whose declarations are all inside one `#if DEBUG` block, and the test fails when a file of the package is neither such a file nor one of the three kept in Release, and when the first file by name is not one of the three (a Release build's debug map names the module after its first file, even one that compiles to nothing). A second script test fails when an app source outside the exclusions has `Spike`, `Probe`, `Replay` or `Harness` in its file name or in the name of a type it declares at any level, so a new harness file outside `Timeline/Harness` and `Timeline/Probe` must be excluded or renamed; harness code named otherwise outside the exclusions is not detected. Samples both must reject are planted in their tests, and the check's own tests plant the probe's judge names in an artifact. The four module checks are unchanged. |
| R12 | **Synthetic test data only.** Fixtures and recorded relay traces in the repository use throwaway identities and synthetic, re-signed content, and a scrub check in CI (from M2b-1, with a sample it must reject) fails on anything else; official specification vectors are exempt. The owner's account, keys, public key and follow graph never enter the repository. |

Deterministic-tier harness rules (part of R1): seeded multi-component scenarios run in one single-threaded "world loop" that owns virtual time and the message queue (no actor shells, task groups or database observation inside it). Inside the loop the store is written synchronously by the loop: an in-memory implementation of the store protocols in the pure targets (from M2b-2, also on Linux), and the GRDB store with an in-memory database in macOS-only scenarios (from M2b-4); one conformance suite runs against both. Shell tests assert order-independent outcomes only; quiescence is explicit (`drain()`, "await N registered sleepers" before advancing the clock); no test waits on wall time, and a hang fails at a generous cap.

### Transport (RelayCore, RelayPool)

Adopted from rx-nostr's model (ideas only) and the survey:

- Connections: **keep** for the account's own relays, **lazy** (closed after an idle grace) for outbox and discovery relays; everything closes on background and reconnects on foreground. Close code 4000: no reconnect.
- Reconnect: capped exponential backoff with jitter (1 s to 30 s, ±20 %), seeded in tests; immediate retry on a network path change. The backoff resets only after a connection proved healthy (open 30-60 s and answered EVENT, EOSE or OK), not on open. If most relays fail at once, the cause is our network: backoffs reset when the path returns. The screen says so ("Most relays are failing") while more than half of at least two relays are failing **and not open**, once that has held for 5 s, and takes it back at once. A relay counts as failing until its connection has proved healthy, so without "not open" the line would stay long after the posts came; with it at the end alone, the line would flicker. Who starts over when the path returns goes by the failures alone, from the moment most fail until none does. In the background nothing counts: the app closed those connections itself. Relay health suppression after sustained failure (5 min growing to 1 h), with reconnects continuing under suppression.
- **A look at another app costs no connection** (`LingeringLifecycle`). For 15 seconds after the app is left, in a
  background task, the sync machine is paused as in the background, which ends its streams, while the pool keeps its
  connections and the outbox sends on (`Sync.setPlace`). The task ends a second after the connections were closed, also
  when iOS wants its time back early. One object for the process says so to every sync, signer and wallet, so that all
  of them close together.
  - Measured with 60 relays (`SyncShellLeavingTests`): whoever is back in time opens none anew, later 60. The questions
    are the same, some 180, and nothing is asked in between. Against 60 servers in a simulator, without any network
    between them, opening them (TLS and the upgrade) and one answer from each took 0.7 to 0.8 s of the processor, both
    ends together, and 1.7 to 13 s; the same question over open ones 0.01 and up to 0.02 s. On a network every new connection
    waits for the look-up of its name and three ways there and back before its first question, and uses up one of the
    few a relay allows (below).
- **Connecting anew has a floor** (`ConnectionLedger`). A common relay program counts the connections of an address,
  gives one back every few minutes and answers HTTP 429 to the rest, so five short tunnels in a minute can cost a
  commuter the relay for hours. The app keeps one ledger beside the data meter, which every pool asks before it opens a
  socket: a relay has five connections saved up and gets one more a minute. One for the whole app, since each account has
  a pool of its own and a changed setting makes a new one, and with a clock of its own, since two pools' instants say
  nothing to each other. Rather than a longer backoff, which starts anew with every session and is skipped whenever the
  path returns.
  - Only an attempt that reached the relay uses one up: it opened, or an HTTP status or a close code came back. If the
    others counted, a tunnel would bar every relay for the rest of the minute. Attempts that still run count until it is
    known. One the app ended itself reached nobody.
  - Whoever is not let through hears until when (`ConnectionHold`), and the session waits so long, as in a backoff:
    nothing failed, live streams and events stay with it, and a one-shot request ends as interrupted at once, so that
    whoever asked goes to another relay instead of waiting. Backoff, path, front, `resetBackoff`, quotes, posts and
    profiles all ask the ledger. A pull passes once for each relay, at most once a minute, and what went past
    makes no later wait longer than a minute.
  - The connections to a signer and a wallet, and one on which messages (kind 1059) are asked for or sent, are counted
    and never held back: somebody waits for them.
  - **A relay that wants fewer connections says so**: HTTP 429, or close code 1008 or 1013. It is left alone for 30 s,
    doubling up to 15 min, or for as long as `Retry-After` says (seconds or a date), within the same 15 min. The next
    connection that proves healthy ends that. Nothing skips the wait. A relay that says "at once" gets at least 1 s,
    doubling up to 30 s: again and again at once is what it refused. HTTP 503 has the ordinary backoff, which nothing
    skips either. A drop without a code, 1006 among them, is the network's and never counts, however often it comes.
  - **The plan does without such a relay at once** (`SyncMachine.refusing`), beside the degraded ones, which leave it only
    after four failures; its people are read from another relay of theirs until its wait is over. The path, the front and
    a pull lift the degraded ones and not these. It stays planned when nobody else is left, as in own-relays mode with one
    relay. The refusal is no failure, so it neither degrades a relay nor looks like an outage. The outbox keeps what waits
    for a relay nobody may connect to, without an attempt.
  - The ledger lives in memory: a new launch starts with five.
- **An attempt has a limit**: 10 s, then 20, 40 and 60 s for the next ones in a row that took too long, and 10 s again
  once a connection opened. The system's own limit is 60 s, for which a relay that hangs would keep whoever waits for it.
  Not 10 s for ever: the name, the connection, TLS and the upgrade are four ways there and back, and on a slow network
  of 2.5 s each the app would never get through.
- **A change of path** (another interface, or a path that is back) ends the attempts that run and starts them anew, for
  they would find out only at their limit that their path is gone. That is no failure of the relay. A path that is back
  is taken at once; what else it says within 3 s is taken as one change at their end (`PathNews`), since a phone between
  two networks says up to ten things in a second.
- Drop detection: a WebSocket ping every 120 s, to all relays at the same moment (decision 0018). Its answer, or anything
  else the relay sends, has 15 s to come. **A socket that may be dead is asked at once**, with
  10 s for a sign of life: at every path update, also when nothing the path says is different, as from one Wi-Fi to
  another; when the app comes back to a socket that was not closed; and when a question or an event ran into its time
  limit while nothing at all came over the socket. Anything that comes is a sign. A relay that sends anything is slow
  and not gone, and closing its socket would only add to the connections it counts. A ping and not a REQ that matches
  nothing, as before: that is a question to the relay's database, which is what is slow.
- Requests: live (`stream`) and one-shot (`fetch`, ended by EOSE) never share a REQ. A REQ queue respects NIP-11 `max_subscriptions` (default 10 when absent) and releases a slot only after CLOSE. Batching windows have an at-least delay and an uncancellable at-most bound; lookups (kind 0, kind 10002, quoted ids) are merged into `authors`/`ids` unions and deduplicated in flight. Filters are chunked by `max_message_length` and a relay's `max_filters` when advertised, clamped to `max_limit`; authors are sorted so a filter has a stable identity; home filters are split into kind classes so one busy kind cannot starve the others.
- Limits are also learned from refusals: a concurrency ladder on "too many subscriptions", a rate ladder on `rate-limited` (honouring its delay up to an hour: the number is untrusted, and one near the largest integer must not wrap into the past), a per-filter memory that stops replaying a filter a relay keeps closing, and relay classes ("search-only", "write-only") that leave read plans. Learned limits persist per relay.
- EOSE idle timeout counts only relay progress (10-15 s on mobile) and pauses while our own handler runs. A timed-out page is partial and never marks a range complete.
- Messages from one connection are processed in wire order, so EOSE never overtakes the EVENTs before it (tested with the fake relay).
- `NOTICE` is handled explicitly: surfaced in relay diagnostics, and a NOTICE that names a request we sent ends that request as refused instead of waiting for a timeout.
- `CLOSED` reasons: `auth-required` goes to the AUTH state machine; `rate-limited` backs off that message type; other reasons go to diagnostics without blind retry. A `rate-limited` OK ends the event with that reason: whoever sent it waits ("Outbox").
- Filters always name their kinds. NEG-* and COUNT filters never match DM kinds (4, 1059): relays reject them (yabu.me since 2026-12-08, also for filters without `kinds`).
- `URLSessionWebSocketTask` maximum message size is raised; the HTTP upgrade identifies the app in `User-Agent`. The
  socket's delegate refuses every redirect of the upgrade (see "Relay WebSockets" below).
- Events are verified once even when several relays send them (deduplicated before verification), in batches off the main actor. Every event is verified; no sampling.

### AUTH (NIP-42)

| # | Decision |
| --- | --- |
| R13 | The account's own NIP-65 relays and those of its kind 10050 authenticate automatically. Any other relay asks the user first and remembers the answer per relay and account. |
| S3 | AUTH is answered only after a relay refuses a request with `auth-required`, never just because it sent a challenge. Messages are held while AUTH runs and replayed once after it (an explicit buffering state). After a refusal, a relay already allowed (an own relay, or a remembered yes) is authenticated silently; a relay with no remembered answer asks the user then. A challenge alone never answers or prompts. **Except for reads of direct messages** (kinds 4 and 1059) on the relays of the account's own kind 10050 (`RequestMachine.holdsMessages`): some of those leave messages out for a stranger without a word (nostr-rs-relay's `nip42_dms`), so once such a relay sent a challenge a read of them is held as if it had been refused; one sent before the challenge is closed and asked again under a new id. The AUTH machine and all other requests are as everywhere. When AUTH fails there, the held reads go out without it and end as refused, so they record no coverage, and the relay stays one that can serve the account. |
| S3a | **Asking again** (owner 2026-12-08): the user is asked at most once per relay and account while a question is open. A later connection may ask again only after an unanswered question was withdrawn (for example because the signer went away). An answered question is remembered and never asked again. Only a relay the home plan reads from is asked about: one met in passing (discovery, a query, a looked-up note's hint, the relays of somebody an event is for) is refused without a question unless it was allowed before, or any post could make the app ask. |

Read-only npub accounts (M2b) have no signer, so AUTH cannot complete: the state machine is built in M2b and tested with a test signer; the prompt and live AUTH arrive with the signer in M3. Relays that require AUTH for reading are routes that cannot serve a read-only account: they are skipped and listed in relay diagnostics.

### Sync, coverage and gaps (SyncCore, Store)

- **Completeness.** Fewer events than `limit` does not prove a range complete. A range of one relay is complete only on a NIP-67 `finish` hint, or when paging with `until` = the oldest received (inclusive, deduplicated) returns nothing new **and** a follow-up request with `until` = oldest − 1 s returns nothing. NIP-67 `more` and `auth` hints never mean complete. A second holding more events than the relay's cap stays partial and is reported in diagnostics. A completed interval is recorded per relay and filter shape and merged into coverage only after EOSE (never after CLOSED or a timeout). Known limit: a silent relay cap not yet proven by two pagers, nor by the range's own pages, when the cut second is the oldest history the relay holds that matches the filter (for example one author's first second), cannot be proven by REQ paging; the range may be marked complete. Pagers start from a page cap a relay was shown to cut at and from its advertised `max_limit`, which narrows this case. One proof can be wrong (an event reaching the relay between two pages looks like a cut page), so a cap seeds pagers only after two pagers proved the same cap; it is kept in memory per relay, expires like learned limits, and is dropped as soon as one answer holds more events than the cap (which also raises a pager's own estimate). Negentropy (M2c) can detect it on relays that support it.
- **Coverage per author.** Each REQ actually sent records its filter shape (the filter without `since`/`until`/`limit`: authors and kinds). Coverage is judged per author: an author is covered on a relay for a range if a complete coverage row of that relay has a filter shape that covers the author and kinds. A new follow or a changed kind 10002 fetches only the delta; other authors' ranges stay. The ids at a boundary second are kept so same-second events are neither lost nor fetched forever.
- **Which shapes cover a read (`ShapeCoverage`).** A read is covered on a relay for a range when a completed range of
  that relay has a recorded shape that implies the read's: every event the read matches, the recorded shape matches
  too. So each condition the recorded shape has (authors, kinds, a tag), the read has too, with a subset of its
  values; a condition only the read has narrows the read and changes nothing. A recorded tag the read lacks never
  covers it, since it narrows the recorded shape below the read. With an author named, the recorded authors must hold
  that author; a read with no authors is covered only by recorded shapes with no authors. Tag values compare by UTF-8
  bytes. A shape with `ids` is never recorded and never covers: an event asked for by id is stored or not. Home's
  snapshot (`CoverageSnapshot.covers`) judges with the same rule.
- **One coverage recorder.** The home sync's ranges, its live stream and the query layer's ranges claim coverage
  through one recorder in the sync machine (`CoverageRecorder`), so every claim keeps the rules above: what an end may
  claim (`CoverageRecorder.claim`), the cut above an event the store did not write, the confirmation after the write,
  and the coverage read back after retention.
- **Withdrawing a claim.** A claim later found wrong (a relay holds events in a covered range that the store lacks)
  is withdrawn: its range is cut from the stored coverage of every shape of that relay that may hold the same events
  (`FilterShape.mayShareEvents`: every shape but those whose ids, authors or kinds are disjoint from it; tag values are
  not compared, since one event can carry several values of one tag), and from the coverage the machine holds at once.
  A withdrawal only ever removes coverage, so it needs no confirmation; one made while claims wait for their write is
  applied again to each of them when it is confirmed, so a claim asked for before the withdrawal never brings the range
  back. No audit withdraws yet; NIP-77 (M2c) is the expected caller. Known limit for that caller: a withdrawal does not
  stop a range or a live piece already running over the withdrawn range, which can record it again when it ends.
- **Failed writes.** An event a relay showed that the store did not write keeps its second out of every claim on that
  relay until a write of the event succeeds (`CoverageRecorder.failedWrites`), whichever request brought it (a page, a
  query, the live stream, a request whose range already ended) and whichever load makes the claim: a paged claim is cut
  one second above it, as a range's own failed write cuts its claim, and a live piece ends below it. So neither another
  load over the same seconds answered without the event, nor a range started again on a replaced session or under a new
  relay limit, nor a slice stopped part way ever covers it. A report that arrives after a claim over its second
  withdraws that second alone, for the event's author and kind, never the seconds between two failures. The failures
  are held in memory for the run: a relaunch forgets them (what they cut stays uncovered), and an event the store
  refuses for good keeps its second out of that relay's claims until then.
- **Partial ranges record per planner piece.** A range is paged as the planner's pieces (kind classes, `max_filters`, `max_message_length`), each with its own REQ and cursor. A range that stops part way and keeps what it fetched (the page budget, the time limit, a saturated second, or a gap fill whose relay went away or silent or whose app paused) records, for each author, the top that every piece naming the author fetched: down to the newest of those pieces' oldest events and above any saturated second (a finished piece fetched all of it). The authors are recorded in groups by that bound, each under the paged filter's shape with its authors narrowed to them (every other condition, a query's tags included, stays: a shape of the authors and kinds alone would claim events no page asked for), and that shape is stored with the interval so a launch loads it. An author with a piece that has not shown its oldest event claims nothing (a piece that has not answered a page with EOSE, or whose only answer was an empty EOSE page not yet confirmed), since nothing is known about its part of the range; the other pieces' authors keep theirs, so one lost answer does not erase a whole relay. Every other rule stays: coverage only after EOSE and a stored batch, never over an event the store did not write; a refusal, an `auth` hint, a replan, a relay that cannot serve, and a resume that went silent, was cut off or paused record nothing for any piece; fewer events than `limit` complete nothing.
- **Paging per relay.** Each relay pages on its own and reports "done" or "stalled" (auth, unreachable, silent). The safe `until` across relays is the newest of each relay's own oldest event, so a relay that returned fewer than `limit` is never skipped by another relay's older event; in the newer direction no cursor moves past a relay that filled `limit`.
- **Gaps.** An author is covered for a range if any relay routed for that author completed it: a `finish` hint or two empty pages, also at a range's oldest second, where no older second can confirm an empty answer: it is asked twice over that second, whether events came before or not, and never claimed on one empty answer. A gap row is shown for a range where a followed author is not covered, unless every route for that author cannot serve this account (AUTH without a signer, paid, outside the relay budget, or dead for a long period). An author whose relays are all temporarily down (offline, suppressed after failures, transient errors: the planner leaves it unrouted as unreachable) is no gap either: it is listed (`SyncMachine.listedUnreachable`) until one of its relays connects again, not when a cooldown ends, so rows do not leave and come back with every retry; a hole in its coverage is kept apart (`GapReport.unreachable`), never stretches a row and makes none for the backfill. Once a relay of the author connects, its resume pages from the author's coverage and what is still missing is a gap row again (a late insert, R11). A shown row that leaves because its range is missing only for listed authors shows "Posts from N people can't be loaded right now", disabled, at the same height while it waits to leave (R11), never that its range loaded. Authors whose routes cannot serve the account are listed in relay diagnostics instead, and become gaps again when a route becomes usable. What is shown is less than what is missing ("Gap rows"). Relay diagnostics name with the plan's unreachable authors those it reads from relays that are all tried in vain (`SyncMachine.unanswered`), an author it routed again to a relay that has not connected yet among them.
- **Gaps after a long absence; gap rows survive a relaunch (owner decision 2026-12-13).** The home window starts `initialWindow` (6 h) before each start, but an author's gaps count from its oldest coverage the store held at the start (or a newer discovery result added) on the author's route relays when that is below the window's start, else from the window's start, and back to at most 60 days before the start (`gapReach`: an absence of a few weeks is marked down to where the reader left). Every hole above that floor in the union of the route relays' coverage, paged or live, is a gap row, placed as UX-3 places it (one fixed-height row at the hole's oldest end). Each relay's resume pages from its own stored coverage of the author (else the window's start), newest pages only, and a gap row loads only its own range, so without this the older part of an absence would be a hole no row marks. The rows are computed on every launch from the stored coverage alone, with no stored gap-row state (decision 0005): below the window the floor never resets to the launch time or the window's start, so a row the user did not load is there again after any number of relaunches (or settings changes that restart the sync), until it is loaded or falls out of the reach. Below the window nothing under the oldest coverage is a gap: the app never covered that time, so a row there would mark history, not a hole (a fresh install has no stored coverage and no such row). Inside the window the window's start counts, as for an author without stored coverage on its route relays: the part of the window below a first resume cut short at its page budget keeps its row, in that run and after relaunches, while the window still reaches it. The coverage this run records does not move the floor during the run; that includes a relay a newer discovery result drops and adds again, whose coverage loaded the second time holds this run's pages (only a relay the run has not loaded before adds its stored coverage; a relay a query read counts as loaded, with the coverage the query was given, which the store held before the query claimed anything, also when the query ran before the start). A relaunch reads it with the rest of the store. A gap row known at launch is part of the list before its first frame, and the restore lands exactly (a gap row is never the saved position); one that appears later follows R11 ("Gap load"). The slices the end of the timeline asked in this run ("End slices") are part of the report too: each contiguous range of them is reported as a window of its own, with no author floor, so a relay's missing part of a slice is a gap row and holes of the same authors in adjacent slices are one row, while the time between the window and the slices, which no slice asked, is none. They are a set of ranges, never a floor, and a relaunch forgets them.
  - Known limit: the row below an author's oldest stored coverage, the part of a first resume cut short that the window no longer reaches after a later launch, does not survive: keeping it would need stored gap-row state (or a stored window start), which decision 0005 rules out. Its posts are neither stored nor marked, and no resume pages below that coverage.
  - Known limit: only the author's current route relays frame its holes. When its relay list moves from a relay whose old coverage framed a hole below the window to relays that hold only newer coverage, the hole's row goes away with the old relay, as the oldest coverage on the new relays is newer.
  - Known limit: the gap rows are the union of every author's missing ranges (UX-3), cut only where an absence begins ("Gap rows"), so one author whose stored coverage ends days ago (an author back in the budget after mobile data mode, or a relay that answers but holds less) stretches a single row up to the 60-day reach. An author whose relays are all down no longer does: it is listed until one connects ("Gaps"). The row sits at that old end, and what is missing since an absence has a row of its own where the list jumps. A tap pages only the pieces still missing, newest first, down to that end, on every relay with an author still missing there, within the gap fill's page budget and time limit per relay (also in mobile data mode), so each tap goes deeper ("Gap load"). The floor at the oldest coverage leaves this row as it is: it starts where the author's newest coverage ends. It adds the rows of older holes inside the reach, which the union merges the same way, and the stretched row also outlasts a relaunch.
- **Live REQ after reconnect** uses `since` = the upper end of the range synced for that relay minus an overlap (60 s), not the newest stored `created_at`; `created_at` more than a small skew in the future is clamped.
- **Live coverage (owner decision 2026-12-13).** A relay's live stream records what it covered as a completed
  interval under its own shape (its authors and the home kinds), through the same `recordCompleted` path as pages, so
  the store's coverage reaches where the stream ended and a launch loads it. With pages alone recording coverage, a
  resume after a background, a pull or a reconnect starts from the last paged coverage (often the start of the
  session), its two newest pages cannot reach back over an hour of live reading, and the gap row lands below every
  post already read, not where the list jumps. A piece of the stream is recorded only when all of this
  holds:
  - *Served.* The relay answered EOSE on every chunk of the stream's current send (RelayCore's `streamServed`, with
    the NIP-67 hints of those EOSEs). Until then nothing counts; a chunk that only reached its EOSE idle timeout is not
    served. A NIP-67 `auth` hint on any chunk's EOSE leaves the send unrecorded, as it does a page: the relay may have
    sent an unauthenticated reader less.
  - *Start.* The piece starts when the stream went out on an open connection (`liveSent`), where `homeGaps` already
    counts the running stream from: the relay answers the backlog newest first, so the seconds between sending and
    EOSE are in it. When the backlog came back full (as many events as the smallest of the page limit, the relay's
    `max_limit` and a page cap it was shown to cut at, counted over all chunks, which can only raise the start), the
    piece starts above the oldest of that many newest backlog events, never at `liveSent` below it. After an
    interruption the stream is sent again at a moment the sync does not see, so the new piece starts when the stream
    is served again.
  - *Above paged coverage.* A piece is recorded only for the stream's authors whose coverage on that relay (paged, or
    an earlier piece) reaches the second before the piece's start; for the others it is dropped. Below the start lies
    what the relay's resume and its pages up to the stream covered. While that resume is queued, held or still paging,
    or when it or those pages stopped short (a time limit, a CLOSED, the app leaving), that is a hole, and a piece above
    it would make every later resume (which starts above the newest coverage) skip the hole for good. A dropped piece
    leaves the next resume where it was. So a piece whose start is above the send (a full backlog of newer events, a
    re-send after an interruption) is recorded only where a page, such as a gap load, has covered the seconds below it.
  - *End, the last moment known open.* The piece ends `liveOverlap` (60 s) before the last message heard from that
    relay on the same connection: an event or EOSE of any of its requests, a CLOSED or NOTICE, or a pong (a quiet
    session pings every 2 minutes). Never the time of the cancel, the background or a drop: a socket that died
    silently looks open until its ping times out (up to 135 s later), and nothing reached the stream in between. The
    overlap covers an event that reaches the relay up to a minute after its `created_at`; one published later with an
    older `created_at` is a known limit, as for pages.
    - Known limit: a relay, or a proxy in front of it that answers pings itself, that drops the subscription without
      a CLOSED or a NOTICE keeps the end moving with its pongs, so the piece claims up to a minute before the last pong
      while nothing reached the stream. This takes a relay that breaks NIP-01 (which has it send CLOSED) or a proxy
      that hides the drop; the posts it took in that stretch count as covered and are not fetched again.
    - Known limit: "heard" is when the sync handles the message, not when its frame arrived. A queue that holds a
      message back for longer than the overlap would move the end past messages not yet handled. The shell feeds
      messages through one queue in arrival order, and nothing bounds how long one waits there.
  - *Continuous.* Any interruption of a chunk (a CLOSED of any reason, a NOTICE that closed it, the connection going
    away; RelayCore's `streamInterrupted`) ends the piece at the last message heard. The stream served again after it
    has the stretch it was away below it, which no page covered, so nothing more of it is recorded (above) until the
    next resume pages from where the piece ended and sends a new stream. A drop, a replaced session (a re-role), a new stream for a new filter (a replan, a
    resume), a slot yield on a one-slot relay and a background each end the piece the same way; the next send starts
    its own piece under its own shape. So a drop records only up to the last message heard before it, never across
    it.
  - *Voided.* An `auth-required` CLOSED, an AUTH question opening and a relay found unable to serve the account
    void the piece: nothing of it is recorded, since the relay may have sent an unauthenticated reader less. Retention
    voids a running piece too when it deleted something as new as the piece's start: it may have evicted events of it,
    and coverage never claims evicted events. A piece that starts above all of it goes on, or the steps of a clean-up
    would leave a hole at every stream.
  - *Stored.* A live event the store did not write ends the piece one second below its `created_at`, and nothing above
    it is recorded until the next resume, which starts below the event and fetches it again: a piece above it would
    make that resume start above the event. A backlog event the store did not write moves the piece's start above its
    `created_at`, so such a piece is recorded only above coverage that holds that second (above).
  - *When.* Each piece is recorded when it ends (above). There is no periodic record: it would need a moment known open
    between messages, which a quiet stream does not give, and iOS ends a backgrounded app only after the background,
    which ends the piece. A process killed in the foreground loses the piece it was in; the next resume pages from the
    coverage before it.
  - *Where the next resume starts.* A resume (a pull, the foreground, a reconnect) ends the piece of the stream it
    replaces first, and pages from where that piece ended, also before the shell confirmed the write; so does the next
    stream's `since`. The gaps count only confirmed coverage, so a piece whose write failed stays a gap row, which a
    tap loads.
- **Resume (S2):** S2 was decided for a long absence; M2b applies it to every resume, with no threshold (assumption). Each route fetches its newest page (bounded by `max_limit` and a time budget), and the two confirming requests of the completeness rule belong to that first page: if they show that the range down to the previous coverage is complete, there is no gap; if they bring more events, paging stops and a gap row covers the rest, loaded on demand. The reading position is untouched.
- **Places of a return.** Four relays resume at once (`budget.resume`), the connected ones first. One that is not open
  within 3 s gives its place to the next, ends as not reached and resumes when it opens: four that hang held up all the
  others for 30 s. A connected relay waits only for connected ones, so on a slow network those that opened late do not
  wait for others that still connect; for a moment more than four may then load.
- **Store.** Shared events with raw JSON; `event_seen` (event, relay); per-account filter shapes, coverage, read markers and the anchor. Muted events are kept in the store and the verdict is applied by the materializer, so unmute needs no refetch. Deletion requests (kind 5) are kept forever, even when retention evicts their targets. Retention that evicts events shrinks coverage to match. The first frame comes from the store; local and network completion are separate signals.
- **Home kinds (M2b-6b).** The home sync fetches kinds 1, 5 and 6, and kind 5 is in the notes kind class (`[1, 5, 6, 16]`), so the home timeline sees the deletions of its authors and removes their posts under R11. Deletions are low volume and arrive with the notes they delete, so paging and the resume rules stay as they are. The coverage shape changed with the kinds, so each relay refetches its window once after the update. There is no released build, so nothing is lost.
- **Sync shell (M2b-5b).** One `Sync` actor per account runs the discovery machine and the sync machine over its own
  `RelayPool` and the GRDB store, with injected clocks, timers, transport and NIP-05 resolver. Every input goes through
  one FIFO queue, so machine inputs never interleave across an await. Discovery uses discovery sessions of the same pool
  (they count toward the socket cap, not the relay budget), closed when discovery ends unless the plan reads the relay.
  A discovery that runs beside the home sync shares the cap with it ("Launch from the stored discovery snapshot").
  Coverage is written only on the sync machine's `recordCompleted` command, and the machine takes it
  (`coverageRecorded`) only after the write succeeded. The published gaps treat the time since a relay's last resume as
  covered while that relay's live stream runs on an open connection; what the stream covered is recorded when its piece
  ends ("Live coverage"), and the part it cannot claim (past the last message heard, or after a drop) is a gap again.
  The shell passes the pool's `streamServed`, `streamInterrupted` and pongs of the home sync's sessions to the machine.
  The sync machine is created with the shell and takes every input from the first one (the lifecycle, the network
  path, mobile data mode, each session's status), so queries run before the home sync starts, and `startHome()` starts
  that machine: a home sync started in the background or without a path does not page, and no input before the start
  publishes a plan (a relay that cannot serve the account, or can again, included). A return to the foreground before
  the start arms no backfill (the start is the first return), and a launch's background discovery waits for the start.
  A session the shell closes takes its status out of the machine in the same turn (`sessionClosed`; the pool reports
  no status for it), and again when the pool's report of the close comes through, after every status of that session,
  unless the shell opened the relay again meanwhile. So a plan's tie goes only to relays open now: never to a
  bootstrap relay whose discovery session closed before the first plan, nor to a relay a replan dropped. Two kinds of
  relay keep their status: one the home sync reads, since the shell closes its session only to replace it, and a
  degraded one, whose failing status the outage guard still counts. A relay's next session brings its limits again in
  its first status; the machine's own page caps and the relays that cannot serve the account are kept apart from the
  statuses. `stop()` is final: queued inputs and NIP-05 lookups are dropped, timers and running lookups cancelled,
  every session closed, every query stream ended, and nothing is handled after it.
  The app reads the state through `Sync.states()`. `make probe-sync` (local
  tier, never CI) runs the shell live for an account given in the environment, read-only, and prints aggregates only;
  the S1 measurement on a follow list chosen with the owner uses it.
- **Settings (M2b-5b).** Sync settings are per account, in the account's store: JSON in a new `account_settings` table
  (store migration v2: a new table only, no existing table changes), outside the event tables. They need no migration
  of their own when a field is added (a missing field takes its default).
  Defaults: no limit of the relays (one starts at 20, and at 8 for mobile data), redundancy 2, resume
  budget 4, socket cap 72 (not a setting any more), 4 resume groups, resume time limit 30 s, gap fill time limit 120 s and end slice time limit 15 s, mobile data mode automatic (R7),
  outbox mode, and the eight bootstrap relays of R10 (directory.yabu.me, the second index relay, included). Saving
  refuses budgets out of order, an empty or oversized bootstrap list, unusable or duplicate relays (a port outside
  1-65535 or not a number is unusable, as in every route), a list of only index relays, and a list whose relays other than the index
  relays include no non-Japanese one (directory.yabu.me counts as Japanese; the index relays are never a fallback
  route, so they count for neither rule); a refused save keeps the settings saved before.
- **NIP-05 lookup (M2b-5b).** HTTPS to a public host only, redirects refused by the session delegate, at most 64 KiB, a
  10 s timeout, no cookies or cache, a strict JSON document, and the name must map to the expected public key. A
  transport failure is `network` or `timedOut` and carries no text, since a transport error's text names the URL and
  so the address. The lookup runs on the loader below, with these limits.
- **Loads from untrusted URLs (M2b-R).** Avatars, images, NIP-05 documents and relays' NIP-11 documents load through
  `PublicHTTPSLoader`
  (package target `HTTPFetch`), never through `AsyncImage` or a shared session, which follow redirects without the
  host rule. Each loader has its own ephemeral `URLSession`: HTTPS only (no user information in the URL), the host
  checked before anything is asked (the host rule below), every redirect refused by the session's
  delegate (the redirect response fails the load, the target is never asked), a size cap per load while the body
  streams (8 MiB for an image, 4 MiB for an avatar, 256 KiB for a custom emoji, 64 KiB for a NIP-05 document, 256 KiB
  for a NIP-11 document) and on a declared `Content-Length`, one 10 s deadline for the host check and the request together
  (a load that has not finished by then fails as `timedOut`, in either step; the session's own 10 s timeouts for the
  request stay as a second bound), no cookies, credentials or URL cache. The session never follows a redirect: a public
  host that redirects into the local network is what the rule exists to stop. Pictures and link pages may follow three,
  because the usual media hosts send to their CDN (without it none of their pictures showed): the loader reads the
  target from the answer and asks for it as for a new URL, with the HTTPS and host checks above, in the same deadline.
  NIP-05 (which forbids redirects) and NIP-11 documents follow none.
  A picture of a post is uploaded by the same loader (`HTTPSUpload`, a `PUT`) under the same checks: no
  redirect is followed, the server's answer is read up to 64 KiB, and the deadline is 120 s, because the file is up to
  5 MB and the network may be slow.
  Errors carry no text. Images decode as thumbnails sized for the box that shows them (ImageIO), never the full image:
  an image drawn to fill a square box (an avatar) is decoded so that its shorter side covers the box, since fitting
  its longer side into the box would leave filling to scale it up, and its longer side is at most 4 times the box's
  side and never more than the image's. An image that declares more than 64 megapixels is refused before it is
  decoded. The image cache is built over this
  loader. The app keeps one image loader for every image from a profile or a note.
- **Host rule for loads (M2b-R).** The name as written must be a public host name (the route rule: no IP literal,
  `localhost` or local-use name). Then the system resolver (`getaddrinfo`, injected so tests answer from a table)
  resolves it, and the load is refused, unasked, when it does not resolve within the load's timeout, or when any
  address it resolves to is not public (`HostAddress.isPublic`): loopback, unspecified, private (10/8, 172.16/12,
  192.168/16), CGNAT (100.64/10), link-local (169.254/16, fe80::/10), the old site-local (fec0::/10), unique local
  (fc00::/7), multicast, reserved IPv4 (240/4, broadcast) and local-use NAT64 (64:ff9b:1::/48), and the IPv4-mapped,
  IPv4-translated (::ffff:0:0:0/96), IPv4-compatible, NAT64 (64:ff9b::/96) and 6to4 forms of a refused IPv4 address. One refused address refuses the
  name, since the connection may pick any of them. Documentation and benchmarking ranges are allowed: they reach no
  local host, and proxies that answer every name with an address of their own (198.18/15) would otherwise stop every
  load. What it does not cover: resolving and connecting are separate steps, and `URLSession` resolves the name again
  when it connects, so a name whose answer changes in between (DNS rebinding) or a configured proxy that resolves
  names itself can still reach a local address. Connecting to the checked address would need an HTTPS transport of
  our own (TLS with the name for SNI and certificate checks over a socket to the address), which is not built; it is
  a known limit.
- **Relay names.** One relay has one name, `RelayURL(normalizing:)`, which the pool, the store (coverage, filter shapes,
  learned limits, the relays an event was seen on) and the settings all use; the route rule
  (`RouteDiscovery.usableRelay`) takes that name and adds the host rule, the length and the port range. The name is `ws`
  or `wss`, the scheme and the host lower-cased, without user information, query, fragment or a trailing slash, and with
  the port written without leading zeros and left out when it is the scheme's default (443 for `wss`, 80 for `ws`):
  `wss://host:443` and `wss://host:0443` name the relay `wss://host` names, which is where the socket connects, so
  keeping them apart would open a second socket to one relay and split its coverage. A port that is not one number of
  one to five ASCII digits is not folded, so a refused address never folds into a usable one. `ws` and `wss` of one host
  stay two relays: they differ in transport security, and a list that names one does not vouch for the other. An address
  with a control character (C0, DEL, C1), a line or paragraph separator (U+2028, U+2029) or a bidi control (U+061C,
  U+200E, U+200F, U+202A to U+202E, U+2066 to U+2069) anywhere, raw or percent-encoded in the path, is refused: in the
  settings or diagnostics a bidi control makes one relay's name read as another's, and a control character or a
  separator breaks the line it is shown or logged on. Refusing is not enough where a name is shown: a refusal repeats
  what was typed, and a stored list can hold an entry the rule now refuses, so the settings show and speak a relay name
  in its display form (`RelayURL.displayForm(of:)`), every refused character replaced with U+FFFD. Other escapes stay as
  written, since relays name paths with them; an escape that cannot be read (a `%` without two hex digits, or bytes that
  are not UTF-8) refuses the address, since the check cannot tell what it decodes to. The folds give some relays a new
  name; there is no released build, and nothing is migrated: rows under an old name (coverage, filter shapes, learned
  limits, seen relays) stay and are not read for the relay's new name, so its coverage claims nothing and its history is
  paged again, which coverage allows, and its limits are learned again. Relay lists are stored as events and read
  through the rule each time. A bootstrap list with both spellings of one relay (`wss://host` and `wss://host:443`)
  loads with each relay once, the first spelling kept, since the second would be a duplicate the save refuses and the
  screen could save nothing until it was removed by hand; the stored JSON changes only at the next save. An entry the
  rule now refuses stays in the loaded list with its reason, and the sync leaves it out.
- **Relay WebSockets (M2b-R).** A relay's socket checks the name only (`usableRelay`), not the addresses it resolves
  to, and refuses every redirect of the upgrade: `URLSessionWebSocketTask` follows a redirect by default, so a relay
  answering its upgrade with a redirect could send the upgrade, and the REQs after it, to any address, an IP literal
  on the local network included, which the name check never sees. The refused redirect fails the task, and the
  connection closes like any failed attempt (a `closed` without a code while connecting), so reconnects back off as
  usual. The cost is that a relay that redirects its upgrade does not connect.
- **NIP-11 documents (M2b-R).** A relay's document loads through the same loader, so the host rule above applies to it
  and every redirect is refused: a relay list could name a relay whose document redirects into the local network,
  and the old fetch, on a plain session, followed it. A `wss` relay's document is asked at `https`; a `ws` relay gets
  none, since the loader is HTTPS only (App Transport Security refuses plain HTTP anyway) and NIP-11 is a hint: such a
  relay runs on the defaults and on limits learned from refusals. This is stricter than the relay's WebSocket, which
  checks the name only (and refuses redirects): no relay on a local address is allowed on purpose (routes, the settings and the bootstrap
  relays all pass `usableRelay`), so a relay whose name resolves to a local address loses only its document, and
  checking the socket's addresses too would need the transport of our own named above.
- **A document is asked for once a day (`RelayPages`).** It is a connection too, and each pool asked for it at every
  session, and at every return as long as it could not be read. One keeper for the whole app now stands between the
  pools and the loader: it answers for 24 hours from what the relay said, over launches, in a file in the caches
  (`Relays/Pages.json`), which drops what is older. Two accounts that start together ask once. A document that cannot be
  read waits a day as well: the defaults and the limits learned from refusals serve until then. Three failures do not
  count, since perhaps the relay heard nothing: no connection at all; a name that resolves to a local address, which is
  how the sign-in page of a train's Wi-Fi looks; and no answer in time. The loader's 10 s run while the name and the
  connection are looked for too, and the network of a tunnel is there and carries nothing: a day without the documents
  asked for there would be a day without a relay that searches. A relay that hangs is asked again at every return for
  that. A relay the ledger holds back ("Connecting anew has a floor") is not asked for its document either. The numbers
  saturate as before, and of the NIPs a document names the 200 lowest are kept.
- **App (M2b-5c).** The app keeps one GRDB store per account in Application Support and the confirmed account in the
  user defaults; the next launch opens it without the entry screen and starts the home sync from the stored discovery
  result, with discovery running again in the background ("Launch from the stored discovery snapshot (M2b-L)"). The account's `Sync` follows the lifecycle (`Sync.follow(lifecycle:)`: subscribe, then the
  snapshot) and the network path. Mobile data mode is a setting (automatic, on, off; automatic is the default): in
  automatic, a constrained or expensive path turns it on, and where a limit counts the sync switches budgets while it
  runs (the plan is made again with the other budget; the pool's session limits change with it). Saving other settings restarts the
  sync with them. The entry screen takes an npub, an nprofile or a NIP-05 address in one field with a paste button (no
  QR code), runs discovery on the account's own store, and shows the name, the avatar (HTTPS from a public host only)
  and the follow count before "Start read-only with this account". Its error messages never repeat the entry, and
  nothing logs it. The store of an account that is looked up but never confirmed is deleted, and the account stores
  are kept out of device backups (they are a cache that can be fetched again). While the network path is unavailable,
  mobile data mode keeps its last decision, and when the path returns the mode is set before the sync resumes, so a
  metered link never starts with the normal budget. A stored setting from before the three modes that says mobile
  data is off reads as automatic, the default.
  The Home tab shows the home timeline (M2b-6b part 2, "Home on the account's sync"); the sync status (discovery
  phase, plan, events received, a pause) is the first section of relay diagnostics. Relay diagnostics lists the plan's
  relays with the share of follows covered, the authors without a usable route by reason, the degraded relays with the end of their
  cooldown, the route sources, the notes and each relay's resume results. Learned relay limits are kept in the store's
  `learned_limit` table, so a relay's learned limits survive a restart.

### Query layer (decision 0005, section 2)

The query layer's relay reads run in the sync machine beside the home sync (`QueryPagers`, `SyncMachine+Queries`),
with its pager, page caps, slot rules, AUTH stall and retention gate, and every claim goes through the shared recorder
("Sync, coverage and gaps").

- **Relays (`QueryPlanner`).** A query with authors reads each author's write relays (kind 10002, else the kind 3
  relay map), then the home plan's relays for that author, then the account's own read relays; a query without authors
  reads the own read relays. In "own relays" mode every query reads only the own read relays (owner decision 9).
  Index relays, relays that cannot serve the account and degraded relays are left out; open relays come first. At most
  3 relays per author or recipient (2 in mobile data mode), and 8 of the own read relays (3) for a query that names
  nobody, a hashtag's or the mentions': what one of them alone holds would else never show. Pages hold 50 events (20 in
  mobile data mode), and a query in mobile data mode says so when it ends.
- **The account's own lists (`QuerySpec.ownLists`, `OwnLists.swift`).** Every relay of the account's kind 10002 is
  asked, those to write to and those to read from, 20 at most, in both modes and never an index relay. In mobile data
  mode the open ones are asked; own read relays of the home plan count as open, since Home connects to them and right
  after a start nothing is open yet; and never fewer than for any other question about a person. The lists of people are
  asked of the first five write relays as well, whatever the network (`Sync.refreshPeopleLists`): only the screen that
  shows them asks, and it says so when one of the account's relays did not answer or was left out. Such a question
  reaches a year ahead of this device's clock. The machine remembers when a relay answered it (`ownListAnswers`) and
  leaves that relay out for 15 s when the identical question comes again; one that said nothing is asked again, and a
  question that still runs is shared, not cut off. It records no coverage, so none is loaded for it.
- **What is paged.** On each relay a query pages from the top of the newest stretch of its window (its floor up to its
  `until`, never past now) that the relay's coverage lacks, down to its floor, newest first, with the relay's current
  limits, at most `pages` pages and for at most 10 s (`queryTimeLimit`). Paging only the newest hole would let a query
  end complete over older history no page asked for; covered stretches below the top are paged again rather than
  split into ranges, as a resume does. Authors are grouped by that top; above `resumeGroups` tops they page as one range
  from the highest. Each REQ sent records its shape.
- **What a range claims.** A completed range (a NIP-67 `finish` hint, or two empty pages) claims its whole window; an
  empty answer at the range's oldest second (a one-second range, or the retry of `since` after its events came) is
  asked again over the same second, so it too needs a second empty page (or a hint), and one whose page count ran out
  first stays a hole. A
  range cut short (out of pages or time, a saturated second, a relay that went away or silent, a pause) keeps the top
  its pages fetched per author, as a gap fill does, since a query is a user's read. That top is recorded under the
  query's filter with only its authors narrowed, so its kinds and tags stay. A cut query without authors claims the top
  every one of its pieces fetched, for the filter as a whole. Mentions pick their windows from the coverage themselves
  and ask again for some time below it (`QuerySpec.asksAgain`): for them a saturated second counts as fetched, since
  anybody can fill one. A refusal, an `auth` hint, an AUTH
  question and a relay that cannot serve the account claim nothing. An event the store did not write cuts the claim
  above it. A relay's `max_limit` or message size changing under a range restarts it with the new limits
  (`limitsRestarts`), so no page is judged against a limit the relay lowered. A replaced session pages the range again
  from its start on the new session.
- **Retention.** Retention waits for every query range as for the home sync's, and a query range asked while retention
  waits or runs is held and starts when it finished, so no query claims a range over events retention evicted.
- **Slots.** A query range on a relay whose slots the live stream holds makes the stream yield, as a home range does
  on a one-slot relay; the stream goes out again when the relay's pages ended. When the last query range there ended,
  the stream's page up to itself gets a new follow-up budget, as after a discovery fetch: counted against the
  resume's (`liveFollowUps`), a few queries would use it up and leave Home a gap row where the stream was away.
- **A query that searches records nothing.** A query with a NIP-50 `search` records no shape and no coverage: it is one
  page in the relay's own order, which covers no stretch of time. (A timeline of a search does record, under a shape
  with its words: decision 0005, section 4.) It asks only the relays its spec names (`SearchRelays`), each once for one
  page, whose order is the relay's; what each found comes as `.found`, in that order, once it is stored. Its answers are
  checked like any other's, except that no event is held against the search text. What a relay says to a search teaches
  nothing about its limits for other requests, and nothing about what else it serves: a search it wants AUTH for ends
  alone when there is none, and the relay stays a route. Events past the request's limit are dropped, since any post may
  answer a search.
- **A lookup records nothing.** A query whose spec says it records no coverage (`recordsCoverage: false`: a profile's
  lists, kinds 0, 3 and 10002) records no shape and no claim and pages from the top of its window whatever the
  coverage says: a replaceable lookup is not coverage (decision 0005, section 2), and a claim would let the next open
  skip the newest version. It ends complete or partial like any query. Such a spec is not equal to the same filter
  that records, so the two never share a fetch.
- **How a query ends.** Complete when every relay asked has the window covered, or had nothing missing; else partial,
  with its reasons: no relay (for the query, or for one of its authors), a relay's range stopped (and why), events the store did not write, a pause (background
  or no network path), mobile data mode. Cancelling a query cancels its requests and records nothing more.
- **The query stream.** `Sync.query(spec)` returns a stream: `.local`, the store's events for the spec's filter over
  its window (none for a search: no stored event matches one), first; then `.stored`, the matching events of each batch
  the store writes; and `.ended` with the fetch's end. The stream subscribes to the store writer before it reads the
  store, and the writer holds what comes for it until the local result went out: a batch written in between is in
  both, never in neither. `query()` returns as soon as the local result went out: its fetch joins the shell's input
  queue in that turn, ahead of the stream's own termination, and a pump of its own handles it, so a busy queue never
  holds the local result back. The writer also sends `.ended`, so it follows every batch written before it (the pool reports
  a request's end only after it stored the request's events). The stream goes on with `.stored` after `.ended` until
  the caller stops reading it: a bounded list still takes what the store writes later. A caller that reads the store
  its own way (a profile reads its window with the posts' context) asks for no local result (`readsLocal: false`): no
  store read and no `.local`; the rest is the same.
- **What a query reads back (`Sync.queryCoverage`).** Where a spec is covered now, within its window, read from the
  store's confirmed claims: for each author the ranges that every relay the planner picks for it now covers,
  intersected over the authors. Not Home's rule (any relay): a relay that holds a person's few old posts covers all of
  their time after one page, and what a busier relay's first pages left out would count as read and never be asked
  for. A relay without any coverage of the author does not count, nor one the caller leaves out because it did not
  answer (unless that leaves none); without a network path any relay's coverage counts, so what is stored shows. Every
  recorded shape that implies the query counts, the home sync's too. A search and a lookup have none. The claims of a
  query are written before its end goes out, so a read after `.ended` holds them.
- **Sharing.** Identical running specs (equal `QuerySpec`, whose tag values and search text compare by their UTF-8
  bytes, as relays compare them) share one fetch; a spec whose fetch ended starts a new one,
  which its coverage now makes short. When the last stream of a fetch terminates, the fetch is cancelled: its requests
  are cancelled, nothing more is recorded and no end is reported. At its start the shell reads the authors' stored
  kind 3 and kind 10002 and the stored coverage, every shape, of the relays the planner picks
  (`SyncMachine.queryRelays`), in the input that starts it, so the plan cannot change in between. A relay whose
  coverage cannot be read starts with none, which only fetches more, and is noted.
- **Sessions.** A query uses the relay's session, else opens one with the discovery role (the socket cap, not the
  relay budget) when the cap has room, else takes the socket of an idle session (below), else that of a session by-id
  lookups alone use ("Resolvers"); it takes no other socket, and a request without a session ends as refused. The home sync comes first (decision 0005, "Priority"): a query's session is no reserved socket at the home
  sync's start, and when the cap refuses a home session, a session queries alone use gives its socket after
  discovery's do; the query's requests there end as refused at once. A query's session is idle after the input in which
  no query range pages or waits for retention on it, unless the home plan reads the relay or discovery runs. Discovery
  does not close a session a query uses, and a re-role waits for the queries on its relay, as for a discovery fetch.
- **Idle sessions (`Sync+IdleSessions.swift`).** A session opened for a query, a by-id lookup, the outbox, an index
  relay's question or a timeline in Home's place stays for 30 s after its last use, on every network. It closed at once
  before, and the next quote of the same screen connected again, which is what relays count ("Connecting anew has a
  floor"). An idle session holds nothing back: whoever finds the cap reached takes the one not used for longest first,
  be it Home, discovery, a query, a lookup or a post, so four idle ones never leave "session limit" to the next. A post
  that waits for a socket is told when a session becomes idle. It closes with the others in the background, and at once when there are more
  sessions than the cap allows, and when its connection is not open: the pool would connect again for nobody.
  A profile's queries are queries like any other ("Profiles"). A plan (the start or a replan) keeps
  the role of a session open on its relay, so after its commands the sessions whose role is not their plan role (one a
  query opened before it) are re-roled: the account's own read relay kept open, an outbox relay in the relay budget.
- **Mutants.** Each forbidden claim keeps a debug-only switch (`CoverageMutant`) and a test that must fail under it: a
  page without EOSE or closed with CLOSED counted as answered, a range out of time or cut short claiming its whole
  window, a range cut short recording its tops without the query's tags, an unstored event ignored, retention running
  while a query range pages, fewer events than the limit completing a range, a page planned over the relay's
  `max_limit`, a search recording its shape, a lookup recording its shape or claims or skipping a covered window, and
  a withdrawal that adds coverage.

### Outbox, relays and modes

| # | Decision |
| --- | --- |
| R10 | **Default bootstrap relays:** yabu.me, relay-jp.nostr.wirednet.jp, r.kojira.io, relay.damus.io, nos.lol, relay.primal.net, purplepag.es, directory.yabu.me (at least one non-Japanese relay stays in the defaults). They are used for discovery only: kind 10002, 3 and 0 of a newly entered npub, followees' kind 10002 through the index relays, a fallback for authors without kind 10002, and links without relay hints. They are not used for normal outbox reads or for writes. The user can edit the list in settings. **Index relays** (owner decision 2026-12-08, after S1): purplepag.es and directory.yabu.me are asked for kind 10002, 3 and 0 in discovery and are never a read route: they hold relay lists, not notes, so they are left out of every route step (an author's kind 10002 or kind 3 map or NIP-05 relays naming them included), of the account's own read relays, and of the bootstrap fallback route (a fallback route is a read route, and the owner's rule is "never as a read route"); any spelling counts, compared by host whatever the scheme, port or path. For the followees, discovery asks purplepag.es first, then directory.yabu.me for the authors it had nothing for, then the other bootstrap relays for those still missing. In the S1 data, measured with purplepag.es not used, directory.yabu.me raised the share of authors with a kind 10002 from 36.0% to 51.2% and cut the authors left on the bootstrap route from 45.5% to 21.3%; its gain on top of purplepag.es was not measured. |
| S1 | **Each followed author is read from 2 relays where possible** (greedy set cover), a smaller budget for resume bursts. The first form had a budget for everybody, 20 relays and 8 in mobile data mode; since the owner's wish of 2026-12-30 it is a limit the user may set ("As many relays as it takes", below), and the two numbers are what the limit starts with. Somebody without any relay list, who has only the bootstrap route, is read from every bootstrap relay that is in the plan anyway: nobody knows which of them they write to, and of the most active such person in a measured list the first two lacked more than half of the posts. They count in the choice like the others (two at most), so no relay is chosen for it and no connection opens; it cost 4 to 10 % more events. Relay diagnostics shows the share of follows covered. Coverage was measured locally in M2b-5 on real follow lists chosen with the owner (aggregates only; no data is committed), and the owner fixed the defaults and the planner on 2026-12-08: **20 and 8 stay**, and the account's own read relays take at most half the budget (variant A, below). Measured with variant A (1,085 users, weighted over two hops): at 20 relays a mean 0.999 of follows covered, no user below 95%, a mean 0.974 read from 2 relays where possible; at 8 relays 0.986, 2.6% of users below 95%, 0.904. With own relays first and no cap, 21.5% of users fell below 95% at 8 relays. |
| R7 | **Mobile data mode:** automatic when iOS reports the network path as constrained (Low Data Mode) or expensive, plus a manual setting (auto / on / off). It lowers the number of relays only where a limit counts ("As many relays as it takes", below; once the phone has been on the new network for 60 s, so that a station's Wi-Fi does not turn 8 relays into 20 and back; at a start, in the background and by the setting at once: `NetworkBudget`), shows pictures (avatars, custom emoji, media, link previews) only from the cache and reads no link page (tap to load the rest; "Resolvers"), fetches fewer kinds and smaller pages, and does not refetch cached profiles. Placeholders keep their exact reserved size, so switching modes or tapping to load never changes a row's height, except a link card whose page a tap lets the app read, which sizes to that page, a read card whose picture a tap loads when its page stated no size, which takes the picture's aspect, and a single picture without `imeta dim` whose picture the cache holds or a tap loads, which takes its aspect: all declared changes ("Content-sized rows"). The settings screen shows the cost of each option. |
| R8, R9 | **Own-relays mode** beside the outbox model: read everything only from the account's own kind 10002 read relays (marked `read` or unmarked). This is also what the owner calls "10003 mode". The settings screen says that authors who never publish to those relays are not shown. Authors outside the relay budget are listed in relay diagnostics, not as gaps; in own-relays mode every own relay is asked for everybody, and the diagnostics list the follows of whom it found nothing lately. How the mode is held: "My relays only" below. |
| R4, R5 | **NIP-77 (Negentropy) in M2c**, after REQ sync works: our own multi-round implementation (fingerprint mode included, not just one round of id lists), checked against fixtures from the reference implementation. Support is probed per relay (NIP-11 is wrong in both directions) and cached; the REQ path always stays. `NEG-ERR` (`blocked`) and `CLOSED` are treated as signals to retry or narrow the window, not as permanent; ids are deduplicated across rounds and fetched in small chunks (about 50 per `REQ {ids}`, never above the relay's limit); large `NEG-MSG` frames respect the relay's message size limit; a relay's sync cap learned from a refusal is persisted. The live REQ starts at the reconciliation start time. **Built so far for the daily look alone, and smaller than this:** "The daily look by NIP-77" below. |
| R14 | The modes are in v1. M2c may run in parallel with M3 and finishes before M8. |

### As many relays as it takes

20 relays, and 8 on mobile data, was the owner's decision of 2026-12-08, made on follow lists chosen then. In daily use
some people were missing, on mobile data above all, and on 2026-12-30 the owner asked for another way of counting. This
replaces it, on mobile data too: a connection costs a few kilobytes, and more relays bring more copies, not more posts.

- **`OutboxPlanner` stops when everybody has two relays**, or when no relay left brings anybody anything. The order is
  the old one, the relay that brings the most people first. A stop of its own, 60 (`OutboxBudget.most`), is for lists
  that would need hundreds. Home and a timeline shown in its place share it: the side machine plans with Home's relays
  already taken, and plans anew when Home's change (`SyncInput.othersRead`). The pool holds 72 sockets, so twelve are
  left for questions, posts and profiles.
- **The two numbers still count** with "My relays only", where each relay is asked for everybody and one more is more
  events; in Low Data Mode and Low Power Mode (`savesData`), where the user told the phone to save; and with a limit of the user's.
- **The limit is a switch of its own** (`SyncSettings.limitsRelays`). Settings from before it hold both numbers also when
  nobody touched them, so a stored 20 and 8 without the field means no limit and any other pair is a limit that stays.
- **Gone relays** (`GoneRelays`, pure). A try counts against a relay when it fails while another relay is open, so a day
  in a tunnel counts against nobody. One that failed over 20 hours and more, with no connection between, is gone: the
  planner does not choose it. 20 hours and not 24, so that somebody who opens the app each evening tries it each
  evening. A gone relay is asked one small question a day, for the newest posts of those who name it, one relay after
  the other and once Home has what it came for; the connection that opens strikes it from the list, and the plan is made
  anew. A read relay of the account's own that nobody followed names is asked for the account's own posts, since a
  filter that names nobody asks for everybody's. The days on which a try failed are counted beside the first and the
  last one, 20 hours apart like the tries: the advice on the account's own list names that number, and the time between
  two failures would call a relay silent for all the days the app was closed. Kept with the account's settings; a relay
  that neither the account nor anybody it follows names any more is dropped. With "My relays only" none is gone.
- **Somebody whose relays are all gone** gets the bootstrap relays as a route, as somebody without a list does. Coverage
  and gaps are judged on it as on any planned route.
- **The few wait.** With more than 20 relays in the plan, one that is not the account's own and brings one or two people
  resumes only once the network held for 10 s (`SyncConfig.steadyAfter`). It counts neither as resuming, so no pull waits
  for it, nor as missing: like every relay's, the newest range of its people is no gap row until it answered. The silent
  backfill waits for it.

*Not chosen:* a larger fixed number. It would be too small for one list and make another connect for nothing. *Not chosen
either:* to let a gone relay be the last choice of the greedy loop. Most of them would still be chosen, since they are
all their people have left to give, and each takes a place and 10 seconds.

### The daily look

"Covered" says that a relay answered for a time, not that somebody writes to it, nor that every post was there when it
answered. Both are missed for good, and no gap row can say so. Two ways were weighed and not taken: asking again for some
minutes at each return, since most posts that come late come much later than that; and asking relays that nobody names for
people who are quiet, which would open hundreds of connections and find next to nothing.

- **`DailyLook`** is part of the sync machine (`stepLook` after every input), so the world loop runs it as the shell does.
  It begins when the last one ended 20 hours ago, the path costs nothing, the app was open for 60 s and neither a resume
  nor the backfill runs. The shell says of whom nothing is stored for three days, or that Low Power Mode is on: then it
  tries again 15 minutes later.
- **Whom it asks.** Each open relay for those who name it and those it is read for, and up to two bootstrap relays that
  are not open. One question for the last day, one for three days of whoever was quiet. Two relays at a time, 500 events
  a page (`QuerySpec.pageSize`), ten pages a question. An answer that was cut goes on at the second it reached.
- **It claims nothing.** Its queries have `recordsCoverage` false, so coverage, gaps and the end of the list are what they
  were. What it brings is stored like anything else and is a late insert for Home (R11).
- **It gives way**: to a query of the user's, whose relay it leaves at once, to a gap being filled and to a slice of the
  end. The background, a metered path and mobile data mode stop it. The relays it finished are kept with the account,
  and it goes on with the others within a day.
- **What it learns** (`LearnedRelays`). When it is done, a relay that brought posts of somebody is read for them too, if
  those posts were new to the store, are older than an hour, and none of the relays they are read from is known to have
  them. The proof is the insert: an event is verified before it is stored, so somebody signed it and this relay sent it.
  `event_seen` alone would be none, since it notes copies nobody checked; it serves only to rule a relay out. One relay
  for each person, the one with the most such posts. It is dropped 30 days after the last post that only that relay had,
  and with the follow.
- **The choice of relays itself does not use it.** `OutboxPlanner` chooses by the relay lists as before and adds what was
  learned at the end: free where the relay is read anyway, else on a place that is left. So a limit keeps its number.

### The daily look by NIP-77

The look asks for a day of which nearly everything is stored. NIP-77 (negentropy) lets both sides find out what the other
lacks without naming what both have, so a relay that offers it is asked that way.

- **`Negentropy`** (`NostrCrypto`, pure) reads and writes the messages of protocol version 1: ranges in the order of time
  and id, each skipped, told by its fingerprint or id by id; sixteen parts for a range that differs, ids below 32
  entries. A message too long for the relay ends with one fingerprint for the rest, which goes on in the next. Its
  messages were compared once with those of a widely used implementation in another language and were the same; the test
  keeps a talk of known bytes.
- **`RequestOperation.compare`** (`RelayCore`) is one request to whoever asks: NEG-OPEN with what is stored
  (`RequestSpec.known`, filled in by the shell as the request goes out), as many NEG-MSG as it takes, then the missing
  ids in REQs of the same subscription, up to 500 each and within the relay's own limits. It ends as
  `ChunkEnd.compared`, or as a fetch that failed does. The pager takes the piece as done without a page
  (`RangePager.skip`).
- **Whom it is asked of.** A relay whose NIP-11 document names 77. That document is wrong in both directions: one that
  can and does not say so is asked as before, and one that says so and cannot costs one refusal a day.
- **Every failure falls back** (`DailyLook.plain`): NEG-ERR, CLOSED, NOTICE, a dropped connection, an answer that cannot
  be read, or the time limit of a query. The same question goes out as a REQ with a time limit of its own, and the relay
  is asked with REQs for the rest of this look. What came before is stored and stays.
- **What the relay says is a claim.** Lengths are checked against the bytes that are there and no number runs over. It
  may name 5,000 ids and send 20 messages, so it can neither fill the memory nor talk for ever. Only an event that was
  asked for counts, once, and only when the question itself admits it: another author, kind or time is dropped, as for a
  REQ. A relay that sends fewer than half of the ids it named is asked plainly: some are missing at an honest one,
  because they ended or were deleted meanwhile. One that keeps quiet about single posts it has cannot be told from one
  that lacks them, no more than with a REQ. The look claims no coverage either way.
- **A limit is not said.** A relay may compare only as many of its newest events as it sends for a REQ. A REQ is paged
  past that and a comparison is not, so its word counts down to the oldest event it spoke of (`Comparison.end`). When
  something older is stored here, or nothing at all, the time from there down is asked with REQs. That costs a few small
  questions where a relay has less of somebody than others do.
- **`event_seen`** notes the known events the relay said it has, as if it had sent them. Without that, "none of the relays
  they are read from is known to have them" would be wrong and `LearnedRelays` would add relays for nothing.
- **Measured once** in a made-up world of 300 people over 120 relays, a third of which never open, with 98 % of the day
  stored: 3.1 MB came down and 0.16 MB went up with REQs, 1.3 and 0.12 MB with every second relay offering NIP-77, and
  0.08 and 0.11 MB with all of them. The same posts were stored each time.

*Not chosen:* the backfill, gaps and the user's questions. They ask for what is not here, where comparing first only
costs a round trip, and their claims of coverage rest on pages.

### My relays only

What the user gets is in the spec, "Relays and data". The planners knew the mode from the start; what went around them did
not. So the rule sits where every read has to pass, and nobody who wants to read has to know of it:

- **`ReadRule`** (pure) says whether a request may go to a relay, by the request alone: its kinds, authors, tags and
  search words. The exceptions are in it, each as narrow as its reason: any search; kind 1059 for the account on the
  relays of its kind 10050; the account's own replaceable lists on its write relays and the index relays; its lists of
  people and sets of emoji, and the kind 5 events that name one of those by its address, on its write relays alone; the
  account's kind 10002 on the bootstrap relays. One filter that is not allowed holds back the whole request.
- **The newest own list, before it is changed** (`Sync.newest`), is looked for as in the other mode, because that belongs
  to writing: the change goes to the index relays with a newer date, and would replace a version there that this device
  never saw. When the relays of the stored kind 10002 are gone, the bootstrap relays are the only way to a new one. So
  the rule cannot say that a launch leaves these relays alone; discovery does.
- **The account's own lists at other times** need no exception of their own: the rule lets them pass on the write
  relays, and the question for them (`QuerySpec.ownLists`) goes to those in this mode too.
- **Two gates** ask it. `Sync.ensureSession`, the only way to a socket, takes what the session is for: posts unless
  something else is said, a request with its filters, or writing. `RelayPool.submit` asks once more for every request
  (`RelayPoolEnvironment.mayRead`), because a session opened for writing or for a search is open for everybody.
- A query that names its relays loses those the rule forbids before it is planned, so it ends as one without a relay to
  ask and not as one whose relays failed.
- The rule reads the stored lists, and takes the read relays in use as well while Home moves to those of a newer list.
- **Discovery** in this mode asks the own read relays for the account's lists, or the bootstrap relays for its kind 10002
  when there is none, then the relays that one names; in the background the own write relays as well. It looks for no
  relay list of anybody else.
- **Gaps.** Coverage by the union of the relays would call a time covered that one empty relay was asked for, while
  another own relay still has posts of it. So each own relay is judged by what it gave itself (`OwnRelayGaps`). A relay
  without any coverage of an author says nothing about them, and one that is not open counts up to where it was read. A
  gap shows once that same relay answered above it, a hashtag's too: one that opens and refuses is named in relay
  diagnostics (`FilterMask.leftOut`) and has no row.
- A remote signer has a pool of its own, without the gate: nothing of a timeline passes there.

*Not chosen:* a check at each caller. The next one to be written would forget it.

### Outbox

How an event the account wrote gets to the relays (spec, "Writing", W6). `PublishPlanner` picks the relays and
`OutboxMachine` says what is sent when, both pure; `Sync+Outbox` stores, connects and sends. The app hands
`Sync.publish` a signed event: nothing below it knows a key.

- **Stored first.** The event and its outbox entry (the signed JSON, the time, each relay's state) are written in one
  transaction, and announced like a relay's event, before `publish` returns. The entry stays until the event is done, so
  a relaunch goes on with it, from the stored relays, before discovery has finished. Retention keeps an event whose
  entry is there.
- **Relays.** The usable write relays of the account's newest kind 10002, then two read relays of each person a `p` tag
  names, from their newest kind 10002, else the relays the `p` tags name; 20 in all. The people are served in rounds, so
  the limit cuts everybody's second relay before anybody's first. NIP-65 says all read relays of a person: a reply or a
  quote that tells no more than two people goes to up to four of each, and so does what deletes a post. A heart or a
  repost stays at two: it would open twice as many connections for something nobody misses. Index relays are left out:
  they hold relay lists. Without an own write relay `publish` throws, and nothing is stored.
- **What the account says of itself** (`AccountRecord`: its profile, follow list and relay list) goes to its own write
  relays and to the index relays, and to nobody its tags name. A relay list needs no list before it: it goes to the write
  relays it names, to the index relays and to the write relays of the stored list, where others would go on reading the
  old one. Each of those stays the account's own for AUTH until it took or refused the new list. The index relays come on
  top of the limit of 20. Each record is replaced as a whole, so the app asks for the newest one first (`Sync.newest`)
  and writes nothing without an answer. An answer the store could not write is none. The first five write relays and the
  index relays decide whether there is an answer. Beside them all other relays of the account are asked, on mobile data
  too, for 4 s (`QuerySpec.timeLimit`) in place of 10: a newer version that one of them alone has is found, and changed.
  They do not decide, because a read relay that has been gone for a year would else forbid every follow. The same holds
  for the account's lists of people, without the index relays.
- **After a new relay list** a discovery in the background moves Home and Mentions to it, and every event no relay took
  yet gets the new write relays beside those it has: at once, and again when a run restores the outbox, since the one
  that took the list may have ended first. The stored profile and follow list get entries of their own for the write
  relays the list added, stored before `publish` returns; the events go as they were signed. A relay that has them
  already stands in the entry as `taken`: it counts as sent, so it is never listed as unsent, and Discard cannot delete
  the event.
- **Lists the store lacks** are asked from the index relays once per event, for 5 seconds; with "My relays only" from the
  account's read relays, and the relay a `p` tag names is not used then. The account's own relays do not wait for it.
- **Each relay is tried on its own.** `OK true` and `duplicate:` are done. `blocked:`, `invalid:`, `restricted:`, `pow:`,
  `mute:`, `unsupported:` and `auth-required:` are final: another try gets the same answer, and the last one comes only
  after AUTH was refused there (an AUTH that merely failed, by a timeout or a signature that failed, is an `error:`).
  Anything else (`error:`, unknown words, no answer in 30 seconds, a connection that failed) is tried again after 30
  seconds, doubling up to 2 hours. The 30 seconds for an answer begin once the relay is connected. A relay that could not
  be reached was tried for everything that is due there, or each event would open a connection of its own.
- **One line for each relay** (`OutboxMachine+Line`). The pool gets one event for a relay, the next after the answer to
  it: with all of them handed over at once, their 30 seconds ran out while they waited behind each other, and each was
  tried again by its own clock. The line goes by the event's own date, then by the order in which the events were stored
  (a thread's posts are stored in one second), and by the stored time for a wrapped message, whose date is made up. A kind 1 or
  1111 waits for the posts it answers (`Event.replyReferences`) while they wait for the same relay, or while their
  people's relays are looked up: nobody should see an answer to a post that is not there. Nothing else waits for another
  event. A relay that never answers therefore gets the first post of a thread alone, for as long as that is tried.
- **A limit stops the line.** `rate-limited:`, and `rate-limit:`, which a common relay plugin says, are no failure of the
  event. Nothing is sent there but the first of the line, after 10 s, 20, 40, 80 and then every 2 minutes; after ten
  minutes with nothing but refusals the waits double up to 2 hours. A longer delay the relay names counts, up to the same
  2 hours. Any other word about an event opens the line. A limit that comes back within ten minutes starts with as long a
  wait as the last one took: a relay that allows ten posts and then two in three minutes refused 34 of the tries for a
  thread of 25 when each limit began at 10 s, and 10 this way, in 27 minutes instead of 24. Relays count refusals as
  well, and some ban for them. So the pool does not try again by itself either (`limitedPublishAttempts`; a request to a
  signer, which somebody waits for, keeps its three tries). A lost path and Try again change nothing of a limit. It is
  not stored: after a relaunch one try finds it again. `OutboxMachine.shown` has the entries as a screen shows them, with
  the relay's words at everything that waits behind them.
- **Three days** after it was written, the relays still waiting are given up. An event at least one relay took leaves the
  outbox then, or as soon as no relay waits. One that no relay took fails, and stays until Try again (three new days, and
  the relays are planned again) or Discard.
- **Offline or in the background nothing is sent**, but for the first 15 seconds after the app was left ("A look at
  another app"), and what was on its way is withdrawn from the pool without counting
  an attempt. Back online, events no relay took are tried at once. While a relay that wants AUTH for the whole connection
  asks the user about it, a send there waits up to 2 minutes instead of 30 seconds; one that wants it only for writing
  gets the 30 seconds, and the event goes out with a later try.
- **A relay nobody may connect to** ("Connecting anew has a floor") keeps its line until the hold is over: what was to go
  is taken back without an attempt, and a session that closes does not ask again, as it does for a send without a socket,
  since it may be the send's own. A screen says of a relay that refuses what it says of one that takes no more posts.
- **Sockets.** An open session is used, whoever opened it. Otherwise the outbox opens one as a query does ("Query
  layer"): within the socket cap, never in place of a session of the home plan or discovery, closed 30 s after its last
  use, so the next part of a thread or the next reply goes over the same connection,
  two at a time (a relay waiting for the user's answer does not count). A send without a socket waits for one, which
  costs no attempt.
- **Taking back what is still here.** A relay may hold an event it took, one it got without answering, one being sent now
  and one whose send was cut off. A kind 5 for an entry no relay may hold is not sent: both are dropped. For one a relay may hold, the entry ends,
  and the kind 5 goes to the relays that may hold it as well as to its own. Discard removes an event no relay took. The
  timelines hear of an event dropped here by a kind 5 that is neither stored nor sent.
- **What came of it stays** (spec, "How a post went out"). A done entry of a kind 1 or of a broadcast turns into a
  `Delivery`, each relay with its answer, in one write (`OutboxStore.keep`, table `delivery`, schema v5): the newest 500
  of each account. Other kinds leave nothing. `SyncState.deliveries` has them for the app. A kind 5 also goes to every
  relay a delivery says may hold what it deletes, beyond the limit of 20.
- **A broadcast** (`Sync.broadcast`) is an entry of a stored event with `isBroadcast`: its relays are the picked ones
  and nobody plans others. Its event is not the outbox's, so Discard never removes it, and it ends without a relay that
  took it as well. The relays get the stored JSON byte for byte. A relay that is recorded as `taken` starts over like
  the others, since relays lose posts; it keeps `mayHold` even when it refuses now, so a kind 5 goes there as before.
  `Broadcast.allows` refuses messages, ephemeral events and what others marked as protected (NIP-70), before the store
  is written. A protected post of the account's goes to those of the picked relays that are its write relays, and
  `PublishPlanner` plans no others for it: nobody's relay list is looked for. A stored kind 5 of the author refuses it too, since the store keeps what was deleted; one that comes later
  ends it. AUTH is as for any send: no relay is answered because of a broadcast. The call returns once
  `SyncState.outbox` shows the relays, so the page does not fall back to what was known before.
- **A check** (`Sync.check`) is one REQ by id to one relay, over the outbox's sockets, with a deadline of 10 seconds. It
  reads, so `ReadRule` decides: a relay it leaves out is not asked. An event found repairs the entry or the delivery. One
  not found changes nothing, since a relay may hide what it holds from a reader without AUTH.
- **An account that is not shown** sends through a sync of its own that runs nothing else (`Sync.sendOutbox`, the app's
  `OutboxSender`): no discovery, no home plan, only the event's relays and the index relays for missing lists. It ends
  when nothing is left that it could send; events no relay took do not keep it. Nobody can be asked there, so
  `auth-required:` is final only where the user said no before. Anywhere else it is an attempt, the run makes no other,
  and the account's next sync tries at once. Which relays are answered without a question does not change. An account
  never has two syncs: the sender has stopped before the account opens, and the session before its sender starts.
  Only a look for news may run beside the paused sync of the account shown (decision 0017).

**Wrapped messages** (kind 1059, spec "Direct messages") go the same way (`Sync.publish(wrap:)`, `MessageRoutes`),
but for this:

- A wrap's author is a key used once, so its entry names the account it belongs to (`OutboxEntry.account`).
- Its relays are those of its receiver's newest kind 10050, up to five, and no others: no write relay of the account, no
  index relay, no hint. An account's own copy goes to its read relays while it has no such list.
- It is announced like every stored event, and is never listed among the posts that were not sent: the conversation says
  so.
- What the messages wait for is above the sync: `MessageBox` looks up the receivers, seals, wraps and hands over, keeping
  each step before the next. The sync knows no key and no text. For an account that is not shown the `OutboxSender` runs
  the box before the sync's outbox, and once more after it for the account's own copies.
- Try again does not start the entry over: the box drops it and makes a new wrap. A wrap's date and the outbox's three
  days are what `MessagesModel.lead` counts back.
- Relays of the account's own kind 10050 are its own for AUTH: many hand wraps only to their receiver.

### Timeline

| # | Decision |
| --- | --- |
| R6 | **Anchor rule** (owner decision 2026-12-08). The ruler is the top edge of the visible area. The row that contains the ruler is the top anchor while it is more than half visible: its visible part below the ruler is more than half of its own height, or more than half of the viewport height (so a post taller than the screen that fills most of it stays the anchor). Otherwise the next row is the anchor; if no later row is visible, the containing row stays the anchor. This replaces the rule "first row whose top is at or below the ruler" in the picker, the container, the probe, the simulation and the restore, which change together, with one test per failure case: a tall post filling the screen with a sliver of the next row visible, and a top row scrolled almost past. The probe judges the row R6 names when a batch changes its pinned row's height (decision 0001, "How the probe judges"). One exception: the upper-half exception ("Gap load", "Anchoring"), where the fill of an upper-half tap on a load row that nothing followed keeps the row's lower neighbour instead, unless unread posts would then lie on both sides of the reader. |
| R11 | **Late inserts and removals inside the visible range** (multi-relay merge, backfill overlapping the viewport, a deletion, a late mute verdict on a new event): an insert or removal whose position is outside the viewport applies at once with anchor compensation. One whose position is on screen, including between a partly visible top row and the anchor, waits until that position is off screen, the user pulls to refresh, or the user taps the unread pill. On screen starts at the ruler, as the anchor does: what goes in under the top bar is compensated and moves no post being read, and waiting there would leave everything the relays bring after a launch at the newest post unseen. While the list follows the newest post ("Following"), a late change goes in at once, since every new post moves its rows anyway; so do the late posts a pull to refresh brought, when it ends. No visible post moves without a user action. |
| Removed anchor | **When a batch removes the anchored row** (owner decision 2026-12-10), the next surviving row below takes the removed row's place: it is anchored at the removed row's top, so the reader keeps reading at the same place. With no surviving row below (the removed rows reach the end of the list), the nearest surviving row above takes that place instead; keeping its own position would leave it above the ruler and the screen empty. When that row would end above the ruler at the removed row's top (owner decision 2026-12-17: a tall removed post mostly above the ruler, and a shorter post above it), its top goes to the ruler instead, in the same update, so a post stays on screen, and the end space fills the screen below it ("End of a list"; `EndSpaceTests`, where the `survivorAboveScreen` mutant leaves it above the ruler). The lists the app shows end with a row that survives such a removal: the gap row that closes a home window whose first page was cut, and a profile list's end row. When no post is left below the removed row and the nearest surviving post above (a post, never a gap row, a profile's header or its end row) would end at or above the ruler where the rows stand after the removal (owner decisions 2026-12-17: with no row between them, when the removed row's top is at or above the ruler; a gap row between them stays above the rows left below), that post takes the ruler instead and the rows below it follow; with no post above, the first row left below takes the ruler when the removed row's top is at or above it. Placed as usual, those rows would show at most a sliver of rows that are no post, and the post above would be off screen. With no row left below and a gap row as the nearest row above (an open home window whose posts below a gap row are removed), the nearest post above takes the ruler the same way and the gap row follows it. Where a post is left below, the next surviving row keeps the removed row's top unless every row left from it to the end would end at or above the ruler there; then the nearest surviving post above takes the ruler, else the first row left. When the rows left would reach below the ruler there but none of the posts left would (only the post being read removed, the post left below it ending above the ruler, the closing row below; owner decision 2026-12-17), the post left nearest the ruler (the last that ends at or above it) takes the ruler and the rows below follow; when a post left reaches below the ruler, nothing else moves (`EndSpaceTests` with one and two posts left, where the `postBelowAboveScreen` mutant leaves them at the removed row's top, off screen). "At or above the ruler" allows the picker's tolerance (`ProbeViewport.visibilityTolerance`): content coordinates carry float noise, and a row that ends that close below the ruler is not visible. Same update, compensated, the end space below (`EndSpaceTests` on a closed home window, a profile list and an open home window, at the boundary and in the band where the rows left would still reach below the ruler; the `closingRowInBand` mutant leaves those rows, or the gap row above, in the removed row's place with the post above off screen, and the `closingRowAboveScreen` mutant leaves them there even when they end above the ruler, with the screen empty). The rule before kept the next surviving row at its own position, so when the removed rows were tall it ended below the viewport and the reader lost the place (the real-data workload, seed 6 with a 90-frame warm-up: a pill tap removed the anchored row and the row below it, and the survivor stayed below the screen). This applies in the container, for every source, and also when a loaded gap row was the anchored row. The rule decides from the rows before the batch; the place it gives is checked again against the heights the batch measures, and on every later change ("End of a list"): a survivor that takes the removed row's top because it reaches below the ruler there, and then shrinks (its picture learns its size in that batch, in a later tick or when a momentum releases it), takes the ruler when it would end at or above it. Every other anchor rule stays. |
| End of a list | **A change near the end of a list keeps the post being read too** (owner decision 2026-12-17). When a declared shrink, a removal (the removed-anchor rule included), a held change released at a momentum's end, a gap load or a re-measure keeps the anchor in place but at an offset past the end the content then allows (less content below the screen's top than the screen shows), the container adds that shortfall as blank space below the last row (`TimelineStackLayout.endSpace`) in the same layout update, so UIKit does not clamp the offset and move every row on screen down. The offset is judged as UIKit will hold it, rounded to the device's pixels, and the space ends on that grid. A list shorter than the screen gets none at its top: the screen reaches below its last row there, but the offset is one its rows allow. The space is not a row: the anchor pick, the reading position, unread counts and the end row ignore it; UIKit's content size includes it, kept in step like every height change. A restore whose saved offset lies past the end of the content (a position saved while end space kept it, the rows below its post gone since) gets the end space it needs before it places the row, so it lands exactly. **The end space never keeps a placement that shows no post** (owner decision 2026-12-18): every change is checked against the heights it measured before it commits, and when keeping its reference in place would leave every post ending at or above the ruler (the picker's tolerance allowed), the last post takes the ruler instead, in the same update, as the removed-anchor rule places a survivor, and the end space fills the screen below it. That is the survivor above removed rows that shrinks in the batch removing them, in a later tick or when a momentum releases its shrink; the removed-anchor rule alone, deciding from the heights before the batch, would keep it at the removed row's top, ending above the ruler, over a screen of end space. A restore is checked the same way before the first frame ("Reading position and unread badge"). **A placement is judged where UIKit shows it** (owner decision 2026-12-19): UIKit holds the content offset on the device's pixel grid (it rounds the offset it is given), and the ruler is the bars' inset below that offset, which need not be on the grid (a view placed a fraction of a point lower). So the check and every other judgement of whether a row shows at an offset (a relaunch restore's post, a saved position's post) take the offset the reference's top, the requested offset and the current inset give once rounded to the grid, against the heights the change measured. A post kept less than half a pixel below the ruler under one inset lands at the ruler's end under another (a change of the bars, a relaunch): it takes the ruler in that update, as a post with no part on screen does. One whole pixel stays exact. Not a larger tolerance: it would reject a placement that shows on the grid it lands on. Every placement that shows a post stays exact. It never moves anything when it goes: it shrinks only to what the current offset still needs, as the user scrolls back up or as content below grows or an older page is appended, and is gone once the rows cover the screen again. It does not shrink while the list decelerates, since each frame of a fling back up would change UIKit's content size and the hold keeps layout changes out of a momentum: what the coast left goes in the first frame after the momentum ends or a touch begins. An offset already past the content's end before the change (a bounce, a jump) gets no end space for that part. `EndSpaceTests` in the container simulation (a single picture and a link picture learned wide at the end, the same shrink released at a fling's end, the anchored post and the posts below it removed, scrolling back up, a coast back up that keeps the space until the momentum ends or a touch, a pull past the end before a shrink, a restore at a relaunch into shorter content, an older page appended, a list shorter than the screen that gets none, at rest and through a coast, and a survivor that shrinks a tick before the tap removing the posts below it, in its tick, a tick after it and at a momentum's end, with its post on screen in the first frame of the change; a post a twelfth of a point on screen under a quarter-point bars' inset when the inset goes, a relaunch with the position saved there and a sweep of saved overlaps of zero, a twelfth and a tenth of a point and one pixel, in both start-up orders) require it, and the `endSpaceTrimWhileDecelerating` mutant, which trims in every frame of a coast, fails the coast; the `endShowsNoPost` mutant, which keeps a change's reference where no post then shows, fails every shrink but the one a tick before the tap; the `endCheckUnaligned` mutant, whose check judges the requested offset, fails the inset change, the `showsUnaligned` mutant, which judges whether a post shows at the requested offset, fails the save after it and the relaunch with older posts, and the `placementUnaligned` mutant, both, fails every relaunch with less than a pixel on screen; the home workload's end shrink exercise (a picture at the list's end learns its size while the reader rests there) and the profile workload's pill taps at the end require it too; the `endShrinkClamped` mutant adds no end space and fails all three. Every judged frame of the container simulation also fails when the offset sits past the end of the content the layout reports (`offsetPastEnd`): a removal's batch leaves it there, and the simulation's UIKit clamps it only at a later layout pass. |
| Hold | **Everything that moves rows waits during momentum** (owner decision 2026-12-07, extends decision 0001, whose known limit let top inserts and gap loads apply mid-deceleration): while the list decelerates, all height changes, top inserts, gap loads and R11 inserts and removals wait. In the first frame after the list stops or a touch begins they apply, compensated, in one batch, except that an R11 insert or removal whose position is then on screen keeps waiting as R11 says. The same hold applies from the moment a finger begins to pull the list down past its top until the list stands still, at its top or at the band of the refresh the lift began: a top insert compensated meanwhile would close the space under the finger and take the pull away. A finger that pulls the list past that band again begins the hold again. And it applies while the band of a refresh that ended with it shown closes, the whole band (it ended at the list's top) or a part of it (a scroll left part of it, or the rows that landed were shorter than it): the end removes the band's inset, and the list goes over what still shows above the content's top back to that top. Whether a return follows is read from the content's top after the end removed the inset, never from the top with the band, which leaves a partly shown band unheld; a list at or below the content's top ends with nothing held. Ended with the list at rest, a scroll animation takes it there, setting every frame's offset from where the animation started, so a compensation made meanwhile is undone in the next frame and the post being read moves by the rows applied; ended while the list still bounces after the pull's lift, that bounce carries it there, with no animation; a finger that has the list in the band keeps the refresh from ending until the lift (`ListPull.isHeld`), and one that takes the list only while the band closes puts its return off until the lift. From that end until the return ended, the list is no longer above its top and no finger is on it, everything above waits (decided once, at the end), then applies in one batch in the same way. The return's end is what UIKit reports for it: the end of its scroll animation (`scrollViewDidEndScrollingAnimation`), noted when the refresh ends, or a finger lifts, with the list above its top and neither touched nor decelerating; else the end of the bounce (`scrollViewDidEndDecelerating`). The offset alone does not say the animation ended: it is rounded to the pixel, so it can reach the top before the animation's last frame, which sets it again. So that no end UIKit leaves out (the app sent to the background or the list taken out of its window during the return) holds the list for good, the closing also ends once the list has rested, with no finger, no deceleration and its offset unchanged, for 30 frames (`MomentumLatch.closingSettlePolls`, half a second at 60 frames per second; the return takes about 0.3 s and moves the offset in all but its last frames). A finger on the list during the closing keeps it until the lift, a drag included: a top post, gap load or height change that arrives during that drag applies at the lift (or after the bounce that follows), not at once as in other drags. Whether a touch stops UIKit's return in the same frame cannot be shown by a test, and the wait costs a delay of the user's own drag, never a jump. Not held (accepted by the owner 2026-12-08, see below): an older page appended below the last row, the "N new" count, and a row measured for the first time just before it scrolls into view. |
| Media | A post's media boxes are sized by the row's layout (plan 4.5 a, "Content-sized rows", `HomeMediaLayout`): a single picture from NIP-92 `dim`, else from what is learned of it (the user's preview server ahead, or the picture once loaded), else the cap box; a video from `dim`, else 16:9; two or more pictures a 16:9 grid, two that `dim` shows both landscape stacked. A loaded picture changes a box only as a single picture's learned size, a declared change, and a cached picture's size never chooses a box: the size is the first one the timeline learned, from the server or when the picture loaded, or the one the account had learned before, in this launch or an earlier one ("Link previews"). Media under a content warning stay under its one cover. |
| Content-sized rows | **Rows size to their content** (owner decision 2026-12-14, plan 4.5 a). What is known when a row is first measured is in that measure. A resolve that changes what a shown row lays out (`HomeRowLayout`, the layout a post's data gives: the link card's form and its picture's aspect, the media boxes' (`HomeMediaLayout`): a single picture's aspect, a grid's count and form, what a repost draws under its strip (`HomeRepostLayout`): its placeholder, or its stored target at the target's own layout, and what a quote card draws (`HomeQuoteLayout`): its small card, its note's cover, or its note with its media's layout) is a declared height change of the row in the batch that applies it (`heightChanges[row] = nil`): measured and compensated in that update, so the post being read stays within 1 pt, held during momentum like every height change and released in the batch that ends it, together with everything else the post got meanwhile: while its growth is held, no later resolve of the post reaches its row, even one that brings its layout back to the one the row shows (a repost's target that arrived and was held, then deleted), and the release batch applies the post as it then is, once, and measures its row whether or not its layout changed in the end; when a deletion removes the post while its growth is held, that batch measures its row (or removes it, when the removal applies there too, and then measures nothing of it), so the held change still ends there. During a drag it applies at once, compensated, like every height change (owner, 2026-12-14); `HomeTimelineSource.growthWaits` is the one place that says when growth waits. Growth waits for the end of a momentum rather than applying during it, compensated, because the measured alternative is not smooth: applied during the deceleration on the iOS 26.5 simulator (the debug-only launch argument `-TimelineGrowthDuringMomentum YES`, which `make gate-local GATE_GROWTH_DURING_MOMENTUM=1` sets, so it can be measured again on a device), 8 of 19 real-data growths were followed within 3 frames by a presented frame with no motion and then a double step, 3 of them by more than 1 pt (up to 4.8 pt), and 5 of 250 synthetic growths the same way; held, none. Every other resolve draws inside the sizes the row has, and a height change no batch declares fails the workloads. The link card, a single picture without `dim`, a repost's target and a quote card's note size to what resolves ("Resolvers", "Link previews", "Media boxes", "Reposts", "Quote cards"); a picture or video with `dim` and a grid are sized from the event at the first measure. |

Also adopted for the timeline: resolves (profiles, quotes, emoji), not only measurement, are prefetched for rows within a few screens of the viewport; paging prefetch stops while rows are buffered and not yet shown, and an older page is released when the window is loaded from the fastest route or after a deadline, so older rows never trickle into the visible range; no animation for inserts, removals or height changes while scrolling; debug builds keep a jump log per batch (anchor id, offset, content height, reason); the "N new" indicator is pure state (count set at arrival, falling as the user reads up). Its look and the other visuals are proposals the owner reviews before M2b-6c (plan D13).

### Home timeline on real data (M2b-6b part 1)

- **Layout policy on real events (TL-1 a).** A home post's row sizes to its content ("Content-sized rows"); of what
  resolves after it is shown, only the link card, a single picture without `imeta dim` and a repost's target change
  their size:
  - fixed in size from the start:
    - the avatar (40 pt), the name line (22 pt) and the address line under it (18 pt), on every post whether it has an
      address or not: a stored profile, the check of its address and the time change their text and colour only;
    - a repost's strip, one line (the reposter's small avatar and name, "reposted" and the repost's time), and its
      placeholder while it draws no note (see "Reposts");
    - the two lines of a reply above its text (18 pt each), whom and what it answers: its tags say that they are there,
      and the post answered, which may come later, changes only what they say (`HomeAnswered`);
    - the content-warning cover;
    - the media boxes (`HomeMediaView`), but a single picture without `dim` (below), in the column beside the avatar:
      - a single picture at the aspect of its `dim`, clamped to 0.57:1 through 3:1 and cropped past them, at the
        column's width up to the cap height (the column's width / 1.14) and narrower, left-aligned, below that aspect;
      - a video at its `dim` or 16:9, clamped to 0.75:1 through 3:1, at the column's width (no picture of it loads);
      - two or more pictures a 16:9 grid of the column's width: two side by side, three as one large and two small
        (the large one on top when all three are landscape by `dim`, else on the left), four as 2x2, five and more as
        four tiles with the fourth blurred under "+N" (the items not shown); two that `dim` shows both landscape are
        stacked at their heights (each at most 3:1, cropped past it) with the tiles' gap between them, at most the cap
        height;
      - an ALT badge on a picture with `imeta alt` (cut to 6,000 bytes) and the "+N" are overlays of a
        fixed font and size nothing; under a content warning the media stay under its cover and size nothing;
      - the waves of a single picture that loses more than a twentieth in the longest box there is
        (`HomeMediaLayout.isLong`, `PictureOutline`) cut only what is drawn, and come by the picture's own shape alone: a
        box that still learns its size crops pictures it will show whole;
    - the quote card, sized to the note it draws ("Quote cards (Content rows 4)");
  - the text folds at 10 lines with "Read more", known at the first measure; the full note opens in its detail (docs/spec.md, "A post in a list");
  - the action buttons, one row of a fixed height, at six places that follow from the width alone (`PostBarPlace`): one
    that is missing, or comes with the profile as the zap does, leaves its place empty;
  - pictures, the mark of a NIP-05 address and custom emoji load into these boxes (see "Resolvers"), and mobile data
    mode never changes a reserved size;
  - all sizes scale with Dynamic Type and are fixed for a given size.

  What can still change a shown row's height:
  - a Dynamic Type change, re-measured and compensated;
  - a content warning the user reveals;
  - the name of a person the text mentions, stored after the row showed (until then their short key stands there);
  - a link card whose page is read, or whose picture's size becomes known ("Content-sized rows");
  - a single picture without `imeta dim` whose picture has loaded: from the cap box to its picture's aspect, clamped
    like a `dim` (a wider picture makes the row lower, a narrower one keeps the cap height in a narrower box), once
    ("Media boxes");
  - a repost whose target is stored (from its placeholder to the target drawn as a full post), whose drawn target's
    link card or picture changes its layout as a note's row would, or whose drawn target is deleted (back to the
    placeholder) ("Reposts").

  Each of these goes through the declared height change of a batch, so it waits during momentum and keeps the anchor. A batch that updates a row without declaring a height change marks the row stale, and an idle frame measures it again, compensated.
- **Rows.** Kinds 1 and 6 by the home authors, newest first, ordered by `created_at` and then id. The materializer (`HomeMaterializer`, package target `HomeTimeline`) takes what the store inserted (`Sync.storedEvents()`, each inserted event once) and classifies each batch against the window's shape (decision 0005, "The window's shape"): the top stretch, whose upper edge is the newest post ever accepted, then, when the window was read around a saved post with more posts above it than the read takes, a span of stored posts no read loaded and the lower stretch, then the tail below the lowest stretch. Every edge that faces an unloaded part is a read cursor: the last post a read returned there, accepted or not (a post its author deleted moves it too). A deletion never moves these bounds while it waits: a removed post's row stays on screen while its removal waits under R11, so a post landing next to it must wait too instead of moving shown rows. Once the removal of the newest accepted post has applied (its row is gone, or it never showed), the newest bound falls back to the newest post still accepted or still waiting to be removed, so a later post above it is a top insert again, not a late insert. The oldest bound stays: the closed window still covers the store down to it.
  - a post newer than every accepted post is a top insert: compensated, held during momentum, and counted as unread. A list that follows the newest post then scrolls to it ("Following"). Only an accepted post counts, and one that a deletion removes before it shows (in an earlier tick or in the tick that would show it) is taken out of the count;
  - a post inside a stretch is an R11 late insert. Each tick it is placed below the shown row right above where its order puts it;
  - a post inside the span gets no row: it is counted with the span, whose counts are read again from the store (never incremented), and while a read of the span runs it is parked with its batch's context and joins that read when the read covered it (else the store keeps it). The span is placed first, between its read cursors: when every post the top stretch read was deleted, a post in the span is newer than every accepted post and is still the span's, not a top insert;
  - a post older than the lowest stretch is appended while the tail is exhausted (every stored post below was read),
    and one older than every accepted post but not than the lowest read cursor in any case: no read returns it any more;
  - the last row is the end row, one fixed height, above which older pages land as they load ("End slices"); no row cap
    closes the list.
  - **The scan row.** Between the top stretch and the lower one, one fixed-height row (the gap row's height) says "Show N more posts": N is the span's stored posts that their authors did not delete, counted with a cap ("Show 999+ more posts" past 999), and read again after every change to the span. A tap loads 100 of them from the end the row's place names (see "Gap load", "Which end"); it shows "Loading posts…", disabled, while the read runs, and a reason line, tappable again, when the store cannot be read. When nothing is left between the stretches, they merge and the row leaves in the batch of the last load (or, after a recount of 0, like a late removal). An older-end load also moves a gap row clipped right above the row into its posts when it reaches that gap's oldest end (see "Gaps"). An upper-half tap that nothing follows until its posts apply keeps the row right below the scan row in place (the upper-half exception, "Gap load", "Anchoring"). The scan row is not one of the sync's gaps either: its posts are stored and covered.
- **Deletions.** A kind 5 removes a post only when the post's author wrote it (the store's same-author rule), and only a deletion the store accepted counts. A shown post is removed under R11. A deletion of a post inside a waiting late insert ends that insert, and one inside a held top insert leaves the post out. A deletion stored before its post keeps the post out when the post arrives. The same rule covers a reposted note: the repost shows its placeholder with "Deleted post", whether the deletion comes before or after the note or the repost; a deletion after the note showed is a declared height change of the repost's row ("Reposts"). Known limit: the home sync fetches kind 5 only from the home authors, so the deletion of a reposted note whose author is not followed is seen only once it is stored some other way (a by-id read fetches it when the repost names the author, see "Resolvers").
- **Profiles and reposts.** A post shows the stored kind 0 of its author at materialization, else a same-height placeholder (the short key). A newer kind 0 is a content-only resolve: it changes text, not height, and the names it would change inside texts, which could wrap them again, stay as the list first learned them. A repost shows its stored target, never the event embedded in its content, and the target's arrival is a declared height change of the repost's row ("Reposts"). A target read from the store for a repost is context: it shows only under the repost's strip and never becomes a row of its own, also when its author is a home author (shown as a row, a target far older than the window would sit out of place and move the older bound). A home author's note becomes a row only when the store inserts it, in a batch. Known limit: such a note that the store inserts later some other way (a by-id read, see "Resolvers") arrives in a batch and becomes a row like any other post. A target with a content warning shows its cover under the strip, as the note's own row does.
- **Store read.** The store applies no deletion and never feeds a stored event again, so the first page and every later batch read their context alongside: the stored notes their reposts show, every stored kind 5 naming one of their posts or targets (by `#e`, whatever its time), and the stored profiles of their authors and the targets' authors not known yet. The first page walks the time index (`timelineEvents(matching:)`, `INDEXED BY event_by_time`) and stops at the limit. Measured with 300 authors, kinds 1 and 6, LIMIT 100:

  | Store contents | Author index with a sort (`events(matching:)`) | Time-index walk, decoding included |
  | --- | --- | --- |
  | 150 posts per author, 20k other events | 20 ms | about 4 ms |
  | 1000 per author, 100k others | 122 ms | about 4 ms |
  | 100k unmatched events newer than the page (worst case for the walk) | 20 ms | 119 ms |

  No index was added and the schema is unchanged; `HomeQueryTests` pins the plan. Known cost: when fewer posts match than the limit, the walk reads the whole index (20 matching posts among 100k other events: 133 ms, against 1.1 ms with `events(matching:)`; 15 ms among 20k). Today the store holds mostly the followed authors' events; this matters for a quiet follow list once other content is stored (M2b-R, M2b-7), and part 2 reads the first page off the main thread.
- **Byte comparison.** `EventCoordinate` compares and hashes its identifier by UTF-8 bytes, as `FilterShape` does for tag values, so canonically equivalent strings stay distinct.
- **Real-data workload in the simulation.**
  - The world loop runs a seeded plan in virtual time:
    - fake relays, sessions, the home sync machine and a recording in-memory store;
    - history on three relays, one reachable only after 2-6 s;
    - notes, quotes and reposts whose targets come from every author (every other repost a stranger's note that only
      a lookup stores, see "Resolvers"), and older posts that arrive as an older page appended below the last row;
    - live notes, own deletions, a forged foreign deletion, and kind 0 updates;
    - a live repost of a note that is stored only seconds later, and one of a note its author deletes.
  - The plan has its own derived generator, with fingerprints pinned per seed.
  - What the store inserts reaches the home source through the materializer, frame by frame, and the real container shows it. A seeded reader reads, drags, flings and taps the pill (at least once per seed), and sometimes deletes a post on screen or one that a waiting late insert brings. Each seed also scrolls to the top, deletes the newest post (its removal waits on screen) and stores an older post between it and the next post, as a slow relay's page would. The exercise starts only with the newest row on screen: until the two newest shown posts allow it (up to five times), a home author first posts a newer note and the reader scrolls to the top again. It then runs once; a change that did not wait on screen is a violation, and a seed where the exercise did not run fails.
  - Every frame is checked:
    - the anchor stays within 1 pt;
    - no height or structure change during momentum except an append below the last row;
    - R11 holds for late inserts and removals, and any row inserted between rows the batch kept counts as a late insert;
    - no height change that a batch did not declare;
    - held top inserts apply in one batch when the momentum ends;
    - after settling, no deleted post is shown, and every post the materializer kept is shown, in order.
  - When the user applies the removal of the anchored row, the next surviving row takes its place ("Removed anchor" in the Timeline table).
  - Mutants each fail it: deletions applied at once, R11 ignored, bounds that follow deletions, no compensation, a row that grows on a resolve undeclared (a repost whose target arrives included), top inserts applied during momentum.
- **Gestures.** The gesture source scan also forbids `.textSelection(`, a nested SwiftUI `ScrollView`, `VideoPlayer` and `UITextView` in the app's sources (each brings recognizers that could hold the list's pan back); the naive negative-control list is the one SwiftUI scroll view.
- **Part 2.** The Home tab, pull-to-refresh, the ingest measurement and the real-data mode of `gate-local` are in "Home on the account's sync" below.

### Home on the account's sync (M2b-6b part 2)

- **Home.** The Home tab shows the home timeline from the account's store through `HomeTimelineSource`, with the unread
  pill and pull-to-refresh. A pull runs `Sync.pull()`: it resumes, and its stream says when a relay's newest page came
  and ends once that resume has ended (`SyncState.resuming`: a resume range is running, or a queued resume can start
  because the path is available and the app is in the foreground). How long Home waits for it is the rule of every list
  (`PullRule` in `TimelineSources`, docs/spec.md "A pull"), a state machine that is told what happened and says how long
  to wait; `PullRound` drives it with the app's clock. A relay still paging then goes on, and its posts come as live
  ones do. Then `Sync.markStored()` hands the timeline an empty batch after every batch stored so far (the pool reports
  a page's end only after it stored the page's events), and Home reads up to it. The relays connected already resume
  first: four resume at a time, and four that do not answer would hold the others until the pull is over. The refresh
  runs until Home read that mark, until what waited when the user pulled is shown, and until the posts the refresh
  brought have applied (none is queued for the next tick or held by a momentum; `TimelineSource.hasUnappliedChanges`).
  So they land while its band is open (decision 0011): above the post the pull left one band below the ruler (the band
  is an inset outside the ruler), compensated in the same update, and the post being read does not move. The refresh
  then ends with the list away from its top, which moves nothing: the post stays where the pull left it, a band below
  its place before the pull, and the band shows the end of the older new post. Ended at the list's top while its posts
  still waited for the next tick, it would move the post: the animation that takes the list back to the content's top
  starts from where the offset was at the end, whatever the batch compensated since, so the new posts push the post
  down. Seen and unread keep their rules: R6 reads the post the band shows only when the band shows more than half of
  it, and the pill counts every other new post. A refresh that brings nothing (or fails, or brings only posts below the
  newest one) ends at the list's top, and the band closes as the list goes back to its top. While it closes, the list
  holds every top insert, gap load and height change until that return ended, whether UIKit's own animation or the
  bounce of the pull carries the list there ("Hold"): a post the live stream brings then lands above the post being
  read, compensated, and the pill counts it. The same holds when the refresh ends with only part of its band shown (the
  user scrolled partway into it, or the posts that landed were shorter than it): the list goes over that part back to
  the content's top, and the hold waits for that return too. It also holds everything from the moment a finger begins to
  pull until the list stands still, at its top or at the band. A post the refresh brings that belongs between two shown
  ones (an older post landing on screen, as two relays answering apart bring it) goes in when the refresh ends: it is
  what the user pulled for. Every list has the same pull (`ListPull`). What it came to is said in the tick that ends it
  (`sayWhatThePullBrought`), by whether a post shows that did not before. Without a network path nobody is asked, and
  one before the home sync started ends once its input is handled. A restart with new settings starts another home sync,
  and Home builds the timeline again for it from the first page, once the shown timeline saved its reading position (the
  new one restores it). The shown timeline stays until the new one replaces it ("Launch from the stored discovery
  snapshot (M2b-L)"); a build cancelled before it shows its timeline shows nothing of its own. Until then a pull
  refreshes the sync the shown timeline lists, also when the restart stopped it while the new one waits for its
  discovery: a stopped sync's pull ends at once, and it still sends the empty batch. The empty batches a timeline waits
  for are its own: a timeline replaced while it still reads a batch's context ends only its own refreshes. They are
  numbered over the sync's life (`Sync.markStored()` and a gap load's `GapFillResult.mark` return theirs,
  `storedEventsCountingMarks()` says how many came before the feed), and each request waits for its own number: a pull
  that ends while a gap load runs does not end the load's wait before the posts it stored reached the timeline.
- **Threads.** The store reads (the first page and each batch's context) run on `HomeFeed`, an actor on the cooperative
  pool, never on the main actor. A first page takes about 4 ms and up to 133 ms in the measured worst cases (see "Store
  read"), and a batch's context a few indexed queries; on the main actor either would take frames from scrolling. The
  materializer and the source stay on the main actor, because their rows, held changes and waiting late changes are the
  container's state and apply once per display frame. `HomeFeed` remembers whose stored profile it already read, so a
  batch does not read it again (a newer profile comes in a batch of its own). When the store cannot be read, a batch
  shows without its context and Home says so.
- **Sync status.** The sync status leaves Home: it is the first section of relay diagnostics (discovery, plan, events
  received, a pause, and a sync that could not restart), opened from Home's toolbar. A problem stays visible on Home: a
  banner over the bottom of the timeline shows, most serious first, a sync that could not restart, a store that cannot be
  read, a pause (no network, in the background) or most relays failing, and opens relay diagnostics.
- **Layout policy.** Part 2 adds nothing that can grow a row. What can still change a shown row's height stays as in part
  1: a Dynamic Type change, and later user-started expands (none yet). The banner, the pill and the empty-timeline text
  are overlays that change no row's layout, and the band of a pull is an inset outside the anchor's ruler.
- **Ingest under a burst.** The transport stream (one unbounded `AsyncStream` per socket, its one consumer awaiting the
  pool for each frame) and the ingest pipeline's buffer (unbounded, one consumer that verifies and writes batches) have
  no backpressure to the socket. Measured through the sync shell (`SyncBurstMeasurement`, opt-in, debug build on an Apple
  silicon Mac; one live subscription, frames of about 575 bytes at an even pace, signature checks and the GRDB writer
  included):

  | Burst | Transport stream, largest backlog | Ingest, largest backlog | Frame to stored, p50 / p95 / max | All stored after the last frame | Footprint |
  | --- | --- | --- | --- | --- | --- |
  | 5,000 events in 1 s | 1-3 frames (wait 0.1 ms p95) | about 500 events | 72-76 / 94-99 / 97-105 ms | 67-86 ms | +11-12 MiB |
  | 20,000 events in 1 s | 4,634-5,348 frames (2.6-3.0 MB) | about 10,600 events | 0.9 / 1.6 / 1.7 s | 1.6 s | +58-60 MiB |

  The shell keeps up with 5,000 events a second; in this measurement it ingests about 7,600 events a second at most. A burst above that
  grows both buffers only while it lasts: they drain at that rate, and the memory follows the burst's size (about 3 KB
  an event while buffered). A relay sends at most a page per request and the home sync waits for a page's EOSE before it
  asks for the next, so a sustained flow above that rate needs a live stream of the followed authors at that rate.
  Neither memory nor latency grows without bound, so no backpressure is added.
- **UI tests.** The account and Home UI tests run on the fixture backend: a store in memory holding synthetic notes,
  profiles and a repost by synthetic keys, and a refresh that takes five seconds and then stores two newer posts.
- **Real-data mode of the local gate.** `make gate-local` runs the live anchor probe on real-data batches too
  (`GATE_MODE=real`, or `both`, the default, with the synthetic mode). The question was where the world loop runs when
  the live gate needs real-data batches in the real app on the simulator. The options considered:
  - A, a separate debug host app target that links the harness and hosts the home timeline. It keeps the shipping
    target clean, but it is a second app whose build settings, entitlements and screens can drift from the app's.
  - B, a debug build configuration of the app that links the harness, launched in a special mode. The app product then
    carries the world loop, the fake relays and the test signer in that configuration, and keeping them out of the
    Release app rests on configuration settings that SwiftPM cannot express for a target dependency.
  - C, replay. The UI test runner links the harness, runs each seed's world-loop plan in virtual time and writes what
    the store held and inserted (a trace). The app only replays the trace.
  - C2, a loopback relay. The runner serves the world's relays over a local WebSocket and the app runs its real
    network stack and sync against it. It exercises more of the app, but the sync's timing then follows the
    simulator's scheduling and the network, so a seed is no longer one fixed sequence of batches.

  C is chosen: the app links no harness module in any configuration, `check-release-symbols` stays as it is, and a
  seed is one fixed sequence of batches, the same as in the unit test workload. What it leaves out (the transport, the
  pool and the sync on the device) is covered by the deterministic world loop and the burst measurement.
  - *Trace.* `HomeReplayTrace` (package `HomeTimeline`, `DEBUG` only) is plain data: the seed, the authors, the events
    the store held before the sync started, and every batch the store inserted with its virtual time (50 ms steps
    through the plan's 60 s and 3 s after), each event as its signed JSON. `HomeReplayTrace.record(seed:)` (in
    `DebugTimelineWorld`) runs the plan the way the unit test workload feeds it, without the reader's exercises, which
    depend on the screen. It also records the sync's gaps whenever they changed and, after the plan, the gap loads the
    workload's gap exercises run (see "Gap load"), each with the batches the fill stored, its failure and the gaps
    after it.
  - *Replay.* A debug build on the simulator launched with `-AstrenzaHomeReplay <dir>` shows the home replay
    (`HomeReplayScreen`) instead of the app. It creates no account session, opens no database, reads no keychain and
    writes no defaults: the store is an `InMemoryStore` that verifies every event before storing it and requires every
    event of a batch to be new, `HomeFeed` reads the first page and each batch's context off the main actor, and
    `HomeTimelineSource` shows them in the collection list, as the Home tab does. Before playing a trace it checks
    its times (`HomeReplayTrace.checkTimes()`: a duration from 0 to ten minutes of virtual time, frames at increasing
    times within it), and its clock arithmetic saturates. Its gaps are checked too (`checkGaps()`): gap frames at
    increasing times within the duration; at most 64 gaps a frame, each ordered, the gaps in order and apart; at most
    8 gap loads, each for a row among the gaps of its time, with at most 256 batches and 4000 events, every event
    inside the load's range and verified before playback. The trace file is read only up to 32 MiB before anything of
    it is decoded, and the whole trace is inserted once into a scratch store in the order playback stores it (the
    first page, every batch, then the gap loads in order), so an event playback would not insert (already stored, or
    superseded) is found before playback. The spare top inserts are checked the same way (`checkedCoastInserts`: at
    most five, each a kind 1 note of a home author held nowhere else, newer than every other event and the spare
    before it), verified, and inserted last. A trace out of those bounds, like one that cannot be read or does not
    verify, fails its seed with the reason. In playback, batch reads and gap loads run in turn, in the order they were
    asked for. A gap load is delivered only after every batch was replayed, in the trace's order, and only for the
    first tap, in the gap step that expects it, on a row whose range is exactly the load's (both bounds). Any other tap
    is refused: the replay records it as a problem and the row's load ends at once.
  - *Pinned.* A CI unit test (`HomeReplayTests`, seeds 1-20) records each trace, encodes and decodes it, and replays it
    through the replay store and `HomeFeed`. Frame by frame, the replay must feed the materializer exactly what the
    in-process workload feeds it: the same first page, the same updates (top, late, appended, removed, resolved), and
    the same order of posts and removed set at the end. Every seed's trace brings top inserts, late inserts, removals
    and resolves. `HomeReplayGapTests` (seeds 1-20) does the same for the gaps and gap loads: the same gap frames, and
    for each load, delivered only on a tap of its row, the same range, updates, failure and gaps after it; every gap
    row stays below the posts of its range. A load delivered below its row (the `fillBelowGap` mutant) fails it.
    `HomeReplayTests` also fails at set-up a trace file over the byte budget and a trace with an event stored twice
    (a gap load holding an event of the first page or of a batch, a batch holding one of an earlier batch);
    `HomeReplayFeedTests` refuses a tap for the same lower bound with another upper bound, and makes a tap that
    arrives while a batch read waits for its context take its turn. `HomeReplayCoastTests` replays a fling's coast
    into a home source under a held deceleration: after an attempt that held the trace's only top insert, the next
    holds its spare and applies it at the stop (without spares it holds nothing), each repeated attempt holds a spare
    of its own, a first attempt replays as before, and a spare altered or stored elsewhere fails at set-up.
  - *Phases.* Per seed, the virtual time advances only while a phase lets it:
    - a reading phase at rest through the first 12 s (the first pages, relay C's history as late inserts, profiles);
    - a real drag down the list, replaying where the synthetic gate lets growth apply;
    - a reading phase to 30 s (at least to the next batch);
    - a real fling, replaying one batch a frame from 0.25 s after the lift while the list decelerates fast, until the
      list holds a top insert. A repeated attempt first stores a spare top insert of the trace, in its first such
      frame: an attempt that does not count (a touch gap) still holds the trace's top insert, and without a spare a
      later attempt that counts can find none left to hold and ends inconclusive until the step runs out of attempts.
      The trace
      holds five spares (`coastInserts`, one for each attempt after the first of the six a step may make): kind 1
      notes of the home authors, newer than every other event of the trace and than the spare before, so each is a
      top insert whenever it is stored. A spare takes the path of any top insert (held while the list decelerates,
      applied in the release at the stop, compensated), and the attempt's requirement is met only when it was. The
      first attempt stores none and replays exactly as before; the retry rule is unchanged;
    - a reading phase through the rest of the trace;
    - three gap steps and the relaunch (see "Gap load" and "Reading position and unread badge");
    - three taps on the relaunched list's scan row: one from the lower half (the newer end), and two from the upper
      half (the older end), whose reads answer only after scripted ticks: in the first an inset change of the list
      ends the tap's token before the read answers, so the post at the top stays, and in the second nothing happens
      between them, so the fill takes the upper-half exception and the step pins the row right below the scan row,
      which must stay within 1 pt while the post that held the top moves up by what the fill added (from the heights of
      the rows its batch names, not from where the two rows stand). Before it places the scan row, the second does what
      a tap on the unread badge does, through the list, and waits for the jump: it starts with every post read, since
      the steps before it leave an unread range the row would lie inside, where the exception does not run. It fails
      when the jump does not take effect, or when an unread range exists once the row is placed. So the gate does not
      judge the unread range after an exception; `HomeUnreadAfterFillTests` and `HomeReplayUnreadTests` (package) and
      `LoadRowExceptionTests` (container simulation) do, and the home workload checks in every frame only that the
      count is never too high. In these two steps every sample records the list's
      own ruler and area. The strict checker
      fails the second when the exception did not run there (never inconclusive), and judges every fill that took it
      again: the tap and the token named in the report, the end its frames give, no end of the token, touch, scroll or
      change of the insets in the raw samples between the tap's and the fill's tick times (two samples at least, each
      with the list's ruler and area, else it fails), a logged batch carrying the token that applies that fill and nothing else, the kept row on screen before it and within 1 pt after, in the
      samples and in the layout. A report whose taps carry no token (recorded before the exception) is judged against
      the steps it had then, exactly as then.

    The sync's gaps of the trace reach the source as the virtual time passes them. Between phases the late changes
    waiting on screen apply, as a tap on the pill applies them. Each phase is judged by the anchor probe and the
    evaluator of the synthetic gate, and the fling's hold by the same evidence.
  - *Strict.* `spike-report.py --strict-home` reads the report like `--strict-candidate`:
    - every phase lists exactly the requirements its step registers, all met: each reading phase applied batches of
      the trace, the drag applied one while it was sampled (and the workload log holds that batch at the drag's step
      with a sample), and the fling held a top insert of the trace;
    - static phases are re-judged from their dumped samples (within 1 pt);
    - every drag and fling, earlier attempts included, is judged again by the Swift judge, with the same late pan
      begin rule;
    - the fling's hold is re-derived by `check_hold.py`, with a held top insert of the trace in place of the synthetic
      tagged exercises. No first attempt stores a spare top insert, and no two attempts the same one; an earlier
      attempt, whatever status it reports, recorded no row inserted or removed while the list decelerated, and no
      batch logged while it decelerated inserted that attempt's spare; a fling that passed after earlier attempts
      must have stored one, and its hold must have held it and released it at the stop (a stopped release of a held
      top insert whose batch names the spare and, logged with the list at rest, is the only one of the step that
      inserted it, and whose sample presents the spare's own row as changed; the relaunch's first page shows it
      again in a new list; `check_coast_insert`). Rows inserted or removed outside a release are judged up to the
      stop release, because after it the list is at rest and an off-screen late change applies at once. A batch
      outside a release that changes the height of a row it does not insert fails when it applied while the list
      coasted: every batch logs that motion state, and a batch placed after the lift and before the first release
      counts as coasting too (the synthetic gate's flings are judged the same way);
    - per seed, the whole trace is replayed, with top inserts, late inserts, removals and resolves applied, and the
      counts agree with the workload log (the first page's rows are counted on their own, so only the trace's batches
      count as top inserts);
    - in the run, late changes waited on screen;
    - each gap step is re-derived as "Gap load" describes. Every post of the load must have a layout position, which
      the replay logs whether the post is on screen or not, above the gap row (or, once the row left, above the first
      row below the gap's range), and every position on screen at the step's end must be where its last sample shows
      that row;
    - the relaunch is judged as "Reading position and unread badge" describes, and its first page is the posts the
      relaunch step's logged batches insert, the saved post among them, so no insert of an earlier phase can stand in
      for it;
    - the posts of the gap loads and the relaunch's first page are counted on their own, and every gap load of the
      trace must have been delivered on a tap.

### Reading position and unread badge (M2b-6c, UX-2)

- **What is saved.** Per account, the post the list last reported as the reading position (rule R6's anchor, or the
  restored post while it holds; while a fallback holds, the position it stands in for, see "Fallback") and its offset
  from the ruler, in the store's `timeline_anchor` row of the home
  timeline, and the read state: the read marker (below) in its `read_marker` row and the unread range's two ends (see
  "Unread badge") in two more `read_marker` rows named after the timeline, saved together in one write; the anchor is
  its own write. Both tables are in schema v1, so no migration was needed. A gap row is never saved as the position; a
  shown post whose deletion still waits is not saved either. When the reading position is such a row, the nearest post
  below it is saved, at its offset in the list's layout at the moment of saving (never an offset from an earlier
  report); when no post is below it (the row closes the loaded window), the nearest post above it, at its offset then.
  Where none of that post shows at that offset (owner decision 2026-12-18: the post above a post being read whose
  deletion waits, with that post's top at or above the ruler and every post below it deleted too), it is saved at the
  ruler: the place the removal gives it when it applies, and one that shows it after a relaunch, where its offset would
  show no post. The post the list reports is saved the same way: at its reported offset where some of it shows there,
  else at the ruler, where a relaunch puts it. That is the post the list holds after a relaunch, at the offset it was
  restored to until the first touch, when it shrinks above the ruler while a post below it shows, or while that post's
  deletion waits under R11; it is checked when the position is saved, and the list keeps holding the post where it is.
  The list gives the source where it lays out a row and whether a row shows at an offset, where UIKit places it on the
  pixel grid (`TimelineRowPlacement`, "End of a list"). `EndSpaceTests` save such a position before the tap and restore
  it in both start-up orders, and save a held post that shrank while the deletion below it waits; the
  `substituteOffScreen` mutant saves the offset where none of the post shows, and the `heldOffScreen` mutant the held
  post's restored offset.
- **When.** When the scene leaves the foreground (inactive or background), when Home disappears, before a restarted
  run (another account, or the same one again) replaces the timeline, and every five seconds while Home is on screen,
  when it changed: none of the others runs for a process that ends in the foreground (a crash), and the next launch
  would come back to the place of the last time Home was left.
- **Restore.** At launch Home reads a window around the saved post (decision 0005, section 6), in one call of the
  feed, each read its own transaction: the page at and below it (100 posts, the saved post included), the posts above
  it (500, oldest first from it), and, when those did not reach the newest post, the newest page (100) with the stored
  posts between the two pages counted after the pages. No read has a time floor: in a store with fewer than 100 home
  posts at and below the saved post, older posts a visited profile stored of a home author can show there, as on the
  first page. When the store no longer holds the saved post,
  the read marker's place is read around instead; a rebuild while a fallback holds reads around the post the list
  shows. When the read above the saved post was cut (500 posts) and the store holds posts strictly between it and the
  newest page (normally with more than 600 posts above the saved one; at 501 to 600 the two pages overlap and form one
  stretch), the list opens with the newest page, the scan row and the posts around the saved one, and the saved post
  is shown wherever it lies. The source restores the saved post at its saved offset (within 1 pt in the simulation), and the container
  holds it (the restored reference) until the first touch or scroll, also through top inserts and resolves that apply
  before then. A restore whose row arrives in a batch lands in that batch, before the frame that shows it and before
  the list reports its reading position. While a relaunch restore waits for its row, the list reports no reading
  position, so the saved read marker stays whether the list appears before the source's first frame or after it.
  A relaunch restore whose post would show none of itself at the saved offset, as UIKit places it on the pixel grid (a
  position saved where none of it showed, or less than a pixel of it under another bars' inset), puts it at the ruler, and a restore that would leave every post above the ruler puts the last post there
  ("End of a list"), before the first presented frame; the list holds that place as the restored reference and
  reports it as the reading position, so a save before the first touch saves it, unless the post placed is a fallback
  (below: a rebuild's fallback at its saved offset is put at the ruler the same way, and saved before the user acts it
  is not). Every saved offset at which its post shows lands exactly. `EndSpaceTests` restore an offset saved where none of the post showed, with no post below it and
  with older posts below it, in both start-up orders; the `restoreOffScreen` mutant places it as saved. They also
  restore a post that then shrinks above the ruler before the first touch: the list holds and reports it at the ruler.
- **Restore past the old content end.** A relaunch restore is placed in the first layout pass of the restored list,
  right after the heights of every row were set. UIKit holds the old content size until its next layout pass and adds
  a height change committed meanwhile to it, clamping the offset into the result; the layout therefore reports the
  change to its own content height, so the restored offset is kept from the first presented frame. The difference is
  taken from the height UIKit holds (what it last read from the layout, plus the adjustments reported since), not from
  `contentSize`: right after a batch that inserts or removes rows UIKit already holds the new height while
  `contentSize` still reads the old one until its next layout pass. Taken from `contentSize`, the measure that follows
  such a batch counts its change twice: after a gap load that also removes every post above the gap (a pill's tap
  with a top insert), UIKit holds a content size far below the rows' height, clamps the offset to the top and moves
  the post being read down by about 200 pt, though the rows left can hold it.
- **Fallback.** When the saved post is not shown (a stored deletion removed it, retention evicted it, or it lies past
  the row cap), the nearest older post shown takes its place with its top at the ruler; the time comes from the saved
  post when the store still holds it, else from the read marker. With no older post shown, the oldest post shown takes
  its place. With no time at all (neither the post nor a marker is known), the timeline opens at its newest post. When
  no post takes its place, as here or in an empty list, the saved position holds as under a fallback (below), or the
  first post to come in would be saved and read at once; a touch on a list without a post ends no hold. A
  deletion that reaches the list before the restored post's row showed (a batch stored while the first page was read)
  moves the restore once the first page applied to the nearest older post that has a row (a post still waiting as a
  late insert has none), else the oldest post shown, and drops it only when no post has a row, so the restore never
  waits for a row that will not come and the reading position is reported from then on. A position that cannot be read or saved
  is no position.
  The post that takes the saved post's place is a fallback (owner decision 2026-12-18): it is placed like any restore
  (within 1 pt, before the first presented frame, held until the first touch or scroll, with the end space its offset
  needs), but until the user acts it is never saved and never read. The position saved stays the one restored (its
  post, offset, read marker and unread range), and the reading position the list reports moves neither the post to
  save, the read marker nor an end of the range, so the unread count stays the saved one's; a relaunch before the user
  acts tries the saved post again. The user acts with a touch on the list, a scroll while the list tracks a finger or
  decelerates, a tap on the status bar (the list scrolls to its top: the delegate's `scrollViewShouldScrollToTop(_:)`
  tells it from an inset change, which moves the list with no finger and no momentum and calls no delegate method
  before), the pill's tap and a gap row's tap; from then on the reading position is saved and read as always,
  the one the list reports at that moment first. Not the user's: an inset change or UIKit clamping the offset, a
  scripted scroll, a layout or a rebuild, and a batch that removes the fallback's row (a stored deletion shown by the
  pill's tap: the removed-anchor rule moves the reading position to the row that takes its place, and the original stays
  the position saved). The container's restored reference still ends at each of them, as before; the source hears every
  end and why (`TimelineSource.restoredReferenceEnded(_:)`). A restore of the saved post itself holds nothing of this. A
  rebuild while a fallback holds restores what the list shows, not the saved position, which names a post the list does
  not show: the row the list keeps in place (the reading position it reported) at its offset, or for a gap row the post
  below it (else above) at its offset in the layout then, at the ruler where none of it shows there (as "What is
  saved" places it; `HomeRestoreTests`, where the `substituteOffScreen` mutant keeps that offset); it reads the first
  page around that post, keeps the read marker and the unread range, and the rebuilt list takes over the original
  position as its own until the user acts. It also keeps the side the reader enters the range from: the original
  list's restore placed it at the saved post, the rebuild's own restore at the fallback, which is no side, so the
  user's first act inside the range moves the end on the saved post's side (`HomeWindowUnreadTests`, which the
  `heldEntryDropped` mutant fails). A list built while
  Home was hidden has placed nothing and reported no reading position, so a rebuild of it (a second follows swap, a
  restart) places the post and offset that list would place (its pending restore, moved when its post went), the post
  the user was last shown, never the saved position. A rebuilt or restarted list takes over the original position, the
  read marker and the unread range also when its first page could not be read and it restored nothing: its first
  reported post is then neither saved nor read either. `HomeRestoreTests` (package and app) and
  `HomeDeferredRebuildTests` require it for a deleted saved post, an author no longer followed, a post the store no
  longer holds and one past the first page's read, through two relaunches without a touch, each way the user acts and
  each way that is not the user's; the mutants `fallbackSaved` (the fallback is saved), `fallbackMarksRead` (it moves
  the marker), `heldClearedByAnyEnd` (every end of the restored reference ends the hold), `rebuildSavesFallback` (a
  rebuild drops the original), `heldRebuildIgnoresPending` (a rebuild of a list that placed nothing restores the saved
  position) and `heldMarkerDropped` (the new list takes the original but not the marker) fail them;
  `HomeDeferredRebuildTests` also rebuilds twice with the list in between never shown, and restarts with a first page
  that cannot be read.
- **Unread badge.** One pill at the top right, "↑ N" (spec H7; the badge below). The read marker is the newest post that
  has been the reading position (the newest post of the first page on a first launch, the saved marker on a relaunch).
  Every post newer than the marker, shown or held by a momentum, is unread, posts that just arrived included; the badge
  shows their number. It falls as the user reads up, and reading down never makes a post unread again. A post removed by
  a stored deletion leaves the count once its row is removed (what is counted is what can be read).
  The span's posts newer than the marker are unread too, counted in the store (a capped count, read again after every
  load of the span, every batch or deletion that touches it and every move of the marker across it; never incremented,
  since a post stored between a read's page and its count would count twice): all of them while the marker is below
  the span, those newer than it while it is inside it, none once it is above it. The account's own posts are left out
  ("Own posts in Home").
  Passing the scan row reads none of the posts behind it. When the marker moves across the span, from below its upper
  edge (the top stretch's lower edge) to at or above it, the **unread range** begins: the posts strictly between the
  marker's old place and that edge, older than the marker and never shown at the top of the list. A post of the range
  is read only once it is the reading position, and the range's end on the side the reader came from moves to it:
  reading up from below (the posts an older-end load brought above the lower stretch), the lower end; reading down
  from above (a newer-end load's posts below the top stretch, or the posts below the scan row), the upper end; after a
  restore the reader comes from the restored post. The range ends when its ends meet.
  A load row's fill that kept the row below its posts in place is no scroll: it can put the reader at a new post without
  a single post passing the top, so the post read last does not say which side they are on. The place of the kept row
  does (`HomeFillEntry`; the nearest post at or below it, or the top stretch's lower edge when the scan row comes first):
  at or below the range's lower end the reader's page is connected to it from below and the lower end moves, so the
  posts above the reader stay unread; strictly inside the range neither end moves with that report, nor when the list
  reports the same post again before another. The list names the row it kept with the report after the fill
  (`reportReadingAnchor(_:afterFillKeeping:)`), under the upper-half exception and under the older end's usual rule
  alike. `HomeUnreadAfterFillTests` and `LoadRowExceptionTests` require it, on the scan row and on a gap row; the
  mutant `fillReadAsAScroll` fails them, and the list's `keptRowOnlyByException` (the kept row named under the exception
  only) fails the case with the scan row itself at the top.
  **Known limit: one range holds one stretch.** A reader strictly inside the range has unread posts on both sides, and
  one range cannot say so once a post between them is read: the next other post read, or a relaunch, whose restore
  reports the saved post, moves one end to the reader, and the posts never shown on that side count as read, also in the
  saved state. A fill is one way there (under the usual rule, with the load row itself at the top; the exception does not
  run then), a jump into the range another. A gap row at the top is a third: a row that is no post says no
  side, so when a gap row stands at the top right after the upper-half exception (one the page moved among its posts)
  and the reader scrolls down, the next post moves the upper end, and the unread posts above count as read, as they do
  for a reader who comes down from above to the same rows
  (`aScrollFromAMovedGapRowMovesTheUpperEndLikeAScrollFromAbove`). The exact fix is to store several unread stretches
  instead of one; until then the restore keeps its rule.
  The reader's place is judged by the span **as the list shows it** (`shownSpan`). A scan read moves the read cursors at
  its answer, and its last page merges the stretches, but the scan row stands and hides the posts until the batch that
  lands them: the next tick, a tick of the fill's own, or a momentum's end. From the answer to that batch the span
  before the read decides, for every scan read, from either end, with a tap token or without: the edge at which a
  crossing opens the unread range, the place of a kept scan row, the badge's part of the span and the row's count. Judged
  by the cursors, a reader who passes the row in between would read the posts it still hides. What is loaded, counted
  and placed next follows the cursors. `HomeUnreadAfterFillTests` require it (the last page and one before it, from both
  ends, at rest and under a momentum, and a gap row's fill beside a scan page that has not landed); the mutant
  `readerJudgedByLoadedEdge` fails them.
  There is one range: when the
  marker moves across a second span (a relaunch's window can open one above the range), the older range ends and its
  posts count as read. The jump to newest clears it, and nothing but the marker moving across a span sets it: a trim
  of the window (decision 0005, section 6), which moves shown posts into a span or the tail, never does, since those
  posts were shown and stay read. The badge counts the range's stored posts with one capped store count over the
  range, wherever the window has them (rows, the span or the tail), read again when the range changes or a batch or a
  deletion may touch it, never incremented, so a window that moves range posts into the tail keeps the count. The
  range is saved with the read marker as one read state (`ReadStateStore.saveReadState`: the stored state is read, the
  marker and the range changed, and the whole written, since the write replaces every part), and the anchor in its own
  write: a crash between them changes a count, never where the restore lands. A fallback restore moves neither the
  marker nor the range, and saves the ones restored, until the user acts. `HomeWindowUnreadTests` require it (reading
  up through older-end loads and down through newer-end loads lowers the count one by one, a relaunch restores the
  range, the jump clears it, a second range ends the first); the mutants `rangeIgnored` (no range: passing the row
  reads the span) and `rangeShrinksFromBelowOnly` (the lower end moves whichever side the reader came from) fail them.
  The badge shows "↑ N" up to 999, then "↑ 999+", and its accessible wording says "N unread", then "999+ unread": a
  capped count is at least the cap, so a sum with one passes 999 and never shows as an exact number. The source keeps
  the count it has. The scan row's number is the span's total, not its unread part. Until a scan
  read's posts land, the row and the badge keep the span as it was before the read (`shownSpan`), so each post counts
  once, in the span or as a row.
- **On screen.** The arrow points up, so the badge counts the range's posts only while they are above the reader
  (`HomeUnread.rangeCountAbove`): not once the reader passed them, nor while they read down through them, where a tap
  would lead away from them. They stay unread, and count again when the reader is below them. The badge hides while the
  list scrolls down, and is an overlay that changes no layout. There is no second pill for new posts, and no count of
  the late changes that wait under R11. The earlier "N new · N waiting" pill, beside a badge it hid, was rejected: two
  counts of the same posts, of which the one that said how much is unread disappeared whenever a post arrived.
- **Jump to newest.** The pill's tap ends a deceleration where the content is, and in the next frame the top posts the
  momentum held and the late changes that wait apply and the newest post goes to the top of the list, in one batch,
  through `requestRestore(_:holdsPosition: false)`; a jump holds no restored row. Every post is read after it, and the
  list follows from there.
- **Following (spec H6).** Once the user has gone to the very top of Home, every post that comes in above scrolls in, and
  the list stays at the newest post with nothing unread and that post as the saved position. The one deliberate
  exception to "a new post keeps the post being read", and only where the user put the list.
  - *When it starts.* When a move of the user's has ended with the first row at the ruler: a drag, a fling, the pill, a
    tap on the status bar, a pull to refresh once its band closed (`settleFollow`, at the start of every momentum poll).
    Never from the offset alone: a relaunch that restores the newest post rests at the top too, and keeps it. A pull
    that brought posts leaves the list below them (they keep the place), so it does not follow. The one start without
    a move of the user's is an account's first launch, which has no place to come back to (`opensAtNewest`): the slower
    relays' posts come in above the first ones, and the list would otherwise open some sixty posts below the newest.
    A hashtag's list and Mentions open the same way, but only until their first question for the newest ended and what
    it brought is in (`HomeTimelineSource.opened()`).
  - *When it ends.* When the user scrolls away, taps a load row or opens a picture full screen, when Home leaves the
    screen, and when the app goes to the background: hours later the list would otherwise skip, and mark read,
    everything that came in meanwhile.
  - *How.* The top insert applies as always, above the anchor and compensated, and the list then scrolls to its top
    (`followNewest`). So the batch, its anchor, the hold and the checks are those of any other insert. The scroll is
    UIKit's own animation, guarded like the return after a refresh ended (`MomentumLatch.beginClosing()`):
    what arrives meanwhile waits for its end instead of being compensated under it, then scrolls in. Farther than a
    screen, or with Reduce Motion, the list jumps.
  - *Never* while a finger is on the list, it decelerates or a pull spins: the posts apply above and the list goes up
    once that ended at the top.
  - Only a source that counts unread posts follows (`TimelineSource.followsNewest`): no other list does.
- **Checks.** The real-data workload checks the count in every frame (with no restored
  row holding, no post at or below the reading position unread outside the unread range), taps the badge mid-fling
  with a held top insert, and relaunches into a new source and container from the same store, read as the app reads it,
  with the container built before the source's first frame and a post unread; the saved post must land within 1 pt and
  stay pinned through a top insert and profile resolves until the first touch, and right after the relaunch the unread
  posts must be exactly those above the saved marker. The mutants `unreadIgnoresReading` and `restoreOffByOne` fail it.
  `HomeRelaunchUnreadTests` checks the exact unread count and the restored offset with the list built before and
  after the source's first frame.
- **Which check covers the relaunch.**
  - The store file: `HomeRestoreTests.aPositionSavedInTheStoreReadsBackWhenTheFileIsOpenedAgain` saves a position
    into a GRDB store file, opens the file again and reads the same position back.
  - The real launch path: `HomeTimelineUITests.testARelaunchRestoresTheReadingPosition` (the fixture backend, with
    `-AstrenzaFixturePositions kept` keeping its positions in a store file across launches) scrolls, sends the app to
    the background, terminates it and launches it again; the post read must be at the same place within 1 pt. Launched
    with `fresh` instead, it fails.
  - The rules in every frame: the real-data workload's in-process relaunch (above), in CI.
  - TL-1 on screen: the real-data mode of `gate-local` ends each seed with an in-process relaunch. After the gap
    steps, the reader rests on a post in the middle of the list; the source computes the position to save
    (`savedPosition`), and what the probe sees of that post is the checkpoint. The list goes away. The replay passes
    the computed position to an in-memory position store (`MemoryHomePosition`) and rebuilds the source over the same
    in-memory event store: a new source shows the first page `HomeFeed` reads with that position. The phase is judged
    like the synthetic gate's cold restore: every presented sample shows the saved post at its ruler plus the
    checkpoint's offset, within 1 pt. It does not exercise saving to the store file and reading it back, which the
    GRDB reopen test and the fixture UI relaunch above cover.
  - A gap row as the reading position: `HomeGapAnchorTests` rests with a gap row on the ruler and checks that the
    saved post is the post below it, at its offset in the layout then (the `gapAnchorStale` mutant, which keeps the
    post and offset of an earlier report, fails it); with the window's last row as the position, the post above it is
    saved. On screen, the gate's relaunch step compares the probe's offset of the saved post with the restored one.
  - The offset past the old content end: `LayoutContentSizeTests` commits a height change right after every height was
    set, with the offset past the content end UIKit still holds, and requires the compensated offset (the layout that
    reports only the change, the earlier defect, clamps it). It also commits a height change right after a structural
    batch that left 10 of 40 rows, and requires the compensated offset (the difference taken from `contentSize`, the
    `staleContentSize` mutant, clamps it to the top); `GapBatchMixTests` runs the gap load that removes every post above
    the gap in the container, where that mutant moves the gap row. On screen, the gate's relaunch step judges every
    presented sample from the first one, so frames shown before the restore settles fail it.
- **Known limit.** A restore at the very end of the list, with rows below the saved post that only the old run showed
  (a gap row that has just loaded its range, for example), cannot reach its offset: the new list's content ends
  sooner and the list rests at its end. It was seen in the workload when the reader rested at the end of the list;
  the workload's and the gate's relaunch read from the middle.
- **Known limit: a link card that is plain again.** The saved offset is the post's top relative to the ruler. A relaunch
  has the pages and sizes the account learned before ("Link previews"), so the post is measured as it was saved. When
  their file is gone (the system may delete it) or was not written yet, and the reader rested inside a link card that
  had grown and now stays plain (offline, its page failed, or mobile data mode, which reads no page), the post is
  shorter than when it was saved: its top lands exactly at the saved offset, and the ruler can show the next post.

### Gap load (M2b-6c, UX-3)

- **Gap rows.** Every gap the sync reports (`SyncState.gaps`) shows as one fixed-height row at the oldest end of its
  range, right after every post of its oldest second, so the stored posts of the range sit above it and older posts
  below. It reads "Load posts from X to Y" in local time. A gap row appears and leaves like a late insert and a late
  removal (R11, held during momentum); the pill counts no gap row. A row whose gap the sync no longer reports, while
  a gap it reports still overlaps the row's range (one relay's resume closed its part, another's did not), is replaced
  in the same batch by the gaps left, held only during momentum, tappable. Only when no reported gap overlaps it does
  it show "All posts of this range loaded", disabled, at the same height while it waits to leave, so it is no button
  that does nothing; reported again, it is tappable again. A gap entirely below what is loaded is not shown.
  The gaps known when the first page applies apply with it, so a restored position keeps the rows it was saved among.
  A gap that began when the app stopped reading (it went to the background, or the network went) has its row right above
  what came before that moment (`SyncMachine.jumps`, `placeGapsAtJumps`): the gap begins `liveOverlap` before the last
  message heard, so at its oldest end the row stood below the last posts read, on the screen of whoever comes back to
  them, where it waited under R11 until the reader had passed it. Nobody ever saw one. "Began when" is at most 300 s
  before (`heardWithin`): a quiet relay is heard once in two minutes, its stream counts up to a minute before that, and
  a phone takes a while to tell that its network went. The place is chosen when the row goes in and stays while it
  shows; the row's range and what a tap loads do not change. It goes in once a post stands above it: before, the list
  does not jump, and a break of the network would bring a row to its top.
  An absence is a range, from when the app stopped to when it read again (`TimeAway`). A new process takes the newest
  second its stored coverage reaches, and `liveOverlap`, for the first (`noteLastRun`). A run that was ended while it
  read (a crash, memory, a new build, new settings) recorded none of the streams that ran, so everybody's gap begins
  when that run did, or when their relay last came back, though the posts up to its end are there. So the time since
  when Home reads is kept with the account while it does (`SyncReport.reading`), and every gap from then on began with
  the absence. Its row stands above the newest post read when the list opened, whatever breaks come before the row does.
  A gap that began long before an absence is somebody's whose relay was gone already. Its row stands at its own oldest
  end. When both touch, the union would be one row, which would hide the absence far below or show the old gap where
  nothing is missing beside it. It is cut where the oldest gap of the absence begins (`GapReport.cuts`): two rows, each
  with its own range and its own load.
  **Only what can be loaded shows** (`shownGaps`). Of an author's missing ranges (`homeGaps`) those show above which a
  relay that reads the author recorded coverage (`GapReport.answered`), in this run or before: it answered, and has more.
  What reaches up to now is still being asked for, whether its relay waits for its turn, pages, hangs, fails, refuses or
  drops again. A row for it came at every return, stood between two posts beside which nothing was missing, and a tap
  brought nothing. The time of a running stream is no answer by itself, since it runs before the first page came. It is
  one when the relay serves the stream and its resume ended short (`noteServed`): such a resume records nothing, so that
  the next one pages again, and the stream above it cannot be recorded either, so without this nothing would ever show
  hours that are missing. It counts once no relay of the person is being asked any more, for another may have what is
  missing a moment later, and stays from then on, or the row would leave at every pull. A relay that is open and serves
  neither is tried in vain (`isTriedInVain`). `homeGaps` stays the whole for the backfill, for a tap's load and for the
  number of authors with gaps.
  With a span, a gap row shows only where its range overlaps a loaded stretch; one whose oldest end lies in the span
  shows at the top stretch's lower edge, right above the scan row (clipped there), and a gap reaching from the top
  stretch across the span into the lower stretch shows as one row at its oldest end. A tap on a clipped row loads the
  part of its range down to the stretch's edge; the span's posts are the scan row's. An older-end scan load that grows
  the lower stretch over a clipped row's oldest end makes its gap reach into the lower stretch: the row belongs at its
  oldest end among the loaded posts, below the scan row, and it is part of what the tap brought, so it moves there in
  the fill's batch, not as a late change. It leaves under its id and comes back under the next one (a gap row's id
  names its oldest end and a generation), because a batch never removes and inserts one id: the list's batch update
  and its height cache key rows by id. Both ids are named as filled from the older end; when the row was the one the
  list keeps in place, the first row below the scan row that stays keeps its place, as for the scan row. Until the
  fill applies (held during a momentum) the row sorts where it shows, so what lands meanwhile lands in order around it;
  in the tick that applies the fill, it leaves before anything lands (the tick's top inserts included) and comes back
  after the fill's posts. It does not come back when another gap takes its place in that batch: under its next id
  it would show beside its replacement until the next tick, and its going would then move the post being read (the
  mutant `replacedGapRowComesBack`). A moved row whose gap is gone with nothing in its place does come back, and waits
  to leave under R11 like every such row.
  Rows stay in timeline order after every tick, since every insert is placed by order among the shown rows: a row
  whose place a change moves while it stands where it was would put the next insert on the wrong side of it. So the
  scan row sorts right above the lower stretch's upper read cursor, not below the top stretch's lower edge where it
  shows too: a newer-end load moves that edge down past where its posts will land, and a merge (by a load, or by a
  recount of 0 while the row waits to leave under R11) moves it to the bottom of the window, while nothing moves the
  lower stretch's cursor past a shown row (an older-end load moves it up past posts not shown yet; after a merge the
  row keeps the cursor it had). The clipped rows at the edge stay between the top stretch's posts and the scan row
  wherever they sort, except those an older-end load moves. A newer-end load never moves a clipped row: its posts land
  between the row's place and the scan row, around its oldest end, also when they merge the stretches. A late insert
  released in that batch lands where its order puts it, also when the row it waited below left in that batch. A gap entirely inside the span has no row; when a scan load's page makes it
  overlap a stretch, its row is part of what the tap brought too: it lands in the fill's batch (held with it during a
  momentum), named as filled from the fill's end, not as a late insert. A gap first reported
  after the page returned, but before the batch that lands its posts, lands in that batch the same way when its row
  sorts among them, also while a momentum holds the fill; one reported after that batch is a late insert (R11).
- **Tap.** A tap loads the range from the end the list picked ("Which end") through the sync's gap fill
  (`Sync.fillGap(_:end:)`, which returns once its own fill ended and what it stored reached the source: ranges and
  stops carry their fill, so another load running at the same time neither holds nor fails it); the row shows its
  loading state at the same height. A post of the range asked arriving from elsewhere while the load runs goes with the
  load. Waiting late inserts stay placed by order through a load.
  - The newer end (`.newer`) asks the whole range. The posts it brings apply at once, held only during momentum, where
    their order puts them: above the gap row (a post newer than the post being read lands above it, compensated).
  - The older end (`.older(span:)`) asks a slice from the range's oldest end, `[a, min(b, a + span)]` for the range
    `a...b` the row shows, its pieces oldest first. Each row keeps its own span for the session: an hour at first,
    doubled after a slice that brought fewer than 50 posts and was not cut, halved after a slice a relay's page count
    or time cut, kept after a failed one, always between an hour and a day (the sync's clamp); the gap that takes the
    row's place carries it, and a rebuilt list takes it over. The posts the slice brings are parked as the fill's while
    relays answer, and apply in one batch when the fill ended (after what it stored reached the source), with the row's
    new state ("End of a load"): an older end's posts land right above the post below the row, so applied as they
    arrive they would move the list again and again; parked, it moves once per tap. That one batch is held during
    momentum whole: the row stays loading and its posts parked until the momentum ends or a touch begins. A failed or
    cut fill applies what it brought the same way, with the row's state. A rebuild keeps the load running on the
    rebuilt list, which reads what was stored from the store and parks what arrives after.
- **End of a load.**
  - The sync still reports a gap there (more remains): the row stays below what was loaded, tappable.
  - The gap closed: the row leaves at once, with the load's last posts. When it is the last row of the list, it shows
    "All posts of this range loaded", disabled, and leaves like a late removal: leaving on screen would shorten the
    list under the reader.
  - The load failed or stalled: the row is tappable again and shows a short reason at the same height (no
    connection, paused in the background, a relay that could not be reached, did not answer in time, asks to sign in or
    refused, too many posts in one second, or "could not load all of them").
  - The load moved the gap's oldest end (one relay loaded its part, another failed or paged only its top): the gap left
    takes the tapped row's place in the same batch, held only during momentum, with its state (its reason, or
    tappable), never a vanished row with the gap left waiting as a late insert, also when the tapped row is the last
    row (the row count stays).
  - The gap's oldest end moved without a load of it (a relay's backfill or a refresh brought its older part): a row on
    screen stays where it is, a tap on it loads the gap it now stands for, and it goes to its new place once it is off
    screen (R11).
  - An older end's slice closed the bottom of the gap: the row left for the rest of the range stands above the slice's
    posts, at the rest's oldest end, in the slice's batch; a slice that reached the range's top leaves no row. A slice
    a relay cut leaves its unpaged part a hole at the slice's bottom: its row stands right above the lower neighbour,
    tappable, and the rest's row above the posts.
- **Which end.** A tap on a load row loads the end its place names (owner's half-screen rule; `LoadEnd.at` in
  `AnchorPicker.swift`, beside the R6 picker, used by the container, the simulation and the strict checker through
  `spike-rejudge`): the row's midpoint in its layout frame strictly above the middle of the area between the insets
  loads the older end, at or below it the newer end. Both values are layout points, compared once, and the replay
  trace records exactly them at each tap. The scan row and a gap row of the home list load either end; a profile's
  list loads and labels its fill as the newer end whatever the place (`TimelineSource.acceptsOlderEnd(for:)`). The
  newer end's posts land above the row (and above every gap row at the top stretch's lower edge, which the batch
  fills along); the older end's land between the row and its lower neighbour. A tap is the user's action: it ends the
  restored row's hold at the tap and releases a held fallback.
- **Anchoring.** For the newer end, the post being read above the gap does not move; rows below may move down. For
  the older end, the post being read below the row does not move; the row and the rows above it may move up. The batches of a load name
  every row they fill and the end each loaded (`TimelineApplyBatch.filledGaps`, `end(of:)`, two gaps loading at once
  included); when one is the row the list keeps in place (rule R6), the list keeps the nearest row above it that stays
  in the batch instead (not one the batch removes, nor another row it fills), so a partly visible post above the gap
  stays and the loaded posts push the gap row down. For the older end the mirror holds: when the filled row is the row
  the list keeps in place, its lower neighbour (the nearest row below it that stays, not removed, filled or inserted
  by the batch) keeps its place, so the post being read below the row does not move and the loaded posts push the row
  and everything above it up. That rule is taken before the removed-anchor rule, because the scan row and a gap row
  often leave in their last load's batch, and the removed-anchor rule would keep the first loaded post. Any other
  reference is kept as usual: the post at the top of the screen never moves (a post above the gap row that holds the
  top stays, and the older end's posts push the row and the rows below it down), also with a resolve's growth or a
  top insert in the same batch, which are compensated in that update.
- **The upper-half exception** (owner decision; the one exception to R6). A reader who taps a load row in the upper
  half and then waits is looking at the row and what lies under it, so the older end's fill keeps the row's lower
  neighbour where it is, and the row and everything above it, the post at the top included, move up by the posts.
  The list holds a tap token: a tap on a home load row (the scan row or a gap row) whose end is the older end and
  whose source accepts it (`acceptsOlderEnd(for:)`, false for a profile) creates it; there is at most one, the last
  tap's, with no time limit. Every event that makes the reader's place differ from the one they tapped in ends it,
  through one function of the list (`endTapToken`), and the source hears the reason (`TapTokenEnd`): a touch, a drag
  (`tracking`), a deceleration, a scripted scroll (`scrollRequest`), a scroll-to-top tap, a restore, a jump, an offset
  or inset change that is not the list's own compensation (`foreignOffset`), a rebuild of the list, a layout reset (a
  width or Dynamic Type change), the list leaving the screen, and another load-row tap (`otherTap`). The tap on the
  unread pill (`jump`) goes through the list and ends it at the tap: what it changes applies a tick or more later, and
  a waiting fill would apply before it. The fill itself ends the token too, in both
  the list and the source, without a reason, whichever rule it took, also when it shared its batch with other changes
  (`TimelineApplyBatch.sharedTapToken` names the token then). The list's own
  compensation, of any batch or of the end space, never ends it. A touch is seen only through the list's poll of
  `isTracking` at each tick and the scroll view's delegate; the token keeps the tracking state it last read, so the
  tap's own touch, still read as tracking at the next tick, does not end it, and a later touch ends it only as a change
  from not tracking to tracking, or at the drag's begin. A touch shorter than a tick that does not scroll is not seen
  (a stated limit). The source applies the token's older-end fill alone, in a tick of its own after the one it became
  ready in (with two fills ready, the one without a token first), and labels only that batch with the token
  (`TimelineApplyBatch.tapToken`). A fill waits one tick at most: when that tick has other work, the fill is given back
  and applies with it under the usual rule, so nothing that keeps arriving starves it, and only that token's fill is
  given back; another token's fill, ready in the same tick, still gets a tick of its own. What the fill changes changes
  with its posts, in its batch, also when a momentum holds it: the scan row's count, the badge, the scan row leaving
  after the last page, and the gap rows whose place is among those posts or in the range the gap load covered (they are
  no late inserts meanwhile, nor do they take another shown row's place early: a row such a gap replaces besides the
  tapped one stays until the fill's batch and leaves in it, named as filled). Until then the row stays as it was, loading, and a tap on it starts nothing. The list
  takes the exception only when all five hold: the batch carries the live token; nothing ended it; the batch applies
  that fill and nothing else (no declared height change, no scroll request); the lower neighbour (the nearest row
  below that stays, not removed, filled or inserted by the batch) exists and shows at least in part between the ruler
  and the bottom inset; and unread posts would not lie on both sides of the reader there, that is, the neighbour's
  place is not strictly inside the unread range (owner decision; `unreadOnBothSides(keeping:)`, "Reading position and
  unread badge"). One range cannot say that the posts above and those below a reader are unread and the ones between
  read, so the exception would count posts as read that were never shown. The reader gets there by a jump over loaded
  posts (a scroll-to-top tap, a hard flick), by a second tap before the first tap's posts were read, or at a gap row
  inside the range reached from above; a normal scroll to the scan row leaves no unread post below it and keeps the
  exception. The mutants `exceptionWithUnreadOnBothSides` and `noExceptionWithARange` (any range stops it) fail the
  tests of both; `givenBackWaivesEveryFill`, `waitingScanShowsItsCounts` and `waitingFillsGapsLate` fail
  `HomeWaitingFillTests`. The list keeps that row at its offset and measures the inserted rows against it
  (`ensureMeasured(holding:)`); otherwise the older end's usual rule above applies unchanged. A newer end, a fill held
  by a momentum (the momentum's deceleration ended the token) and a profile's list never take it. Times are the
  source's tick times only: the tap is stamped with the tick that handled it, the batch with its own
  (`TimelineApplyBatch.time`). The home replay's trace records each tap with its token, every end with its reason and
  tick time, and each fill under a token with the row kept and whether by the exception, or why not
  (`TapTokenUsual`: other changes in the batch, no row below on screen, unread posts on both sides).
- **The fill pages only the missing pieces.** A fill reads the coverage the store confirmed, with each open live
  stream's time counted (`homeGaps`' view), not the coverage it asked for: a write that failed is asked again. Per
  relay, it cuts the range into pieces by the set of authors still missing there (`GapPieces.plan`), each piece naming
  only its authors over its own stretch (each set a recorded filter shape), so covered stretches are never asked again
  and each tap on a deep gap goes deeper. One planned REQ per relay at a time: the pieces of a relay run one after
  another, and the range pager runs each piece's planner pieces one after another (`RangePager` `serial`), under one
  page count (`gapPages`) and one time limit (`gapTimeLimit`) per relay per fill. A piece cut by the count or the time
  stops the relay's later pieces, which stay unasked holes. Planned work that starts later (the next piece, a piece the
  retention held, a piece paged again under a new pager after its session was replaced or its relay's limits changed)
  is cut again when it goes out, as `GapPieces` cut it, on the coverage its fill reads then (a tap's fill the
  confirmed coverage, the backfill the coverage it asked for; a queue another fill joined reads both, and a stretch
  counts as covered only where both cover it): a piece with nothing missing any more is skipped, and one partly covered
  becomes the stretches where the set of missing authors changes, each naming only its missing authors, in the queue's
  order, the first under the relay's page count and time limit left. A resume that confirmed part of an author's
  stretch meanwhile is not asked again there; a part whose write failed is. Inside a running piece the same check runs
  before every request it sends (a planner part's first page, the next page, a confirmation; `SyncMachine.recheck`),
  on the same coverage, over the stretch the part's pages have not proved yet: an author whose coverage holds it now
  is not named again and claims only what the pages that named it proved (down to above their oldest event, all of
  the range once its part finished, nothing before a page of it ended with EOSE), whatever the range's end, and a
  planner part with no author left sends nothing and is not counted, so the next part gets its page. Only the authors
  narrow, not the stretch: the pager pages down from its cursor. The two requests that ask only whether the page
  before them was cut (the confirmation below its oldest second, the one older post below the range) never narrow:
  their empty answer completes the part, which proves the page whole only for the authors it named, and a dropped
  author's posts may be what cut it. Each names the page's authors, or is skipped when none of them is missing. No
  page goes out once its fill's time on
  the relay ran out: not a piece that starts then (the next piece, a held one the retention starts late), and not a
  page an answer handled after the deadline and before its timer asks for (the next planner part, a confirmation, the
  next page); the relay ends cut by the time there, keeping what its answered pages proved, and sends nothing. The
  pieces still waiting, and every fill's piece held for retention, count for the one-slot relay's stream
  (`othersWaitForSlots`) until they start or are skipped or dropped: the stream is cancelled once at the first piece
  and sent again once after the last, or once the held pieces are dropped (a stop or mobile data mode while the
  retention held them). Each
  relay's end (complete, cut by the count or the time, CLOSED with the relay's reason, or another stop) goes to the
  fill's stop log (`GapStopLog`). A `rate-limited` CLOSED ends nothing: the transport sends the request again after
  the relay's delay (up to an hour, never less than its own ladder's step) and blocks that type of message meanwhile,
  and the stop log keeps beside the relay's end that it rate-limited the fill, with the delay it gave and that wait
  (`rateLimits(of:)`). The fill's result carries the range it asked (`asked`) and whether a relay was cut (`cut`). Both ends are built: `.newer` asks the whole range with its pieces newest first;
  `.older(span:)` asks a slice from the range's oldest end, its span clamped to 1 to 24 hours and the slice to the
  range, pieces oldest first, and records only what its pages ended with EOSE over, leaving the rest a hole. The list
  asks for either end ("Gap load"). The backfill pages through the same queues, over the coverage it asked for
  ("Backfill after an absence").
- **Sync.** A gap fill that stops in the middle (a relay went away or silent, or the app paused) keeps the pages that
  ended with EOSE, as a resume's page budget does; a refusal, AUTH, a replan or a relay that cannot serve still records
  nothing, and so does a resume. A relay's live coverage counts from when its stream was sent (and sent again when its
  connection opens again): until then the stream returns only its newest page, so posts made while the relay was away
  beyond that page show as a gap instead of staying hidden. The seconds between where the relay's resume paged up to
  and when its stream went out on an open connection are paged too (`pageUpToLive`): a connection that opens after
  the resume started, or a stream that waited for the resume's pages on a one-slot relay, leaves no gap row. Those
  seconds are paged only after the relay's resume pages ended, and only if each recorded coverage up to its upper end:
  coverage above a resume that paused, stopped or ran out of time with nothing would make the next resume start above
  it, and the resume's range would never be paged again. Then they stay a gap until the next resume, which pages from
  the old coverage. On a one-slot relay each such page makes the stream wait again, so a relay gets at most
  `liveFollowUps` (3) of them per resume, and again after each background discovery run its stream yielded to
  ("Subscription slots"); what is left is a gap. The home gaps are computed in SyncCore (`homeGaps`), so the world loop shows the gaps
  the app shows.
- **Checks.**
  - The world loop's plan takes relay B away for a few seconds while its authors post more than its resume fetches,
    which leaves a gap in the middle of the timeline; the sync also reports one at the bottom of the stored history.
  - SyncCore guards the fill's pieces with mutants: `pieceClaimsAllAuthors` (a piece names every author of its relay),
    `pieceBudgetPerPiece` (each piece its own page count), `fillOverAskedCoverage` (the fill reads the coverage it
    asked for), `olderAsksAboveSlice` (an older slice asks the whole range), `piecesInParallelPerRelay` (the pager
    starts every planner piece) and `queueBouncesStream` (waiting pieces do not hold a one-slot relay's stream) each
    fail a test. `tapsOnADeepGap` taps a gap of several pages again and again; each tap stores more of it.
  - The real-data workload taps gap rows at several positions over seeds 1-6 (on screen, above and below the screen,
    and as the R6 anchor), the bottom one once while relay A drops its connection (the load stalls and the row shows
    its reason) and again once relay A is back; every frame is checked as before, a post a load asked for may apply on
    screen, and the post read above the gap must stay within 1 pt. The mutant `fillBelowGap` fails it; `gapRowHeld`
    (the post below the gap kept instead of the one above) fails a container test with the gap row as the R6 anchor.
  - The real-data mode of `gate-local` delivers the trace's three gap loads, each only on a tap of its row, in three
    static phases: relay B's gap (its posts apply), the bottom gap while relay A drops (it stalls), and the bottom gap
    again (it closes). The gap row is three quarters down the list, below the posts being read. The strict checker
    re-derives each step from its evidence, its dumped samples and the workload log: the tap asked for the row's
    range and got the trace's load of it; the load ended as the step expects; the gap row is on screen at the start,
    never the top anchor, at one height; the load's posts were presented in a sampled frame, none below the row, and
    exactly those were inserted by the step's batches, which name the row; every one of them has a layout position at
    the step's end, logged on screen or not, above the gap row or, once the row left, above the first row below the
    gap's range, and each position on screen is where the step's last sample shows it. In these traces relay B's posts
    are newer
    than the stored posts just above its gap, so most of them land above the screen, compensated; loads landing on
    screen are covered by the workload.

### Backfill after an absence (owner decision 2026-12-13)

A resume pages each relay's newest pages only (S2), so after a long absence most of it waits as gap rows until the
user taps them. On a free path the sync loads them itself.

- **Bound.** The bound is per absence. Within one process, an absence is the time between the previous return (a
  start, or the app coming to the foreground) and this one, cut to the newest 24 hours before this return
  (`SyncConfig.backfillReach`); a start has no previous return, so its absence is the whole 24 hours. Every return
  loads only posts within the 24 hours before it, those of absences carried over from earlier returns included: an
  absence that ended a day or more before the return is dropped, and of one that ended later only its part inside the
  return's 24 hours loads. Older parts stay gap rows for a tap. The backfill stores at most 1,000 posts of each
  absence (`backfillPosts`), counted against the absence their `created_at` falls in, whichever return loads them (a
  range never spans two absences): the events its pages brought that the store holds, each counted once (a note read
  from two relays counts once), including ones the store already had, for example from another relay's resume, so a
  count may stand for fewer new posts. A return's new bound covers only posts newer than the previous return; older
  ones stay under the bound of their own absence, what is left of it, never a new one. Newest first, the backfill
  loads the gap rows of every absence below its bound inside that reach, with the pages a gap fill sends (`pageLimit`
  50, its page budget and time limit), never larger ones, and never on a metered path or in mobile data mode. Why
  these numbers: a day covers a night or a working day away, the absences a reader scrolls back through; older holes,
  up to the 60-day reach, stay rows for a tap. A thousand posts are several hours of a large home timeline, about
  twenty pages of fifty spread over the plan's relays, and bound what one absence adds to the store and asks of relays
  that rate-limit; a return loads at most the bounds of the absences inside its 24 hours, in practice its own and what
  a pause left of the ones before. Larger pages would ask more of each relay per request and meet more refusals of
  `max_limit`; the bound caps a run already. When an absence reaches its bound, the pages still in flight for it are
  cancelled and what they brought stays, so an absence may store a few pages more.
- **When.** Once the return's resume ended (no resume paging or queued), retention is idle and no gap the user tapped
  is loading. It loads the newest gap row first, its part inside one absence, through the gap fill's ranges (`fillGap`
  with its own fill number, on every relay of the plan with an author still missing there), one row at a time. It
  starts above the coverage the sync asked the store to record, confirmed or not, so it does not fetch the resume's
  pages again; a coverage write that failed is not loaded again by this return (its row stays). A range that ended on
  its own (completed, out of pages or time, refused) is not asked for again in this return, so a gap a relay cannot
  fill does not loop. A range a new plan stopped (a newer discovery result moved its authors, or a relay cannot serve
  the account) is loaded again after the new plan's resume.
- **Stops.** An expensive or constrained path (cellular, a personal hotspot, Low Data Mode: `NetworkPathStatus`
  `isExpensive` or `isConstrained`, the sync input `meteredPath`; a sync assumes a metered path until a path says
  otherwise, and a path that goes away keeps the last answer) and mobile data mode (on, or automatic on such a path)
  stop it. A gap row the user taps, a slice of the end that sends ("End slices") and a pull stop it too: it gives way,
  keeps what its pages fetched (as a fill that pauses does), and goes on with the same range once that load or the
  pull's resume ended, as it does when the path is free again. The background pauses it; the next foreground is a new
  return: its own absence gets its own bound, and an earlier absence that was paused (by the background, the path or
  mobile data mode) goes on with what is left of its bound. An absence at its bound loads nothing more, on this return
  or a later one.
- **A relaunch.** Gap rows survive a relaunch ("Gaps after a long absence"), and a launch is a return: an absence
  older than the last relaunch, but inside the 24 hours before this one, is loaded; one older stays rows. Known limit:
  a launch has no previous return, so its absence is a new one with a full bound, even over posts an earlier process
  already counted against its own; keeping the returns and counts across launches would need stored state.
- **On screen (TL-1, R11).** The list tells the sync the ranges of the gap rows inside its bounds (R11's on-screen
  test) after every tick in which they changed, during a momentum too, and none when its frames stop. The backfill
  does not start a row on screen; once the row left the screen, it loads it. A row that comes on screen while it
  loads, or within the frame of the report, is not stopped. Nothing it brings is a load the user asked for, so its
  posts are late inserts: off screen they apply at once, compensated (a gap row above the screen keeps the post being
  read where it is; below it, nothing on screen moves); one whose position is on screen waits like any late insert
  (R11, counted in "N more"); during a momentum they all wait and apply in one batch when it ends (Hold). The gap
  row's range shrinks in place at its height; a row whose gap closed leaves like a late removal, as after a resume.
- **What it says.** `OwnFill` keeps how many posts the last return that needed it brought and the times of the oldest and
  the newest, for the relay diagnostics: the absences forget their counts when the return is done. A return that finds
  nothing missing says so only while nothing was filled in this run. It is not stored.
- **Checks.** Machine tests: the backfill starts only after the resume, below what the resume fetched, loads the day
  before the return newest first and stops at the bound, leaves a row on screen until it leaves, gives way to a tap, a
  pull, a metered path and mobile data mode and goes on after, pauses in the background, loads an absence older than a
  relaunch, and does not ask again for a range a relay refused. Per absence: an absence at its bound loads nothing
  more over several short returns while each later absence loads within its own bound; a paused backfill goes on with
  what is left; a long second absence loads its own bound and nothing of a first absence that ended more than a day
  before; three returns thirty hours apart on a metered path and a free return five seconds later load nothing older
  than a day and keep two absences; an absence carried over loads only its part inside the next return's day. A range
  a relay refuses after a replan and a stop is asked for once. A range a new plan stopped loads after the new resume,
  and a coverage write that failed is loaded again on the next return. The shell passes the path's cost and the rows
  on screen to the machine and to one started later. A world-loop scenario comes back after eight hours without a
  relaunch: on a free path the newest part of the absence loads up to the bound and the rest stays in gap rows; on a
  metered path and in mobile data mode nothing beyond the resume is fetched. The shell keeps the last report of the
  rows on screen while it is busy with an earlier input. The real-data workload ends, for seeds 1-4, with a return on
  a free path instead of the gap loads, the middle gap row on screen (loaded once it left), above the screen, below
  it, and below it while a fling coasts through the backfill's pages; every frame is checked as before, and the
  backfill must never start a range on a gap row on screen in that frame and the one before. The mutants
  `gapsNeverOnScreen` (the list tells the sync no row is on screen) and `insertsNotHeld` (what the backfill brings
  applies while the list decelerates) fail it.

### End slices (owner decision: the end of Home loads by itself)

The end of the home timeline loads older posts without a tap, the store's first, then the relays', a slice of time at a
time, under guardrails. The sync's part is `Sync.loadOlder(through:span:tapped:below:)` (SyncCore:
`SyncInput.loadOlder`, `EndSlices`); where the end stands and which slice it asks next is the end loader's
(`EndLoader`), one per home list; a rebuilt list starts at its window's end again, since what an earlier one asked is
covered and answered without a request.

- **The list's part** (`HomeTimelineSource+End`). Once the end row is within two screens of the reader, one step at a
  time: the next stored page (100 posts) above the end's floor; with none left, the next slice, whose posts are then
  read from the store like any page. The floor starts a day below the post the list opened at and falls with every
  slice asked. It keeps the list whole: the store can hold one author's much older posts (a profile the user visited),
  which would stand where every other author's are missing, so a stored post below the floor waits. The first slice
  starts at the home floor or the opened post, whichever is older: above both, a hole between two posts has its gap
  row. Down to the home floor nothing is asked, so the stored posts above it show offline and in mobile data mode too.
  What a slice brought shows after three seconds even when a relay has not answered yet. The end row is always the last
  row, one fixed height, and says what goes on: loading, a tap to load (mobile data), a failure's reason, no posts found back
  to a date, nothing older. One tap goes on until it brought 20 posts, since a slice can hold very few.
- **Posts missing at the end** (`HomeTimelineSource.isAtEnd`). A gap row sits at its range's oldest end, so a first
  launch, whose newest pages stop above the window's start, would show one right above the end row, and the slices would
  start below it. A gap with no post below it (nor, before the first slice, unread stored posts) has no row: the first
  slice, and the first of each tap, reaches up to its newest second, at most a day in all, with its lower end where it
  would be without it. Only where the relays may be asked (a free path, or a tap on a costly one): elsewhere a slice goes
  on only to what the relays answered before, and the hole would stop it. Not every slice takes the gap along, or one
  silent relay would be waited for each time. What the slices could not bring gets its gap row once older posts stand
  below it (the posts of a slice still running do not count: the gap grows by it when the same relay misses it too), and
  the end row says "Some relays did not answer" until then. A row on screen whose gap comes to the end stays, tappable,
  until it is off screen.
- **No post moves.** A page lands between the last post and the end row, and its batch names every row below that post
  (the end row, a gap row still there) as filled, so when one of them is the anchor the post above it stays. A list that
  showed only its end row opens at its first posts.

- **The home floor** (`SyncMachine.homeFloor`, `SyncState.homeFloor`): the newest of the authors' gap starts
  (`gapLowerBounds`, else the window's start) over every followed author the plan routes, reachable or not (the
  authors the gap report lists for another reason are left out). A profile's deep coverage moves only its author's
  start and an author whose relays went down keeps its start, so neither moves the floor; it changes within a run only
  when the plan's routes change. Going offline unroutes nobody. No routed follow, no floor: a slice then has no relay
  to ask (`noRelay`) and waits for a tap.
- **A slice** is `[max(T − span, L), T]`, `T` included: the second of the lowest post shown for the first slice (the
  posts sharing it below that post are asked again), then the second below `askedDownTo`, the lower end of the last
  slice that moved it, so every slice ends strictly below the last and no second is asked twice. (A slice that
  takes posts missing at the end along has their newest second as `T`; its lower end stays.) A slice moves it
  whatever its relays brought (posts, nothing, holes, a cut); a failed slice, one that waits and one that asked nobody
  leave it. `L` is the second of the hundredth stored post strictly between the slice's lower end and `T`, when the
  store holds 100 there. The span starts at an hour, doubles after a slice with fewer than 50 posts, halves after a cut
  one, from an hour to a day. The posts are counted in the store over the slice, strictly below the lowest post the list
  shows (`below`, its cursor), so neither that post nor one above it in its second counts, and since the slices do not
  overlap no post counts twice. No slice reaches below the second 0: the slice that reaches it ends the loader
  (`reachedOldest`), a stop that is no failure and asks nothing more by itself. (The pager's last confirmation of a
  slice that ends at 0 still asks for what is older, `until` −1 with no `since`, which no event can match.) Every bound saturates: a post's second,
  `T`, the hundredth post and the span never trap, whatever the number; a slice whose `T` is in the future keeps its
  lower end and ends at now.
- **What a slice pages.** Its missing pieces on the plan's relays over the confirmed coverage with the live streams'
  time ("Gap load", `GapPieces`, newest first), as one gap fill: one planned REQ per relay at a time, never beside a
  load the user asked for or a retention ("Other work first"), one page count (`gapPages`) and one time limit per relay
  (`sliceTimeLimit`, 15 s: the reader waits at the end of the list, and the next slice waits for this one), the
  check at every request, deadlines at every dispatch, the queue's waiting pieces counted for a one-slot relay's stream
  (cancelled once, sent again once after the last piece). A slice that stops ends: it never sends a cancelled request
  again, so no request of it goes out beyond its pager's page count, and only an answer that ended with EOSE counts as
  one of the two empty answers that prove a range complete (a cancelled one never). It
  claims what gap fills claim: only pages that ended with EOSE and were stored, for the authors they named; a cut
  relay's lower part stays a hole. A slice with nothing missing sends nothing and ends at once. One slice runs at a
  time, and the backfill gives way to one that sends: the relays the slice is about to page keep their live streams
  back meanwhile, so neither the stream the backfill's end would send nor the resume that stream would start goes out
  beside it, and a slice that finds other work there all the same ends busy before it sends. A one-slot relay's stream waits the same way for the next slice asked while one runs, on every
  relay the slices page, so two slices asked at once over one or several one-slot relays cancel each stream once and
  send it again once, after the second. The price: a relay whose part of the running slice ended keeps its stream back
  until the next slice ran there, while another relay of the running slice still pages (at most that slice's time
  limits).
- **Other work first.** A slice never waits beside other work and never makes it wait. When a load the user asked
  for (a pull's or a return's resume, the resume of a relay that connected, a gap the user taps, a profile's query) or
  a retention starts on a relay the slice needs, or runs, is queued or is held there when the slice would send, the
  slice stops the way the path's cost stops it: its ranges end keeping only what their pages that ended with EOSE and
  were stored proved, its queued and held pieces ask nothing, and it ends busy (`waiting(busy)`), neither failed nor
  answered, its position where it was. A retention is asked for or runs for every relay. The input that starts the
  other work stops the slice, so that work's request goes out in that input and the slice's is cancelled in the same
  batch: a relay whose slots the slice's page and the stream fill sends the user's request as soon as the CLOSE frees
  one, and a retention asked for while a slice pages runs in that input. A user's load never waits for a slice, on any
  relay, whatever its slots. A slice asked while such work runs, waits or is held ends busy before it sends anything,
  so no slice waits for admission either. The loader asks again by itself 30 seconds after a busy end
  (`EndLoader.busyPause`), never at once, since the other work is most likely still there. The backfill is no such
  work: a slice stops it. Nor is the page a relay's own stream needs for the seconds it was away: on a one-slot relay
  every slice cancels the stream and that page follows it, so a running slice counts only the relays it still has work
  on, and the caller of one about to start waits for a running resume and asks again (`Sync.loadOlder`) instead of
  pausing the end for 30 seconds. A pull or a return that joined the page still goes first. Before each request a slice
  checks its relay's back-off again: one learned while it runs (a CLOSED for an earlier slice's request reported late)
  ends that relay's part there, keeping what its answered pages proved. Without a slice nothing changes.
- **Index relays** are never asked, even when a plan names one.
- **Back-off.** A relay that closes a slice's request (CLOSED, any reason, also one the transport answers by sending the
  request again: too many subscriptions, `auth-required` before the AUTH answer, reported as `closedAndRetried`, and
  backed off even when the request sent again is answered) or rate-limits it (a refusal, or a `rate-limited` CLOSED the
  transport answers by sending again) is left out of the next slices: 30 seconds, doubled per back-off in a row, at most
  15 minutes, or the relay's own delay when that is longer, up to an hour (a relay's number is untrusted); the end
  saturates and never wraps; time is the machine's input. A relay that stays silent until a slice's time limit while
  another relay answered it backs off the same way, or every page at the end would wait for it. An AUTH challenge alone, or an AUTH question that opens
  without a CLOSED, is no back-off. On a read-only session an `auth-required` CLOSED cannot be answered: the request
  ends refused, the relay backs off and is listed as one that cannot serve the account (taken out of the plan). An
  answer ends the run of back-offs. Its authors' part of each slice it misses is a hole. A slice never shares a request
  with a tap: fills share one only after a retention hold, and a retention stops every slice. A refusal is kept until
  the slice's outcome read it, however many other fills end meanwhile. A CLOSED or a rate limit for a slice's request
  that arrives after the slice's range ended (the request was cancelled when its time limit passed, the path turned
  costly or other work stopped the slice, and the report was already on its way) still backs the relay off, once per
  request: a CLOSED the transport sent again and the end that reports it are one strike. The report that the transport sent a closed request again (`requestClosed`) is read by this
  bookkeeping only: it reaches no live coverage, resume or backfill, so without a slice it changes nothing.
- **Waits.** A slice that has to send waits for the path ("No connection") and the foreground, then for a relay out
  of back-off and able to serve it: with every relay it needs in back-off it sends nothing, moves nothing and says when
  the earliest back-off ends (`waitingForBackoff`); a tap before then asks the relays that are due, and the loader asks
  again by itself once the time passed. With none in back-off but none able to serve it now (an AUTH question open
  there) it waits for a tap (`relaysCannotServe`). On a metered path (assumed until a path says otherwise) and in
  mobile data mode a slice that has to send waits for a tap, each tap one slice. A slice keeps its tap while it runs,
  through holds, recuts and restarts: when the path turns costly or mobile data mode comes on mid-slice, a tapped slice
  goes on to its end, and one that was not tapped sends nothing more (its ranges end keeping what their answered pages
  proved, its held and queued pieces ask nothing) and waits for a tap, leaving the position. A slice with nothing
  missing runs on every path, offline included. So does one that at least half of the plan's relays completed before
  (an earlier run's), offline or on a costly path, and with the path free one that any relay completed before, when the
  rest fail or back off: it is answered with holes, or one dead relay would stop the end in front of posts the device
  holds. Off a costly path the end goes on by itself. Mobile data mode coming on stops an untapped slice before the
  replan that lowers the relays: a part the new plan drops is stopped with the rest, never answered by the parts left,
  and the slice waits for mobile data mode without moving the position, each relay keeping what its answered pages
  proved.
- **Outcomes.** A slice that some relay it asked answered with a page, or that had nothing to ask (its pieces all
  covered at its start, or, having sent nothing, all covered when it ended, on every relay of the plan), is asked (`answered`, with whether a hole is left, whether a relay was
  cut, and whether an author listed unreachable is missing in it: such a slice is no proof that it holds every post,
  and its empty run says some relays did not answer). Whether a hole is left is decided once the writes of what it
  fetched settled, over the confirmed coverage (`SyncMachine.settled`): a coverage write that failed leaves its holes.
  One where every relay it asked refused, closed, timed out or could not connect failed: nothing below was learned, the
  position stays, and a tap retries. A relay counts as answered only when it answered a request; a part that was
  covered without one adds nothing when the other parts needed the network and none answered. The claim of a range
  that ended with a request out stops one second above the oldest event its answered pages showed, below which that
  request asked, so an event of it the store reports unwritten after the end lies in the hole the slice left, and no
  claim covers it later ("Failed writes"). A slice that sent nothing failed nothing: it answers only when nothing is
  missing in it on any relay of the plan; a relay left out in back-off or unable to serve it keeps it waiting as above,
  and so does a slice whose relays stopped it without closing anything (an AUTH question opened, the relay cannot serve
  the account). A path that
  drops, or the background, during a slice makes it wait, not fail: the path's state wins over the relays' failures,
  and the same seconds are asked once the path is back. A slice the sync's stop cut off moves nothing. The machine keeps
  each result until the shell took it (`SyncInput.endSliceTaken`), so a caller never waits for a result pruned under
  it.
- **The empty run.** An asked slice that holds no post adds its length, holes or not (an author whose only relay is
  dead leaves a hole in every slice, so a rule that left such slices out would never stop); a slice with a post ends
  the run. A day of it stops the loader: "No posts found back to" the position, with "Some relays did not answer"
  when a slice of the run had a hole; a tap asks the next slice, and one with posts lets it go on by itself. A post
  the list leaves out for a mute is no post here, nor one of those a tap asks for: the sync counts them, since it knows
  no mutes, so the list counts again once it read the slice.
- **After a relaunch** the asked slices are gone. A hole a failed relay left keeps its author's coverage below it, so
  the end asks for that time again when it reaches it.
- **Checks.** Machine tests over a driver with time as input, each rule with a mutant that must fail it
  (`EndSliceMutant`): a cut slice claims only its top (`sliceClaimsBelowFetched`); asked slices are ranges
  (`sliceAsFloor`); a profile's depth and an author's reachability do not move the floor (`floorFollowsProfile`,
  `floorFollowsReachability`); 300 authors over a small message length and two slices asked at once never have two
  REQs in flight on the relay (`endSlicesInParallel`); a refusing relay is left alone for its back-off
  (`endIgnoresBackoff`); one dead relay and ten empty slices stop at a day without asking the dead relay in its
  back-off (`endNeverStops`); each slice starts just below the last (`endSliceRepeats`); no slice asks a second twice,
  the oldest second ending the loader (`endSliceRepeatsLowerSecond`); no answer fails (`endFailureAsEmpty`); a metered
  path waits only to send (`endSliceOnMeteredPath`); only a tapped slice goes on when the path turns costly
  (`sliceForgetsItsTap`); offline a covered slice still runs (`coveredSliceWaitsOffline`);
  index relays (`endAsksIndexRelay`); every relay in back-off and ten taps move nothing (`endBackoffSliceAsEmpty`); a
  slice waits for the earliest back-off (`backoffUntilLatest`); a back-off learned mid-slice stops its next page there
  (`endIgnoresBackoff`); a path that drops mid-slice waits (`pathDropAsFailed`); a slice stops for a tap and a
  profile, a pull, a tap in the window and a retention on one-slot and two-slot relays, the other work going out in the
  same input, and ends busy, asking again only after the pause, and a slice asked beside any of them or beside a tap
  held for a retention ends busy before it sends (`sliceWaitsBesideOtherWork`); a CLOSED reported after a slice's
  range ended still backs the relay off, once (`lateReportDropped`); a range started again on a replaced session or
  under a new limit never covers a failed write (`failedWriteForgottenOnRestart`). A one-slot relay's stream outlives
  three queued pieces of a slice, and `queueBouncesStream` still fails that; scenario tests cover the backfill's stop,
  two slices on one and on two one-slot relays, a slice that sends nothing, failed coverage writes, 65 results, a
  relay's extreme numbers, a CLOSED sent again, the foreground, a refusal kept past the stop log's pruning, a retried
  CLOSED without a slice (the commands are those of the run without it), mobile data mode's replan, and the traces
  where waiting once held other work: a retention asked for while a slice pages, a slice asked while a retention
  waits, a two-slot relay whose stream takes a slot (replayed into the transport's request machine), a session
  replaced and timers due beside a tap, a relay in back-off left out of a slice, and a tap held with a slice. Failed
  writes are tested in both orders around each competing claim (a tap over the same seconds, a replaced session, a new
  limit, a cost stop), each with a successful write as control.

### Tabs and settings (M2b-7a)

M2b-7 is done in two steps: M2b-7a, the tabs and the settings screens; M2b-7b, profiles, threads and the NIP-05 badge
on the profile, which draw resolved rows and so follow the resolvers.

- **Tabs.** A SwiftUI `TabView` with the working tabs, Home then Settings. Profile is not a tab yet: a header of the
  account's own profile needs its kind 0 and avatar from the resolvers, and a header without the posts list would not
  be the working tab UX-6 asks for. M2b-7b adds it between Home and Settings.
- **Reordering (UX-6).** The iOS 26 customization was tried on iPhone simulators on iOS 26.5 and iOS 27.3
  (`.sidebarAdaptable`, `.tabViewCustomization` with a stored `TabViewCustomization`, a `customizationID` per tab).
  On an iPhone it offers no
  way to reorder: a long press on the tab bar does nothing, and with more than five tabs the system's "More" list has no
  Edit button. The customization edits the iPad sidebar, and its tab order cannot be set by the app
  (`SectionCustomization.tabOrder` is read-only). So reordering on an iPhone takes an order editor of the app's own,
  with the tabs built in the stored order. Decided by the owner: it stores one order for the whole app, not one per
  account. It came with the Search tab (`AppPreferences`, in the user defaults): Settings' "Tabs", a list to drag. The bar
  is a `ForEach` over that order, so a move changes no tab's identity and every navigation stack stays.
- **Switching tabs.** The tabs keep their content: the Home and Settings models and Home's run live in one object
  owned by the account's tabs (`AccountTabsModel`), and Home's run restarts only with the home sync, never with the tab
  shown. Leaving Home pauses the per-frame applies and saves the reading position; coming back resumes them. The sync
  and the list are untouched: the post being read stays within 1 pt (UI test), and the tabs keep the same models,
  source and single run and start no sync (unit test). A sync restarted while Home is hidden (settings saved) runs
  Home again from the position saved on leaving.
- **Settings screen.** Since the settings have pages (docs/spec.md, "Settings") this is "Reading and data" on the
  account's page. Per account, over the M2b-5b settings (`SyncSettings`; no schema change). It shows the switch
  "Limit relays", off, and under it, once it is on, the relay budget and the mobile data budget, starting at 20 and 8;
  each stepper offers only what the save takes (the mobile data budget from 1 to the relay budget, the relay budget from
  the mobile data budget to the 60 that are read at most without a limit); the read mode with the R8/R9 note that follows who never publish to the account's own read
  relays are not shown; mobile data mode (automatic, on, off) with what each option saves, and with the number of
  relays it reads from where one counts (R7's "cost of each option"). The bootstrap
  relays are listed with the index relays marked; an entry is checked by the save's own rule (`SyncSettings.problems`):
  one that adds an unusable relay, a relay listed already or one past the limit is refused, stays in the field and the
  reason is shown above the field (the keyboard stays up and covers the rows below it on a short screen) and spoken
  to VoiceOver. The reason repeats the entry in its display form ("Relay names" above), cut to 80 characters, and
  editing the field clears it. "Listed already" is the route rule's sameness (`RouteDiscovery.usableRelay`, "Relay
  names" above): it folds the case of the scheme and the host, trailing slashes, surrounding spaces and a port's leading
  zeros, and a default port written out, and nothing else, so `ws` beside `wss` of one host is another relay. An entry
  taken is stored in that normalised form. A problem of the whole list (none left, only index relays, none outside
  Japan) refuses no entry, since the list may be on its way to a usable one; it keeps Save off, with the reason listed
  under the relays and given as Save's VoiceOver hint. The last relay cannot be removed. "Restore the default relays"
  sets the R10 list. Saving goes through `AccountSession.apply`, whose rule decides what restarts (a changed mobile data
  mode alone does not); Revert drops the draft. A relay is removed by a swipe or with "Edit", as in every list of
  the app (spec, "Letters, colours and sheets").
- **Layout.** SwiftUI forms only, no UIKit. At an accessibility text size the relay field and its add button stack;
  a refusal is one VoiceOver element. The relay editing must work at an accessibility text size on the smallest
  supported screen with the keyboard up: the reason, the field and the rows it changes stay reachable.

### Resolvers (M2b-R)

What a home row shows after its first frame (TL-1 a), fetched while the list is read. Everything but the link card
and a single picture without `imeta dim` stays inside the box the row reserved and changes content, never a height; a
link page and its picture's size change the link card's layout, and a single picture's loaded size its media box's,
each a declared height change of the row ("Content-sized rows").

- **Layering (R1).** `ResolverCore` (pure, also built on Linux) decides: `ResolveScheduler` (what starts when),
  `NIP05Verdicts` (verdicts with their expiry), `OpenGraph` (a page's title and image), and the results.
  `HomePost.resolveJobs` lists a row's jobs (under a content warning only the name line's: the cover hides the text, the
  media and the link card), and `HomeMaterializer.apply` puts results into the posts. The `Resolvers` actor runs the
  jobs: profiles through the sync, NIP-05 documents and pictures through `PublicHTTPSLoader` (see "Loads from untrusted
  URLs"), link pages through `LinkPreviewLoader`. The home source sends it the rows' jobs, the list's motion and mobile
  data mode, and applies what comes back in its next tick, with every other change, as one resolve of the posts it
  reaches (one snapshot per frame, plan 4.5 c): content only, except a change of a link card's or a media box's
  layout, or of what a repost draws under its strip or a quote card draws, which is a declared height change
  ("Content-sized rows").
- **Profiles go to the store.** The jobs ask for the kind 0 of authors with none stored (shown rows, the notes
  reposts draw and quote cards show; a card whose note is not stored shows no author). `Sync.lookUpProfiles` asks in batches of 50
  authors (`ProfileLookups`): one request per relay, kind 0 and a limit of the batch size, on the relays the home plan
  reads each author from that are open now (two at most), else the account's open read relays. It never opens a session
  (the relay budget stays the sync's), and ends after 15 s with its requests cancelled, so a
  one-slot relay busy with a page cannot hold it. What it brings is stored like any kind 0 and reaches the row from the
  store, through the materializer. An author counts as found only when the stored kind 0 is a profile (a JSON object):
  one that is not shows nothing, and is asked for again only after the wait of a failed job.
  **A stored profile is asked for again** by a job of its own (`ResolveJob.freshProfile`), wanted for the people of the
  rows on screen, never of the prefetch, once a relay's last answer about them is a day old, or on mobile data a week
  (`HomeLinkMemory.jobsToAskAgain(for:but:)`; who was never asked about counts as old). It starts only at rest, when no
  job runs and none other can start, 20 authors at a time, and goes out as the same lookup, so its limits are the ones
  above and its traffic counts as theirs. `ProfileLookupResult.answered` says about whom a relay answered at all, found
  or not: only they count as asked, and the others wait like a failed job. That every answer is noted
  (`ResolveResult.profilesAsked`), those of the first lookup, of an opened profile and of the Search tab too, keeps the
  three from asking one after another. Not by the age of the stored kind 0, which says when it was written.
  The Search tab asks the
  same way for the people followed who have none stored, 50 at a time and once per run of the sync, from when a relay of
  the home plan is read.
- **The second question (`IndexLookups`, `Sync+Indexes`).** The relays a person is read from often have no profile of
  them, while an index relay has it. So whoever has no profile stored after the lookup above, whether a relay said so or
  nobody could be asked, waits for a turn there. Index relays were left out before, since heavy fetching gets a client
  blocked. What keeps it light: **at most one question a minute, about at most 50 people, over one connection.** The
  first goes at once when none went out in the last minute. People on the screen come first, the newest call before the
  older ones, then the followed people the Search tab asks for, then the rest.
  - One question asks `directory.yabu.me`, then `purplepag.es` for those it did not bring, then up to two bootstrap
    relays that are open. The order is not discovery's: an index relay may fill its answer with old versions of a few
    people and then say that this is all. So "has none" is noted only when an answer held **fewer events than people
    were asked for**. It holds for a day and in memory. Whom no answer spoke of waits for another turn; after a question
    nobody answered at all, the next one waits five minutes.
  - The connection stays while the next question is known, and 30 s after the last one, by the rule of every idle session
    ("Query layer"). It counts in the socket cap and gives its place to whoever needs one: Home, discovery, a query, the
    outbox or a quoted post. A request that runs there then ends unanswered.
  - **An opened profile does not wait.** When its own query (`QueryPlanner.relays(for:)`) brought no profile, or left the
    person without a relay to read them from, its question goes out at once, for kind 10002 too. It may take others
    along, and starts the minute anew. A relay list that comes has the newest posts asked for again.
  - In Low Data Mode only opened profiles are asked about. With "My relays only" nobody is. What comes is verified and
    stored like every kind 0, and the newest wins.
- **Quote and repost cards (`HomeCardNote`).** A kind 1 note's quote card (the first event its `q` tags quote, else
  its first `nostr:note` or `nevent`, see "Content parser") and a kind 6 repost's target each get a card with the note's
  id, its hints and a state: loading (the placeholder), the note, not found, or failed. The note draws its text, "Deleted
  note" (a deletion by the note's author only, the same rule as a repost's target, now also for quote cards), its
  content-warning cover, or, for a kind that is not drawn, an unsupported note with its kind.
  What is drawn is `PostKinds.drawn`: a note, a picture post (kind 20) and a comment (kind 1111), the same in a quote
  card, as a repost's target, in the line of a reply and in a conversation. `Event.postText` puts the title of a picture
  post before its text, for the row, the mutes and the conditions alike, and its pictures are the boxes `imeta` entries
  without a URL in the text already had. Only a conversation takes the three as rows
  (`HomeMaterializer.takesEveryPost`); every list, plan and coverage goes on naming kinds 1 and 6.
  A quote card draws its stored note as the note, its content warning's cover until a tap reveals it, and every
  other state in its small card ("Quote cards (Content rows 4)"); a repost draws its stored note as a full post under
  its strip, and every other state in its placeholder ("Reposts"). The small card and the placeholder draw one status
  line of a fixed height ("Loading post", "Deleted post", "Unsupported post (kind N)", "Post not found", "Couldn't load
  post") beside a trailing slot of a fixed width reserved in every state for mobile data mode's load button (below), so
  a change between these states changes no height. What they draw is `HomeNoteCardContent`, read from the card's
  state only; `HomeNoteCardTests` checks every state's line and button for both, and the drawn slot. A note the store
  holds fills its cards from the store, also after it ended not found or failed (`HomeMaterializer.notesEnded`). A
  quote card's drawn note brings its author's profile and avatar jobs (no NIP-05 badge) and, unless covered, the
  jobs of its text's emoji and its media; a repost's drawn target brings the jobs its own row would.
  - The store reads give each batch its cards' notes as context (`HomeStoreReads.context`): the notes by id, any kind
    (a quote card shows another kind as unsupported), the deletions naming them and their authors' stored profiles,
    since the store never feeds a stored event again. A profile list takes a note a shown card waits for that is below
    its shown floor (a quoted or reposted note is often older than the post) as context only: it fills the cards and
    never becomes a row below the floor (while an older query runs, see the known limits below).
- **By-id reads (`IdPlanner`, `NoteLookups`, `Sync.lookUpNotes`).** A card whose note is not stored is looked up by id.
  The row wants a `.note(id)` job while its card shows no note (loading, not found or failed; none under a content
  warning's cover, which hides the card), and the scheduler starts it like every job: only from the resolve window at
  rest, in batches of 50 ids, two batches at once (`lookUpNotes`). The jobs are keyed by id, so two rows quoting one
  note share a lookup; the source sends the hints of the window's cards beside the jobs, merged across the rows that
  reference each note in the window's order, and each batch takes its notes' hints. A lookup's end without a note
  comes back as a result (`ResolveResult.notes`) the materializer applies to the waiting cards; a found note reaches
  them from the store.
  The hints (`NoteHints`) come from the referencing event: the relays it names for the note (the `q` tag's relay, the
  `nevent` relays, the repost's `e` tag relay; three at most, compared by UTF-8 bytes), the note's author when it names
  one (the `q` tag's or `nevent`'s author, the repost's `p` tag), and the referencing event itself.
  - Candidates per note, in this order: the named relays (three at most); two of those `event_seen` lists for the
    referencing event (sorted); two of the author's write relays from the stored kind 10002, else kind 3
    (`QueryPlanner.writeRelays`), else the home plan's relays for the author; two of the relays whoever wrote the
    referencing event reads from (their stored kind 10002: what they quote reached them there); the account's read
    relays; the bootstrap relays; last what these limits left out. The limits are there since a note is asked for on
    six relays at most, and `event_seen` alone can name more than that. Every one is untrusted and
    passes `RouteDiscovery.usableRelay` (wss, a public host, no IP literal and no local-use name, 256 bytes), is
    never an index relay (any spelling), never one that cannot serve the account or is degraded, and is asked once.
    `event_seen` is a hint here and nothing more: it orders the candidates and never makes a note found.
  - **Again when the author's relay list came (`NotesAgain`).** The list of an author without a stored one is not waited
    for. When a lookup ends without the note, the author joins those asked about on the index relays (kind 10002, once a
    day for each author, in the question of the minute: see "Names nobody had" above), and when the list comes the note
    is asked for once more, on the relays not asked yet. Its card says "not found" until then, and a found note reaches it
    from the store. In memory, 200 notes at most; not in "own relays" mode nor for a lookup of mobile data mode, which
    asks only connections that are open.
  - The filter is `{ids, kinds}` with `PostKinds.named`: whatever may stand for a post, drawn or not (1, 6, 16, 20, 21,
    22, 1068, 1111, 9802, 30023). A filter always names its kinds (see "Transport"), and here that also protects the
    store: a follow list, a profile or a relay list that somebody quotes would come in by its id and count as that
    person's. `RequestResponses` drops one that a relay sends all the same.
  - Caps: three relays per note per wave, two waves (the second only for the notes the first did not find, on their
    next candidates, after the first ended), 50 ids per filter (one request per relay per wave), at most six relays
    and three new sessions per wave, relays ranked by how many notes they serve, then by first appearance. A note
    whose candidates were cut by a cap moves to the next wave.
  - Own-relays mode: the account's read relays only. Mobile data mode (R7): open sessions only, two relays per note,
    one wave. A card left not found or failed in mobile data mode shows a load button in its reserved slot; the tap
    (`.tapped(.note(id))`) starts the lookup at once, within the wait, in a batch of its own that runs the full plan
    (`lookUpNotes(tapped: true)`), and the note stays allowed the full plan when a later window asks again. A tap while
    a lookup in mobile data mode still asks for the note (the card's own retry, or another timeline's lookup the sync
    shares) waits for it, then asks again with the full plan when it did not find the note: the scheduler keeps the tap
    until the job ends, and the sync asks again after a shared lookup. Leaving mobile data mode ends the notes' waits,
    also of a restricted lookup still running then, so a card that had only the restricted lookup asks with the full
    plan at the next window.
  - Each wave ends at its deadline, 8 s: requests still running are cancelled, so a one-slot relay busy with its live
    stream ends the lookup failed instead of holding it (the stream keeps its slot).
  - Found: the store holds the note when the lookup ends. Not found: every relay asked, in every wave, answered (EOSE)
    without it, and every read of the store for the note worked. Failed: anything else (a relay refused, closed, timed
    out or went away, the deadline came, no relay could be asked, none was a candidate, a relay sent the note but the
    store did not write it, or a read of the store for the note failed): nothing shows that the note does not exist. A
    failed read of the hints' `event_seen` rows or of the authors' relay lists only leaves those relays unasked, so the
    note can still end not found. Both not found and failed are asked again only after the scheduler's wait of a
    failed job (5 minutes, memory only; no negative answer is kept on disk).
  - The request also carries `{kinds: [5], authors, #e}` for the notes whose author the hints name, so a card can show
    the deletion of a note by an author the home sync does not follow.
  - Requests use the sessions queries use (`ensureSessionWithinCap`): the open session, else a new one with the
    discovery role within the socket cap; a lookup takes no socket from another user. The home sync, queries and
    discovery keep priority: when the cap refuses one of them a session, an idle session gives its socket, else one
    lookups alone use (the home sync takes a lookup's before a busy discovery session's or a query's), and the lookups' requests there end unanswered, so their notes fail and are asked again after the
    scheduler's wait. A lookup's waves, the first included, run as work of the shell's input queue, as a query's join
    does, so a new call opens no session in a socket that queued work freed for itself (the home sync's take at the
    cap). A session opened for lookups is idle once no lookup or query uses it; discovery and a re-role leave
    it open while a lookup asks there. They never reach the sync machine and are never paged: no filter shape or
    coverage is recorded, since a read by id proves nothing about a range. Events come through the pool like every request's: an
    event outside the request's filters (another id, even with a valid signature) is dropped before the store, and an
    event is stored only when its id and signature verify. A verified event is the note asked for (the id is its hash),
    so a wrong author in a hint shows the note's real author. A note a running lookup asks for waits for that lookup
    instead of a second request.
  - Known limits: a caller that waits for a running lookup adds no hints to it: the lookup asks where its first caller's
    hints point, and a timeline whose rows name other relays asks them only when its card's job starts again, 5 minutes
    after that end at the earliest. The deletion of a note whose author the referencing event does not name is not
    fetched (it shows once it is stored some other way). A looked-up note, often old and by a stranger, stays while its
    card shows on an open screen, and as long as the post that quotes it (`keptEvents`, "Cleaning up by age").
    A looked-up note by a home author inside the window becomes a row as a late insert (R11, the hold).
    Inside a gap row's stretch it shows above the gap row like a live or backfill post of that stretch, and the gap row
    keeps its place, range and state: a read by id claims no coverage (`HomeGapTests`). A followed author's note that a
    card looked up is a home post like any stored note: while the Home window is not yet closed (a new account, or too
    few stored posts to close it), one older than the oldest accepted post is appended below the last row, and older
    pages between it and the previous oldest row land as late inserts above it (R11), also after the window closed. On a
    profile, a quoted note of the profile's author that arrives while an older query runs, at or below that query's
    upper end, shows as a post instead of only filling the card. Nothing on screen moves in either case. An article
    quoted by its address (`naddr`) is looked up by that ("Quote cards (Content rows 4)"), any other address is not. The
    event a repost carries is looked at when no relay had the note ("Reposts"). Not found and failed are kept per
    timeline's resolvers, in memory: a rebuilt timeline asks again at once.
- **Scheduling (plan 4.5 c, changed 2026-12-26).** Until then nothing started while the list moved, so whoever scrolled
  saw boxes nobody had asked for yet. Now pictures and profiles start while it moves, for the rows the list names
  (`resolveWindow()`); the visible rows' jobs start first, then those ahead, nearest first.
  - At rest: the screen, then two screens above and below it (`resolveAheadScreens`).
  - Under a finger: the screen, then two screens in the direction of the last movement, then two on the other side. That
    side stays wanted, or a finger that wobbles would stop and start the same loads again and again.
  - In a glide: the screen at UIKit's target offset, then the one before it, then the two after it. What comes earlier
    flies past. The speed of a glide falls exponentially, so the last screen takes over a second however hard the list
    was flung, and a slow glide lies in those screens as a whole. A compensation moves the target by as much as the
    offset.
  - A list that SwiftUI draws (Search, "N more pinned") does not say where a glide ends: nothing starts in one.
  - Linked pages, NIP-05 addresses, notes, old profiles and the question to the preview server start only at rest
    (`ResolveJob.waitsForRest`): they change heights or are asked in batches, and a stranger's server learns of them.
  - A single picture of unknown size starts like every other picture. What it brings is a growth like before: declared,
    compensated, and held during a momentum (Hold).
  - A picture that runs for a row no window names any more is stopped as soon as a wanted one finds no free place
    (`ResolveScheduler.makeRoom()`), so rows that flew past do not hold the four places. It did not fail: it starts again
    when it is wanted. One the user tapped is never stopped.

  In-flight jobs finish during a momentum; what else they bring changes content only.
  At most 2 profile batches, 2 note batches, 2 NIP-05 checks, 4 pictures and 2 link pages run at once, and one question
  about pictures to the user's preview server (0010, "Facts ahead"). A new window
  replaces the wanted jobs. A failed job is not started again for 5 minutes, unless the user taps its load button again; a tap that came
  while the job ran is kept, and when the job fails it starts again at once with what the tap allows. A refused one (a
  download too large for its use, bytes that are not a picture, a picture the cache does not hold in mobile data mode
  before a tap, below) would be refused again: it is not started again until mobile data mode changes or the user taps
  it. A job that succeeded is not asked for again while a row of the window still draws its result: the rows ask again when a row that
  draws it comes on screen, or after it left the window (`HomeResolveWindow`). Asking again whenever the memory cache
  evicted a picture never settled when the window's pictures did not fit in it: each load evicted another wanted
  picture, its result changed a row, and the changed row sent the window again. The window reads the cache for the rows
  on screen last, so the pictures a load ahead evicts are theirs last. This replaces the outside note's "visible rows
  only, after scrolling stops" (see "Outside design note"): the prefetch keeps the rows ahead resolved before they scroll
  in.
- **NIP-05 address.** The address line shows the address the newest kind 0 names, with a slot of a fixed width for what
  its server says of it (the lookup of "Loads from untrusted URLs": redirects refused, the host rule, 64 KiB): a mark
  that it points to this author, or one that it does not (the document answered without this key, or not as JSON, or is
  not there: 404 and 410). Capitals make no difference, in the document's names either. Only the rows on screen ask,
  never the prefetch: each question tells a stranger's server that somebody reads this author now. Answers are kept in
  memory for the app's run, and with the link pages in the account's file (`HomeLinkMemory`): seven days when the
  address names the author, one day when it does not, at most 2,000. A timeline starts with the kept ones, so a relaunch
  shows the marks at once; one that is due is asked for again while its row is on screen, and the old mark stays until
  the answer. A network failure, a timeout or any other status records nothing, takes no mark away and is retried after
  5 minutes. A document that is too large, a redirect and a host that is not public record nothing either, since the
  document may well name the author; that list does not ask again.
- **Picture cache (`ImageCache`).** Avatars, custom emoji, media and link preview pictures. Memory: decoded thumbnails
  (each use's box at 3x: avatar 240 px, emoji 160, a single media box 1,320, a cell of a grid of two to four 880
  (the tallest cell, the left of three, is two thirds of the box's width), a link card's picture 1,320, the card's
  width; an avatar fills its square box, so its shorter side covers it, while an emoji, shown whole, a media picture,
  in a box of its own aspect, a cell's picture and a link card's picture fit their longer side into it, since filling
  a cell would make a panorama several times its width, and a link card's picture keeps its aspect for the card to
  learn), least recently used out first past
  48 MB. Disk: the downloaded bytes in `Caches/ResolverImages` (never backed up, and the system may purge it), named by
  the SHA-256 of the URL, up to the size and for the time the user picked ("Storage" in docs/spec.md: 500 MB and 30 days
  at first), trimmed to 80 % of the size by oldest use. No store table and no schema change: pictures
  are not timeline data, and the system may reclaim them like any cache. A picture is ready in memory before its result
  is announced, so a row draws it in the frame it is resolved. Every picture but an avatar and an emoji also announces its
  decoded size first (`ResolveResult.pictureSize`), which the timeline keeps for its life like the pages it read: a link
  card's aspect and a single picture's box without `dim` come from that kept size, never from the cache, so an eviction
  or a reload changes no height.
- **Custom emoji (NIP-30).** A shortcode with an `emoji` tag, in a name or a note, is drawn as one inline image of a
  fixed square (the style's line height), with a placeholder until its picture loads. One glyph of one size in both
  states keeps line breaks the same (the reason inline mentions are images). A shortcode without a tag stays text, and
  so does every shortcode past the first 50 of a text or past its first 20 different ones: a row draws its text as one
  paragraph of runs, an author can repeat a shortcode thousands of times, and each different one is a download. The runs are joined as a balanced tree, since joining them one after the
  other nests the text once per run and SwiftUI resolves the nesting recursively (a note of 1,200 emoji overflowed
  the main thread's stack).
- **Link previews.** The first link of a note gets a card, and on its own page each of the first ten ("A post's
  detail"). With a preview server the user set, that reads the page (decision 0010). Else, and where the server could
  not, the page is read through the public loader: HTTPS and a public host, redirects checked, `text/html` only, its first 1 MiB (YouTube names its preview after some
  830 KiB), 5 s.
  `PageText` makes UTF-8 of it first. The encoding is told by a byte order mark, by bytes that are UTF-8, by the header,
  by a tag of the head, and else by a guess among Shift_JIS, EUC-JP and ISO-2022-JP. A name counts only when at most a
  tenth of what is not ASCII is wrong in it, and the Western one never before the guess: old servers say it of every
  page. The choice is pure, the tables are Foundation's; EUC-JP and ISO-2022-JP are renumbered to Windows' Shift_JIS,
  since Foundation's EUC-JP reads ① and ㈱ as other signs. The kept pages say which reader wrote them, and a garbled one
  of the reader before is dropped once.
  `OpenGraph` scans the bytes of the head, with no JavaScript and no web view, for `og:title` (else `<title>`),
  `og:description` (else the `description` meta tag) and `og:image` (an absolute HTTPS URL, or one relative to the
  page) with the `og:image:width` and `og:image:height` the page states for that image; the title and the description
  are cut at 300 characters. An article's date (`article:published_time` and its kin) is kept in seconds when it is ISO
  8601 and of this age of the web (`PageDate`); it makes no card by itself and changes no card's height. The stated size
  is untrusted: it is kept only when both sides are plain digits (at most six) from 1 to 100,000, else left out, and it
  is dropped with the image. A tag, title, script or style that does not end runs to the end of the bytes and ends the
  scan, so a page is scanned once: the parse is synchronous, and neither the deadline nor a cancellation would stop a
  scan that went over the rest of the page again for each such tag. The card has three forms (`HomeLinkCardLayout`):
  until its page is read, and when the page cannot be read or names nothing the card can show (no title, no description
  and no picture the public loader takes), the
  host and the URL, with the slot of mobile data mode's load button; with a title or a description but no picture the
  public loader takes, the host, the title and the description (two lines each at most); with one, the picture on top at
  the card's width, cropped into a box of its aspect, then the same text. The aspect is the size the page states, else
  1.91:1 until the picture has loaded, then the decoded picture's own, rounded to hundredths and clamped to 1.14:1
  through 3:1. Each change of form or aspect is a declared height change of the row; a picture's size, once learned,
  sizes every card that shows that picture without a stated size, and a card's picture that is ready but whose size the
  card does not know yet is asked for again (from memory) until it does. Read pages are kept in memory for 1 hour (500
  at most); a failure that may pass (network, timeout, 5xx, 429) is not kept. A timeline keeps the pages it applied for
  its life, like the verdicts; an image URL longer than 2,048 bytes is left out, so what it keeps per page stays small.
  The account's session keeps in memory up to 1,000 pages and the sizes of 2,000 pictures any of its lists learned,
  with the blurhash where one was said (link cards' and media pictures'; none for a URL over 2,048 bytes), and when a
  relay last answered about the profiles of 2,000 people, dropping the first learned past that
  (`HomeLinkMemory`), and every list it builds later (a Home rebuilt, a profile) starts from them, so a card or a media
  box whose page or picture size is known there is measured at that size the first time and does not grow to it.
  **They outlast a relaunch** (`KeptLinks`): one JSON file for each account in `Caches/Links`, never backed up, which
  the system may purge and which goes with the account. No store table: like the pictures they come from outside Nostr
  and can be lost. The file is written off the main actor, ten seconds after something was learned and when the app
  leaves the screen. A list is built once the file is read, so its first measure has it: 7 ms off the main actor for a
  full one (0.9 MB, on a Mac, optimised). A file that cannot be read, or of another version, is an empty one; its sizes
  are checked like those a page states, and a page with more than 8 KB of text is left out.
  A page read more than a day ago is read again when its card is on screen, but not where link pages wait for a tap
  (mobile data mode without a preview server), where a card that shows its page has no button: the tap that let a page
  be read there counts for that one read. The answer goes
  to the account's memory, for the lists built later: in a list the first page and the first size of a picture count
  for its life (`HomeResolved`), so a card that shows does not change and no row grows twice.
- **Media boxes.** A post's media come from its text's media URLs and its `imeta` entries. `imeta dim` and `alt` are
  untrusted: a size is kept only when both sides are numbers from 1 to 100,000, else the item has none (zero, negative,
  huge and non-numeric sides never trap), and `alt` is cut to 6,000 bytes. A single picture whose event states no size
  starts in the cap box and takes its picture's size when the user's preview server says it ahead, else when the
  picture has loaded (`HomeResolved.mediaSize`, from what the resolvers announce, the first word counts): the box's
  aspect, rounded to hundredths and clamped like a `dim`, is part of the row's
  layout, so the change is declared and held like a link card's, and a size of the same aspect after rounding declares
  nothing. Its job is asked again (from memory) while the picture is ready but its size unknown, so a list that started
  after another loaded it still learns, and a post accepted later (a late insert, a gap load) is measured at a size
  already learned. Only the user's own preview server is asked for sizes (0010, "Facts ahead"). Without one no fetch is
  made only to learn a size: in mobile data mode a box learns from the cache or after the
  tap that loads its picture, and a picture that fails or is refused keeps the cap box. A video never learns (no
  picture of it loads), a grid's frame is known from its event, and media under a content warning stay under its cover.
- **Blurhash.** A box whose picture is not there draws the `imeta blurhash` of its item instead of grey: a single
  picture, a tile, a video, a quote card's note, and under mobile data mode's load button. Where the post has none, a
  picture's box draws the one the user's preview server knows, and so does a link card's picture (`HomePictureFacts`).
  It is drawn inside the box
  the layout gives and is no part of the layout, so no height depends on it; under a content warning's cover there is no
  box to draw it. The text is untrusted: digits of base 83, as many as its first one says and 166 at most, else there is
  none (`Blurhash`, in `ResolverCore`, written from the algorithm's description: a dependency for some hundred lines is
  not worth it). It is decoded to 32 by 32 pixels, once, where it is drawn (0.04 ms on a Mac, optimised; elsewhere it
  would show a frame of grey first), stretched to the picture's shape and cropped like the picture, or to the box when
  the shape is not known. The last 200 are kept in memory (`HomeMediaBlur`).
- **Media viewer.** A media box's pictures and videos open full screen through a plain `Button` on each tile (in mobile
  data mode, while the pictures wait, a tap on one loads them instead). How a picture is enlarged and a video played is
  in decision 0009. The viewer is an overlay above the tabs (`MediaViewerOverlay`), not a full-screen cover: a cover
  can take the tabs out of the window, which ends Home's appearance and stops its source, while the overlay leaves the
  list mounted, its frames and rules running, and sends nothing to the source, so opening and closing apply no batch
  and move no anchor. It shows the tapped picture fit to the screen (the `.media` picture, loaded through the picture
  cache and so `PublicHTTPSLoader`, outside the list's resolvers; the tap allows that download in mobile data mode),
  then the same picture decoded larger over it, 4,096 pixels on its longer side at most, unless the thumbnail is the
  whole of it (`ImageCache.full`). Both are drawn in the shape the file states, so nothing moves. The larger one is
  made from the downloaded file on the disk and never asks the network: without the file the thumbnail stays. One is
  decoded at a time (some 64 MB each at most), one that waits when the viewer has paged on is skipped, and none is kept
  in the memory of the thumbnails. The viewer pages with the finger and shows its `alt` text and
  its buttons after a tap (decision 0009). It holds only the shown picture itself, and the thumbnails of the two beside it:
  paging drops it, a load that ends after its picture was paged away is dropped, and the picture cache keeps the others
  within its budget.
- **Mobile data mode (R7).** With a preview server the user set, pictures and link previews come by it (decision 0010).
  Without one no picture downloads on its own, and no link page is read: avatars, custom emoji, media and
  link preview pictures come from the cache only (owner decisions 2026-12-12). What memory or the disk holds always
  shows; nothing else is downloaded until the user taps its box. A miss keeps the placeholder in its reserved box: a
  button inside the avatar's circle loads the avatar, the name's emoji and the post text's emoji (a tap on the text opens
  the post), and the media box's load button loads its pictures, each an overlay that changes no size (the
  media button may show for a moment on a row whose picture is on disk, until the cache read ends). A link card's page
  is read only from the network, so it waits for a tap on the card's button, which loads its picture too once the page
  names one. A video or a URL the public loader refuses gets no button. The picture jobs still start in mobile data
  mode, so the cache can serve them: a job that may not download (`ResolveScheduler.mayDownload`) reads memory and the
  disk only (`ImageCache.loadOutcome(_:_:mayDownload:)`). A miss ends in the job's own task, so thousands of misses
  never nest one start inside another, and the scheduler judges it when it arrives (`ResolveScheduler.Input.cacheMiss`),
  not by the state the job started in: if the mode turned to Wi-Fi or the user tapped the picture while the cache was
  read, the job starts again and downloads; else it is refused and not asked again until the mode changes (the timeline
  then sends its window again) or the user taps it. In every mode a row has one avatar and at most 20 different emoji in
  its name and 20 in its text (it keeps only those, whatever the event tagged), and a download is refused past 4 MiB for
  an avatar and past 256 KiB for an emoji, drawn the size of a glyph (8 MiB for a media or preview picture).
- **TL-1 proof.** A layout test per resolver (`HomeResolverLayoutTests`: profile, NIP-05, avatar, emoji, media, preview,
  mobile data and all together; for a quote's small card and a repost's placeholder every state: not found, failed,
  deleted, an unsupported kind, and not found or failed with mobile data mode's load button; for a quote card its note
  stored, a covered note, a picture without `dim` in it, emoji in its text and a repost of a quote
  (`HomeQuoteCardLayoutTests` for its parts); for a repost its target stored, deleted after it showed, and its strip at every name length
  with the repost's time (`HomeRepostLayoutTests`); for a link card a page with a picture and its size, without a picture, naming nothing, and a picture's
  size learned; for media a single picture's size learned, with and without `dim`, a tall picture, five pictures, a
  landscape pair and mobile data mode's load button tapped) measures rows before and after its results, at 320, 375
  and 402 pt and at two Dynamic Type sizes, with tall, wide, tiny and missing pictures, and requires the same height,
  or, for a link page, a picture's size that changes the card's layout, a single picture's size learned without
  `dim` and a repost's target stored or deleted, that the timeline declares the change; a box never takes its size from the picture cache
  (`aMediaBoxNeverTakesItsSizeFromTheCache`). `HomeMediaViewTests` measure the real media view at the same widths and
  sizes, twice each: a single picture's box at its aspect up to the cap, a video's, every grid form in both
  orientations, and the same frame with and without the ALT badge and the "+N" tile, its picture loaded or
  not. The real-data workload runs
  scripted resolvers (the real scheduler, seeded delays and failures, profiles through the world's store, mobile data
  mode for a third of the run with its cache misses) through the real container. In mobile data mode it taps each kind
  of load button once: a media or preview box's, an avatar's, and an avatar's on a row whose text draws emoji not
  loaded (the avatar's button loads the text's emoji), and what they load applies through the hold like
  every result. Which rows show, and so which jobs run, follows the OS's text layout, so chance alone does
  not decide the exercises: the run's first picture always fails, its first NIP-05 check always succeeds, and with the
  mode on from the launch the list scrolls to each kind of button not tapped by then (the world's notes draw no emoji,
  so for the text's emoji the workload posts one note that does). Every other quote of the world's history quotes a
  stranger's note no relay holds (`HomeWorldPlan.lookedUp`), and so does every other repost: the scripted note lookups
  store some, end some not found and fail some (the run's first stored, its second not found, its third failed, the
  rest seeded), and end any other note not stored not found; a repost's target they store grows its row, and a
  quote's note its card. The quoted ones are, in turn, under a content warning, with a single picture without `dim`,
  and longer than six lines. Since the lookups end most of them not found or failed, once per seed a home author posts
  a note under a content warning and another a quote of it, and the workload scrolls to the quote and taps its reveal
  at rest. Its scripted link pages name a picture with or without its size, only a title and a
  description, or nothing, so link cards grow; its history's single pictures without `dim` load tall, wide, tiny and
  ordinary pictures, so media boxes grow, and its grids and pictures with `dim` do not. A media box grows only when
  its frame's height changes: a picture at most the cap's aspect keeps the cap height and changes only its box's
  width, declared but no growth. Across its seeds it requires rows that grew, media boxes, reposts and quote cards
  among them (a repost's target and a quote's note only a lookup stores included), some above the post being read and
  some held through a fling and released in the batch that ended it, a link card's, a media box's, a repost's and a
  quote card's, and a reveal (the profile workload requires media growth too). Jobs
  end within a second, and all but pictures and profiles start only at rest, so chance would rarely land a result in a
  fling: until a link card's growth was held, the run's next page to end waits and ends in the next fling's coast (a slow page), until a media
  box's was, so does the next single picture whose size changes a shown box's height, and until a repost's and a
  quote card's were, so does the next note lookup that would store a shown repost's target or a shown quote's note. Its frame checks catch a result that changes a
  height undeclared (the `pictureGrowsRow`, `notFoundCardShrinks`, `linkGrowthUndeclared`, `mediaGrowthUndeclared`,
  `repostGrowthUndeclared`, `quoteGrowthUndeclared` and `quoteRevealUndeclared` mutants), a declared growth applied
  during momentum (`linkGrowthIgnoresHold`, `mediaGrowthIgnoresHold`, `repostGrowthIgnoresHold`,
  `quoteGrowthIgnoresHold`), growth the container applies without compensation (`growthUncompensated`, which moves the
  post being read, run once more with pages that name nothing, so only media boxes and the cards grow, and once more
  with pictures that name no size either, so only reposts and quote cards grow) and a
  start while the list moves of what waits for rest (`resolvesWhileMoving`), a note lookup among them.
- **The replay answers link pages, picture sizes and the cards' lookups.** The home replay reaches no network, store or
  keychain. Its rows show stored profiles and placeholders, which is what its trace judges, and one scripted resolver
  answers its link pages, its media pictures'
  sizes and its reposts' and quotes' note lookups (`HomeReplayPreviews`), so the gate's real-data mode grows real rows through the
  declared path. The notes a lookup answers are the world plan's `lookedUp` notes, carried in the trace (`lookedUp`)
  and checked by `HomeReplayFeed.open` with the rest before any phase: at most 1,024, each a kind 1 whose id appears
  nowhere else in the trace and whose signature verifies. A lookup stores each once, as the trace's batches are
  stored, so a repost draws its target and a quote card its note; a note the trace does not carry is not answered,
  and its card keeps its placeholder. About one history
  note in four links a page, one in five shows a single picture without `dim`, and some a grid. Each job asked for at
  rest is answered once, after 0.3 to 3 s of virtual time picked by its URL. A page: half name a picture with its size (no
  picture loads), three in eight a title and a description, the rest nothing (the plain card stays, as after a failed
  page). A media picture: its size only, never a picture (the replay has no cache), three in four landscape (a lower
  box), the rest portrait; only a single picture without `dim` takes it. The replay asks only at rest, so such an answer
  rarely lands in a fling: the first page asked before the fling that grows its card, the first size that changes
  a shown box's height, the first note that draws a shown repost's target and the first that draws a shown quote
  card's note are parked and answered in the fling's coast, so the momentum holds those growths and releases them at
  its end. Once per seed, while the reader rests, the replay taps the reveal of a covered quote card when one shows. Every
  seed requires that link cards, media boxes and reposts grew rows ("link cards grew their rows, declared", "media
  boxes grew their rows, declared", "repost targets grew their rows, declared") and that a growth was held through the fling ("a growth (link, media, repost or quote) held
  during a fling and released at its end"); the workload log gives in each batch the media frame's height
  before and after for every declared row whose media layout changed (`mediaFrames`) and names those whose height
  changed (`mediaGrown`: a change of a box's width alone is no growth), and the strict checker fails a replay that
  counts more grown rows than its workload log declares, media frames its batch does not declare, a `mediaGrown` that
  is not exactly the frames whose height changed, held growths, media ones included, its hold evidence and log do not
  show, and a run in which no media box's growth was held through a fling. Each batch names the reposts whose drawn
  target it changed (`repostGrown`) and the posts whose link card changed its layout (`linkGrown`: the card's form or
  its picture's aspect, read from the card the row showed and the one it shows now). A growth of each kind is proven
  by its own list, never by what the declared changes leave over once the others are counted: a release measures a
  row whose layout came back (a held repost's target deleted before the release) and a box can change only its width,
  both declared and neither a growth. The replay names growths only in the batches its trace applied, never in a
  first page's, and counts exactly those; the checker fails a name its batch does not declare, a seed whose media,
  repost, link or quote growths differ from what its log names, more media and repost growths together than growths,
  held repost or link growths its hold evidence and log do not show, a seed with no link growth in its log, a batch
  logged before the trace replays that names a growth or a reveal, and a run in which no repost's growth was held
  through a fling. Each batch names the quote cards whose own card's drawn note it changed (`quoteGrown`, read from
  the card the row showed and the one it shows now, like a link card's) and those a tap revealed (`quoteRevealed`,
  a declared change of no growth class: the replay names a revealed row in none of its batch's growth lists, even when
  a link page, a picture's size or a note resolved for it on the reveal's tick), and the checker fails the same faults for quote growths and reveals (a
  seed's reveals that differ from its log, more or fewer), held quote growths included, and a reveal its batch also
  names in a growth list, link included: a reveal never stands in for a class's evidence. A repost row has no media boxes, no link card and no quote card of its own (its target's are in its
  repost layout, so its target's quote card's change is a repost growth), so the checker fails a batch that names one
  row both a repost growth and a media, link or quote growth, which the totals alone accept when another growth makes
  them fit; a post's link card, its media box and its quote card may change in one batch, each a growth of its kind. Quote growths,
  held ones and reveals are checked in each seed, but no seed or run is required to have one: a quote card grows only
  when it shows at rest waiting for its note, its note is parked only when that card asked for it before the fling,
  and a reveal needs a covered quote card on screen at rest, all up to what the screen shows, so a requirement on them
  would depend on timing and text layout (on five seeds, two grew no quote card). The deterministic home workload
  requires them across its seeds instead: quote cards that grew, above the post being read and held through a fling,
  and a reveal in every seed, from its exercise that posts a quote of a covered note and taps it. A growth held through the fling is a `layout` item of the hold evidence: its height is not known up front, so it
  announces no points, and `check_hold.py` requires the release's batch to measure its row, or to remove it (the post
  was deleted while its growth was held).
  `gate-local` has no mobile data
  phase: its synthetic rows have no load buttons, and in the replay mobile data mode would show only the media boxes'
  and link cards' buttons, never an avatar's, because the world's profiles name no picture and its notes draw no
  custom emoji. That would need new trace content (or resolvers) in the replay, which changes what every seed's
  trace judges. Whether the load buttons, overlays like the media box's, hold back the list's pan is checked by
  hand on a device, with smoothness.

### Reposts (Content rows 3)

- **The strip.** A repost (kind 6) is a row with a strip, then what it reposts. The strip is one line of a fixed height
  from the first frame (20 pt at the default Dynamic Type size, scaled with it): the repost icon in the avatar's
  column, the reposter's small avatar (16 pt) and name (its custom emoji as fixed glyphs), "reposted", and at its end
  the time of the repost, the repost event's `created_at`, untrusted like every row's time (owner, 2026-12-17). The
  reposted note's own time stays on its name line. The strip's time is the name line's view, with its format and
  update rule; the name truncates before it, so a longer name, a stored profile, a loaded picture or a longer time text
  changes what the strip draws, never its height. The whole strip is one button that opens the reposter's profile, or
  in mobile data mode, while the reposter's avatar or name emoji wait, loads them.
- **The target as a full post.** 6 pt below the strip the stored target, a kind 1 not deleted, is drawn as its own row
  would draw it (`HomePostBlock`, shared with the note row): its author's avatar, its name line with its own time, its
  text, media, link card and quote card, under the same rules, and its resolvers' jobs are those its row would ask for
  (`HomePost.Body.repost`). The target is only the stored event the `e` tag names (the store verified its id and
  signature), never what the repost's content holds as such.
- **The post in the repost's content (since 2027-01-02).** NIP-18 wants the reposted event in there, and often it is the
  only copy left. It is a candidate like an event from a relay and reaches the row by way of the store alone
  (`Sync.takeEmbedded`): when the lookup by id of a note ended without it, the stored reposts that referenced it are
  decoded. Taken is an event of the id the `e` tag names, by the author the tags name, with a valid id and signature, of
  a kind a lookup reads, not addressable (the version carried may be an old one), without the NIP-70 tag, that no stored
  deletion covers; the store refuses one that has ended. The row fills in as it does for any note that arrives late, a
  declared change of its height.
  - **Only after a relay answered** (`NoteLookupResult`, `Lookup.answered`): the request for the note asks for its
    author's deletion too, so without an answer nobody could say that the post still stands, and it stays "Couldn't
    load post". A relay that has neither the note nor its deletion cannot tell a deleted post from a lost one; nor can a
    timeline that gets the post from a relay which ignored the deletion.
  - It was not taken with the repost at once: most targets are on a relay, which also brings the deletion, and every
    repost of Home would cost a second signature check.
- **The placeholder.** Until the target is stored, and in every state that draws no note, the row draws one
  placeholder of a fixed height under the strip: a grey avatar, a name line and one status line ("Loading post",
  "Post not found", "Couldn't load post", "Deleted post", "Unsupported post (kind N)") beside the slot of mobile data
  mode's load button, reserved in every state. The name line shows the stored note's author, else the short key of the
  author the repost's `p` tag names (an untrusted tag never names a profile), else "Reposted post". A change between
  these states changes no height. Home shows kinds 1 and 6 only, so a kind 16 (generic repost) is no row; a quoted one
  opens the page of what it reposts.
- **Height.** What a repost draws under its strip is its layout (`HomeRowLayout.repost`: the placeholder, or the
  target at its own layout). A target stored after the repost showed, a drawn target's link card or picture that
  changes its layout, and a drawn target's deletion are declared height changes of the repost's row
  ("Content-sized rows"): measured and compensated in the batch that applies them, held during momentum, applied at
  once during a drag; a repost deleted while its growth is held is measured, or removed, in the release batch. A
  target deleted while its arrival is held leaves the row's loading placeholder in place until the momentum ends, and
  the release batch draws "Deleted post" and measures the row, though the placeholder's height did not change (the
  `heldGrowthShowsLaterResolve` mutant lets the deletion through during the momentum). A
  target stored with the repost, or read from the store with it, is in the row's first measure. Two rows that show one
  target (two reposts, or a repost and the note's own row) are not merged: each is its own row and declares its own
  change, in one batch.
- **Tests.** `HomeRepostLayoutTests` measure the real row at 320, 375 and 402 pt and two Dynamic Type sizes: the strip
  has one height for every reposter name and profile and every repost time (old, recent, the epoch, negative and the
  extremes of `Int64`), the placeholder one height in every state, and a drawn note is its own row under the strip.
  `HomeRepostSourceTests` check the declared changes (a target stored later, its link card and picture, its deletion
  after it showed, two in one batch, held through a momentum and released at its end, at once during a drag, a repost
  deleted while held, a restored repost). The simulation (`RepostGrowthTests`) reads a repost at the end of a closed
  home window and of a profile list and deletes its target: a post stays on screen, compensated; and a target taller
  than the screen arrives on the repost being read, at rest, during a drag and in a coast: its top stays. The home
  workload and the replay grow reposts' rows (see "Resolvers", "TL-1 proof").
- **The synthetic rows keep their card.** The spike's synthetic timeline, which the probe and the synthetic mode of
  `gate-local` use, keeps its fixed repost card; only the home rows on real data, and the profile lists built on them,
  draw the strip and the target.

### Quote cards (Content rows 4)

- **The card.** A note's quote card (see "Quote and repost cards") is a bordered card at the column's width, sized to
  the note it draws (owner, 2026-12-17). Until the note is stored, and in every state that draws no note (not found,
  failed, deleted, an unsupported kind), it is the small card: one status line of a fixed height beside the slot of
  mobile data mode's load button. The stored note draws its author line, one line of a fixed height: a mini avatar
  (16 pt), the name (its custom emoji as fixed glyphs, else the short key), `@handle` and the note's time, which never
  truncates; the handle truncates first, then the name. `HomeProfile.handle` is the kind 0's `name` when it also has a
  `display_name`, cut like a display name and never taken from a tag (none when the two are the same). Under it the
  note's text up to six lines in the subheadline font, then an ellipsis, measured once like a row's text; its media
  at the card's width under a post's rules (one to three pictures in their layouts, four or more as the 2x2 grid with
  "+N" past four), a single picture without `dim` learning its size as a post's does; and a line of a fixed height
  when the note itself quotes, never looked up (a quote of a quote stays one line). Under the quoted note's content
  warning the card draws the author line and one fixed line with the warning and "Show", and neither its text nor
  its media.
- **Place.** The parser divides the text at the quote (`NoteContent.displayBlocks`): words, the card, words. What ends
  the text without a word in it (spaces, punctuation) joins the words before, and then, as for a quote only a tag names,
  no block is the quote: the card stands last, below the media and the link card. `HomePost.blocks` are those of the
  row, and `HomePost.runs` the same words as one text, for everything that reads a post as one: VoiceOver, translation,
  copying, the lines of notifications and messages, the mutes. In a list the words fold at ten lines, both texts
  together (`HomeFoldAroundLayout`): the second is offered the height the first leaves of ten lines, so each line is
  measured where it is drawn, and the fold never depends on the card.
- **Taps.** Plain buttons, siblings, none nested. The author line opens the author's profile, or in mobile data mode,
  while the author's pictures or the text's emoji wait, loads them. The text and the quote line open the note
  (`TimelineRowActions.openNote`), and so does an empty place of the card. A picture opens the viewer. "Show" reveals the note in this row of this list, one way: a new list starts covered.
- **Height.** What a quote card draws is its layout (`HomeRowLayout.quote`: small, covered, or the note with its
  media's layout). A note stored after the quote showed, its single picture's learned size, its deletion after it
  showed and a reveal are declared height changes of the quote's row ("Content-sized rows"): measured and compensated
  in the batch that applies them, held during momentum (a reveal whose tick comes after a momentum began waits for its
  end like any growth), applied at once during a drag; a quote deleted while its growth is held is measured, or
  removed, in the release batch. A quoted note deleted while its arrival is held leaves the small card in place until
  the momentum ends, and the release batch draws the deleted note's line and measures the row, though the small card's
  height did not change (the `heldGrowthShowsLaterResolve` mutant lets the deletion through during the momentum), as
  for a repost's target. A note stored with the quote, or read from the store with it, is in the row's first
  measure. A repost's target that quotes draws the same card, and its changes are the repost row's. The note's author
  profile, its avatar, its emoji and a loaded picture change what the card draws, never its size. Mute evaluation of
  the quoted note comes with the mute engine (plan 4.5 a: "muted quote" at the card's size).
- **A card among the words waits while they are read.** Its height moves the post's own words, and the container keeps
  the row's top. So a change of it whose row shows with its top above the ruler is a late change
  (`HomeLateChange.quote`, R11): the row draws the card it has, with everything else that resolves, until it is off the
  screen or whatever waits was asked for. It is not in "N waiting", which counts posts. The container has no rule for
  it. A post's page has no late changes: there a row above or below the opened post keeps its card
  (`PostThreadRows.asDrawn`) by the same condition, and the opened post has its cards in rows of their own ("A post's
  detail").
  "Show" and a mute change the card at once. When the momentum that held a growth ends, the row's place decides like
  that too.
- **Tests.** `HomeQuoteCardTests` (the model, its layout key in every state, every rule reaching the quoted note in a
  row and in a repost's target, the jobs, the handle) and `HomeQuoteSourceTests` (the note stored later, not found and
  failed, the picture's size, the deletion, held through a momentum and released at its end, at once during a drag, the
  reveal and a reveal whose tick follows a momentum's start, a quote in a reposted note, a quote deleted while held, a
  restored quote, the nested quote never looked up) and `HomeQuoteHoldTests` (a held note deleted before the release,
  in the momentum and on the release tick). `HomeQuoteCardLayoutTests` measure the real card at 320, 375 and
  402 pt and two Dynamic Type sizes: the small card one height in every state, the cover and the author line one
  height, the text growing to six lines and no further, the media and the nested line adding their fixed parts, and
  the note's arrival and deletion changing the height. The simulation (`QuoteGrowthTests`) reads a quote at the end of
  a closed home window and of a profile list and deletes its note: a post stays on screen, compensated; and a note
  arrives on, and a reveal changes, the tallest row being read, at rest, during a drag and in a coast: its top stays.
  The home workload grows, holds and reveals quote cards, with the `quoteGrowthUndeclared`, `quoteGrowthIgnoresHold`
  and `quoteRevealUndeclared` mutants; the replay grows quote cards when they show waiting for their note and taps a
  reveal when a covered card shows, and checks those it meets (see "Resolvers", "TL-1 proof"). The reveal is proven by
  the source tests, the container simulation and the workload, not by the replay.
  A quote among the words has its own: `QuotePlaceTests` (where the card stands), `HomeTextAroundQuoteTests` (ten lines
  for both texts), `HomeQuotePlaceTests` and `HomeQuotePlaceSimulationTests` (a note that comes above the top edge moves
  no word on the screen, and one that comes below it grows the card at once).
- **Articles.** What a card names is a `PostName`: an event id, or the address of an article (kind 30023). It is one
  type from the parser to the lookup, the store and the row, so an article takes the way of a quoted note. The store
  keeps one version for each address, and a list draws one too (`HomeArticleVersions`): whatever names an article, by its
  address, by the id of a version or in a repost, shows the newest one read. The row's layout holds that version
  (`HomeRowLayout.article`), so a newer one that arrives is a declared height change like a late note. A lookup by
  address asks for the kind, the author and the `d` tag, on the relays a lookup by id would ask. Whatever comes counts
  for the address its own signature covers, so an event of another author or with another `d` fills no card. An id that
  a relay answers with an old version of an article counts as found, and the page learns from it which article the id
  names (`PostThreadFeed.learn`), in memory only. A page remembers every version it read too, as the store drops it for
  the next one: the old version keeps its place in the conversation, where its answers name it, and the newest shows
  there (`PostThreadRead.articles`). What lasts longer than a page names an article by its address
  (`Event.lastingName`): a hidden post does.
- **The synthetic rows keep their card.** The spike's synthetic timeline keeps its fixed quote card
  (`TimelineLayoutPolicy.quoteCardHeight`).

### Content parser (M2b-P)

A note's content is split once into ordered parts, and the row, the later display rules, the composer and the
timeline predicates of decision 0005 all read that one parse, so what is shown, what is filtered and what is posted
never disagree (owner decision 2026-12-12).

- **Layering (R1, R2).** `ContentParser` is a pure target (NostrKit only, no Foundation; built and tested on Linux):
  `NoteContent` parses, `DraftTags` builds a draft's tags. `HomeText` (the row's text, divided at the quote, media
  boxes, link card and quote) and `HomeEmojiText.runs` (a text's emoji runs, also the name's) read `NoteContent`.
  Nothing renders differently from it in M2b-P: mentions, hashtags and links stay plain text in the row (see "Recorded
  for later milestones").
- **Input and output.** The content and what the event says that classifying needs (`ContentContext`: the `imeta`
  entries, the `emoji` tags as a shortcode map, the `q` tags). The output is the parts in order (text, web URL,
  `nostr:` reference, hashtag, custom emoji) with their ranges into the original text, the media of `imeta` entries
  whose URL the text does not hold, the quote card's note, and whether the whole text was looked at. The parts cover
  the text exactly, in order, without overlap.
  - **Range unit.** `Range<String.Index>` into the parsed text, always on character boundaries (the scanner walks
    characters, so no part splits a character such as `e` and a combining accent or `\r\n`).
  - **Roles.** A web URL is an image, a video or a link, with its `imeta` entry; a media URL seen before is marked as a
    repeat (no second box); the first link that is not media is marked as the link card. The reference that became the
    quote card is marked. An opened post marks more of both (`ContentLimits.cards`). So the display rules of the next
    step need no second parse, and a display string is derived from the parts alone (`displayText`, the row's text).
  - **Derived attributes (decision 0005, section 5).** `hasMedia` (a media box), `hasLink` (a link card) and `quote`
    (a quote card) are exactly what the row shows. A repost's come from its stored target's content, never from the
    kind 6 content.
- **Web URLs.**
  - Start: `http://` or `https://`, the scheme in any case (RFC 3986), not right after an ASCII letter, a digit, `+`,
    `-` or `.` (so `xhttps://` and `git+https://` are not web URLs). Any other character may come before it, Japanese
    text and brackets included. A full-width `ｈｔｔｐｓ` is no scheme.
  - Body: ASCII URL characters only (RFC 3986 unreserved and reserved, and `%`). The URL ends at the first other
    character: a space of any kind (a full-width space and a tab included), a line break (`\r\n` included), a quote,
    `<`, `>`, and any character that is not ASCII, so Japanese text written right after a URL is not part of it.
  - An address written with characters a URL cannot hold stays text, so no link card or box points at a cut address
    the author did not write. Three cuts count:
    - a run that ends right after a `/` at a letter, mark or digit that is not ASCII (`https://example.com/写真.jpg`,
      `https://example.com/wiki/日本`), or at `|`, `\`, `^`, a backtick, `{` or `}`. So a link that ends in `/` and is
      followed directly by Japanese text (`https://example.com/を見て`, `https://example.com/blog/post/です`) gets no
      link card; with a space after the link it keeps one;
    - a host cut by a letter or mark of the Latin, Greek or Cyrillic blocks (`https://müller.example/a.jpg`, also with
      `ü` written as `u` and a combining mark), the author having written one host;
    - a picture or video name cut by a letter, mark or digit that is not ASCII: the run has no picture or video
      extension, but read on through the letters, marks and digits of any script and the URL characters but `:` that
      follow, less what a URL leaves out at its end, it has one (`https://media.example.com/IMG_写真.jpg`,
      `.../2024年.jpg`, `.../my-photo-é.jpg`, `.../a_(写真).jpg`). All of it stays text.

    Without an `imeta` entry such a picture gets no box; most clients write these paths percent-encoded, and the media
    they upload is listed in `imeta` (below). Elsewhere the cut stays, since Japanese text right after a link is far
    more common: `https://example.comを見て` links the host, `https://example.com/page見て` the page,
    `https://example.com/item/123を見て` the item, and `https://media.example.com/a.jpgと写真.jpg` shows the box of
    `a.jpg`. Known limits, where a card or a box still points at the ASCII start of a cut address: a raw-Unicode path
    that names no picture (`https://example.com/search?q=日本` links `...?q=`, `https://example.com/2024年/page` links
    `.../2024`); a picture name cut by a character that is no letter, mark or digit (`.../IMG・写真.jpg` links
    `.../IMG`); a cut picture name with text written right after its extension, which the read-on takes as part of
    the extension (`.../IMG_写真.jpgです` links `.../IMG_`, `.../2024年.jpgを見て` links `.../2024`); a picture
    address with a raw-Unicode query or fragment, which gets the box of its cut start and leaves the rest in the text
    (`.../img.jpg?name=写真` shows the box of `.../img.jpg?name=` and the text `写真`; likewise `?w=1&t=日本` and
    `#見出し`; servers mostly ignore the query, so the picture usually still loads, but a signed or parameterised one
    may not); and a host cut by a letter of another script (`https://example写真.com/page` links `https://example`).
  - After the scheme, the authority must start with an ASCII letter, a digit or `[`; `https://` alone is no URL, and
    without an `imeta` entry neither is a host written in raw Unicode or starting with `_` (`https://日本.example/page`
    gives no link card, `https://_a.example/x.jpg` no box).
  - Trailing `.`, `,`, `:`, `;`, `!`, `?`, `'` and `*` are left out, and so is a trailing `)` or `]` while the URL holds
    more closing than opening ones (`https://example.org/wiki/Foo_(bar)` keeps its parenthesis, `(https://example.com)`
    does not).
  - Nothing starts inside a URL: a `#` in it is its fragment, not a hashtag, and a `:shortcode:` or a `nostr:` in it
    is text.
  - A URL an `imeta` entry lists is media whole, whatever characters it holds and whatever its host starts with: right
    after a scheme (the start rules above), the listed URLs the run rule would not give whole (raw Unicode, `|`, a
    trailing `!`, a host it does not take) are compared by bytes, longest first, and one matches when what follows it
    cannot continue a URL (no URL character, or only those left out at the end, `.,:;!?'*)]`). Only then the run rule.
    The comparisons, and the look at what follows each match, read at most 16,384 bytes per parse (the content cap);
    past that, the run rule alone, so a note with many such entries stays linear.
  - Classification is unchanged: a URL with an `imeta` entry (compared by bytes) or an image or video extension is
    media; the `imeta` MIME type, when it has one, decides video, else the extension. Each media URL gets one box; an
    `imeta` entry whose URL the text does not hold gets a box after the text's (a received event; a draft does not, see
    "Composer").
- **References come from the content alone (owner decision 2026-12-12).** Some clients write only a `nostr:` URI,
  without the matching `p` or `q` tag (for example so the person is not notified). Every part comes from the content:
  a mention (`npub`, `nprofile`) or a referenced note (`note`, `nevent`, `naddr`) is found, later shows as `@name` or a
  link, and gives the quote card, whether or not a tag names it. Tags only add to a part: a `p` or `q` tag for the same
  key, event or address adds its relay hint to the reference (after the entity's own hints, each once), and `imeta`
  and `emoji` tags work as above. A `p` tag whose URI the text does not hold adds nothing inline. A `q` tag whose URI
  the text does not hold adds nothing inline either, but still gives the quote card (owner decision 2026-12-12, as
  before the parser). Tests cover content only, tag only and both.
- **`nostr:` references (NIP-21, NIP-27).** The scheme in any case, then a NIP-19 entity of ASCII letters and digits,
  decoded with `NIP19Entity`: `npub`, `nprofile`, `note`, `nevent` and `naddr`. A doubled scheme (`nostr:nostr:...`,
  a common paste mistake) is one reference covering both schemes, so a later rewrite leaves no stray `nostr:`. No word
  boundary is needed before it (`見てnostr:note1...です` is a reference). Anything that does not decode stays text.
  An `nsec` (any case) is never handed to the decoder: it stays text. A bare entity without the scheme (`npub1...`,
  `@npub1...`, `note1...`) stays text: NIP-27 references are `nostr:` URIs, and a bare string is often a key or id
  being discussed or a fragment of something else. The quote card is the first event or article the `q` tags quote, else
  the first `note` or `nevent` reference, or `naddr` of an article, of the parsed parts; a `q` tag's note that the text
  also names marks that reference as the card.
- **Hashtags.** `#` or the full-width `＃`, after the start of the text, a space, a line break or any character that
  is not a letter, a mark, a digit, `_`, `&`, `/`, `#` or `＃` (of any script: `日本語#タグ`, `C#`, `a#b`, `&#123;`
  and `example.com/#x` are not hashtags; `「#タグ」` and `テスト #タグ` are). Then letters, marks and decimal digits of
  any script and `_`, at least one of them neither a digit nor `_` (`#123`, `#１２３` and `#_` stay text). Japanese text
  right after a hashtag continues it (`#nostrです` is the tag `nostrです`), as on other services: a space or
  punctuation ends it. So does the start of a token a letter run would otherwise swallow: a `nostr:` URI (one or more
  schemes and `npub1`, `nprofile1`, `note1`, `nevent1` or `naddr1`, any case; `#日本nostr:note1...` is the tag `日本`
  and a reference, while `#Nostr: text` keeps the tag `Nostr`), and a web URL after a character that is not ASCII
  (`#写真https://...` is the tag `写真` and the URL; `#photohttps://...` stays one tag, as `xhttps://` is no URL). A
  name that starts with `nsec1` (any case) stays text, so a private key never becomes a part or a `t` tag. The `t` tag
  value is the name lowercased (NIP-24).
- **Custom emoji (NIP-30).** `:shortcode:` (ASCII letters, digits, `-` and `_`) whose shortcode the event's `emoji`
  tags name, the first 50 drawn of the first 20 different shortcodes, as before (see "Resolvers"). An unknown shortcode
  leaves its first colon as text and the next colon may open one, so `:a::b:` is two emoji and `:unknown:blob:` draws
  `blob`. No boundary is needed (`見て:blob:です` draws). A shortcode inside a URL is text, and so is `:nostr:` when a
  `nostr:` URI begins at its `nostr` (`via:nostr:note1...` is a reference even with an emoji named `nostr`).
- **Caps (owner decision 2026-12-12).** Parsing and the row's layout stay bounded whatever an event holds. Lengths are
  UTF-8 bytes (`ContentLimits`):

  | Cap | Value | Past it |
  | --- | --- | --- |
  | Content parsed | 16,384 bytes | The rest is one text part. A token that the cap cuts stays text (its real end is unknown). |
  | Parts other than text | 500 (so at most 1,001 parts) | The rest is one text part. |
  | URL | 2,048 bytes | The run is text, and nothing inside it is looked at. |
  | `nostr:` reference, its schemes included | 2,048 bytes | Text. |
  | Hashtag, `#` included | 256 bytes | Text. |
  | Custom emoji | 50 drawn, 20 different | Text (as before). |
  | Comparing listed `imeta` URLs, and looking past a match | 16,384 bytes per parse | The run rule alone, so a listed URL it does not give whole (raw Unicode, `\|`, a trailing `!`, such a host) stays in the row's text beside its box, which its entry still gives. Each URL start compares the listed URLs longest first until one matches, so the budget lasts for fewer pictures the more of them share a long start: of 40 such pictures named like `https://media.example.com/写真1000.jpg`, the 30th and later stay in the text; with a 64-character path segment, the 18th and later. |
  | Longest unbroken run in the row's text | 4,096 bytes | The row's text cuts it with `…` and leaves the rest of the run out. A run is broken by a space, a line break, an East Asian character (CJK, kana, half-width katakana, Hangul, full-width forms) or an emoji, so Japanese text is never cut. A layout would wrap such a run anywhere; the cut keeps the row's text bounded and the same on every device, and 4,096 bytes is far past what 12 lines show. |
  | Display name | 256 bytes, on a character boundary | Cut (`HomeProfile`, in rows, repost strips, quote cards and the profile header); the one-line name line truncates far earlier. A name whose first character is past the cap leaves nothing and counts as no name, so the short key shows. |
  | Relay hints the `p` and `q` tags add | 3 per key, event or address, each once (compared by bytes) | Left out; the entity's own hints are bounded by the reference cap. Indexed once per parse, so thousands of repeated tags stay linear. |

  Tests show content at and past each cap parsing within it and giving the same parse and the same `HomePost` every
  time, and a fixed-seed fuzz of random content that never traps and keeps every invariant.
- **The row's text (`displayText`).** The content without its media URLs, as before: a media URL that stands alone
  between spaces or line ends takes one space with it (the one before it, unless the URL before took that one, else the
  one after), so the words around it keep one space between them; one written against other text (`見てhttps://...`)
  takes none. Then the ends are trimmed and over-long runs cut (see "Caps").
- **Composer (`DraftTags`).** The same parse of a draft (the user's emoji set and the uploaded media's `imeta` as its
  context) gives the tags to send, each once, in this order: `p` for every `npub` and `nprofile` (with its first relay
  hint) and `q` for every `note`, `nevent` and `naddr` (NIP-18: relay hint, and an nevent's author when it names one),
  only when the caller asks for them; `t` for every hashtag (lowercased), `emoji` for every drawn shortcode, `imeta` for
  every media URL with upload metadata; within a kind in text order, the first part of a key deciding its tag. A `p` tag
  notifies the person and a reference shows without one, so the function takes the choice for each with no default, and
  no caller gets one by accident; `Compose` asks for both (docs/spec.md, "Posting"). An upload whose URL
  the draft no longer holds is neither posted nor shown in the draft's preview. A draft that holds `nsec1` and 58 bech32
  characters (any case, with or without `nostr:`) gives a refusal instead of tags, and so does a draft one of whose tags
  would hold one (an upload's metadata such as `alt`, a drawn emoji's URL; an upload or emoji the draft does not use is
  not posted); it is checked on the characters only, never decoded. Only that function builds a draft's tags: the one
  that turns a parse into tags without the check is internal. Tests show
  the tags and the draft's parts agree one for one, and an event posted with them, or without the reference tags, parses
  into the same parts as the draft. The tags follow the display caps (`ContentLimits.standard`): past 16,384 bytes or
  500 parts a draft's later hashtags, references, emoji and media get no tag, and an emoji past the first 50 drawn or
  the first 20 different shortcodes gets none (50 `:a:` and then `:b:` give no `emoji` tag for `b`), so other clients
  would show it as text. So a draft past the caps on bytes and parts is refused (`Compose`, `ComposeRefusal.tooLong`);
  one that draws emoji will need the same for the caps on those.
- **Rows that change.** Every other note keeps its row exactly: a differential test compares the rules before the
  parser (a reference implementation that splits the content into words) with it over a corpus of tricky notes, over
  3,000 fixed-seed notes mixed from the corpus's fragments, and over every note of the seeded home worlds (seeds 1-20),
  and fails on any difference that is not one of these (each listed with its before and after in
  `HomeTextDifferentialTests`; a mixed note may differ only in the fields its listed fragments, or a URL written against
  another fragment, change):
  - trailing punctuation leaves a link: `https://example.com/page,` and `...page?` become `https://example.com/page`;
    `https://media.example.com/a.jpg!` becomes a media box (before: a link card with the `!`), and its `!` stays text;
  - a URL in brackets or quotes (`<...>`, `"..."`, `[...]`, `「...」`, `（...）`) becomes a link card (before: text);
  - a URL right after any other character that cannot be part of a scheme starts there: `URL:https://example.com/page`
    becomes a link card, and `📷https://.../a.jpg`, `see=https://.../a.jpg` and `a<no-break space>https://.../a.jpg`
    show the text before it and a media box (before: all text);
  - Japanese text, a full-width space, a tab or a `\r\n` line end next to a URL ends it: `これ見てhttps://.../a.jpg`
    and `画像　https://.../a.jpg` and `a<tab>https://.../a.jpg` become a media box (before: text);
    `https://.../a.jpg見て` becomes a box and `見て` (before: a link card of the whole run); `https://example.com/page　次`
    links the page (before: the page, the space and `次`); a `\r\n` after a media URL no longer joins the next line to
    it;
  - an address cut by a character a URL cannot hold stays text: `https://example.com/日本語`,
    `https://example.com/を見て`, `https://example.com/blog/post/です` and `https://müller.example/page` are no link
    card (before: the whole run was); without an `imeta` entry, `https://media.example.com/写真.jpg`,
    `https://media.example.com/a|b.jpg`, `https://media.example.com/IMG_写真.jpg`, `.../2024年.jpg`,
    `.../my-photo-é.jpg`, `.../a_(写真).jpg` and `https://müller.example/a.jpg` are text, so the picture loses its box
    (before: a box of the whole run); with the entry they keep their box;
  - elsewhere a cut address links its ASCII start: `https://example.comを見て` links `https://example.com`,
    `https://example.com/search?q=日本` links `...?q=`, `https://example.com/2024年/page` links `.../2024` and
    `https://example写真.com/page` links `https://example` (before: the whole run); `https://media.example.com/IMG・写真.jpg`
    loses its box and links `.../IMG` (before: a box of the whole run); `https://media.example.com/a.jpgと写真.jpg` shows
    the box of `a.jpg` and the text `と写真.jpg` (before: a box of the whole run); without an `imeta` entry,
    `https://media.example.com/IMG_写真.jpgです` links `.../IMG_` and `.../2024年.jpgを見て` links `.../2024` (before:
    the whole run); `https://media.example.com/img.jpg?name=写真`, `...?w=1&t=日本` and `.../img.jpg#見出し` show the
    box of the address up to the raw Unicode and keep `写真`, `日本` or `見出し` in the row's text (before: the box of
    the whole URL, and none of it in the text);
  - a combining accent after the URL's last letter ends the URL before that letter;
  - an upper-case scheme becomes a link card (before: text); `https://` alone is no link card (before: it was);
    without an `imeta` entry, a host that starts with a character other than an ASCII letter, a digit or `[` is no URL:
    `https://日本.example/page` is no link card (before: it was) and `https://_a.example/x.jpg` is text with no box
    (before: a box); with the entry they keep their box;
  - a `:shortcode:` or a `nostr:note` inside a URL draws no emoji and is no quote (before: both were);
  - a media URL right after a hashtag of letters that are not ASCII becomes a box: `#写真https://.../a.jpg` shows
    `#写真` and the box (before: all text);
  - `via:nostr:note1...` with an emoji named `nostr` draws no emoji (before: it drew `:nostr:`); the quote card stays;
  - past the caps (before: no caps but the emoji's): after the first 16,384 bytes, a media URL stays text with no box, a
    link gives no link card, a `nostr:note` no quote card and a `:shortcode:` no emoji; past the 500th part, media URLs
    and shortcodes stay text; past the comparison budget, a listed `imeta` URL the run rule does not give whole stays in
    the row's text beside its box (before: it left the text; see "Caps" for when); a URL over 2,048 bytes is text (no
    link card, and no box for a media URL); a `nostr:` reference over 2,048 bytes gives no quote card; an unbroken run
    over 4,096 bytes is cut; a name over 256 bytes is cut.

### Profiles (M2b-7b)

The profile screen (UX decision "Profile"), the Profile tab and the taps that open a profile from a row. Nothing in a
row opens a thread.

- **One list per tab.** A profile shows four lists, "Posts" (the author's notes that are not NIP-10 replies, and their
  reposts), "With replies" (every note and repost), "Media" and "Reposts" (what a timeline with that condition shows of
  the author's own posts, `HomeMaterializer.only`), each a `HomeTimelineSource` over that author alone
  (`HomeMaterializer(authors:includesReplies:)`), bounded (`TimelineUpdates.bounded`, decision 0005) on a screen that
  counts no unread posts, in the collection container, so every timeline rule holds unchanged
  (layout policy, R6, R11, the hold, removed anchor, gap load). The first row of each list is the header, the last
  the end row (the row that closes the window, `gap-end`). Switching tabs shows the other tab's list, built with the
  header at the offset from the ruler it has in the list left (a restore that holds nothing), so the header and the
  tab the user tapped do not move; the list left stops its display-frame applies until it shows again. Each tab
  starts at its newest post; the profile list's position is not saved and does not survive a relaunch (it would need
  a position per author in the store).
- **Header (TL-1 a).** A size that only the list changes, for a given width and Dynamic Type size: the room of the
  banner's lower end, a fifth of the width; under it the room of the lower half of the avatar, 72 pt at the default text
  size, with the button beside it; the 28 pt name line; the 18 pt address line of a post; the bio box and the line of
  the website and the lightning address, as high as `ProfileHeaderRow.room` says (below); one 22 pt line with "more"
  (shown only when the bio needs more than four lines) and the follow count; the 40 pt tab bar. The kind 0, the check of
  the address, the follow count (the `p` tags of the newest kind 3), the avatar and the banner are content-only resolves
  of the header row. Each part fades in by itself in its box (`Later`: a value and an opacity transition, so the parts
  whose value stays are not touched). While the lists query runs (`ProfileHeader.isAwaited`), the boxes of what is not
  stored are grey. A newer kind 0 that names other pictures keeps the addresses of those before
  (`HomeProfile.following(_:)`), in the rows too, and they are drawn from the cache for as long as the newer ones may
  still come (`ResolverDisplay.formerImage`). What can still change its height: a Dynamic Type or width change, the
  bio's "more" and "less" and a name the user gives, and the room. The bio is untrusted and has no bound but a relay's
  message size, and the header lays it out at every draw (to know whether "more" shows) and in full when open, so it is
  cut at its first 4,000 Unicode scalars (scalars, not characters: one character can hold any number of combining
  marks), like the other caps on what an event or a page brings ("Resolvers": 50 and 20 emoji, a 300-character title,
  2,048-byte image URLs); "more" opens what is kept. The name is cut at 256 bytes as in a row, and one with nothing left
  after the cut shows the short key; the name's and the bio's emoji follow "Content parser" (no emoji inside a URL or
  where a `nostr:` URI begins, the parse caps).
- **The room of the bio (`ProfileRoom`).** `.fitting`: what the bio known takes, at most four lines, and a line for the
  website and the lightning address, or nothing for what there is not. `.kept`, while nothing of the person is stored and
  it may still come: four lines that each hold a custom emoji glyph, the tallest a bio can be, and that line. The row
  draws the newest bio into the room it has, whatever that was made for, so a profile that arrives changes no height by
  itself. `fitRoom(_:)` gives the header the room of what is known now, in a batch that declares it
  (`heightChanges[header] = nil`), by the rule of a pin that comes late: at once until the reader has moved the list, then
  only while the header is off the screen or at a pull, and never while the list decelerates or a bio is open. So it is
  on one's own profile, where what the relays bring comes late too: a first profile on a new phone, one written with
  another app, the name of somebody in the bio. Only one written here just now (`AccountWriter.writtenProfile`) asks for
  its room at once (`askForRoom()`). The list of another tab takes the room over with the header's place
  (`takeHeader(asIn:)`).
- **The banner and the avatar are no part of the row.** They reach beyond it, under the bar and into it, so the row only
  keeps their room and the buttons that open them (`ProfileTopRoom`), and two views of the list's screen draw them
  (`ProfileTop`): the banner behind the rows and the planet of a pull, inside the collection view, from the top of the
  screen to the end of its room, and the avatar over the list, without touches. Their places are functions of where the
  header's row is on the screen and of nothing else (`ProfileTopPlaces`), set in the collection view's `layoutSubviews`.
  Not in `scrollViewDidScroll`, which returns early while the list compensates a change: both would be a frame late.
  Nothing animates them, so they cannot get out of step on a fling, a pull or a turn, and the list the other tab builds,
  its header restored where it was, has them at the same place in its first frame. No row's height depends on them.
  The status bar's text follows neither what is under it nor `toolbarColorScheme`: black on a black banner. So a view
  that stays at the top of the screen, over the banner and behind the rows, fades from the list's own colour to nothing.
  UIKit's scroll edge effect covers only the status bar when the bar has no title, and the rows would pass behind the
  buttons and the avatar as they are; with a title, or as `.hard`, it covers the whole bar from the first point scrolled,
  the banner too. So it is `.hard` once the banner's lower end is under the bar, where the banner has nearly faded.
- **The landscape for a missing banner** (`StellaridBanner`, in the pure target `Stellarid`) is 360 by 216 pixels, drawn
  off the main actor into the picture cache as the planets are, three pixels for each of its own, and stands in by the
  planets' rule (`ResolverDisplay.landscapeStandsIn`). Every system draws the same bytes, which golden checksums hold on
  macOS and Linux. For that no file that draws it imports Foundation: `sin`, `cos`, `pow` and `hypot` come from the
  system's own library, whose last digit differs, while IEEE 754 fixes the four operations, square roots, remainders and
  roundings, and Swift neither fuses nor reorders them by itself. The powers it needs are made of square roots, and its
  stars are thrown at random instead of around each other. The planet says the colours, the ground and what is in the
  sky, a seed how all of it lies: both are the public key now, and a chosen seed or another kind of picture needs only
  another function beside `landscape(of:)`.
- **"more" keeps the post being read.** The tap marks the header expanded and the source declares its height change
  in its next tick (measured then, `heightChanges[header] = nil`), compensated against the list's anchor like every
  declared change: when the header is the R6 anchor its top stays and the posts below move down under the user's tap;
  otherwise the post being read stays and the header grows above it. A tap ends a momentum, so the change never
  applies while the list decelerates; one that arrives during a momentum waits for its end like any held resize. Both
  tabs' headers take the state. No anchoring or hold rule of the container changes.
- **New posts are late inserts.** A post newer than every shown post lands between the header and the first post,
  a boundary between two shown rows, so it is an R11 late insert: it waits while that boundary is on screen and
  applies at once, compensated, when it is not. What waits shows when the newest query of an open ended and at a pull,
  both of which asked for it; a profile counts nothing unread, has no pill and does not follow its newest post. A pull
  asks the newest posts and the author's lists again, and ends by the rule of every list ("Home on the account's sync");
  what its query brings after that waits like any other late insert. While a newest query runs the pull ends it and asks
  a new one, since a query that shares a running one never hears of the relays that answered before it (`Sync.query`).
- **Older pages load by themselves.** Once the end row is within two screens of the reader, the list takes the next
  stored page (100 posts), and with none left asks the posts older than the oldest one shown. The end row has a fixed
  height and Home's states ("End slices"); a tap retries after a failure. After five pages in a row that brought
  nothing the list shows (an author who only replies, on "Posts") it waits for a tap, or one screen would read a whole
  history. The posts land above the end row where their order puts them, and the batch names the end row as the row it
  fills, so when the end row is the anchor the post above it stays. An older page below the last post moves no shown
  post and is not held (as Home's append). There is no row cap.
- **The author's posts come from the query layer (`ProfileTimelineModel`, `ProfileCoverage`).** Two queries
  ("Query layer"): the posts, `{authors: [A], kinds: [1, 5, 6]}` from 0 up (deletions ride along as in Home's notes
  class), and the lists, `{authors: [A], kinds: [0, 3, 10001, 10002]}`, one page per relay, which records no coverage (a
  lookup: the header's profile and follow count and the author's relay list). The planner picks the relays (the write
  relays of A's stored relay list, then the old relay map in kind 3, then the relays the home plan reads A from, then
  the account's read relays; never an index relay), and query sessions follow the session rules ("Sessions"). The
  profile runs them with `readsLocal: false`: its one event source stays the store's batches (`storedEvents()`, which
  also bring other authors' events for cards), read with context off the main actor; the queries give it only their
  ends.
  - *What shows.* The posts' coverage (`Sync.queryCoverage`: the posts shape on the planned relays, Home's claims
    included, where every relay that answers covers) is read when the lists are built and again after each query ended
    (its claims are written before the end goes out); when a query gained nothing and relays stopped, it is read without
    those, so a silent relay does not hold the list back. The shown floor S is the lowest point covered; with nothing
    covered there is none and every stored post shows. S only falls: a claim below it lowers it and the stored posts of
    the newly proven stretch append, while a coverage that shrinks (a retention, a relay that answers for the first
    time) removes no shown row and makes no post that showed wait. What it no longer covers is a hole like any other. Posts show from the second below S up: a range cut at its
    limit claims from the second after its oldest fetched post (the cut second may hold more), so the posts of that
    second, which the reader saw arrive, show too, on every later open as well. The first frame shows the header, the
    newest stored page from there up and the end row; an
    older stored post (a repost target, a stretch retention cut) waits until S falls. A batch the store inserts shows
    when its post does, and while an older query runs, also when its post is at or below that query's upper end, so
    what the query brings shows as it arrives, not only after it ended: a post below the oldest shown one appends
    above the end row, and one between shown posts (a later relay's) is a late insert under R11. One relay's posts can
    so show far below S, where another's are still missing.
  - *Holes.* The holes of the coverage between the newer of S and the oldest shown post and the top of the coverage:
    each lies below a stretch whose pages stopped before they reached down, so posts are proven to exist there. A
    profile marks none of them (an ordinary list has no gap markers): each is asked for once, by itself, when the reader
    comes within two screens of it, one at a time; what it brings is a late insert, and one that failed is asked again
    after a pull. When posts show below S (one relay's, or stored ones with nothing covered before), the hole below S
    reaches down to the newest of them older than the cut second; it is asked for as far down as an older page, since a
    query for the time between two such posts brings little. While an older query runs,
    nothing at or below the second it asks from counts as a hole.
  - *The empty list's first load.* A list that shows no post takes what its newest query brings as the end row's
    fill: every batch applies at once below the header, newer ones too, held only during a momentum, and the batch
    names the end row as the row it fills, so the header stays. R11 would hold a newer batch on screen in a list that
    cannot be scrolled to let it apply. The fill takes the batches received before the query ended, however late the
    list's next display frame comes (a hidden tab ticks none). When the query ended, the store is read again from the
    second below S up, so no post its batches brought is left for a batch that arrives after the fill ended; after
    that a newer post is a late insert again.
  - *The end row.* Loading while a load it stands for runs or the next one starts by itself; with a stored page left,
    that; else the last load's failure; "No older posts found" once the coverage
    reaches 0 and the last posts query the row stands for ended complete (one relay's empty answer claims down to 0
    while another relay's pages were cut, so the coverage alone does not end the list). A failure is read from the
    query's end: no network path, "No connection" (whatever it brought, since it asked nothing); else, when the coverage
    grew, none; no relay to ask, "No relay to ask"; every relay stopped or paused, "No relay answered". A failed query
    proved nothing and moves S nowhere.
  - *When.* The lists query starts when the profile opens, before the store is read, and the posts query once the lists
    are made. When a profile is stored, the lists are made but not shown (`ProfileTimelineModel.shown`) until the lists
    query's end was handled or `Times.header` (300 ms) passed since the opening, whichever is first; no other wait
    counts. The end reads the header from the store again (`headerAnswered(_:)`), since the store's batch with the newer
    kind 0 may arrive after it. A list that is not shown applies nothing, so the first frame has all that came. Until a newest query ended without a failure, the end row's
    tap asks the newest again (it alone brings newer posts), and so do discovery finishing (no relay to ask before)
    and the network path coming back; after that the end asks the posts below the oldest shown, or below S when that is
    newer, also while the newest query runs, and goes on by itself when the path comes back. When the lists query ended
    and the stored relay list names other write relays than before, the posts query runs again (once more after the one
    running): the relays covered already page only their newest page. Query ends are handled one after another, so each
    reads the coverage the one before left. A batch of other authors' events (the home sync's) reaches the lists without
    a store read: only the author's posts and deletions read their context, and a note a shown repost waits for (its
    author's stored kind 0 names the note the repost draws; the store never hands a stored kind 0 to the lists again).
    Such a note below S, as a reposted note often is, is drawn under the repost's strip as context, never as a row: the
    author's own note would show below S.
  - *Known limits.* What only a relay left out as silent holds is missing until it answers: then it is asked for near
    the reader. A hole that failed to load is not marked. The empty list's fill applies at once,
    held only in a momentum, also once its posts fill the screen and a newer batch lands above the post being read: the
    open or the end row's tap asked for it, and holding a newer batch under R11 in a list that cannot yet be scrolled
    would leave it waiting with no gesture to show it. Older posts a relay streamed but never finished (no EOSE, or the
    profile closed first) claimed nothing, so on the next open they wait below S until older posts are asked for again;
    nothing is lost. "No older posts found" never shows in mobile data mode (every query ends partial there) or while a
    write relay the query asks never answers: the end row waits for a tap after five pages that brought nothing.
- **Header resolves.** The header asks the list's resolvers for the check of the address the newest kind 0
  names, the avatar (`.avatar`) and the banner (decoded as a media picture, `.media`: 1,320 px, 8 MiB), with the
  visible rows' jobs while the header is on screen; a kind 0 that is not stored is asked for like a row's. Mobile data
  mode (R7) shows them from the cache only, and a tap on either loads all of them.
- **Taps on a row.** The avatar and the two name lines are buttons that push the author's profile on the tab's
  `NavigationStack` (a typed route: the public key and the push's number, so the same author pushed twice is two
  screens). In mobile data mode, while the avatar's circle shows its load icon,
  a tap on the circle loads instead: the avatar, the name's emoji and the post text's emoji, all three, then the
  circle opens the profile like the name; the name always opens it. The post text opens the post's detail and its links take
  their own taps (`HomePostText`); an empty place of the block opens the detail too. A corner badge button on the circle was rejected: it
  would be smaller than the touch target guideline. A load goes to the resolvers of the list it was tapped in, not to
  one handler for the app, so a profile pushed over Home loads into its own list. Reserved sizes are unchanged.
- **Profile tab and pushed profiles.** The account's own profile, between Home and Settings in the fixed order. Its
  model lives with the tabs (`AccountTabsModel`), so switching tabs keeps its list and position; leaving it stops its
  display-frame applies, as leaving Home does. A pushed profile's model lives with the tabs too, as long as its route
  is on a stack, and runs under the tabs' task, not the screen's: SwiftUI ends a view's task when the view disappears
  (another tab, a screen pushed over it), and a run started again would build the lists from the newest post and
  query again. A sync restarted with new settings builds every profile again on the new sync. A discovery result
  swapped in on the running sync is not a new sync: the profiles read one author each, not the follows, so they keep
  their lists and query nothing again.
- **Proof.** `ProfileLayoutTests` measures the header through every resolve alone and all together (with and without
  a stored profile; extreme pictures; mobile data mode's load button; a newer, shorter bio; the tab), "more" and
  "less" (an open bio keeps its height through a newer profile), and the end row in every state, at 320, 375 and 402
  pt from the default to the largest accessibility Dynamic Type size, and the home rows' resolver cases at the
  accessibility sizes. `ProfileSourceTests` and `ProfileEndTests` cover the source's rules one by one (older posts
  and holes asked for near them, the empty list's fill, the end row's states); `ProfileTimelineModelTests` and
  `ProfileTimelineModelCoverageTests` and `ProfileTimelineModelQueryTests` cover the model on a fake sync (S, the four opens: nothing stored, a reopen
  after a partial page, offline, a newest query cut short above older stored posts; S falling, a shrinking coverage,
  a hole asked for near it, stored pages before the relays, a pull, the relay list's change, the retries). The profile
  workload (`ProfileWorkloadTests`, seeds 1-4) shows a profile list in the frame-stepped container while a seeded reader
  reads, drags, flings, taps "more" and "less" (also with most of the header above the screen, so it changes above
  the anchor, and asked during a momentum, so it waits for the momentum's end), asks to see what waits and taps the end
  row, with mobile data mode on for a third of the run (the first in odd seeds, the middle one in even ones) and the
  header avatar's load button tapped; a seeded feed brings newer posts, deletions, newer kind 0s and kind 3s and
  the pages the list asks for near its end (one fails); even seeds open with nothing stored, the end row's load bringing
  the first page in three batches. The home workload's resolvers look up the profile and bring the badge, the pictures
  and the previews. Every frame is
  checked like the home workload's (anchor within 1 pt, hold, R11, no undeclared height change, no resolver start
  while the list moves but of pictures and profiles). Its
  mutants must each fail: a header that grows on a resolve, a bio change not declared, a bio change applied during a
  momentum, newer posts as top inserts, an end row whose state grows it, the empty list's load held as R11, a resolve
  that grows a row, resolves while moving, the uncompensated container, R11 ignored and the container without end space
  (`endShrinkClamped`); the model's tests catch S rising,
  a lists query that records coverage and query ends handled side by side. Its requests to show what waits include those
  whose removals leave less content below the screen's top than the screen shows (the anchored post and the posts below
  it removed, near the end row), and so does its last showing of what waits: the container keeps the offset with end
  space ("End of a list" in the Timeline table), and the workload requires such a tap across its seeds.
- **Local gate.** No profile mode. The profile list is the home source in the same container, which both gate modes
  already measure live; what is new (the header's boxes, the bio, the newer posts below the header, the end row's
  pages, the empty list's load) is proven by the deterministic tests above. A live profile mode needs its own Debug-only
  replay feed, launch path and UI test, and their names in the Release check: a change of its own.
- **Home under a pushed profile.** Home's list stays in the navigation stack: leaving it for a profile pauses its
  applies and saves its reading position (as switching tabs does), and coming back shows the same list at the same
  place. A pushed profile is leaving Home for a follows swap that waits too: Home rebuilds under the profile, and
  back on Home the post being read is where it was.

### A post's detail

The detail is the timeline container over a source of its own, `PostThreadRows` (docs/spec.md, "Post detail"). A SwiftUI
scroll view was tried first and could not hold the opened post: parents come above it one after another, and their rows
grow late (decision 0001 says what lazy rows do then).

- **One batch in a frame,** the difference between the rows shown and those the conversation gives now. A row that
  changes its place leaves and comes in again. Every height that can have changed is declared, the opened post's first
  row always.
  Nothing applies while the list decelerates, late rows included, and R11 has no part here: a reply goes in where it
  belongs also when that is on screen, below the opened post.
- **The opened post is the reference.** The list opens with a restore that holds it at the top edge. After the user
  moved the list, each batch comes with a restore of the opened post at its place now while it begins in the upper half
  of the visible area; else R6 picks the row at the ruler. When a batch gives that row another place, it comes with a
  restore of it at its place on the screen: to the list the row is removed, and its neighbour would be kept. The list's
  anchoring code is unchanged.
- **An opened post with cards is several rows** (`HomePostPart`): its author with the first words, each quote, the words
  after it, the media, each link card, the date with the buttons. One row with all of its cards was the other way. There
  a card that grows moves words of its own row, which the list cannot compensate, so that each would have to wait as in a
  list; and a row near the screen asks for all it draws, twenty cards of a post that is many screens long. As rows both
  come from what the list does anyway. It cost little, since a card is a post of the materializer with nothing else in it
  (`HomePost.opened(_:)`), under an id of its own and outside `order`, like the row of a profile's pinned post: lookups,
  pages, profiles, pictures, mutes and "Show" reach it as they reach any post, and it is measured by the same layout.
  Without cards the post is one row, and so is one that its content warning covers. The first row has the post's id, by
  which the reference, a jump and the line to the post above find it; a long press finds the post on every row. No card
  waits: one that grows at the top edge, cut by it, comes with a restore of the row under it, so it grows away from the
  words being read, and one above the edge is compensated like any row.
- **Asking the relays is a state machine,** `ConversationWalk`: it takes what the store holds and how each question
  ended, and says what to ask next. The screen carries that out. Queries end, so new replies are asked for again and
  again while the screen is open: a subscription for one screen would be a second way for posts to arrive, with its own
  limits per relay, for a gain of some seconds.
- **A pull ends by the rule of every list** ("Home on the account's sync"). It drops what the walk still asks and lets it
  begin anew (`ConversationWalk.Input.pull`), as in a profile: a relay that answered before the pull does not answer it.
  It is over once the walk has nothing left to ask and the reactions and zaps were answered for, or by the rule's times;
  the walk itself goes on to its end. Relay lists do not count as an answer, since other relays have them.

### Launch from the stored discovery snapshot (M2b-L)

Decided by the owner: every launch shows Home from the stored discovery result at once and always runs discovery again
in the background, with no staleness rule; a background result that differs is swapped in; the loading card is only
for an account without a usable stored result.

- **The snapshot.** The result of every discovery that finishes is saved per account as a named JSON blob in the
  `account_settings` table, next to the sync settings (name `discovery`; no schema change): a format version (1), the
  account, the finish time, the follows, the account's own read relays, and each follow's route with its relays and
  source. The entry screen's discovery, a launch's without a usable snapshot and a background one save it; a
  background discovery cut short does not (below), nor does any that no relay answered (`DiscoveryResult.Answers`):
  it says nothing of the account. The entry screen offers to try that again; an account of the device opens on it.
- **Loading it.** A snapshot is used only when it decodes, has this format version and this account, and is well formed
  (valid keys, no follow listed twice, one route per follow and none for an author neither followed nor the account,
  known sources).
  Anything else makes it unusable, which is the same as having none: discovery runs first, with the loading card, and
  diagnostics say why. Relays are loaded through today's rules, as discovery would take them: a relay that is not a
  valid relay URL, fails `RouteDiscovery.usableRelay` or is an index relay is dropped, and a route left with no relay,
  or saved with the bootstrap source, takes the current bootstrap fallback list. So a changed bootstrap list keeps the
  snapshot usable: its bootstrap routes read the new list, and the background discovery confirms or swaps the rest.
  The account's profile is read from the store's kind 0, not kept in the snapshot.
- **Launch.** With a usable snapshot the sync takes it as its result, Home starts the home sync at once (no loading
  card) and discovery starts in the background once the home sync runs and Home opened. Without one, launch is as before:
  discovery first behind the loading card, then the home sync. A settings restart launches the new sync the same way, and
  Home stays up: the shown timeline stays until the new sync's one replaces it (below).
- **The background one asks more relays.** Beside the bootstrap relays, every relay the account writes to or reads from
  is asked for its kinds 0, 3 and 10002 (`DiscoveryMachine`'s `accountRelays`, picked as for the other own lists; "Query
  layer"): a follow list another app left on one of them alone would never reach Home. Only what is newer than the known
  version is asked for. A discovery somebody waits for does not ask them, since one that is silent would hold the first
  Home up.
- **Home opens first.** Reading the lists of every follow and planning took the store and the sync's actor for a second
  and more, and Home's first page waited for both. So the home sync starts with `startHome(discoversLater:)`, discovery
  waits for `homeOpened()`, and the app runs Mentions, the messages, the search, the account's profile and its own
  activity only then (`HomeFirst`). It is over at the first tick of the display that finds the list laid out: the frame
  before drew it. A tick comes before its frame's layout, so the one right after the source was set is too early, and one
  that finds the list only made can be too. It is over at once when there is no such frame to wait for (Home is not on
  screen, its run ended without a list, it looks for people first), and when Home or the app leaves the screen. No timer
  ends it. The discovery of a person whose timeline has nothing to show yet does not wait: Home would wait for it.
- **Coverage.** The home sync reads the stored coverage of all its relays in one query (`GRDBStore.storedCoverage`): one
  per recorded shape made thousands for a long follow list.
- **Sockets.** The home plan comes first and keeps its full relay budget. A background discovery uses the sessions of
  the plan's relays it reads (with the role they have) and opens discovery sessions only on the sockets left under the
  socket cap. When none is left, an idle session gives its socket, be it discovery's own, else a session by-id lookups
  alone use
  (their requests there end unanswered), else the fetch waits until one of discovery's busy sessions ends its fetches. The home sync always wins: a home session refused at the cap closes a
  discovery session (an idle one first), else a session queries alone use. A background fetch that
  cannot get a socket at all, or loses a busy one, cuts the result short: it would read that relay's lists as absent,
  not unchanged, so it is neither used nor saved, and diagnostics note it. Before the home sync runs (the entry screen,
  a launch without a snapshot) discovery has every socket (a session lookups alone use gives its socket then too) and
  a relay that still gets none fails as an unreachable one, as before.
- **A session closed under a fetch.** The pool ends no request of a session it closes, so the shell ends each
  discovery fetch of a session it closes itself as failed, whatever closed it: a replan that drops the relay (mobile
  data mode, a degraded or cannot-serve relay), or a home session that takes a busy discovery socket. In the
  background that cuts the run short, and the fetches waiting for a socket are placed again at once (they go out, or
  cut short too). Without this the run would wait for an answer that cannot come and never finish.
- **Subscription slots.** On a relay of the home plan the live stream can hold every subscription slot (a relay of
  `max_subscriptions` 1), and a discovery fetch sent there would queue behind it for good. While a discovery fetch
  runs on such a relay, the sync yields the stream's slots as it does for pages (`SyncInput.slotWanted`). The relay
  stays yielded until the background run ends, not only while one fetch runs: the run fetches there in steps, and
  sending the stream back between them would close and send it again for each step. The stream then goes out again
  with a new follow-up budget for the seconds it was away (`liveFollowUps`): counted against the resume's, a few runs
  would use it up and leave those seconds a gap row. A deadline that ends the queued fetch as cut short was
  rejected: on a one-slot relay every background run would be cut short.
- **Roles after a swap.** A session keeps the role it was opened with: a relay the swap adds to the plan while discovery
  holds it keeps the discovery role, and one that becomes an own read relay keeps the outbox role. Once no discovery
  fetch and no query runs on it, such a session is closed and opened again with the role the plan gives it, and
  the sync machine sends its live stream again (`SyncInput.sessionReplaced`). Each range that paged on the old session,
  a resume or a gap fill's, pages again from its start on the new one, with its fills, and reports no stop: nothing was
  wrong with the relay, and ending the range as interrupted would report it unreachable and stop the gap load.
- **The result.** One that reads like the result in use (the same follows, own read relays and routes) only renews the
  snapshot's finish time. One that differs is saved, then swapped in on the running sync (`SyncInput.routesChanged`):
  the sync machine plans again over the new follows and routes, the plan's diff keeps the sessions and streams of the
  relays still planned, closes the dropped ones before it opens the new ones, and a relay new to the routes brings its
  stored coverage, so it resumes from it. The swap is not a restart and runs no discovery again. Request ids of
  discovery runs continue across runs, so an answer to an interrupted run is never taken for a later one's.
- **The timeline across a swap (TL-1 b, R11; owner decision 2026-12-12).** Home's rows depend only on the follows
  and the store, so only a result with other follows rebuilds the timeline (`AccountSession.followsSwaps`); one that
  changed only routes or own relays switches the sync quietly and does not touch it. A rebuild changes rows on screen
  without an action of the user's, so it is never made while Home is on screen: a follows swap then waits until Home
  leaves the screen (another tab, a pushed screen, the app in the background) or the next pull to refresh, and only
  then rebuilds, once, for the newest follows (several swaps meanwhile make one rebuild). While Home is not on screen a
  swap rebuilds at once. A rebuild taken when Home left reads the follows only once the shown list is at rest, so it
  builds for the newest, and checks again before it replaces the list: when Home is on screen again by then, it
  replaces nothing and waits for the next time Home leaves. Only a pull the user started after the swap was found
  rebuilds while Home is on screen; a pull that already spun when the swap came does not. A rebuild that cannot read
  the store (its inputs or its first page) keeps the shown list, says so on Home, and waits for the next time Home
  leaves or a pull; it never replaces a list with an empty one. When the timeline's run ends for whatever reason, the
  feed and the resolvers of the list it shows end with it. The rebuild is the restart's path made in place, within
  the same run of the timeline: the shown list stays, and keeps working (the unread pill, gap rows,
  resolves), until the new one replaces it.
  It is built only while the shown list is at rest (no finger on it, no momentum, no pull spinning, checked once per
  frame: a rebuild taken at a pull waits until the pull ended), from the reading position saved just before; when
  that list moved while the new first page was read, the page is read again from where it rests now. The new list's
  first page applies and its reading position is restored before it replaces the shown one, so its first presented
  frame has its rows and the restored position, never an empty or unrestored list; it replaces the shown one in one
  update. A gap row's load running at the rebuild goes on in the new list: it shows loading there and ends there when
  the fill ended and what it stored arrived. Not across a restart (settings saved): its list belongs to a new sync and
  takes over no load, and the stopped sync's fill ends nowhere (its mark counts the stopped sync's batches and its gaps
  are that sync's), so it neither ends a load of the new list nor replaces the new sync's gaps. The post being read is restored where it was; when it left (its author
  was unfollowed), the next post below takes its place at its saved offset, the removed-anchor rule (a relaunch puts
  that post's top at the ruler), as a fallback that is not saved before the user acts. While a fallback holds on the
  shown list, the rebuild places what the list shows and carries the original position ("Reading position and unread
  badge", Fallback). The container's anchoring and hold rules are unchanged: the post being read keeps its
  place within 1 pt, and the late resolves and top inserts after the swap go through the container's batches as
  always. A rebuild is a new list, like a relaunch: posts of a new follow show above and below the post being read
  with it, and posts of an author no longer followed leave. The frame-stepped simulation swaps two lists of the real
  container through `HomeTimelineModel` with late resolves and top inserts before and after, for a rebuild at once and
  for one that waited for each of leaving, the background and a pull, and checks the post being read within 1 pt.
  Mutants that must fail: the rebuild drops its restore, a swap rebuilds while Home is on screen, the rebuilt list
  shows before its first page applied, and a rebuild replaces a list whose pull spins. A UI test checks on the fixture
  that Home does not change while shown and keeps the post being read within 1 pt after leaving it.
- **Pull to refresh.** A pull starts a background discovery when none runs and the last one in this run of the sync
  finished more than 15 minutes ago (or none did), measured on the monotonic clock. The refresh does not wait for it.
  A run cut short does not count as finished: its result was not used, so the next pull runs one again. Nor does a
  result without the account's follow list while a relay was silent: it is used, and the next pull, a network that
  comes back and the return to the app run one again.
- **Lifecycle.** `stop()` (use another account, a settings restart, the app's end) ends the background discovery and
  a swap in progress with everything else: a session the swap was opening when the sync stopped is closed, and nothing
  is handled after it. The background or a lost network path interrupts a background discovery (the pool closes its
  sockets, so its answers would be missing) without using its result; it runs again in the foreground with a path.
  Each session has one sync, and a restart's new sync starts its own count of follow changes, so the latest wins.
  Relay diagnostics say when the result in use is the stored one and when discovery runs again behind it, without any
  change to Home's layout.

### Cleaning up by age

"Storage" in docs/spec.md says what the user gets. This is how the store and the sync do it.

- **The policy names what may go** (`RetentionPolicy.kinds`: 1, 6, 7, 16, 9735 and the kinds a card is looked up by), not
  what stays. Kept kinds would delete whatever nobody thought of: profiles, lists, gift wraps and with them the opened
  messages.
- **The cut** is the earlier of the age limit and a day below the oldest reading place: every `timeline_anchor` and
  `read_marker` of the store, and how far down the lists on screen reach. A place whose post is not stored and which has
  no marker stops the clean-up: nothing says what would be above it.
- **Steps, oldest first, 500 events each** (`GRDBStore.evict`), each a transaction of its own. The store is one serial
  queue, so a step is what the timeline waits for: about 100 ms on a Mac with 200,000 events, and 270 ms with 2,000 a
  step. A step says up to which second it deleted, and the next starts there.
- **What stays** is put together in each step: `GRDBStore.hold` collects what stays for itself, and the condition `mayGo`
  climbs from a post to those that quote, repost or answer it, and on to those that do so with them, until one is new or
  stays. A quote can be a link in the text alone, and who paid for a zap can be named only in the request inside the
  receipt. The store has no index for either, so the first clean-up after a start of the app reads all posts and receipts
  once for them, 2,000 events at a time, into a temporary table; later ones read what is new. An index for good would
  be a data migration for something read once a day. The joins have a fixed order, because the one SQLite picks walks
  every tag of the store. With the posts the open screens hold (`keptEvents`) stays what names them in an `e` tag: a
  post's page reads its replies, reactions and zaps from the store again with every batch that touches them.
- **Coverage is cut in the same transaction.** A shape of people loses everything up to the newest deleted second, also
  when none of these people lost a post: the coverage of one person lies in many shapes with other people in each, and
  shapes cut one by one leave a hole between two of them, which shows as a gap. The stored depth of the user's own
  timelines (`TimelineDepth`) is raised to the cut there too, since their gaps start at it. Only the kinds lists are
  asked for count for that second (`listedKinds`): a picture post came because a post named it, no coverage claims it, and
  its going cuts none.
- **Home remembers whose coverage was cut** (`CutCoverage`, in `account_settings`). An author's gaps in Home start at
  the oldest coverage, so when a clean-up takes all of it below a hole, the coverage that is left begins after the hole
  and the gap row would go, with the posts in it never asked for. The author's gaps start right above the cut instead.
  Everybody whose coverage lay above the cut starts where they did: the app never had what is below.
- **The running sync hears of it**: `retentionFinished` raises the second above which Home and the open timeline look for
  gaps. Without that a gap row for deleted posts stood in Home until the next launch.
- **Home comes first.** The daily clean-up waits for `HomeFirst` before it begins and before each step, so an account
  opened meanwhile gets the store to itself for its first posts. One the user asked for does not wait: they look at it.
- **Whose turn it is.** The account shown is cleaned by its sync, in the retention slot, and the policy is asked for in
  that slot, after the reading place was saved: a place of a moment ago could be above what is on screen now. An account
  that is not shown has no sync that pages; its store is cleaned directly, as a change of the app model, so that it is not
  opened meanwhile. One whose session is still closing waits for the next time.
- **A post with an end** (NIP-40, `Event.endsAt`) has a row in `event_end`. The insert takes nothing in that has ended, and
  says so (`InsertResult.ended`): its relay's page counts as read, or it would be asked for again and again. The reads for
  lists and counts leave it out in their SQL, since a page that is not full is taken for the last one. `event(id:)` still
  finds it, for a place that names it and for what a screen shows that is open: `HomeStoreReads.held` reads that for a new
  mute and for a conversation read again, which `PostThreadFeed` would else lose rows of. `dropEnded` deletes it, but not
  what open screens show, and cuts no coverage, so it does not wait for the retention slot; nothing else the clean-ups by
  age keep holds it.
- **Known limits.** A list that was read far down keeps everything it reaches until the next launch: its end asks the
  relays below that, so nobody would load what went above it. Posts a profile or a hashtag shows stay while it is open, but the coverage the open list holds in
  memory is not cut: older posts of it that were deleted come back once it is opened anew. A bookmark in the encrypted
  part of a list keeps nothing, since the store cannot read it.

### Own posts in Home

- **Who Home shows.** `DiscoveryResult.homeAuthors` is the follows and the account itself. The timeline, its store reads,
  the count of a slice's posts and the refresh all take it, so an own reply shows like everyone's. The follow list itself
  (`follows`) stays as published: the follow count, the share covered, the people without a relay, the route sources and
  the relays' author counts never include the account, unless it follows itself.
- **Reading them.** Discovery keeps a route for the account too, from its own relay list (its write relays), else by the
  steps a follow gets. The planner reads the account as `OutboxPlan.ownAuthor`, beside the follows: it takes part in the
  cover, and one relay it writes to is chosen before the outbox cover when none is chosen yet and two slots are left.
  Alone on its relays it would lose every comparison of a full budget, and what it wrote with another client would never
  arrive. An account that follows itself is a plain follow.
- **No gap marker, no other end of Home.** The gap report runs over the follows, so the account's missing time makes no
  gap row, and it does not move the home floor; with no follow at all the floor is the window's start. After the update
  that brought own posts, an installation holds no coverage of the account, or, from its Profile tab, coverage weeks
  deep with holes: either would have drawn a marker over a list that is complete for everyone else. Its missing time is
  still paged by every resume, gap load, backfill and end slice, which work from the relays' authors and the coverage.
- **An older snapshot.** One saved without the account's route stays usable: the launch is as fast as before, stored own
  posts show at once, and the background discovery adds the route, a change of routes only (no new timeline). A new
  contact list that only adds or drops the account itself changes no author of Home and rebuilds nothing.
- **Unread.** Own posts are left out of the pill's count wherever a post can be: the rows, the posts a momentum holds,
  the span and the unread range (their store counts filter the account out). They stay in the span's total, which says
  whether posts are left behind the scan row.
- **Placement.** An own post is an ordinary top insert: above the post being read, which does not move, and at the top
  the list follows it.
- **Deletion.** The account's own deletion is a user action, so the removal of a row the account wrote does not wait for
  it to leave the screen (`TimelineChangeOwner`, `asked`); the momentum hold still applies. Other people's deletions wait
  under R11 as before. A profile does the same, and an open conversation is read again on any deletion that names one
  of its posts.
- **What the account did.** `OwnActivity` answers whether the account reacted to and reposted a post, from its stored
  kinds 5, 6, 7 and 16, in any order. `OwnActivityModel` holds it for one account session, for every list. A view reads
  the marks of its own post, an observable object per post: with one observed dictionary, a tap on one heart would draw
  every row of the list again. Retention keeps all events of the account, whatever policy is asked for.
- **Known limits.** Home fetches kinds 1, 5 and 6, so a reaction or a generic repost (kind 16) made with another client
  does not fill a button. Own posts of a stretch loaded before this change are not asked for again; the Profile tab
  brings them. A stretch a relay did not give for the account alone is marked nowhere.

### Assumptions made for M2b

- Not held during momentum (accepted by the owner 2026-12-08): an older page appended below the last row (holding it would end a downward fling at a false end of the list; it moves no shown row), the unread count (no layout), and a row measured for the first time just before it scrolls into view (it must have its height before it shows, so its estimate-to-measured change is compensated at once; measuring ahead keeps this rare).
- Posts newer than the newest shown post are top inserts, not R11 late inserts: they are inserted above the anchor with compensation (waiting only during momentum), also when the user is at the very top, and count as unread. Where the user went to the top themselves, the list then scrolls to them ("Following").
- Route discovery order per author (owner decision 2026-12-08; it replaces the assumption that authors without kind 10002 are read from the bootstrap relays): (1) the write relays of the author's kind 10002, whenever one exists, even if it is older than the kind 3; (2) else the entries with `write` true of the legacy relay map in the kind 3 content (missing flags mean read and write; URLs normalised and validated; malformed content ignored); (3) else the `relays` of the author's verified NIP-05 document; (4) else the bootstrap relays, without the index relays (purplepag.es, directory.yabu.me). A step whose relays are all unusable counts as absent. The relays of any step join the set cover as candidates like any other relay and count against the budget only when chosen; the source of each route is kept for relay diagnostics.

- "On screen" for R11 means from the ruler (the lower edge of the top bar) down to the end of the collection view, which reaches under the bottom bar. A boundary at the ruler, to a point, is off screen.
- A relaunch shows everything that was held; only the anchor (event id and offset) is restored.
- Held late inserts and removals have one owner on the source side, which asks the list for positions (like the growth hold).
- Pull-to-refresh is new in the container (M2b-6a); its inset change must not move the anchor.
- The looks of the entry screen (M2b-5), pull-to-refresh and the indicator (M2b-6a): see "UX decisions (owner 2026-12-08, M2b-0u)" below.
- Profile post lists and threads use the same container and the same rules; in a thread, the focused post stays put while parents load above it.
- M2b fetches no reaction or zap counts and no mute lists (mutes are M4); their slots stay reserved.
- The relay budget counts outbox relays and the account's own read relays; discovery lookups use a separate short-lived pool. Own read relays take at most half the budget, floor(budget / 2) (30 of 60, 4 of 8, 10 of 20), the ones that cover the most follows first, ties by URL; the outbox cover gets the rest (owner decision 2026-12-08, variant A, measured in S1; it replaces "own read relays count toward the budget, chosen first"). Own-relays mode is unchanged: it reads from every own read relay within the budget.
- Planner and discovery details adopted by the owner on 2026-12-08, all settings with defaults:
  - Stickiness: when candidates tie on coverage gain, a relay whose connection is open now comes first, then the URL order. It never beats a higher gain.
  - Unreachable relays: a relay with 4 consecutive connection failures (attempts and drops since its last healthy connection) is degraded for a 5 min cooldown: it is neither an outbox candidate nor an own read relay meanwhile. Its authors are replanned to other relays in one batched replan per 1 s tick, not one replan per relay. After the cooldown it is a candidate again; failing once more before a healthy connection degrades it again at once. No relay is degraded while the failures look like our own network (the "Transport" rule, judged by the sync machine itself: no relay of the plan is open, and of the current relays, those in the plan or degraded with a reported status, there are at least two and more than half are failing; relays the plan no longer uses do not count). The pool's outage state is not an input: it is for the line on the screen, begins only after 5 s and counts relays the plan does not use. When the failures start to look like our own network, the relays degraded before that was visible are candidates again in one replan. A relay whose connection opens is no longer degraded, and the path coming back, the app coming to the foreground and a resume (pull-to-refresh) lift every degradation in one replan. So a short network problem does not empty a plan of two or more relays for the cooldown. No relay is degraded when the plan without it would have no relay left: with one current relay (own-relays mode with a single read relay, for example) the rule above can never hold, so a lone relay stays planned through an outage instead of leaving the plan empty for the cooldown. Every lift (the rule above holding, the path coming back, the foreground, a resume) starts each relay's failure count afresh, so after an outage a relay that answers later than the others is degraded only after 4 more failures. The trade-off: a plan whose relays are all really dead is never degraded, because nothing tells two or more of them apart from our own network failing, and a lone relay has no other relay to hand its authors to. An author none of whose route relays is being read is listed as unreachable for now when any of them is degraded, also when the budget left out its other relays, and its holes are no gap rows until one of its relays connects ("Gaps"). M2b-5c: the shell passes each session's failure count in the relay status, runs the two new sync timers, and shows the degraded relays in relay diagnostics. Done in M2b-5c: the relay status carries the session's failure count,
    the replan tick and the cooldown ends run as sync timers, and relay diagnostics shows each relay's failures and the
    end of its cooldown. The after-cooldown rule holds across sessions: the shell closes a degraded relay's session
    when the plan drops it, so the machine remembers which relays came out of a cooldown without opening, and degrades
    such a relay at its first failure in its next session; opening, or any lift, clears it.
  - Cheap refetch: discovery is given the stored kind 0, 3 and 10002 versions; an author with a known version of a kind is asked for it with `since` = its `created_at` + 1 (saturating), and an empty answer means unchanged (the stored version is used). A fetch that failed (relay down, interrupted, refused) is no answer: its authors are asked at the next step. A discovery request carries at most 16 filters (the `since` groups of a refetch can make one per author); the rest go out as further requests. Done in M2b-5c: the shell gives discovery the stored kind 0, 3
    and 10002 of the account and of the follows of its newest kind 3, and a fetch that ended without EOSE from every
    relay it asked, or that had no session to ask, ends as `failed`. Of a follow whose route in use comes from
    their relay list it gives that list alone: discovery asks for no other, and follow lists are long to decode. When it
    has to after all, it fetches the other whole (`Sync.knownLists`).
- Relay traces in tests are written by hand in the shape of observed messages rather than captured and scrubbed; a captured trace would carry other people's keys, content and URLs (R12).
- The eight default relays are public relays, named here on purpose.

### UX decisions (owner 2026-12-08, M2b-0u)

- Gap row (UX-3): one fixed-height row showing the missing time range, e.g. "Load posts from 12:10 to 13:40". Tapping it switches to a loading state at the same height. It loads from the newer side, the top of the gap. Loaded posts go above the gap row, and the gap row stays below if more remain. Rows below the gap may move down because the user tapped, but the post being read above the gap does not move. (M2b-6c) A tap with the row in the upper half of the screen loads the older end instead, a slice applied in one batch that keeps the post below the row (the half-screen rule, "Gap load"). The row's arrow shows which: up for the older end, down for the newer one.
- Reading position (UX-2): an unread-count badge at the top right (e.g. "↑ 23"). Tapping it jumps to the newest and applies the late changes that wait. The count drops as the user reads upward. It is the only pill, new posts included, and hides while scrolling down.
- Pull-to-refresh: the standard iOS refresh control (the app's own pull since 2026-12-26, decision 0011). It applies waiting posts and fetches the newest, keeping the reading position. (M2b-6a)
- Entry screen: one field ("npub or NIP-05 (name@example.com)") and a paste button. Once found, it shows name, avatar and follow count, and "Start read-only with this account" confirms. No QR code for now. (M2b-5)
- Profile: a 3:1 header image (built: from edge to edge and up to the top of the screen, docs/spec.md, "Profile"), avatar, name, a NIP-05 mark, a bio of up to 4 lines with "more", and the follow count. Below it, the posts list (the same timeline component, so rows do not move) with two tabs, "Posts" and "With replies" (built since: "Media" and "Reposts" beside them). (M2b-7)
- Thread: the opened post is highlighted and placed near the centre (built: at the top edge, docs/spec.md, "Post detail"), parents above, replies below. A parent arriving later does not move the opened post. 4 or more parents collapse into "N earlier posts", which expands on tap. (M2b-7)
- Tabs (UX-6): in M2b only working tabs: Home, Profile, Settings. Mentions, DMs and Search are added when they exist. The final default order is Home, Mentions, DMs, Search, Profile. For reordering, try the iOS 26 tab customization first. (M2b-7) It cannot reorder on an iPhone, so the app builds its own order editor later, when the Mentions, DMs and Search tabs arrive, and stores one order for the whole app, not per account; M2b-7a keeps the fixed order. (Later answer; "Tabs and settings (M2b-7a)")

### Recorded for later milestones

- Image compression proxy (owner decision 2026-12-12; built, see decision 0010): the planned image compression proxy
  (user-hostable) gets a compression strength setting that differs for Wi-Fi and mobile data.
- The planned image proxy also returns a picture's dimensions, so a post without NIP-92 `dim` can get a box of the
  picture's real aspect before it is shown, instead of growing to it when the picture loads (owner idea 2026-12-12;
  built with decision 0010, "Facts ahead").
- Display rules on the content parser (owner approval 2026-12-12; built, with a mention as text whose late name is a
  declared height change instead of a fixed-width box, see docs/spec.md, "A post in a list"): media
  URLs stay out of the text (as now); the link that became the card stays in the text shortened (host and a short path
  with an ellipsis), tappable, with the card; the `note` or `nevent` that became the quote card leaves the text, and
  with words after it divides them ("Quote cards (Content rows 4)"); other `note` and `nevent` become a short
  `note1abc…` link; `npub` and `nprofile` become `@name` in a fixed-width box that opens the profile; hashtags stay
  text, coloured, and a tap opens the hashtag's list; `:shortcode:` stays the emoji picture. A composer draft stays raw
  text; only its preview uses these rules. Every rewrite keeps line breaks and the row's height the same before and
  after names or pictures arrive.
- M2b-D (owner decision 2026-12-12): a note longer than 10 lines folds at 10 lines with a "Read more" label; "Read
  more" or a tap on the text opens the post detail screen instead of expanding inline.
- Writes (M3): yabu.me accepts most kinds only from Japanese IP addresses (kinds 0, 3, 5, 7 and ephemeral events from anywhere), 100 events per minute per pubkey, and rejects events more than 15 minutes in the future; `OK false` messages are shown to the user.
- M3 UX proposal: whether height changes and inserts should also wait while a long-press preview or a swipe action is open (UX-1, UX-7).
- M3 (AUTH and publishes, found in M2b-2), done with "Writing":
  - Hold publishes until AUTH completes on a relay that drops the connection after fewer messages than are queued; otherwise the queue is resent and dropped forever (publish livelock). *Done:* a session sends its events one at a time, the next after the relay's OK, so the first refusal starts AUTH and the others wait for it. An event that does not get through three times (the connection dropped before the OK or could not be made, or `rate-limited`), or that the relay leaves unanswered for 30 s, ends as `published` with `accepted` false and an `error:` reason (the relay's own for a rate limit). The outbox decides when to try again.
  - A user retry clears the per-connection "AUTH failed" latch. *Done:* `Sync.retryAuth()`; a pull to refresh calls it, and Try again on a post does.
- **M3 entry blockers for signing** (owner decision 2026-12-08, from the second independent check of the AUTH machine in M2b-2). Signing may not be enabled, and no signer may be wired to a session, until these are fixed and an independent check of the AUTH machine finds no blocking item. All are fixed with "Writing", and the check of that change found nothing blocking in the AUTH machine, so the app connects a signer (`AccountWriter`, decision 0006). A later change to the machine is checked the same way, by someone who did not write it:
  - Every sign command and every send of a signed AUTH event rechecks the current permission. A late "deny", even one answering a withdrawn question, ends a round already running for that relay. *Done:* one check (`refusalToAuthenticate`) runs in `sign()` and before the send; any no stops a round that waits for a challenge, the signer or the relay's OK, on an own relay too (there for that connection, or until a user retry).
  - An answer updates the stored answer only after its prompt identity matches this relay and account. *Done:* the match comes first, and an answer that fails it changes nothing.
  - Challenges are compared byte for byte (UTF-8), not with Swift string equality, both for detecting a new challenge and for matching the signed event's tag. *Done:* both compare UTF-8 bytes, and so does the relay tag.
  - A signed AUTH event is accepted only if its pubkey is the session account's. *Done:* the machine always has an account and checks it; the shell passes on only the exact draft signed by the account with a signature that verifies (`EventDraft.isSigned`).
  - The questioning rule follows S3a. A prompt identity is unique per question (for example with a counter), so an answer to a withdrawn question can never be taken as the answer to a later one on the same connection. *Done:* `AuthPrompt.number` counts the machine's questions. A late yes is remembered, but leaves a newer open question open, and counts for nothing once a newer question was answered.
  - The M2b-3 shell sends signer results back to the session that asked, and relay frames back to the socket generation they came from. It answers with the exact originating prompt, and signs with the session's account. *Done in M2b-3.*
  - Late answers (decided in M2b-3). Once prompt identities are unique, the shell keeps the ids of withdrawn questions and forwards their late answers to the session incarnation that asked; for a closed session it still emits the answer to be remembered. *Done:* the last 64 withdrawn questions are kept. A later session of the relay hears a no at once, and a yes only while it asks nothing itself.
  - Replacing a signer while it signs ends the round at once. *Done:* the old signer's answer counts for nothing, and the new one is asked at once for the messages held. Removing the signer ends them.
- Decided with "Writing", for AUTH with a signer:
  - Which relays are the account's own comes from its newest stored kind 10002, read and write entries, else from the discovery result (`RelayPool.setOwnRelays`), not from the role a session was opened with.
  - The answers are kept per account in `account_settings` (`auth-answers`); an answer given in this run comes before the stored one.
  - A relay whose AUTH the user or the relay refused is a route that cannot serve the account, as without a signer: its authors are read elsewhere or listed. Only a refused read makes it one; a relay that wants AUTH for writes or searches alone goes on serving reads, also while its question is open.
  - `OK false` with `rate-limited:` or `error:` for the AUTH event refuses nobody: it fails the round for now, as a timeout does, and the relay stays a route. After any other `OK false` everything sent later on that connection ends as refused too.
  - At a launch from the snapshot the outbox starts after the home plan opened its sessions: one the outbox opens itself may not ask the user, so a reply would end as refused at a relay that Home reads and that could have asked.
  - A signer that is set makes every relay that could not serve the account usable again. The pool reports it in order with those refusals (`PoolEvent.signerReady`), so none that was still on its way is missed.
- Done in M2b-2: AUTH re-signs are bounded per connection (one signing deadline that a rotating challenge does not move, and at most three signing attempts), and removing the signer while signing or while the question is open ends the round as cannot-serve.
- M2b-3 (shell):
  - The timer driver drops a fired timer that was moved or cancelled meanwhile (for example a stale AUTH timeout).
  - Persisted `learnedAt` times are stored as wall-clock times and converted to the monotonic clock on restore. Done in
    M2b-5c for the sync: learned limits are kept in the store's `learned_limit` table.
  - The shell passes the wall time with every session input (`unixTime`): the AUTH event's `created_at` comes from it, and a signed event must match it exactly.
  - The shell shows one AUTH question per prompt identity and removes it on `withdrawAuthPrompt`.
- Shell (decided in M2b-3):
  - M2b-5: the pool caps the total number of sockets (plan 5.2), together with the relay budget. Done in M2b-5b: the
    pool's `SessionLimits` refuses a new session past the socket cap (every role) or past the relay budget (own and
    outbox sessions), and `Sync` sets the second from the account's settings. A new plan closes the sessions of the relays
    it dropped before it opens its own, so a replacement relay fits the budget.
  - M2b-5: when the pool is wired into the app, the lifecycle source's production caller subscribes before reading the snapshot. The snapshot assumes that a UIKit state change and its notification arrive in one main-queue turn; check this on a device (background, foreground, and a quick switch). Done in M2b-5b for the shell: `Sync.follow(lifecycle:)` subscribes, then reads the snapshot, then applies only the changes after it. Done in M2b-5c for the app: the account's sync follows the system lifecycle source through it. The device check
    (background, foreground, a quick switch) stays a manual check for the owner on a device.
  - M2b-5: after a store failure, no coverage is recorded over events that were not stored; `storeFailed` names the events or the batch, not only the relay. Done in M2b-5b: `PoolEvent.storeFailed` names the ids of the batch that failed, and the pool reports it in the same output as the events of that batch. The shell passes a failed id as unstored with every request of that output that brought it (two relays, or two ranges, may bring the same event), and no coverage is recorded over it.
  - M2b-6b part 2: the ingest buffer and the transport stream have no backpressure to the socket; revisit with real data volumes. Done in M2b-6b part 2: measured under bursts of 5,000 and 20,000 events a second; both buffers stay bounded by the burst and drain at about 7,600 events a second, so no backpressure was added (see "Home on the account's sync").
  - Optional: a cancellation handler in the test signer (`GatedAuthSigner`), so a hang fails fast instead of at the CI job timeout.
- M2b-5 (SyncCore):
  - When a range stalls, cancel its outstanding page requests, including those held for AUTH.
  - Report "network path down" and "in background" for a range instead of leaving its pagers paging.
  - A pager started while an AUTH question is open checks `session.auth.phase` and stalls for AUTH at once.
  - A live request sent again after a reconnect gets a new `since`.
- SyncCore partial coverage (found in M2b-5a), conservative for now; revisit in M2b-5b/M2b-6c:
  - A silent, unreachable or background stop in the middle of a range (a gap fill above all) discards the pages that
    already ended with EOSE: only the page budget, the time limit and a saturated second record the fetched top.
  - A quiet filter piece whose empty EOSE page is not confirmed yet claims nothing for its authors (a piece that has
    not shown its oldest event claims nothing).

  For gap fills (see "Gap load"), a fill that stops because a relay went away or silent, or because the app paused,
  records the top its pages fetched. A resume keeps the conservative rule. A partial range records per planner piece
  ("Partial ranges record per planner piece"), so the quiet piece costs only its own authors.
- M2b-5b diagnostics: `.resumed` and `.rangeStopped` come once per resume group (up to four per relay), without the
  authors named, so diagnostics must not read one as the relay's single result. Done in M2b-5b:
  `RelayDiagnostics.resumeResults` keeps one entry per group of the relay's latest resume round (also when every group
  ends inside one input), and `rangeStops` one per stop.
- Store (decided in M2b-4):
  - M2b-5: `event_seen` is a hint, not proof that a relay holds the event (a forged copy of a stored id is recorded,
    since ingest dedupes stored ids before verifying). Relay hints, outbox scoring and diagnostics must not treat it as
    verified evidence. Done in M2b-5b: routes come only from relay lists, kind 3 relay maps, verified NIP-05 relays
    and the bootstrap relays; the sync shell reads `event_seen` only to order the candidates of a by-id read (see
    "Resolvers"). The daily look learns from posts it stored, not from `event_seen`, and what it learns is added after
    the choice ("The daily look").
  - M2b-5: the shell serializes retention with paging and ingest. Otherwise a pager that recorded its interval after an
    evict claims an evicted range, and an ingest racing an evict reports a duplicate that is not stored. Done in M2b-5b:
    retention runs only in the sync machine's retention slot (no page is in flight), through the store writer actor
    that also writes every event batch. Eviction reads the coverage back in its own transaction, relay by relay (a
    relay that cannot be read gets none), and the shell feeds that read back to the machine as soon as the call
    returns, before any other input, so the machine never holds coverage over an evicted event; coverage writes still
    queued are taken before the eviction. The `event_seen` sweep then runs as its own writer call, and its failure is
    only noted. The machine keeps the coverage it held only when the eviction transaction failed, which changes
    nothing. What the app asks for is under "Cleaning up by age".
  - M2b-5/M2b-6b: `event_seen` rows of superseded replaceable events are never reclaimed; add a compaction sweep before
    the store grows in real use. Done in M2b-5b: `GRDBStore.compactSeenRecords()` deletes the relay records of events
    not stored, run in the retention slot. Its work is bounded: at most `GRDBStore.compactionLimit` (10,000) rows per
    slot, in one short transaction, and the next slot goes on. Done in M2b-5c: the scan is bounded too. A slot reads at
    most `GRDBStore.compactionScanLimit` (50,000) relay records, in key order from where the last slot stopped. The
    read after that cursor is a plain row-value comparison on the primary key, so SQLite seeks to the cursor instead of
    walking the rows before it, and a slot's work does not grow with the table or with the cursor's position. The relay records of an unstored kind 5 target need no protection: the
    kind 5 event and its `deletion_target` rows are what stops the target coming back, and the sweep keeps both.
  - M2b-6b: measure the home query (about 300 authors, kinds [1,6], LIMIT 100: the author index plus a temporary B-tree
    for the ORDER BY) before the first-frame work, and add an index if needed. Done in M2b-6b: the first page walks the
    time index instead; no index was needed (see "Home timeline on real data").
  - M2b-5/M2b-6b: `FilterShape` (M2b-5) and `EventCoordinate` (M2b-6b) still compare strings by canonical
    equivalence; compare bytes like `Filter.matches` and the addressable key. Done in M2b-6b: both compare and hash by
    UTF-8 bytes, with tests on canonically equivalent strings.
  - M2b-5: a stored coverage shape the store cannot decode is reported by `evict`; surface it in relay diagnostics. Done
    in M2b-5b: it is listed as `SyncNote.undecodableCoverageShape` in the sync state, also when the sweep or the read
    back after eviction failed; a relay whose stored coverage cannot be read, at start or in that read back, gets none
    and is noted.
- M2b-6c: any restore-then-resolve probe or simulation case must pin the saved row until the first touch or scroll (the probe's R6 pick and the container's restored reference differ until then). The real-data workload's relaunch pins the restored post (not the R6 pick) through a top insert and resolves until the first touch, and the gate's relaunch step judges every presented sample against the saved post (see "Reading position and unread badge").
- M2b-6c: a future "jump to post" must not use a holding restore (`requestRestore(_:holdsPosition: false)`). Jump to newest uses a restore that holds nothing.
- M2b-6a/M4: a mute that arrives while a top insert is held must also dim the held rows (confirmed in the spike: the held rows stay undimmed). Done in M2b-6a: rows by a muted author are dimmed when they are inserted (`MomentumInsertHoldTests.muteWhileAnInsertIsHeldDimsTheHeldRows`).
- M2b-6a: a gap load must keep the anchored post within 1 pt for every on-screen gap position. When the post below the gap is the anchor, it stays; when the R6 anchor is above the gap, it stays and the rows below may move down, as the gap row decision below allows. Today the newly filled rows are measured against a different reference than the one the batch holds (up to 424 pt in the spike; already on main before M2b-1a). Fix with a simulation sweep over gap positions, ahead of gap load-more on real data in M2b-6c. Done in M2b-6a: the rows a batch inserts are measured against the post it holds; `GapLoadSweepTests` sweeps the post below the gap from -60 to 700 pt over seeds 1-5 at rest, during a drag and at a momentum release.
- M2b-6a: the `gate-local` probe step gets a `wrongPick` negative control, so a harness jump that holds the restored reference cannot blind the static phases again. Done in M2b-6a: `TimelineProbeUITests.testWrongPickFailsStaticPhases`.
- M2b-6a: the soak can fail falsely when the momentum hold defers every height change of a run; make its "growth applied while scrolling" requirement robust to that. Done in M2b-6a: the first frame of every drag also enqueues one growth of a visible row, which applies under the finger.
- M2b-6c: "N new" falls as the user reads up, built together with the UX-2 unread badge from one count source (decided 2026-12-08 in M2b-6a). Both come from the read marker (see "Reading position and unread badge").
- M2b-6c: when the gap row itself is the R6 anchor, the partly visible post above the gap must stay; loads come from the newer side and go above the gap row (decided 2026-12-08 in M2b-6a). A load's batches name the gap row, and the list keeps the row above it in place (see "Gap load"); a container test with crafted data fails the `gapRowHeld` mutant.
- M2b-6b: `TimelineSource` carries real author identities (pubkeys) for the pill avatars and a diagnostics id that is not the synthetic seed; `refresh()` gets a "still refreshing" signal so a real fetch keeps the control spinning; the R11 and hold owner is extracted from the `TimelineStore` extensions so a real source reuses it instead of copying it (decided 2026-12-08 in M2b-6a). Done in M2b-6b: `TimelineChangeOwner` holds the held changes, the waiting late changes and "N new" for any source; the pill takes author identities (an author number or a public key); the diagnostics log is named by the source; `isRefreshing` keeps the control spinning while a fetch runs.
- M2b-6b: a deletion of a post that is still inside a waiting late insert removes it from that insert's payload instead of being dropped (with real identities, a kind 5 can follow its kind 1 from a slower relay). Done in M2b-6b for the home source: a waiting late insert carries one post, and a deletion of it ends the insert; a deletion of a post in a held top insert leaves the post out.
- M2b-6b/M2b-6c: a waiting late insert positioned below a gap row that a gap load fills is placed by the real source's sort order (below the last filled row), not retargeted above the fill. Today it is retargeted to the nearest surviving row above, which is right for removals only. Done in M2b-6b for the home source: every tick, a waiting insert is placed below the shown row right above where its order puts it; waiting late inserts also stay placed by order through a gap load on real data, checked in every frame of the real-data workload's gap loads.
- Gate tooling, before the M2b-6b gate (adopted: owner approval 2026-12-08; done in the gate tooling change): a late UIKit pan begin becomes a capped inconclusive interaction, at most one per `gate-local` run. It qualifies only when touches were delivered, frames were on time, no batch applied and no row moved between touch-down and pan begin, and the content follows once the pan begins. The gate summary counts them and fails the run if more than one occurs. In M2b-6a it is a failure: gate run 1 failed this way on one fling, run 2 passed. Implemented as the judge's `latePanBegin` inconclusive (`LatePanBegin`), repeated like other inconclusive interactions. The conditions show that nothing in the app changed and that frames were on time between touch-down and pan begin; they do not show that UIKit was the cause. As implemented: no store batch at all, content-only resolves included, from the commit before the touch-down through the pan's sample; that commit is the frame right before the first sample, on time; the pan began at most 15 frames (250 ms at 60 Hz) after the finger passed the pan hysteresis, and longer stays a failure; the content follows in at least 3 finger-down samples after the pan's sample; the phase has no other failure and no other inconclusive reason. The strict checker re-derives these from the dumps of every attempt of the candidate run and of every attempt the probe tests' reports state as a late pan begin (a stated one that cannot be re-derived fails the run), and fails a late pan begin that does not qualify; the gate summary prints "Late pan begins (inconclusive, max 1): N" with the seed, step, attempt and pan delay in frames of each.
- Gate on two simulators: `make gate-local` with `GATE_DESTINATION_B` runs the same steps split over two simulators
  (both given by `id=`, and different), by step rather than by seed. The app is built once for testing on the first, and
  a failed build stops the gate before any step; then, at the same time and without building, the first simulator runs
  the probe and the soak, and the second the candidate, its strict checker, the home replay and its strict checker, as
  the mode selects them, each in the order of the gate on one simulator. Every step still runs after a failure; the
  steps are listed, and the gate fails, as on one simulator (a step a simulator did not record a result for is listed as
  failed); an interrupt or a termination stops the steps on both simulators, and no later step starts; one gate folder
  and one summary, which names both simulators and their steps, and the diagnostics of each simulator in a folder of its
  own. The seeds, checkers, retries, thresholds and verdicts do not change; measured on two simulators, the steps'
  durations, results and deviations stayed within the spread of runs on one. By step, because the probe is the longest
  step and cannot be split by seed (a split by seed would run it on both simulators), and the candidate and home reports
  then stay whole, so nothing but the step list is merged; splitting the home seeds over both simulators would save
  about two minutes more at the cost of a merged report. It takes about 21 minutes instead of about 38. Memory, not CPU,
  is the limit: with two simulators about 17 of 18 GB were in use, with some swapping, while the CPU was under half busy
  after the start; nothing else heavy runs during a gate.

### Outside design note (checked 2026-12-08)

The owner shared an outside design note on relay transport and sync. Its points were checked against this decision. None of them changes a decided item.

- Already covered:
  - Backoff with jitter (Transport: 1 s to 30 s, ±20 %, reset only after a healthy connection). The note's 60 s cap is not adopted; 30 s stays.
  - Drop detection. The note pings after about 30 s of silence and drops the socket when no frame arrives within about 10 s. This decision keeps a 120 s ping with a timeout, a ping at once whenever the socket may be dead ("Transport"), and the EOSE idle timeout on relay progress. The shorter interval is not adopted: it costs battery and radio wake-ups, and the pings at once already cover the moments when a socket is most likely dead.
  - Network path change. The note drops every socket and reconnects at once. This decision retries a waiting connection at once, starts a running attempt anew and asks an open socket for a sign of life instead of dropping it, so a socket that survived the change is kept. Coming back to the foreground with a network connects at once; it does not wait out a backoff from before the background.
  - Watermark with a `since` margin. Coverage per relay, author and filter shape, with a 60 s overlap for the live `since`, is the same idea per author.
  - A long absence fetches only the newest page and leaves the rest as a gap row (S2). Reaching the page limit is a gap, not an automatic deep fetch.
- Not adopted:
  - A background grace period (10-20 s) before closing sockets. "Everything closes on background" is decided. A grace period would need a background task. Proposed for the owner with a device measurement, together with the lifecycle device check (M2b-5c).
  - Resolving profiles, reactions and zaps for visible rows only, after scrolling stops. Resolves for rows within a few screens are prefetched, and every height change waits during momentum (Hold, TL-1). Waiting for scrolling to stop would resolve rows while they are on screen, which means more visible growth. M2b fetches no reaction or zap counts; when they come, they use the same resolver rules and reserved slots. The resolvers start only pictures and profiles while the list moves, and at rest they cover the rows within two screens, not only the visible ones (see "Resolvers").
- Later milestones (notes for their briefs, not decided here):
  - NIP-77 beyond the daily look: collect the needed ids from all relays first, then fetch each body once in batches; detect support from NIP-11 and NEG-ERR, cache "unsupported" with a TTL, and fall back to REQ for that sync.
  - Posting in M3: a persistent outbox queue per event and relay, with state, retries and expiry, and a "sending" mark.
- A shared core in another language is not adopted: the core stays pure Swift (R1, R2).

### Not adopted

- Holding a row until its parent, quote or repost target resolves: the fixed placeholder and resolver prefetch reach the same goal (owner decision 2026-12-07, repost placeholder); a repost's target that arrives later grows its row as a declared change ("Reposts").
- Drawing a repost's target straight from the event in the repost's content: it goes through the same checks as one from a relay and into the store, and the row reads the stored target by id ("Reposts").
- Merging a repost with another row that shows the same note: each row keeps its own place in the order it was posted ("Reposts").
- Verifying only a sample of events.
- Choosing a media box, or a link card's aspect, from the cached image size: a size the timeline learned when the
  picture loaded, kept with the account, does choose them (a cached picture can be evicted, reloaded or decoded for
  another use, and a box must measure the same each time).
- Random relay choice; connecting to every relay of every follow without a budget; leaving anchoring to a library or to corrections after rendering; evaluating mutes while drawing a row; sharing sockets across accounts (D17 stays per account).

## M2b breakdown

Each step is one pull request (or a few), with the deterministic CI tier green. Every step that touches the timeline runs `make gate-local` 20/20 under the strict checker, puts the summary in the pull request, and quotes the owner requirement above.

| Step | Content | Exit |
| --- | --- | --- |
| M2b-0 | This record and the plan changes | merged by the owner |
| M2b-0u | Proposals for the owner on what M2b shows: gap row look and load direction, position indicator, "N new"/"N more" indicator, pull-to-refresh, npub entry screen, profile and thread layouts, default tabs | owner answers; needed before M2b-6c and M2b-7 |
| M2b-1 | `NostrKit` (event with raw JSON, id, tags, filters and local matching, NIP-19, NIP-21, NIP-10, NIP-18, NIP-30, NIP-36, NIP-92 imeta, message codec for NIP-01/42/67 and the NIP-77 messages) and `NostrCrypto` verification (BIP-340); a test-only signer with throwaway keys derived from a seed, outside the app product, for synthetic signed fixtures; the R12 scrub check in CI with a sample it must reject; the Linux CI job with the package manifest leaving Apple-only targets out of Linux builds and a pinned Swift toolchain | BIP-340 vectors (including the failing ones) and NIP-19 vectors; malformed input never crashes; the same vectors pass on macOS and Linux |
| M2b-1a | Anchor rule R6 in the picker, container, probe, simulation and restore; the hold extended to top inserts and gap loads | one simulation and probe case per R6 failure case (tall post with a sliver of the next row, top row scrolled almost past; no later row visible in the simulation only); while the list decelerates, data inserts, removes or resizes no row except an older page appended below the last row; a mutant that does not hold inserts fails; `gate-local` 20/20 |
| M2b-2 | `RelayCore` machines, `FakeRelay`, the store protocols and the world loop with an in-memory store, seeded scenarios; the AUTH state machine | over 20 seeds: `max_subscriptions` never exceeded; no range is marked complete while the fake relay still holds unfetched events in it (silent cap; a second above the cap stays partial); backoff resets only after a healthy connection; one-shot and live requests never share a REQ; AUTH only after a refusal and never to a relay without permission; NOTICE handled; the same seed gives the same message log |
| M2b-3 | `RelayPool` shell (URLSession transport, NIP-11, ping, lifecycle and path inputs); local live relay probe; hand-written trace replay | fake-transport and replay tests in CI; live probe in the local tier |
| M2b-4 | `Store` (GRDB: schema, ingest with dedupe and batch verify, batched writes, filter shapes and coverage, kind 5 kept, retention hook) implementing the store protocols | in-memory database tests; the conformance suite against both stores |
| M2b-5 | `SyncCore`/`Sync` and the read-only account: entry screen for an npub or a NIP-05 address (lookup with redirects refused), kind 3 follows, kind 10002 routes, outbox budget, live and backfill, coverage and gaps, resume (S2); a minimal relay diagnostics list (authors without a usable route, share of follows covered); relay budget and bootstrap relays stored as settings with their defaults; relay budget measured locally (S1) | world-loop scenarios; live probe locally |
| M2b-6a | Container on a `TimelineSource` protocol with a row model not tied to synthetic events; the R11 policy, pull-to-refresh and the "N new"/"N more" indicator; mid-list insert and removal workloads in the simulation and `gate-local` | simulation cases: an on-screen insert or removal waits (also between a partly visible top row and the anchor, and after a fling stops), applies when its position leaves the screen, on pull-to-refresh and on the indicator tap, and an off-screen one applies at once within 1 pt; `gate-local` 20/20 on the synthetic source |
| M2b-6b | `Timeline` materializer on real data; layout policy on real events; deletions (kind 5) removed under R11; a real-data workload from the world loop in the simulation, and a `gate-local` mode that feeds the container from the fake relay pipeline | 1 pt and hold invariants with the real-data workload; `gate-local` 20/20 in both modes |
| M2b-6c | Resume position (UX-2) and gap load-more (UX-3) on real data | V1-2 and V1-7 in the simulation; `gate-local` 20/20 in both modes |
| M2b-R | `Resolvers`: kind 0, NIP-05 verification for the badge (redirects refused), avatar and image cache, NIP-30 emoji images, link previews, all inside reserved boxes | unit tests; a layout test per resolver that growth never exceeds the reserved size; `gate-local` 20/20 |
| Content rows 1 | Rows size to their content ("Content-sized rows"): a resolve that changes a row's layout declares its height change, compensated, held during momentum; the link card sizes to its page's preview and its picture | `OpenGraph` and layout tests; a layout test per link resolver that the change is declared; the workload's growth requirements and the `linkGrowthUndeclared`, `linkGrowthIgnoresHold` and `growthUncompensated` mutants; the replay's link pages; `gate-local` 20/20 |
| Content rows 2 | Media sized to content ("Content-sized rows", "Media boxes"): a single picture at its `dim` or its loaded picture's aspect up to a cap height, declared; grids by count and orientation with ALT, tall and "+N" badges; the full-screen viewer, an overlay opened by buttons ("Media viewer") | `HomeMediaLayout` and media view tests at three widths and two Dynamic Type sizes; a layout test per media resolver that a learned size is declared and a box never takes its size from the cache; the workloads' media growth requirements and the `mediaGrowthUndeclared`, `mediaGrowthIgnoresHold` and media-only `growthUncompensated` mutants; the replay's picture sizes; a UI test that the viewer leaves the list in place; `gate-local` 20/20 |
| Content rows 3 | Reposts ("Reposts"): a strip with the reposter and the repost's time, the stored target drawn as a full post, a fixed placeholder until it is stored; its arrival, its layout changes and its deletion declared; the world plan's reposts of notes only a lookup stores; the replay's looked-up notes (`lookedUp`) | `HomeRepostLayoutTests` at three widths and two Dynamic Type sizes; the source's declared-change tests; the simulation's end space and tall-target cases; the workloads' repost growth requirements and the `repostGrowthUndeclared`, `repostGrowthIgnoresHold` and repost-only `growthUncompensated` mutants; a bad trace failing at open; `gate-local` 20/20 |
| Content rows 4 | Quote cards ("Quote cards (Content rows 4)"): a card sized to its note, its author line with `@handle`, six lines of text, media at the card's width, a nested quote as one line, a content warning revealed by a tap; the note's arrival, its picture's size, its deletion and the reveal declared; the world plan's quoted notes under a warning, with a picture without `dim` and over six lines | `HomeQuoteCardLayoutTests` at three widths and two Dynamic Type sizes; the resolver table; `HomeQuoteSourceTests`; `QuoteGrowthTests` with mutants; the workload's quote growth and reveal requirements and mutants; the replay's quote growths, its tap on a covered card when one shows, and the strict checker's `quoteGrown` and `quoteRevealed` checks; `gate-local` 20/20 |
| M2b-7 | Profiles, threads (NIP-10), NIP-05 badge, reorderable tabs (UX-6, iOS 26 `TabView` customization first), minimal settings screens for the relay budget and bootstrap relays; in two steps, M2b-7a (tabs in a fixed order, settings) and M2b-7b (profiles, threads, the badge; see "Tabs and settings (M2b-7a)"); reordering comes later as the app's own order editor, with the Mentions, DMs and Search tabs, one order for the whole app (owner's decision) | unit and simulation tests in CI; UI tests locally; `gate-local` 20/20; a decision record if UIKit is needed |
| M2b-P | The shared content parser (`ContentParser`): parts with ranges, the composer's tags, `HomeText` and the emoji runs on it, the caps (see "Content parser (M2b-P)") | parser and composer tests on Linux and macOS, a differential test where only the listed rows change; `gate-local` 20/20 |
| M2b-L | Home from the stored discovery snapshot at launch, discovery in the background, swap of a newer result, rebuilt once Home is off screen or at the next pull (see "Launch from the stored discovery snapshot (M2b-L)") | Sync tests on fake I/O; the swap simulation with its mutants; UI tests locally; `gate-local` 20/20 |
| M2c | NIP-77, mobile data mode, own-relays mode | same store with and without NIP-77 in world-loop scenarios |

V1-1 (cold start and hitches on the owner's iPhone) is measured by hand when M2b closes, not per pull request.

Dependencies, recorded with each change in its own pull request (plan section 12): `swift-secp256k1` and `swift-crypto` (M2b-1), GRDB.swift (M2b-4).

## Consequences

- The deterministic tier grows with the core: every new state machine is tested with explicit times, and multi-component behaviour in the world loop; nothing in CI waits on wall time.
- A Linux job joins CI. It covers only the pure targets; the package manifest leaves the Apple-only targets out of Linux builds.
- The timeline container gains two behaviours before it takes real data (M2b-1a, M2b-6a): the R6 anchor rule and the extended hold, then the R11 policy. Each changes the probe, the simulation and `gate-local` in the same pull request.
- Relay behaviour that the plan treated as reliable is not: EOSE does not mean complete, NIP-11 does not tell NIP-77 support, and relays answer unknown messages with a NOTICE. The design assumes neither.
