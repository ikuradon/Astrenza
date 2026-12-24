# 0009: Videos in an `AVPlayerLayer` with the app's own controls, pictures in a `UIScrollView`

Status: accepted (docs/spec.md, "A post in a list").
Date: 2026-12-24.

## Decision

The full-screen viewer stays what decision 0002 ("Media viewer") says: an overlay above the tabs, under which the list
stays mounted.

- **A video** is drawn by an `AVPlayerLayer` (`ViewerVideo`) and controlled by a few SwiftUI buttons and a `Slider`.
  `VideoPlayback` owns the `AVPlayer` from the tap until the page is left, and then ends its load, its player and its
  hold on the phone's sound.
- **A picture** is enlarged by a `UIScrollView` (`ZoomedPicture`) with one recognizer of the app's own, for the double
  tap. It covers the screen, and its insets are what the buttons take: the picture stands whole between them, and an
  enlarged one goes under them but can be drawn out from there.

`scripts/tests/test_gesture_sources.py` allows the double tap in that one file. The list is not in these
recognizers' view, so they cannot hold its pan back.

A tap on the status bar goes past the viewer: UIKit looks for a scroll view to take to its top without regard to what
covers it, and found the list. So while the viewer is open no scroll view in the window has `scrollsToTop`
(`CoveredLists`). It is one view beside the viewer, because the viewer's own are made anew for each page, and the old
page's would give the lists back after the new page's had taken them.

## Why not

- **AVKit's controls** (`VideoPlayer`, `AVPlayerViewController`): on iOS they always have a button for AVKit's own
  full screen, also when the player fills the window, and there is no public way to leave it out. It presents a view
  controller in the `fullScreen` style, which takes the screen below out of the window. In a trial that screen got
  `onDisappear`, which stops Home's timeline.
- **SwiftUI's `MagnifyGesture` and `DragGesture`:** the zoom around the fingers, the bounds, the bounce and the
  slowing down would all have to be written again.
- **A paging view:** its pan and an enlarged picture's would take each other's.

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
one that names the system's version and language, and may not follow a QuickTime file's references to other files. The
app writes nothing of a video to the disk; what the system's player buffers is the system's.

## Sound

The audio session is `playback` from the moment a video with sound plays, so it is heard with the silent switch on,
and is given up with `notifyOthersOnDeactivation` when it ends, is closed or paged away, or the app goes to the
background. A video without a sound track plays as `ambient` and interrupts nobody. A session change can take a
moment, so they run on a queue of their own, in order.

The end is where the player says it is (`didPlayToEndTimeNotification`), not only where the time reaches the length: a
stream's playlist can state more than it holds, and a player told to go on from its real end waits for ever.
