# 0011: Core Animation layers for what turns while something loads

Status: accepted (docs/spec.md, "While something loads").
Date: 2026-12-25.

## Decision

The planet (`LoadingPlanet`) and the line of a picture on its way (`LoadingLine`) are small UIKit views with layers that
Core Animation moves (`MovingView`). The planet is one picture of 34 faces side by side, a pixel for a cell, made once
from the rows of the icon's planet (`TurningPlanet`); an animation moves the part of it that shows (`contentsRect`), face
by face. The moon steps round its orbit the same way. The line only changes its opacity.

- The system's render process runs these animations. They cost the app nothing while they run, and they go on while it is
  busy, which it is at the start: making the tabs and laying out the first rows stop the main thread for some tenths of a
  second each.
- A view that is hidden or leaves its window takes its animations off. Twenty pictures on their way are twenty layers.
- With "Reduce Motion" the planet has no animation but its brightness.

In a pull the planet lies in UIKit's own control (`UIRefreshControl.showPlanet()`), whose spinner is made clear. The
control keeps its gesture, its size and its times, so nothing changes in how the list places its rows (decisions 0001 and
0002). SwiftUI's `.refreshable` hands nobody its control: `refreshesWithPlanet()` looks for it in the views around the
list, and where it finds none the system's spinner stays.

## Why not

- **SwiftUI's `TimelineView` with a `Canvas`, or its own repeating animations:** they draw on the main thread for each
  step, in every row that loads, and stand still when the app is busy.
- **A video, a GIF or the pictures of an animation as files:** larger, with one size and one colour.
- **A refresh control of the app's own:** the timeline's rules around the end of a pull are made for UIKit's (0002).
