# 0021: A button in the tab bar, and the tab that makes room for it

Status: accepted (docs/spec.md, "The compose button").
Date: 2027-01-02.

## Decision

The button for a new post can stand in the tab bar. SwiftUI has tabs there and no buttons, so it is a tab that is never
chosen: a tap opens the composer and the shown tab stays. Measured on iOS 27.3, picture by picture of a recording:

- **Refused in the binding of the selection, it flashes.** `TabView` asks nobody: UIKit chooses the tab, SwiftUI hears of
  it and puts the old one back. The tab's own empty screen showed for about six pictures before the composer came.
- **Refused by the tab bar controller's delegate, nothing shows.** `tabBarController(_:shouldSelectTab:)` returns false
  before anything is chosen: the screen behind is the same in every picture, and the selection never changes.

So `AccountTabBar` has a small piece of UIKit, and that is all it is for:

- A controller without a view of its own (`GateFinder`) in the background of every tab finds the `UITabBarController`
  above it. Not in Home's alone: a tab is made when it is shown first, and a tapped notification of another account opens
  that one at Mentions.
- `BarGate` stands before the delegate SwiftUI set there. It answers for the button's place in the bar alone and hands on
  everything else, asked for now or by a later iOS (`responds(to:)`, `forwardingTarget(for:)`). SwiftUI's own goes on
  hearing of every other tap, also the second one on the tab that is shown.
- It tells the button by its place from the left, since a `UITab` made by SwiftUI bears no name of ours.
- The binding refuses it as well. Should a later iOS not ask the delegate, the button flashes and still works.

**The tab that makes room is no tab at that time.** Its first screen is pushed over Home (`PushedRoute.Target.tab`), and what
it opens comes onto Home's stack. `AccountTabsModel.show(_:)`, `path(of:)` and `isCovered(_:)` know where a tab is, and
everything that leads to one asks them.

**Another bar for another choice.** `AccountTabsModel.bar` says what the bar holds, and is the identity of the `TabView`: a
change of it makes the whole `TabView` anew, with all screens in it, under the settings that cover it. One that gets other
tabs in place does not survive it (iOS 27.3). SwiftUI gives the bar its images again and again, mostly once the sheet over
it closes, and the app hangs. Where one tab goes and another comes, UIKit can end the app ("UIViewController cannot be
shared between multiple UITab"). And after a mere change of the order a tab can show another one's screen. A trial app
that changed place, tab and order at random failed within a dozen steps in each of these ways. With a `TabView` made anew
it did 150 steps without a fault.

The paths and the models live in `AccountTabsModel` and go on. A list of posts is another `CollectionTimelineController`
over the same rows then, as it is when a tab that made room is opened again: the source asks it to begin where the last
one was (`HomeTimelineSource.listCame()`, as `PostThreadRows` does).

The disc in the bar is an image that brings its own colours: the bar draws a symbol in those of its tabs.

## Why not

- **The tab hidden, and chosen by the app:** `.hidden(true)` takes it out of the bar, and choosing it ends the app.
- **`.tabPlacement(.sidebarOnly)` or `.defaultVisibility(.hidden, for: .tabBar)`:** six tabs with one of them out of the
  bar give the bar a "More".
- **A button laid over the bar:** it would have to follow the bar's place, its width, its glass and when it is hidden, and
  VoiceOver would read it outside the bar.
- **`TabRole.prominent`:** a circle apart from the bar, at its right alone. The user chooses left, middle or right.
- **A long press on it, for what its fan has:** `.contextMenu` on a `Tab` is for a sidebar. On an iPhone nothing opens
  (iOS 27.3), and a tab has no actions for VoiceOver either.
- **A bar of the app's own:** it would have to bring everything the system's has.
- **The button as a symbol:** the bar hangs less often, and does the rest as before.
- **The old tab out first, the new one in a moment later:** it hung as well.
- **The change only once the settings have closed:** everybody would see it, and the bar fails there too.

## Consequences

- With a new iOS, tap the button and look at what is behind the composer first.
- iOS moves its glass towards the button under the finger and back. That is its answer to every touch of the bar.
