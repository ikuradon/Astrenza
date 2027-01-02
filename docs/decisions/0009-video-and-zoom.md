# 0009: Videos in an `AVPlayerLayer` with the app's own controls, pictures in a `UIScrollView`

Status: accepted (docs/spec.md, "A post in a list").
Date: 2026-12-24.

## Decision

The full-screen viewer stays what decision 0002 ("Media viewer") says: an overlay above the tabs, under which the list
stays mounted.

- **A video** is drawn by an `AVPlayerLayer` (`ViewerVideo`) and controlled by a few SwiftUI buttons and a `Slider`.
  `VideoPlayback` owns the `AVPlayer` from the tap until the page is left, and then ends its load, its player and its
  hold on the phone's sound.
- **A picture** is enlarged by a `UIScrollView` (`PictureZoomView`) with a recognizer of the app's own for the double
  tap. It covers the screen, and its insets are what the screen has at its edges.
- **The pages** are a paging `UIScrollView` (`ViewerStageView`) with a page for each picture and video of the post, of
  which only the shown one and its neighbours exist. All that a finger does but on a button is decided there; the
  buttons, the description and the video's controls are SwiftUI over it.

Which drag means what must never be a matter of two recognizers that both run. So one pan of the app's own sees a drag
first and decides with its first points (`ViewerDrag`): up or down it closes the viewer, sideways it moves the time of a
video alone, and else it fails. The pages' pan waits for that failure. An enlarged picture's drags do not reach the app's
pan at all: they are its scroll view's, and UIKit hands one that starts at the picture's edge on to the scroll view
around it, the pages. A tap waits for the double tap's failure on a picture, and for nothing on a video.

A video is stopped when it leaves the screen at rest, not when the finger only looks at the next page. When the viewer
closes, its sound ends at once and its last frame stays half a second, or the card would be empty on its way.

What it took over the network is told by the player's own log (`AVPlayerItem.accessLog`), for a file as for a stream. A
player that only pauses goes on loading, `cancelLoading()` or not, until its item is taken from it, and the log has the
last of it a moment after that. So the log is read when the video is stopped, and once more half a second after its item
went.

The picture flies between its box in the list and its place by a transform of its page and a mask that is the picture's
frame there and the box's crop here, so it needs no copy of the picture and works for a video's frame too. The row tells
where its boxes are by an empty view behind them (`MediaPlaceMark`), asked only when the viewer opens and closes, and
draws a box whose picture is away with no opacity. No height depends on either. The boxes are known by the post and its
row (`MediaPlace`), not by the view that was tapped: under the viewer Home may be built again, and a reply may get
another place in its conversation, and the picture goes back to where the post is then.

`scripts/tests/test_gesture_sources.py` allows the recognizers in these two files, the menu in its own, and the scroll
view of a long description in its own. The list is not in their view, so they cannot hold its pan back.

The composer shows the pictures of a draft in the same viewer, over its sheet. There the sheet's own pan and the
picture's scroll view wait for the app's pan as the pages do, or the sheet would go with the finger and the picture stay:
in a sheet a scroll view's pan begins although there is nothing to scroll, so that the sheet can be drawn by its content.
These pictures are at no address yet, so the viewer's item brings them itself, decoded: under a made-up name in the
memory of the lists' pictures they would drive out those, or be gone when the viewer looks for them.

A long press on the picture opens the menu it has in a list (`PostMenuItem.picture`), by a `UIContextMenuInteraction` on
the stage (`ViewerStage+Menu.swift`): one for all pages, which asks the shown page what is under the finger. What it
lifts is the page's scroll view, cut to what the screen shows of the picture. While the menu is open the app's pan and
tap do nothing, since the finger that chooses in it moves over them. The menu's entries are also actions of the picture
for VoiceOver, which finds no interaction of a view behind what it reads.

A tap on the status bar goes past the viewer: UIKit looks for a scroll view to take to its top without regard to what
covers it, and found the list. So while the viewer is open no scroll view in the window has `scrollsToTop`
(`CoveredLists`), a view beside the viewer.

## Why not

- **AVKit's controls** (`VideoPlayer`, `AVPlayerViewController`): on iOS they always have a button for AVKit's own
  full screen, also when the player fills the window, and there is no public way to leave it out. It presents a view
  controller in the `fullScreen` style, which takes the screen below out of the window. In a trial that screen got
  `onDisappear`, which stops Home's timeline.
- **SwiftUI's `MagnifyGesture` and `DragGesture`:** the zoom around the fingers, the bounds, the bounce and the
  slowing down would all have to be written again.
- **SwiftUI's paging `ScrollView`:** that its pan waits for the drag that closes the viewer would hang on the UIKit views
  SwiftUI makes for it, which are not the app's to know.
- **UIKit's zoom transition** (`UIViewController.Transition.zoom`): only for a view controller that is pushed or
  presented, which would take the list's screen out of the window, and it has no threshold of the app's own.

## The address of a video

It comes from a post, so it is untrusted. `VideoPlayback` takes only what the pictures' rule takes
(`HomeTimelineSource.isLoadable`: HTTPS, a public host name). From there on the system's player connects by itself,
not `PublicHTTPSLoader`. What is not checked:

- the addresses the host's name resolves to,
- where a redirect leads, and what the playlist of a stream names.

App Transport Security, which the app does not loosen, still refuses plain HTTP and invalid certificates there, so a
device on the local network would have to have a valid certificate for the name. Loading through the app's own loader
(`AVAssetResourceLoaderDelegate`) would check all of it, but it has to serve byte ranges and does not take streams'
media segments; it is the way to go if this is not enough.

The player gets no cookies (the app's shared storage is empty and accepts none), the app's `User-Agent` in place of
one that names the system's version and language, and may not follow a QuickTime file's references to files on the
device. It may follow one to another server: AVFoundation counts a redirect to another host as such a reference, and
most media servers redirect to where they keep the files (of 162 videos in public posts on 2026-12-26, 49 did). The app
writes nothing of a video to the disk; what the system's player buffers is the system's.

## Sound

The audio session is `playback` from the moment a video with sound plays, so it is heard with the silent switch on,
and is given up with `notifyOthersOnDeactivation` when it ends, is closed or paged away, or the app goes to the
background. A video without a sound track plays as `ambient` and interrupts nobody. A session change can take a
moment, so they run on a queue of their own, in order.

The end is where the player says it is (`didPlayToEndTimeNotification`), not only where the time reaches the length: a
stream's playlist can state more than it holds, and a player told to go on from its real end waits for ever.
