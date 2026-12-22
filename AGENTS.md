# AGENTS.md

The entry point for anyone, person or coding agent, starting work on this repository. Code, comments, docs, commits
and pull requests are in English.

Astrenza is a [Nostr](https://nostr.com) client for iPhone (iOS 26 and later, SwiftUI first, Swift 6 with complete
strict concurrency), MIT licensed. Today it opens a read-only account (an npub or a NIP-05 address) and shows its home
timeline from real relays. Start with [README.md](README.md) (build, signing), then the parts of
[docs/plan/v1-plan.md](docs/plan/v1-plan.md) and [docs/decisions/](docs/decisions/) that your change touches. Where a
decision and the plan differ, the decision wins.

## Structure

The app project `Astrenza.xcodeproj` and one local package, `Packages/AstrenzaKit`. The package splits every decision
from every side effect: pure cores are sans-I/O state machines (`(state, input, now) -> (state, [command])`), and thin
actor shells own the sockets, the database and the timers, feed inputs in arrival order and run the commands.

| Layer | Targets | Notes |
| --- | --- | --- |
| Pure cores | `AstrenzaCore`, `NostrKit` (types, codecs, NIP-19), `NostrCrypto` (event ids, BIP-340 verify), `RelayCore` (connection, REQ planning, paging, AUTH), `StoreCore` (store protocols, in-memory store), `SyncCore` (routes, outbox plan, coverage, gaps, resume, query pagers), `HomeTimeline` (home rows from stored events), `ContentParser` (a note's content split once into parts; a draft's tags), `ResolverCore` (resolver scheduling, NIP-05 verdicts, Open Graph), `TimelineRows` (row ids, resolve state, synthetic rows; `TimelineSpikeKit` re-exports it), `TimelineSources` (the app's timeline logic without UIKit or SwiftUI: the source protocol and row model, the change owner and hold types, the home and profile sources with their gaps, unread count, reading position and link memory) | Foundation, Dispatch, Synchronization, Observation and the two crypto packages only. Also built and tested on Linux, where an Apple-only import fails |
| Shells | `RelayPool` (around `RelayCore`: URLSession WebSockets, NIP-11, timers), `Store` (GRDB, implements the `StoreCore` protocols), `Sync` (`SyncCore` and discovery over `RelayPool` and `Store`, query streams, NIP-05 lookups, settings), `HTTPFetch` (`PublicHTTPSLoader`: every load from an untrusted URL, avatars, NIP-05 and NIP-11 included; image thumbnails), `Resolvers` (runs the resolver jobs; picture cache, link pages) | Apple-only |
| Test and debug only | `NostrTestSupport` (throwaway-key signer), `FakeRelay` (in-memory relay with faults), `RelayWorld` (deterministic world loop), `DebugTimelineWorld` (the three above plus the home world and the trace recorder), `StoreConformance`, `RelayPoolTestSupport` | The app target never links them; only the test bundles link `DebugTimelineWorld` |
| Timeline spike and tools | `TimelineSpikeKit` (the shared anchor picker `AnchorPicker`, synthetic scenarios, fling judge), `spike-rejudge`, `relay-probe`, `sync-probe` | Not built on Linux. The app links `TimelineSpikeKit` (its judges and scenarios compile only in debug builds); the three tools run on macOS |

The app (`Astrenza/`) links every library above except the test and debug ones:

- `Account/`: app model, account entry, `AccountSession` and `AccountSync` (runs `Sync`), Home, profile, settings, diagnostics.
- `Timeline/Collection/`: the timeline list, a `UICollectionView` container (`TimelineStackLayout`,
  `CollectionTimelineController`: anchor, hold, prefetch, refresh) with SwiftUI cells; `Timeline/Row/`: the rows and
  `TimelineLayoutPolicy`; `Timeline/Home/`: the home model over `TimelineSources`' `HomeTimelineSource`, its frames
  (`HomeSourceHost.display()`), the stored reading position, the gap row; `Timeline/Profile/`: a profile's model and
  rows (its lists are the home source over one author, with its header and end row); `Timeline/`: the synthetic
  `TimelineStore` and its `TimelineMutation`.
- `Timeline/Harness/`, `Timeline/Probe/`: the spike harness, the anchor probe and the home replay, started by launch
  arguments (`TimelineSpikeConfiguration.swift`, `HomeReplayConfiguration.swift`). They, `Timeline/Naive/`,
  `Timeline/SwiftUI/` (the other lists the spike compared; the naive one is the probe's negative control) and the
  spike screen are Debug only: the Release configuration excludes their sources (`EXCLUDED_SOURCE_FILE_NAMES`), and
  the list's mutant and diagnostics arguments are read only under `#if DEBUG`. The synthetic `TimelineStore` still
  compiles into Release, unreachable. The fixture account the UI tests use is `#if DEBUG`.

Tests: `Packages/AstrenzaKit/Tests/` (one target per module, world-loop scenarios, hand-written relay traces in
`RelayPoolTests/Traces`), `AstrenzaTests/` (app unit tests, including the frame-stepped container simulation in
`Timeline/Simulation` and the home workload in `Timeline/Home`), `AstrenzaUITests/` (screen tests and the live probe),
`scripts/` (gate runner, strict checkers, release symbol check, fixture scrub; tests in `scripts/tests`).

## Decisions and plan

- [v1-plan.md](docs/plan/v1-plan.md): scope, architecture, the SwiftUI/UIKit line, TL-1 (section 4.5), working
  agreements.
- [0001](docs/decisions/0001-timeline-row-stability-spike.md): the timeline list is a `UICollectionView` container
  with offset compensation and SwiftUI cells (the SwiftUI lists failed anchoring), the momentum hold, how the probe
  judges, the three test tiers.
- [0002](docs/decisions/0002-m2b-core-sync-and-timeline-policies.md): core layering, the Linux job, synthetic data;
  transport, AUTH, sync, coverage, gaps, outbox and bootstrap relays; the timeline rules (R6, R11, hold, removed
  anchor, gap load), home on real data, reading position; the debug harness boundary.
- [0003](docs/decisions/0003-crypto-dependencies.md): swift-secp256k1 and swift-crypto for `NostrCrypto`, pins,
  version policy, event id serialization.
- [0004](docs/decisions/0004-grdb.md): GRDB for `Store`, version policy, schema changes after release.
- [0005](docs/decisions/0005-state-timeline-definitions-and-query-layer.md): state lives only in the store and in
  per-screen windows; a timeline is a definition (source, predicate, order, live or bounded) read by one materializer;
  mutes are negated predicates at read time; restore is an anchor plus a window read; the requirements for the
  local-first query layer.

A new dependency or a new use of UIKit gets a record in `docs/decisions/`. A change to a decided rule updates its
document in the same pull request.

## Where to write what

| Place | What it says |
| --- | --- |
| Code | How |
| Tests | What is protected. The test name states the behaviour (`theSurvivorOfARemovedAnchoredRowTakesItsPlace`) |
| Commit message | Why the change was made |
| Comment | Why not: the alternative a reader would expect, and why it was rejected (a hidden constraint, a relay's or UIKit's behaviour) |

- Do not comment what the code already says; use names and types.
- No review ids, finding ids, issue numbers, milestone status or history in comments, tests or docs; they belong in
  the commit message and the pull request.
- The repository is public: no local paths, host names, IP addresses, simulator ids, team ids, secrets or real
  accounts anywhere, commits and pull requests included.

## Verify

```sh
make lint                       # SwiftLint and swift-format, both strict (make format applies fixes)
make test-scripts               # checker, gate summary, release symbol check and fixture scrub tests
make test-package               # swift test in Packages/AstrenzaKit (macOS); a warning fails it
make build                      # app for the simulator, signing off
make test-app TEST_ONLY=AstrenzaTests                       # app unit tests, as CI runs them
make test-app TEST_ONLY=AstrenzaUITests/HomeTimelineUITests # one UI test class; TEST_SKIP excludes one
make check                      # while working: lint, package tests, app unit tests without the timeline suites
make test-timeline              # the timeline suites make check leaves out
make test-app-ci-runtime TEST_ONLY=AstrenzaTests/HomeWorkloadTests  # on CI's iOS 26.5 and iPhone model
make test-ui                    # all UI tests (screen tests and the live probe)
make check-release-symbols                                  # Release app names no test/debug module (simulator)
make check-release-symbols DESTINATION='generic/platform=iOS'   # the same for a device build
python3 scripts/scrub_fixtures.py                           # committed test data is synthetic (also in test-scripts)
make gate-local DESTINATION='platform=iOS Simulator,id=<UDID>'  # the live timeline gate, local only
make gate-local DESTINATION='platform=iOS Simulator,id=<UDID A>' GATE_DESTINATION_B='platform=iOS Simulator,id=<UDID B>'
                                # the same gate, split over two simulators
```

The simulator defaults to `platform=iOS Simulator,name=iPhone 17,OS=26.5`; override it with `DESTINATION`.

`make check` is a local loop only. It leaves out the eight suites that take most of an app test run
(`TIMELINE_SUITES` in the Makefile), so before a pull request run the full `make test-app TEST_ONLY=AstrenzaTests`
(or `make check` and `make test-timeline`), as CI does. `make test-app-ci-runtime` reproduces a failure that only
CI's text layout shows: it runs on an existing iPhone 17 Pro simulator on iOS 26.5 (what CI picks) and, when there is
none, fails and prints the `xcrun simctl create` command for one.

`make gate-local` (`GATE_MODE=synthetic`, `real` or `both`, the default; `GATE_SEEDS=1-20`, `GATE_IMPL=collection`)
runs every step even after one fails and prints a summary (also `DerivedData/LocalGate/summary.md`). Every pull
request that touches the timeline pastes it. Synthetic: the candidate UI test over the seeds with a cold restore per
seed, the strict checker, the probe controls (negative control, static scenario, fault matrix, restore control). Real:
each seed's world-loop trace replayed into the home timeline, the strict checker; its last step first taps the unread
badge, so it starts with every post read, then taps the scan row from the upper half with nothing between the tap and
its read, and fails unless the upper-half exception kept the row below it (the unread range after an exception is
judged by the package and simulation tests, not by the gate). Every mode also runs the smoothness soak. It proves, on
that simulator, that the read post stays within 1 pt
through resolves, inserts, removals, gap loads, drags and flings, that held changes apply when the momentum ends, and
that restore lands exactly. The strict checker judges every drag and fling again from the raw samples, and every fill
that took the upper-half exception from its tap token and the raw samples between the two tick times. An inconclusive attempt is repeated, a failure never:
at most three attempts count, and one inconclusive for a touch gap before the lift does not (never a pass), six in
all; a failed run is fixed and run again in full, never passed by dropping seeds or loosening a checker.

With `GATE_DESTINATION_B`, a second simulator (both given by `id=`, and different), the same steps run split over the
two by step, not by seed: the app is built once for testing, then the probe and the soak run on `DESTINATION` while the
candidate, the strict checker, the home replay and its strict checker run on `GATE_DESTINATION_B`, at the same time and
without building; each simulator runs its steps in the usual order, every step runs after a failure, and there is one
`GATE_DIR` and one summary, which names both simulators and their steps. It takes about 21 minutes instead of about 38,
with the same seeds, checkers, retries and verdicts. By step, because the probe is the longest step and cannot be split
by seed (a split by seed would run it on both simulators), and the candidate and home reports then stay whole, with
nothing to merge. An interrupt (Ctrl-C) stops the steps on both simulators, and no later step starts. Memory, not CPU,
is the limit: two simulators kept about 17 of 18 GB in use, with some swapping, so run nothing else heavy during a gate.

Live probes against public relays are local only, read-only and small: `make probe-relays`, and
`PROBE_ACCOUNT=<npub or name@domain> make probe-sync` (the account is never printed or committed).

CI ([.github/workflows/ci.yml](.github/workflows/ci.yml)) runs only deterministic checks, on pull requests and `main`:
on Linux, `make lint` with SwiftLint's official image and the Linux job's Swift image (its swift-format), both pinned by
digest; on macOS runners (the newest Xcode 27 if installed, else the newest Xcode there, older than a current local
setup; an iPhone on the newest iOS 26 runtime) one job runs `make test-package`, `make test-scripts` (they build the
macOS-only `spike-rejudge` and use Xcode's tools) and `make check-release-symbols` (simulator only), and three jobs run
the app unit tests in parallel, `make test-app-shard SHARD=container|gap-replay|rest`, each after
`make resolve-packages` with retries; on Linux, `swift test` of the pure targets. The shards are named once in the
Makefile and `rest` runs every suite the others do not, so a new suite needs no CI change; a new shard goes into the CI
matrix too (the script tests compare them). There is no separate build step: each shard's test action builds the Debug
app. The required `Build and test` check needs all of these jobs, lint included, and passes only when all of them
passed. Hosted macOS runners are sometimes short, and a job no runner picks up within about 15 minutes is cancelled with
a "not acquired" annotation, which fails the check without testing anything: a second workflow
([.github/workflows/ci-rerun.yml](.github/workflows/ci-rerun.yml), deciding with `scripts/ci_rerun.py`) reruns the
failed jobs of a run when every one of them was never acquired, at most twice per run, and never a run with a failed
step, a timeout or a cancellation by a newer push. It runs from `main` only, and never runs a pull request's code. A
pull request into `main` that changes only documentation (`docs/`, or Markdown outside the code folders;
`scripts/ci_changes.py`) runs lint only, and the check passes when lint passed and the other jobs were skipped; pushes
to `main` and pull requests into other branches run everything. No UI test, `gate-local`, device symbol check or probe
runs in CI: `gate-local` measures live frame timing, which differs between runners. Smoothness and fling feel are
checked by hand on a device.

## Pitfalls

### Timeline rows change height after they are shown (TL-1)

The owner's requirement, verbatim:

> HARD requirement: timeline rows change height after async resolve. Owner, with emphasis: in the previous attempt this failed 10+ times. Timeline row heights change after the row is shown, because data resolves later (author profile/name/avatar, NIP-05, custom emoji, images and video, link previews, quoted/referenced notes, reactions/zap counts, mute evaluation). Treat this as a first-class architecture concern, not polish. Required in the plan and proven early: (a) layout policy that reserves space up front where possible (fixed avatar/name line; media boxes sized from NIP-92 imeta dim or a fixed aspect before load; fixed-height link-preview and quote placeholders) and states which parts can still grow; (b) scroll anchoring: when any row above or inside the viewport changes height, the post the user is reading must not move (and reading-position restore must land exactly); also while new posts are inserted at the top and during gap load-more; (c) batching of resolves so heights settle without visible jumping or scroll stutter. (d) A spike milestone BEFORE feature work: a timeline prototype with synthetic delayed resolves (random delays, random height growth, inserts at top) plus an automated check that the anchored post stays within 1pt and scrolling stays smooth. Evaluate SwiftUI (ScrollView/List with scrollPosition anchoring) against UICollectionView with offset compensation in this spike; if SwiftUI cannot pass, that is the justified UIKit exception the owner allowed.

Every change that moves rows goes through the container's batches. The rules (details in 0001 and 0002):

- **Rows size to their content** (owner decision 2026-12-14, 0002 "Content-sized rows"). What is known when a row is
  first measured is in that measure. A resolve that changes a shown row's height changes its layout
  (`HomeRowLayout`) and is declared in the batch that applies it (`heightChanges[row] = nil`), measured and compensated
  in that update, and held during a momentum like every height change. Every other resolve draws inside the sizes the
  row has: text never rewraps (inline mentions and custom emoji are fixed-size images, because equal-width text still
  broke lines differently), and a picture loading never resizes a box except as a declared layout change. Today the
  link card (its page's preview, then its picture's size) and a single picture without `imeta dim` (its picture's size
  once loaded, kept for the session, never read from the picture cache) size to what resolves; a picture with `dim`, a
  video and a grid keep the size the event gives at the first measure, media under a content warning stay under its
  one cover, and a quote card sizes to the note it draws (0002 "Quote cards"): one fixed line until the note is
  stored, then its author line, its text up to six lines, its media and the line of its own quote, or under a content
  warning one fixed line until a tap reveals the note. A repost draws a strip of one
  fixed line (the reposter and the repost's time), then its stored target as a full post, or a fixed placeholder until
  it is stored (0002 "Reposts"): the target's arrival, its layout changes and its deletion are declared changes of the
  repost's row. A Dynamic Type or width change and a user-started expand are declared, compensated changes as before.
- **Resolvers keep the height or declare the change.** A profile, a NIP-05 verdict, a picture, a custom emoji, and a
  change between the states of a quote's small card or of a repost's placeholder (loading, deleted, an unsupported
  kind, not found, failed, and mobile data mode's load button in the slot each reserves) change what a row draws, never
  its size; a link page and its picture's size change the link card's layout, the size a single picture without `dim`
  learns from its picture changes its media box's layout, a reposted note stored or deleted after it showed changes
  what the repost draws under its strip, and a quoted note stored or deleted after it showed, its picture's learned
  size and a tap's reveal change the quote card's layout, declared. No fetch
  is made only to learn a size. No resolver job starts while the list moves. A new resolver gets a case in `HomeResolverLayoutTests` (it keeps the height to the pixel, or its
  layout changes and the timeline declares it) and a path in the home workload's scripted resolvers; one that changes
  height also gets a path in the home replay (`HomeReplayPreviews`), so the gate's real-data mode grows real rows.
- **Compensate in the same update.** A height change, insert or removal above or inside the viewport carries its
  offset compensation in the same layout update, because a correction one frame later is a visible jump.
- **The anchor is R6; use `AnchorPicker.topAnchor`, never a local rule.** The row at the top edge stays the anchor
  while more than half of it is visible (of its own height or of the screen's), else the next visible row. "First
  row that starts on screen" moves a tall post when a sliver of the next row shows; "first visible row" moves the
  post being read when a row scrolled almost past grows. After a restore the restored row, not the R6 pick, is kept
  until the first touch or scroll (`compensationReference()`). The probe follows the same rule: at a batch that
  changes the height of the row it pinned, it judges the row R6 named before the batch (`AnchorHandoff`, 0001). One
  exception, the upper-half exception (below and 0002 "Gap load"): it keeps a load row's lower neighbour instead.
- **R11: nothing on screen moves without a user action.** A late insert (between shown posts) or a removal whose
  position is on screen waits until it is off screen, a pull to refresh or a tap on the indicator (except the load
  that fills a profile list showing no post, 0002 "Profiles"). A post newer than every shown post is a top insert: it
  applies at once above the anchor, compensated, even at the very top.
- **A pull to refresh ends after what it brought has applied** (`hasUnappliedChanges`, 0002 "Home"). Its posts land
  while the control is open, above the post the pull left one band below the ruler, compensated; the control then
  ends away from the list's top and moves nothing. Ended at the top with posts still to apply, UIKit takes the offset
  back to the top over the batch's compensation and the post being read moves down. A refresh that brings nothing
  ends at the top, and UIKit closes the band: the hold below keeps what arrives meanwhile. So does a control that ends
  with part of its band shown (a scroll or rows shorter than the band left it): the hold is decided from the content's
  top once the end removed the band's inset, never from the top with the band; only a list at or below the content's
  top has no return to wait for.
- **Hold during momentum.** While the list decelerates, height changes (a resolve's declared growth included, with
  everything its post gets meanwhile), top inserts, gap loads and R11 changes wait, then apply, compensated, in one
  batch when it stops or a touch begins (an R11 change still on screen keeps waiting). The same holds while the band of
  a refresh control that ended with it shown, whole or in part, closes (`MomentumLatch.beginClosing()`), until the
  return to the top ended and no finger is on the list: UIKit's own return (the control ended at rest, or a finger
  lifted above the top) ends with `scrollViewDidEndScrollingAnimation` and sets every frame's offset from where it
  started, over any compensation, so the offset alone does not end it; a bounce still running (the control ended
  during the pull's bounce, or the lift's bounce) ends with `scrollViewDidEndDecelerating`; and a list that has rested
  for `closingSettlePolls` frames ends it whatever UIKit reported. A finger on the list keeps the closing until the
  lift.
  Otherwise, during a drag a declared growth applies at once, compensated (`HomeTimelineSource.growthWaits` is the one place that says when growth waits). Not held: an older page appended below the last row, and a row's first measurement just before it
  scrolls into view (`ensureMeasured()`), which must have its height before it shows. The decision is latched per
  momentum (and per closing band): deciding per frame releases held growth mid-fling, which stutters.
- **A removed anchor is replaced in place.** The next surviving row below takes the removed row's top, unless no
  post is left below and the nearest post above would end at or above the ruler where the rows then stand (with no
  row between them: the removed top is at or above the ruler), or every row left below would end at or above the ruler
  there (a closed window's gap row, a profile's end row): then the nearest post above takes the ruler and those rows
  follow it, or with no post above the first of them does. When posts are left below but none would reach below the
  ruler there while the rows below them would, the post left nearest the ruler takes it. With none below, the nearest row above takes the removed
  row's top, or the ruler when it would end above the ruler there; when that row is a gap row and the removed top is
  at or above the ruler, the nearest post above takes the ruler. "At or above" allows the picker's tolerance (float
  noise). A row stays on screen, a post where one is left; keeping the survivor at its own position can push it off
  screen.
- **The end of a list keeps the post too.** When a change leaves less content below the screen's top than the screen
  shows (a row shrinking or rows removed near the end), the container adds the shortfall as end space below the last
  row in the same update; without it UIKit clamps the offset and every row on screen moves down. The end space is no
  row, and it shrinks only to what the offset still needs (a scroll back up, content below growing, an older page), so
  its going moves nothing; not while the list decelerates, but when the momentum ends or a touch begins. A restore past
  the end of shorter content gets it too; a list shorter than the screen gets none at its top. It never keeps a
  placement that shows no post: every change and every restore is checked against the heights it measured, at the
  offset UIKit holds (rounded to the pixel grid, with a bars' inset that need not be on it), and where every post would
  end at or above the ruler (a survivor that shrinks with the removal or after it, a post less than half a pixel on
  screen after the inset changes), the last post takes the ruler in the same update. One whole pixel stays exact; no
  larger tolerance, which would reject placements that show on the grid.
- **A gap load keeps the post above the gap; an older end keeps the post below the row.** When the anchor is the gap
  row being filled, the nearest row above it stays and the loaded posts push the gap row down; holding the gap row
  moves the post being read. A load row's tap loads the end its place names (`LoadEnd.at` beside the R6 picker, never
  a local rule: the row's midpoint strictly above the middle of the area between the insets is the older end, at or
  below it the newer end; a profile's rows load the newer end, `acceptsOlderEnd(for:)`). A gap row's older end loads
  a slice of the row's own span (an hour to a day) from the gap's oldest end, and its posts wait and apply in one batch
  with the row's new state when the fill ended (held during momentum), never as relays answer; when the row being
  filled with its older end is the anchor, its lower neighbour stays (taken before the removed-anchor rule, since the
  scan row and a gap row often leave in that batch) and the loaded posts push the row up. Any other anchor stays as
  usual, except under the upper-half exception (0002 "Gap load"), the one exception to R6: an older-end tap on a home
  load row creates the list's tap token, and every event after it that changes the reader's place (a touch, a drag, a
  deceleration, a scripted scroll, a scroll-to-top tap, a restore, a jump, a tap on the unread badge or the pill, a
  foreign offset or inset change, a rebuild, a layout reset, leaving the screen, another load-row tap) ends it through
  `endTapToken` with its `TapTokenEnd`; the list's own compensation never does, nor the tap's own touch; its fill ends
  it without a reason. An overlay's tap goes through the list, never straight to the source, or the token outlives it.
  While it holds, the batch the source applies with that fill alone, labelled with the token, keeps the row's lower
  neighbour when it shows and unread posts would not lie on both sides of the reader there
  (`unreadOnBothSides(keeping:)`), and the row and everything above it move up; else the usual rule. The counts, the
  scan row and the gap rows in the fill's place change in that batch, never while the fill waits. From any scan read's
  answer until its posts land, judge what the reader sees or has read by `shownSpan`, never by the materializer's
  cursors: they move at the answer, while the scan row still hides the posts. Never the newer
  end, a held fill or a profile. A touch shorter
  than a tick that does not scroll is not seen. With a span, a gap row shows only where it overlaps a loaded stretch,
  clipped at the top stretch's lower edge, one row for a hole across the span; the span's posts are the scan row's. An
  older-end load that reaches a clipped row's oldest end moves that row there in its own batch, under the row's next id
  (a batch never removes and inserts one id); until then it sorts where it shows, and in the tick that applies the
  fill it leaves before anything lands (`settleScanFill`). Rows stay in order after every tick (every insert is a
  binary search over them): a row's sort key never moves past a shown row while it stands where it was, so the scan
  row sorts right above the lower stretch's upper read cursor, which no load or merge moves past a shown row.
- **Restore before reporting the reading position,** and before the first presented frame: a report from the
  unrestored list overwrites the saved one. The relaunch reads a window around the saved post (0005 section 6: 100 at
  and below it, 500 above, and when those are cut the newest 100 with the scan row between, its posts counted, never
  incremented), so the saved post shows wherever it lies; the span's unread posts count in the badge.
  A fill that kept the row below its posts is no scroll: the report after it names the kept row, whose place decides
  which end of the unread range moves (0002, "Reading position"), never the post read last. A gap row or a post whose deletion waits is not savable: save the nearest
  post below it (else above) at its current layout offset, or at the ruler where none of it shows there; a post the
  list holds (restored, then shrunk above the ruler) is saved at the ruler too, while the list keeps holding it. A
  relaunch restore whose post would not show at its saved offset (on the pixel grid) puts it at the ruler before the
  first frame, and the list holds and reports that place.
  A fallback (the saved post is not shown, so another post takes its place) is placed and reported like any restore
  but neither saved nor read until the user acts (a touch, a scroll while tracking or decelerating, a scroll-to-top
  tap, the badge's tap, a gap row's tap); an inset change, a scripted scroll, a rebuild or restart (also of a list
  never shown, and one whose first page cannot be read) and the removal of its row keep the original saved, and the
  read marker and the unread range, with the side the reader enters the range from (0002, "Reading position").
- **Keep UIKit's content size in step.** After a full height reset UIKit keeps the old `contentSize` until its next
  layout pass and clamps the offset into it, so a commit reports the layout's height minus the height UIKit holds:
  what it last read from `collectionViewContentSize` plus the adjustments reported since. Never
  `collectionView.contentSize`: right after `performBatchUpdates` UIKit already holds the new height while that
  property still reads the old one, so the difference counts the batch twice and clamps the offset.
- **Invalidate every index the layout handed out,** not only those near the visible bounds: UIKit keeps cached
  attributes of far items and draws them at stale positions after a scroll back.
- **No undeclared height change.** A batch that updates a row without declaring a height change marks it stale for a
  compensated re-measure, and the workloads fail on any such change; the height cache stays pixel-exact, since float
  noise becomes a one-pixel change outside any batch.
- **Key caches of drawn content by what they draw,** not by an identity that can draw differently.
- **No gesture APIs anywhere in the app outside `Timeline/Probe`:** recognizers, `.onTapGesture`, `.gesture`,
  `.contextMenu`, `.swipeActions`, drag and drop, and views that bring their own (`.textSelection`, a `ScrollView`
  other than the naive list, `VideoPlayer`, `UITextView`). They can hold the list's pan back and look like a late
  UIKit pan begin. `scripts/tests/test_gesture_sources.py` fails on them (the app and `TimelineSources`). A media box
  opens the full-screen viewer through a plain `Button`; the viewer is an overlay above the tabs, not a cover, so the
  list stays mounted and opening or closing it sends nothing to the source.
- **Do not swap the container for a SwiftUI list** without passing the probe: ScrollView and List failed anchoring and
  stalled after height changes (0001).

### Tests

The testing rule, verbatim:

> "a test that is flaky depending on performance is not a test. CI = deterministic only; local simulator = live probes; device = smoothness by hand."

- Deterministic tests never wait on wall time. Time is an input, multi-component scenarios run in the world loop,
  quiescence is explicit, and a hang fails at a generous cap. That cap is `hangCap`, 20 minutes, defined once per test
  target and the only time limit (`scripts/tests/test_hang_cap.py`): Swift Testing counts a limit from the run's
  start, waiting for a thread or the main actor included, so a tighter one fails on runner speed.
- Iterate in a stable order wherever a result is compared: `Set` and `Dictionary` order changes between runs.
- Pass only on what the test sets up. CI's older Xcode and runtime are stricter on actor isolation (check what a
  nonisolated test touches) and lay text out differently. Pick rows from the live list (for example the current R6
  anchor), never by a seed's fixed frame or index; set up a seeded exercise's precondition and assert that it ran.
- A regression test must fail on the code before the fix. The simulation and the checkers keep mutants (uncompensated,
  per-frame hold, stale anchor, ...) that must fail; a new rule gets one.

### Build and environment

- **Signing only through `Config/Local.xcconfig`** (git-ignored). A team set in Xcode's Signing & Capabilities tab
  lands in `project.pbxproj`; never commit a team or a profile. `make` and CI build with signing off.
- **One DerivedData per workspace, reused** (`make` uses `./DerivedData`); each fresh one costs several GB. After a
  branch switch, a build that fails in code you did not touch has stale module products: delete that DerivedData once
  and rebuild.
- **A global git `core.fsmonitor` can hang the SwiftPM checkouts of a fresh build.** Turn it off for the command:
  `GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.fsmonitor GIT_CONFIG_VALUE_0=false make build`.
- **`make -n gate-local` is no dry run.** Its recipe names `$(MAKE)`, so make executes it even with `-n`, and the
  script clears the make flags and starts the gate. (`make -n test-ui` recurses but stays dry.) Read the Makefile
  instead.
- **The app target never links a test or debug module,** in any configuration. `#if DEBUG` alone is not a boundary,
  because Swift type metadata keeps a linked module alive through dead stripping. `make check-release-symbols`
  searches the Release app bundle (file bytes and names, `nm` and `otool` of every Mach-O slice) and the app target's
  link file lists for `NostrTestSupport`, `FakeRelay`, `RelayWorld` and `DebugTimelineWorld`, and for the spike
  harness, probe and home replay names, and fails closed when it cannot inspect them in full. Release leaves out the
  sources its `EXCLUDED_SOURCE_FILE_NAMES` names (`Timeline/Harness`, `Timeline/Probe`, `Timeline/Naive`,
  `Timeline/SwiftUI`, `TimelineSpikeScreen`, `TimelineListView`, `TimelineImplementation`, `HomeReplayFeed`); in the
  other app sources only `DEBUG` reads the launch arguments of the list's mutants and diagnostics log (their types and
  logging code still compile into Release and stay off there) and compiles the measurement check, the fixture account
  and the synthetic store's growth gate; in `TimelineSpikeKit`, which the app links, every file but the three kept in
  Release (the anchor picker with `RowFrame` and `ProbeViewport`, `ResolveCoalescer`, `SyntheticTimeline`) is wholly
  `#if DEBUG`: the probe's judges, samples and results, the decay calibration and the spike scenarios (the rows it
  re-exports from `TimelineRows` ship whole). Harness code goes in an excluded file (`Timeline/Harness`, `Timeline/Probe` or
  a file the Release `EXCLUDED_SOURCE_FILE_NAMES` names). A script test derives the names and fails when the check
  misses one: every top-level type and file name of the excluded sources; every key longer than 15 bytes they read
  with `forKey:` (a string literal without escapes or interpolation, dots allowed, or a `let` constant set to one) or
  as a `"-Name"` literal, and every such key the `#if DEBUG` code of the other app sources (`TimelineSources`'
  included) reads; every top-level type of the `#if DEBUG` files of `TimelineSpikeKit` but `LateChange` (a word of the
  product's mangled late change names).
  It also fails when a key is read through another name or an interpolated literal (outside the exclusions, unless the
  test lists it as made at run time), when a long key read outside `#if DEBUG` is not listed in the test as a Release
  key, when a `TimelineSpikeKit` file is neither wholly `#if DEBUG` nor one of the three or the first file by name is
  not one of the three (the Release debug map names the module after it), and when an app source outside the exclusions
  has `Spike`, `Probe`, `Replay` or `Harness` in its file name or in a type it declares. Not derived: a key a call
  makes, a key of at most 15 bytes (a Swift small string; the check finds the type that reads it) and the types the
  `#if DEBUG` code of other app sources declares; harness code outside the exclusions named otherwise is not detected.
  A pass does not show that no harness code reaches the app under another name.

### Nostr and relays

- **Old relay lists live inside kind 3 contents.** Use them when an author has no usable kind 10002 (one whose relays
  are all unusable counts as absent): the entries with `write` true (missing flags mean read and write), URLs
  normalised and validated, malformed content ignored.
- **Index relays are never a read route** (purplepag.es, directory.yabu.me; any spelling, compared by host). They hold
  relay lists, not notes. Heavy fetching from one can get the client blocked: keep live probes small.
- **Addresses and numbers from the network are untrusted.** Relay URLs, NIP-05 domains and image URLs pass the
  public-host rule (`RouteDiscovery.usableRelay`, `isPublicHost`): no IP literal, `localhost` or local-use name.
  Everything fetched over HTTP from such a name (NIP-05 and NIP-11 documents, avatars, images) goes through
  `PublicHTTPSLoader`, never `AsyncImage` or a shared session: it also resolves the name and refuses it when any
  address is not public (`HostAddress.isPublic`), and refuses every redirect. The connection resolves the name again,
  so a name whose answer changes in between (DNS rebinding) is a known limit. Relay sockets check the name only and
  refuse every redirect of the upgrade (a relay that redirects does not connect); a `ws` relay gets no NIP-11 document
  (HTTPS only). A relay's or an event's numbers (`created_at`, limits) never trap: saturate or reject them.
- **AUTH (NIP-42).** Answer only after a relay refuses with `auth-required`, never on a challenge alone. Verify the
  signed AUTH event's id and signature, not only its pubkey. A read-only account cannot authenticate: relays that
  require AUTH to read are skipped and listed in diagnostics.
- **No signer is wired to a session** until the "M3 entry blockers for signing" in 0002 are fixed and an independent
  check of the AUTH machine finds no blocking item.
- **Coverage claims only what the store holds.** Fewer events than `limit` does not prove a range complete: only a
  NIP-67 `finish` hint or paging that comes back empty twice does (0002). Coverage records only what pages that ended
  with EOSE showed and the store wrote (never after CLOSED or a timeout, never over a batch that failed to store or
  over evicted events). An event a relay showed that the store did not write keeps its second out of every later claim
  on that relay, whichever load makes it, until a write of it succeeds. A range cut short records at most the top it fetched and leaves the rest as a gap. After a
  resume page that recorded nothing up to its upper end, nothing newer is paged for that relay until the next resume:
  coverage there would make the next resume start above the hole and never fill it. A live stream records only the
  stretch every chunk was served without interruption, up to the overlap before the last message heard from the relay:
  never up to the moment a drop was noticed, a cancel or the background, since a socket can die silently a ping
  interval earlier; and only above coverage the relay's pages already reached, never above a resume that is queued,
  still paging or cut short, an interruption or an unstored event, for the same reason as a resume page.
  The query layer's ranges claim through the same recorder under the same rules, and retention waits for them too, and
  the end of Home's slices page as gap fills under them (0002, "End slices"): asked slices are ranges, never a floor. A
  recorded shape covers a read only if it implies it: a recorded tag, kinds or authors the read lacks never cover it.
- **The automatic backfill runs only on a free path and never on a gap row on screen.** After a return it loads the
  gap rows of the 24 hours before it, up to 1,000 posts per absence (the time since the previous return; an older
  absence keeps what is left of its own bound, and loads only inside the 24 hours before this return; older parts stay
  gap rows for a tap), with normal pages; never on an expensive or constrained path
  or in mobile data mode, and it gives way to a tapped gap, a slice of the end that sends and a pull. The end's slices
  are a second automatic load, with their own guardrails (0002, "End slices"): a slice never waits beside a load the
  user asked for or a retention and never makes one wait; when one starts on a relay it needs, or runs there when it
  would send, the slice stops, keeping what its answered pages proved, and ends busy. The list tells the sync which gap
  rows are on screen (`gapsOnScreenChanged`); what the backfill brings is late inserts, never a user's load, so R11 and
  the hold apply to it (0002, "Backfill after an absence").
- **A one-slot relay** (`max_subscriptions` 1) runs the live stream and the resume's pages through the same slot. Never
  assume a stream goes out while a fetch runs; a slot frees only after CLOSE.
- **NIP-11 is a hint.** `supported_nips` can be wrong, and limits are also learned from refusals.
- **Compare ids, tag values and identifiers by UTF-8 bytes.** Swift's `String ==` treats canonically equivalent
  strings (NFC and NFD) as equal, so two distinct `d` tags would collide.
- **An id counts as seen only after its signature verifies,** or a forged copy that arrives first drops the genuine
  event.
- **Actors are re-entrant at every `await`.** After one, check that the run, session, socket or signer is still
  current (`stopped`, generations) before acting, or a late answer acts on a stopped sync or a replaced socket.

### Test data and traces

- **Synthetic data only:** throwaway `TestSigner` identities, synthetic re-signed content, example-domain or bootstrap
  relay URLs. Never a real account, key, public key or follow graph, not even in a commit message or a probe's
  output. `scripts/scrub_fixtures.py` fails on anything else.
- **Know which traces are recorded.** The relay traces in `RelayPoolTests/Traces` are hand-written; never capture one
  from a relay. `Tests/Fixtures/RecordedTraces` holds probe samples recorded from a synthetic run. The home replay
  traces are recorded by the UI test runner from the seeded world loop at run time and never committed.
- **The replay trace is plain data, checked before playback.** `HomeReplayFeed.open` checks the size, seed, times and
  gaps and verifies every event before any phase runs; a bad trace is a set-up problem, never a trap, because a trap
  ends the debug process without a report. A new trace field gets its check there.
