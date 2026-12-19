# 0001: Timeline row-stability spike (M1)

Status: accepted (owner decision 2026-12-07). The timeline list uses the UICollectionView container with the momentum hold, the justified UIKit exception of plan 4.3; cells stay SwiftUI. The three review items left open by M1 are fixed in M2, the hold covers all row growth while the list decelerates, and the timeline checks run in three tiers: deterministic in CI, the live probe locally before a pull request, smoothness on a device (see "M2"). Decision 0002 (2026-12-08) changes two points for M2b: the anchor rule (the open item on a tall row with a sliver of the next row, "Known limits of the probe") and the hold, which now also covers top inserts, gap loads and late inserts and removals.
Date: 2026-12-07. Milestones M1 and M2, plan section 4.5 (d).

## Owner requirement (verbatim)

> HARD requirement: timeline rows change height after async resolve. Owner, with emphasis: in the previous attempt this failed 10+ times. Timeline row heights change after the row is shown, because data resolves later (author profile/name/avatar, NIP-05, custom emoji, images and video, link previews, quoted/referenced notes, reactions/zap counts, mute evaluation). Treat this as a first-class architecture concern, not polish. Required in the plan and proven early: (a) layout policy that reserves space up front where possible (fixed avatar/name line; media boxes sized from NIP-92 imeta dim or a fixed aspect before load; fixed-height link-preview and quote placeholders) and states which parts can still grow; (b) scroll anchoring: when any row above or inside the viewport changes height, the post the user is reading must not move (and reading-position restore must land exactly); also while new posts are inserted at the top and during gap load-more; (c) batching of resolves so heights settle without visible jumping or scroll stutter. (d) A spike milestone BEFORE feature work: a timeline prototype with synthetic delayed resolves (random delays, random height growth, inserts at top) plus an automated check that the anchored post stays within 1pt and scrolling stays smooth. Evaluate SwiftUI (ScrollView/List with scrollPosition anchoring) against UICollectionView with offset compensation in this spike; if SwiftUI cannot pass, that is the justified UIKit exception the owner allowed.

## Decision

The owner chose option 1 of the final round on 2026-12-07:

- The timeline list is the `UICollectionView` container: a custom stack layout fed by measured heights, height-only changes applied through an invalidation context that carries the anchor compensation (`contentOffsetAdjustment`), structural changes compensated in the same update, SwiftUI cells through `UIHostingConfiguration`, and the momentum hold (growth of rows within 50 pt of the visible region waits while the list decelerates and applies, compensated, when it stops). This is the justified UIKit exception of plan 4.3; nothing else uses UIKit for this reason.
- The three blocking items of the final independent review stay open and are the first M2 work, before any timeline feature is built on the container:
  1. The fling judge still passes near-stalls next to a height change: a late frame that moves one pixel instead of holding still, and a stall two frames after the change (replays pass with 5.7-6.0 pt of lag).
  2. The strict report checker still accepts reports missing evidence the verdict used: fling samples without timestamps or row geometry and with gaps in the frame identities, secondary anchors without positions, a missing saved offset, and a restored row outside the viewport.
  3. The hold decides per frame from the row's current position, so held growth applies mid-deceleration once the row leaves the 50 pt band; it must latch until the deceleration ends, and the fling verdict must require that held growth was released within the phase.
- CI (M1 close): the strict candidate gate ran on every pull request as a tracked, known-failing, non-blocking job until the three items were fixed. Superseded in M2: CI runs deterministic checks only, and the live gate runs locally (see "M2").

## M2: review items fixed, hold for all rows, test tiers

The first M2 work fixed the three open review items, and two owner decisions (2026-12-07) changed the hold and where the checks run.

### The three review items

