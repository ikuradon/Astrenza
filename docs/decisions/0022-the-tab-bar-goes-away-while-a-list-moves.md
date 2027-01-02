# 0022: The tab bar goes away while a list moves

Date: 2027-01-02.

## Decision

While a finger, or the swing it gave, moves a list, the tab bar slides away; once the list rests it comes back (a
setting, off at first). No inset may change while a list decelerates (TL-1), so a trial came first: an app with a
`TabView`, a list as ours and a plain `List`, which wrote down the safe areas, the list's frame and its insets in every
frame, and touches that came down on the bar at a given moment. Measured on iOS 27.3 in the simulator:

- **The bar's own transform changes nothing else.** No safe area, no frame of the list and no inset was another one in any
  frame, while the finger moved the list, while it decelerated and at rest; nor when a badge changed or a layout was
  forced while the bar was away. It came back to exactly its place, with the button for a new post in the bar (decision
  0021) and without.
- **Moved by UIKit, it takes no taps on its way.** `UIView.animate` with `allowUserInteraction` and
  `UIViewPropertyAnimator` both set the end at once: a touch is tested against where the bar is going. With the transform
  set anew in every frame, each touch that came down where the bar was drawn chose the tab, on the way out and back, and
  each beside it went to the list.
- **A new frame under a transform is kept wrong.** iOS sets the bar's frame when the phone is turned and when a screen
  without the bar is opened (a conversation). On a view with a transform that moves its middle, and the bar stood 103
  points too high from then on. So each step puts the middle where the bar's place at the bottom has it.

`BarFold` is that: one for each bar, told by every list that it moves (`moved(_:)`), with a display link that runs from
then until the bar is back. `BarFinder`, which the gate of decision 0021 had already, gives it the controller of the bar.
The timelines tell it from `scrollViewDidScroll`; the lists that SwiftUI draws have `takesBarAway()`, which finds the
collection view behind them as `refreshesOnPull` does.

Under Reduce Motion the bar's `alpha` goes in the same steps. Below a hundredth iOS gives a view no touches, which is
when nothing of it is seen either.

## Why not

- **`UITabBarController.setTabBarHidden(_:animated:)`:** it changes the bottom inset from 83 to 34 points at once, in the
  middle of the deceleration, and what floats over the list jumps by 49.
- **`tabBarMinimizeBehavior(.onScrollDown)`:** iOS's own shrinks the bar to the shown tab on the way down and brings it back
  on the way up, not when the list rests.
- **`toolbarVisibility(.hidden, for: .tabBar)`:** the same change of the insets, and a new layout of the screen.
- **A bar of the app's own:** it would have to bring everything the system's has.

## Consequences

- With a new iOS, turn the phone and open a conversation right after a swipe, and look at where the bar is afterwards.
- While the bar is away or on its way, a display link runs. It ends with the bar in its place.
