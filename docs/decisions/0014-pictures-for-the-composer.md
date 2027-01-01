# 0014: The camera, and what was copied, come through UIKit

Status: accepted (docs/spec.md, "Pictures in a post").
Date: 2026-12-26, changed on 2026-12-31: a copied picture could not be pasted on a phone; on 2027-01-01: words got lost.

## Decision

- **The camera is `UIImagePickerController`** in a full-screen cover, for one photo. SwiftUI has none.
- **Everything that is pasted goes through the text view's `pasteDelegate`** (`ComposerEditor`): from the menu over the
  text, the keyboard's own suggestion, Command-V, something let go over the text, and the app's two buttons, which hand
  what they got to the text view (`paste(itemProviders:)`). The text view's `pasteConfiguration` takes files and folders of
  any kind, but no bare "item": that is a picture of the post while it is moved, and it may come over the text.
  `CopiedThing` says of each thing by its kinds what it is: words, which go into the text; pictures, which the composer
  takes; or neither, which gets a sentence.
- **The composer's text view says itself that it can paste.** `UITextView` answers `canPerformAction(paste:)` with yes
  for a text alone, whatever its paste configuration takes and although `canPaste(_:)` says yes (measured on iOS 27.3).
  So "Paste" was missing from the menu for a copied picture, and the keyboard's suggestion and Command-V did nothing:
  the delegate was never asked. The class of that text view is SwiftUI's, so the one object gets a class made at run
  time, below its own, that changes this one answer. Observing a value of an object (KVO) does the same to it.
- **The two buttons are the system's `PasteButton`**, one at the end of the empty text and one in the menu. A tap on it
  is the permission: iOS does not ask, and before the tap nothing is read. What the app asks the clipboard by itself is
  `hasImages` and `numberOfItems` alone, for which iOS neither asks nor says anything.
- **What is pasted comes as files.** `loadFileRepresentation` gives a copy, which is mapped and not read: a file of 500
  MB that calls itself a picture is not held in memory. The Files app has no address on the clipboard but the file under
  its own kind (`public.jpeg`), beside one of its own. An address of a file, as other apps copy it, is opened as one
  from the file picker is.
- **Words come as a finished text.** The delegate loads them itself and answers with them. `setDefaultResult()`, with
  which the text view loads them, lost the words in about one of three pastes into an empty text (iOS 27.3).
- **An address is looked at before it goes into the text.** That of a file has the same kinds as that of a web page, and
  would name the file and its folders in the post.
- **Pictures in a part of a web page** are in its RTFD, which Safari copies beside the words. It is read without the
  network, unlike HTML.
- **Files come from SwiftUI's `fileImporter`**, the order of the pictures from `reorderContainer`. Neither needs UIKit.
- **All of them end in `PreparedPicture`**, which draws the picture again: place, camera and date stay behind whatever
  way it came. A file is never changed or deleted; what is read of it is a copy.

The permission is asked for before the camera opens: with a refusal the camera would show black and say nothing. The
sentence for it is in `Config/Info.plist` and, in both languages, in `InfoPlist.xcstrings`.

`ComposerPasteTests` hold what becomes of each kind, and that "Paste" is offered for it. `ComposerPasteUITests` paste
what another app copied.

## Why not

- **A camera of the app's own** (`AVCaptureSession`): focus, light, lenses, zoom and turning would all be the app's to
  build, for a button that is used now and then.
- **`allowsEditingTextAttributes`** makes the text view offer "Paste" for a picture, and "Format" with bold and italic
  too.
- **`pasteDestination` of SwiftUI** (iOS 27) on the editor or around it: the menu had no "Paste" with it either.
- **A responder further up** that can paste, such as the app's delegate: the menu over the text did not ask it.
- **A `UITextView` of the app's own:** see decision 0013. It would make the class at run time needless, and is what to
  do should a later iOS not take it any more. Until then the two buttons go on working.
- **The clipboard read by a button of the app's own:** iOS asks each time whether the app may.