1. **Near-stalls after a height change.** The fling judge keeps a post-change window after every observed presentation change: from the next sample to the first clean on-time sample at or after the fourth sample after it. No sample in the window is excused by a late-frame or stall window, whatever the stall detector finds; each is judged against the fitted trajectory at its own timestamp (disturbed samples against the last clean state, without re-seeding), and more than 1.0 pt fails. A late frame whose content is on the trajectory at its timestamp still passes. Both review replays now fail (6.0 and 5.7 pt). A sweep of traces around a change (stall, one and two pixel near-stalls at one to four samples after it, on time and 4 to 17 ms late, at four speeds) checks that every trace that still passes stays within 1 pt plus one pixel of the clean trace, and that nothing the earlier rule failed now passes. Re-judging the recorded fling attempts of two CI runs and one local run (142 attempts) changed no failure into a pass.
2. **Incomplete evidence.** The strict checker re-judges every drag and fling from the dumped judge input with the shared Swift judge (`spike-rejudge`) instead of trusting the reported verdict, rejects non-finite numbers, and requires, for every dumped sample of a measured phase, a timestamp, rows with geometry, a top anchor that matches its row, and contiguous frame identities that match the counters; secondary anchors need a position and height that match their row; both checkpoints need an explicit offset and the restore is judged against the saved one; the restored row must be visible and inside the viewport. Each review replay is a fixture that fails; genuine complete reports still pass.
3. **Hold released mid-momentum.** The hold is decided per momentum: growth held once stays held until the list stops decelerating or a touch begins, and then applies in one compensated batch. Every full fling now injects a growth the hold must hold, and the fling verdict fails if held growth is released while the list decelerates or is still pending at the end of the phase (the phase waits up to 2 s for the release). The strict checker re-derives this from the report. A mutant with the old per-frame decision fails.

### Hold for all rows (owner decision)

The CI runs of the M1 container showed that growth of rows off screen above the anchor, applied mid-deceleration with correct compensation, is followed by a stall of the deceleration one to three frames later far more often than other frames (14.5 % against 4.6-7.5 % on the iOS 26 runner, 2.4 % against 1.3 % locally). The same growth applied when the list stops passes. The owner extended the hold to all row growth while the list decelerates. Rows scrolled into view mid-fling show their pre-growth state until the list stops; the anchor is unaffected. The hold covers every path that resizes a shown row: resolves, growth, user expands, and a Dynamic Type or width change (the rebuild waits for the stop and applies in the release frame). Rows measured for the first time (replacing their layout estimate before they are on screen) are not held, and top inserts and gap loads still apply compensated mid-deceleration (see the known limits). Each release is recorded with its items, the batch that applied them, the scroll state at the release and its reason, and the strict checker re-derives the hold verdict from that record and the samples.

### Test tiers (owner decision)

"A test that becomes flaky depending on performance is not a test." The live probe's verdict depends on the runner's frame timing (the iOS 26 CI runner hitched at 210-240 ms/s and dropped touch events), so it left CI:

| Tier | Runs | What |
| --- | --- | --- |
| CI, blocking | every pull request and push to `main` | lint; the strict checker's fixtures; the judges on synthetic and recorded traces (including the review replays and the near-stall sweep); app unit tests: layout policy, store batching, the hold, and a frame-stepped simulation of the real container (below) |
| Local simulator | before every pull request that touches the timeline (`make gate-local`), summary in the pull request | the seeded live probe over 20 seeds with real drags and flings, cold restores, the strict checker, the probe controls (negative control, fault matrix, restore control) and the soak smoke; an inconclusive interaction is repeated, a failure never (at most three attempts count, an attempt inconclusive for a touch gap before the lift does not, at most six in all); a late UIKit pan begin is inconclusive only under the gate-tooling rule of decision 0002, at most one per run |
| Owner's iPhone | manually, before the timeline milestones close | hitch ratio under 5 ms/s and fling feel |

The simulation hosts the real collection controller, layout and SwiftUI cells in a unit test and steps it frame by frame with a test clock: store ticks at given times, offsets set directly, the momentum state injected. Over seeds 1-20 it applies every workload of the synthetic scenario (resolves, unclamped growth, top inserts, gap load, expand, mute, Dynamic Type, scripted scroll, drags, fling frames, a long scroll back over rows that grew off screen, restore) and requires, once per frame, that the row the container keeps ends within 1 pt of where the frame's reference (R6's pick, or the restored row while a restore holds) was, moved only by the commanded scroll and the places the container's rules assign (the expected place passes from each kept row to the next through the layout each change meets, so a movement split between the steps of a frame adds up), that no row changes height while the list decelerates, and that held growth applies at the stop or touch. The late, 90 % and uncompensated compensation mutants and the per-frame hold mutant fail it.

