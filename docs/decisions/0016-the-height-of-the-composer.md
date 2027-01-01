# 0016: The composer's sheet has one height, which the app sets

Status: accepted (docs/spec.md, "The composer").
Date: 2026-12-31.

## Decision

The composer opens low on the keyboard, grows with what is written, and is pulled to full and back. The system has sheets
with several heights for that. They do not work with a keyboard (measured on iOS 27.3): **a sheet with more than one
detent goes to its largest one as soon as the keyboard shows**, whatever is selected, also when the larger one is a
`.height`, a `.fraction` or a custom one, and setting the selection does nothing until the keyboard is gone. A sheet with
one `.height` stands on the keyboard and goes with it when it comes, changes or leaves.

So the sheet has one detent at any time, and the app changes its number:

- **`ComposerSheet` says how high it is**: a small model without a view. It is told how high each part around the text is,
  how high the text is, and where the keyboard begins; the sum is what is needed. No part's height depends on the
  sheet's, so there is no loop between the two. The text's height is the text view's `contentSize`, observed
  (`ComposerEditor`), which also has the lines that are still being converted. Nothing is set on the text view.
- **The room of one part is always counted**, whether it shows or not: the line that says whom the post tells
  (`ComposerPeopleLine.height`). It comes in the middle of a word, and the sheet, which stands on the keyboard, would lift
  the text by it. The text has that room while the line is not there. Low is 32 points higher for that, but in a reply,
  where the line took the place of one above the text. On a phone held sideways the line stands between the tools instead:
  the keyboard leaves the text little more than a line there.
- **The detent is asked for at every step of an animation** (`ComposerSheetDetent`, an `Animatable` modifier). SwiftUI does
  not animate a change of the detents: the sheet jumped in one frame.
- **Two numbers are the system's, measured**: over the keyboard it adds the room of the home indicator less its own margin
  (28 points) to the height asked for, and it draws a sheet that is not full at 0.96 of its size. A height above all there
  is gives the full sheet.
- **The pull is a pan of the app's own** (`ComposerSheetPull`), because the system's only knows closing with one detent. The
  sheet's pan and the text's wait for it, and it does not begin where they are meant: a pull that closes, a long text that
  scrolls, the cursor, a selection, a finger that rested on the text. That last one the text view's own long press has by
  then, which moves the cursor with it: a pan that begins beside it closed the sheet under somebody who placed the cursor.
- **A second pan only looks on while the system's closes.** With the keyboard there, the system's own ends by putting the
  keyboard away and leaves the sheet open. This one closes it then.
- **The handle is a button**, where the system has its own. With one detent the system's does nothing but put the keyboard
  away, for VoiceOver too. It lies under the two pans, as a pull is to begin on it. Under the button with the account's
  name it is 16 points high instead of 28 and wider: it lay over the upper edge of that button, where a tap then moved the
  sheet.
- **The answered post is no part of the sum.** It gets as many lines as are left beside the parts and three lines to write
  in, or one line beside one, and nothing where that is too much.

`ComposerSheetTests` hold what the height follows from, `ComposerHeightUITests` the pulls on a screen.

## Why not

- **Two detents, and the keyboard put away or shown again around a change:** the keyboard would leave at every pull.
- **`UISheetPresentationController`:** SwiftUI's sheets are its own, so the same is to be expected of its detents; it was
  not tried by itself. Its `animateChanges` would save only the steps of an animation, for a way around SwiftUI.
- **A presentation of the app's own, or a panel in Home:** it would have to bring what a sheet has: the dimmed screen
  behind it, closing at a tap beside it, sheets above it, VoiceOver, sideways and the keyboard. It is the next step should
  a later iOS move a sheet with one height.
- **"Post" at the keyboard instead of a low sheet:** it would stand in the row of tools, whose place the suggestions take.

## Consequences

- With a new iOS, look at the composer on the keyboard first: whether it stands on it, and whether several detents hold by
  then. The two numbers above have no name in the SDK.
- A menu in the composer leaves the keyboard where it is, and the sheet with it. But iOS mostly takes the bar of words off
  the keyboard while a menu is open: the sheet goes 27 points down with it, and back when the menu closes. Making the
  sheet higher for that long was tried. A new height counts only once the keyboard has moved, so the sheet went down and
  up again at the opening, and up and down at the closing.
- What is added to the composer goes into one of the parts `ComposerSheet.Part` names, or the sheet is too low by it. What
  comes by itself while somebody writes needs its room from the start.
