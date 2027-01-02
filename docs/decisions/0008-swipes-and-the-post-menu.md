# 0008: One pan recognizer for the swipes, and UIKit's menus for a post

Status: accepted (docs/spec.md, "Writing", W10).
Date: 2026-12-23.

## Decision

The timeline lists have one gesture recognizer of the app's own: `TimelineSwipe`, a `UIPanGestureRecognizer` on the
collection view. The long press is the collection view's own menu
(`collectionView(_:contextMenuConfigurationForItemsAt:point:)`), also in a post's detail, which has no swipes; a list
SwiftUI draws (`ListedPost`) gets one `UIContextMenuInteraction` of ours (`ListedPostMenus`). Both show the same items
(`PostMenuItem`).

On the reactions under an opened post the same long press shows who it was, for the chip under the finger
(`reactionMenu`). A view behind each chip, which takes no touch, says where the chip is. A menu and not the whole list at
once: when the delegate returns none, nothing cancels the chip's button, and the finger that lifts would react.

A long press that begins on one of the buttons under a post opens that button's menu instead, and lifts the button
alone. The collection view asks the same method for it: a view without touches of its own behind the buttons (`PostBarAnchor`)
says which place is under the finger, and what is lifted is a snapshot of it, as it is for a chip.

One on somebody's picture, on a picture of the post or on a link's card works the same way: a view behind it
(`PressAnchor`) says what it is. For a person and over the heart and the repost button the menu's `previewProvider`
draws a card from the store. It asks no relay: a finger that rests is no question. The read begins with the press, since
a preview keeps the size it opened with.

Each of these menus carries what a tap on its card opens (`PressedCard`, the configuration's identifier), and the
collection view's one commit method runs it. It opens something and never writes: what a tap on the heart, the repost
button or a chip itself does is no model for it. The card goes back to its place first (`.dismiss`, the opening in the
completion). `.pop` is for a card that is the page, and what is lifted here is a row, a picture or a small card.

The lists SwiftUI draws have one menu for a whole post, wherever the finger rests, and what only the menus on the buttons
have elsewhere, the entries for the account's other accounts, is a submenu of it. SwiftUI's `.contextMenu` could do that
much, but it tells nobody of a tap on what it lifted. So the collection view behind the `List` is looked for, as the pull
does it, and gets one interaction; a view behind each row, which takes no touch, says which post is under the finger.
SwiftUI still owns that collection view, its delegate and its data.

**A post is dragged into another app** by the finger that lifted it (`DraggedPost`): with the collection view's own drag
(`UICollectionViewDragDelegate`), and with `.onDrag` in the lists SwiftUI draws, whose collection view never asks a
`UIDragInteraction` added beside the one it has. A drag begins where the long press does, after about 0.4 seconds, so it
holds the list's pan back no more than the menu did: after a rest of 0.3 seconds the list scrolls as far as after one of
0.05, from the text and from a button. Once the menu is open, a finger that moves on chooses in it, as before. What is
given is read from the store when the other app asks for it, not at the press.

The "…" button is a plain SwiftUI button. Its tap makes the `UIMenu` and opens it with a `UIButton` that the view behind
the buttons makes at that moment, puts at the last place and fires (`performPrimaryAction()`). That button takes no touch.

Before this the lists had none (decision 0001: a recognizer can hold the list's pan back, which looks like a late pan
begin). What keeps that true:

- **Nothing waits for the swipe.** It has no failure requirement and its delegate answers none, so the list's pan begins
  as if it were not there. `TimelineGestureTests` checks that it is the only one and what its delegate answers;
  `scripts/tests/test_gesture_sources.py` allows it in that one file.
- **It begins only for a movement that is clearly sideways** (more than twice as fast sideways as up or down). Whichever
  of the two pans begins first ends the other.
- **The row moves by a transform of what its cell draws** (`sublayerTransform`), not by its frame, its size or the layout.
  A batch that arrives during a swipe is compensated as ever (TL-1). When the row leaves the list or its cell draws
  another one, the swipe ends without doing anything.

**The fan of the button for a new post from the right edge** is the same recognizer, for whoever turns it on
(docs/spec.md, "The compose button"). When UIKit asks whether it begins, it knows where the finger came down, and decides
there and then: in the outermost 20 points of the list and in its lower half a movement clearly to the left is the fan's,
and any other is none of its own, so the list scrolls. A second recognizer would have to be waited for by the swipe or to
wait for it. With the switch off the strip is not asked about. The drag from the button itself is a SwiftUI gesture on the
button, which lies over the lists and in none.

## Why not

- **`.swipeActions`, a list layout's swipe actions:** they belong to `List` and to `UICollectionViewCompositionalLayout`
  lists; the timeline has a layout of its own.
- **A SwiftUI `DragGesture` in the row:** it runs inside the cell, and a drag that begins on it can keep the list from
  scrolling, as a `Menu` in a row did.
- **A SwiftUI `Menu` for "…":** it holds the list's pan back while a finger rests on it, in every row.
- **A confirmation dialog for "…":** it has no symbols, no sections and room for a few entries only.
- **A `UIContextMenuInteraction` in each row:** its long press recognizer competes with the collection view's own.
- **A scroll view in each cell:** a second pan for every row, and the list's own waits for it.

A swipe to the right does nothing of its own on a pushed screen: there it goes back, as everywhere in iOS.

What each swipe does is the user's choice (`SwipeChoices`), read when the swipe begins and carried out by the same
`PostMenu` that makes the menus. A side with nothing on it begins a swipe too, which moves nothing: without it the
button under the finger, often the name, would take the movement for a tap.
