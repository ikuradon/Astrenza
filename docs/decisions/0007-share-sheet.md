# 0007: The share sheet is UIKit's

Status: accepted (docs/spec.md, "Writing": Share offers the post's `nostr:` address).
Date: 2026-12-23.

## Decision

Share opens `UIActivityViewController` in a SwiftUI sheet (`AccountWriterModifier`), with the address as plain text. It
is presented once for the whole account, not by the row that was tapped.

## Why not `ShareLink`

- `ShareLink` takes what it shares before the tap. The address names a relay the post can be found on, which only the
  sync knows, so every row on screen would have to ask for it ahead of a tap that rarely comes. An item that answers
  later (`ProxyRepresentation` with an async exporter) is deprecated.
- An address without that relay needs no question, but an app that does not know the author would not find the post.
- A row's cell may be reused while the sheet is open.
