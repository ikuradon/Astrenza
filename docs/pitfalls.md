# Pitfalls

Constraints learned the hard way, by area. Read the section your change touches, not the whole file. What the product
does is in [spec.md](spec.md), and it wins where the two differ. How much to test and when to run the live gate is in
[AGENTS.md](../AGENTS.md): where a paragraph here asks for a mutant, a replay path, a workload path or a gate run for
every change, AGENTS.md wins.

## Timeline rows change height after they are shown (TL-1)

The owner's requirement, verbatim:

> HARD requirement: timeline rows change height after async resolve. Owner, with emphasis: in the previous attempt this failed 10+ times. Timeline row heights change after the row is shown, because data resolves later (author profile/name/avatar, NIP-05, custom emoji, images and video, link previews, quoted/referenced notes, reactions/zap counts, mute evaluation). Treat this as a first-class architecture concern, not polish. Required in the plan and proven early: (a) layout policy that reserves space up front where possible (fixed avatar/name line; media boxes sized from NIP-92 imeta dim or a fixed aspect before load; fixed-height link-preview and quote placeholders) and states which parts can still grow; (b) scroll anchoring: when any row above or inside the viewport changes height, the post the user is reading must not move (and reading-position restore must land exactly); also while new posts are inserted at the top and during gap load-more; (c) batching of resolves so heights settle without visible jumping or scroll stutter. (d) A spike milestone BEFORE feature work: a timeline prototype with synthetic delayed resolves (random delays, random height growth, inserts at top) plus an automated check that the anchored post stays within 1pt and scrolling stays smooth. Evaluate SwiftUI (ScrollView/List with scrollPosition anchoring) against UICollectionView with offset compensation in this spike; if SwiftUI cannot pass, that is the justified UIKit exception the owner allowed.

Every change that moves rows goes through the container's batches. The rules (details in 0001 and 0002):

