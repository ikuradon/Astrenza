# 0001: Timeline row-stability spike (M1)

Status: open. Neither candidate passed the strict gate; the next step is an owner decision (options at the end).
Date: 2026-12-08. Milestone M1, plan section 4.5 (d).

## Owner requirement (verbatim)

> HARD requirement: timeline rows change height after async resolve. Owner, with emphasis: in the previous attempt this failed 10+ times. Timeline row heights change after the row is shown, because data resolves later (author profile/name/avatar, NIP-05, custom emoji, images and video, link previews, quoted/referenced notes, reactions/zap counts, mute evaluation). Treat this as a first-class architecture concern, not polish. Required in the plan and proven early: (a) layout policy that reserves space up front where possible (fixed avatar/name line; media boxes sized from NIP-92 imeta dim or a fixed aspect before load; fixed-height link-preview and quote placeholders) and states which parts can still grow; (b) scroll anchoring: when any row above or inside the viewport changes height, the post the user is reading must not move (and reading-position restore must land exactly); also while new posts are inserted at the top and during gap load-more; (c) batching of resolves so heights settle without visible jumping or scroll stutter. (d) A spike milestone BEFORE feature work: a timeline prototype with synthetic delayed resolves (random delays, random height growth, inserts at top) plus an automated check that the anchored post stays within 1pt and scrolling stays smooth. Evaluate SwiftUI (ScrollView/List with scrollPosition anchoring) against UICollectionView with offset compensation in this spike; if SwiftUI cannot pass, that is the justified UIKit exception the owner allowed.

## Summary

- Anchoring itself is solved in both a UICollectionView container and a custom SwiftUI layout: in every phase without a fling (resolves, unclamped growth, top inserts, gap load, expand, mute, Dynamic Type, scripted scroll, real drags) and in every cold relaunch restore, the anchored post moved by 0.000 pt.
- Flings decide the result. When a row changes height while the list decelerates, the scroll view sometimes skips one frame and then moves two frames' worth. The probe counts that as visible stutter (requirement c), and it fails both candidates:
  - pure SwiftUI `ScrollView`: after 65-87 % of height changes on CI (81-84 % locally), against 2-5 % of other frames;
  - `UICollectionView`: after 2.7 % (local) to 8.7 % (CI) of height changes, against 0.5-1.7 % of other frames, concentrated on rows that are visible while they grow (4 of 9 visible growths on CI, 3 of 66 off-screen).
- Decision rule (plan 4.5): neither passed, so the spike stops and the owner chooses the next step. The evidence favours the UICollectionView container: its stall is rarer, tied to one specific case (a visible row resizing mid-fling), and has a concrete fix to try; SwiftUI's is systemic.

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

The probe went through four independent reviews. The last one still lists two open items (see Known limits).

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

Seed 8 reproduces the failure deterministically (4.285 pt, locally and on CI): a visible row grows by 145 pt during deceleration, the compensation holds the post on that frame, and the next frame shows no scroll movement. The list does nothing in the stalled frame. Untested fix: apply the growth through a layout invalidation context with `contentOffsetAdjustment` instead of a full invalidation plus a separate `contentOffset` set; if that still skips, keep a visible growing row at its old height until the fling ends.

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

- Open review items: a skipped frame after a height change can still be tolerated if that frame is also slightly late (shown in a synthetic replay, not observed in a live run); the strict report check accepts reports whose restore sample recordings or anchor positions were removed (live runs always include them).
- Release velocity is fitted from clean samples at the start of a fling. A small untagged offset near the lift, around one pixel, can look like real velocity.
- Coverage follows delivered display callbacks and commit witnesses; offscreen or duplicated markers can limit attribution.
- Equal seeds reproduce the planned workload, but which rows are visible when changes apply depends on the list and on retries.
- Simulator numbers are smoke evidence; frame pacing on hosted CI runners is poor.

## Owner decisions

Spike defaults for items marked PROPOSED in plan 4.5:

| Item | Spike default | Recommendation |
| --- | --- | --- |
| Repost whose target is not stored yet | Fixed-height placeholder | Keep |
| Media without `dim` | 16:9 video, 4:3 image, aspect-fill | Keep |
| Gallery grid | 2:1 / 3:2 / 1:1 boxes by count | Keep, revisit with real content |
| New posts while at the top | Keep the anchor, show an "N new" pill | Keep |
| Mute added by the user | Dim in place, collapse on the next refresh | Keep |

Next step (open):

1. One bounded round on the UICollectionView container only: try the `contentOffsetAdjustment` fix for the visible-growth stall (seed 8 as the reproducer); if it still skips, hold a visible growing row at its old height until the fling ends (a behaviour choice); close the two open probe items; one independent review; then the same strict gate.
2. Accept the UICollectionView container now, record the fling stall and the open probe items as M2 work, and keep the gate as a tracked failure until fixed.
3. Re-plan, for example judging smoothness on a device first, because hosted simulators distort frame pacing.