### Product defects found in M2

- Stale layout attributes: the stack layout invalidated only items near the visible bounds on a height change, but UIKit keeps the attributes it was given, so a row that moved while far off screen was drawn at its old frame when the list scrolled back, and the read row jumped by the growth (315 pt in one seed) when a later batch refreshed it. The layout now invalidates every item it handed out that the change moves. Found by the simulation; the live scenario never scrolled back over such rows.
- Anchor on the ruler: a row whose top sat a fraction of a point above the ruler was not taken as the anchor, so its own growth moved it on screen. The anchor uses the shared picker's tolerance.
- Single tall row: when the row containing the ruler began above it, the anchor reference was the next row by index even if that row was below the viewport, so growth of the only visible row moved it by the full growth. The reference is now a row the shared picker sees. Found by the independent review.
- Expands and Dynamic Type or width changes were not held while the list decelerated (found by the review); the measure-ahead correction picked rows in set order, so the corrected frame could differ between runs (now ordered by distance from the visible rows, then layout index).
- Mention images were cached by synthetic author index across seeds, so a later seed's row could draw another seed's label and rewrap. The cache key is what is drawn. Announced growth is kept pixel exact in the height cache.

### Results

| | Result |
| --- | --- |
| CI, deterministic tier (iOS 26 runner) | green: 156 package tests (judges, review replays, near-stall sweep, recorded traces), 94 checker, hold and summary fixtures, 43 app unit tests including the container simulation over seeds 1-20, its mutants and the review's replays |
| Simulation repeatability | the suite gave identical per-seed output in 3 consecutive local runs |
| Local live gate (iOS 27.3 simulator) | strict checker PASS (re-judging every drag and fling): 20/20 seeds, 20/20 cold restores at 0.000 pt; fling max 0.782 pt, every other phase 0.000 pt; no interaction repeated; stall after a height change during a fling 0 of 20 (other frames 13 of 2,770); probe controls (negative control, fault matrix, restore control) and soak pass |
| Hold | 5-8 growth items held per fling and released at the stop with 0.00 pt anchor motion; the per-frame hold mutant fails live (seeds 3, 4, 15, 18) and in every simulated seed |
| Earlier CI failures | the iOS 26 CI failures of seeds 9 (2.65 pt, M1 final round), 11 and 18 were stalls after off-screen growth mid-deceleration, which the hold for all rows removes; seeds 17 and 20 of the last M1 CI run were runner input and frame pacing with no height change involved |

The fault-injection UI test flaked on CI when a cold launch left the naive list without its start row after the setup jump; a repeated setup jump now detours to the top first, and a fault launch with a setup error is repeated once (the repeat must be clean). It did not reproduce locally.

## Summary

- Anchoring itself is solved in both a UICollectionView container and a custom SwiftUI layout: in every phase without a fling (resolves, unclamped growth, top inserts, gap load, expand, mute, Dynamic Type, scripted scroll, real drags) and in every cold relaunch restore, the anchored post moved by 0.000 pt.
- Flings decide the result. When a row changes height while the list decelerates, the scroll view sometimes skips one frame and then moves two frames' worth. The probe counts that as visible stutter (requirement c), and it fails both candidates:
  - pure SwiftUI `ScrollView`: after 65-87 % of height changes on CI (81-84 % locally), against 2-5 % of other frames;
  - `UICollectionView`: after 2.7 % (local) to 8.7 % (CI) of height changes, against 0.5-1.7 % of other frames, concentrated on rows that are visible while they grow (4 of 9 visible growths on CI, 3 of 66 off-screen).
- Decision rule (plan 4.5): neither passed, so the spike stops and the owner chooses the next step. The evidence favours the UICollectionView container: its stall is rarer, tied to one specific case (a visible row resizing mid-fling), and has a concrete fix to try; SwiftUI's is systemic.
- Final round (UICollectionView only): `contentOffsetAdjustment` did not remove the stall; holding visible-row growth until the list stops did (local gate 19/20, the one failure unrelated to growth; CI 14/20 with one failure and five runner-caused inconclusives, and stalls after height changes still above the other frames on the iOS 26 runner). The independent review still found three blocking items, so the spike stopped again; the owner then chose the container (see "Decision").

