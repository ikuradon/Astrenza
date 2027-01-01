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

## The other planets

What turns is a `PlanetScene`: strips of prepared pictures for the ball, for what the moon leaves behind it and for
whatever goes round in the moon's place, and the places of the moon on its way. Today's planet is one of them, so the
view (`LoadingPlanetView`) moves every kind the same way, with one to three more animations and nothing per frame. The
kinds are a short list (`PlanetKind.all`), as the pull's drawings are: a name, how often it comes, and a function that
draws it. One more is one more entry.

- The parts of a comet's tail or of a ring that lie behind the planet are cut out of its pictures by the planet's
  outline, so one layer over the planet is enough for what goes behind and before it.
- `PlanetPick` says which kind turns: one for all planets at the same time. It counts those that turn, and throws the
  dice for the next while the present one turns. That one's pictures, for three sizes in three colours, are then made
  off the main thread (2 to 5 ms optimized, some 2 MB for a comet), once; when they are not there in time, today's
  planet turns. Nothing is made at the start of the app. It keeps the throw and not the kind, as "How often" on the far
  side of the moon may change before that one turns.
- The eyes (`PlanetEyes`) are one layer, made of 20 small pictures. Its animation begins with the planet's and keeps it
  out of sight for five seconds, so no timer runs for it. It repeats after two of the moon's ways round.
- The fixture account and the unit tests have today's planet. `-AstrenzaPlanet comet` names another in a debug build.

## What is there already

`LoadingShare` is how much of what is waited for is there, and `OrbitLight` shows it: two more layers over those of the
dots, with the same dots at full strength, and only as many of them as are lit. A new number sets their path once. Several
dots at once light up in turn by one animation of that path, 0.06 s for each. Nothing runs between two numbers. On the
ring's planet it is the ring's picture once more, cut out by a mask.

- **Relays:** the sync says with each answer who was asked and who answered so far (`RelayAnswers`), for the question of
  one screen. A relay is among those that answered once nothing it was asked for is left to come. That it sent a page is
  said too, with nobody new among them: the end of a pull goes by that (`PullRule`). `ListPulls` keeps the answers for the
  pull that runs and for the list that has no post (`RelayWait`), where only the planet and its line observe it: an answer
  lays out no list.
- **Relays that are asked again:** that all of them answered is not the whole then, and `RelayAnswers.reached` says how
  much is. `DiscoveryShare` counts the phases of a discovery. Where nobody knows how many questions follow
  (`RelayAnswers.goingOn`), one part more than there are relays is missing. It never grows less.
- **Bytes:** a load tells the task it runs in (`LoadProgress`), 24 times at most, and nothing when the server does not say
  the length or packs the body. A value of the task, as the picture cache, the route to a preview server and the sign-in
  there lie between the picture's box and the loader. `PictureArrivals` keeps it for each picture and use apart, so a step
  of one updates one planet, until the last load of it ended: two lists may have one each. The full screen has a
  `PictureArrivals` of its own, as its load has nothing to do with the list's.

## The moments and the quiet places

The surprises that are no waiting (`Loading/Moments`) are a `SurpriseView`: a function (`SurpriseDrawing`) puts layers
round the middle of a view and gives them their animations. One view for all of them.

- **Nothing half played is left.** The layers are made when the view comes into a window, and are gone when it leaves it or
  is hidden, as a cell is that scrolled away. A layer that moves for a moment is out of sight by its own values, so
  whatever stops its animation leaves nothing. SwiftUI shows a moment at a button (`PostMoment`) only on the post that was
  tapped, and only while that post's heart or repost holds: a cell that draws another post drops it in the same update.
- They lie over or under a symbol, in the line's own place, or in blank room that is part of the row anyway
  (`EndFlag`), so no row changes its height by them and the timeline has nothing to declare (TL-1).
- Chance picks when the tap or the line comes (`SmallMoment.next`), from a short list with their shares. With the fixture
  account and in the unit tests only those come that `-AstrenzaMoments heart-planet,line-planet` names.
- The moon at the ring round "…" is SwiftUI's, as the ring is: it moves only when a relay answers, for 0.3 s, with the
  ring's own animation. The three that land are a `SurpriseView` over the dots, which stay out of sight for as long.
