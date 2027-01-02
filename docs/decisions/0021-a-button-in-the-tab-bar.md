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

So `AccountTabBar` has a small piece of UIKit (`BarGate`), and that is all it is for:

- A controller without a view of its own in the background of Home's tab finds the `UITabBarController` above it.
- `Keeper` stands before the delegate SwiftUI set there. It answers for the button's place in the bar alone and hands on
  everything else, asked for now or by a later iOS (`responds(to:)`, `forwardingTarget(for:)`). SwiftUI's own goes on
  hearing of every other tap, also the second one on the tab that is shown.
- It tells the button by its place from the left, since a `UITab` made by SwiftUI bears no name of ours.
- The binding refuses it as well. Should a later iOS not ask the delegate, the button flashes and still works.

**The tab that makes room is no tab at that time.** Its first screen is pushed over Home (`PushedRoute.Target.tab`), and what
it opens comes onto Home's stack. `AccountTabsModel.show(_:)`, `path(of:)` and `isCovered(_:)` know where a tab is, and
everything that leads to one asks them.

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

## Consequences

- With a new iOS, tap the button and look at what is behind the composer first.
- iOS moves its glass towards the button under the finger and back. That is its answer to every touch of the bar.