- **Rows size to their content** (owner decision 2026-12-14, 0002 "Content-sized rows"). What is known when a row is
  first measured is in that measure. A resolve that changes a shown row's height changes its layout (`HomeRowLayout`)
  and is declared in the batch that applies it (`heightChanges[row] = nil`), measured and compensated in that update,
  and held during a momentum like every height change. Every other resolve draws inside the sizes the row has: a
  custom emoji is a fixed-size image, loaded or not, so it never rewraps the text, and a picture loading never resizes
  a box except as a declared layout change. Today the names of the people a text mentions (`HomeRowLayout.mentions`:
  text, not a fixed-size image as in the synthetic rows, which could not be a link; the short key stands in until the
  profile is stored, and a newer profile's name waits for the next list, but a name the user gives somebody, and the
  planet's that "Show people as planets" gives everybody, shows at once), the link card (its page's preview, then its picture's size) and a single picture without `imeta
  dim` (the first size learned of it: from the user's preview server ahead, else from the picture once loaded; kept with
  the account, never read from the picture cache) size to what resolves; a picture with `dim`, a video and a grid keep
  the size the event gives at the first measure, media under a
  content warning stay under its one cover, and a quote card sizes to the note it draws (0002 "Quote cards"): one
  fixed line until the note is stored, then its author line, its text up to six lines, its media and the line of its
  own quote, or under a content warning one fixed line until a tap reveals the note. An article (NIP-23) is replaced by
  its next version, which has other words: the version drawn is part of the layout (`HomeRowLayout.article`), in a row,
  in its card and on its page, so the change is declared. A repost draws a strip of one
  fixed line (the reposter and the repost's time), then its stored target as a full post, or a fixed placeholder until
  it is stored (0002 "Reposts"): the target's arrival, its layout changes and its deletion are declared changes of the
  repost's row. A row of Mentions has a line more for several people than for one (`HomeRowLayout.isSeveral`). Compensation
  cannot hide that line: it stands above the row's card, so what is read in the card and below it would move. So it comes
  and goes as a late change (R11, `HomeLateChange.reshape`), and until then the row draws its people in the lines it has.
  A quote card with words after it is alike: the list keeps the row's top, so a card that grows pushes the post's own
  words down. With that top on the screen it does so at once. With it above the screen it waits
  (`HomeLateChange.quote`; on a post's page `PostThreadRows.asDrawn`), while what else resolves shows. An opened post
  has more cards and no wait: each is a row of its own (0002 "A post's detail").
  The post's own content warning is one cover of a fixed height until a tap reveals it, declared.
  Whether a text folds at ten lines depends on the text, the width and the Dynamic Type size alone, so it is known in
  the first measure once the names are. The two texts around a quote card are measured as two (`HomeTextAroundQuote`):
  each ends a line of its own, so one measure of the words joined is too low and cuts some. A change of the Dynamic Type
  size, the width or the look of the rows (`RowLook`: spacing, picture size, the buttons) and a user-started expand are declared,
  compensated changes as before. What a row's height depends on beside its own content is in `RowHeightCache.Key`, and
  handed to the cell and the sizing host alike.
- **Without the buttons under a post what they tell has no row of its own.** `PostSigns` says it in the line of the name,
  and comes late: nothing in it may be higher than that line, or the row grows under the reader.
- **What shows people takes `PetnamesModel.shown`, by `follow(_:)` in a list; what acts on somebody takes `names`, or
  `HomeProfile.unmasked` of a row's.** With the wrong one somebody has their own name in one place while they are a planet
  everywhere else, or a mute, a zap or a message names a planet, which two people can be.
- **Resolvers keep the height or declare the change.** A profile (except the first name of a person a text mentions), a
  NIP-05 verdict, a picture, a custom emoji, and a change between the states of a quote's small card or of a repost's
  placeholder (loading, deleted, an unsupported kind, not found, failed, and mobile data mode's load button in the
  slot each reserves) change what a row draws, never its size; a link page and its picture's size change the link
  card's layout, the size learned of a single picture without `dim` changes its media box's layout, a
  reposted note stored or deleted after it showed changes what the repost draws under its strip, and a quoted note
  stored or deleted after it showed, its picture's learned size and a tap's reveal change the quote card's layout,
  declared. The header of a profile draws a newer bio into the room it has, and the list declares another room
  (`ProfileRoom`). A blurhash is content and changes no height. Only the user's own preview server is asked for sizes
  (0010, "Facts ahead"): no picture is fetched only to learn its size, and no other site is asked. While the list moves
  only pictures and profiles start (`ResolveJob.waitsForRest`). A new resolver gets a case in `HomeResolverLayoutTests` (it keeps the height to the pixel, or its layout changes and the timeline declares
  it) and a path in the home workload's scripted resolvers; one that changes height also gets a path in the home
  replay (`HomeReplayPreviews`), so the gate's real-data mode grows real rows.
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
  position is on screen waits until it is off screen, a pull to refresh or a tap on the pill (except the load
  that fills a profile list showing no post, 0002 "Profiles"). On screen starts at the ruler, never at the top of the
  collection view, which reaches under the bar: after a launch at the newest post every batch lands there. A post newer than every shown post is a top insert: it
  applies at once above the anchor, compensated, even at the very top.
- **Following the newest post is the one exception** (spec H6, 0002 "Following"): where a move of the user's ended at the
  very top of Home, the list scrolls to a top insert after its compensated batch. Never decide it from the offset: a
  relaunch that restored the newest post rests at the top too and must keep it. Never scroll under a finger, a momentum,
  a running refresh or a running animation: `isFollowing` is the one place that says when, and the animated
  scroll arms the closing hold below, since UIKit's animation sets every frame's offset over any compensation.
- **A pull to refresh ends after what it brought has applied** (`hasUnappliedChanges`, 0002 "Home"). Its posts land
  while the band is open, above the post the pull left one band below the ruler, compensated; the refresh then ends away
  from the list's top and moves nothing. Ended at the top with posts still to apply, the way back to the top goes over
  the batch's compensation and the post being read moves down. A refresh that brings nothing ends at the top, and the
  band closes: the hold below keeps what arrives meanwhile. So does a refresh that ends with part of its band shown (a
  scroll or rows shorter than the band left it): the hold is decided from the content's top once the end removed the
  band's inset, never from the top with the band; only a list at or below the content's top has no return to wait for.
- **Hold during momentum.** While the list decelerates, height changes (a resolve's declared growth included, with
  everything its post gets meanwhile), top inserts, gap loads and R11 changes wait, then apply, compensated, in one
  batch when it stops or a touch begins (an R11 change still on screen keeps waiting). The same holds from the moment a
  finger begins to pull the list until it stands still, since a post let in above would close the space under the
  finger. A second pull while the refresh runs arms it again, and the refresh does not end while a finger has the list in
  its band (`ListPull.isHeld`): UIKit places a list under a finger by how far it stands beyond its inset, so with the
  band gone it jumps at the next movement. And the same holds while the band of a refresh that ended with it shown, whole
  or in part, closes (`MomentumLatch.beginClosing()`), until the return to the top ended and no finger is on the list: the scroll animation
  (the refresh ended at rest, or a finger lifted above the top) ends with `scrollViewDidEndScrollingAnimation` and sets
  every frame's offset from where it started, over any compensation, so the offset alone does not end it; a bounce still
  running (the refresh ended during the pull's bounce, or the lift's bounce) ends with `scrollViewDidEndDecelerating`;
  and a list that has rested for `closingSettlePolls` frames ends it whatever UIKit reported. A finger on the list keeps
  the closing until the lift. Otherwise, during a drag a declared growth applies at once, compensated
  (`HomeTimelineSource.growthWaits` is the one place that says when growth waits). Not held: an older page, which lands
  below the last post and above the end row (its batch names every row below that post in `filledGaps`), and a row's
  first measurement just before it scrolls into view (`ensureMeasured()`), which must have its height before it shows.
  The decision is latched per momentum (and per closing band): deciding per frame releases held growth mid-fling, which
  stutters.
- **The frames rest while nothing happens** (`FrameRest`, decision 0018). What gives a source's tick something to do, or
  moves the list by a way of its own, wakes them (`rest.wake()`, `wakeFrames()`); what a tick polls to its end belongs in
  `isAtRest`. One that is forgotten comes a tenth of a second late, which looks like a stutter and fails no test.
- **A removed anchor is replaced in place.** The next surviving row below takes the removed row's top, unless no
  post is left below and the nearest post above would end at or above the ruler where the rows then stand (with no
  row between them: the removed top is at or above the ruler), or every row left below would end at or above the ruler
  there (the end row, a gap row above it): then the nearest post above takes the ruler and those rows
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
  below it the newer end; an end row has one end, `acceptsOlderEnd(for:)`), and the row's arrow comes from the same
  call (`showLoadEnds`), so it never shows another end than the tap loads. A gap row's older end loads
  a slice of the row's own span (an hour to a day) from the gap's oldest end, and its posts wait and apply in one batch
  with the row's new state when the fill ended (held during momentum), never as relays answer; when the row being
  filled with its older end is the anchor, its lower neighbour stays (taken before the removed-anchor rule, since the
  scan row and a gap row often leave in that batch) and the loaded posts push the row up. Any other anchor stays as
  usual, except under the upper-half exception (0002 "Gap load"), the one exception to R6: an older-end tap on a home
  load row creates the list's tap token, and every event after it that changes the reader's place (a touch, a drag, a
  deceleration, a scripted scroll, a scroll-to-top tap, a restore, a jump, a tap on the pill, a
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
  incremented), so the saved post shows wherever it lies; the span's unread posts count in the pill.
  A fill that kept the row below its posts is no scroll: the report after it names the kept row, whose place decides
  which end of the unread range moves (0002, "Reading position"), never the post read last. A gap row or a post whose deletion waits is not savable: save the nearest
  post below it (else above) at its current layout offset, or at the ruler where none of it shows there; a post the
  list holds (restored, then shrunk above the ruler) is saved at the ruler too, while the list keeps holding it. A
  relaunch restore whose post would not show at its saved offset (on the pixel grid) puts it at the ruler before the
  first frame, and the list holds and reports that place.
  A fallback (the saved post is not shown, so another post takes its place) is placed and reported like any restore
  but neither saved nor read until the user acts (a touch, a scroll while tracking or decelerating, a scroll-to-top
  tap, the pill's tap, a gap row's tap); an inset change, a scripted scroll, a rebuild or restart (also of a list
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
- **Links in a post's text are links of its attributed text inside a plain button** (`HomePostText`): SwiftUI gives a
  tap on a link to the `OpenURLAction` and any other tap to the button, so neither needs a gesture. The empty places of
  a post are a plain button behind it (`HomePostBlock`), never a tap on the row, which would also take the taps on the
  action buttons.
- **No gesture APIs anywhere in the app outside `Timeline/Probe`:** recognizers, `.onTapGesture`, `.gesture`,
  `.contextMenu`, `.swipeActions`, drag and drop, and views that bring their own (`.textSelection`, a `ScrollView` other
  than the naive list, `VideoPlayer`, `UITextView`). They can hold the list's pan back and look like a late UIKit pan
  begin. A `Menu` in a row is one too: a drag that begins on it after a rest of 0.2 s does not scroll the list at all,
  so a row's button opens a dialog. Six exceptions. The lists SwiftUI draws, the search's, the quotes' and the pinned
  posts', are screens of their own, with no list the probe judges: each has one menu interaction on the collection view
  behind it (`Timeline/Row/ListedPostMenus.swift`), as a `List` keeps no second `.contextMenu` in a row and tells nobody
  of a tap on what one lifted. A post is dragged out of them with `.onDrag` (`ListedPost.swift`): a `List` never asks a
  drag interaction added beside its own. The swipe on a post is one pan on the list that nothing waits for
  (`TimelineSwipe`, decision 0008), and a long press opens the collection view's own menu, also on a picture, a button
  or a link's card in the row, and begins the collection view's own drag. A third is the full-screen viewer
  (`Account/ViewerStage.swift`, `ZoomedPicture.swift` and `ViewerAltText.swift`, decision 0009): its scroll views, taps
  and drag lie over the tabs, with no list in them. A fourth is the composer, a sheet without a list: its strip of
  suggestions scrolls sideways (`Account/ComposerTools.swift`), its pictures are moved with SwiftUI's
  `reorderContainer`, and it changes its text and takes what is pasted through the text view
  (`Account/ComposerTextEdit.swift`, decisions 0013 and 0014). Two pans on the whole sheet move and close it
  (`Account/ComposerSheetPull.swift`, decision 0016). A fifth is the text of an event
  (`Account/Events/EventText.swift`, decision 0015), in a sheet of its own. The button for a new post
  (`Account/ComposeButton.swift`) lies over the lists and in none: a drag from it opens its fan, a long press a menu.
  `scripts/tests/test_gesture_sources.py`
  fails on any other use (the app and `TimelineSources`). A media box opens the full-screen viewer through a plain
  `Button`; the viewer is an overlay above the tabs, not a cover, so the list stays mounted and opening or closing it
  sends nothing to the source. AVKit's player is such a cover: its controls always have a button that presents one
  (decision 0009). UIKit scrolls a covered list to its top all the same at a tap on the status bar, which `CoveredLists`
  prevents. A web page over the app is `fullScreen`, and so never presented over the app's own screen, which that style
  takes out of its window: it has a window of its own (`PageWindow`, decision 0015). The lists under it take no such
  tap.
- **A long press can arrive as a tap.** While the main thread is busy under a resting finger, iOS tells of its coming and
  its going at once: no menu opens, and the button's action runs, however long the finger lay there. So a button of a
  row that writes at a tap, without a question or a sheet, asks `RowPress.wasLong` first (the heart, a reaction's chip,
  "Try again").
- **A view that goes with a row but is none** (a profile's banner and avatar, `ProfileTop`) is placed when the collection
  view lays out, from the row's place, and never from `scrollViewDidScroll`, which says nothing of a compensation.
- **Do not swap the container for a SwiftUI list** without passing the probe: ScrollView and List failed anchoring and
  stalled after height changes (0001).
- **No `LazyVStack` where a post stands among a few short rows.** It estimates the height of what it did not draw, the
  scroll view corrects its offset by that, and the correction changes the estimate: with one post taller than the screen
  the two can go on for ever, and the app hangs. The search hung so at a large text size, on the first swipe. It is a
  `List`.
- **A button that comes late leaves its place empty until then**, and a time or a mark that changes keeps its width: the
  zap comes with the profile, the mark beside an address with its server's answer, "9m" becomes "10m".
- **UIKit hides the view a context menu lifts.** A preview of the cell with a `visiblePath` around one button hides the
  whole row while the menu is open: lift a snapshot of that part, placed over the list. And open a page only once the
  card is back: a preview of a view that has left its window ends the app.
- **A post in Home is drawn in two ways**: `HomePostRowContent`, and in words alone under "Nothing but text" (`PlainPost`).
  Something new in a row needs its words there too, in a line of a fixed height when it arrives late, and so does what a
  mute covers while the row is on the screen (`HomeCardNote.isMuted`) and what has a long press of its own (`pressed`).
- **`clipped()` cuts only what is drawn.** A long picture that fills its box keeps the taps from the text above the box,
  and its whole frame is what VoiceOver and the UI tests get: the box's button has a `contentShape` of both kinds
  (`HomeMediaView`).
- **A width that a `Layout` returned comes back rounded to pixels.** Comparing it with what a text wants, without a
  tolerance of a point, finds no room for the text it was made for.
- **A menu that is made anew while it is open loses the tap on it.** SwiftUI makes a `Menu` anew for every change of what
  it shows, and an image drawn anew is another one. Draw such an image once, and change nothing while the menu may be open
  (`AccountMenuPictures`). `onAppear` in a menu says that it was made, not that it opened.
- **iOS takes a list to its top at a tap on the tab that is shown.** The tab's binding hears the same tab again before the
  list moves, and the scroll view's delegate hears nothing (`scrollViewShouldScrollToTop` is for the status bar alone).
  A list that stands under something else on its screen, as the one of Search does, it leaves where it is.

## Tests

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
- **iOS 27 takes what a UI test types for a hardware keyboard** and puts the one on the screen away, for a second or
  for the rest of the run; a sheet sinks and rises with it. The next touch brings the keyboard back, so a tap on a
  button of the sheet can miss it: tap again when the sheet is still there. A test of what is above the keyboard shows
  nothing while it is away: start the app with `-AutomaticMinimizationEnabled NO`, which keeps it on the screen in most
  runs.
  With the Kana keyboard a typed return that ends a field leaves the keyboard standing without a field, over the tabs;
  a tap on the keyboard's own key does not. Which keyboard a simulator shows is left over from earlier runs.
- **A UI test's wait looks at once** (`QuickWaits.swift`); XCTest's own gives the app a second first. So a name that is
  on the screen being left as well is found there, and `exists` right behind it is asked too early: wait for what comes
  and for what goes (`waitForExistence`, `waitForNonExistence`), and use `exists` for what must be there already.
- **A look at the home screen is work for the home screen.** Asked ten times a second, SpringBoard on a simulator that
  was just started did nothing else, and a notification came only when the test had given up. `looks(for:)` widens its
  pauses; do not write a loop of your own that asks faster.
- **A UI test that waits a minute at every step** ("App animations complete notification not received"): XCTest counts
  UIKit's animations as they begin and end. Where the keyboard comes back under a sheet, iOS 27.3 now and then (about one
  opening of the composer in thirty) says that one begins which runs already or is over, and one too many is counted
  until the app is started anew. Nothing runs in the app then. On the fixture account the app puts the count right
  (`FixtureAnimations`): a test that still waits there has met an animation without an end, so look for that one.
- **The home replay can fail at the lift of a fling without a post having moved.** In a Debug build a tall row takes most of a
  frame to draw. Where one comes into view just before the finger lifts, UIKit hears of the lift late and the first step
  of the momentum is short, now and then by more than the point that is allowed; seed 5 has such a row. In the report
  (`uitest-home-replay.json`) every visible row then moves by the same amount, no sample near the lift has a batch or a
  changed height, and the gesture has no `listAtLiftUpdate`. Anything else there is a real fault.
- **What stands in every row is counted, not timed.** Times on a busy Mac differ by more than what is looked for; the
  instructions of the process (`proc_pid_rusage`) do not, to a hundredth.
- **What lies under a bar of a sheet counts as hittable** (`safeAreaBar`), and a tap on it does nothing. Bring a row out
  from under the bar before tapping it; the emoji have their index for that.
- **A paste handed to a text view in a unit test says nothing of a phone**: `paste(itemProviders:)` worked for a picture
  while no person could paste one, as the text view did not offer it (decision 0014). Ask `canPerformAction` too, and
  paste once in a UI test: its runner is another app, whose copied things iOS guards as it does any other's. Unit tests
  copy to a clipboard of their own (`UIPasteboard.withUniqueName()`).
- **`UITextView.canPerformAction` for "Paste" looks at the general clipboard**, whatever the simulator has there. A test
  can say that it is offered, not that it is not.
- **Text marked at once after another change** (`setMarkedText` behind `deleteBackward`) is ended a moment later by the
  keyboard, which answers the change then. Wait between the two.
- **`UIPasteboard.contains(pasteboardTypes:)` looks at the first thing alone**; `hasImages` looks at all of them.
- A regression test must fail on the code before the fix. The simulation and the checkers keep mutants (uncompensated,
  per-frame hold, stale anchor, ...) that must fail; a new rule gets one.

## Build and environment

- **Signing only through `Config/Local.xcconfig`** (git-ignored). A team or a bundle id set in Xcode's Signing &
  Capabilities tab lands in `project.pbxproj`; never commit a team or a profile. The id is made in
  `Config/Signing.xcconfig` alone, and the Debug app's has `.dev` behind it (decision 0019): a script that looks for the
  app on a simulator reads the id from the built app or from there. `make` and CI sign simulator builds ad hoc, without a
  team, because the Keychain refuses an unsigned app (`errSecMissingEntitlement`), and build for a device unsigned.
- **Two files of entitlements** (`Config/`), chosen by `ASTRENZA_PUSH` (decision 0020). The one without push stays as it is
  for a free team, which cannot sign `aps-environment`. In the other the app's own Keychain group stands first: items
  without a group go into the first one.
- **Never change the tabs of a `TabView` that is there**, not even their order: iOS 27 hangs, ends the app or shows one
  tab's screen under another. Another choice is another `TabView` (`AccountTabBar`, decision 0021).
- **A tab of SwiftUI's that must not be chosen** is refused by a delegate before the bar's own. Refused in the binding, its
  screen flashes, and choosing a tab with `.hidden(true)` ends the app (decision 0021).
- **Move the tab bar by its transform, and frame by frame** (`BarFold`, decision 0022). `setTabBarHidden` changes the bottom
  inset under a list that decelerates, and a bar that `UIView.animate` or an animator moves takes its taps where it is
  going, not where it is seen. iOS gives the bar a new frame when the phone is turned and when a screen without the bar
  is opened: set on a view with a transform, it leaves the bar above its place for good.
- **The notification extension has its own pair of them**, and no group of the app's own keys may ever be in it. Look at what was
  built, not at the files: `codesign -d --entitlements - <app>/PlugIns/NotificationService.appex` for a device; a simulator build
  says `[Dict]` there and keeps them in the `.appex-Simulated.xcent` of the intermediates.
- **`simctl push` does not start the notification extension**, so a push sent that way shows what the bridge wrote and proves
  nothing. Its parts are tested in `PushCardTests` and `PushedTests`, and `-AstrenzaAccountFixture account-pushes` shows what each
  sort of push looks like once the app was left.
- **A file both the app and the extension need** stands in the exceptions of the folder `Astrenza` in the project
  (`membershipExceptions`). What it imports the extension links too, and iOS gives it some 24 MB (decision 0020, "Memory").
- **Never run Keychain code in a package test.** Those run on a developer's Mac and would write to its keychain, so
  `KeychainKeyStore` compiles for iOS only; its tests are app unit tests (`AccountKeyStoreTests`).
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
  searches the Release app bundle (file bytes and names, `nm` and `otool` of every Mach-O slice), the extension in it, and the
  link file lists of both targets for `NostrTestSupport`, `FakeRelay`, `RelayWorld` and `DebugTimelineWorld`, and for the spike
  harness, probe and home replay names, and fails closed when it cannot inspect them in full. Release leaves out the
  sources its `EXCLUDED_SOURCE_FILE_NAMES` names (`DevIcon`, `Timeline/Harness`, `Timeline/Probe`, `Timeline/Naive`,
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

## Nostr and relays

- **Old relay lists live inside kind 3 contents.** Use them when an author has no usable kind 10002 (one whose relays
  are all unusable counts as absent): the entries with `write` true (missing flags mean read and write), URLs
  normalised and validated, malformed content ignored.
- **URLSession does not count a WebSocket's bytes:** `countOfBytesReceived` and `countOfBytesSent` stay 0 for its tasks,
  and the task's metrics hold the upgrade's heads only. It also offers `permessage-deflate` by itself, so a message's
  text can be several times what the line carried. "Data use" counts the text and says "about right". For HTTP loads the
  metrics are exact, loads that were cut short included; under a stub `URLProtocol` they are 0, so a test needs a
  server.
- **Index relays are never a read route** (purplepag.es, directory.yabu.me; any spelling, compared by host). They hold
  relay lists, not notes. Heavy fetching from one can get the client blocked: keep live probes small.
- **Addresses and numbers from the network are untrusted.** Relay URLs, NIP-05 domains and image URLs pass the
  public-host rule (`RouteDiscovery.usableRelay`, `isPublicHost`): no IP literal, `localhost` or local-use name. The one
  exception is the address of a remote signer that the user entered, which may name this device (decision 0006).
  Everything fetched over HTTP from such a name (NIP-05 and NIP-11 documents, avatars, images) or uploaded to one goes
  through `PublicHTTPSLoader`, never `AsyncImage` or a shared session: it also resolves the name and refuses it when any
  address is not public (`HostAddress.isPublic`), and its session follows no redirect: a picture or link page load
  asks for the target itself, checked like the first address; nothing else follows one. The connection resolves the name again,
  so a name whose answer changes in between (DNS rebinding) is a known limit. Relay sockets check the name only and
  refuse every redirect of the upgrade (a relay that redirects does not connect); a `ws` relay gets no NIP-11 document
  (HTTPS only). A relay's or an event's numbers (`created_at`, limits) never trap: saturate or reject them.
- **AUTH (NIP-42).** Answer only after a relay refuses with `auth-required`, never on a challenge alone. Verify the
  signed AUTH event's id and signature, not only its pubkey. A read-only account cannot authenticate: relays that
  require AUTH to read are skipped and listed in diagnostics. Check the permission again at every step that signs or
  sends: an answer, a relay list or a removed key may come while the signer works.
- **An event sent to a relay has one answer** (`PoolEvent.published`), and `accepted` false does not always mean the
  relay refused it: it may never have got there (`error:`). Never send it again at once on that answer.
- **Every pool of the app gets the app's one connection ledger** (`SharedConnectionLedger.app`): a relay counts the
  connections of an address, whoever they are for. A pool without it starts with five of its own (0002, "Connecting anew
  has a floor").
- **A change to the AUTH machine needs an independent check** against the "M3 entry blockers for signing" in 0002: a
  real key signs what it asks for.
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
  What deletes stored events goes through `GRDBStore.evict` with a `RetentionPolicy`, which cuts the coverage and the
  timelines' depths with them and stays below every reading place; a kind joins `RetentionPolicy.kinds` only when
  nothing the user made or reads later depends on it (0002, "Cleaning up by age").
  The query layer's ranges claim through the same recorder under the same rules, and retention waits for them too, and
  the end of Home's slices page as gap fills under them (0002, "End slices"): asked slices are ranges, never a floor. A
  recorded shape covers a read only if it implies it: a recorded tag, kinds or authors the read lacks never cover it.
- **A question for the middle of somebody's past records no coverage** (`PostsAroundModel`,
  `QuerySpec.recordsCoverage`). A profile takes the lowest covered second for its end, and Home begins an author's gaps
  at their first covered one: a stretch in the middle would move both over posts nobody asked for. The list keeps what it
  knows to be whole itself (`MomentStretch`).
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

## Test data and traces

- **Synthetic data only:** throwaway `TestSigner` identities, synthetic re-signed content, example-domain or bootstrap
  relay URLs. Never a real account, key, public key or follow graph, not even in a commit message or a probe's
  output. `scripts/scrub_fixtures.py` fails on anything else.
- **Know which traces are recorded.** The relay traces in `RelayPoolTests/Traces` are hand-written; never capture one
  from a relay. `Tests/Fixtures/RecordedTraces` holds probe samples recorded from a synthetic run. The home replay
  traces are recorded by the UI test runner from the seeded world loop at run time and never committed.
- **The replay trace is plain data, checked before playback.** `HomeReplayFeed.open` checks the size, seed, times and
  gaps and verifies every event before any phase runs; a bad trace is a set-up problem, never a trap, because a trap
  ends the debug process without a report. A new trace field gets its check there.