- The stars of a pull (`PullStars`) are a function of how far the list is open, like its drawings, in a view of their own
  that lies under all of them. So they go out by themselves while the list goes back after the lift.

## The page that plays with them

"The far side of the moon" (docs/spec.md) sits on the lists above and has none of its own: `LaunchShow.all`,
`LaunchOpening`, `PullDrawing.all`, `PlanetKind.all` and `SmallMoment` name what can be chosen and what can be found
(`AppSurprise`), and a test fails when one of them is missing there. `FarSide` holds the choices. The four places that
roll the dice ask it first (`LaunchMoment.plan`, `PlanetPick`, `PullDrawing.next`, `SmallMoment.next`), after the
question whether anything may move at all.

- **What was seen is told by the view that shows it.** A `MovingView` that comes on asks once, after its moment, whether
  it is on the screen, and again each second while it waits below the end of a list; one whose surprise was found already
  asks nothing. The start tells it when its cover is gone, a pull when the drawing is whole. The views on the page draw
  the same things without telling anybody.
- **The samples run only while their page is on the screen.** The planets and moments are the views of the app. The pulls
  are a `TimelineView` with a `Canvas`, which this decision is against for a list that loads: here there are four of them
  on a page that does nothing else, and a finger is played, so each step needs a new drawing anyway. They take 13 to 19%
  of a core in a debug build on a simulator (2026-12-31), the planets on their page 5%. With "Reduce Motion" and in Low
  Power Mode it is paused.
- **The little pictures of "What was found"** are the drawings once more, each held at one moment (`LaunchStage` had that
  for "Reduce Motion", `SurpriseDrawing.drawStill` is new), drawn into an image of 72 points when its cell is first seen
  and kept while the page is open.
- **A start that is played** is the same view in a full-screen cover with a clear background, so that it gives way to the
  page as it does to Home. It has no `LaunchMoment`, and without one nothing is written down.
- Another day is a date in the plan of a played start and a kind of planet. It is held in memory only, and the app's clock
  is not touched: nothing else in the app has another day.

## Scenes that fill the screen

Chill mode (docs/spec.md) has no layers. A `ChillScene` is a function of a frame number and of a throw with a seed: it
draws 98 by 212 cells, each the number of one of the scene's sixteen colours. `ChillStage` lets the surprise come and
makes a picture with a pixel for a cell, `ChillPainter` does that in an actor off the main thread, and SwiftUI shows it
across the screen without smoothing. `ChillRun` asks for ten a second. One more scene is one more entry in
`ChillKind.all`.

- **Why no layers here.** What this decision puts into layers is one picture that moves, or a short round of them. Flames,
  mist and what a drop shows of the town behind it are another picture each time, and what a cell becomes hangs on what
  was under it. As prepared pictures a minute without a repeat would be 600 of them, 50 MB. And nothing is won: layers go
  on while the app is busy, and here it does nothing else.
- **What it costs.** In an optimized build on a simulator (2027-01-01), a minute of each with the clock and the posts
  took 3.4% of one core for the rain, 3.5% for the fire and 4.3% for the moon, and the page under them alone 0.4%. The
  memory grew by 5 to 6 MB and stayed there. A picture takes 0.13 to 0.28 ms to draw, so nearly all of it is SwiftUI
  that lays out and hands over ten times a second. A debug build takes 13 to 19%. No phone was measured. All three stay
  as they are.
- **A loop of its own**, in a task that SwiftUI ends when the app leaves the front or the scene goes: each picture is due
  0.1 s after the one before, with 20 ms for the system to put wake-ups together, and none is made up for after a wait. A
  still picture sleeps until the minute is over. A `TimelineView` would draw on the main thread and keep its own time.
- **The screen** is kept on by `ScreenAwake`, which looks at the battery and Low Power Mode with each picture and is told
  to let go where the loop ends, however it ends, and by whoever drops it. When the whole app goes, iOS takes it back.
- **It lies over the page** in a full-screen cover with a clear background, as a played start does. So nothing under it
  appears or disappears, it can come and go cell by cell, and Home hears nothing of it (TL-1). `CoveredLists` keeps a tap
  on the status bar from the lists below.