## Final round (owner option 1)

The owner chose one final bounded round on the UICollectionView container: fix the stall after a visible row grows during deceleration with an invalidation context carrying `contentOffsetAdjustment`; if that does not clear it, hold visible-row growth while the list decelerates and apply it when the list stops (owner-approved fallback); close the two open probe items; one independent review; the same strict gate.

- Invalidation context with `contentOffsetAdjustment`: the compensation is applied inside the collection view's layout update, but the stall after a visible row grows stays. Local gate: 4 of the first 10 seeds failed (seeds 2, 4, 7, 8; 2.5-4.3 pt), each with no movement in the frame after a visible growth and a double step after it.
- Hold (fallback): while the collection view decelerates, growth of rows within 50 pt of the visible bounds waits in the store and applies, compensated, in the first frame the hold is released. With it, seeds 2, 4, 7 and 8 pass. Full gate:

| | Local (iOS 27.3) | CI (iOS 26) |
| --- | --- | --- |
| Strict gate (seeds passed) | 19/20 | 14/20 |
| Failure | seed 8: the content did not follow the finger before the lift (touch delivery, before any growth) | seed 9 fling 2.65 pt (not classified); seeds 3, 6, 7, 8, 19 inconclusive after retries (runner frame drops, touch gaps before the lift, an ambiguous stop) |
| Stall after a height change during a fling | 1 of 106 (vs 23 of 4,112 other frames) | 15 of 190 (vs 120 of 6,777), on a runner at about 210 ms/s of hitches |
| Cold relaunch restore | 20/20, 0.000 pt | 20/20 |

- Probe items: a stall right after a height change is no longer excused when its frame is also late, and the strict checker now re-judges the verdict from the dumped samples (frame identities, anchor geometry, static phases, and each cold restore against the checkpoint the probe saved).
- Independent review: CHANGES_REQUIRED, with three blocking items, so the round stops here (owner rule):
  1. Fling traces next to the replayed case still pass with 5.7-6.0 pt of lag: a late frame that moves one pixel instead of holding still, and a stall two frames after the height change. The stall rule only covers a stall in the frame right after the change.
  2. The strict checker can still pass reports whose evidence the verdict did not use: fling samples without timestamps or row geometry and with gaps in the frame identities, secondary anchors without positions, a missing saved offset, and a restored row outside the viewport.
  3. The hold decides per frame from the row's current position, so held growth applies mid-deceleration once the row leaves the 50 pt band (seen live in seed 3: a 299 pt growth applied while decelerating, correctly compensated). The fling verdict also does not require that held growth was released within the phase.

## What was built

- `TimelineSpikeKit` (Swift package): seeded synthetic timeline (10,000 events covering every late-growth case of 4.5 a), resolve schedules (0-3 s delays, policy-compliant resolves and deliberately unclamped growth of 20-300 pt), a per-frame resolve coalescer (4.5 c), scenario scripts and the deviation evaluator.
- App: `TimelineListView` with interchangeable implementations, `TimelineStore` (one batch per display frame), the shared `TimelineRowView` with reserved boxes (4.5 a), an anchor probe, a harness and a naive negative control.
- UI tests: negative control, static scenario with real drags and flings, live fault injection, cold relaunch restore per seed, the strict candidate gate and a smoothness soak.

## How the probe judges

The probe reads each row's presented geometry in window coordinates after every Core Animation commit (never the scroll view's offset). It holds the top anchor (rule R6 of decision 0002) and a secondary anchor, and fails a phase if the anchored post deviates by more than 1.0 pt on any sampled frame:

