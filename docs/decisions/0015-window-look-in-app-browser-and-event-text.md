# 0015: Three small uses of UIKit for what the settings choose

Status: accepted (docs/spec.md, "Display", "Links", "Show event").
Date: 2026-12-26.

## The look of the whole app is set on its window

"Appearance" and "Text size" are set as `overrideUserInterfaceStyle` and `traitOverrides.preferredContentSizeCategory` of
the app's window (`WindowLook`), by a view without content behind the app's first one. Everything over the window takes
them over from there: sheets, alerts, menus and bars, and the cells of the lists. Without a choice both are taken off
again.

- **`preferredColorScheme`** does not reach a sheet that is open, and `nil` does not bring iOS's own back while one is:
  the settings are such a sheet.
- **`dynamicTypeSize` as a modifier** ends at the bars, the alerts and the menus, which UIKit draws.

**The accent colour goes the same way**, as a trait of the app's own (`AccentTrait`), which UIKit hands down to every
view, SwiftUI's cells in the lists and open sheets included. The colours that follow it, `UIColor.appAccent` and
`accentFill`, are dynamic ones that ask the trait when they are drawn, as the system's ask for light or dark, and the
first is the window's `tintColor`. So another accent is no new value anywhere: no row is built or measured again.
SwiftUI's own way, `.tint` at the root, ends at the sheets and at the cells UIKit hosts. Three things do not hear of it
by themselves:

- What SwiftUI draws in the app's first view while a sheet is open over it is drawn anew only when the sheet is gone. The
  trait is bridged to the environment (`\.accent`), and setting it there too is enough.
- A window that is not the app's: the page's (below), the keyboard's with the composer's emoji, and the preview of a menu.
  They copy it, as they copy the look.
- Layers and pictures, which hold a colour and no question. The views that draw the planets and the start register for
  the trait, and pictures are kept by the accent they were made in.

What cannot be reached is the page of `SFSafariViewController`: its bars have iOS's own colours, and the property for
another one is deprecated.

The outline of avatars is no trait: it is read from `AppPreferences.shared` while a view draws (`Shape.avatar`), which
SwiftUI observes in every cell. It changes no size.

The rows take a new text size as they take one from iOS: `CollectionTimelineList` reads the environment and the list
measures its rows anew around the post being read.

## The look of the rows is one more value of the height cache

The spacing, the picture size and whether a post has its buttons (`RowLook`) go the way of the text size: from the
environment into `CollectionTimelineController.update`, from there to the cells and the offscreen host that measures
them, and into `RowHeightCache.Key`. A change is a rebuild that keeps the anchor, and waits while the list coasts.
Nothing in how rows are placed, compensated or held changed for it.

"Show people as planets" is no part of that look: which name somebody has is content. It goes the way of a name the user
gives (`NamesPeople`): one batch declares the rows whose text breaks anew and keeps the anchor, and while the list
coasts they wait.

## Links open in `SFSafariViewController`

`WebLinks` opens it. SwiftUI's `openURL(_:prefersInApp:)` does much the same, but a cell of the timeline and a menu of
UIKit's have no environment to ask, and the settings' choice has to be one place for all. A signer's page opens the same
way.

The page goes back with a swipe from the left edge while there is a page to go back to, and closes with one at its first
page, but only in its own style, `fullScreen`. That style takes the screen below out of its window: SwiftUI ends the tasks
of the account's tabs, and when the page closes Home is built anew, with every uncovered post covered again and the posts
below it moved. So **the page has a window of its own** (`PageWindow`), above the app's and clear. What `fullScreen`
takes out of that window is an empty view controller, and the app's window stays whole below and shows while the page is
drawn away.

- The empty view controller appears once before the page and once after it, whatever closed the page, and not when a swipe
  is given up half way. That second time the window goes, and the app's is the key window again: what was first responder
  there still is, and its keyboard comes back.
- The look chosen for the app stands on the app's window alone (above), so the page's window copies it when it opens,
  the accent too. Nobody can change it while a page is open.
- VoiceOver would go through both windows. The page's is modal for it, answers the two-finger scrub, and hands VoiceOver
  back to where it was.

**Closed by its button the page flies back into its card** (`PageFlight`), as the viewer's picture does (decision 0009).
The page is a subclass, `WebPage`, for its `dismiss(animated:completion:)` alone: iOS calls that for the button and for
the swipe, and the app for everything else.

- UIKit's way is a `transitioningDelegate` of one's own. Setting it takes the swipe from the left edge away, as another
  style does, because the swipe asks iOS's. So the page asks iOS's too: that one has an interaction controller only
  while a finger swipes, and then the page leaves the closing to iOS. It does the same when no animation is asked for,
  while it comes or goes already, and while something is open over it.
- The page's own view flies, scaled and masked, in the page's window, and is dismissed without an animation once nobody
  sees it. Home is not laid out for it, and the empty view controller and the window go the way described above.
- While it flies the page takes no touch, and its window takes them all. Safari's button stands over the accounts' menu
  of Home: the second tap of a double one would open that.
- Where the card is, is asked when the page closes and not when it opens, of the view behind it that a long press finds
  it by (decision 0008): the list below may have got new posts meanwhile.

A post's page keeps iOS's slide. UIKit's zoom for a pushed page can leave its source hidden after a swipe back on a
phone, which would be a post missing in the list, and the pull down that closes such a page is the pull for new answers
here.

Without a window of its own the page can only be `pageSheet`, which a pull down closes, or `overFullScreen`, which only
the button does: both ignore the swipe. A browser of our own on `WKWebView` would have neither the user's content
blockers nor the reader, and the app could see what somebody does on a page.

The page runs outside the app's process and shares nothing with it. "Open links in their apps" asks iOS with
`universalLinksOnly` first, which opens an app or nothing. Only `http` and `https` get there (`HomeTextLink`).

## The JSON of an event is a `UITextView`

Of a selectable `Text` only the whole can be selected. `EventText` is a text view that neither scrolls nor takes a key,
in a sheet of its own, away from the lists: it brings gesture recognizers, which no row may have (decision 0008,
`scripts/tests/test_gesture_sources.py`).
