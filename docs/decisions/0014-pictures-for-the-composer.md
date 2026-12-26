# 0014: The camera and pasted pictures come through UIKit

Status: accepted (docs/spec.md, "Pictures in a post").
Date: 2026-12-26.

## Decision

- **The camera is `UIImagePickerController`** in a full-screen cover, for one photo. SwiftUI has none.
- **A pasted picture comes through the text view's `pasteDelegate`** (`ComposerEditor`). The text view that has the
  keyboard gets a `pasteConfiguration` with text and pictures, so "Paste" is offered for a picture too. The delegate gives
  the text nothing for it and hands its data to the composer.
- **Files come from SwiftUI's `fileImporter`**, the order of the pictures from `reorderContainer`. Neither needs UIKit.
- **All of them end in `PreparedPicture`**, which draws the picture again: place, camera and date stay behind whatever way
  it came. A file is read and never deleted; only the copy the photo picker makes for the app is.

The permission is asked for before the camera opens: with a refusal the camera would show black and say nothing. The
sentence for it is in `Config/Info.plist` and, in both languages, in `InfoPlist.xcstrings`.

## Why not

- **A camera of the app's own** (`AVCaptureSession`): focus, light, lenses, zoom and turning would all be the app's to
  build, for a button that is used now and then.
- **`PasteButton`**: a button of its own in the row, where people hold the text and tap "Paste".
- **`pasteDestination` of SwiftUI** (iOS 27) was not tried. It is for a view that has the focus, and here the text view
  inside `TextEditor` has it and answers "Paste" itself. The way through the text view is there already (decision 0013).
