# 0019: The app's id names a domain, and the Debug build is an app of its own

Status: accepted.
Date: 2027-01-01.

| | Scheme | Bundle id | On the Home Screen |
| --- | --- | --- | --- |
| Release | "Astrenza for daily use" | `cat.labo.astrenza` | Astrenza |
| Debug | "Astrenza" | `cat.labo.astrenza.dev` | Astrenza Dev, the same planet in other colours |

`ASTRENZA_BUNDLE_ID` in `Config/Signing.xcconfig` is the one place that says the id. `ASTRENZA_APP_ID` beside it is the
id of the app as it is built, with `.dev` behind it in Debug: what belongs to the app is named after that one, so the two
apps share nothing. These are the extensions (`<id>.notifications`), the group for files (`group.<id>`) and the Keychain
group for push (`<id>.push`, decision 0020). The project puts `.tests` and `.uitests` behind `ASTRENZA_BUNDLE_ID`, and
`Info.plist` makes the name of the background task from the app's id (decision 0017). `Local.xcconfig` can
name another one, since Apple gives an id to one team only and whoever builds the app with their own needs their own.

## Why a domain

The id was a placeholder after the project's address on GitHub. An id cannot be changed once a build was uploaded, so it
names what stays when the repository moves or others look after the app: a domain made for apps, and not a code host, a
person or a team. What may come later begins with it, as iOS wants of an app's extensions.

## Why Debug is an app of its own

With one id, a run from Xcode replaces the app somebody uses every day: a build that is half as fast, over the same
store, settings and keys. Now both are on one phone, and neither sees anything of the other. Each has its own accounts,
which are entered in each, its own settings and its own permissions. iOS lists each under its own name, so a text that
sends somebody to the Settings app says `AppMetadata.nameOnThePhone`. Only the Release app is ever uploaded.

- **The icon** is `DevIcon/AppIconDev.icon`: the documents and pictures of `AppIcon.icon` with other colours of the sky,
  the planet and the ring. `DevIcon/` is among the Release configuration's `EXCLUDED_SOURCE_FILE_NAMES`, so nothing of it
  is in the app people get. A tinted or clear Home Screen takes the colours away, and the name tells the two apart.
- **"App icon" shows the icon the app really has** as its own: the page reads its name from the Info.plist. It is called
  "Pixel planet" in both, and the Debug one is not among those to choose from in the Release app. The start screen and
  what turns while something loads draw the planet in its usual colours in both.
- **The name** is the same in every language, so `InfoPlist.xcstrings` holds no translation of it: one there would win
  over the name of the configuration.

## The names in the Keychain

The five services in `AccountKeys`, and the one in `PushStore`, begin with the new id. They are constants, and the same in both apps: the items are
told apart by the app's access group, which iOS makes of the team and the id.

**Nothing reads the old names.** Nobody but its developers had the app. What the old one kept is in the access group of
another id and team, and its files are in a container of its own, so the new app could not read them under any name.

## What an upload fixes for good

- **The id.** App Store Connect takes no other one for the app afterwards, and another id is another app: without the
  posts, the settings and the keys of the first.
- **The names of the services and the access group**, from the first person on who keeps a key in the app. Under another
  name their key is not found. A later change has to read the old name, write the new one and keep both for a while.
- **The ids of extensions** have to begin with the app's.

`Astrenza/PrivacyInfo.xcprivacy` is what an upload needs beside that: the kinds of API Apple wants a reason for, and the
reason the app has. GRDB and swift-crypto bring files of their own; swift-secp256k1 uses none of these APIs.