- idle, resolves, top inserts, gap load, expand, mute, Dynamic Type: the post must not move;
- scripted scroll: the post must move by exactly the requested deltas;
- real drags: the post must follow the finger;
- real flings: the post must follow the fitted deceleration curve. Before the lift it follows the finger. The curve starts at the last finger-locked sample, and its speed is fitted from UIKit's own first deceleration frames (the on-time samples of the first 200 ms after it, the onset span), each judged against it; the start is not fitted, since a fitted start would absorb a shift of the whole list in the first frame (the fault matrix's). From the second step on each step is judged frame to frame against the one before. Every sample is judged on the post itself, followed across handoffs by the anchor chain, so what the post did against the rows and what it did with the whole list count together against the one 1 pt threshold. At a handoff judged as an ordinary sample (outside a mutation window and the disturbed samples after a change) the chain measures the step on the post it hands over; the incoming post, where the probe saw it once in the sample before, is judged too: where its own step puts it, against the same reference as the chain at that sample (the frame-to-frame step, or the curve where the chain is judged on it), within the same 1 pt, an extra failure condition, so an incoming post that moves against the list cannot pass on the outgoing one. One comparison has an exception, the release credit. UIKit may apply its release a few milliseconds into the first frame, which leaves the first step short while every row moves with the post and the steps after it decay as usual; judged against that short step, the second step would read the shortfall as a jump. So the shortfall is added to the first step where it is the second step's per-frame reference, in the comparison of the sample two after the origin and nowhere else, once: after a broken chain the walk starts again and its next step is judged like a first step, without the credit. That sample's position on the fitted curve, and every other sample, are judged as without it. It is given only when the release explains the samples: the origin and the four samples after it lie in the onset span, the interval into the origin is on time, the four samples after it are on time and show no stall, mutation window or post-change sample (the origin itself is not checked for those), and every row seen once in two consecutive of them, the post being read and the outgoing and incoming posts of a handoff included, moved exactly as the post, so the post cannot move against the list there; the first step falls short of each of the next three steps decayed back to it, by amounts that agree within a pixel (1/3 pt); and the least of them, the credit, is at least 0.5 pt (pixel rounding alone shows at most 0.2 pt in the recorded flings) and at most what 3 ms cover at the fitted speed (the recorded release was 2.1 ms late, 2.6 ms of travel short). A jump of the post alone or with some rows, a first step caught up in the second, or a jump of the list in a later step gets no credit. The rows against each other are an extra failure condition, which fails a fling the post passes and never passes one it fails: over the whole fling, for every two rows the probe observes once in consecutive samples (every row on screen, and the cells the list keeps ready just off it), the measured gap between them must not range over more than 1 pt over their run of such samples. The lowest and the highest gap measured are compared directly, never a sum of steps, whose rounding would fail a change of exactly 1 pt. A pair is the same two rows throughout, across every handoff of the pin: the post being read is judged against each row around it, and the post a handoff hands over (already off screen) against each row it leaves, a move one frame before a handoff counts with the move at it, and the moves of two different posts never add up to a jump no row made. Outside a mutation window every observed row kept its gap to every other, to the last bit, in 3,145 recorded flings of local gates, the drag before the lift and every handoff included (the only exceptions were the fault matrix's own shifts of an incoming post, which fail); a window may move rows against each other (a batch that changes a height), so every run starts again after one, and a run ends where either row is not seen once; the post itself is judged through the window and its exit as above. A drag or fling sample that shows a row more than once is inconclusive: no rule can attribute that row's position there (no saved gate run showed one). Late or skipped frames that the system causes on its own are tolerated inside a bounded envelope; no sample in the window after a height change is tolerated that way: each is judged against the curve at its own timestamp (since M2). A fling also fails if growth the hold held is released while the list decelerates or is still pending at the end. An interaction that cannot be judged against an independent reference is repeated (`InteractionAttempts`: at most three attempts that count, and at most six in all; an attempt inconclusive for a touch gap before the lift, whatever else it lists, does not count and is never a pass; in M1 CI allowed 3 more when only runner frame drops were the cause) and otherwise fails the seed. A fling whose touches skipped a frame two or three frames before the lift (the finger record stands still for a frame while touching, then catches up; `FlingOnset.hasTouchGap`, from the finger record only) is such an interaction, never a pass: the scroll view's release velocity then does not come from the motion the probe saw, and its first deceleration step came out short of the steps after it. Only the start of the deceleration goes unjudged: the first step. The curve is seeded from the second step, from the samples alone, and the rest of the fling is judged frame to frame from the third sample after the origin on, so a failure there fails the fling. Until the seeded curve's velocity is measured over at least 50 ms of on-time samples, a late frame's or a stall's exit is not judged against the curve's trajectory (one pixel-aligned step is no reference) and re-seeds it. Since the M2b-6b gate tooling, a drag or fling whose content did not follow because the list's pan began late is such an interaction when the conditions of decision 0002 ("Recorded for later milestones", gate tooling) hold. The conditions show that nothing in the app changed (no store batch, no row movement) and that frames were on time between the touch-down and the pan begin; they do not prove that UIKit caused the delay, which is why one per `gate-local` run is allowed and a second fails it. The strict checker re-derives them from the dumps of every candidate attempt and of every probe-test attempt that states one (`LatePanBegin`, `scripts/spike-report.py`, `scripts/gate-summary.py`);
- relaunch restore: the first frame with content must show the saved post at its saved offset.

In scroll phases the probe hands the top anchor over (`AnchorHandoff`). It keeps the row it pinned until that row is seen outside the viewport by more than 2 pt, then pins the R6 anchor of the next sample; the judge measures that step on the old row, or on a row rigid with it. A batch that changes the pinned row's height (rows size to their content, decision 0002) also hands it over, at the sample that presents the batch, to the row R6 named in the sample before. The sample must show that: it presents a batch, the batch changed layout and tags the pinned row, the row is still in the store and is seen once in both samples, at heights that differ. A tag alone is no evidence, because the changed rows also hold inserts, removals and rows measured at an unchanged height. Once more than half of the pinned row has scrolled past the ruler, R6 names the row below it: the container keeps that row in place and the pinned row moves by its own growth, so judging the pinned row would fail a correct compensation. The step at that sample is measured on the new row and judged like any other; it needs no reference outside the batch, so the batch's mutation window does not make the handoff inconclusive, as it does any other handoff in a window; a handoff at a batch to any other row is an illegal repick. The old row is judged too: where the rows between it and the new one are rigid (the same store distance in both samples, none of them changed), the gap between the two must not change by more than the threshold; otherwise the handoff is inconclusive. The strict checker re-judges it the same way (`spike-rejudge`), whose verdict lists every handoff as allowed, at a batch or illegal; the hold check reads the anchor's travel across each handoff after a release the way that verdict classified it (from the new row at a batch, when the samples show the batch's evidence; from the old row, else the new one, at another allowed handoff) and reads no step across an illegal or unclassified one.

