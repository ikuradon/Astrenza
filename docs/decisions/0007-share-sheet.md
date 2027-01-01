# 0007: The share sheet is UIKit's

Status: accepted (docs/spec.md, "Writing": Share offers the post's `nostr:` address).
Date: 2026-12-23.

## Decision

Share opens `UIActivityViewController` in a SwiftUI sheet (`PostQuestions`), with the address as plain text. It
is presented once for the whole account, not by the row that was tapped.

## Why not `ShareLink`

- `ShareLink` takes what it shares before the tap. The address names a relay the post can be found on, which only the
  sync knows, so every row on screen would have to ask for it ahead of a tap that rarely comes. An item that answers
  later (`ProxyRepresentation` with an async exporter) is deprecated.
- An address without that relay needs no question, but an app that does not know the author would not find the post.
- A row's cell may be reused while the sheet is open.

## A picture

A picture is shared as a file, and so is one that goes to Files (`UIDocumentPickerViewController(forExporting:)`): its
bytes stay as its site has them, where a `UIImage` would be written anew. `PictureKeeper` loads it first and presents the
sheet from UIKit, over whatever is on the screen then. The tap comes from a menu of UIKit's in a list or in the full
screen, neither of which has a SwiftUI view to open a sheet from, and the two are not on the screen at the same time.

For Photos the app asks for leave to add and for nothing else (`PHAccessLevel.addOnly`), and hands over the same bytes
(`PHAssetCreationRequest.addResource(with:data:options:)`). `UIImageWriteToSavedPhotosAlbum` would take a decoded picture
and save another file.
