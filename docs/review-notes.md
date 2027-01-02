# Notes for Apple's review

What stands under "Notes" in App Store Connect for whatever in the app is not obvious (App Review Guideline 2.3.1). A
change that hides something, or moves the way to it, changes this file in the same pull request.

## The far side of the moon

> The app has a page of playful settings that is meant to be found by the user: "The far side of the moon". To open it:
> Home, the account picture at the top left, "Settings", "About Astrenza", then tap the planet at the top seven times.
> "About Astrenza" says on the screen that there is something to find there. The page only changes how the app looks:
> the start screen, small animations, a list of the animations seen so far and how quickly the app opened. "Nothing but
> text" shows the same posts of Home as plain words, and a tap on a line opens the picture or the post it names. Its
> section "Chill" has three pixel scenes that fill the screen until a tap, with a clock and posts of the user's own
> timeline on them if the user turns these on. The screen stays on meanwhile, except in Low Power Mode or at a low
> battery. Nothing on it is needed to use the app, nothing is sold there, and it changes neither the content shown nor
> what is sent. After the first visit it has a row of its own at the end of "About Astrenza".

## Push servers

Only for a version built with push (`ASTRENZA_PUSH`).

> Notifications are off until the user turns them on: Home, the account picture at the top left, "Settings", "Notifications".
> With "A push server" the user picks a server that watches their relays, or types the address of one. The servers speak an
> open protocol and belong to different operators; each one's page says what it learns before the button "Turn on". The text
> of a notification is encrypted for this iPhone. A server of ours hands it on to Apple and cannot read it, and the app's
> notification service extension decrypts it on the phone. The extension connects to nobody, and stores which
> notifications it showed and the code a server wants back. Announcing direct messages, and the new posts of chosen people,
> are two switches on the server's page that are off until they are tapped, each with what the server learns by it.
