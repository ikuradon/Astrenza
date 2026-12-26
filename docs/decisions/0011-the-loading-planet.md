# 0011: Core Animation layers for what turns while something loads

Status: accepted (docs/spec.md, "While something loads").
Date: 2026-12-25.

## Decision

The planet (`LoadingPlanet`) is a small UIKit view with layers that Core Animation moves (`MovingView`). It is one
picture of 34 faces side by side, a pixel for a cell, made once from the rows of the icon's planet (`TurningPlanet`); an
animation moves the part of it that shows (`contentsRect`), face by face. The moon steps round its orbit the same way.

- The system's render process runs these animations. They cost the app nothing while they run, and they go on while it is
  busy, which it is at the start: making the tabs and laying out the first rows stop the main thread for some tenths of a
  second each.
- A view that is hidden or leaves its window takes its animations off. A picture on its way has one planet, which is six
  layers over the one picture of the faces that all planets share.
- With "Reduce Motion" the planet has no animation but its brightness.

In the box of a picture (`ComingPicture`) the planet is there from the first moment, and an animation keeps it out of
sight for 0.2 s and then lets it fade in, so no timer runs for it. `PictureWait` remembers since when: a picture that
comes later than that fades in over the planet, and one that comes sooner, from the device's disk for example, just
stands there. A list keeps the cell of a row that scrolled away, hidden but in the window, and makes cells that it only
measures, so the box hides its planet itself until it is on the screen, and again when it leaves it.

In a pull the planet lies in UIKit's own control (`UIRefreshControl.showPlanet()`), whose spinner is made clear. The
control keeps its gesture, its size and its times, so nothing changes in how the list places its rows (decisions 0001 and
0002). SwiftUI's `.refreshable` hands nobody its control: `refreshesWithPlanet()` looks for it in the views around the
list, and where it finds none the system's spinner stays.

## Why not

- **A line at the bottom of a picture's box**, which grew lighter and darker (until 2026-12-26): most pictures were there
  before anybody saw it change, so it looked like a line that does not move.
- **SwiftUI's `TimelineView` with a `Canvas`, or its own repeating animations:** they draw on the main thread for each
  step, in every row that loads, and stand still when the app is busy.
- **A video, a GIF or the pictures of an animation as files:** larger, with one size and one colour.
- **A refresh control of the app's own:** the timeline's rules around the end of a pull are made for UIKit's (0002).
