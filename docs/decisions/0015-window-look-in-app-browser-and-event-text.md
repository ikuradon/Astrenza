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

The rows take a new text size as they take one from iOS: `CollectionTimelineList` reads the environment and the list
measures its rows anew around the post being read.

## The look of the rows is one more value of the height cache

The spacing and the picture size (`RowLook`) go the way of the text size: from the environment into
`CollectionTimelineController.update`, from there to the cells and the offscreen host that measures them, and into
`RowHeightCache.Key`. A change is a rebuild that keeps the anchor, and waits while the list coasts. Nothing in how rows
are placed, compensated or held changed for it.

## Links open in `SFSafariViewController`

`WebLinks` presents it over the topmost view controller. SwiftUI's `openURL(_:prefersInApp:)` does much the same, but a
cell of the timeline and a menu of UIKit's have no environment to ask, and the settings' choice has to be one place for
all. The style is `pageSheet`, which iOS closes with a pull down, and not the page's own `fullScreen`: that one takes the
screen below out of the window, SwiftUI ends the tasks of the account's tabs, and when the page closes Home is built
anew, with every uncovered post covered again and the posts below it moved. `overFullScreen` leaves Home alone too, but
only the button closes it: the page has its swipe from the left edge in `fullScreen` alone. A signer's page opens the
same way.

The page runs outside the app's process and shares nothing with it. "Open links in their apps" asks iOS with
`universalLinksOnly` first, which opens an app or nothing. Only `http` and `https` get there (`HomeTextLink`).

## The JSON of an event is a `UITextView`

Of a selectable `Text` only the whole can be selected. `EventText` is a text view that neither scrolls nor takes a key,
in a sheet of its own, away from the lists: it brings gesture recognizers, which no row may have (decision 0008,
`scripts/tests/test_gesture_sources.py`).