With every drag and fling the probe also records how the lift reached the list, from input and UIKit state only, never from the anchor or the content: when UIKit handled the end of the list's pan (`CACurrentMediaTime()` as the pan recognizer's action ran, `GestureRecord.panEndedTime`) and whether the list was already decelerating at the probe's first callback of the lift update, its display-link callback (`GestureRecord.listAtLiftUpdate`). The judge reports a fling's onset residual, the first deceleration sample against the fitted onset in the fling's direction (`onsetResidual` of the re-judge's verdict). No rule reads any of the three yet: a fling whose deceleration UIKit starts a few milliseconds late has a short first step that the samples alone cannot tell from a real jump at the lift (the fault matrix's 1.5 pt shift at the first step), so a rule waits for measured values. The strict checker and the gate summary print them per mode (`describe_lift_delivery` in `scripts/spike-report.py`): over every fling, earlier attempts included, the pan end minus the lift update's model time (min, median, 99th percentile, max), the flings not yet decelerating at that callback, and each fling whose onset residual lies below -0.5 pt. Reports without the fields load and summarise.

Evidence that the probe catches errors: the naive list fails by up to 842 pt; 17 deliberate faults (one-frame and permanent shifts at idle, at anchor handoff, at fling onset and mid-fling) are flagged; a list that first shows other content and then jumps to the saved post fails restore; two mutants of the UICollectionView list (compensation one frame late, compensation of 90 %) fail all 20 seeds by up to 640 and 712 pt.

The probe went through five independent reviews in M1; the last one left three open items, fixed in M2 (see "M2").

## Measurements

Local runs use the iOS 27.3 simulator; CI uses the iOS 26 simulator on hosted runners, which drop many frames (in-process hitch estimate about 210-225 ms/s during the gate). Each figure covers 20 seeds.

### UICollectionView container

Custom stack layout fed by measured heights (an offscreen hosting controller measures each row at the list width), SwiftUI cells via `UIHostingConfiguration`, and `contentOffset` compensation inside the same display-link tick as each batch.

| | Local | CI |
| --- | --- | --- |
| Strict gate (seeds passed) | 17/20 | 12/20 |
| Max deviation, every phase except fling | 0.000 pt | 0.000 pt |
| Fling failures | seeds 7, 8, 18 (2.72, 4.29, 3.22 pt) | seeds 1, 7, 8, 12, 14, 17 (1.78-5.67 pt); 2 inconclusive (runner) |
| Cold relaunch restore | 20/20 | 20/20 |
| Stall after a height change during a fling | 2.7 % (vs 0.5 % other frames) | 8.7 % (vs 1.7 %) |
| Mutants (late, 90 %) | fail 20/20 each | |
| Soak, in-process hitch estimate | 45.9 ms/s | 96.8 ms/s |

Seed 8 reproduces the failure deterministically (4.285 pt, locally and on CI): a visible row grows by 145 pt during deceleration, the compensation holds the post on that frame, and the next frame shows no scroll movement. The list does nothing in the stalled frame. Untested at the time (see "Final round" for the outcome): apply the growth through a layout invalidation context with `contentOffsetAdjustment` instead of a full invalidation plus a separate `contentOffset` set; if that still skips, keep a visible growing row at its old height until the fling ends.

### Pure SwiftUI

| Approach | Result |
| --- | --- |
| `ScrollView` + `LazyVStack` + `ScrollPosition` / `scrollTo(y:)` compensation | Fails anchoring: Dynamic Type 40-63 pt, top inserts lose the anchor, resolves up to 121 pt, gap load fails, restore shows other content first |
| `List` + `scrollPosition` | Fails anchoring: top inserts up to 659 pt, scripted scroll up to 698 pt, restore fails |
| Custom anchor-relative `Layout` in a `ScrollView`, changes applied at once | Every non-fling phase and every cold restore exact (0.000 pt); strict gate CI 0/20, local 2/20 |
| Same, height changes held back while the list decelerates | Strict gate CI 5/20, local 19/20 |

Holding changes back until the fling stops removes the skipped frame on iOS 27.3 but not on iOS 26. No SwiftUI API was found that re-places content during deceleration without it.

### Smoothness

The simulator only gives the signpost scroll duration (about 2.56-2.72 s per scripted iteration for every candidate) and an in-process hitch estimate. The less than 5 ms/s hitch requirement is asserted only on a device and has not been run on one yet.

## Layout policy (4.5 a)

A layout test renders rows at 320 and 393 pt widths and two Dynamic Type sizes and applies every policy-compliant resolve; the row height never changes (exact device pixels). Inline mentions had to become fixed-size inline images, because equal-width text still rewrapped lines. Cost: mentions need accessibility labels later.

## Known limits of the probe

- Release velocity is fitted from clean samples at the start of a fling. A small untagged offset near the lift, around one pixel, can look like real velocity.
- A shift of the whole list against the fling in the first deceleration step, then none, has the shape of a release UIKit applied late, and passes within the release credit's bounds (the steps after it agree within a pixel, at least 0.5 pt, at most 3 ms at the fitted speed) where the frame-to-frame rule alone would fail it. The samples cannot tell the two apart: on a recorded fling, 1.2 pt against the fling from the first step falls 0.96 to 1.13 pt short of each of the next three steps, and the recorded release 1.02 to 1.24 pt; a curve with a late start and a curve with a constant offset fit both equally (largest residual 0.096 and 0.097 pt for the shift, 0.170 and 0.172 pt for the release). The bounds keep the credit to that shape: below 0.5 pt pixel rounding alone could show it, and 3 ms is the recorded release's 2.6 ms of travel with a little room. In points the bound grows with the fling's speed: 0.9 to 1.6 pt at the gate's scripted flings (0.31 to 0.52 pt/ms), about 9 pt at 3 pt/ms, a speed the gate never scripts. A longer release still fails, unless the frame-to-frame rule passes it, as it does a shortfall up to about 1 pt. A shift of the whole list with the fling in the first step, by about what a late release left short, passes: it cancels the shortfall. The lift delivery records are meant to tell these apart.
- The rows of a fling are judged against each other only where the probe observes each once in both samples of a step: a row the list has no cell for is not judged. Inside a mutation window only the post is judged.
- After a touch skipped two or three frames before the lift, the first deceleration step is not judged, nor, until the seeded curve's velocity is measured, the exit of a late frame or a stall; when a late frame, stall, batch or handoff right after the first step delays the seed, the samples before it are not judged either. None of them counts as an excused sample.
- Coverage follows delivered display callbacks and commit witnesses; offscreen markers can limit attribution, and a duplicated one makes a drag or fling inconclusive.
- Equal seeds reproduce the planned workload, but which rows are visible when changes apply depends on the list and on retries. Since M2 every full fling injects a growth that the hold must hold and release in the phase, and the verdict requires it.
- Rows measured for the first time during an upward fling (past the prefetch range, toward newer posts) are compensated mid-deceleration: the anchor stays exact and no shown row changes height, but it is the change shape that preceded stalls on the M1 CI runner. Not held, because the row must be measured before it shows; to be measured on a device.
- Superseded in M2b-1a (decision 0002, "Hold"): top inserts and gap loads during a fling used to apply compensated mid-deceleration; they now wait with the held growth and apply in the release batch.
- The strict checker ties each hold release to the applied batch, the workload log and the requested hold exercise, and requires the exercised row to be seen growing at the release. Other released rows above the anchor are usually off screen at the release and are checked through the batch and the log only; an anchor jump at the release still fails through the anchor checks.
- Superseded in M2b-1a (decision 0002, rule R6): with a sliver of the next row visible below a tall post, the next row used to be the anchor, so growth of the tall post moved it; the row containing the ruler is now the anchor while more than half of it is visible.
- The strict checker requires strictly increasing and contiguous frame identities, which rejects legitimate out-of-cycle commits sampled with the same update identity (a false rejection, not a false pass; none occurred in the recorded runs).
- The deterministic simulation sets offsets and the momentum state itself; it cannot show how UIKit's own deceleration reacts to a change (the stall after a height change). Only the live probe and the device can.
- Simulator numbers are smoke evidence; frame pacing on hosted CI runners is poor, which is why the live probe left CI.

## Owner decisions

Decided by the owner on 2026-12-07 and recorded in plan 4.5:

| Item | Decision |
| --- | --- |
| Repost whose target is not stored yet | Fixed-height placeholder |
| Media without `dim` | 4:3 image, 16:9 video, aspect-fill |
| Gallery grid | 2:1 / 3:2 / 1:1 boxes by count (recheck with real content) |
| New posts while at the top | Keep the anchor, show an "N new" pill |
| Mute added by the user | Dim at once, collapse on the next refresh |
| Visible-row growth during a fling | Held until the list stops, then applied with compensation (spike fallback) |
| Any row growth during a fling (M2) | Held while the list decelerates, for all rows, and applied with compensation in the first frame after it stops or a touch begins; rows scrolled into view mid-fling show their pre-growth state until then |
| Where timeline checks run (M2) | CI: deterministic checks only, blocking. Local simulator: the seeded live probe, before every pull request that touches the timeline. Owner's iPhone: smoothness and fling feel. A check whose verdict depends on runner speed is not used as a CI test |

Next step: the owner chose option 1 on 2026-12-07 (see "Decision"). The options were:

1. Choose the UICollectionView container with the hold and make the three blocking review items the first M2 work item, with the strict gate green before timeline feature work builds on the container (chosen).
2. One more bounded spike round on the three items before deciding.
3. Re-plan, for example judging smoothness on a device first.
