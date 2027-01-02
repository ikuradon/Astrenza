# AGENTS.md

The entry point for anyone, person or coding agent, starting work on this repository. Code, comments, docs, commits
and pull requests are in English.

Astrenza is a [Nostr](https://nostr.com) client for iPhone (iOS 27 and later, SwiftUI first, Swift 6 with complete
strict concurrency), MIT licensed.

**[docs/spec.md](docs/spec.md) is the target.** It says what the app does and what the first release needs. Work that
does not bring a line of it closer is not done now, however good the idea; note it in the pull request instead.

## How we work

One pull request once took 30 hours and brought four times as many lines of tests as of app code, while the app still
had no way to read a long post to its end. So:

- **A pull request brings something the owner can see or use.** Tooling, refactoring and test-only pull requests need
  the owner to ask for them.
- **Decide and go on.** What the spec leaves open, choose the simplest thing that fits it, write it in the spec as
  "Chosen here" and continue. Ask the owner only about what cannot be undone, costs money or needs their account.
- **Test what the user would notice.** One test per behaviour the change adds or fixes, plus the edge cases that lose
  or misplace posts, leak data or crash. No test for a state the app cannot reach, no mutants, replay paths or checker
  rules for new code. A bug fix comes with a test that failed before it. Existing tests stay, and are changed or
  deleted when the behaviour they describe is no longer wanted.
- **A screen test is the last resort.** A unit test costs milliseconds, a screen test half a minute on every run from
  then on. Write one only for what a finger and a real layout can show: a place that holds, a gesture, a keyboard, a
  sheet, the order in which things open. Texts, switches and looks belong to unit tests, and a step that fits into the
  walk of a test that is there goes there. None only takes pictures: look at a new screen once in the dark, in Japanese
  and with large text, while you build it.
- **One review, one round of fixes.** Fix what loses data, crashes, moves the post being read or breaks a line of the
  spec. Put the rest in the pull request under "Known limits".
- **The timeline's test tools are frozen**: the probe, the gate, the strict checkers and the replay get no new
  features. Repair them only when a wanted change breaks them.

## Where things are written

| Place | What it says |
| --- | --- |
| [docs/spec.md](docs/spec.md) | What the app does. Changed in the same pull request as the behaviour |
| [docs/pitfalls.md](docs/pitfalls.md) | Constraints by area: timeline rows, tests, build, relays, test data. Read the section your change touches |
| [docs/design-system.md](docs/design-system.md) | How the app looks: letters, colours, distances, shared parts, and the rule for a new screen. Read it before drawing anything |
| [docs/localisation.md](docs/localisation.md) | How the app speaks Japanese: the style, the words, and how a text gets into the String Catalogs. Read it before adding or changing a text the user sees |
| [docs/review-notes.md](docs/review-notes.md) | What Apple's review is told of anything that is not obvious in the app |
| [docs/decisions/](docs/decisions/) | Why things are built the way they are, with the mechanics. A new dependency or a new use of UIKit gets a record; other changes do not need one |
| [docs/plan/v1-plan.md](docs/plan/v1-plan.md) | The first plan, kept as background |
| Commit message | Why the change was made |
| Comment | Why not the obvious alternative. Not what the code already says |

The spec wins over the decisions, the decisions over the plan. No review ids, issue numbers or milestone history in
comments, tests or docs.

The repository is public: no local paths, host names, IP addresses, simulator ids, team ids, secrets or real accounts
anywhere, commits and pull requests included.

## Rules that do not bend

- **TL-1, the post being read does not move.** Names, pictures, cards and posts load late and change row heights. In
  Home every such change is declared in the batch that applies it and compensated in the same layout update, and waits
  while the list decelerates. Read "Timeline rows change height after they are shown" in the pitfalls before touching
  `Timeline/Collection`, `Timeline/Row` or `TimelineSources`.
- **The store is the one source of truth.** Relays write to it, screens read from it. No second copy of a timeline
  (decision 0005).
- **What comes from the network is untrusted.** Signatures are verified before an event counts, URLs go through
  `PublicHTTPSLoader`, numbers saturate.
- **Signing goes through `AccountWriter`** and the pool's AUTH, with the key in the Keychain only or in a remote signer
  (decision 0006). What a signer returns is checked against the draft before it is stored or sent. A change to the AUTH
  machine is checked by someone who did not write it ("M3 entry blockers" in decision 0002 say what for).
