# How the app looks

One look for the whole app: the same thing looks the same and stands in the same place on every screen. The measures and
the shared parts are in the package's target `AstrenzaDesign`, which knows nothing of the app. What draws an account, a
post or a person stays in the app and uses them. What the user gets of it is in [spec.md](spec.md), "Icon and colour".

To see all of it, light and dark beside each other: the Debug app, Settings, Advanced, Relay diagnostics, "Design
samples".

## A new screen

1. A list or a form of the system, with its own margins. A drawing of one's own only where the system has none.
2. Every text has a role (`.font(.role(.detail))`), every colour a meaning (`.warningText`), every margin, corner and tap
   its name. When none fits, look for the screen that already says the same thing and do as it does.
3. The smallest place that takes a tap stands **inside** the button's label. Around the button it only makes room.
4. Look at it in light, dark, Japanese and with the largest text before it is done.

## Letters: `Letters`

| For | Role |
| --- | --- |
| What somebody wrote | `postText`, `openedText` in its own page, `quotedText` in a card or a strip |
| Who they are | `rowName` in a row, `personName` on a sheet, `profileName` on a profile |
| Who did what, in words of the app | `rowText` |
| Beside something: address, time, host | `detail`, `detailStrong` where it takes a tap |
| A reason or a remark, smaller still | `note`, `badge` on a picture, `smallest` |
| To compare letter by letter | `key`, `relayAddress` |
| What a page is about, in numbers | `total`, `amount` |
| The app speaks | `banner`, `noticeTitle` over `noticeText`, `rowAction` on a row that loads, `control` on a small button, `action` on one as wide as the page |

Navigation titles, form rows and section headers keep the system's letters.

- No text is smaller than 11 points at the default size (`Letters.least`), and `.shrinks(_:)` keeps to it: a line that must
  stay one line shrinks a little, then it is cut.
- Text grows with the phone's text size. Where there is no room for that, one of three limits holds, and no other:
  `.grows(to: .control)` a button beside something else, `.tool` what stands over the keyboard, `.overlay` what covers
  something that is being looked at. What keeps one size (the tools of the composer) has the large-content viewer.

## Colours

| Meaning | Words | Signs | Under white words |
| --- | --- | --- | --- |
| Something beside what matters | `textSecondary` | `textSecondary` | |
| Money | `zapText` | `zapSign` | `zapFill` |
| Not as it should be, nothing broken | `warningText` | `warningSign` | `warningFill` |
| There, arrived, sent; a repost | `doneText` | `doneSign` | `doneFill` |
| Failed or refused | `errorText` | `errorSign` | `errorFill` |
| One's own like | `likeText` | `likeSign` | |

- Words have 4.5:1 on every ground of the app, light and dark, signs 3:1, and both more with Increase Contrast.
  `MeasuresTests` holds a changed colour to it.
- Never colour alone: a sign or a word says the same.
- The tint is for what can be tapped or is chosen, `accentFill` for what lies under the white words of a main button;
  `.ownMark` is the same, pale, under what is one's own. All three follow the accent the user chose (`Accent`, five of
  them), in UIKit too, where the tint is `UIColor.appAccent`; `Color.appAccent` is for where `.tint` cannot be written.
  What is drawn into a picture is kept by the accent it was drawn in. A chart keeps the violet.
- Deleting is the button's role and the system's red, no colour of ours.
- Grounds and lines: `surface`, `control` (can be tapped or typed into), `standIn` (a picture not there yet), `border`,
  `overPicture` (white words on a picture).
- In a view that has one of these colours already, write `Color.primary` and not `.primary`, which would be a shade of it.

## Buttons: `ButtonKind`

Four kinds, and no screen draws one of its own. A kind has its look, its look while pressed (half of it is left) and
while off (0.4), and its tap for the finger, which it gives by itself when "Haptics" is at "All buttons".

| Kind | For | Style |
| --- | --- | --- |
| Main | What the screen is there for, once on it | `.main` a capsule, `.main(.wide)` at the end of a page, `.main(.round)` a sign on a disc, `.main(.floating)` a larger one over a list, `MainBarButton` in the bar of a sheet |
| Quiet | Everything else | `.quiet` words alone, `.quiet(.inLine)` between other lines, `.quiet(.row)` a row that loads, `.quiet(.capsule)` and `.quiet(.wide)` beside others or a main one; `isChosen:` the one of several that counts |
| Destroys | It takes something away | `role: .destructive` on any of them; no style is named for it |
| Sign | A sign in a bar of ours or over a picture | `.sign` bare, in the colour of its place, `.sign(.round)` and `.sign(.capsule)` white over a picture |