- **The posts** are read from the rows of the Home tab when one is due (`ChillPosts`). Nothing observes the list, nothing
  is written, and what may not come is left out in one place (`ChillPost`).

## The planet of a link card

It lies over the plain card (`ComingPage`), in the room that is kept there for the button of mobile data, so no row
changes its height by it and the timeline has nothing to declare (TL-1). It has the wait of a picture's box. Pages are
still read only while the list rests: what they say makes their card higher, and a height that changes while the list
glides would wait for its end anyway.

## A pull

A pull is the app's own (`ListPull`), the same for the timelines and for the lists SwiftUI draws. The finger, the list's
resistance and its bounce stay UIKit's:

- `ListPull` observes the list's `contentOffset`, and is told by the list's own pan recognizer when the finger was lifted.
  It has no recognizer of its own, so nothing can hold the list's pan back (decision 0001).
- How far the finger is goes through `PullReach`, which says when a lift refreshes and when the finger is told.
  `PullFeedback` is the one place that makes it feel something, and asks the settings whether it may ("Haptics").
- At a lift beyond the threshold `ListPull` adds 74 points to the content inset, the band in which the planet turns, and
  UIKit's bounce comes to rest at it. At the end it takes them out without moving the list, which then goes back to its
  top by the bounce, if that still runs, or by a scroll animation. The rules in decision 0002 ("Home on the account's
  sync", "Hold") say what may happen meanwhile.
- A finger may pull again while the planet turns. What arrives waits then too, and the 74 points stay until the lift when
  the refresh ends meanwhile (`ListPull.isHeld`). UIKit places a list under a finger by how far it stands beyond its
  inset, so either change would make it jump at the finger's next movement, by 30 to 60 points.
- `refreshesOnPull()` looks for the collection view behind a SwiftUI list in the views around it. Where it finds none, the
  list cannot be pulled; `RefreshesOnPullTests` looks for it in Messages and in Search. It also gives the list a
  `UIRefreshControl` that it takes out of the view at once: a finger that draws a list down in a sheet moves the
  sheet, unless the list has one.

While the finger pulls, nothing is an animation. A `PullDrawing` is a function of the distance, called for every new
offset and drawn with Core Graphics into a view of 110 by 96 points in the same frame. It decides nothing, and one more
is one more entry in `PullDrawing.all`. All of them come to the planet's first face with the moon at the left of its
orbit, where the turning planet begins that takes over at the lift (`LoadingPlanetView.takeOver(from:)`). Only the sling
leaves both elsewhere, and says where: from there they go to their places in 0.45 s, and the moon's way round begins
then. Until 2026-12-30 that way held its first step from the start on, and Core Animation let it win over the flight: the
moon stood on its orbit at once. A debug build draws the one named with `-AstrenzaPullDrawing`.

Measured in a debug build on a simulator with 60 frames per second (2026-12-26): twelve quick pulls down and back, three
with each drawing, lost none of their 1,188 frames, and neither did three with a plain `UIRefreshControl`. Following the
finger takes 0.1 ms of a frame and drawing 0.15 to 0.3 ms; the first drawing after a start takes 8 ms.

## Why not

- **A line at the bottom of a picture's box**, which grew lighter and darker (until 2026-12-26): most pictures were there
  before anybody saw it change, so it looked like a line that does not move.
- **SwiftUI's `TimelineView` with a `Canvas`, or its own repeating animations:** they draw on the main thread for each
  step, in every row that loads, and stand still when the app is busy.
- **A video, a GIF or the pictures of an animation as files:** larger, with one size and one colour.
- **UIKit's `UIRefreshControl`, or SwiftUI's `.refreshable`, which has one** (until 2026-12-26): it refreshes at its
  threshold while the finger is still down, and no way back takes that away. What it lets the finger feel, when, and its
  height are its own.
- **The planet over the list, without a band:** it would lie on the text of the first post for up to ten seconds. The list
  would go back to its top at each lift, and what arrives would have to wait for that too. In the band the planet covers
  nothing, and the posts a pull brings fill it, so the end moves nothing.
- **A gesture of the app's own for the pull:** it would have to be told apart from the list's pan, and to do again what
  UIKit does with the list past its top.
- **Layers for the drawings under the finger:** one of them takes the planet apart into its 200 cells and more, each at a
  place of its own in every frame.