- **Test data is synthetic.** Never a real account, key or follow graph, in code, output or commit messages.
- **Pure targets stay pure** (the table below): they also build on Linux.

## Structure

The app project `Astrenza.xcodeproj` and one local package, `Packages/AstrenzaKit`. The package splits every decision
from every side effect: pure cores are sans-I/O state machines (`(state, input, now) -> (state, [command])`), and thin
actor shells own the sockets, the database and the timers, feed inputs in arrival order and run the commands.

| Layer | Targets | Notes |
| --- | --- | --- |
| Pure cores | `AstrenzaCore`, `NostrKit` (types, codecs, NIP-19), `NostrCrypto` (event ids, BIP-340 verify, an account's `SecretKey`, the comparison of two sets of events, NIP-77), `RelayCore` (connection, REQ planning, comparing, paging, AUTH), `StoreCore` (store protocols, in-memory store), `SyncCore` (routes, outbox plan, coverage, gaps, resume, query pagers, how a conversation is asked for), `HomeTimeline` (home rows from stored events; how people are named in them, by themselves, by the user (`Petnames`) or as planets (`PeopleMask`)), `ContentParser` (a note's content split once into parts; a draft's tags), `Compose` (the events the app writes, unsigned; a draft with the people it names; a post's address; direct messages sealed, wrapped and opened; what is suggested for the account's relay list), `ResolverCore` (resolver scheduling, NIP-05 verdicts, Open Graph, blurhashes), `SignerCore` (the connection to a remote signer, NIP-46: its addresses, messages and state machine), `ZapCore` (zaps, NIP-57: lightning addresses, invoices and their checks, receipts, the payment written down; `ZapFeature.isOn` switches them off), `WalletCore` (the connection to a wallet, NIP-47: its address, messages and state machine), `Stellarid` (the planet that stands for a person without a picture, and the landscape on it for one without a banner, from their key), `MediaServerCore` (the user's preview server: its address, requests and answers, the sign-in with a key of the phone, where a picture or a link's preview is loaded from; decision 0010), `AlertCore` (notifications: what an event is to the account, how many of them one look makes, their text, and what an account keeps of them; decision 0017), `PushCore` (push servers and the bridge to Apple: what a server says of itself, what it would do for an account, the steps of a registration, what keeps it going, what this phone keeps of it, and what a push that arrives says; decision 0020), `TimelineRows` (row ids, resolve state, synthetic rows; `TimelineSpikeKit` re-exports it), `TimelineSources` (the app's timeline logic without UIKit or SwiftUI: the source protocol and row model, the change owner and hold types, the home and profile sources with their gaps, unread count, reading position and link memory, a post's conversation and its quotes, what a search finds, in all posts or in one list (`SearchScope`), what the account reacted to, reposted and bookmarked, the timelines the user makes, when a pull ends) | Foundation, Dispatch, Synchronization, Observation and the two crypto packages only. Also built and tested on Linux, where an Apple-only import fails |
| Look | `AstrenzaDesign` (letters by role, colours by meaning, the accents to choose from, the outline of avatars, distances, corners, taps, motion, the four kinds of button, and the parts several screens share; it knows no other module of ours) | SwiftUI, Apple-only |
| Shells | `RelayPool` (around `RelayCore`: URLSession WebSockets, NIP-11, timers, and `LingeringLifecycle`: the app was left, and its connections stay for 15 seconds), `Store` (GRDB, implements the `StoreCore` protocols), `Sync` (`SyncCore` and discovery over `RelayPool` and `Store`, query streams, NIP-05 lookups, settings), `DirectMessages` (the messages opened from the store, kept sealed, and those on their way), `HTTPFetch` (`PublicHTTPSLoader`: every load from an untrusted URL, avatars, NIP-05 and NIP-11 included; image thumbnails; uploads), `Resolvers` (runs the resolver jobs; picture cache with the planets, link pages; `PictureRoute`, an account's way to its preview server), `Pictures` (a post's pictures: redrawn without metadata, kept with the draft, uploaded to a Blossom server), `AccountKeys` (the accounts' keys and their connections to remote signers, wallets and preview servers in the Keychain, and the signer that reads the keys, decision 0006; the Keychain code compiles for iOS only), `PushStore` (what `PushCore` keeps, in a Keychain group of its own, and the files the app and its notification extension leave each other, `PushFolder`), `RemoteSigner` (`SignerCore` over a `RelayPool` of its own), `Zaps` (`WalletCore` over a `RelayPool` of its own, and the address servers over `HTTPFetch`) | Apple-only |
| Test and debug only | `NostrTestSupport` (throwaway-key signer), `FakeRelay` (in-memory relay with faults), `RelayWorld` (deterministic world loop), `DebugTimelineWorld` (the three above plus the home world and the trace recorder), `StoreConformance`, `RelayPoolTestSupport`, `RemoteSignerTestSupport` (a remote signer behind fake relays), `WalletTestSupport` (a wallet that pays nothing) | The app target never links them; only the test bundles link `DebugTimelineWorld` |
| Timeline spike and tools | `TimelineSpikeKit` (the shared anchor picker `AnchorPicker`, synthetic scenarios, fling judge), `spike-rejudge`, `relay-probe`, `sync-probe` | Not built on Linux. The app links `TimelineSpikeKit` (its judges and scenarios compile only in debug builds); the three tools run on macOS |

The app (`Astrenza/`) links every library above except the test and debug ones:

- `Account/`: app model, account entry, `AccountSession` and `AccountSync` (runs `Sync`), `AccountWriter` (what the
  account writes) and the composer, Home, profile, diagnostics; `TabTaps`, what a tap on the tab that is shown does with
  its list; `AccountTabBar`, the tab bar, and `ComposePlace`, where the button for a new post stands, in the bar or over
  the lists (decision 0021); `ComposeWays`, where that button leads besides an empty post, and `ComposeFan`, what a drag
  from it opens; `BarFold`, which takes the tab bar away while a list moves (decision 0022), and `Zen.swift`, what Zen
  mode takes away; `AccountMenuPictures`, which keeps the accounts' menu as it is while it is open; `SettingsView`, the
  settings' first page, and `Account/Settings/`, their pages (`SettingsPage` names them all) and rows; `AppPreferences`,
  what is chosen for the whole app, with `WindowLook` for the appearance, the text size and the accent colour (decision
  0015); `Account/Events/`: "Show event"; `Account/Reactions/`: who reacted to a post (`PostPeople` opens that list from
  a row), the emoji to choose from, in a sheet and in the keyboard's place (`EmojiBoardModel`), with the file of all
  emoji and their names (`scripts/emoji_list.py` makes it), and the account's custom ones; `Account/Lists/`: the
  account's lists of people (`PeopleListsModel`), each changed on top of its newest version; `UndoOffers`, the way back
  for some seconds after a mute was lifted or somebody was taken off a list; `EditableHeader`, "Edit" over a list;
  `Account/Emoji/`: the account's sets of custom emoji, one set by anybody, and what the user changes in the list of
  them (`EmojiListModel`); `PetnameView`, the names it gives people on this device alone (`Petnames` in `HomeTimeline`
  says which name is shown, and what is written takes `HomeProfile.publicName`); `Account/Zaps/`: the zap sheet, the
  account's wallet and the payments it was asked for (`WalletModel`, the only caller of a payment), "Wallet and zaps";
  the full-screen viewer (`MediaViewer`), which enlarges pictures and plays videos (`VideoPlayback`); the preview
  server's settings and quiet line (`MediaServerModel`; `PictureServerView` is the one for uploads); `Account/Storage/`:
  the storage page and the clean-up of posts and pictures by age (`StorageModel`); `Account/DataUse/`: what went over
  the network and through which relay (`DataUseModel` over `RelayCore`'s `DataUseMeter`, which every pool and loader
  counts on, and `Store`'s `DataUseLog`, which keeps the days), and what iOS measured of the app (`PhoneReports`);
  `LowPower`, iOS' Low Power Mode while the app runs, and `Stillness`, which what moves only to please asks (decision
  0018).
- `Alerts/`: the notifications (decision 0017): `Alerts`, one for the process, over `AlertCheck` (the look for news while
  the app is not in front; `AlertRoutes` says which relay it asks for what) and `AlertCenter` (iOS's notification
  centre); their words in `AlertWords`, their settings, and `PostBell`, somebody's new posts turned on in their profile.
  In the code they are never "notices": that word is taken. `OpenSheets` knows what is open when one is tapped: a new
  sheet over the tabs is closed there (`AccountWriter.closeSheets`, `makesWay`), and one with a field says while
  something is typed in it (`holdsWriting`).
  `Alerts/Push/`: the second way, push servers (decision 0020): `PushServers`, one for the process too, finds them and
  carries a registration out, with `PushParts` for the ways out; `PushServers+Upkeep.swift` keeps one going and ends it,
  with its token alone and never with a signer; `FixturePushServer` is a made-up one. Whether a build can receive push
  is a setting (`Config/Signing.xcconfig`). `Alerts+Push.swift` is the app's side of the extension: the names it leaves
  for it, and that nothing is told twice.
- `NotificationService/`, beside `Astrenza/`: the extension that opens a push while the app does not run, a hull over
  `PushCore` and `PushStore`. Its words are the app's: `AlertWords.swift`, `PushCardWords.swift` and the String Catalog
  are in both targets.
- `Images/`: how pictures are loaded and shown, and `PictureKeeper`, which copies, saves and shares the original of one
  (`Timeline/Row/PictureMenu.swift` is the menu that asks for it).
- `ActionSound.swift`: the sounds of what was done, computed by the app, and the one place that plays them.
- `WebLinks.swift`: the one place that opens web links; `PageWindow.swift`: the window of a page over the app;
  `PageFlight.swift`: the page's way back into its card;
  `Account/OutsideLinks.swift`: the `nostr:` links other apps open (`NostrLink` in `TimelineSources` reads them).
- `Launch/`: the start screen. `LaunchShows.swift` alone says what it can show, how often and for how long,
  `LaunchPlan` chooses, `LaunchStage` turns each drawing in `Drawings/` into Core Animation layers (decision 0011), and
  `LaunchTaste` and `LaunchDiary` are what the user may set and what the phone remembers of its starts. When it goes is
  decided by `Account/LaunchCover.swift`.
- `FarSide/`: "The far side of the moon", the page behind the planet of "About Astrenza": how the app starts and which
  surprises come (`FarSide`, asked wherever chance picks one), and which this phone has shown (`AppSurprise`). A new
  start, pull, planet or moment gets its name and hint there.
- `Chill/`: chill mode, the scenes that fill the screen from that page (decision 0011): `ChillKind.all` names them, each a
  function of a frame number over 98 by 212 cells (`Scenes/`). `ChillStage` adds the surprise, `ChillPainter` makes the
  pictures off the main actor, `ChillRun` asks for them and says what lies over them, `ScreenAwake` keeps the screen on.
- `Loading/`: what shows that something is on its way (decision 0011): the turning planet and those that turn in its
  place now and then (`Planets/`), and the pull of every list (`ListPull`) with its drawings (`PullDrawing`). `Moments/`:
  the small surprises that are no waiting, at the buttons under a post and in the quiet places.
- `DesignPage/`: the samples of everything in `AstrenzaDesign`, light and dark beside each other, reached from the relay
  diagnostics. Debug only, left out of Release as the spike is.
- `AppIcon.icon` and `AlternateIcons/`: the app's icon and those to choose from (`Account/AppIconView.swift`,
  decision 0012). `DevIcon/`: the Debug app's, which is an app of its own beside the Release one and not in it
  (decision 0019).
- `Licences/`: the licences of the code by others in the app, as `Account/LicencesView.swift` names them: a new package
  brings its own, and so does data by others.
- `Messages/`: the direct messages: `MessagesModel` over `DirectMessages`' `MessageBox` (which relays are asked, what is
  sent), the conversations, one of them, a new message; `QuietCarrier`, which tells push servers of the account's own copy.
