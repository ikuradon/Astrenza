# 0013: The composer changes its text through the text view

Status: accepted (docs/spec.md, "The composer").
Date: 2026-12-25.

## Decision

The composer's text is SwiftUI's `TextEditor(text:selection:)`. The binding tells the app where the cursor is; the app
never sets it. What a tap puts into the text (a sign, a picked name, a hashtag) goes to the text view that has the
keyboard, as an action to the first responder (`ComposerTextEdit`), which calls `UITextView.replace(_:withText:)`. The
binding then brings the new text and the new cursor back, in the same call.

- **The cursor stays at the place of the change.** `TextEditor` does not carry out a selection the app sets (measured on
  iOS 27.3: set with the text, before it or after it, the cursor stood at the end of the text each time).
- **The change can be undone**, like something typed.
- **A conversion is ended first**, with `unmarkText()` on the same way. That happens at a tap and never while somebody
  types: a text that is set while the keyboard converts Japanese loses what is marked. For the same reason nothing in the
  text is coloured.
- The first responder must be the composer's text. When the keyboard is in the line for the reason, the tools give it to
  the text first and make their change once it is there.
- **Another post of a thread is set on the text view itself** (`ComposerEditor.show`). While `TextEditor` has the keyboard
  it went on showing the post before, although its binding had the next one (seen on iOS 27.3; why is not known). The undo
  steps of the post before are forgotten with it.

`ComposerWritingTests` show the composer on a screen and write into its text view with marked text.

## Why not

- **A `UITextView` of the app's own** (`UIViewRepresentable`): it would do the same, and the app would have to rebuild
  what `TextEditor` brings: focus, text sizes, the space for the keyboard, VoiceOver. It is the next step should the
  composer need more of the text view than this one change.
- **Setting the text and leaving the cursor at the end:** a name put into the middle of a sentence sends the writer to
  its end.
