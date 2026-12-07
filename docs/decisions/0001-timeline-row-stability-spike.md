# 0001: Timeline row-stability spike (M1)

Status: accepted (owner decision 2026-12-07). The timeline list uses the UICollectionView container with the momentum hold, the justified UIKit exception of plan 4.3; cells stay SwiftUI. The strict gate is not yet green: three review items stay open and are the first M2 work (see "Decision").
Date: 2026-12-07. Milestone M1, plan section 4.5 (d).

## Owner requirement (verbatim)

> HARD requirement: timeline rows change height after async resolve. Owner, with emphasis: in the previous attempt this failed 10+ times. Timeline row heights change after the row is shown, because data resolves later (author profile/name/avatar, NIP-05, custom emoji, images and video, link previews, quoted/referenced notes, reactions/zap counts, mute evaluation). Treat this as a first-class architecture concern, not polish. Required in the plan and proven early: (a) layout policy that reserves space up front where possible (fixed avatar/name line; media boxes sized from NIP-92 imeta dim or a fixed aspect before load; fixed-height link-preview and quote placeholders) and states which parts can still grow; (b) scroll anchoring: when any row above or inside the viewport changes height, the post the user is reading must not move (and reading-position restore must land exactly); also while new posts are inserted at the top and during gap load-more; (c) batching of resolves so heights settle without visible jumping or scroll stutter. (d) A spike milestone BEFORE feature work: a timeline prototype with synthetic delayed resolves (random delays, random height growth, inserts at top) plus an automated check that the anchored post stays within 1pt and scrolling stays smooth. Evaluate SwiftUI (ScrollView/List with scrollPosition anchoring) against UICollectionView with offset compensation in this spike; if SwiftUI cannot pass, that is the justified UIKit exception the owner allowed.

## Decision

The owner chose option 1 of the final round on 2026-12-07:

- The timeline list is the `UICollectionView` container: a custom stack layout fed by measured heights, height-only changes applied through an invalidation context that carries the anchor compensation (`contentOffsetAdjustment`), structural changes compensated in the same update, SwiftUI cells through `UIHostingConfiguration`, and the momentum hold (growth of rows within 50 pt of the visible region waits while the list decelerates and applies, compensated, when it stops). This is the justified UIKit exception of plan 4.3; nothing else uses UIKit for this reason.
- The three blocking items of the final independent review stay open and are the first M2 work, before any timeline feature is built on the container:
  1. The fling judge still passes near-stalls next to a height change: a late frame that moves one pixel instead of holding still, and a stall two frames after the change (replays pass with 5.7-6.0 pt of lag).
  2. The strict report checker still accepts reports missing evidence the verdict used: fling samples without timestamps or row geometry and with gaps in the frame identities, secondary anchors without positions, a missing saved offset, and a restored row outside the viewport.
  3. The hold decides per frame from the row's current position, so held growth applies mid-deceleration once the row leaves the 50 pt band; it must latch until the deceleration ends, and the fling verdict must require that held growth was released within the phase.
- CI: the strict candidate gate (`Timeline candidate gate`, `TIMELINE_IMPL=collection`) keeps running on every pull request and push to `main`, as a tracked, known-failing job that does not block merges (`continue-on-error`); its smoothness soak step is non-blocking with it. A failing gate still shows as an error annotation on the run. It must be made blocking again (remove `continue-on-error`) in the change that fixes the three items, and must be green before timeline feature work builds on the container.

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

The probe reads each row's presented geometry in window coordinates after every Core Animation commit (never the scroll view's offset). It holds the top anchor (the first row whose top is at or below the ruler) and a secondary anchor, and fails a phase if the anchored post deviates by more than 1.0 pt on any sampled frame:

- idle, resolves, top inserts, gap load, expand, mute, Dynamic Type: the post must not move;
- scripted scroll: the post must move by exactly the requested deltas;
- real drags: the post must follow the finger;
- real flings: the post must follow the fitted deceleration curve. Late or skipped frames that the system causes on its own are tolerated inside a bounded envelope; a skipped frame right after a height change is never tolerated. An interaction that cannot be judged against an independent reference is repeated (up to 3 times, plus up to 3 more on CI when only runner frame drops were the cause) and otherwise fails the seed;
- relaunch restore: the first frame with content must show the saved post at its saved offset.

Evidence that the probe catches errors: the naive list fails by up to 842 pt; 17 deliberate faults (one-frame and permanent shifts at idle, at anchor handoff, at fling onset and mid-fling) are flagged; a list that first shows other content and then jumps to the saved post fails restore; two mutants of the UICollectionView list (compensation one frame late, compensation of 90 %) fail all 20 seeds by up to 640 and 712 pt.

The probe went through five independent reviews. The last one still lists three open items (see "Decision").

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

- Open review items: the three blocking items under "Final round" (stall rule limited to the frame right after a change, checker gaps, hold release condition).
- Release velocity is fitted from clean samples at the start of a fling. A small untagged offset near the lift, around one pixel, can look like real velocity.
- Coverage follows delivered display callbacks and commit witnesses; offscreen or duplicated markers can limit attribution.
- Equal seeds reproduce the planned workload, but which rows are visible when changes apply depends on the list and on retries. A green fling does not show that a visible-row hold was exercised and released.
- The hold's "visible" is the layout frame within 50 pt of the visible bounds, not the cells actually mounted on screen.
- The container's anchor reference (`currentReference()`) takes the next row by index when the row containing the ruler starts above it, even if that next row is below the viewport; a growth of the only visible row while parked mid-row would then move that row. The probe pins presented markers and would catch it, but no scenario exercises it yet: check it in M2.
- The strict checker requires strictly increasing frame identities, which rejects legitimate out-of-cycle commits sampled with the same update identity (a false rejection, not a false pass).
- Simulator numbers are smoke evidence; frame pacing on hosted CI runners is poor.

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

Next step: the owner chose option 1 on 2026-12-07 (see "Decision"). The options were:

1. Choose the UICollectionView container with the hold and make the three blocking review items the first M2 work item, with the strict gate green before timeline feature work builds on the container (chosen).
2. One more bounded spike round on the three items before deciding.
3. Re-plan, for example judging smoothness on a device first.