- `.quiet` and the capsules take taps on 44 points around their middle without taking room. Where that would cover a
  neighbour, `.inLine` takes them on its label alone.
- What iOS draws stays iOS's: toolbar items, menus, alerts, the rows of a form. They have no tap of ours: it would need a
  wrapper at every place.
- What opens something by being itself (a row, a name, a picture, a card) is no button of these kinds: `.plain`.
- What cannot have the style, as a menu or a key that is held, calls `ButtonKind.quiet.feel()` itself.
- A style that hears of the tap makes a button within the button, which doubles what it costs. The bar under every post
  takes the look alone (`BareSignStyle`) and calls `ButtonKind.sign.feel()` in its actions. Nothing else needs that.
- What only says something is no button that is off: it is a text in `.textSecondary`, as a follow count of nothing. A bar
  that is off because it is a sample of one keeps its look, as `BareSignStyle` does.

## Lists that can be edited

- `.onDelete` on the rows, and no minus of one's own. A swipe and the minus ask the same function.
- "Edit" is in the heading of the list (`EditableHeader` with `.editsLists(_:isEmpty:)`), in the bar where the page is
  that list and nothing else.
- What can be put back easily is not asked about before: `UndoOffers` offers it afterwards (`UndoBanner`). What cannot,
  asks.

## Distances, corners, taps, time

- `Space`: 2, 4, 6, 8, 10, 12, 16, 24. Written by name where it is a margin with a meaning (`.card`, `.banner`,
  `.overlay`, `.besideAvatar`), as a number where it only keeps two lines apart.
- `Corner`: `small` 4, `card` 8 for what stands in a row, `panel` 12 for a box of a page, `bubble` 20, and capsules.
- `Tap`: `usual` 44 for what stands alone, `chip` 32 for several beside each other, `least` 28 within a post.
  `.takesTaps(_:)` and `.takesTapsInLine(_:)` go into the label.
- `AvatarSize`: 16, 24, 32, 40, 48, 72. The outline of an avatar is `.avatar`, and `.avatar(ring:)` round it, never a
  circle: the user chooses it (`AvatarForm`).
- `Motion`: `answer` 0.15 s, `fade` 0.2 s, `move` 0.35 s. With Reduce Motion nothing travels.
- The heights of the rows of a timeline are in `TimelineLayoutPolicy` in the app and nowhere else (TL-1).

## Parts

| Part | For |
| --- | --- |
| `Banner` | Something to say over the bottom of a screen that moves nothing under it: a sign, whole sentences, answers (`BannerAnswers`) and a cross that puts it away |
| `ListBottomBar`, `composesOverList` | In the app: the button for a new post over a list, where the user wants it, and the banner beside it |
| `UndoBanner` | What was just done and the button that takes it back |
| `FloatingPill` | A few words over a list that come and go |
| `LoadRow` | The row of a list that loads, offers to, or says why it does not. One height whatever it says |
| `LoadSign` | The arrow that loads one thing within a post |
| `Card` | Something of its own within a post: a link, a quote |
| `Chip` | One of several things beside each other: a reaction and its number |
| `ProblemLine` | What went wrong, where it went wrong: a failure, something typed that is refused, something not sent |
| `EmptyLine` | A section with nothing in it. A whole screen with nothing in it is the system's `ContentUnavailableView` |
| `Section { } note: { }` | The words below a section, in place of `footer:`, whose grey is too pale for letters that small |

## Words that come back

- Nothing there: "No … yet" for what fills in time, "No … found" for what was looked for. "None" answers a heading of the
  diagnostics.
- A sheet that only shows has "Done" at the right. One that changes something when it is finished has "Cancel" at the left
  and its verb at the right ("Save", "Post"). A list that can be edited has "Edit" at the left (`SheetEditButtons`).
- Ways to another page end in `chevron.forward`, which turns with the direction of the language.

Not measured by this page: the start, the chill scenes, the planets, the drawings of a pull and the swipes, which are
pictures of their own (decisions [0008](decisions/0008-swipes-and-the-post-menu.md) and
[0011](decisions/0011-the-loading-planet.md)).