- `Timeline/Collection/`: the timeline list, a `UICollectionView` container (`TimelineStackLayout`,
  `CollectionTimelineController`: anchor, hold, prefetch, refresh) with SwiftUI cells, and the swipes; `Timeline/Row/`:
  the rows, `TimelineLayoutPolicy` and the look chosen for them (`RowLook`), and a post as nothing but text
  (`PlainPost`); `Timeline/Home/`: the home model over `TimelineSources`' `HomeTimelineSource`, its frames
  (`HomeSourceHost.display()`), the stored reading position, the gap row, a list beside Home for a moment, narrowed or
  at another time (`HomeTimelineModel+Narrowed.swift`); `Timeline/Profile/`: a profile's model and rows (its lists are
  the home source over one author, with its header, pinned post and end row; its banner and avatar, `ProfileTop`, are no
  rows), the list of the other pinned posts, the people somebody follows, the account's bookmarks and reactions
  (`Collected/`), what somebody wrote around a moment (`Around/`, over `TimelineSources`' `MomentStretch`), and a
  hashtag's list, the same model over a hashtag; `Timeline/Detail/`: a post's detail, the timeline list over
  `TimelineSources`' `PostThreadRows`, and what asks the relays as `SyncCore`'s `ConversationWalk` says, and the list of
  its quotes (`PostQuotesModel`); `Timeline/Search/`: the Search tab, a SwiftUI list over `SearchSource`, and the same
  view over a profile or Home for that list alone (`SearchedList`); `Timeline/`: the synthetic `TimelineStore` and its
  `TimelineMutation`.
- `Timeline/Harness/`, `Timeline/Probe/`: the spike harness, the anchor probe and the home replay, started by launch
  arguments (`TimelineSpikeConfiguration.swift`, `HomeReplayConfiguration.swift`). They, `Timeline/Naive/`,
  `Timeline/SwiftUI/` (the other lists the spike compared; the naive one is the probe's negative control) and the
  spike screen are Debug only: the Release configuration excludes their sources (`EXCLUDED_SOURCE_FILE_NAMES`), and
  the list's mutant and diagnostics arguments are read only under `#if DEBUG`. The synthetic `TimelineStore` still
  compiles into Release, unreachable. The fixture account the UI tests use is `#if DEBUG`.

Tests: `Packages/AstrenzaKit/Tests/` (one target per module, world-loop scenarios, hand-written relay traces in
`RelayPoolTests/Traces`), `AstrenzaTests/` (app unit tests, including the frame-stepped container simulation in
`Timeline/Simulation` and the home workload in `Timeline/Home`), `AstrenzaUITests/` (screen tests and the live probe),
`scripts/` (gate runner, strict checkers, release symbol check, fixture scrub; tests in `scripts/tests`).

## Verify

```sh
make lint                       # SwiftLint and swift-format, both strict (make format applies fixes)
make build                      # app for the simulator, signed ad hoc
make strings                    # new texts of that build into the String Catalog
make test-package               # swift test in Packages/AstrenzaKit (macOS); a warning fails it
make test-app TEST_ONLY=AstrenzaTests/SomeSuite   # app unit tests, one suite; TEST_SKIP excludes one
make check                      # lint, package tests, app unit tests without the slow timeline suites
make test-timeline              # the slow timeline suites, with the checks of their own tools (not in CI)
make test-smoke                 # a short round through the whole app: some six minutes
make test-ui                    # all screen tests, about an hour
make test-scripts               # tests of the scripts
make check-release-symbols      # the Release app contains no test or debug module
make gate-local DESTINATION='platform=iOS Simulator,id=<UDID>'   # the live timeline gate, 21 to 38 minutes
```

What runs when:

- **While building**: the unit tests, of the package and the app, of what you touch. A screen test only when it is new,
  once the change is done.
- **Before a pull request**: `make check` (about ten minutes), the change's own screen tests and `make test-smoke`. Then
  open the app and look at what you changed.
- **Once a day** on the newest branch, and before a release: `make test-ui`. What fails there is mended in the next
  branch.

`make gate-local` runs **once per pull request, and only when `Timeline/Collection` changes how rows are placed**
(anchoring, compensation, the momentum hold, restore). `GATE_SEEDS=1-5` is enough. Its summary goes into the pull
request.

The simulator defaults to `platform=iOS Simulator,name=iPhone 17,OS=27.3`; override it with `DESTINATION`. Use one
DerivedData per checkout, and delete it after switching to another commit when a result looks stale. Run one app build
or app test at a time on a machine: two simulators fill 18 GB of memory. `make -n gate-local` is no dry run.

CI runs everything for a pull request into `main` and for a push to it: lint, the package tests on macOS and Linux, the
app unit tests in three shards, the script tests and the release symbol check. A pull request that changes nothing but
documentation runs lint alone; a push to `main` always runs everything. CI never runs UI tests or the gate, nor
`MediaViewerTests`, whose videos hang on its Macs: run that suite here when the viewer or its fixture changes.

A pull request into another branch gets a light run: lint, Linux, and on one Mac the app unit tests and the script tests.
The slow timeline suites and the release check join in when it touches what they guard (`scripts/ci_changes.py`). So only
`make test-package` here tests the package's Apple-only targets, and only `make check-release-symbols` finds a use of
something that exists under `#if DEBUG` alone. A light run is no check for `main`: when `main` becomes the base, push, or
close the pull request and open it again.
