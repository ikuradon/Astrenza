# What Astrenza is

The goal, in the owner's words: a Nostr app for iPhone that is fast like Tweetbot and never loses the place you were
reading.

It runs on an iPhone with iOS 27 or later (the owner's decision of 2026-12-25).

This file is the target. It says what the app does for the person using it. Where it differs from
[plan/v1-plan.md](plan/v1-plan.md) or a record in [decisions/](decisions/), this file wins. Those files keep the
reasons and the mechanics. Decided by the owner up to 2026-12-22, unless a line says **Chosen here** (picked while
building, open to change).

## First release: the owner reads with it every day

Read-only: an npub or a NIP-05 address opens an account, no key is asked for. It is done when Home, a post's detail and
a profile all work on real relays on the owner's iPhone.

### Home

| # | Behaviour |
| --- | --- |
| H1 | **Every launch comes back to the last state**: the same post at the same height on the screen, however long the app was closed. |
| H2 | **A launch fetches the newest posts.** They go above the restored post, which does not move. |
| H3 | **A gap marker shows where posts are missing**, for example when the newest page does not reach the stored posts. It names the missing time range. Any number of markers can show at once. |
| H4 | **Tapping a marker fills it from the side being read.** In the upper half of the screen it fills from its older end (the arrow points up), in the lower half from its newer end (the arrow points down). What is left stays a marker. |
| H5 | **The timeline keeps arriving while the app is open.** New posts go in above without moving the post being read. |
| H6 | **At the very top the list follows the newest post.** It starts when the user goes to the top (a scroll, the pill, the status bar, a tap on its tab), and stops when they scroll away. A relaunch restores instead (H1) and does not follow until the user goes to the top. |
| H7 | **One pill, "↑ N"**, for everything unread above, posts that just arrived included. It falls as the user reads up, says "999+" past 999, and a tap goes to the newest post. There is no second pill for new posts. In Zen mode there is none. |
| H8 | **Infinite scroll.** Older posts load by themselves near the bottom, from the device first, then from the relays. No "load more" tap in normal use; a tap is only for retrying after a failure, after a day with no posts, and on mobile data. |
| H9 | **Nothing on screen moves without the user's action**, whatever loads late: names, pictures, link cards, quotes, new posts, gap fills. |

Pulling the list down asks for the newest posts and keeps the place (see "A pull").

**The start is calm, and it is Astrenza's own.** Nothing flashes and nobody sees the screen being put together: the
app's planet and name stand before Home for a moment, and Home opens behind them (see "The start").

**Chosen here:**

- The pill sits at the top right, without avatars, and hides while the user scrolls down. Skipped posts further down
  are left out of its count once the reader is above them.
- Late posts that belong between two posts on screen go in once that place is off screen, when a pull to refresh starts
  or ends, when the pill is tapped, or at once while the list follows; the app shows no count for them.
- A launch shows the posts on the device before anything else. What Home does not need for them waits until they are on
  the screen: mentions, messages, the search, the account's own profile and likes, and the look for whom it followed with
  another app. The wait also ends when Home has no posts, cannot read them or first looks for people, when another screen
  is opened and when the app leaves the screen, so none of these stays out.
- An account's first launch has no place to come back to: it opens at the newest post and follows until the user
  scrolls.
- At the top everything counts as read, also posts the user skipped on the way (as after the pill's tap).
- Following also stops when Home leaves the screen, a picture opens full screen, the app goes to the background or a gap
  marker is tapped, so posts that arrive meanwhile stay unread above the place. A pull that brings posts keeps the place
  and does not follow; one that brings nothing ends at the top and does.
- The place is saved every few seconds while Home is on screen, not only on leaving, so a crash loses little.
- The next older posts load when the reader is about two screens from the end. The last row says what is going on:
  loading, a tap to load on mobile data, why it failed, or that no post was found back to a date. One tap brings about a
  screenful. A slow relay holds the others' posts back for three seconds at most, and one that never answers the next
  load for fifteen; it is then left out for a while. Offline, the list goes on as long as most relays had answered for
  that time before.
- Home ends in one row. Where posts are missing at the very end of the list, as after a first launch, no gap marker
  stands above that row: the load of older posts brings the missing ones too. What it could not get has its marker once
  older posts stand below it; until then the last row says that some relays did not answer.
- **On Wi-Fi, gaps up to a day fill by themselves** after a return, newest first and up to 1,000 posts, so a marker
  stays there only for what is more or older. On mobile data none fills by itself. "Relay diagnostics" says when the
  posts filled last are from and how many they were, or that nothing was missing.
- **A marker says that there is something to load**: a relay the person is read from gave newer posts than those that are
  missing. Also one that sends new posts as they come but refused its newest ones or never sent them, once nobody else
  is being asked for them. Until a relay answers there is no marker for the time since the last one did, whether it is
  still being asked, does not open, refuses everything or drops again. Whose posts are missing without one stands in
  "Relay diagnostics". **Chosen here:** what was missing below newer posts already has its marker from the start on, also
  while its relay does not open; a tap then brings nothing.
- The marker for the time the app was away stands right above the last post that came before, or above the newest post
  read when the app was started anew, also when it had been ended in the middle of reading or the network goes again at
  once. Its time begins a little earlier, and a tap loads that part too. Somebody whose posts were missing long before
  has a marker of their own, where that began: it names its own time and loads its own part. **Chosen here:** what began
  at most five minutes before the app was left belongs to the absence, since a quiet relay is heard only every two
  minutes. When the app was ended in the middle, what began since it was opened last does.
- Posts of one person that the device holds from much further back (a visited profile) appear only when the list has come
  down to their time, so Home never shows one person's past as everybody's.
- The account's own posts, replies and reposts are in Home like those of the people it follows, whether or not it
  follows itself, also what it wrote with another app. They never count as unread, a stretch where only they are missing
  gets no gap marker, and a post the account deletes leaves at once, also while it is on screen.

### The start

**The start screen is there on purpose** (the owner's decision of 2026-12-26): Home is often ready sooner.

- It begins as the plain background the system shows before it, so nothing flashes. The planet and "Astrenza" come
  together on it and **stand for 0.8 seconds in all**. Then it gives way to Home in 0.3 seconds, and nothing in Home
  moves meanwhile.
- **It has the appearance and the text size chosen in the settings** ("Display") from its first frame on.
- **Nothing waits for it.** Behind it the app opens, reads and asks exactly as it would without it.
- **It comes only when the app starts anew**: not when the app comes back, not in a second window, not for a switch to
  another account. It goes at once when there is something else to see: the sign-in, a question, a problem, another page
  than Home, or the look for whom the account follows, which says itself what it waits for. **A tap ends it.**
- A start that takes longer goes on calmly: the planet turns, and after 1.8 seconds the screen says "Opening your
  posts". After three seconds at the latest the app shows as it is, and Home says the same in the place of the posts.
- **Four starts take turns by chance**: a ray of light passes over the planet and its name, small stars grow into them,
  the moon passes and drops the letters, or the app's icon the user chose comes first. **So do the ways they give way**:
  the orbit spreads like a ripple, the screen opens along the orbit, or the moon flies to the count of unread posts. Who
  was away for a day is welcomed back: the planet comes near and becomes the horizon.
- **Now and then it is a small joke instead** (see "Small surprises"), which stands for 1.1 to 1.5 seconds: a race with
  light to the moon, "blazing fast™", a planet that was too fast and rolls back, the user's own planet, which flies to
  the account's picture in Home, the moon as it is tonight, a planet that still sleeps, and the first sunrise of the
  year on 1 January.
- **At New Year the planet is a rice cake.** From 1 to 3 January a small one with its orange comes down on the planet at
  every everyday start. The first start of the year is the sunrise.
- **Every number it says is true.** How long the app took is measured at this start, from the moment the user opened the
  app to the frame in which Home's posts stand. When that cannot be known no number is said, and a start that was not
  quick says nothing of speed.
- With "Reduce Motion" or in Low Power Mode it is one still picture that comes and goes softly. With VoiceOver
  there is none: Home comes as soon as it is there.
- Nothing of it leaves the phone, and nothing is asked for it.

**Chosen here:**

- What comes how often and how long stands in one place, `LaunchShows.swift`; the other times of a start in
  `LaunchCover.Times`. All are a first guess but the 0.8 seconds.
- Of ten everyday starts five are the ray of light, two the stars, two the moon and one the icon. Who chose another icon
  than the first sees that one every other time, and the others in between. Of ten ways out six are the ripple, two the
  orbit and two the count of unread posts, which is another one where no count is shown.
- The race comes at one start in 30, the user's own planet at one in 60, the planet that was too fast at one in 50 and
  "blazing fast™" at one in 100, never the same twice in a row. The first start of an evening shows the moon at new
  moon, half moon and full moon, and at one in ten on other days. The first start between one and five at night finds
  the planet asleep one time in three.
- In the three days of the rice cake the icon takes no turn: there may be no planet in it to lay the cake on. The jokes
  come as on other days.
- A joke about speed is chosen only when the last start was quick, 0.7 seconds for the race and 0.5 for the other two,
  and its words come only when this one was too.
- The system's own screen before the first frame follows the phone and cannot know what the settings say. Who chose the
  other look than the phone has sees the background change once, from light to dark or back, when the app's first frame
  takes over, and never after that.
- The date is the phone's own, in the Gregorian calendar whatever calendar the phone shows. The moon is computed on the
  phone. South of the equator, as the phone's time zone tells, its other side is lit.
- iOS may make an app's process ahead of time. It then runs no code of the app until the app is opened, so the time
  counts from the app's first code when the process is much older, and from the process's beginning else.
- The last twenty measured starts and the quickest one are kept on the phone, also those that took longer than the start
  screen may stand and those the user tapped away. "The far side of the moon" shows them, and there the user may set how
  long a start stands, which one comes, how it goes and how often the jokes come.
- The user's own planet is drawn after the start before, so that the start only has to read it. Where the account has a
  picture, the planet lands on it and the picture is there again.
- When Home's posts are there the start waits 0.3 seconds at most for the account's own likes and reposts on them, its
  picture and the numbers on the tabs, and asks nobody for them. That the phone is offline is said once the posts are
  there. A switch to another account shows no start; Home says "Opening your posts" there when it takes longer.
- Where there is no start screen, as with VoiceOver, the plain background shows until Home stands, with the turning
  planet (see "While something loads") after 0.8 seconds, for at least 0.3, and the words after 1.8. It fades in 0.2.

### Every other list

A profile, a hashtag and the like are ordinary lists: they open at the newest posts, load older ones by themselves at
the bottom, and ask for new ones on a pull. No restored place, gap markers, pill or following: once the newest posts
came, a new one goes in above and what is being read stays where it is. The timelines the user makes behave like Home
instead (see "Timelines"). What a search finds is listed as "Search and hashtags" says. Somebody's posts around a moment
are the one list that begins in the middle ("Posts around a moment").

**Chosen here:** a profile shows what is stored after a moment ("Profile") and puts the newest posts in on top when they
arrived. Posts that may be missing between two shown ones load by themselves as the reader comes near, unmarked. After
five pages in a row without a post to show (someone who only replies, on "Posts") the last row waits for a tap.

### A pull

**One rule for every list. A pull asks the relays for the newest, now. What you are reading stays where it is. The
planet turns until the relays that are awake have answered, and the list always says what came of it.** It holds for Home
and the timelines the user makes, a profile, a hashtag, Mentions, Messages, a post's page and Search. "Data use" is
pulled the same way and counts anew.

- **A drawing shows how far the finger is, down and back, and nobody is asked yet.** Far enough, the finger feels a tap,
  and a fainter one when it goes back from there. Lifted beyond that point, the pull asks, and the planet turns in the
  space above the list until it ended. Lifted before it, or taken back, it was nothing: the drawing goes back with the
  list.
- **There are four drawings, and chance picks one for each pull, never the one of the pull before:** the planet rolls and
  its orbit closes; it rises like the sun from behind the first row; it is built of cells that fall into place; or the
  moon is drawn down from it like a stone in a sling. From the lift on all four are the same turning planet.
- Over a header image the planet has a soft shadow behind it, and its orbit and moon are white. It stands where it does in
  every list: under the bar, in the middle of what the pull opened.
- Whoever cannot pull has "Refresh" before each of these lists: VoiceOver finds it there. A fling to the top, a tap on the
  status bar and the second tap on a tab refresh nothing.
- What waited to be shown goes in as soon as the list stands still.
- The pull ends when everybody asked has answered, or three seconds after the first answer, or after ten seconds when
  nobody answered. With relays that answer at once, and in Search when only this device is asked, it still goes on for 0.8
  seconds, or the planet would leave before it turned.
- Then either the new posts say it, in Home with the pill and elsewhere as the new rows themselves, or a line does:
  "Nothing new", "No relay answered" or, at once, "No network". The line lies over the top of the list for a moment and
  moves nothing.
- A relay that answers later is not lost: what it sends goes in as new posts do without a pull.
- Whoever leaves Home before the pull ended, for another tab or another app, is told nothing when they come back.

**These drawings are small surprises** (see there): with "Reduce Motion" or in Low Power Mode a pull shows the planet
standing still, brighter the farther the finger is. The taps in the finger stay. They have a choice of
their own, "Haptics" ("Gestures and feedback").

**Chosen here:**

- "Nothing new" stays for 1.5 seconds, the other two lines for three. These times and those above stand in one place
  (`PullRule.Times`).
- Far enough is when the first row stands 84 points below its place, and no more below 79: a finger that trembles there
  would feel tap after tap. The space for the turning planet is 74 points high.
- From the first moment of a pull until the list stands still nothing goes in: a new post above would take the space away
  under the finger.
- Pulled again while the planet turns, the list asks once, and nothing goes in under that finger either. A pull that
  ends meanwhile leaves its space and the planet until the finger is lifted.
- What the four drawings share, and how to add one, is in decision 0011. "The far side of the moon" can pick one.
- "No relay answered" and "No network" are said also when posts went in that had only waited on this device.
- The relays that are connected already are asked first.
- A pull while a list is still being asked for asks anew: the relays that answered before it would not answer it.
- In Messages a pull also waits, as long as a pull may take, until what came is opened. While a signer still opens
  messages, nothing is said. An account that cannot read them has nothing to ask for.
- On a post's page a new reply, a post above it that was missing, a new reaction, repost and zap count as new. They show
  in their own place, not on top. The pull also waits for the replies to the replies, as long as a pull may take. While
  the page says that this device's store could not be read, a pull asks nobody and says nothing more.
- In Search a pull searches again for the same words: on this device, and on the relays only when they were asked for
  these words before. What is listed stays until the pull ends, and for good when no relay answered. Without words there
  is nothing to search for, and nothing is said.
- The list behind "N more pinned" and the requests in Messages have no pull.

### While something loads

- **One sign everywhere: the planet of the app's icon turns, and a moon goes round it on its orbit.** It stands where a
  list, a conversation, the replies to a post, what a relay says about a post, or a video or picture in full screen is on
  its way, at the start of the app, and in a pull once it was lifted. Beside a line of text it is small.
- **A profile that is not on this device has grey boxes** in the places of what is to come ("Profile").
- **A picture in a list has the planet in the middle of its box**, white over blurred colours, and so has the picture of a
  link card. It goes when the picture is there or could not be loaded. A picture that waits for a tap has none, and a
  video has none. In the composer a picture that is being added has one.
- **A link card whose page is still to be read has a small planet at its end.** It goes when the page was read, also one
  that names nothing, or could not be. A page that waits for a tap has its button there instead.
- **The orbit shows how much is there already.** Its dots light up one after the other: with each relay that answered, of
  those asked, in a list without a post yet, in a conversation, in a search and in a pull; at the first start with each
  part of what is looked up; with what came of a picture that is downloaded; and with what went up of the pictures of a
  post. None goes out while the planet is there. Where nobody knows a number the orbit is as it always was. No text says
  it: VoiceOver does when it comes there, "4 of 6 relays answered" or "40%".
- **Pictures load while the list moves, except those that fly past.** Under a finger the ones on the screen load, then the
  next ones in the direction it moves. A list that is let go and glides on loads the pictures of the place where it will
  stop.
- None of it changes the height of anything. With "Reduce Motion" or in Low Power Mode the planet stands still and only
  its brightness changes. VoiceOver says "Loading" where no text beside it does.

**Chosen here:** the planet has the icon's colours, the orbit and the moon the app's accent colour, and white over a
picture. A button that is at work (saving, posting, signing in) keeps the system's spinner, and so do the forms of the
settings and of zaps. "Storage" and "Data use" are pages to read: they show the planet while they add up, and "Storage"
while it deletes. An avatar on its way is its plain colour, without a planet.

A picture that is there within a fifth of a second shows no planet. Later ones do: the planet fades in, and then the
picture over it. Where a number stands on a picture for those not shown, there is no planet. The one of a link card waits
for the same fifth of a second.

A dot lights up once its part is whole, so an orbit that is lit all round means that everything is there. A ring in the
place of the orbit is bright as far as that, and fainter beyond. A relay that never answers counts as asked: a pull may
end with a part of the orbit unlit. With "Reduce Motion" the dots light up at once, not in turn. There is no number for
older posts at the end of a list, a gap, a video, a quoted post and a picture whose server does not say how large it is.

A relay has answered with the last of what it was asked for, not with its first page. At the first start the same relays
are asked for one thing after the other: the account's lists, where the people it follows write, their older lists, their
profiles and their addresses. These five are equal parts of the orbit. In a conversation and in a profile an answer can
lead to another question, and nobody knows to how many: one part more than there are relays stays unlit until the wait is
over, and VoiceOver says a percentage. The full screen loads a picture for itself, also while the list still does, and
each planet shows its own load.

Two screens above and below load as well: under a finger first those the list moves to, and in a glide those around the
place where it will stop. A picture that flew past gives its place to one that is wanted now, and loads when the list
comes back to it. Names and avatars load by the same rule. Everything else waits until the list rests: linked pages,
which change the height of their card, quoted and reposted posts, the mark beside an address, and what the user's
preview server knows of pictures. In Search and behind "N more pinned" nothing starts to load in a glide, because the
list there does not say where it will stop.

Alone in the place of a whole list or conversation the planet shows only after 0.6 seconds, or it would flash at every
opening. Home waits a little longer, as the cover of a start does ("Home").

### Small surprises

**The app's planet does something else now and then, and always in play.** A surprise changes how something looks, never
where it stands, how long it takes, what it means or whether it can be read. Nobody waits for one, the start of the app
aside. **With "Reduce Motion" or in Low Power Mode there are none.** This is what there is:

- **At the start of the app** (see there): the ways it comes and gives way, its jokes, the rice cake of New Year, and the
  hare in the moon on the evening of a full moon.
- **In a pull** (see there): the four drawings under the finger. When it goes on far beyond the point at which it asks,
  the stars of the app's icon light up round the planet, one after the other, and go out with the finger's way back.
- **At a tap on the heart** it is the planet for a moment, turns and is a heart again; or the moon goes once round it. The
  heart is filled from the first moment as always.
- **At a repost**, once "Repost" was chosen in the question, the moon goes half round the arrows and leaves with the post.
- **While a post is sent** the moon sits at the tip of the ring round "…" and goes from relay to relay with it. When all
  took the post, the check comes and goes as it always did, and then three moons fall from the ring and are the dots of
  "…".
- **Beside "Nothing new"** the planet rises, turns, and has set when the line goes.
- **While something loads** the planet looks different now and then:
  - a comet flies round it in place of the moon, and its way glows behind it for a moment;
  - day and night go round it with the moon, and at night its towns are lit;
  - its orbit is a ring like the icon's, which tilts under the weight of the moon;
  - the rare guest: the moon is in the middle with its hare, which hops after the planet that goes round it.
- **When it takes longer than five seconds** the planet opens its eyes, looks after the moon and blinks.
- **At the end of a list that has nothing older** a flag waves on the horizon of a planet, and the moon sits beside it.
- **In Messages while there is none** the envelope floats in a ring like the icon's.

**Chosen here:**

- Of 30 waits five have the comet, five the night, five the ring and one the hare. The other fourteen have the planet as
  it always was.
- **All planets that turn at the same time are the same one,** those over pictures too, and none changes while it is
  seen. The next one is picked when nothing has turned for a second. The first one after the start of the app is the
  usual one, and so is one whose pictures are not made yet.
- A pull hands over to whichever planet it is. The comet and the ring go on where the drawing ended; the night and the
  hare fade in over it.
- Only the planet with the icon's face has eyes, not the one of the night and not the moon. Over a picture it has none.
- One heart in four is the planet and one in four has the moon, in lists and under an opened post. A tap that takes the
  heart back has neither, nor has a reaction by a swipe or a menu. One repost in two has the moon, and one "Nothing new"
  in two the planet. The ring's moon, the stars, the flag and the envelope are always there.
- The planet beside "Nothing new" has a place of its own at the start of the line, which is 22 points wider for it from
  the start: the words never meet it. At the accessibility text sizes the line has no planet.
- The first star comes when the first row stands 100 points below its place, the last of the seven at 134, which is about
  300 points of the finger's way: a thumb can do that. In the sling the planet sinks a little meanwhile, or the bar would
  hide the highest star.
- The flag stands under the words of the last row, and no row is higher for it: in Home and the timelines in the blank room
  that is there for the round button, in Mentions, a profile and a hashtag on the row's empty second line, where the
  horizon ends with the row. Messages, Search and a post's page have no such row and no flag.
- A moment ends at once when its heart or repost is taken back or could not be carried out, and when its row scrolls away.
- They have no page among the settings one looks for something in, but one that is there to be found: "The far side of
  the moon" says how often they come and which.

### A post in a list

- Two lines beside the avatar. The first: the display name, then in a fainter colour the `@name` when it says something
  else, and the time at the right edge, with a small shield before it on a protected post ("Protected posts"). The
  second: the NIP-05 address, else the short npub. Then the text, media, link card and quote, then the buttons. A quote
  with words after it stands between the words.
- **A reply says whom and what it answers**: above its text stand "Replying to" with the name and one line of that post,
  in every list. A tap opens the post answered.
- The time is an age ("20s", "9m", "3h", "2d") that counts on by itself, and the date after a week. Settings, "Date
  format" under "Display", show the date and the time instead, as the phone's region writes them.
- Beside an address a small mark says whether it points to that account, or to somebody else or nobody. It never says
  "verified": the address says nothing about who somebody is. Without an answer there is no mark.
- **The buttons stand at the same places on every post**, whoever wrote it: reply, repost, heart, zap, share and "…",
  even steps from the text's left edge to the right one, and under the opened post of a detail where they are under every
  other. The zap's place is empty for somebody who cannot be zapped and on the account's own posts.
- **The buttons can be left out** ("Display"). Then a long press on a post has all they do, the other accounts included,
  and VoiceOver has it as actions of the names and the text. What the buttons tell stands before the time instead: that
  one reposted the post or reacted to it, a small ring with the number of relays while it is sent, and "Not sent", where
  a tap asks whether to try again or to discard it. None of these signs changes the height of a row: the name gets
  shorter. An opened post always has its buttons; the posts above and below it do not.
- **"…" opens the same menu on every post**: Hide post (not on one's own), Relays, Translate, Bookmark, Pin to your
  profile, Copy address, Open in browser, View quotes, View reposts, View reactions, View zaps (for somebody who can be
  zapped), View details (not where they are open already), and at its end Mute, or Delete post on one's own. While a
  post is sent, a ring around "…" shows how many relays took it (see "How a post went out").
- **Bookmark** puts the post into the account's public list of bookmarks (NIP-51, kind 10003), the one other apps show
  too, and "Remove bookmark" takes it out. It stands in the menu of the heart as well. The menus say at once what was
  tapped. The list may be another app's: it is read from the relays before every change, without their answer nothing is
  changed, and everything else in it stays, its private part too. An article goes in by its address, so that the
  bookmark leads to its newest version. A post no relay has yet cannot be bookmarked.
- **Translate** shows the text in the user's language, for a post in another one. The phone translates it by itself: the
  text goes to no server.
- Text longer than 10 lines folds at 10 with "Read more". The words before and after a quote count together. A tap on
  the text or on "Read more" opens the post's detail; nothing expands in the list.
- The avatar and the name open the profile. A picture opens full screen, sharp: as the list shows it at once, then with
  all the detail it was downloaded with. One the list does not have yet shows as in its box, blurred or grey, with the
  turning planet until it is there. A pinch or a double tap enlarges it, and a finger moves it about.
- **Full screen shows the picture and nothing else.** A tap shows what lies over it, the close button and the picture's
  description included, and another tap hides it. The description stands at the bottom and scrolls when it is long.
- **A drag up or down closes it:** the picture follows the finger like a card, gets a little smaller, and the list
  shows behind it. After a short drag it goes back. A drag sideways goes to the next picture or video of the post. On an
  enlarged picture a drag moves the picture.
- **A tap on a video plays it**, full screen and with sound. It has play and pause, a slider to move in time, and mute.
  Of a video alone in its post a drag sideways moves the time, which is shown meanwhile.
  In a list nothing of a video loads or plays, and on mobile data the tap is the permission. Until its first frame is
  there it shows as in the list, with the turning planet. One that cannot be played says so and offers the browser.
- Next and previous go through all pictures and videos of the post too. Closing leaves the list as it was.
- Through the user's own preview server the lists show small copies (see "Preview server"). Full screen then loads the
  picture itself from its own site.
- Full screen takes an original of up to 20 MB, a list 8. When it is larger, a line over the picture says so, with a
  button that opens its address in the browser. It comes once by itself, with the other buttons, and goes with them. When
  the original does not come, the line says that, but only once a tap brings the buttons.
- Someone without a picture, or whose picture cannot be loaded, has a planet for an avatar, the same one everywhere and
  always: [stellarid](https://github.com/ikuradon/stellarid) draws it from the public key. The app draws it itself and
  asks no server. While a picture is on its way the avatar is a plain colour, from the key too.
- Pictures keep their shape, up to a height limit. Very tall ones are cropped in the centre. Several pictures form a
  grid; from five on, the fourth tile says "+N".
- **A picture alone in its post that is too long for its box has soft waves where it is cut**, as a drawing shows that
  something goes on: at the top and the bottom, or at both sides. There are no words for it on the screen; VoiceOver says
  "Partly shown". Several pictures are cut to their tiles without a sign.
- Until a picture is there, its box shows it blurred, when the post brings that (a blurhash, NIP-92) or the user's own
  preview server knows it, else it is grey. Videos show theirs too. It changes no height, and under a content warning
  nothing of it shows.
- After a relaunch, pictures and link cards that were seen before have their shape from the start.
- A repost shows who reposted and when, then the original as a full post. Reposts of one post are not merged.
- **A post that no relay has any more still shows when the repost brought it along**, as most do. It has to be the very
  one the repost names, and its id and its signature are checked like any other's. It is taken only when a relay that
  was asked for it answered, so that a deletion is known, and never when its author deleted it, asked for it not to be
  spread (NIP-70) or let it end (NIP-40).
- A quote is a card with its author, up to six lines of text and its media. A tap opens the quoted post's detail.
- **A quote stands where the text names it**, in every list and on an opened post: between the words before it and the
  words after it. One without words after it stands last, below the pictures and the link card. A post has one quote
  card and one link card; a further post or page it names stays a short link among the words. Its page has a card for
  each ("Post detail").
- **Picture posts (kind 20) and comments (kind 1111)** are read where a post names one: quoted, reposted or answered. A
  picture post shows its title, its text and its pictures, a comment its text, in the card, in the line that says whom a
  post answers, and as a post of its conversation. Each has a page like any post. Content warnings, mutes and an end hold
  as for every post. No list has them as rows of its own.
- **An article (NIP-23, kind 30023)** shows where a post names it, by its address (`naddr`) or by the id of one of its
  versions: in the card of a quote or of a repost, and in the line that says what a post answers. The card has its
  author and date, its title, its summary and its picture. A tap opens its page ("Articles").
- What the app cannot draw yet (videos, polls, highlights, a quoted repost) is looked for all the same and shows as one
  line with its kind.
- A content warning covers text and media until it is tapped. Then its words stay above them as a small line. With
  "Always open content warnings" (Settings, "Display"; off) nothing is covered in what a list takes from then on, quoted
  and reposted posts included. A post already in a list stays as it is.
- `nostr:` links without tags work too. A mention shows the person's name and opens their profile.
- Web links in the text are shortened. A tap opens the page where "Links" in the settings says, and so does one on the
  link card, whose link stays in the text. Media URLs and the post or article that became the quote card leave the text;
  a further post or article shows as a short link that opens it, and is looked for where its address says. An address
  that names anything else (`naddr`: a list, a live stream) shows as the same short link, and a tap opens its page on the
  web. A hashtag opens the list of its posts.
- A link card says the day its page was published, behind the host, when the page tells it. It stands in the same line,
  so no card is higher for it. A page read before the app looked for the day has none until it is read again.

**Chosen here:** with large letters the name has the room. At the accessibility text sizes the time stands in the second
line with the shield, and one size earlier when it is the date and the time of day; the address beside it grows no
larger than the time. In a quote, where a name has one line, it is as short as it can be there: of another year only the
year. A short key has fewer letters then and keeps its last four, which tell two people apart. Who reposted is their
name alone where "reposted" has no room, for the sign beside it says so. The reason of a content warning has two lines.
The sign of a repost of one's own is green and bolder, so that not the colour alone says it.

A link shows its host and the start of its path, 32 characters at most, never a user name written before the host. A
person whose profile is not stored yet shows as a short key; their name replaces it when it arrives, which may wrap that
text again but moves no post being read. That happens once: when the person takes another name later, the text keeps the
one it shows until the list is built again, so a newer profile changes the height of no post in any list. While the
picture of a newer profile loads, the one before it stays. A name in a text is cut after 30 characters. A revealed
content warning stays open until the list is built again.
The line that says what a post answers, and a notification, say the words of a warning only, also with the switch on. A
tap on an empty place of a post opens its detail too, which is how a picture without a text gets there, and one on an
empty place of a quote card the quoted post's.

Punctuation alone after a quote is no words: it ends the words before the card, which then stands last. An emoji, a
hashtag and a link are words. A quote that only a tag names has no place in the text and stands last too. "Read more"
stands under the words that end there. When the ten lines are used up before the quote, that is above the card, and the
words after it show on the post's page only. VoiceOver reads the words of a post in a list as one text, in their order.
A quoted post that arrives late makes its card grow at once while the top of the quoting post is on the screen: the
words under the card then go down once, as the posts below do. While that top is above the screen the words under the
card may be what is being read. So the card stays as it is and goes on saying that it loads, until the quoting post has
left the screen, the list is pulled or the user goes to the newest post. It does not count among those waiting. "Show"
on a card, and a mute, wait for nothing. The posts above and below an opened one do the same.

The title of a picture post is the first line of its text, and shows once when the text repeats it. Its words count for
muted words, and a timeline of posts with pictures shows a repost of one. An answer to a picture post or a comment cannot
be written yet: NIP-22 has a kind of its own for that, so the app says so at the tap, before anything is written.

The two lines of a reply have their place from the start and one height whatever they say. A post answered that the
device lacks is looked for by its id, as a quoted one is, and its line says meanwhile that it loads, or why it cannot be
shown. Of a post without words it says what it is ("Picture"), of one with a content warning only that, and a muted
person's shows neither the words nor the name, also while the post is looked for. A repost shows the lines of the reply
it reposts. In a quote card they are not there.

An age below five seconds is "now": clocks differ by more. It changes every second in the first minute, then every
minute, hour and day, and moves nothing. The date has a year only when it is not this one. The second line stays blank
for somebody without a name and an address, whose npub is the name already. An address like `_@example.com` shows as
`example.com`, as NIP-05 asks for. Whether an address points to its account is asked only of those on screen, and kept
on the device: seven days when it does, one day when it does not. A server that cannot be reached, or that sends more
than 64 KB, changes nothing.

A stored profile is asked for again when a relay last answered about it more than a day ago, on mobile data more than a
week ago. That is done for the people whose posts, reposted and quoted ones too, are on the screen, 20 at a time and
only while the list stands still and nothing else is loading. It goes to the relays that are connected anyway, like the
profiles the device lacks, and a question nobody answered is asked again after five minutes. When each of 2,000 people
was asked about is kept on the device, in the file named below.

"Open in browser" opens the post's page on the site chosen under "Links", njump.me unless another is chosen. It shows a
post to whoever has no Nostr app. The app itself asks that site nothing. Translate stands on a post when the phone
recognises its language and it is none of those in the phone's settings; for a language it does not have yet, iOS offers
a download.

The text a planet is drawn from is the public key in hexadecimal digits, in lower case: stellarid takes any text and
says nothing about keys. The avatar is the middle of its picture, the planet and a rim of the sky around it, since moons
and rings are lost at this size. The colour also stands while the profile is on its way, and gives way to the planet
once a relay answered that it has none; while nobody answers, it stays. On mobile data an avatar that waits for a tap
keeps its colour under the icon, and one without a tap of its own shows the planet. Planets are kept in memory only.

What the app read of linked pages, 1,000 of them, and the sizes and blurhashes of 2,000 pictures stay on the device, in
a file for each account. It is in no backup, the system may delete it, and it goes with the account. A page is read
again when its card is on screen a day later or more, on mobile data only through the user's preview server. The card
that shows keeps what it says; the next list has the new one. The size a list first learned of a picture counts for as
long as the list is there, so no post grows twice.

The card of a page in Shift_JIS, EUC-JP or ISO-2022-JP shows its words as they are written there, also when the page
names no encoding or a wrong one, and a title that was kept garbled before that is asked for again once.

Full screen shows up to 4,096 pixels on the longer side. That comes from the file on the device: nothing is downloaded a
second time, and when the system deleted the file, the picture stays as the list shows it. A double tap fills the screen
with the picture, and another one shows it whole again. Every page starts whole, in the middle of the screen, and does
not move when the buttons come and go. A tap on the status bar does nothing there, so the list below keeps its place.

A drag is one thing from its first points until the finger is lifted: to the next picture, or to close, or the time. It
closes after about a fifth of the screen's height, or when the picture was thrown, and not when the finger turned back.
An enlarged picture whose edge is reached hands the next drag on to the pages. The picture flies out of its box, in a
list, on a post's page or in a quote, and back into it, and the box is empty meanwhile. One the list does not show,
under "+3", fades, and so does one that is not there yet. With Reduce Motion all of them fade, and the card gets no
smaller. With VoiceOver or Switch Control the buttons and the description are always there, and VoiceOver's gesture for
going back closes the viewer. A tap on a video that plays shows the buttons and does not stop it; the button does, and
the mark in the middle starts it again. A drag across the screen moves the time by the length of the video, or by a
minute and a half of a longer one. A description is kept up to 6,000 bytes.

Only the video that was tapped plays at once; one reached with next or previous, or under the "+3" that counts the rest
of a post's media, waits for a tap of its own. A video stops when it is closed or paged away. When the app leaves the
screen it waits where it was. Other apps' sound comes back in each case, and at the video's end. A video is heard with
the silent switch on too, and one without sound leaves the music of another app alone. There is no picture in picture.
An address that is not HTTPS on a public host is not asked for. The system's player loads the video itself, so where a
server sends it on to is not checked as for a picture; the app sends no cookies and keeps nothing of the video.

### Long press

A long press lifts what the finger rests on off the list, as a card, and puts a short menu under it. It is the same in
every timeline and in a post's detail: on a post, on a button under it, on somebody's picture, on a picture in a post, on
a link's card and on a reaction under an opened post.

**A tap on the card opens what it shows:** a post its page, a person their profile, a link its page, a picture the full
screen, the names over the heart or the repost button and a reaction the list of everybody. It never writes anything: a
tap on a lifted heart does not react. What is open already, and a button that lifts without names, only closes.

- **On somebody's picture** a small card of them opens: their banner, picture, name and address, up to four lines of
  their biography, whether they follow the account, how many people they follow and how many posts of them there are. A
  line under the numbers says they are what this device knows.
- Its menu: Mention, Mute with its times (or Unmute and "Pause the mute"), Add to a list, Open profile, Share, and at its
  end Follow or Unfollow, which asks first. One's own picture has only Open profile and Share, a read-only account no
  Mention, list or Follow. The line "NAME reposted" lifts the same card, and from there and from every picture in a row of
  Mentions one comes to what they wrote then too ("Posts around a moment").
- **On the heart and on the repost button** a card names who reacted, or reposted and quoted, over the entries of that
  button: for the heart a line for each of the three emoji used most and how many others there are, each with up to
  four people and the number of the rest. With nobody known there, the button lifts as every other does.
- **On a link's card**: Open link, Copy link and Share.
- **On a row of Mentions that says who reacted, reposted or zapped, and on somebody in the list of who reacted to a
  post**: the way to what they wrote then ("Posts around a moment"). A tap on the lifted row does what one on the row
  does, in Mentions the one beside its words: it opens the post.
- **On a picture of a post**, in a row and in full screen: Copy, Save to Photos, Save to Files, Copy address and Share.
  What is kept is always the original, byte for byte as its own site has it, never the preview server's small copy. It is
  loaded at the tap, when the device does not have it yet, and nobody but the picture's site is asked. A small plate says
  that it loads, with how much is there and a button that ends it, then that it was copied or saved, or why not.
- **Nothing is asked of a relay for a long press.** What a card says is what the device has at that moment; only the
  pictures on it are loaded, the usual way.
- **A lifted post can be dragged into another app**: whoever moves the finger as it lifts takes it along, and lets go of
  it over a note, a mail or a message. What arrives there is its text with its `nostr:` address below, or the address
  alone where only a link is taken. Of a post that stands behind a warning or is one line, only the address goes.
- **A finger that rested on a button never reacts or sends**, also when the iPhone was too busy to open the menu. Then
  nothing happens, and one presses again.

**Chosen here:**

- The card goes back to its place first, then the page comes. Nothing in the list moves for it.
- A quote in a post of a list lifts the whole post, so the tap opens that post. In an opened post a quote has a row of
  its own, and the tap opens the quoted one.
- A post that is one line, muted or folded, opens its page too. A direct message has no page: a tap on it closes the
  menu.
- Up to 1,000 posts of a person are counted, then it says "1,000 or more posts". People they follow come from their
  follow list, when the device has it.
- People the account mutes are left out of the card over the heart and the repost button, as out of every list of
  people.
- A link with a card has the entries of "Links" in the post's own menu as before.
- A picture is kept up to 20 MB. iOS is asked for leave to add to Photos at the first "Save to Photos", and for nothing
  else: the app never sees what is in there. Without it the plate leads to the Settings app, and nothing is loaded.
- A file is called what the picture's address calls it, without the signs a file's name cannot have.
- A video, a landscape the app drew and a picture of a post that is still being written have no such menu. In full screen
  VoiceOver has its entries as actions of the picture.
- A picture that is not the one of a post's row (in a quote, in a sheet, on a profile's own page) has no card.
- In what the search finds, on the page of all pinned posts, in the quotes, the bookmarks and the reactions a long press
  lifts the whole post wherever the finger rests, with its whole menu: iOS gives a row of those lists one menu only. A
  tap on it opens its page. With another account on the device that can sign, that menu has "From another account",
  which opens "Reply from …", "Repost from …" and "React from …". The amounts of a zap are in its sheet.

### Post detail

- The opened post stands out: full text, nothing folded, its media, the exact date and time, and the action buttons.
  Behind the date stands "via" and the name of the app it was written with, when the post itself says so. No list has it.
- **One button at the top right loads the conversation again**, as a pull does. While relays are asked it is the small
  turning planet, the only one on the page.
- **It has a card for everything its text names**, each once: every quote in its place, and under the pictures every web
  link that is no picture or video, in the order of the text. Ten quotes and ten links at most: the others stay links,
  and a line under the cards says so. The posts above and below it have one of each, as in a list.
- Above it, the posts it replies to, from the start of the conversation. With four or more, the ones furthest away
  collapse into "N earlier posts", which a tap opens.
- Under it what people did with it, as chips: **each emoji with the number of people who reacted with it**, custom ones
  as pictures (NIP-30), one's own marked, and beside them the reposts, the quotes and what it got in zaps. Over the
  replies stands how many there are. **Only an opened post has numbers; the lists have none.**
  - **A number that may be too low says so**: "40 or more replies", or a "+" behind it. That is so while relays are
    asked, when one of them did not answer, and when one has more than the app fetches.
  - A tap on an emoji reacts with the same one; a second tap takes back only that one.
  - A plus opens a sheet with all emoji: those used last, the account's own list (NIP-51 kind 10030) and its sets (kind
    30030), each with its name, then the ordinary ones in nine kinds. An index at the bottom leads to each of them, and a
    search finds them in English and Japanese.
  - A long press on a chip says who it was, and a tap on a name opens the profile. A tap on the reposts or the zaps
    lists everybody, one on the quotes the posts that quote it.
  - Where a custom emoji says which set it is from, the long press has "Emoji set of …" too, with the name of whoever
    made the set: it opens the set, which can be added there ("Custom emoji").
  - **Somebody's picture can be an emoji**: `:npub1…:` with its address, as nostter and lumilumi write it, here and in
    every text. It has the outline of the avatars. The search in the sheet finds people by name too, those with a
    picture, from this device.
  - The same lists open from the menus of the post's row in every list, over it: "View reposts", "View reactions" and
    "View zaps".
- Below it, every reply, oldest first, with replies to replies under the one they answer. Lines lead from a post to the
  answers to it. Where the row above a reply is not the post it answers, the reply says whom and what it answers, as in
  a list.
- What the device has shows at once; the relays fill in the rest. The opened post does not move meanwhile, whatever
  arrives above or below it.
- A post that is missing between two others has a place there, with the answers to it below, and is looked for by its id.
  When it cannot be found, its place says so.
- A row under the replies says when relays did not answer, and asks them again on a tap. Where the app stopped at a
  limit, it says that there may be more replies, and a tap looks for them. Else it says nothing: that relays are asked
  says the button at the top.
- Any post in it opens its own detail, and any author their profile.

**Chosen here:** the screen opens with the opened post at the top edge and its parents above it, reachable by scrolling
up. "Replying to" on the opened post goes up to its parent. The post stays at the top edge until the reader moves the
list, then where they left it, as long as it begins in the upper half of the screen. Further down, or out of sight, the
row at the top edge stays, as in Home, also when the post it answers arrives and gives it another place. While the list
runs on after a flick, nothing is added.

On the opened post, too, a quote that no words follow stands last, after the links. A comma or a full stop alone between
two quotes is left out. Of more than ten quotes the first that a tag names has a card, then those the text names, in its
order. Only the cards near the screen are asked for, and on mobile data each waits for a tap of its own. A card that
grows late moves what is under it down once while its top is on the screen; one above the screen, or cut by its top edge,
grows upwards, and the words under it stay. "Show" opens one card, downwards. A long press does on each part what it does
on a post in a list.

What a reply answers is what its tags say: the marked ones, else the last one. A quote of a post is not a reply to it,
also when an older client tagged it like one. Replies are indented up to four levels, deeper ones no further: there a
straight line joins an answer to the post right above it. When parents collapse, the two nearest stay, and so does
every one that was on the screen, since the reader may be at it. One alone does not collapse. A deleted post keeps a
place only when it is above the opened post or somebody answered it. A repost opens the post it reposts. When posts
answer each other in a circle, each shows once.

The app's name after "via" comes from the post's `client` tag (NIP-89), which anybody can fill: it is one line of at most
40 characters, and a tap on it does nothing.

Who reacted counts once for each emoji. "+", a red heart, words, and a custom emoji whose picture cannot be loaded are
hearts; "-" is not counted. Reactions and reposts of muted people do not count, and the list of who zapped leaves them
out. The emoji of the most people come first when the post opens; later ones go to the end and none changes its place
under a finger, until a pull sorts them again. Up to 24 emoji show, and the account's own; "N more" lists the others. On
mobile data a custom emoji that waits shows its name, and for somebody's picture their planet stands there.

Somebody's picture is the one the post or the reaction names, also after that person took another. Mutes go by who wrote
it, not by whose picture it is. It loads and waits as an avatar does; in a text that person's colour stands there until
then. Without a tag it stays text. The key it is called by is read out to nobody: VoiceOver says "a person's
picture".

Reactions are asked for from the relays the replies are asked from, 500 on each at most, 40 on mobile data, and new ones
with the new replies. A relay that has more than that, of them or of the replies, is asked for the number alone where it
says that it can count (NIP-45): three relays at most, which are connected already, for ten seconds. The largest number
shows, for the reactions as "900 or more reactions" behind the chips, which opens the list of everybody. It is the
relay's word, with what muted people wrote in it, and so never more than "or more". What is stored shows with the post,
and what comes later moves only what is below it, not a reply that is being read. The same relays are asked whether
somebody took a reaction back, once for each reaction and not on mobile data. The long press names eight people and
leads to the list of all, which shows each with the two name lines of a post; no server is asked about their addresses
for it. A read-only account sees all this, and a tap says what is missing.

A list opened from a row begins with what was asked for, then the rest of who did what. It shows whom the device knows of
at once and asks the relays the detail would ask, for reactions, reposts and zaps alone. While nobody is known it says
that relays are asked, and then that nobody was found, or that some relays did not answer. Pressing a button long asks
nobody anything; only the entry does.

The number of quotes shows once one is known. One question for them goes out with the one for the reactions, when the post
opens and at a pull. A muted or deleted quote does not count.

The index has a sign for each kind and the first emoji of each own section, and marks where the list is. With more than
six own sections a key at its end leads from these to the ordinary ones and back. Common emoji stand there until one row
of others was used. When a set arrives, the row at the top stays. It can move what stands below that row, so a tap in
the half second after it picks nothing: it was meant for the emoji that stood there before. On mobile data an own section
whose picture waits has the first letter of its name in the index.

The ordinary emoji are those every iOS the app runs on can draw (Unicode 17). Skin tones and newer emoji are not
offered; they can be typed.

The search takes the English and Japanese names of emoji, the names of the account's custom ones, and any emoji typed
there, skin tones too. It puts an emoji's own name before the words it is also known by; flags are found by their
country, families and professions have names too. A Japanese name is found before it is converted where Unicode has it in
kana, and by a part of it; an English one without its accents, and by the beginning of a word in it. Of the custom ones,
those of just that name come first, then those whose name begins with it. While something is searched there is no index.
People stand below the emoji, 20 at most, the followed ones first. They are found by the names and addresses "@" finds
them by, also by a name of one's own.

Among the emoji used last somebody's picture is the one they have now, and VoiceOver says whose it is.

Each time the sheet opens the account's relays are asked whether the list is a newer one ("Relays and data"), since
another app may have changed it a moment ago. A newer list shows as soon as it is there, and the sets it names are asked
for at once. The sets are asked for when the sheet opens too, from the relays of whoever made them; those the account
made from all of its relays, as its lists. Those that are missing then are asked for from the account's own read relays
as well, eight at most and three on mobile data: another app that subscribed to a set found it there. With "My relays
only" these are the only ones asked for the sets of others. The questions go on when the sheet closes. A set is asked
for again after 24 hours, whether it was found or not, so that what its maker added comes: also after a new start of the
app, and on Wi-Fi when it was looked for on mobile data. One that nobody answered about is asked for when the sheet
opens again. Meanwhile what was there before shows: a relay that does not answer takes no set away. A set its maker
deleted is left out, and does not count as not found.

Up to 200 sets are read, 1,000 emoji in each and 10,000 together, in the order of the list. A picture that is in several
sets shows in each of them and counts in each. Other apps can show more or less: this one leaves out deleted sets,
pictures without an https address and names with other signs than NIP-30 allows.

Replies are asked for by the opened post, by the start of the conversation, and then by every reply found, until nothing
new comes, or at 1,000 posts, 30 questions or 200 missing posts looked for by their id; from there the row under the
replies goes on. The missing ones not looked for yet say that they could not be loaded. Asked are the account's own
relays, those the authors of the opened post and of the start read, those most of the authors of the replies read, and
the ones where the post was seen or that a link to it names. A relay that has more than it sends at once is asked for
the rest. A relay of the last two kinds that does not answer at all is not mentioned. While the screen is open, the
relays are asked for new replies every 30 seconds, not on mobile data or in Low Power Mode. "My relays only"
asks nobody else, and mobile data only the first two kinds.

### Posts around a moment

Somebody one does not know reposts or reacts: what are they writing just now? **"Posts by NAME around this time"** opens
their list at that moment, on a screen of its own: the post nearest to it stands at the top edge, newer ones above it and
older ones below, replies and reposts too, and both directions load on as one scrolls. The entry is

- in every menu of a repost, the button's and the long press's on the post, and in the long press on the line "NAME
  reposted", which lifts the card of that person;
- in the long press on a row of Mentions, and on each picture in it. Where the row tells of several, the entry is "Posts
  around this time" and has their names, the newest ten;
- in the long press on somebody in the list of who reacted to a post or reposted it.

**"Home around this time"**, below it, opens Home the same way: the newest post of that moment at the top edge. It is a list
of its own over the screen one is on. Home itself stays where it stood, with its place, what is unread in it and what
the account's other devices know of it.

**Chosen here:**

- A moment nobody can know has no entry: one that is still to come, and a zap in the list of who reacted, where one line
  can stand for several. Of somebody who did several things in one row of Mentions the newest counts.
- Nothing in the list marks the moment: it stands under the title, with its date. Going back leads to the list one came
  from, as it was.
- What is between two posts is never missing unsaid. Towards now the posts are asked for a stretch of time at a time,
  from an hour to a year long, by how much somebody writes, and a stretch shows once it is whole. When relays do not
  answer, nothing newer shows, and a pull asks again; below, the last row says it and takes a tap. Of a relay that
  falls silent in the middle of its answer, what it sent counts, and it is asked for the rest again.
- The relays are asked as for that person's profile. What the profile, Home or an earlier look covered already is read
  from the device. What is asked for here is kept like every post, but it counts as read nowhere else: the profile does
  not take the middle of somebody's past for its end.
- The list has no header, no pill and no number. The posts of somebody muted are one line each, as on their profile.
- "Home around this time" goes as far back as Home is whole, which is where its gap markers begin. Further down the device
  has only some people's posts, and there is no such entry. In Home itself a repost has none: it stands at its time
  already. The list begins with what is unread in Home, and nothing read in it counts as read there.

### The quotes of a post

"View quotes" in the menus of a post, and a tap on their number under an opened one, open the posts that quote it, on a
screen of their own: newest first, as full posts with their buttons, like in every list.

- What the device has shows at once; the relays fill in the rest.
- A row under them says when relays did not answer, and asks them again on a tap. When there is no quote, the screen says
  so.

**Chosen here:** a quote is a note that names the post in a `q` tag (NIP-18), or, as older clients write it, in an `e` tag
marked `mention`, or without a mark when the text links to the post too. Asked are the account's own relays, those the
post's author reads and those where the post was seen, for up to 500 notes of each kind of tag at a time, 40 on mobile
data; the row under the quotes goes on from there. Once the reader moved the list it only grows at its end, so the post
being read stays where it is, and a new quote above comes with the next pull. Strangers' posts that look like spam fold as
in a hashtag's list. Muted and hidden posts are left out.

### Articles

The page of an article says what it is about, and leads to its text.

- It is the page any post has: the article's picture, title and summary with its author, the date and the buttons, what
  people did with it, and the answers to it.
- **"Read the article"** opens its text as a web page, on the site chosen for articles under "Links", in Astrenza or in
  the default browser as every web link. Reading an article inside the app comes later, as work of its own.
- **The page goes by the article's address**, which stays the same when its author changes the article: they send the
  whole article again as a new version. What the device has shows at once. The relays its author writes to are asked for
  a newer version, and it takes the place of the older one, also while the page is open. The answers below stay where
  they are.
- "Copy address", "Share" and "Quote" give the article's address, so whoever gets it finds the newest version.

**Chosen here:** only the title, the summary, the picture and the date are shown, and of the text itself nothing: it is
Markdown, of which the app draws none. An article without a title shows its summary, and one without both the word
"Article" alone. A title has up to three lines in a list and all of them on the page. The date is that of the version
shown. Muted words count in the title and the summary.

In a list a post has one card for the posts and articles it names, the first one's. What comes back for an address is
checked against it: its kind, its author and its name (the `d` tag), and its signature as for any other event. A version
older than the one stored is not shown, also when somebody quotes or reposts just that one. The relays are asked once
when the page opens and at every pull, whether the author took the article back too. A card asks only while no version
is stored.

Reactions, reposts, quotes and answers are those of the version the page was opened with: other apps name a version by
its id, and one page does not add up several. What the account does on a page that took a newer version meanwhile goes
to that one and shows among the others, and a second tap on an emoji takes it back from whichever version it was given
to. An article cannot be answered yet, as a comment cannot.

An answer that names a version shows the newest one above it, and keeps it there when that is changed. Of a version the
device never had a relay has to say which article it was of.

### Profile

Header image, avatar, the two name lines of a post without the time, a bio of up to four lines with "more", the website
and the lightning address when the profile names them, and the follow count. Below it four lists: "Posts", "With
replies", "Media", the person's own posts with a picture or a video, replies too, and "Reposts". Opened from any avatar
or name, and as a tab for the account itself.

- **The header image has no frame.** It goes from edge to edge and up under the bar to the top of the screen. A pull
  stretches it.
- **The avatar lies half over the image's lower edge, and moves into the bar as the list scrolls**, getting smaller, as
  far as the finger has scrolled. In the middle of the bar it stays. All four lists show the same there.
- **Someone without a header image, or whose image cannot be loaded, has a landscape in its place**: what one sees at
  night who stands on the planet of their avatar. The app draws it from the public key, the same one always, on every
  phone and in light and dark.
- A tap on the image, the landscape or the avatar opens it full screen. On mobile data the first tap loads the pictures
  of the profile. A planet opens nothing.
- The newest post the person pinned (NIP-51, kind 10001) stands above "Posts", marked "Pinned", a full post like the
  others, with the picture and the name of whoever wrote it. One's own stays in its place among the posts too. With more
  than one, "N more pinned" under it opens the others in a list of their own, the newest pin first.
- A pinned post that is not found takes no room and is not mentioned.
- **It does not change before one's eyes.** The relays are asked at the tap, beside reading what is stored. A stored
  profile is held back until they answered, 0.3 seconds after the tap at most, while the screen slides in. What comes
  later fades in where it stands, and only the parts that changed: the name, the address, the bio, the follow count and
  the pictures, each for itself. A picture stays until the newer one is there.
- **The header is as high as what is known of the person.** Whoever wrote no bio has no gap there, and whoever names
  neither a website nor a lightning address no empty line. When a newer profile brings more or less than the one shown,
  the height follows at once until a finger has moved the list; after that only while the header is off the screen or at
  a pull, so that nothing moves under who reads.
- **The bio is read as a post is.** Links, hashtags, people, posts and articles in it have the accent colour, and a tap
  opens them as in a post. People show by name. On the card of a long press they have the colour too, and open nothing.
- **The website** opens where "Links" in the settings says. A tap on somebody's lightning address opens the zap sheet.
- **"Follows you"** stands beside the follow button of whoever follows the account, as far as their stored follow list
  says: no relay is asked for it, and without a stored list nothing is said.
- **The follow count opens the people they follow** in a list of their own, each with a button to follow or unfollow.
- **"Give a name" in the menu gives somebody a name of one's own**, a read-only account too. It stands wherever the app
  shows them in place of the one they chose: in every list and text, in the search, the composer's suggestions, messages
  and notifications. On the profile the public name has a line under it, so that nobody passes for somebody else, and
  beside a post the `@name` says what they call themselves. What is written or sent always has the public name.
- **A name of one's own stays on this device**, for each account apart. Nobody else sees it, it is in no backup, and it
  is gone once the account is removed. Emptied, or with "Remove the name", the public one is back.
- **The profile has the real name and pictures** while people are shown as planets ("Display"): this is where one looks.
- The menu has "Copy npub" and "Share", on the own profile too, and "Search these posts" ("Search and hashtags").
- When nothing is stored of somebody, the screen shows at once, with grey boxes in the places of the name, the address,
  the bio and the follow count, until something comes or the relays have answered. Only then is room kept for a bio of
  four lines and the line after it, and what the profile does not need of it goes as it comes.
- The list of the pins is asked for with the person's profile, and a post the device lacks by its id, like a quoted one,
  once for each opening and pull.
- **The account's own profile opens what it collected**, in two lists of their own: **"Bookmarks"**, the one added last
  first, and **"Reactions"**, the posts it reacted to, by the time of the reaction. Nobody else's profile has them. What
  the device knows of shows at once, then the relays are asked: for the newest list of bookmarks, and for reactions page
  by page, older ones as the end comes near. A post the device lacks is looked for like a quoted one. A line under the
  list says how many are not shown because nobody had them, that bookmarks are public, and when another app keeps
  private ones in the list, which Astrenza does not show.
- **Any post is pinned to one's own profile from its menu**, "Pin to your profile", whoever wrote it, and "Unpin" takes
  it down again. The list may be another app's: it is read from the relays before every change, and without their answer
  nothing is changed. The profile shows the change at once, and says so when no relay took it.

**Chosen here:** the name stands under the avatar, over the whole width, and the button to follow or edit beside it. The
bar has no title of its own; VoiceOver says the person's name there. The image fades into the list's colour towards the
top of the screen, so that the time and the battery can be read on any image, and as a whole on its way up, until the
rows go under the bar, which covers them as in every other list. With Reduce Motion the avatar does not fly: it goes
under the bar with the list, and a small one fades in in the bar. The avatar grows with the text size up to 104 points.
Opened full screen, both fade in and out.

The website and the lightning address share one line; with the largest text sizes each has its own, and so have the
follow count and the bio's "more". Until the header may change its height, a longer bio is drawn in the room there is,
with "more", and one that comes where there was none waits. One's own profile changes at once when it was edited here:
its owner just wrote it. What another app wrote, or the name of somebody in the bio that comes late, waits there too.
The other three lists of a profile take the header over as it stands. Only a web address counts as a website, and one
written without `https://` gets it. Of a bio at most 20 people are looked up, by name only: no picture of theirs is
loaded. An opened bio keeps the names it opened with until "less". A bio of more than 4,000 characters is cut there,
before the word it would end in. A bare `npub1…` without `nostr:` stays text, as in a post.

A name of one's own is one line of at most 100 characters and draws no custom emoji. It shows at once, in texts that name
the person too: the user asked for it, so it does not wait for the next list as the name of a newer profile does, and the
post being read stays where it is. Other apps write such names into the follow list, some without being asked and all for
everybody to read. They stay there as they are, and Astrenza writes none. When somebody has one there and none here, it
stands in the field of "Give a name", with a line that says where it is from, and counts only once it is saved. When the
names cannot be read, none is saved over them. A notification has the name on a locked screen too.

The list of followed people begins with whoever was followed last. It shows who they were when it was opened: somebody
unfollowed there stays until the list is opened again. A picture that did not come is asked for again after five minutes
at the earliest, when its row comes up, and not with every row that does; so it is in the lists of people and in
messages. "Share" gives the address other apps open (`nostr:nprofile1…`), with a relay where the person is found;
"Copy npub" the key alone.

Bookmarks tapped quickly one after the other are written together, as one change, and go out like any other list; "Not
sent" in Settings has one no relay took. The two lists grow by twenty posts at a time at their end. Each twenty waits up
to four seconds for the posts the device lacks, so nothing goes in between rows being read: what comes later than that
shows at the next pull. Until the reader moved the list, it goes in at its place. A bookmark or a reaction taken back
stays where it is until the next pull, so that a slip can be put right. Posts of muted people and deleted posts are left
out. A dislike ("-") is no reaction here. Of the reactions up to 1,000 are asked for at a time, 500 on mobile data, where
older ones wait for a tap.

A landscape has the colours of the planet, and its moons, its ring and its clouds in the sky. What covers the planet
makes the ground: hills, peaks, mesas, columns, dunes, balls of cloud, the sea on one like the earth, and holes on a
hollow one. It is in large pixels like the planet, the light comes from the right, and it stands on the lower edge of
its place, so a pull shows more of the sky. Full screen it is drawn twice as large. While it is not known whether there
is an image, and while one is on its way or waits for a tap, the place is plain, so no landscape shows just before an
image. It is kept in memory only, like the planets.

What comes later takes 0.2 seconds to fade in, also with Reduce Motion, since nothing moves. The posts wait with the
header. When a relay said already that it has no profile of somebody, their key shows at once instead of the grey boxes.
Of a stored profile without a stored follow list only the count is grey.

"Media" and "Reposts" show what the other two would, with the rest left out: nothing is asked for them alone. So one
that finds nothing reads five pages of older posts, and its last row then waits for a tap. Somebody else's picture that
the person reposted is under "Reposts" only. When a large text leaves the names of the four no room beside each other,
they stand in two lines.

The last entry of the list is the newest pin, as NIP-51 has it, and an entry named twice counts once. Of a long list the
21 newest are looked at: the one above the posts and up to 20 behind it. "N more" counts those that can be shown. Once
the reader touched the profile, a pinned post waits until its place is off screen or for a pull, so nothing they read
moves: the first one, another one in its place, and none at all. It does not go in with newer posts or on a return to
the screen. Before that it goes in at once. A pull shows what it finds pinned, except a post that then has to be asked
for by its id, which waits like any other. A pinned post its author deleted makes way for the next one at once. One by
somebody muted is left out, and on the profile of somebody muted it is one line, like their other posts. The list behind
"N more pinned" follows the profile and has no pull of its own.

The list of pinned posts is changed under the same conditions as the follow list ("Posting"), one change at a time. A
new pin comes last, which makes it the newest, and the other pins, tags and the content of other apps stay. Notes can be
pinned, whoever wrote them, replies too, one's own once a relay may have them. The list names each with its author and a
relay they write to. The author is not told. What other apps pin of other kinds stays in the list, and is not shown. A
pin made here goes in at once also where the reader is at the top of the profile, for they asked for it. "Not sent" in
Settings has a list no relay took, with Try again and Discard; once it is discarded, the one before counts again as soon
as a relay brings it.

### Relays and data

- **Everybody one follows is read from two of the relays they write to** (outbox), where they name two. The app reads as
  many relays as that takes, the ones that bring the most people first, on mobile data too: more connections cost little
  there, and the posts are the same. Whoever wants fewer sets a limit ("Limit relays" in "Reading and data", off; it
  starts at 20, and 8 on mobile data). It costs people: some are then read from one relay only, or from none. "My relays
  only", Low Data Mode and Low Power Mode keep to 20, and to 8 on mobile data.
- **A relay that is gone makes room for one that is there.** One that could not be reached for a day, while others could,
  is chosen no more. The app tries it once a day, and one that answers is read as before. Somebody whose relays are all
  gone is read from the bootstrap relays until one of theirs is back.
- **Chosen here:** the relays of the account itself connect first, then those that bring the most people. Those that
  bring one or two people wait until the network held for 10 seconds, so a look at the app between two stations does not
  open them all. A pull does not wait for them. 60 relays is the most the app reads for Home and the user's own timelines
  together; no screen names that number.
- Somebody without any relay list is read from every bootstrap relay that is asked anyway, not only from two of them,
  since nobody knows where they write.
- **Once a day the app looks whether somebody was missed.** Some people write to a relay of theirs that they are not read
  from, and some posts reach a relay hours after they were written, when nobody asks for that time any more. On Wi-Fi,
  once the app was open for a minute and has everything else, it asks every relay it is connected to for the last day of
  the people who name it. What it finds goes in where its date puts it, like any late post: nothing on screen moves. It
  shows nothing of itself, counts under "Data use", and says nothing about what is missing: no marker comes or goes by it.
  Somebody it finds on another relay is read from there too from then on, for 30 days after the last such find.
- **Chosen here, for the daily look:** it runs 20 hours after the last one, not on mobile data, in Low Data Mode or Low
  Power Mode, and not with "My relays only". It asks two relays at a time, up to 5,000 posts each, and waits while the
  user asks something. Leaving the app stops it, and it goes on with the relays that are left. Somebody of whom
  nothing came for three days is looked for three days back, on bootstrap relays as well; up to two of those are connected to for it,
  others each day, and none with "Limit relays".
- **A relay that offers to compare (NIP-77) sends only what is missing here.** Nearly everything the daily look finds is
  known, so there the phone and the relay first tell each other in a few short messages which posts they have, and only
  the missing ones are loaded. **Chosen here:** the relay's own page says whether it can do this. When it then refuses,
  breaks off, talks nonsense, takes longer than 10 seconds or does not send at least half of what it said it has, it is
  asked for the whole day like every other relay, and for the rest of that look too. A relay may also compare only its
  newest posts without saying so. When it speaks of nothing as old as what is known here, it is asked for the older part
  of the day like every other relay. Nothing else is asked this way.
- A name and a picture that the relays somebody is read from do not have are looked for on the two index relays, which
  then learn whose names this phone lacks: about 50 people once a minute at most, those on the screen first, and at once
  for a profile that is opened. Not in Low Data Mode, but for an opened profile, and never with "My relays only".
- A quoted or answered post is looked for on the relays its reference names, on those that sent the reference, where its
  author writes and where whoever refers to it reads. When nobody has it and the author's relay list is not known, that
  list is looked for with the names, and the post once more when it comes.
- **"Ask relays named in posts"** (Settings, "Reading and data"; on) is about the first of these: whoever writes a post
  chooses which relay it names, and that relay sees the reader's IP address. Off, no relay is asked for a post because a
  post names it, and one that is nowhere else has its line that it was not found. **Chosen here:** it also holds for the
  relays in an address that is typed, pasted or opened from another app, also in that of a list a timeline shows, and
  Save sets it, since the relays are asked anew. "My relays only" asks none of them anyway, so the switch is not shown
  with it.
- **Relay diagnostics say how many followed people are read from no relay that answers, and why**, and each reason opens
  who they are: picture, name, and the relays their list names. A tap opens the profile, from the settings on the tab
  under them, which close for it. **Chosen here:** the page shows them as they were when it was opened. A name nothing
  is stored of is looked for like one in a list. Somebody is "unreachable for now" from the first try in vain on, also
  when their relay opens and answers nothing, and while no relay opens at all nobody is, since that is the phone's own
  network.
- **On a network that comes and goes the app does not tire the relays**: it connects to each one five times in a row at
  most and then once a minute, whatever asks for it and for all accounts together. A connection that reached nobody does
  not count, so a tunnel costs nothing. A pull connects all the same, once a minute. Signers, wallets and messages never
  wait. A relay that says it wants fewer connections is left alone for as long as it says, 15 minutes at most; the
  people read from it are read from another relay of theirs meanwhile, and "Relay diagnostics" names it and says until
  when. **Chosen here:** what waits for such a relay to be sent says "Takes no more for the moment", as when it refuses
  posts.
- A connection made for a quote, a list, a profile or a post stays for 30 seconds after its last use, so ten quotes from
  one relay need one connection. It gives its place to whatever needs one, and closes with the others when the app is
  left.
- **A look at another app costs no connection.** After the app is left the connections stay for 15 seconds, in time iOS
  gives for it, or until iOS wants that time back. Nothing new is asked meanwhile: no stream runs, no older posts come,
  and no name is looked for. Posts that wait to be sent still go out, so whoever sends a thread can put the phone away.
  Then all of them close. Whoever comes back in time finds them open, and what came meanwhile is asked for as at every
  return.
- **Chosen here, for those 15 seconds:** what the app was asking for already ends, such as the relays of a post that is
  being looked for, or the first look at an account that was just entered. The connections to a signer and a wallet stay as
  long. A look for news that iOS wants just then waits for the end, so there are never both. What is not sent after the 15
  seconds goes out when the app is opened again.
  What a relay says about itself (its limits, whether it searches) is asked once a day, also when it cannot be read.
  When no answer came in time it is asked again at the next return: perhaps the network carried nothing.
- **A relay that hangs holds up nobody**: a connection that is not there after 10 seconds is given up and tried again,
  with 20, 40 and 60 seconds for the next tries. After a return the four relays asked first keep their place for 3
  seconds; then the others are asked, and those that hang when they are there.
- **On another network the app connects anew at once**, also from one Wi-Fi to another. A connection that does not answer
  within 10 seconds is replaced; one through which anything comes, however slowly, is kept.
- What mobile data changes for reading follows the network after a minute on it, so a stop at a station with Wi-Fi
  changes nothing: how much is loaded ahead, and how many relays are read where a limit counts. What it means for pictures
  holds at once. **Chosen here:** the first network after the
  start, the one the app comes back to and what the user sets count at once too.
- When more than half of the relays cannot be reached for five seconds, a line in Home says so. It goes as soon as most
  of them are connected, also when some stay silent.
- Opens at once from what is stored, and looks for changed follows and relay lists in the background.
- **The account's own lists are the newest there are.** Another app may have left a change on one relay alone. So at the
  start, at a pull and when a screen needs them, every relay the account writes to or reads from is asked for its mute
  list, its emoji, its pinned posts, its bookmarks, its lists of people and its relays for messages, searches and
  pictures. The newest version counts, whoever sends it. What comes first shows first and changes when a newer one
  arrives: a silent relay holds nothing up. The look in the background asks all of them for the profile, the follow list
  and the relay list.
- **Chosen here, for the account's own lists:** 20 relays are asked at most. One that answered the same question less
  than 15 seconds ago is not asked again, so a pull right after the start asks only those that said nothing. On mobile
  data those that are connected are asked, and never fewer than the two that any question about a person goes to; for
  the lists of people the first five the account writes to as well, as before a change. A version dated up to a year
  ahead counts: the clock of another device may be wrong. When a relay has an older version than the newest one, the app
  does nothing about it. The first look at an account that was just entered asks the bootstrap relays alone, so that
  nobody waits longer for it; the next one, in the background, asks its own as well.
- **A post can have an end** (NIP-40), such as "live for the next hour". After it the post does not come in, and nothing
  lists, counts, quotes or finds it any more. One that is on the screen when its end passes stays there until the list is
  loaded again, so nothing moves; in an open conversation that is until a pull, and the post the page is of stays. A mute
  reaches it like any other post. It is not reposted, quoted or sent to more relays then, and the app says why.
- Only encrypted relays (`wss://`) are used, since iOS refuses the others. Whoever names only `ws://` relays is read like
  somebody without a relay list. One that was saved here before is left out, and the others stay.
- On mobile data, pictures not stored yet load on a tap. Until then their box shows what the post brings of them,
  blurred, under the Load button. A link shows its card after a tap, too, and one whose page was read before has it
  without a tap in every list opened after that. Through the user's own preview server both load without a tap there
  ("Preview server").
- The preview of a post that is being written ("The composer") asks no relay and reads no linked page. Of its pictures
  those of people, emoji and a quoted post load as in any list, and none of the post's own by itself: an attached one is
  here already, and one whose address stands in the text waits for a tap.
- Tabs: Home, Mentions, Messages, Search, Profile, in the order the user gives them ("Tabs"). They are those of the
  account shown.
- Settings are a sheet over the tabs, not a tab: an iPhone shows five. They open from the menu of the account's picture on
  Home, its last entry, and from the gear at the top right of the account's own profile ("Settings"). The relays' state
  and the people whose posts cannot be read are there under "Advanced".
- **My relays only**, in Settings as "Read from" under "Reading and data": everything is read from the account's
  own read relays, those of its relay list (NIP-65), and no other relay is asked. Read-only accounts have it too. It
  holds for every screen: Home, a profile, a post with its conversation, quoted posts, hashtags, Mentions and whatever
  comes later. What is no reading, or cannot be read there:
  - An account's own relay list has to be found once. While a device knows none, or one that names no relay to read
    from, it asks the bootstrap relays for it, and for nothing else.
  - A search on relays goes to those the search screen names, once the user asks for it, and the words of a timeline
    that searches go to the relays it names ("Timelines"). The setting says both.
  - Messages come from the relays the account named for them.
  - A signer and a wallet are met on theirs, the relays their address names. A connection to a signer that is made here,
    with the code it scans, meets on the first two bootstrap relays that are no index relays.
  - **Writing is not reading**: a post goes to the account's write relays, and a reply, a reaction or a message also to
    where its receiver reads. Nobody would see it otherwise. The account's own lists are looked for before they are
    written, as below.
  - The account's own lists and the sets of emoji it made are asked of the relays it writes to as well: these are its
    own too, and another app leaves a change there.
- With it, people who never publish to those relays are missing. The setting says so before it is saved, with the number
  of followed people of whom nothing from the last 30 days was found there, and "Relay diagnostics" lists them. A post
  that cannot be found says in its place that only the account's own relays were asked.
- Switching it keeps the place in Home and shows what is stored; what came from other relays before stays. A gap or an
  end is judged by the account's own relays alone: what they do not have leaves no marker.
- An account without a relay list cannot turn it on, and the setting says why.

**Chosen here, for "My relays only":**

- Where somebody reads or takes messages is asked of the account's own read relays too. When they do not know it, a
  reply goes to the account's write relays alone, also when its text names another relay, and a message is not sent and
  says why. A zap goes to the address in the profile that this device has or those relays send; without one the sheet
  says that only they were asked.
- Before the account's profile, its follow list or one of its relay lists changes, its newest version is looked for as
  without this setting: on the account's relays and the index relays, and a relay list whose relays are gone also on the
  bootstrap relays. This belongs to writing: what changed goes to the index relays with a newer date, and what another
  app changed would be lost. The same is asked when Messages open and this device does not know where the account takes
  them. The account's list of picture servers is asked of its write relays before a picture is sent.
- Nothing else is asked of a bootstrap or an index relay: other people's lists are asked of the account's read relays
  instead.
- How many of the own read relays are asked: Home asks each of them for everybody, within the relay budget (20, 8 on
  mobile data, or the user's own limit). With more read relays than that, some are left out. A profile's posts, replies,
  a hashtag and Mentions ask up to eight, or three on mobile data. Names, pictures and other people's lists ask up to
  eight, on mobile data too. A single post, quoted or replied to, is asked of three and then of three more; on mobile
  data of two that are connected.
- A marker stands for what one of them still has to send, also when another one had nothing there; one that cannot be
  reached makes no new marker.
- The number counts posts and reposts of the last 30 days. It is looked for when the setting or the diagnostics are open,
  not on mobile data, and is left out when a relay did not answer.
- Pictures, link previews and the check of an address come from web servers, which are no relays: they load as before,
  and so does the user's own preview server.

## Writing

The first thing after the first release. An account opened with an npub stays read-only.

### Signing in

- The entry field also takes an `nsec`; the account it belongs to opens and can write. In Settings, "Private key or
  signer" on the account's page lets a read-only account add its key, and removes it again.
- **Or the key stays in a remote signer** (NIP-46), and the app asks it to sign. The entry field takes the signer's
  `bunker://` address, and "Connect a signer", on the entry screen and on that page of a read-only account, shows a code
  the signer scans, with Copy, and Open when an app on this phone takes such addresses. The account the signer signs for
  is shown before it opens. The same page shows the signer's relays, whether it answers, and Disconnect. Everything the
  account can do with a key it can do with a signer.
- **The signer may be another app on this iPhone.** Its `bunker://` address names the iPhone itself and works like any
  other, also without a network. When it does not answer, the app says what to look at in the signer.
- The key is kept in the device's Keychain, never synchronised, never shown, logged, copied or put into the store. It is
  read only while something is signed.
- **Several accounts** stay on the device, one shown at a time. The account's picture at the top left of Home is a menu
  that lists them, switches between them and adds one. Settings list them too, add one, put them in order and remove
  one.
- A switch opens the other account as a launch does, without a relaunch: Home at its own last place (H1), then the newest
  posts (H2, H3).
- An account that is not shown has no connection, except to finish sending what it wrote and, for some seconds while the
  app is not in front, to look for what it is notified of (see "Notifications").
- Removing an account asks first and names its unsent posts and messages, its drafts, and a wallet or a preview server it
  is connected to. While the end of a payment is not known, it says to look in the wallet first. Its key, those
  connections, its posts, messages, drafts, mutes and settings are deleted from this device, and nothing from the relays.
- A signer that takes its time never blocks reading: "Waiting for your signer" shows where something waits, and the app
  goes on. One that does not answer, refuses, or signs for another account changes nothing, and the app says why.
- One account's key, connection to a signer, relays, messages, drafts, mutes and settings never reach another.

**Chosen here:**

- A whole private key leaves the entry field at once: the screen then says that one was entered, for which account, with a
  button to forget it. While it is typed, or when it is damaged, dots stand for it. It is saved only when the account is
  confirmed, and another entry drops it. When the Keychain refuses it, the account can still be opened read-only.
- Dots also stand for an address with a secret in it, such as most `bunker://` addresses: while it is in the field, while
  its signer is asked, and when that came to nothing. The field of "Connect a signer" never shows what is in it.
- Only "Remove private key" in Settings and removing the account delete the key, each after a question. Without the key
  the account's messages leave this device too, with their drafts and those that were not sent yet, and the question says
  so. The encrypted ones that were received stay, so with the key they can be read again. Disconnecting a signer does the
  same.
- An account is added in a sheet over the one shown, which goes on meanwhile. Cancel drops the lookup and what it stored.
- When no relay answered a look-up, the entry screen says so and has "Try again", with a key or a signer too: it is not
  taken for an account without a name and follows, and cannot be opened. Without a network it says that it waits for one,
  and goes on by itself. An account of this device opens all the same. As long as its follow list is missing and a relay
  was silent, every pull asks again, and so does the app when it comes back or finds a network.
- An account that is on the device already is not looked up again: the entry screen says so and offers to open it. A key
  entered for it is saved first.
- A switch shows Home; the screens that were pushed are not kept. When a second account is tapped during a switch, the
  one tapped last is shown.
- What a tap is still doing when its account is left, such as a follow waiting for the relays, is finished behind the
  next account's screen. Going back to the account waits for it, with a spinner on the picture. A remote signer has 30
  seconds for it, and no more time once the user goes back to the account or removes it; what it did not sign by then is
  told as not done.
- What an account wrote is sent while another one is shown, and after a launch too, a message written right before the
  switch as well.
- In the menu, accounts with the same name also show their keys.
- Removing the account shown opens the next one on the list, or the entry screen when none is left. When the Keychain
  does not let go of its key, the account and what is stored of it stay, and the app says so. Its wallet and its preview
  server go first, so they may have to be connected again then.
- An account has its key here or a signer, not both. A key that is added takes the signer's place; an account whose key is
  here takes no signer.
- The code is valid for one connection and is made anew whenever the screen opens or a signer failed. App and signer meet
  on the first two of the app's bootstrap relays that are no index relays; the screen names them. When the app was
  behind another one and nobody has answered the code, the screen says: "If your signer already agreed, open it again."
  The same code still works then.
- A signer connected in Settings must sign for the account shown. Another one's is refused and nothing changes.
- A signer has two minutes for an answer, five once it wants a page opened. The page opens only after a question that
  names its host, over the app, and only when its address is `https`. "Not now" ends what waited for it.
- When a signer gives no answer to something very long, such as a follow list of more than some 800 people, the app says
  that the length may be why: not every signer and relay takes that.
- Cancel works while the signer is waited for: in the composer the text stays as the draft, in the profile's editor what
  was typed stays in the fields.
- A relay that wants to know who reads or writes there (AUTH) waits for the signer too, and sends and takes nothing
  before. When that takes longer than five seconds, "Waiting for your signer" shows over the lists, after a problem or a
  question that stands there already. Sheets, the settings among them, do not show it.
- The signer is asked for its account once when the account opens, so Settings can say whether it answers. "Ask it
  again" asks once more.
- When the signer wants to be reached on other relays, the app follows, to public `wss` relays only. An address of this
  iPhone that the user entered is used beside them.
- An address of this iPhone (`wss`, `127.0.0.1` or `localhost`, any port) is used for a signer only, when the user typed
  or pasted it, and stays with the account. Relay lists, posts, links, pictures, wallets and a signer that names other
  relays never lead the app there. iOS has to trust the certificate of the signer; the app takes no other. Settings say
  "On this iPhone" in place of the relay's name.
- A signer on this iPhone that is not reached within ten seconds does not run, or its certificate is not trusted. The app
  cannot tell which, so it names both and says to open the signer. It tries again about every two seconds, so a signer
  that was just opened is found soon. When it refuses its address, that was used or is too old, and the app says to
  make a new one. When it refuses a request, the app says that it may have to be connected again.
- A signer on this iPhone is asked once. When the app comes back before the signer's user decided, it sends the same
  question again, for up to five minutes, and not a second one.
- Disconnecting does not tell the signer: the app says to remove Astrenza there too.
- When the last account used cannot be opened at a launch, the first on the list that can is.

### Posting

| # | Behaviour |
| --- | --- |
| W1 | **A button on Home opens the composer**: a sheet right above the keyboard with the text, the account's avatar, and Post. Without a text or a picture there is nothing to post. |
| W2 | **Reply** opens it saying whom it answers, with the answered post above the text once there is room. The people of the conversation are told (`p` tags), but for those the user leaves out ("The composer"), and the reply names its root and its parent (NIP-10). |
| W3 | **The heart reacts at once** and fills; a second tap takes that reaction back, not one with another emoji. Those are given in the post's detail, and with a long press on the heart. |
| W4 | **Repost** asks once ("Repost"), then shows as done; a tap on it again offers to take it back, or to repost once more. |
| W5 | **A post of one's own can be deleted**, after a question. It leaves every list at once. |
| W6 | **What was written shows at once** and is sent in the background, also after a relaunch, until a relay took it. A post no relay took says so, with Try again and Discard. |
| W7 | **Nothing written is lost.** Closing the composer keeps the text and the pictures as the draft of that place (a new post, a reply to that post, or a quote of it). Several new posts can be kept ("Drafts"). |
| W8 | **Quote** is beside Repost. It opens the composer with the quoted post below the text; the post shows it as its quote card. |
| W9 | **Follow and unfollow** on a person's profile. Nobody else is ever lost from the list: it is read from the relays again before every change, and without their answer nothing is changed. |
| W10 | **Swipe a post** to the right to reply, to the left to repost, further to the left to open the conversation, or to do what was chosen in the settings ("Gestures and feedback"). **A long press** on a post opens a menu with every action, its links, Copy text and Copy address. **A long press on a button** opens what belongs to that button, one on a person or a link's card what can be done with it ("Long press"). |

**Chosen here:**

- A post goes to the account's own write relays; a reply, a reaction, a repost and a delete also to two read relays of
  each person they are for, twenty relays in all at most. A reply or a quote for one or two people goes to up to four
  read relays of each, so it arrives while two of them are down. Without a relay list of its own, the account cannot
  write yet: the app says so and leads to "Your relays", where the list is made ("Profile and relays").
- A post counts as sent once one relay took it; the others are tried for three days. It is sent while the app is open;
  what is left goes on at the next launch.
- **What waits goes out in order**, each relay for itself: by the date a post has, and an answer never before the post it
  answers. A reaction, a list or another post does not wait for a thread that is held up. This holds after a lost
  connection and after a relaunch too.
- **A relay that takes no more for the moment gets no more**: only the oldest of what waits is tried, after ten seconds
  and then ever later, and the rest follows once the relay takes one again. Many relays allow about ten posts at once and
  then a few a minute, so a long thread can take minutes there, and half an hour on a strict one.
- A post says that no relay took it once every relay refused it for good, or after three days.
- Deleting a post that no relay can have yet takes it back: nothing is sent.
- The heart and the repost button show the tap at once. When it could not be carried out they go back, and the app says
  why.
- "Repost again" is for a post that is to come up once more. "Undo repost" takes all of them back. The same emoji twice
  on one post is not possible: the second tap takes it back.
- The sheet with all emoji stays open after a tap, for as many as one likes, and marks those given; "Done" closes it.
- A long press on a button offers: on reply, the conversation; on repost, View quotes and View reposts, then Quote and
  Repost; on the heart, View reactions, then the reaction, the sheet with all emoji, which marks those one reacted
  with, and Bookmark; on the zap, View zaps, then the amounts, each of which opens the zap sheet with that amount; on
  share, Copy address, Copy text and Open in browser.
- With another account on the device that can sign, the long presses on reply, repost and the heart have "Reply from …",
  "Repost from …" and "React from …" for each such account, above what the account shown can do. The account shown stays
  the shown one, and its buttons say nothing of it. It only adds: what the other account did is taken back on that
  account. A reply opens the composer of the other account, with its name in the title and its own draft. The post it
  answers is stored for that account too, so that its draft can be posted from there.
- A post of one's own that no relay took says "Not sent" in place of the buttons, and Discard asks first, because the
  text is lost with it.
- "Not sent", the first entry of Settings while there is something, lists everything no relay took, reactions, reposts
  and deletions too, with what the relay said, Try again and Discard. A badge on the account's picture on Home shows how
  many there are, and "Settings" in its menu says so. Discarding a deletion asks too: what it deleted comes back.
  Discarding something a relay may have without having said so sends a deletion request.
- A post deleted with another app is not sent any more to the relays that did not have it yet. A delete goes to every
  relay that may have the post, those it was sent on to included. Those that another account of this device sent it on to
  are not among them: an account knows only what it sent itself.
- The button that opens the composer is a round one over Home, Mentions, a profile, a hashtag's list and the user's
  timelines, always at the same place, which the user chooses ("The compose button"). Messages have one too, for a new
  message. On a read-only account it says what is missing and leads to "Private key or signer".
- A draft is kept when the composer closes, when the app leaves the screen, and at every pause in the writing, so a
  crash loses little. The app never stands still for it: the text goes to the store behind the screen, the last one
  always, and the app asks iOS for the time to finish when it is left. A post that failed leaves the composer open with
  its text and the reason. A private key in the text or in the reason of a warning is left out of the draft.
- Home goes on behind the composer: one that followed the newest post still does, and shows the new post at once.
- The line over the tools names whom a reply answers ("The composer"). Once the composer was pulled to full it also shows
  up to five lines of that post above the text, or its content warning. One that grew to full by itself has no room for
  them. They take none from the writing: beside a picture, a warning or a message over the keyboard there are fewer of
  them, or none. On a phone held sideways one line shows where there is room.
- A quote ends with the quoted post's `nostr:` address on a line of its own, where other apps look for it, and tells its
  author, unless the settings say otherwise ("Writing posts") or the user leaves them out. Without a text it is not
  posted: that is a repost.
- A follow list is changed only when at least half of the account's write relays (the first five are asked, also in
  "My relays only") said what the newest one is; a first list is written only when every write relay and every index
  relay answered that there is none. When it is not changed, the app names the relays that did not answer. All other
  relays the account writes to or reads from are asked at the same time, on mobile data too: a newer list that only one
  of them has is the one that is changed. For their word nobody waits longer than four seconds, and their silence stops
  nothing. Names, other tags and the content that other apps keep in the list stay. It goes to the account's write
  relays and to the index relays. Home shows the new person's posts, or leaves out the old one's, once their relays are
  found: after some seconds, up to a minute.
- Unfollowing asks first. The button on a profile says "Follow" until the account's list is known.
- A swipe that would repost asks, as the button does. One that is too short does nothing, and the sign beside the row
  shows what lifting the finger will do. In lists only, not in a post's detail; on a pushed screen a swipe to the right
  goes back.
- "Repost" in the long press's menu does not ask again: the menu was the question.
- Hashtags and mentions in a text get their tags. A mention tells the person, unless the user leaves them out. A text or a
  warning that holds a private key is refused.
- A text is posted as written, with the addresses of picked people in place of their names ("The composer"), up to
  16,384 bytes (about 5,400 Japanese characters) and 500 links, mentions and hashtags; a longer one is refused and stays
  in the composer.
- A reply tells the answered post's author, the people its text names and, up to 50 people in all, those the answered
  post named. A post its author protected cannot be reposted ("Protected posts").
- The heart sends "+", and is filled by a red heart from another app too. A custom emoji is sent with its picture and the
  set it is from.
- Share offers the post's `nostr:` address, on read-only accounts too. The other buttons of a read-only account say that
  it needs its key or a signer.
- Relays that want to know who is reading or writing (AUTH): the account's own relays are answered without a question,
  a relay Home reads from after asking once, and any other relay never, without a question. The answer is kept, a no as
  well: posts that relay shows only after AUTH are then read from other relays, or their authors are listed in the relay
  diagnostics.
  The question is a banner at the bottom of Home, one relay at a time, and waits as long as it takes.

### The composer

- **It opens low, right above the keyboard**, so that Post, at its top right, is near the thumb: the title, room for three
  lines, and the tools. That is so for a new post, a reply and a quote, whose quoted post makes it higher.
- **It grows with what is written**, up to the whole screen: with another line, pictures, a warning, the other posts of a
  thread. The line being written is always in sight. It does not get lower again while somebody writes.
- **It can be pulled**: up it is full, down from full it is low, and down from low it closes and keeps the draft. What the
  hand chose stays until the composer closes.
- What is behind it stands dimmed and does not move.
- **With more than one account that can sign, the title is a button**: under what is written ("New post", "Post 2 of 3")
  it names the account that posts it. A tap opens a menu of them, and so does one on the picture beside the text. What is
  written stays, with its pictures, and goes out from the account that is named there.
- **A row of tools stands on the keyboard**: pictures, an emoji, a content warning, a mention, a hashtag, how many
  characters there are, a plus for the next post of a thread, and a menu with the rest: a photo from the camera, pictures
  from Files, what was copied and the drafts. A sign goes in where the cursor is, with a space before it where it needs
  one.
- **A content warning covers the post** until its reader wants to see it (NIP-36). Its button opens a line above the text
  for the reason, which may stay empty. A second tap takes the warning away.
- **While a name, a hashtag or an emoji is written, what fits it takes the row's place**: people, the followed ones
  first, the hashtags the account used itself, the last ones first, or after ":" the emoji of that name, the account's own
  first. A tap puts it in. Right after the sign of a name or a hashtag they are the people the account wrote to last and
  the hashtags it used last.
- **All of that comes from this device.** No relay is asked for a word that is being written.
- **The emoji button opens the sheet the reactions have** ("Post detail"). A custom one stands in the text as `:name:` and
  is posted with its picture (NIP-30).
- **A long press on that button puts the same emoji with the same index in the keyboard's place**, to write several in a
  row. Below them stand a space, delete, a new line and a key that brings the keyboard back. The composer does not move
  when one takes the other's place.
- **Selected letters can look otherwise**: bold, italic, handwriting, typewriter and others, for apps that show a post
  without such things. While Latin letters or digits are selected, "Aa" stands in the place of the number of characters.
  It opens a strip with the styles, each shown on the selected word itself, and "Normal" to go back. The strip says that
  screen readers may not read such letters.
- **A picked person stands in the text as "@name"**, and is posted as their address (`nostr:nprofile…`). They are told.
- **A line over the tools says whom the post tells**, once there is somebody: "Tells Ann, Ben and 3 more", with their
  pictures. In a reply they are the person it answers and the people of that conversation. Beside them stand the custom
  emoji, as pictures, and the hashtags. What is there was recognised, and nothing else goes out: a `:name:` that is
  missing there is posted as these letters. A tap on the emoji opens the preview.
- **A tap on the people in that line opens them, each with a tick.** Whoever has none is not told: they get no `p` tag,
  and the post does not go to the relays they read. The one a reply answers can be left out too. The name in the text
  stays a link, and the reply an answer to that post. The page says that the name still stands in the post, for
  everybody to read.
- **"Mention" in a profile's menu** opens the composer with that person.
- **"Preview" in the menu shows the post as a list will show it**, a thread with all its posts: the emoji as pictures, the
  names as links, the pictures, the cover of a warning and the quoted post. It is made from what is on this device:
  nothing is uploaded, published or looked up. Only the pictures of people, emoji and a quoted post in it load, on mobile
  data at a tap. A picture whose address stands in the text always waits for a tap, as its server would hear of a post
  that is not out. "Show" and "Read more" work, its buttons and links do nothing, and "Done" leads back to the text. A
  text that would be refused says so instead.
- **The app changes the text only at a tap**, and that can be undone like something typed. While the keyboard converts
  Japanese, the text is the keyboard's.

**Chosen here:**

- An empty composer begins with the account shown. A draft stays with the account whose composer it was written in, also
  in the list of drafts, and remembers which one posts it. The account shown stays the shown one.
- Pictures go to the server of the account that posts, in its name: one that was uploaded for the account before goes up
  again. The people, hashtags and emoji that are offered are that account's too, and a remote signer asked is its own.
- When the account that was chosen can post no more, as after it was removed, the composer says so and names the one that
  posts instead. Once a post of a thread is out, the rest is its account's, and the button does nothing.
- The room for the line of the people told is always there, below the text: when the line comes, in the middle of a word,
  neither the text nor the composer moves. Only in a full one that is written to its end the text goes up for it.
- That line reads the post as it goes out, at every letter, so a hashtag stands there while it is written, in the small
  letters it is found by. A "@name" that was typed and not picked is not in it: nobody is told.
- It names the first two people and shows three pictures. Where two names have no room it names one, or only says how many
  they are: "Tells 5 people". The emoji and the hashtags have two fifths of it at least and can be drawn along. It is
  one line at the largest text sizes too, and no larger than the tools. On a phone held sideways it stands between the
  tools.
- When nobody is left it says "Tells nobody", so that a tap still leads to the ticks.
- With "Notify the person you quote" switched off, a new quote begins with its author unticked. They are on the page,
  and a tick there or their name picked in the text tells them after all. A draft keeps the ticks it has. The quote
  still names whose post it quotes, so another app may tell them all the same.
- **A reply always says whose post it answers.** Mostly that is the first person it tells. Under a post of one's own, or
  when that person was left out, "Replying to" and the name stand before the people told, who are only their pictures where
  there is no room for more.
- The ticks are kept with the draft and stay when another account is chosen to post. The account that posts is never among
  the people. Whoever was left out stays so when their name is taken out of the text and picked again.
- Each post of a thread has ticks of its own. The next one tells whom the one before it told, and not whom that one left
  out, unless its own text names them.
- Of a conversation with more than 50 people the first 50 are there. Leaving one out calls nobody else in their place.
- Low is as high as what is around the text and three lines of it need. A pull up from anywhere leads to full and a pull
  down to low, however far it goes, and a short one goes back. The composer stays full or low also when it goes on with
  another draft.
- A tap on what is behind it closes it with its draft too. While a post goes out it cannot be closed.
- The handle at the top is the app's own, as the system's does nothing on a sheet over the keyboard (decision 0016): a tap
  on it goes to full and back to low, and VoiceOver reads it as "Height of the composer".
- A pull that begins on the text moves the composer too. A text longer than its room scrolls first, a finger on the
  cursor or on selected words moves those, and one that rested on the text takes the cursor along.
- On a phone held sideways it is always full. So it is where low would be about as high, as at the largest text sizes with
  a quote; it has no handle then.
- A picture opened large takes the whole screen, and the composer is as high as before when it closes.
- A name that is typed without picking somebody stays plain text, and nobody is told.
- A picked person counts for as long as their "@name" is in the text, and not where it goes on into a longer word: "@ali"
  is not in "@alice". Japanese goes on right after a name, as in "@花子さん". When two picked names fit, the longer one
  counts.
- In one draft a name stays the person's it was picked for first, also after it was deleted and typed again. Another
  person of that name gets a piece of their key beside it. Readers never see that: their apps show the name they know.
  A name loses what it begins with where the "@" could not stand before it, such as an accent without a letter.
- The text has one colour while it is written. Colouring names would touch it at every key.
- The number counts characters and says nothing of an end. From about 1,500 bytes before it (500 Japanese characters) it
  says how many are left, and then how many are too many. The limit is in bytes and holds the addresses of people,
  pictures and a quoted post too, so that number is about right and not exact.
- A name in katakana is found by its hiragana, before it is converted. One in kanji is found once it is converted. A name
  with spaces is found by one of its words.
- An emoji is looked for from the first letter after ":" among the account's own and from the second among all others, by
  their English names and the words Unicode gives them. A ":" in a word, a time or an address begins none. Nothing is put
  around an emoji, as one can follow another.
- In the text itself a custom emoji stays `:name:` (decision 0013). The line over the tools has each once, in the order
  of the text. On mobile data one whose picture is not on this device stands there by its name.
- A `:name:` that is typed and not picked is a custom emoji when it is one of the account's own. When two picked ones have
  the same name, the second gets a number: a post has one picture for each name.
- Somebody's picture stands in the text as `:@name:`, by the name they chose, and goes out as `:npub1…:` with the picture
  that person has by then. It tells nobody: right behind the word "nostr" it goes out with a space before it, as the two
  would be that person's address. Delete below the emoji takes it away as a whole. A typed `:npub1…:` gets the picture
  this device knows; of somebody it does not know it stays as typed. Whoever has no picture is not offered: a planet has
  no address. People come from the sheet and not after ":", where no Japanese name can be written.
- The sets the account's list of emoji names are asked for once a day while the app runs, and the list itself each time,
  when the sheet or the emoji in the keyboard's place open or the first ":name" is written ("Post detail" says where).
  The relays learn nothing of the word.
- The emoji in the keyboard's place are as high as the keyboard was last, and those of the account that posts. The ones
  used last are those the account reacted with, as in the sheet. They stay in their order while they are open. They go
  when the writing goes on elsewhere, as in the line for the reason. VoiceOver has them as an action of the button. There
  is no search among them. On a phone held sideways the index and the keys share one row.
- With the Japanese kana keyboard the composer sinks a little when the keys come back for the first time, and stays
  there: the keyboard comes back without its empty row for candidates.
- The styles are letters of their own in Unicode, so every app shows them. There are only those a muted word and the
  search still find, and none for Japanese. Links, picked names, hashtags, custom emoji, addresses and keys in the
  selection stay as they are. The text stays selected, to try another style.
- An address stays also where the app makes no link of it: with Japanese in it, or without `https://`, such as a
  relay's, a NIP-05 or lightning address, an invoice. What only looks like one, as "Node.js" does, stays as well.
- "①" is no style: none makes or changes it. Letters of full width ("ＡＢＣ") are one, whoever typed them, and "Normal"
  makes them narrow.
- People come from the profiles on this device, by name and by NIP-05 address, twenty at most. The account's last 500
  posts say whom it wrote to and which hashtags it used. Their pictures load as in every other list of people.
- In the preview a link has the plain card with its address, and a line says that it is filled in once the post is out. A
  quoted post that is not on this device is only "Quoted post". The posts of a thread stand under each other with the line
  between them, without "Replying to", and each has the time "now".
- There is no preview that is always there under the text: over the keyboard there is no room for it.
- The warning and its reason are kept with the draft. A warning without a reason is not kept when there is neither text
  nor picture. Emptying the text does not take it off a picture.
- "Mention" goes on with the draft of a new post when there is one: the person comes at its end. Closing the composer
  without writing more leaves that draft as it was.
- At the largest text sizes the row stays as low as it is, so that there is room to write. A long press on a tool shows
  it large, but for the emoji.

### Drafts

- **"Keep this and write another"** in the composer's menu leaves the new post as a draft and begins an empty one.
- **"Drafts" lists the others**: new posts, replies and quotes, the one written last first, each with the start of its text,
  whose post it answers or quotes, how many posts and pictures it has, and when it was written. A tap goes on with one.
- **A draft is deleted** in the list with a swipe or "Edit", and the open one with "Delete draft" in the menu, each after a
  question.

**Chosen here:**

- The button on Home opens the new post that was written last at its place, as before. Drafts that were put aside stay in
  the list until they are posted or deleted.
- Going on with another draft keeps the one that was open. The app never asks whether to keep something: it does.
- The composer of a reply from another account has no list of drafts: it is there for that one reply.
- Drafts stay on this device. Other apps and other devices do not see them.
- **When a draft cannot be saved, as on a full device, the composer says so** at the next pause in the writing, and an alert
  says it again after it closed, with the account's name when that one is not shown. The text is there as long as the app
  runs, also while another account is shown. It gets another try with every draft of the account that is saved after it,
  and whenever the app leaves the screen or comes back to it. "Keep this and write another" and a tap on another draft
  leave the composer as it is then.

### Threads

- **A post can go on in another one.** The plus in the row on the keyboard begins the next. The posts before and after the
  one being written stand above and below it in one line each, and a tap goes on with that one. The title says which it
  is ("Post 2 of 3").
- **They go out one after the other, each as an answer to the one before** (NIP-10). Before the first, the app checks all
  of them and uploads all pictures, so what can be refused is refused while nothing is out.
- **When one cannot be sent, the rest stays as the draft**, and the composer says how many are out. Post goes on from
  there, also after a relaunch. Nothing goes out twice.
- **Whoever signs with a remote signer reads beforehand how often it is asked**: once for each post and each picture.

**Chosen here:**

- A thread has 25 posts at most. An empty one is left out.
- Each post has four pictures at most and a content warning of its own; a new one begins with the warning of the one before.
  A picked name or emoji means the same in all of them.
- A reply and a quote can go on as threads too: only the first post answers or quotes.
- The posts are a second apart, so that every app shows them in their order.
- "Remove this post" asks when there is something in it. Its pictures go with it.
- Before a post is handed over, the draft notes what it was signed as. When the app ends at that moment, it finds the post
  in the store at the next opening and takes it out of the draft. A post for which that cannot be saved is not sent.
- When the last post that went out was deleted meanwhile, the rest begins a thread of its own, or answers or quotes the post
  the thread did.
- The plus stands beside the number of characters and not under the avatar, whose tap changes the account. It is always
  there, and can be tapped once the post has something in it. Under the avatar a line leads to the next post.

### How a post went out

- **While a post is sent, a ring around its "…" fills** with the share of the relays that took it, and how many that are
  stands inside. When all did, a check stands there for a moment, then "…" again. When some did not, a thin grey arc
  stays around "…", as long as the share that took it. When none did, the post says "Not sent".
- The ring is the same in every list and in the detail, on one's own posts and on others' that are sent on. It moves
  nothing. A post nothing is known about has none.
- **"Relays" is the first entry of every post's menu**, with the number when it is known ("Relays, 6 of 8"). It opens one
  page with every relay: it has the post, its answer is waited for, it refused it and why, or it did not answer.
- **Try again** sends the post again to the relays that did not take it.
- **Check** asks the relays whether they have the post.
- **Broadcast** sends a post to more relays, whoever wrote it: to those that lack it, or to picked ones, twenty at most.
  It goes on after a relaunch, as one's own posts do.
- A broadcast signs nothing and works on a read-only account: the relays get the post as its author signed it. Posts that
  others protected and messages are not sent on.

**Chosen here:**

- Why a relay did not take something is a sentence in the user's language where the app knows it: no connection, no
  answer, no sign-in. Else it is what the relay said, as it wrote it. The same on this page, under "Not sent" in the
  settings and under a message.
- The page lists the relays the post was sent to, those it came from, and the account's own write relays. Another one is
  added by its address, for this post alone. Above them stands how many are known to have the post, and nothing of the
  others: before a check, most were not asked.
- Picked at first are the write relays nothing is known of, and every relay that answered a check without the post, also
  one that took it before. A tap picks others. One that refused the post, or did not answer, is not picked by itself.
- A post its author deleted is not sent on, nor tried again. The page says so when it was open before the deletion came.
- A relay that answers a check without the post may still have it and not say so, to a reader it does not know. That
  answer stands on the page alone and is not kept. One that has the post counts among those that took it from then on.
- With "My relays only" a check asks only the relays that may be read, and the page says so of the others. A broadcast goes
  to every picked relay: it reads nothing.
- A check waits ten seconds for an answer.
- A relay that did not answer is tried again for three days. The ring does not wait for it once every relay was tried and
  one took the post.
- A relay that takes no more for the moment stands with these words at every post that waits for it, also at one that was
  not sent there yet, and Try again does not ask it sooner. The ring goes on for ten minutes of that.
- Kept on the device for each account: how its posts went out, and what it sent on, the last 500. Reactions, reposts and
  lists are not in it.
- A relay that asks who is writing is answered as for one's own posts: the account's own relays without a question, others
  never. Their refusal stands on the page.

### Protected posts

- **"Protect this post" in the composer's menu** marks a post as one that only its author may hand to a relay (NIP-70). The
  switch says what that means, and a line in the composer says that it is on.
- **It goes to the account's own write relays and to nobody else's**, whoever it answers, names or quotes. They hear of it
  only where they read those relays, which the switch says too. That stays so when it is sent again, after a relaunch, and
  on the page of its relays, which has no field for another one there.
- **A small shield stands before the time** of a protected post, whoever wrote it, also where it is quoted. An opened one
  says "Protected" beside its date.
- **Nobody reposts it**: the button is grey, and a tap on it says why and offers a quote. In the menus the entry is grey,
  with the reason under it.

**Chosen here:**

- The switch is off at each new post and is kept with a draft that has something in it. The next post of a thread begins as
  the one before it.
- No relay is asked where the people in it read, as that would tell whom it is for. Its deletion names nobody either.
- It is no secret: whoever reads those relays can read it, and not every relay and app keeps to the mark.
- A quote is a link and holds nothing of the post, so it stays possible.
- The composer's line says of a new post, too, that whoever it names may not see it, before anybody is named: it would move
  the text if it grew with the first name. With the largest text and pictures it is one line and says only where the post
  goes, and the post that is answered or quoted shows a line less, so that there is room to write.

### Pictures in a post

- The composer's row of tools has a button for pictures, in a new post, a reply and a quote. It opens the system's photo
  picker, which needs no permission; a post takes up to four. They show as thumbnails under the text, each with a button
  to remove it and one to describe it for people who cannot see it.
- **They also come from the camera, from Files and from what was copied**: all three are in the composer's menu.
- **What was copied is pasted with one tap.** While a picture is on the clipboard and the post has neither text nor
  picture, a button "Paste" stands at the end of the empty text, also in the low composer. The menu over the text, the
  keyboard's own suggestion and Command-V do the same. Several pictures come at once, in their order, also those copied
  as files.
- **The app reads what was copied at that tap and never by itself.** Before it, it only asks iOS whether there is
  something, and whether a picture, which iOS answers without a question or a notice.
- **Words go into the text, pictures to the pictures**: a part of a web page brings both. What is neither, such as a
  video, a document or a folder, is left out, and the composer says so.
- **A tap shows a picture large**, as those in a timeline, with nothing over it but its description and the buttons to
  close and to the other pictures of the post. It fades in and out and is loaded from nowhere. Held, it can be moved to
  another place: that is the order in the post.
- **Nothing is uploaded before Post is tapped.** Then the pictures go to a server, their addresses below the text, and
  the post to the relays. The post shows them like any other post with pictures.
- The post says how large each picture is and brings it blurred (a blurhash, NIP-92), so that other people's apps have
  something to show until it has loaded.
- **Nothing private leaves with a picture.** It is drawn again on the device and turned upright: place, camera, date and
  everything else in the file stay behind.
- The server is a Blossom server, and which one is the user's choice: the first on the account's own list (kind 10063),
  which other apps write, or the one named here. Without either the app asks once, says who gets to see what, and
  suggests none. "Upload server" on the account's page in Settings shows it and changes the one named here.
- When a picture or the post does not go out, the composer stays open with everything in it and says why. Post again
  uploads only what is not on the server yet.
- The pictures of a draft stay on this device, out of its backups, until the draft is posted or deleted, or the
  account is removed. Emptying the text does not take them away.

**Chosen here:**

- Pictures from the camera, from Files and pasted ones are drawn again as all others are. A photo is not put into the
  Photos app, and a file stays where it is.
- The camera takes photos, no videos. It is asked for at the first tap; once refused, the app says where to allow it.
- "Remind me to describe pictures" in Settings, under "Writing posts", off at first: Post then asks when a picture has no
  description, and leads to it or posts all the same.
- "Name Astrenza in my posts", in the same place and off at first: posts, replies and quotes then have a `client` tag with
  the app's name, for everybody to see. Reactions, reposts, lists and messages never have one.
- The longest side is 2,048 pixels at most and a file 5 MB. It is a JPEG, or a PNG when one can see through it. A moving
  picture (GIF) loses its movement: its first picture is posted, and "Still" stands on it in the composer, or a sign for
  it where the picture is narrow. Colours are those of sRGB.
- "Paste" stands in the menu for whatever was copied and is grey when there is nothing. Words can be pasted beside four
  pictures too. The button at the empty text is for pictures alone, and is looked at again when the app comes back to the
  screen.
- The address that comes with a picture copied in a browser stays out of the text, and so does the name of a file. Of the
  pictures in a part of a web page those smaller than 100 pixels on a side stay out: they are emoji and icons.
- A picture that is let go over the text is taken as a pasted one is.
- Pictures without a text can be posted, also as a quote. The same picture twice is one.
- A picture that cannot be read, or has more than 67 million pixels, is left out, and the app says so. The others stay.
- The blurred picture is four parts by three, made on the device. Where one can see through a picture, it is white
  there. A picture in a draft from before the app made them is posted without one.
- A line under the text says where Post sends the pictures. When no server is known, Post opens the question; the post
  goes out with the next tap on Post. When the server is another one than the line said, Post stops, says the new one
  and sends the pictures there with the next tap.
- The account's own list always counts before the server named here, from the moment the app knows it. The app reads it
  at launch, at a pull and when a picture is added, and does not change it. Addresses on it that are not `https` or not
  public are passed over.
- The app asks for a server only when at least one of the relays the account writes to answered and had no list; the
  first five are asked. When none answered, the composer says so and stays open: the list may name another server than
  the user would. In Settings a server can be named all the same.
- Before the first upload the app checks what else would refuse the post: no relay to post to, an answered or quoted
  post that is not on the device any more, a text that is too long or holds a private key.
- A picture that is on another server than the one that counts now is uploaded again. One that was uploaded for a draft
  long ago is not: when the server dropped it meanwhile, the post shows no picture.
- At the largest text sizes the post that is answered or quoted and the account's avatar are drawn smaller beside
  pictures, the avatar also on a phone held sideways. At every size that post makes room for the reason when a post with
  pictures did not go out.
- The key signs a permission for each upload: this file, this server, five minutes. It goes to that server only. A
  remote signer is asked for each of them and then for the post: up to five questions for a post with four pictures.
  The composer says the number beforehand. When it took more than half of the five minutes, it is asked for that
  permission once more.
- A server gets 120 seconds for a picture. Cancel stops an upload, also while the signer is asked to allow it, and leaves
  the composer open; nothing is posted then. An upload does not go on in the background: when the app leaves the screen
  for long, it fails and Post tries again.
- An answer that names another file, another kind of address than `https` on a public host, or more than an address is
  not used, and nothing is posted.
- A description has up to 1,500 characters. One that holds a private key is refused like the text, before anything is
  uploaded, and is kept without the key.
- A picture that is still being prepared when the composer closes is not kept. More than four are not taken, and the app
  says so.
- Deleting a post leaves its pictures on the server, and so does removing one from a draft that was uploaded already.
  The app cannot delete them there.

### Profile and relays

- **Edit profile**, a button on the account's own profile, opens a sheet with the name, a text about the account, the
  addresses of the picture and the header image, the website, the NIP-05 address and the lightning address. Save
  publishes them.
- **Your relays**, on the account's page in Settings, lists the account's own relays (NIP-65), each for reading, for
  writing or for both. A relay is added by its address or removed, and Save publishes the whole as one change. An
  account without a list makes its first one here, and can write from then on.
- **Suggestions** stand below the list, at most three, each with its reason in numbers and one button that changes the
  list above: a relay that did not answer on the last seven days it was tried, one that refused the last posts, a second
  relay where there is one alone, the four to keep of more than four, and with "My relays only" a relay that people one
  follows write to and that is not read. Save alone publishes. "Not now" puts one away for 90 days.
- Nothing that other apps keep in the profile or in the relay list is lost, and nothing they changed meanwhile: only what
  the user changed is written, on top of the newest one. Only a lightning address in the older form (`lud06`), which
  takes zaps where there is no other, goes when the address changes; without another one it is what the field shows.
- A save that fails changes nothing. The screen stays open with everything typed, and says why.

**Chosen here:**

- Both are changed under the rule of the follow list: the newest one is asked from the relays before every save, and
  without their answer nothing is changed. An account without a known relay to write to is looked for on every bootstrap
  relay; its first relay list is saved only when each of them answered that there is none. The app names those that did
  not.
- A relay list whose write relays are gone can still be replaced. When too few of them answer, the bootstrap relays are
  asked too, and the newest list found counts once every index relay answered, or half of the bootstrap and index
  relays. For the profile and the follow list only the write relays count: when they are gone, the app leads to "Your
  relays".
- A profile goes where the follow list goes. A relay list goes to the write relays of the list before it and of the new
  one, and to the index relays.
- A relay the new list adds for writing gets the account's profile and follow list as they are, or others would find no
  name there. Both are asked for before the save, from the relays that are left; without an answer the ones on this
  device go there. One that no relay took before goes there too, and is tried for another three days.
- What another app wrote behind the use of a relay goes with that use when it is changed.
- The suggestions come from what the app noticed while it did other things: no relay is asked for them, and none is
  connected to. "Did not answer" counts the days on which it was tried in vain while other relays opened, from seven on,
  and says so: days on which the app was not open count for nothing. "Refused" counts the newest posts of the account's
  own in a row, from three on, with the relay's words. Reactions are not counted: some relays take none on principle.
- A relay is suggested only when it takes anybody for nothing, as far as this device knows: its own page says so now, or
  it is one of the bootstrap relays. One that names a price, asks who one is, bounds who writes, refused a post or did
  not answer is not. Of those that are left it is the one most of the followed people write to, and how many is said.
- Of more than four relays for writing or for reading the first four stay, but for those that do not answer or refuse:
  other apps read the list from the top. With "My relays only" there are never too many to read from, since whom only
  the fifth brings is read nowhere else.
- The only relay to write to or to read from is not suggested to go: a list without one cannot be saved. The second one
  is suggested first, and then the first may go.
- Two reasons are not given, because they would be wrong. "This relay brings little new": new is what came first, so a
  slow relay looks useless. "Many of the people you follow write there": they are read there anyway, and it matters only
  with "My relays only", from three people on.
- A suggestion put away is remembered on this device for the account, by its kind and the relay it is against, not by the
  relay it offers: the next best one would come the day after.
- Home and Mentions move to the new relays by themselves: after some seconds, up to a minute. A post that no relay took
  yet is sent to them too, by the next launch if the app was closed before.
- A profile that is not readable as a whole is not changed: what is in it could not be kept.
- A profile that has a display name shows it as a field of its own, above the name, since the app shows it first.
- Addresses in the profile are `https` ones of public hosts. A name has up to 100 characters, the text about the account
  4,000, an address 1,000. The NIP-05 address needs its "@". Only fields the user changed are checked.
- Relays that are added are `wss` addresses of public hosts, up to 20 in the list; an index relay is refused, since no
  post can be sent there. A list needs at least one relay to write to and one to read from. When two apps change the same
  relay, what was chosen here counts.
- A private key in any of these fields is refused, and never shown again in the reason. So is a damaged one: `nsec1` and
  20 more characters of a key in the name or the text, any word that begins with `nsec1` in an address.
- An address that was typed and not added yet is added by Save.
- Changed relays that are not saved yet stay when their page or the settings are closed, and are there when they are
  opened again: "Your relays" says "Not saved" meanwhile. Leaving the account or closing the app loses them.
- A read-only account sees its relays and cannot change them; "Edit profile" says that a key or a signer is missing.

## Timelines

- Home's title is a menu of Home and the user's own timelines, the shown one ticked. Choosing one shows it in the Home tab
  in place of Home. The app opens again on the one that was shown.
- "Edit timelines" adds, names, orders and deletes them, and changes what they show. A timeline has one source:
  - **Home**;
  - **hashtags**, one or several: everybody's posts with at least one of them on the account's own read relays, as a
    hashtag's list has them, and what looks like spam is one line as there ("Search and hashtags"). Also "Add to
    timelines" in the menu of that list;
  - **someone else's Home**: the posts and reposts of the people that person follows, from the relays those write to.
    Also "Add their Home to timelines" in the menu of a profile;
  - **a list of people**: the posts and reposts of those on it, from the relays they write to. One of the account's own
    lists ("Lists"), or anybody's by its address (`naddr`);
  - **relays or a filter**: everybody's posts on up to 8 relays named, or what fits a filter, or both. The form has
    fields for words to search for, people, hashtags, posts that name the account, and reposts. "Show as text" shows the
    same filter in the JSON of NIP-01, to edit, copy or paste. A filter that asks for more than the fields can show
    stays a text.
- **A search can be a timeline.** The words go to the relay as they were typed, together with the rest of the filter
  (NIP-50): what they mean is for the relay to say, and the conditions below still hold on the device. They go to the
  relays the timeline names and to no other, also when it names people. When it names none, they go to those the Search
  tab asks ("Search and hashtags"): the form names them before it is saved, or says that one is needed. "Keep as a
  timeline" in the Search tab opens the form with the words and the relays filled in.
- A relay that does not do what such a timeline needs is named over it with the reason: it does not say that it can
  search, it lists what fits best and not what is newest, or it refused the search, with its words. So is one that sends
  no new posts by itself, whose new ones come with a pull.
- It can have conditions, and shows the posts for which **all of them** hold. So "someone's Home, media only", "#nostr in
  Japanese" and "Home without these words" are one timeline each:
  - **Shows**: everything, **media** (posts with a picture or a video), **links** (posts with a web link that is neither)
    or **reposts** only;
  - **Contains**: the text has all the words typed, as the search on this device finds them;
  - **Does not contain**: the text has none of the words typed, found as muted words are ("Mutes");
  - **Language**: the post is in one of the languages chosen. A post whose language is not clear is shown.
- A repost counts as what it reposts for all of them.
- The conditions of a timeline can be changed at any time, in the form that added it, and so can its hashtags, or its
  relays and its filter. The place stays: at the same post, or at the next older one that still fits, up to a day below
  it. When there is none, it is at the nearest newer one that fits. The place itself is kept until the user touches a list
  with posts: after conditions that nothing met, those of before show the timeline where it was.
- The text where a timeline shows no post, and its last row, say what it is narrowed to.
- **Home and every timeline can be narrowed for a moment.** The menu in the title has "Everything", which is ticked,
  "Only pictures and videos", "Only links" and "Only reposts". One of them opens a list of these posts over the
  timeline, at the post being read or at the next older one that fits. "Everything" in the same menu, or going back,
  closes it, and the timeline stands behind it as it was left, at the same post. Nothing of it is kept. "Search these
  posts" in that menu looks for words in what the timeline shows ("Search and hashtags").
- A timeline behaves like Home (H1 to H9): each comes back to its own place, follows at its own top, and has its own pill
  and gap markers. The pill counts only what the timeline shows.
- Posts of its own load while the timeline is shown, beside Home, which stays up to date. They never get into Home. When
  the person follows others, their Home takes that over as Home does: once it leaves the screen, or at a pull.
- Each account has its own timelines. They and their places stay on this device. A deleted timeline's place goes with it,
  and a removed account's timelines and places go with the account.

**Chosen here:**

- A new timeline is named after what it shows until the user names it ("#nostr · Media · Japanese"), and there can be
  several alike. Adding one does not show it. One added from a profile or a hashtag's list has no conditions and is added
  from there once; the app says where it is and offers to show it. Deleting asks nothing, since no post goes with it;
  when the shown one is deleted, Home shows.
- A timeline that was never opened starts at its newest post and follows, as an account's first launch does.
- What a timeline is narrowed to for a moment comes on top of its own conditions. One that shows only media, links or
  reposts already has no such entries, and a hashtag or a filter without reposts has no "Only reposts". Another entry
  chosen in the narrowed list takes its place, at the post being read there. It asks the relays for no more than the
  timeline does, except for older posts at its end. When another timeline is shown, it is gone.
- Only the shown timeline is kept up to date. Another one takes in what came meanwhile when it is chosen, above the place
  where it was left. One with posts of its own then asks the relays for them; its streams end when it is left.
- Older posts are read from the device until a screenful fits or nothing is left there, then the relays are asked as for
  Home. After five pages from them without a post to show, the last row waits for a tap, which asks for up to five more.
- Where Home has several gaps between two posts the timeline shows, it has one marker for them all, and a tap fills from
  the side being read as in Home. What is fetched is Home's, so a tap can bring nothing that fits.
- A repost of a post the device does not have is left out of a timeline with conditions, and out of the pill's count,
  until that post was looked up. It then goes in like any late post. A timeline that asks only for reposts shows it at
  once.
- One kind of source cannot become another, nor somebody's Home or a list that of others, since the place would mean
  nothing there; another timeline is added instead. One of Home needs a condition: without any it would be Home. A
  hashtag has no "reposts", which carry no hashtag.
- The words of a condition have up to 256 characters. A longer text is not cut: the form says that it is too long and
  does not save it.
- A text that is or could be a private key leaves the field and is not kept, 64 hexadecimal digits in a row included. In
  the name of a timeline too, which stays as it was.
- A language is told on the device, from the first 1,000 characters without links, mentions, hashtags and emoji. Kana say
  Japanese, Hangul Korean, and so on for the scripts that hardly any other language is written in; Apple's recogniser
  says the rest. A post in two of them, such as Japanese and an English sentence, is in both languages.
- A few letters of such a script among many others do not speak for the whole post: fewer than one for five Chinese
  characters, or for ten letters of other scripts. The recogniser then judges the rest, and the post is in both
  languages: a Chinese one with a "の" in Chinese and Japanese, an English one with "ノ彡" in English and Japanese.
- Not clear is a text with fewer than 10 letters, or 6 when it is Chinese characters alone (Japanese has such words too),
  and one the recogniser is less than 90 % sure of. A letter that stands alone in its script, as in a face made of
  characters, says nothing.
- The languages to choose from are the device's own first, then English, Japanese, Chinese, Korean, Spanish, Portuguese,
  French, German, Italian, Russian, Arabic and Thai. Simplified and traditional Chinese are one. Persian is not offered,
  since the recogniser takes it for Arabic or Urdu.
- Timelines of the version before, each one sort or one source, go on under their name and at their place.
- A timeline with posts of its own opens for the first time with the last six hours. What the device already has of its
  people from before, for Home or a profile, shows as the older posts load, so nothing stands where the others' posts are
  missing. When it opens again with more people or other relays than last time, a gap marker stands right above the post
  being read for what is missing from there up, once a relay that has it is reached; when the reader is further up by
  then, right above the screen. What only relays that cannot be reached have gets no marker, as in Home.
- Someone's Home has their own posts too, as Home has the account's. It is asked for by an npub or a NIP-05
  address, and named after the person. This account's own Home cannot be added.
- It reads as many relays as it takes for its people to be read from two, within the 60 it shares with Home, over the
  same connection where both read one. With a limit, and in Low Data Mode and Low Power Mode, that is 10 at most, 4 on
  mobile data, beside Home's own. Relay diagnostics say how many of the people those reach. A relay that allows too
  few requests beside Home's is left to Home, and whom no other relay reaches counts as not reached.
- With "My relays only", someone's Home is read as the account's own is: everybody on each of the account's read relays,
  10 of them at most, 4 on mobile data. The person's follow list is asked for there too, and nowhere else.
- Of somebody who follows more than 1,000 people the last 1,000 of their list are read, the newest follows. "Edit
  timelines" says so. Their list is asked for when the timeline opens and at a pull, but not again within 15 minutes.
- When no relay has that list, only the person's own posts show, and the last row says that it was not found yet. It is
  asked for again when the app or the network comes back, and the others' posts then go in at once.
- For a followed person without a relay list the domain of their NIP-05 address is not asked, as it is for the people
  the account follows itself.
- A hashtag reads the first 8 of the account's read relays, 3 on mobile data. Anybody may have written anywhere, so what
  each of them still has to send is a gap, also when the others have nothing there, and so is what one missed while it
  was away, once it is back. One that cannot be reached, or answers nothing, makes no new marker. A marker that leaves
  because relays went away counts relays, not people. A rare hashtag is read a day at a time, so its last row soon waits
  for a tap as described above. An author's deletion of a post cannot be asked for by its hashtag. Relay diagnostics say
  how many of the account's read relays it is read from now, and name the others with the reason.
- The timeline of somebody or of a hashtag that is muted has the muted posts as single lines, as their own list does. So
  has one whose filter names them.
- A timeline of a list is read as someone's Home is, with the same numbers, and the last 1,000 people of a longer list.
  The list is asked for on the bootstrap relays, on those its address names (three at most), and on the first 5 its owner
  writes to. With "My relays only" it is asked for on the account's read relays, one of the account's own also on those it
  writes to, and nowhere else. Its owner is not on it unless it names them. The last row says when no relay has the list,
  and when it names nobody.
- A list can have a private part, which only its owner's apps can read. The app does not read it, not even in a list of
  the account's own: the form, the list's page and the timeline's last row say that these people are not shown.
- A timeline of relays shows what those relays sent, also what another one had sent first. It asks no other relay, and it
  is read, and says what is missing, as one of a hashtag. Relays without a filter show everybody's posts there, and what
  looks like spam is one line. So does a filter that names no people.
- Without a relay named, a filter is asked of the account's own read relays, also when it names people: they are not
  looked for on the relays they write to. A list is for that.
- With "My relays only" a named relay is read only when it is one of the account's own read relays. The form says so,
  and Relay diagnostics name the ones left out. Those of a search are read all the same: the user sends words there. A
  relay that wants to know who reads is left out too, unless it is one of the account's own or was allowed before: the
  user is not asked for such a timeline alone. Index relays hold no posts and are refused.
- A filter can name up to 500 people and tags together. Kinds other than posts (1) and reposts (6) are left out of it,
  and so are times and a limit, since the timeline pages by itself; the form says each. A filter for certain posts
  (`ids`) or for other kinds alone is refused with the reason. Curly quotation marks become straight where the JSON needs
  them and in the words of a search; within any other value they stay as they are.
- A search is kept with the relays it goes to when it is saved: a search list that changes later does not change it. One
  kept from the Search tab has no reposts, as the results there. Quotation marks the keyboard made curly go out
  straight. Words too long for a relay are not cut; the relay's refusal is shown.
- Whether a relay lists the newest first is judged by what it sends. One post out of place is let pass, and those of the
  same second stand in any order. Otherwise what it found shows, and it is not asked for older posts. The next pull, or
  coming back to the app, asks it again, and so one that refused.
- A relay whose information (NIP-11) does not name searches gets no words, nor does one before that is known. One whose
  information cannot be read gets them, but not while there is no network. When it can be read later and names no
  searches, the relay gets no more words, and what it sent for them is not taken for found any more.
- A relay may close a search once it has answered, and the connection with it. It is asked again after a minute, then
  after twice as long each time, up to an hour, and at a pull. It makes no gap marker by that.
- Whether a post fits a search the device cannot tell. So it notes which posts a relay found for which words, with the
  rest of the filter, and shows those. The notes go when no timeline has that search any more, and with the posts
  themselves ("Storage"). What the Search tab found is not in the timeline until a relay finds it for the timeline too.
- A search opens for the first time with the last day. At its end it goes back a day, then four times as far each time,
  up to a year at once: a word can be rare.
- What is said over a search about its relays can be put away. It is back when there is something else to say, or when
  the app starts again. Relay diagnostics keep it. What is said of a relay stays while it is asked again, until it
  answers.
- In a filter's text 64 hexadecimal digits are a person and stay. Anywhere else they could be a private key, and leave
  the field as above.
- A timeline this version does not know, made by a later one, is kept and not shown. So is one with a condition, or
  anything else, it does not know: it could show what it is meant to leave out.

## Lists

- A list of people is public (NIP-51: follow sets, kind 30000, and starter packs, kind 39089). The account's own ones can
  be read by its other apps, and theirs here.
- "Add to a list" in the menu of a profile shows the account's lists, ticked where the person is on them. A tap puts them
  on a list or takes them off. A new list can be made there, with that person on it.
- "Your lists", at the end of "Edit timelines" and of "Timelines" in Settings, has all of them: how many people each
  names, and on its page its name, the people, "Add to timelines", and "Delete list". People are taken off there too,
  and can be put back for some seconds ("Letters, colours and sheets").
- **A change never overwrites what another app wrote.** A list is replaced as a whole, so it is changed as the follow list
  is ("Writing"): only on its newest version, asked for from the account's relays at that moment, and not at all when
  fewer than half of the first five it writes to answer. Everything the app does not know in a list stays, its private
  part included.
- The timeline of a list takes a change over at once, or opens with it. That of a deleted list goes with it, which the
  question says.

**Chosen here:**

- A new list is a follow set. Its address is a random text nobody sees, so two lists can have the same name.
- The people put on a list are not told: the relays they read from are not sent it. Everybody can see it all the same, and
  the screens say so.
- Whoever is new on a list is read where this device knows that they write, else on the bootstrap relays, until it was
  looked up.
- The lists are asked for when a screen that shows them opens, from every relay of the account ("Relays and data"). What
  one of them has shows while another one is waited for. When not every relay answered, the screen says that a list may
  be missing; so it does on mobile data when one was not asked. The index relays are not asked then, and are sent no
  list.
- A list is deleted by a request to the relays (NIP-09), by its address. One that a relay goes on sending stays away here.
  One deleted with another app shows until this device has that request too.
- A list named "mute" of kind 30000, in which old apps kept muted people, is not offered.
- A read-only account sees its lists and can make timelines of them, and changes none.

## Custom emoji

- "Custom emoji", on the account's page in Settings, has what every app offers the account when it reacts and writes: its
  public emoji list (NIP-51, kind 10030).
  - **The sets**, in the order of the list: the name, who made it, how many emoji it has and the first of them. A tap
    opens the set, with all its emoji and their names.
  - **"Single emoji"**, those the list names by themselves. Two of one name with different pictures are two.
  - Above them how many there are and from which day the list is ("2 sets, 40 emoji, list of 12/30/2026"), which tells
    whether this phone has the version another app wrote, and how many sets were not found.
- **A set that was not found stands there too**, with the relays that were asked for it, and can be left like any other.
  So does one that its maker deleted.
- A set is left with a swipe or with "Edit", which drags the sets into another order as well, or with "Remove set" on its
  page. Single emoji are removed the same way.
- **A set is added by its address** (`naddr1…`), which opens it first: its emoji, who made it, and "Add set". From a
  reaction it opens over the post ("Post detail").
- **A change never overwrites what another app wrote.** It is made as with "Lists": only on the newest version, asked for
  at that moment, and not at all when too few relays answer. Then what was changed stands there as before, and the page
  says why. Tags the app does not know and the private part stay as they are, each in its place.
- A set or an emoji the sheet does not offer says so: beyond 200 sets, or 10,000 emoji together ("Post detail").

**Chosen here:**

- Each change counts at once, without a Save, as with the lists of people. What is changed while "Edit" is on is one
  change, made when it is turned off or the page is left; what is changed while another change is on its way goes with the
  next one.
- A new set comes last. The relay named with it in the list is one its maker writes to, never the one where it happened
  to be found: everybody can read the list, and would learn from it what the phone asks.
- A set of an address is looked for where its maker writes, then on the account's own read relays, and then on up to
  three relays that the address names, unless "Ask relays named in posts" is off or only the account's own relays are
  read. One that was not found is looked for again each time its page opens. "Add set" comes once the set is there.
- The sets of several people are asked for together, and the app does not know then which relay was asked for which of
  them. So the list names the account's own relays and says "the relays of its maker"; the set's page, which asks for that
  one alone, names them all.
- The menus of posts and profiles have no entry for emoji. Somebody who reacted is told nothing when their set is added.
- A read-only account sees all of it and changes nothing.
- Emoji another app put into the private part of the list are not shown, and a line says so.

## Mutes

- People, words, hashtags and regular expressions can be muted, each for 6 hours, 1 day, 1 week, 1 month or for good.
  What is muted here stays on this device and is never published. A read-only account can mute too.
- A mute can be paused and go on again, without being removed: from the same menu, and in Settings.
- **Times and pauses are this device's alone.** The list other apps share has neither: a mute of that list can be paused
  here, and then counts on this device no more, while the list says what it said.
- The account's mute list from other apps (NIP-51: people, words, hashtags and conversations, its public and its private
  part) is read and applied as well, and never changed.
- A person is muted from the menu of a post, on their picture ("Long press") or on their profile, the rest in Settings
  under "Mutes and spam", which lists everything that is muted and removes what was muted here. "Undo" brings a mute back
  for some seconds after it was lifted ("Letters, colours and sheets").
- What is muted leaves every list. Nothing on screen moves for it (H9): a new mute dims the posts shown, and they leave at
  the next pull or launch. Posts of a mute that ended, was paused or was removed come back then. A mute ends at its second
  while the app is open, at the next look at the app otherwise, and for the notifications at the next look for news, or
  at its second for what a push server sends.
- **"Hide post"** in a post's menu takes this one post out of every list of the account, on this device alone. Nothing is
  written, nobody is told, and what others answer to it stays. The row it was tapped on goes at once, and the next post
  takes its top. In a conversation the post is one line there, so its answers keep their place. "Mutes and spam" lists
  what was hidden, the last one first, with "Show again".

**Chosen here:**

- The menu entry opens the times at once, no question follows. A month is 30 days. The time of a paused mute runs on.
- Of a post's text the first 16,384 characters are searched.
- A word is found without regard to case and width. Where it begins or ends with a letter or digit of a script written
  with spaces, it must begin or end a word there: "art" is not found in "start", but "AI" is in "生成AIは". Japanese,
  Chinese, Korean and Thai words are found anywhere.
- A hashtag is found in a post's tags and as "#tag" in its text, without regard to case, and not as the start of a longer
  one.
- A regular expression searches the text as it was written, without regard to case. One that is not valid or would mute
  every post is refused. One that takes too long on a post does not mute that post; after three such posts it mutes
  nothing more in that load.
- A private key pasted as a word or a pattern is taken out of the field and is not kept.
- A muted conversation, which only other apps' lists have so far, covers the post and the replies to it. Those lists
  name an article by the id of one version: the next one shows again.
- A hidden post is muted for good and alone: its reposts go with it, a quote card of it says "Muted", and in a list where
  it stands a second time it dims there until the next pull. Its menu says "Show again" wherever it still shows, as in a
  conversation. Among the posts of somebody muted, on their own profile, it is one line like the others. An article is
  hidden by its address, so it stays hidden when its author changes it.
- A repost of something muted is left out, the account's own too. The account's own posts are never muted, and nobody can
  mute themselves.
- A quote card of a muted post says "Muted". In a conversation and on a muted person's own profile a muted post is one
  line, which a tap opens. A post opened by name always shows.
- The list from other apps is read at launch and at a pull. Its private part needs the account's key: without it, and on
  a locked device until it is unlocked, only the public part counts, and that page says so. A remote signer is asked to
  decrypt it, one question at a time; until it has, the same holds. After a no, or no answer, it is asked again at the
  next launch or pull; when it could not be reached, also when the app comes to the front. What it decrypted is kept on
  this device, encrypted as messages are, so it is asked once for each version of the list.
- Somebody that list mutes cannot be unmuted here. The app says so and offers the pause.
- Posts muted for anything but their author still count in the unread pill until they are loaded.
- A gap marker counts muted people like everybody else, so a tap on one can bring nothing to see.

## Mentions

- A tab lists what others wrote to the account or did with its posts, newest first: replies, mentions, quotes, reposts,
  reactions and zaps (see "Zaps"). It is an ordinary list (see "Every other list").
- Replies, mentions and quotes are full posts with their buttons.
- **Reactions to one post that stand next to each other are one row**, whatever their emoji, and so are reposts of one
  post. Anything between them ends the row, and the next reaction to that post begins another. A zap always has a row of
  its own.
- Such a row says it in a sentence: "**Minato** and 2 others reacted 🎉🪐", "… liked" when all of them sent a plain like,
  "… reposted". It names the last to do it and has each emoji once, the last used first. Somebody alone is one line: the
  sign (a heart, or the arrows of a repost), their avatar, the sentence and the time. Several have two: the sign, the
  avatars, the last first, as many as fit, and how many more there are, then the sentence. Below stands the post, as the
  card a quoted one has everywhere.
- A tap on an avatar opens that person. One on the sentence opens the person, or the list of everybody who did it, and so
  does one on the number of the others. The card does what a quoted post does, and an empty place opens the post.
- **"All" and "@"** in the place of the title switch between everything and only what others wrote: replies, mentions and
  quotes. What the list leaves out does not stand between two others of a row either.
- **How the reactions to one post and its reposts stand together** is chosen in the menu beside it: "Each on its own",
  "Next to each other" as above, which it begins with, or "By post", where all of them are in one row whatever stands
  between them: "**Minato** and 2 others liked and reposted".
- Both are kept for each account. **A change moves nothing and loses nothing**: the entry being read stays where it is,
  what is newer stands above it, and what the list left out is as new as it was.
- A badge on the tab says how many came since the tab last showed its newest entry. It counts what the list shows: with
  "@" no reaction.
- The account's own posts, and people, words and conversations that are muted, are neither listed nor counted.

**Chosen here:**

- A reaction or a repost counts only when it is about a post of the account, not when it is about another post of the
  conversation. A dislike ("-") is left out.
- A row stands where the newest of it stands. **A row that shows is never split or merged**, whatever comes in: what
  comes late between two of its people goes right below it, and what comes late next to it joins it. A list made anew
  goes by the order alone. Neither days nor numbers end a row.
- After a change the first entry on the screen that both lists have stays in its place. When there is none, the next older
  one takes the place of the first. The relays are asked for all of it whatever was chosen, so a change shows at once.
  The notifications of iOS have a choice of their own (see "Notifications").
- By post a row stands where its newest stood when the list was made. Who reacts later joins it as long as no other entry
  stands above it, and begins a row of their own at the top else: a row that was read does not jump up. All of a post is
  in one row again once the tab opens at its newest entry.
- Somebody with two emoji counts once and stands at the newer. The badge counts what came, not the rows. Whoever is in a
  row was seen once its top shows, where the people stand: the foot of its card alone is not enough.
- Whoever took a reaction back, or is muted, is neither in the row nor in its number, and what they did does not stand
  between others. When nobody is left the row goes. Whoever is muted while the list shows leaves the row at once; a row
  with nobody else dims, and goes at the next pull.
- Whoever joins a row on the screen, or goes from it, shows there at once, and nothing moves: the row keeps the one line or
  the two that it has. So two can stand on the one line for a while: "**Minato** and 1 other liked". The row takes its
  other form once it is off the screen, at a pull, or when the tab is opened again.
- When the line is too short for the sentence, the name goes first: its end is cut with "…", down to a quarter of the line.
  Then emoji go, down to one, then the name down to its first few letters. Only when that is not enough are the words
  after it cut, which in Japanese end with the verb. At the accessibility text sizes the sentence has two lines of its
  own, and there the name goes down to four letters before an emoji does. VoiceOver says the whole name.
- On mobile data avatars and emoji wait for a tap, one for all of the row.
- The row of a reaction, a repost or a zap has no swipes, and a menu with nothing but the way to what its people wrote
  then ("Posts around a moment"): nobody answers a reaction. The page of its post, a tap on the card away, has the
  post's menu.
- Only the account's own read relays are asked, where others send what is meant for it: up to 8, or 3 on mobile data.
  They are asked at launch, when the app comes back or the tab opens, on a pull, and every minute while the tab is on
  screen. For an account that is not shown only a look for notifications asks (see "Notifications").
- What each relay was asked for is kept, so one that was down, slow or left out on mobile data is asked later for what it
  was not asked for, however long that took. Unless the user pulls, the first relay may take as long as it sends: page
  after page is no silence. Once it is through, the others hold the end of the list back for three seconds at most.
- Something can reach a relay long after its date, so a launch and a pull also ask again for the last three days asked
  for, the others for ten minutes. It takes its place in the list, and the badge does not count it.
- The badge says "99+" past 99, and starts at nothing for an account that is new on the device.
- When no relay answers, the list goes on with what the device holds and its last row says so.
- The tab opens at the newest entry when it was left there, and else where it was left. Coming back from a post opened in
  it moves nothing.
- A relay that somebody names in what they write to the account is not asked for the post they quote.
- A reaction, a repost or a reply that was taken back can stay: the relays are not asked for deletions.
- A quote that does not name the account (without a `p` tag) is not found.

## Direct messages

- A tab lists the conversations, newest first: the person's picture and name, the last message and its time, and a dot
  when something is new. The badge on the tab counts the conversations with something new.
- A conversation shows its messages as bubbles, the newest at the bottom, and a field to write in under them. It opens at
  the newest message and loads older ones by itself. Nothing that is read moves: what comes while the reader is further
  up waits behind a button that says how many.
- A new message begins in the tab, with the name of somebody the account follows or has messages with, an npub or a
  NIP-05 address; or with "Message" on a person's profile.
- **Requests.** A conversation in which neither the account nor somebody it follows wrote is apart, behind a row
  "Requests", without a badge. That a stranger names somebody the account follows as one of a group changes nothing.
  Answering moves one to the others. Muted people are left out, also from what is new in a group.
- **Messages are encrypted** (NIP-17): the relays see that something is for a person, and neither when it was written, nor
  what it says. Who wrote it only a relay learns that wants its senders to sign in, because the account does so to have
  the message taken. Each goes to the relays that person named for messages (kind 10050), and to nobody else. When they
  named none, nothing is sent and the app says why.
- The account names such relays itself, or nobody can write to it. Without them the tab says so and offers up to three
  of the relays it reads from. The list is edited like "Your relays", also on the account's page in Settings under
  "Message relays".
- **Who wrote it is checked.** The signature inside must be that of the person the message names as its writer, else the
  message is left out.
- **Nothing written is lost, and nothing is sent twice.** A message shows at once and is sent in the background, also after
  a relaunch. It counts as sent once a relay of the other person took it. One that was not says "Not sent" and why, with
  Try again and Delete.
- **A message its writer took back is gone here too**, whether that comes before the message or after it, and what was
  new of it is not new any more. Only who wrote a message can take it back. A conversation goes with its last message.
- Messages of the older kind (NIP-04) are in the same conversation, marked "Less private": everybody can see who wrote
  to whom and when. The app never writes that kind.
- What was decrypted is encrypted again on this device, with a key of its own that is in the Keychain. It is deleted with
  the account, and with its private key or the connection to its signer. None of it is in a log, a notification or an
  error: a notification says "New message" and nothing more (see "Notifications").
- **A remote signer reads and writes them too.** It is asked about one message at a time, the newest first, and once for
  each. When it says no to three in a row, or nothing, the app stops asking until "Read messages" is tapped in the tab,
  which says why the messages stay closed and what to do.

**Chosen here:**

- A read-only account has no messages: they need its private key or a signer, and the tab says so. No relay is asked for
  them.
- A message is two questions to a signer: its wrap and what is in it. One the signer says no to is not asked about again
  before the next "Read messages". That tap asks about those first, and goes on with the others when it says no to three
  more. One it says nothing about is asked about again at the next launch, and none is given up because the signer cannot
  be reached. Only when the signer says that it cannot decrypt a text does the message count as one that cannot be opened.
- With a signer, older messages load on a tap and not by themselves.
- A signer that was connected before the app had messages does not allow them. Its refusal shows with the advice to allow
  it there, or to disconnect it and connect it again.
- What the account writes is encrypted and signed by the signer for each person, with "Waiting for your signer" above the
  field when that takes a while. When it refuses or says nothing the message says "Not sent", with Try again; who had
  their copy by then still gets it. When the signer cannot be reached the app tries again for a day. A signer that
  refuses the copy for the account's other devices is not asked for it again, and the message stays on this one.
- The row of a group names who wrote its last message.
- A group that was started with another app shows with the name it was given there, the newest one, or else with
  everybody's names, also when that name is empty or nobody could see it. The button in the conversation lists who is in
  it. An answer goes to everybody. The app starts none, and names none. When somebody in it cannot be reached the others
  get the message all the same, and "Not sent" names who did not. A message to more than 50 other people is left out.
- The relays of the account's list are asked, up to five of them, or the relays it reads from while it has none: at
  launch, when the app comes back, on a pull, every minute while the tab is on screen and every 30 seconds in a
  conversation. For an account that is not shown only a look for notifications asks.
- A message is dated up to two days before it was sent, so that nobody learns when that was, and its writer's app may
  try to send it for three more. Each look therefore asks again for the last five days. A launch reaches 30 days back, and
  older ones come at the end of the list, by themselves until 5,000 were opened since the launch, or on a tap.
- Some relays hand messages only to the reader they are for, and say nothing to anybody else. So on the relays of its own
  list the account signs in before it asks for messages, as soon as the relay offers it, without a question. Where that
  fails they are asked all the same, but what they send does not count as all they have. A relay that is not on the list,
  such as one the account reads from, is asked as always: if it leaves messages out without a word, the app does not know.
- They are opened in the background, newest first, a few at a time and 1,000 at most each time something came, so that
  thousands from a stranger hold up nothing. What cannot be opened is left out and only counted, in the relay
  diagnostics, and so are files, reactions and other kinds.
- Nothing that was there when the account's messages were first opened on this device counts as new. A message is read
  once it was on screen in its conversation, or when the account wrote something after it, with another app too. What
  comes to a conversation that is open while the app is not in front is new until the app is back.
- A message from the future shows the time it came.
- The name and the picture of somebody this device knows nothing of are asked for as in Home, once a screen shows them.
- Links in a message open on a tap. Neither they nor a picture's address load anything by themselves, and there are no
  previews. Of people a text names only the name is looked for: pictures load for the people of the conversation alone.
- A bubble shows up to 1,000 characters or 20 lines of a message. "Read more" opens the whole text on a sheet.
- Where somebody takes messages is asked before each message. When nobody who could know answers, the message waits for up
  to a day and is then not sent.
- A message for a group is encrypted for each person on their own. The account's own copy, for its other devices, goes to
  its own list, or to the relays it reads from, and only once somebody has the message.
- A message has up to 28 kB, which is about 9,000 Japanese characters. One that holds a private key is refused, and the
  key is left out of the text that is kept.
- What was typed and not sent is there again when the conversation is opened the next time.
- Delete takes a message back that nobody got, on this device. Nothing that was sent can be taken back with this app yet.
- Another app takes one back with a deletion (kind 5, NIP-09) that is sealed and wrapped like a message; it may name up to
  100. The text goes from this device, and the deletion stays, sealed, so that the message is left out when it comes
  again. In an open conversation that is scrolled up it leaves once the reader is back at the end, so that nothing moves.
  What the account took back with another app is not sent on to those who do not have it yet.
- A deletion that no app sealed takes back no message: everybody would see whom it is for. A message of the older kind
  cannot be taken back, and a notification that a message came stays.
- Try again makes a new wrap, since the date of the first one may be too old by then to be asked for. The message in it is
  the same, so it shows once.
- The question before an account is removed counts a message for a group once, and drafts of messages with the others.
- Known limits: a signer has no codes for what went wrong, only words, so one with unusual words for a damaged message
  counts as one that says no. Older signers do not take a very long message. What strangers send stays on the disk,
  encrypted, also when it is left out. A group with somebody who takes no messages says "Not sent" under every message.
  The app switcher shows a conversation that is open. A message written right before a switch waits until the account is
  shown again where the other person's relays want their senders to sign in: nobody can be asked about that meanwhile.
- The list of message relays is changed under the rule of the relay list: the newest one is asked for first, and without
  an answer nothing is changed. The app adds up to three.
- Files, reactions to messages, editing and messages that disappear are not there yet.

## Zaps

- The bolt on a post, in its long press's menu and on a profile opens a small sheet: 21, 100, 500, 1,000 or 5,000 sats or
  an amount of one's own, a comment, and Zap. A person without a lightning address in their profile cannot be zapped:
  their posts have no bolt, and the sheet says so where it opens all the same.
- **Money moves only after a tap on Zap, whose button says the amount and the person.** Never by itself and never twice.
- With a connected wallet (Nostr Wallet Connect, NIP-47) the app pays. Without one the invoice opens in a wallet app
  (`lightning:`), or can be copied.
- The invoice is checked before it is paid or handed over: its amount is the one chosen, it was made for this zap, it has
  not ended, and it is for the main network.
- A payment is written down on the device before the wallet is asked. When no answer comes, or the app ended meanwhile,
  the app says that it does not know, asks the wallet what became of it, and never asks to pay it again. The app has one
  window, on an iPad too: a second one could lose what the first wrote down.
- Zaps the account got are in Mentions: who, how much, the comment and the post. A post's detail shows what the post got.
  Only receipts that hold all of NIP-57's Appendix F count.
- "Wallet and zaps", on the account's page in Settings: a wallet is connected by pasting its address
  (`nostr+walletconnect://`), shown with its name and relay, and disconnected. An amount above the limit for one zap,
  1,000 sats unless changed, is asked about once more. Payments whose end is not known are listed there.
- The connection can spend money. It is kept in the device's Keychain like a private key (decision 0006), one per
  account, and never shown. It goes when the wallet is disconnected or the account removed.

**Chosen here:**

- The bolt opens the sheet for accounts that can write; a read-only one says that it needs its key or a signer. An
  account cannot zap itself.
- The sheet asks the relays for the person's newest profile first, for four seconds at most. The address it then shows is
  the one the money goes to.
- An amount is a whole number of sats, and what the server of the address takes. "1.000" is not guessed at. A comment has
  up to 280 characters.
- Zaps are public: the server of the address writes who, whom, how much and the comment into the receipt. The sheet says
  so. The receipt goes to up to four relays the person reads and four of the account's own.
- A tap on Cancel before the wallet was asked ends the zap at once, and nothing is paid. The sheet cannot be pulled down
  while the invoice is made. Once the wallet was asked the payment goes on without the sheet, and an alert says how it
  ended, also when that is known only at the next launch.
- While the end of a payment is not known, the sheet for the same person and post shows it instead of another zap. The
  wallet is asked again by itself a few times, at the next launch, and when the app comes to the front. "Stop asking about
  it" takes it off the list, and says to look in the wallet first.
- "Paid" counts with the payment's preimage, which only whoever got the money can have given. Without it the wallet is
  asked at once what became of the payment.
- "Failed" can mean only that a payment took too long, so the wallet is asked once more what became of it. When it says
  "failed" again, does not know, or does not say, the sheet ends with "Your wallet says that this payment failed" and
  tells the user to look into the wallet; "Zap again" is a tap of its own. A payment that the wallet calls failed later,
  or at the next launch, is told the same way. The form comes back by itself only when the wallet refused before it paid:
  not enough in it, the budget used up, not allowed.
- When the server of an address refuses a zap, the sheet shows its reason, whatever the HTTP status of the answer.
- "Not found" leaves a payment without an answer listed: some wallets find only what was paid to them.
- The limit is asked about only with a connected wallet; a wallet app asks for itself. It can be set to ask always.
- A wallet for a test network, or a connection that may not pay, is not connected. What the app may spend in all is the
  wallet's to limit.
- Removing the private key of an account leaves its wallet connected.
- In Mentions a zap is a row of its own: who it is from, below it the amount, large and never cut, up to three lines of
  the comment, and the post as its card; one for the person has no card. Zaps are listed once the server of the account's
  address has said which key signs its receipts. That is asked at a launch, at a pull and for a new profile, and kept.
  When the profile has another address or none any more, the zaps to the old one leave the list as deleted posts do, and
  all of them come back when the address does.
- What a post got stands among the reactions under it, and a tap lists who zapped and how much. The receipts are asked as
  the replies are, and the server of the author's address only when there are any. One that comes while the post is open
  is added to the sum.
- Several receipts for one payment are one zap, in Mentions, in its badge and in a post's total.
- A known limit: a receipt is the word of the address's server. Whoever has an account with the same provider can make it
  write receipts for sums that this account never got, and NIP-57 has no check against it.
- One switch in the code (`ZapFeature.isOn`) turns all of it off: no post has a bolt then.
- Not part of it: splits (a post that names several receivers pays its author alone), zap goals, private zaps, and a
  wallet of the app's own.

## Notifications

- Replies, mentions, quotes and zaps come as notifications of iOS while the app is not in front. They are off until the
  user turns them on, in Settings under "Notifications".
- **iOS wakes Astrenza**, now and then, and the app asks the account's own relays itself. No server is involved. iOS
  decides when: sometimes every hour, sometimes a few times a day, not in Low Power Mode, and not after the app was closed
  in the app switcher. The page says so, and when the last look was.
- **A push server** watches the account's relays and has Apple deliver what is new, within seconds and also while the app
  is closed ("Push servers", below). iOS still wakes the app then, for all that no server watches. Only an app built for
  it can do this; any other says so in one sentence and does not list this way.
- iOS asks for its permission when one of them is turned on, and never elsewhere. Without it notifications stay off, and
  a line leads to the settings of the iPhone. When the permission or Background App Refresh is taken away later, the page and the
  row that leads there say so. They also do on a new iPhone, where a backup brings the choice but not the permission: the
  page has a button that asks for it. Where a parent or an administrator restricts Background App Refresh both say that,
  with no button, since the user cannot change it.
- **Each account chooses for itself**, whether it is shown or not: on or off, which of replies, mentions, quotes, zaps,
  reposts, reactions and direct messages, and from everyone or only from the people it follows. All of it counts at once.
  Reposts, reactions and messages are off at first.
- **New posts of chosen people**: "Notify me of new posts" in the menu of a profile, for somebody the account does not
  follow too. A filled bell stands on the profile while it is on. The account's page lists them, up to 20, and takes them
  off. Replies and reposts are not told of. The list stays on this device, unless the user allows a push server to have it
  ("Push servers"): a relay sees only whose posts it is asked for.
- **A direct message is only "New message"**: not who wrote it, or what, or to which account. Several are one. It comes
  when the account's key is on this iPhone and can be read at that moment, so not while the phone is locked: then the
  next look tells of it. With a remote signer only a push server can tell of one, and the account's page says so.
- A notification says who did what, and the text of the post. A post with a content warning shows the warning alone, and
  one that is nothing but the address of an article "Quotes an article". A reaction with somebody's picture says so and
  names no key. With two accounts or more that are told of, it names the account.
- **Nothing is told that the badges of Mentions and Messages do not count as new**, but for the posts of chosen people, and
  nothing twice. What came before notifications were turned on is not told.
- A tap opens the post on the Mentions tab of its account, whichever account was shown, a zap for the person opens
  the tab, and a message opens Messages.
- In front nothing is shown: the badge on the tab says it. What the tab showed leaves the notification centre, messages
  once Messages or a conversation is on screen, and with a removed account everything of it.

**Chosen here:**

- A look tells of four things one by one at most, and of the others in one line: "8 more in Mentions", or "8 more" with
  posts of chosen people among them. A tap on that line opens Mentions, or Home when it is about such posts alone.
  "New message" comes beside them. Reactions to one post are one notification, and so are reposts of one post, named after
  the last person and the number of the others. A zap always has its own.
- "From" is about what Mentions lists. A message is told of as the badge of Messages counts it, and a chosen person's
  posts whether the account follows them or not.
- The first one of a look makes a sound. Reposts and reactions make none and do not light up the screen.
- Whose post somebody answers or quotes is known only when that post is on this device. Until then the tags say it, and
  anybody can write those: what is a reply or a quote by its tags alone is told only when mentions are chosen too.
- A look goes through the newest 2,000 entries of the kinds that are chosen, so an older reply is not lost below many
  mentions or reactions that are off.
- What the timelines fold as spam is not told, though Mentions shows it. Something dated later than now is told when its
  time has come, and a post past its end is not.
- A look asks three of the first eight relays the account reads on, the first two always and the others in turn, for one
  page: what is dated since the app itself asked them last, and ten minutes before that, but nothing from before
  notifications were turned on. So a reply that reaches a relay days after its date is told all the same. A look does not
  count as asking: the tab later asks for all of it itself, for what did not fit and what came late too. An account whose
  relay list this device does not have is not asked for, and in Low Data Mode nobody is.
- It lasts 25 seconds at most, 8 for an account, and the account asked longest ago comes first. The next one comes 15
  minutes later at the earliest.
- The chosen people's posts are asked for on the same three relays, and on up to two more for those whose relay list
  names none of the three: the relays that most of them write to. With "My relays only" these two are left out.
- A chosen person's post is news when it is newer than their bell and than the last time the app was in front. One that
  names the account is told of as a mention, once. Mutes and content warnings hold for them, and nothing of theirs is
  folded as spam. Their notifications stay until they are tapped or cleared: no tab lists them.
- The bell can be set while notifications are off, and a message says that it counts once they are on.
- Messages are asked for on the first two relays the account takes them on, as far back as in the tab ("Direct messages"),
  up to 200 on each. An account that named no such relay is not asked for. The account's own copies, muted people and
  requests from strangers are not told of, as in the badge.
- A relay that wants to know who is reading gets the account's sign-in only when its key is on this iPhone and can be read
  at that moment, so not while the phone is locked. A remote signer is never asked for anything by a look, nor for a
  message that is still to be sent: it would light up another device at night.
- Whoever is muted is not told of. The private part of the account's mute list cannot be read while the phone is locked,
  so somebody who is only there can come through then, and the account's page says so. With a remote signer what it
  decrypted last counts, also while it did not read a newer list yet.
- Changing what an account is told of begins anew: what came until then is not told.
- What came while the app was in front, and was not looked at in the tab, is told at the next look.
- What is open over the tabs makes way for what a tap opens, unless something is being written there, a payment is on its
  way or a signer is being connected: then everything stays, and the post is behind it. A tap for another account waits
  until that is done, since its screens take the place of these.
- There is no number on the app's icon: with looks that iOS allows a few times a day it would mostly be wrong.
- "Send a test notification" shows one at once, also while the app is in front.

### Push servers

- **The user chooses, and nothing is chosen for them.** Any server that speaks the open protocol will do. An account's
  page lists those its own read relays name, "For relay.example.com"; the one this version of the app suggests, which
  says so; and those whose address was typed. Several can be on, each with a state of its own. An account uses its own
  ones, whether it is shown or not.
- **A server's page says first what it does and what it learns**, and the button stands below all that:
  - which of the account's read relays it watches, and which not: there Astrenza still looks itself;
  - what it tells of, and what of the account's choices it does not do: that Astrenza looks up itself too;
  - that whoever runs it learns which account it is, the relays it reads, whom it follows and mutes publicly, who
    answers it and when, and that this goes to one iPhone; of a second account there, that both are on the same iPhone;
  - when it can sign in to relays as the user, and when it takes only whom its operator lets in;
  - the bridge, which hands everything on to Apple and cannot read it. It learns which push server this iPhone uses and
    when a push comes. When the same operator runs both, the page says so, and also when the server cannot keep from the
    bridge whose iPhone it is.
- **One that cannot be used says why**: it costs something, it does not send to this app's bridge, it cannot keep to the
  people one follows though that was chosen, it has nothing of what the account is told of, the account's notifications
  are off, it speaks a newer version, or it does not answer. One that has nothing but messages or new posts of chosen
  people asks for the yes these need, and "Turn on" comes with it.
- **"Turn on" takes one signature of the account** and a few steps, each named while it goes on. One that fails says
  which it was and why, and "Try again" goes on from there. iOS may hold the bridge's silent push back: after 30 seconds the
  page says so, and goes on waiting until "Stop". Where a server is full, the page says to try again later.
- **A change of what the account is told of reaches a server only by "Save"** on its page, since it needs a signature. Until
  then "Not saved" stands on its row, and the account's page says so. When nothing is left that the server tells of,
  "Save" tells it that, and it sends nothing. When it cannot do what was chosen now, its page says that it goes on with what
  was chosen before until it is turned off. A signer is asked at such a tap and never otherwise.
- **Messages and new posts of chosen people need a yes of their own**, on the page of a server that can do them. Each has a
  switch that is off at first, and beside it stands what it gives away:
  - "Announce messages": the notification only says "New message". The server gets the messages, which it cannot open, and
    whoever runs it learns that somebody writes to the account, and when. It cannot see who wrote one, so those of strangers,
    of muted people and the account's own from another device come too. Those the account writes on this iPhone do not ring
    here, as the app tells the server which ones they are: so whoever runs it also learns when the account writes. This
    works with a remote signer as well;
  - "Announce new posts of people you chose": the server gets the list of these people, and the relays it asks learn that
    somebody there wants to hear of them. Any other server never hears of them, and Astrenza looks for their posts itself.
    A server may take fewer than were chosen: it gets those chosen first, the page says how many, and Astrenza looks for
    the posts of the others itself.
- **Only the account's own signature is a yes.** When a server says that it announces messages or new posts though that was
  not asked for, it gets neither that list nor a word about the account's messages, and its page shows the switch off and
  "Not saved". A yes that is taken back counts from "Save" or "Turn on again" on, whether the server answers or not.
- **How much a server could have told of** stands on its row: "Its relays had 93 of your last 100 notifications", counted on
  this iPhone by where each was seen, once there were 20. One that cannot be used has no such line, and neither has one
  that tells only of messages or new posts, which are not counted.
- **What is on goes on by itself, without a signature.** The app extends it in time, hands on the account's new lists and the
  people it chose since, and tells the bridge when Apple names this iPhone otherwise. When a server gave up on this
  iPhone, or the bridge forgot it, the app mends that the same way.
- **Only what needs the account again waits for a tap.** A server that forgot the account is "Stopped": its page says so,
  with "Turn on again", and so does the row of "Notifications" in the settings.
- **What a push server sends says the same as the app's own notifications**, with the name the account knows somebody by and
  the text the server sent along. Where it names nobody it says what came: "New reply". It is opened on this iPhone alone,
  by a part of the app that asks no relay and no server, and can reach no account's key. What cannot be opened says "New
  notification" and nothing else, as until the iPhone was unlocked for the first time after a start.
- **Somebody the account muted stays quiet**, in whatever way they are muted: "Something from a person you muted", without a
  name, a text and a sound. iOS shows something for every push, so it cannot be left out. While the private part of the
  account's list cannot be read, as on a locked iPhone or before a signer answered, whom it named the last time still
  counts, unless that mute is paused here.
- **An account that muted more than 5,000 people** has more of them than fit in what the app leaves for a push; with more
  than three accounts all of them share the room for 15,000. A push from anybody without a name there then says only "New
  notification", without a sound: it may be a muted person, and as well somebody the account follows. The app's next look
  knows, tells of it unless they are muted, and takes its place.
- **Nothing rings twice**, whoever tells of it first. When a second server sends the same, or one sends what the app told of
  itself, the new one takes the place of the old one without a sound, and the app is silent about what a push showed. What
  the Mentions tab showed leaves the notification centre, whoever brought it.
- A tap opens the post as any other notification does: the app fetches and checks it itself. Nothing of a push becomes a
  post on screen or in the store.
- **"Turn off" has the server forget the account**, without a signature, and so does choosing another way, switching off
  "Notify me about this account", and removing the account from this device. Nobody waits for the server: it is off here at
  once. Turning a server on again takes a signature, which stands beside that switch. When the server does not confirm it,
  the page says that it may go on, and the app asks again each time it is opened. With the last account there the bridge
  forgets this iPhone too, and hands nothing on from that server any more, whether the server answers or not. A server that
  is being turned on at that moment stops there too: nothing is signed any more, and what it took already is ended.
- An account that only reads cannot use one, and its page says so. One with a remote signer can while it is shown.

**Chosen here:**

- A relay's word alone is not enough: a server counts as watching a relay when each of the two names the other, or when it
  says that it opens any relay.
- A private mute is never told to a server.
- What goes on by itself happens when the app is opened, when it is left, and when iOS wakes it. The time is extended when
  half of what the server gave is over. Once a day, with the app in front, it reads what the server says of itself and asks
  the bridge whether it still has this iPhone. What does not go well there is tried again an hour later.
- Before the account's own copy of a message goes to a relay, a server that announces messages is told not to announce it.
  The copy waits three seconds for that at most, and the messages to others do not wait.
- "Announce messages" turns messages on for the account, too, and is off once they are switched off there. For them a
  server that opens any relay also watches those the account takes messages on. The page says when it watches none of them.
- The count is of what the account is told of now, by everybody it is told of, but without zaps, and a relay counts once the
  app saw the event there itself.
- Of an account that was removed only what is needed to end its registration stays, without its name, until the server has
  confirmed it or has forgotten it by itself: after 30 days, or the time it gave, a year at most. Only the protocol's own
  words confirm something, not an error page of something in between.
- The servers an account uses share nothing: each has an address of its own for this iPhone and keys of its own, so two of
  them cannot tell that it is the same iPhone. Accounts at the same server share them, which its page says. One that is
  turned on there after the last of them left gets new ones, and one that was on its way then keeps theirs.
- A server is asked at its own address alone. One whose document names an address somewhere else counts as none.
- One server is turned on at a time. Waiting for a signer does not count, and holds up nobody.
- A server that holds several back says how many: "8 more". One whose registration ends soon says that Astrenza has to be
  opened. Reposts, reactions, "8 more" and whatever came before make no sound.
- A server that gives out another key gets another address of this iPhone by itself, and then the bridge forgets the old one.
- A server that has trouble for a moment counts as one that does not answer: what it said of itself before holds.
- Some servers begin only once the app sent a code back. It goes back by itself, also when their page was left; while the app
  is closed a notification asks for it to be opened.
- The names come from a list that the app writes each time it is left: the chosen people, those of the last notifications and
  those followed last, up to 1,000 for an account, and with more than three accounts 3,000 for all of them. Anybody else is
  named by a piece of their key. With two accounts or more that are told of, a push names its account too, but for a message.
- A server knows only the public mutes. Muted words, conversations and hashtags that are private or on this device alone
  cannot hold back what it sends, and it does not fold spam as Astrenza does. It does not say with what somebody reacted.
- What came by push while the app was in front is not shown, and the next look tells of it if the tab was not looked at.
- Nothing of the server's own words is shown but its name and how to reach whoever runs it.

## Search and hashtags

- A tab with a field at the top. What is typed decides what happens:
  - an `npub`, `nprofile`, `note` or `nevent` (also after `nostr:`) opens that profile or post, a NIP-05 address the
    profile of the person it names, and the address of an article (`naddr`) its page;
  - `#word` opens the hashtag's list;
  - anything else shows people first, then posts.
- **People** are found at once and without a network, by name, display name and NIP-05 address among the profiles on this
  device, and by the name the user gave them, whose profile need not be here. Those the account follows come first; when the tab shows, the profiles of theirs that the device lacks are
  fetched in the background, and a search takes them in as they come.
- **Posts on this device** are those whose text has all the words, without regard to case, newest first.
- **Relays** get the words only when the reader asks: with "Search on relays" or the keyboard's search key, never while
  typing. The screen says which relays they go to. Asked are those of the account's own search list (NIP-51, kind
  10007), else those of its read relays that say they search (NIP-50). With none, the screen says so and takes the
  address of one, which is kept with the account's settings on this device. The app presets no relay for it. Once they
  have answered, "Keep as a timeline" makes a timeline of the search ("Timelines").
- What relays find is listed below what the device has, each relay's in its order; what comes later comes at the end. It
  is there as long as the search is.
- A private key, an encrypted one too, or a piece of one is refused: it leaves the field at once and is looked for
  nowhere.
- **One list can be searched alone.** "Search these posts" in the menu of a profile looks through what that person wrote,
  and in the menu of Home's title through what Home or the timeline in its place shows. It opens a screen over the list
  that is named after it, with the field ready to type in and the same rows as in this tab: first what this device has,
  then, on the same button or key, what relays find. All that is typed there is words, and no people are listed.
- **A tap on a hashtag** in a post opens the list of the posts that have it, on the same tab. It is an ordinary list (see
  "Every other list") of what the account's own read relays have, by anyone. Up to 8 are asked, or 3 on mobile data.
- What is muted is left out of both.
- **What looks like spam is one line** in a hashtag's list, in a timeline of hashtags, of relays or of a filter that names
  no people, and in the posts a search finds: a post by somebody the account does not follow that has too many hashtags,
  or that says the same as another post of that list. The line says which ("Many hashtags", "Repeated text") and nothing of
  the post itself, and a tap shows the post. It counts as unread like any other.
- **How strongly it folds** is a choice in Settings, first under "Mutes and spam". **Off** folds nothing. **Standard**
  folds for those two reasons, and is what everybody has until they choose. **Strong** also folds many posts by one
  person ("Many posts"): of the same author a list keeps at most 5 posts within 24 hours whole.

**Chosen here:**

- An address that names a person, a post or an article opens it as soon as it is whole. One that names something else
  (another `naddr`) is looked for on this device and never sent to a relay as words. `#word` and a NIP-05 address wait
  for the search key or a tap on the row that says what it opens, since they can go on, and an address is asked from its
  domain.
- Each word may be part of a longer one, since many scripts write none apart. For posts only the text is searched, not
  the author or the tags. Five people show, up to 50 on a tap, and 20 posts at a time.
- All stored posts are read for a search, without an index: among 100,000 the first posts found show at once, and it takes
  about 1.5 seconds on a Mac to say that none has the words. What relays find does not wait for that.
- The profiles of the people followed are asked for from the relays Home reads them from, 50 people at a time and once
  each time the sync starts. Who is not found is found once a post of theirs was seen.
- A NIP-05 address beside a name found has no mark: it is what that person says of themselves. "Following" marks the one
  the account follows, whoever else took the name.
- A relay entered on this device goes before the read relays that say they search. Up to three relays are asked, two on
  mobile data, each once for one answer. The private part of the search list is not read.
- A search in somebody's posts asks the relays that person writes to, as far as they say that they search, and with "My
  relays only" none of them. Without such a one, and for a timeline, the same relays are asked as in this tab, for the
  people, hashtags or filter of that list, 500 people at a time. For a timeline of certain relays only those of them
  that search are, since what another one has does not belong to it. The screen says which, as here.
- What a search in a timeline finds is what that timeline shows: a repost counts as the post it is about, and its
  conditions hold, also for what relays send. It is searched as it was when the search was opened, and its older posts
  on this device too. In one of reposts alone no relay is asked: a repost has no words of its own. Somebody's reposts
  are not searched with their posts.
- 64 hexadecimal digits in a row may be a private key as well as a public one. They are looked for on this device and sent
  to no relay, whatever is typed around them: such a text is no hashtag and no address.
- A relay that refuses a search, or wants to know who asks, is still read for everything else. Of a search it may send as
  many posts as were asked for; more are dropped.
- The address of a relay for searches starts with `wss://`, as for the account's own relays. A private key typed there
  leaves the field too.
- A post found in both places is listed once, where it showed first. A mute dims what is listed; the next search leaves it
  out. A muted person can still be found by name.
- New posts do not come into the results. The same search again finds them, and a timeline of it takes them in.
- Hashtags are looked for in lower case, as they are to be tagged (NIP-24). A post tagged only in capitals is not found.
- The list of a hashtag that is muted opens with its posts as single lines, as a muted person's profile does.
- The author's deletion of a post found by its hashtag cannot be asked for: such a post stays until its deletion comes with
  something else.
- Too many are more than 10 different hashtags, in the tags and in the text together, without the one the list is about.
  Of public posts with more than 5 or 8, no more were spam than of the rest.
- A text is the same without regard to case, width and white space, and without its links, mentions, hashtags and custom
  emoji. It needs 40 letters, or 20 Chinese characters and kana: people say the same in few words by chance.
- Who wrote it does not matter, since spam comes from many keys. The first post of a text that the list took in stays
  whole, and the others fold: of posts that come together the upper one, and in a timeline that opens again the one that
  was being read. A post that is one line for another reason is not that first one: the next with its text stays whole.
- That is decided when the list takes a post in. A copy that comes later folds itself, and nothing that shows changes. The
  posts of somebody followed since show at the next pull, or when the list opens again.
- With "Strong" a post folds when the list holds 5 whole ones by its author within 24 hours before or after it, by the
  times the author gave them: of posts that come together the upper ones are whole, in a timeline that opens again also the
  one that was being read, and a whole one stays whole when newer ones come.
- A post that is muted or folded, for another reason too, does not count towards the 5. When a whole one was deleted or
  muted, the next pull shows another in full.
- The choice is kept for each account on this device and counts at once, without a Save. An open list takes it over at
  the next pull. A search takes it over when the words change or when relays are asked, and then lists what this device
  has anew as well.
- A muted post is treated as muted, and a post that was opened with a tap stays open until the list is built again.
- Whom the account follows is what its newest follow list on this device says. Until one was found nothing folds, so an
  account that never followed anybody sees every post whole.
- Neither Home, somebody else's Home, a profile, Mentions, a conversation nor messages fold such posts.

## Links from other apps

- **A `nostr:` link in another app or on a web page opens Astrenza**, with the account that is shown and on the tab that
  is shown: a person's profile, the page of a post or an article, the list of a hashtag (`nostr:t:word`).
- **The address of a list of people** asks "Add this list to your timelines?" and then shows its timeline; one that is
  there already opens at once. The address of a set of custom emoji opens that set.
- **What it cannot show it says**, and opens nothing: a kind of event the app has no page for, or an address of which a
  part is missing.
- **A private key is refused**, an encrypted one too. It is neither kept nor shown nor written down anywhere.
- **What is being written stays.** While the composer or a page with something typed in is open the link waits, as a
  tapped notification does, and opens once it is closed. Anything else over the tabs makes way.

**Chosen here:** anybody can write a link, so by itself one changes nothing: no account is switched, nobody is followed
and no list is added without a yes. Of two links that wait the later one opens. One also waits for the start of the app
and, where there is no account yet, for the first one. The relays an address names are asked as those in a post are. Of a
link of more than 5,000 bytes nothing is read. When several apps on an iPhone open such links, iOS alone decides which
one gets them, and has no setting for it.

## Preview server

A server between the app and the web that hands this phone small copies of the pictures in its lists, and what linked
pages say of themselves: the user's own, or one they may use. Without one the app loads every picture and reads every
page from its own site, and it suggests none.

- The account's page in Settings has "Preview server", also for one that only reads. The address is typed there, and the
  app says at once what the server answers. Only public `https` addresses are asked.
- **A server that lets this phone in works without a signature.** Else the settings offer two ways: "Sign in with your
  account", and "Copy this phone's key" to send to whoever runs the server, who can let this phone in. The key is no
  secret. An account that only reads has the second way.
- **The account signs once**, when "Sign in" is tapped: that a key made on this phone may use this server. After that
  nothing asks for a signature, whatever loads, fails or restarts. The app never asks a signer for it by itself.
- Then the settings show whom the server knows, the account or this phone, and until which day it lets them in; how
  small pictures get, on Wi-Fi and on mobile data; and a try with one of the newest pictures, "312 KB instead of
  3.1 MB".
- **Whoever runs the server can see which pictures and links this phone asks for, and when.** The settings say so before
  the address is entered, and after.
- Every list loads through it: avatars, pictures, grids, quote cards, banners, custom emoji and the pictures of link
  cards. A picture that is on the device is shown without asking anybody.
- **Link cards come from it.** It reads the linked page and hands over title, text and picture with its size, so no
  linked site sees this phone. Japanese pages in old encodings (Shift_JIS, EUC-JP) are readable that way. A page that
  names nothing is a plain link and is remembered as one. A site that lets no server read it is asked by the phone
  itself on Wi-Fi, as for a picture (below). Elsewhere the link stays plain for now, and the server is asked again once
  it may know more.
- **Boxes have their shape sooner.** The app asks the server once for many pictures near the screen of which the post
  does not say how large they are or how they look blurred. The box takes the shape and shows the colours before the
  picture is there. No post waits for it, and the post being read does not move. What was learned is there after a
  relaunch.
- Full screen shows what is there at once and then loads the original from its own site: the tap allows that.
- **On mobile data pictures and link cards load without a tap** when they come through the server. One that failed shows
  Load, and the tap asks its own site too, unless the settings turned that off. In Low Data Mode they all wait for a tap.
- **When the server fails, a picture or a link card on Wi-Fi comes from its own site.** That site then sees this phone,
  so the settings can turn it off. A server that does not answer costs one short wait, not one for each picture, on every
  network.
- **The settings say how much came through the server**, today and this month, beside what the pictures weigh on their
  own sites: "38 MB instead of 410 MB". With a limit they say what is left for today. To the owner of the server they
  also say what it sent to everybody together, today and this month, and how much it keeps.
- When the server fails for longer, or does not let this phone in any more, one quiet line says so: at the bottom of
  Home, where the app says what is wrong, and in the settings at the account and at "Preview server". Pictures go on as
  when it fails. A server that answers, but hands over no more pictures today, counts as one that fails.
- A copy changes no box: shapes come from the original's size, and what is kept is kept under the original's address.
  With the server gone, after a relaunch and offline, the pictures that are there show.
- The sign-in belongs to one account on this device. It goes with "Disconnect" and with the account. The pictures of
  one account never go out with the sign-in of another.

**Chosen here:**

- A link card names the host of the link in the post, also when the page is on another one in the end: the tap opens that
  link, and a site could send the server elsewhere than the reader.
- A card from the server is read again a day later, like every other, also when the server says that it holds for less.
- When the phone leaves the Wi-Fi, or the user turns the original sites off, while the server is being asked, no site is
  asked after it.
- The server does not get what follows a `#` in a link. The page's site learns the first language of this phone from it.
- The server is asked about pictures only while the list rests, for the screen and two screens around it, up to 50 in
  one question. What it does not know within 300 ms comes with the picture. New posts right at the top are measured at
  once, so there a shape often comes late, and the row grows as it does without a server.
- In Low Data Mode, and while the server fails or does not let this phone in, it is not asked about pictures. Nobody
  else ever is.
- What the post says of its pictures goes before what the server says.
- How much came through is asked whenever the settings of the server open, never by itself. A server that cannot say it
  shows nothing there. Days and months are the server's, which end at midnight UTC.
- Five steps say how small pictures get. They start at "Detailed" on Wi-Fi and "Small" on mobile data.
- A failure is said after 70 seconds, when the server was asked once more and still fails, or said itself that it lasts
  longer, and only with a network. It is asked for the last picture, or for the last linked page when no picture was
  asked for since the app started. A refusal is said at once. A line that was put away comes back when the server worked
  in between and fails again, or with the next launch. The remote signer, a problem of the timeline and a relay's
  question go before it.
- On mobile data an avatar that failed is the person's planet, and its tap opens the profile. On the profile itself the
  tap loads it, with the banner.
- On mobile data, while the server does not let this phone in, every picture and link card waits for a tap, as without a
  server.
- A picture that is too large for the phone itself, and that the server did not hand over, is asked for again after five
  minutes: the server takes larger ones.
- After the app was deleted and installed again, the server's address is typed again. The phone's key is still the same,
  for a server that lists it, but the account signs in again.
- The account menu shows all accounts. Each picture there goes through the server of its own account, or to its site.
- Taking the private key off this device leaves the sign-in: what was signed goes on without it.
- The setting for one's own pictures in posts is another one, "Upload server".
- Before the app asks for the signature it asks the server once more, so that nobody signs for one that is gone or
  lets this phone in by now. A signature that comes after the account was left counts for nothing.

## Settings

A first page that is quickly read, and a page for each thing. What belongs to one account is on that account's page, and
what counts for the whole app is under "General": no setting is in both. "Notifications" alone has a page for each account
below the one for the whole app, since one looks for all of it in one place.

- **Not sent** comes first, only while something is not sent, with how many there are ("Posting").
- **Accounts**: a row for each account on this device, with its picture, its name, a check on the one shown, and a line
  when something is wrong with it or was not saved. "Add an account" follows. "Edit", there with two accounts or more,
  drags them into the order in which Home's menu lists them too, and removes one.
- **An account's page**: "Edit profile", "Private key or signer", "Your relays", "Message relays", "Reading and
  data" (where posts are read from, how many relays, mobile data mode, the bootstrap relays), "Mutes and spam",
  "Timelines", "Custom emoji", "Preview server", "Upload server", "Wallet and zaps", and "Remove from this device". The
  page of an account that is not shown has "Show this account" and the removal.
- **General**: "Display", "App icon", "Tabs", "Compose button", "Notifications" (with a page for each account, whether
  it is shown or not), "Writing posts" (whether a quote tells whose post it is, the reminder to describe pictures, the
  app's name in posts), "Gestures and feedback", "Links", "Language", "Storage" and "Data use".
- **About**: "Advanced" with the relay diagnostics and "Developer mode", and "About Astrenza" with the version, where
  the source is, the licences of the code by others in the app, and something to find ("The far side of the moon").
- **What is chosen counts at once.** Only a change that connects the relays anew or publishes something, and the address
  of the upload server, wait for Save: "Reading and data", "Your relays", "Message relays" and "Upload server". Going
  back or closing the settings keeps it, and "Not saved" stands on the row that leads there and on the account's row,
  until it is saved or taken back. Save also adds the address of a relay that was typed and not added yet. "Your lists", under "Timelines", are the exception: each change there is published at
  the tap, as everywhere else ("Lists"), and only a new name has its Save. So are those under "Custom emoji".
  What an account is told of counts for the app at once, and for a push server with the Save on that server's page, which
  the account signs ("Push servers").
- **What is wrong is said where one looks first**: a signer that does not answer, a preview server that fails, no relay
  list, on the account's row and on the row of the page that mends it.
- Where the app says that something is missing, "Open Settings" opens the page where it is entered. Back leads from
  there through the pages above it.

**Chosen here:**

- No page is empty and no entry grey: an entry comes with what it sets. An account that only reads has no "Edit profile"
  and no "Upload server", and "Wallet and zaps" only while a wallet is connected or the end of a payment is not known.
- A row has a symbol and a name. What a choice does stands below its section, on its page.
- The settings open on their first page, whatever page they were closed on. With two accounts of the same name the short
  key stands below it.
- "Timelines" are on the account's page, since each account has its own, and with them "Your lists". The row stands apart
  from those that are "only on this device": the lists are public. "Custom emoji" stands beside it for the same reason.
  The page "Timelines" opens from Home's menu too. What is typed into the form of a timeline or as the name of a list is
  dropped when one goes back without its Save, there as here: these are no settings.
- Another account opened while something is not saved loses it, as closing the app does.

### Display

- Two made-up posts on top show every choice at once, and stay there while the rest scrolls.
- **Appearance**: light, dark, or as iOS has it, which is the default.
- **Text size** follows iOS. When that is switched off, a slider sets the size of every text of the app, with the steps
  iOS has. What has no room to grow, as a button in a row of buttons, stops at a size of its own ("Letters, colours and
  sheets").
- **Accent colour**, one of five: violet, which is the icon's, sea, forest, sunset and cherry, with a link, a reaction and
  a button above them that show it ("Icon and colour").
- **Profile pictures** are round, rounded or square, everywhere a person's picture stands: in the lists, the quotes, a
  profile, messages, the accounts and the composer. They keep their size. A planet is as round as ever, and its sky fills
  the outline.
- **Spacing**, the room between posts and in them: roomy, normal or compact. **Picture size**: large, medium or small.
  **Buttons under posts**: shown, or hidden ("A post in a list"). All three count in every list, whatever account is
  shown.
- **"Show people as planets"**, off unless switched on: everybody but the accounts of this iPhone has the planet of their
  key for a picture, its landscape for a header image, and a planet's name such as "Zephyron-418c", all of them always
  the same for the same key. It holds wherever people are shown: in the rows of every list, the posts quoted and
  answered, the names in a text, Mentions, what a search finds, the lists of people, the card of a long press, and the
  title of a timeline named after somebody. Their `@name`, their address and what they say of themselves on that card go
  too. VoiceOver says what is drawn.
- **Who a planet is, their profile says**, one tap away: their page, their posts on it and a search in these have their
  own name and picture.
- **Nobody is a planet where a mistake would cost something**: in messages, zaps and who sent them, what is signed,
  mutes, notifications and their settings, the composer and whom a post tells, the people a timeline is made of, and
  "Show event". A menu that mutes, follows or lists somebody names the person. What people write and the pictures they
  post stay as they are.
- **Always open content warnings**: off, unless switched on ("A post in a list").
- **Date format**: the age of a post, or its date and time.
- **The post being read stays** where it is when any of this changes, though every row gets another height.

**Chosen here:** the slider begins at the size iOS has, and while a finger holds it only the two posts follow: the page
would move under the finger. Rounded corners are a fifth of the side, square ones those of other small things, so that
the two can be told apart at every size. The sign at the left of a muted or a missing post has the same outline, since
it stands in the picture's place. Smaller pictures keep their shape and stand at the text's left edge. Full screen and
the opened post of a detail show them as large as ever. The picture of a link card gets lower instead, so that the card
keeps its width. Without the buttons a post that some relays refused has no ring once the sending is over: "Relays" in
its menu says it. With large letters "Not sent" is its sign alone.

A planet's name is one of 64 invented words with a number and a letter, as the planets of other stars are named: no
person is called so. In Japanese the words are written as they are spoken. Two people can have the same name, so it never
stands for a key, and the line under it has the end of the key, which is hardly ever chosen to say whose it is. People are
still found by their own names. The pictures of planets are drawn on the iPhone, and no picture of the person is loaded for
a post. A name of one's own ("Give a name") is hidden with the rest. A quote among the words of a post that is read below
its top waits with everything else that changes its height, but not with this.

### Links

- A web link opens **in Astrenza**, over what is on the screen, with the page iOS lends the app; or, when that is chosen,
  **in the default browser**. It is the same for a link in a post, in a message and on a card.
- **A swipe from the left edge goes back a page**, and at the first page it closes them, with what lies below in sight on
  the way. The button at the top closes at once from any page. A signer's page is the same.
- **Closed by its button, the page shrinks back into the card it was opened from**, as a picture does. Without that card
  in sight it gets a little smaller and fades. With "Reduce Motion" it only fades. The swipe draws it away as before.
- **"Open links in their apps"**, off by default, gives a link to the app on this iPhone it belongs to first.
- **A long press on a post** offers to open its link the other way, and "Copy link". With several links each of the two
  asks which. The menu of a message has them too. One on a link's card is about that link ("Long press").
- **The site that shows a post on the web is chosen**, and one for articles beside it: njump.me, which is the default,
  nostter, Jumble, Primal, or an address of one's own that begins with `https://`. "Open in browser" on a post and "Read
  the article" lead there. Under "Custom" a line says at every letter what opens.

**Chosen here:** closing the page leaves everything as it was: a post that was uncovered stays so, what a search found is
still there, a text being written goes on where it was with its keyboard, and nothing has moved. A swipe given up half
way leaves the page. A pull down does not close it. With the default browser there is no switch for the apps, since iOS
gives them their links by itself then. The menu names 20 links at most and none of a covered text. A post's own page
("Open in browser"), the page of a signer and a video that cannot be played are no links in a text and open as they did.

- The way back into the card takes a third of a second, and a tap meanwhile does nothing. A link in a text has no place
  of its own to go back to: its page goes into the card with the same address, when one is in sight. A notification that
  is tapped while a page is open closes it at once. A post's page leaves as iOS lets it leave, sideways.
- An address of one's own gets the post's code at its end, where `%s` stands, or in place of a code that is in it
  already, as in an address copied from that site. Until it is valid, njump.me opens. There is no Save, and the address
  stays while another site is chosen. What could be a private key leaves the field and is not kept.
- The address of something the app has no page for, such as a live stream, opens on njump.me whatever is chosen: a site
  for articles would not show it.
- "Share" and "Copy address" give the `nostr:` address whatever is chosen, since every Nostr app takes it.

### Gestures and feedback

- What the four swipes on a post do, short and long, to the right and to the left, is chosen among reply, repost, quote,
  react, choose an emoji, zap, share, open the conversation, translate and copy the address. The default is in W10.
- **Haptics** are a choice of three. "None": the iPhone stays still. "Reactions and gestures", which is the default: a
  light tap when one reacts and when a swipe is far enough, the two that a pull has ("A pull"), and the one that says
  that a repost or a reaction from another account is done ("Writing"). "All buttons": those, and a tap for every button
  of the app, another one for each of the four kinds ("Letters, colours and sheets").
- **Sounds** are off until they are switched on: a short, soft one when a post or a message is sent, for a reaction, for
  a repost, and when a pull is far enough. They stop no music, and are silent when the iPhone is.

**Chosen here:** a short swipe can do nothing, and a long one the same as the short one, which is the default to the
right. What a post cannot do is left out: a long swipe does what the short one does then, and a side with nothing on it
does not move the post. The app has no feedback for anything that did not happen under the finger, but for a repost or a
reaction from another account: the buttons on the screen are not that account's, so nothing else says that it is done.
Whoever had switched haptics off, when that was a switch, has "None". With "All buttons", what iOS draws itself gives no
tap: the rows of the settings, menus, questions, and the buttons in the bars except the main one of a sheet. Rows, names
and pictures that open something give none either. A reaction gives one tap and not two.

A sound comes with the tap, like the filled heart, and not when a relay took what was written. Taking something back has
none. The app computes the four itself, and iOS plays them like the sounds of its keyboard: as loud as the ringer, over
what else is playing. Switching them on plays the one for a sent post.

### Show event

- For who wants to see what the app got: "Developer mode", off by default. With it, "Show event" is the last entry in
  the menu of a post, of a person and of a message.
- It shows the kind, the date, the id, the JSON in its own order of fields, set in lines, and the relays it came from.
  Text in it can be selected, and "Copy" copies it as it was received. A repost shows itself and its post, and a post
  also the event its card names and cannot draw. A row or a place in a conversation that stands for such an event has the
  menu for it alone. A person shows
  their profile, and at a tap their follow list and relay list, when this device has them.
- **A message shows as the relays have it: encrypted.** What was in it is below, closed until a tap, in another colour,
  and says that it has no signature of its own. It is written nowhere, not logged and not in the diagnostics, and its
  copy button says that it copies decrypted text.

**Chosen here:** nothing is asked from a relay for it. Of a very long event the first 64 KB show; the copy has all of it.
Signs that would turn the direction of the text are written out. A message the account wrote on this device has no event
to show until its own copy came back.

### The far side of the moon

A page to play with. Everything on it is how the app looks and plays, for the whole app; nothing on it changes what is
asked for, sent, kept or shown to anybody else. It is there to be found: "About Astrenza" says in one quiet line that
there is something, and nothing else in the app speaks of it.

- **The way to it.** The planet of "About Astrenza" can be tapped. At each tap its moon goes a quarter round it. At the
  seventh it goes behind the planet, does not come back, and the page opens. From then on the page has a row at the end
  of "About Astrenza", in place of the quiet line. With VoiceOver the planet is a button that says where the moon is.
- **Start.** How long the start screen stands, 0 to 3 seconds in tenths; at 0 there is none. Which one comes and how it
  gives way, by chance or one of all. "Play it now" plays it over the page.
- **Small surprises.** How often they come: never, seldom, as meant, often or always. What turns while something loads,
  what a pull draws, and what a heart and a repost play: by chance, or always one of them. Each stands there with its
  real drawing, which moves as in the app and is as large.
- **What was found.** Every surprise as a little picture under the place where it comes, and "14 of 36". One that was not
  seen yet is its shadow with "?" and a hint of about three words.
- **blazing fast™.** The quickest start ever measured, the median of the last twenty and a bar for each of them.
  "Forget them" takes the numbers away after a question. Every number is a start that was measured ("The start").
- **Another day.** "Play it now" and the planet that turns while something loads are as on New Year's Day, at a full moon
  or deep in the night, until the app is started anew.
- **Chill.** Quiet scenes that fill the screen ("Chill mode" below).
- **"Nothing but text".** Home and the user's timelines as plain words: no pictures of people, no pictures, no cards and no
  colours. Who wrote a post and when stand on one line, then comes the text. A repost, what a reply answers, the pictures
  or the video, and a quoted post are a line in words each, and a tap on it opens what it names. Where a quoted post is
  muted the line says "Muted", from the moment of the mute, and a tap there opens the post that quotes it. A long press
  on "NAME reposted" lifts the card of that person, as everywhere ("Long press"). Links, people and hashtags are
  underlined and lead where they always do. "Read more" and a content warning with its "Show" are there as ever, and so
  is "Not sent".
- **What is chosen here wins over chance, and "Reduce Motion" and Low Power Mode win over all of it.** The page says so.
- **"As it was"** takes back every choice of the page at once. What was found and the measured starts stay. **"Hide
  again"** takes the row away and leads back; what was chosen stays, and the way to the page is the same as before.

**Chosen here:**

- "How often" is one for the start's jokes and all small surprises. "Seldom" is a quarter of what is meant, "often" up to
  four times as much, and "always" leaves the usual look out where there is a surprise. "Never" is also for those that
  chance has no part in: the planet has no eyes, a pull no stars, the ring no moon, a list's end no flag, and Messages
  the system's envelope. A pull is the rolling planet then. What was chosen for a place comes there all the same.
- The jokes among the starts have a way out of their own, so the choice of how it gives way is for the everyday ones.
- A start that is played says the time the last measured one took, as its own would mean nothing, and none when nothing
  was measured. It asks for nothing, is written down nowhere and does not count as found. A tap ends it.
- On New Year's Day the first sunrise and the rice cake take turns, and a small cake lies on the planet that turns. On
  the real New Year's Day no cake does.
- A chosen planet turns as soon as its pictures are made; until then the usual one does.
- Found is what was on the screen in its own place in the app: a start that was seen to its end or tapped away, a pull
  that was drawn all the way, a planet that turned for half a second. What the page itself plays does not count. The
  count began with the version that brought the page, and it is this iPhone's own.
- The median is always a start that was measured: with an even number of them the slower one of the two in the middle.
- "Nothing but text" is for the rows of Home and the user's timelines, also narrowed or around a moment, and for no other
  list. They have no buttons then, as where those are hidden ("Display"). Custom emoji stand as they were written, and a
  link is its address in the text, without its card. The post being read stays where it is when it is switched. The
  pictures load as before, since nothing on this page changes what is asked for.
- What Apple is told of the page is in [review-notes.md](review-notes.md).

#### Chill mode

For when the app is open and nobody wants to read: a quiet picture that goes on by itself, in the planet's pixels.

- **Three scenes:** a rainy window with a town behind it, a fireplace with a cat, and the far side of the moon, where
  somebody sits and watches the app's planet rise. Each has a small surprise of its own that comes now and then and counts
  under "What was found".
- **It fills the screen**, over everything, and has no buttons. A tap anywhere ends it, also one on a post or where
  the status bar was, and VoiceOver has "End". A line says so for the first seconds, on a dark band of its own. It comes
  and goes cell by cell. There is no sound.
- **The screen stays on while it runs**, but not in Low Power Mode and not with less than a fifth of the battery left.
  Then the phone locks itself as always. After ten minutes the picture grows dimmer and warmer.
- **"Clock"** puts the time into the scene, large, as this phone writes it.
- **"Posts drift by"** lets a post come now and then: who wrote it and up to two lines of it, on the dark band. The posts
  are those the Home tab has in its list, so nothing is asked for. Never one that is muted, hidden or folded, that has a
  content warning, that answers somebody, or that has no words beside its pictures and links. None of them counts as read,
  and the list under it does not move.
- **With "Reduce Motion" and in Low Power Mode** the scene is a picture: only the clock goes on, and a post stands until
  the minute is over.
- Nothing goes on while the app is not in front. Back in it, the scene goes on until a tap.

**Chosen here:**

- Both switches are off until somebody turns them on, are remembered for the whole app, and go with "As it was".
- A post is picked by chance from the newest 200 rows of Home, or of whatever timeline its tab shows, and each comes once
  before one comes again. A repost never does. It stands for eight seconds, and the next follows about six later.
- A small planet stands for who wrote a post, always the same one. It has the scene's colours, not the person's own.
- Surprises go by "How often": as meant the first one comes after about a minute, and each of the next one and a half to
  three minutes after the last. A still picture has none.
- With the phone on its side, and on an iPad, the whole picture is in the middle with black beside it. Otherwise the
  screen is full and up to a fifth of the picture is cut off at its edges.
- The status bar is hidden where it has room of its own beside the camera. Elsewhere it stays: taking it away would move
  what lies under the scene. A tap on it is iOS' own then, and ends nothing.
- With the battery under a fifth it does not matter whether the phone is being charged.

## Storage

- Settings have "Storage": what the app takes on this device in all, as a bar and as a list of its parts (posts,
  profiles and lists, pictures, messages, the rest), and what each account takes. Videos are not kept, and it says so.
- **Pictures** stay on the device up to a size and for a time after they were last seen: 500 MB and 30 days, or what the
  user picks. "Delete pictures" deletes them all, after a question. They load again when a post shows them.
- **Posts** are kept for ever until the user picks 30 days, 90 days or a year. Then older posts, reposts, reactions and
  zaps go: how many and about how much is said before it happens, and "Cancel" leaves everything as it was. After that
  it goes on once a day, for every account on the device.
- A post past the end its author gave it goes with the daily clean-up and with "Free up space", whoever wrote it and
  also when posts are kept for ever. One that an open screen shows goes with a later clean-up.
- Never deleted for their age: messages, profiles, lists of any kind, drafts, and what is not sent yet.
- These stay however old they are: what the account wrote, answered, reposted, quoted, reacted to, zapped, bookmarked or
  pinned; what names the account; what somebody else pinned; what a draft answers or quotes; and what a screen shows
  that is open, with the replies to it and what people did with it. With every post that stays, whatever keeps it, stays
  what it shows: the post it quotes, reposts or answers, and what that one shows.
- **Nothing goes from where the user stopped reading on**, in Home or in any timeline of theirs: the place stays, and so
  does everything newer. A timeline that is open keeps what it reaches in the same way. When it is not known where the
  user stopped, no post of the account is deleted. The page says for each account since when posts stay for that reason.
- What was deleted leaves no gap behind. A gap that was there before and goes on above it stays, for its part above.
  Further down than what is left, a timeline loads older posts from the relays again, as it does today.
- "Free up space" does all of it now and makes the files smaller.

**Chosen here:**

- The limits are one choice for all accounts. Those for pictures count at once and without a question, since a picture
  loads again.
- The size of a part is about right, not exact: posts, lists and messages of an account share one file. Room in that
  file that the next posts fill is named when it is a megabyte or more.
- "Other" counts the small files of an account too: the pictures of all its drafts, also of those that were put aside, and
  what is remembered of link pages, picture sizes, addresses and of when each profile was last asked for. The pictures of
  a draft go when it is posted or deleted, or the account is removed, never with "Delete pictures", a limit or "Free up
  space". The planets and landscapes the app draws itself are in memory only, so they take no room here, and "Delete
  pictures" does not concern them.
- What a draft answers or quotes stays also when the draft could not be saved, as long as the app has its text.
- The people, hashtags and emoji the composer suggests are looked up in what is stored anyway, so they take no room but
  that of their pictures.
- A post's age counts from when it was written, not from when it was loaded: an old post somebody opened goes with the
  next clean-up, and is asked for again when it is opened again.
- "How old" is told by the clock, but never by more than the newest post stored on this device allows: a clock set
  months ahead must not make every post old.
- A day below the oldest reading place stays too, since a list opens with it.
- An end counts for posts, reposts, reactions and zaps alone. A profile, a list, a deletion or a message with one stays as
  it is. A post the user stopped reading at stays stored past its end, until they read on: when it was written says where
  the list opens. A post that an earlier version of the app stored goes only for its age.
- The daily clean-up starts half a minute after the app came to the front, but never before Home has shown its first posts.
  It works in short steps between which the timeline reads, waits again when another account is opened meanwhile, and
  stops when the app is left. What is done stays done, and the rest goes on the next time. It does not start while the
  page asks whether old posts may go.
- A store that an earlier version made keeps its size until "Free up space" writes it anew. That takes a moment in which
  the account's screens wait, and needs room on the device; when there is too little, the page says how much.

## Using little power

- **When nothing happens the app does next to nothing.** While somebody reads and no post arrives, a list looks for news
  ten times a second instead of with every frame of the display. A touch, a scroll, a pull, VoiceOver or anything that
  arrives brings every frame back at once, so nothing on the screen looks different.
- **iOS' Low Power Mode counts from the moment it is switched on**, also while the app is open, and is over as soon as it
  is off. In it the app reads from fewer relays (the numbers of "Limit relays"), an open post asks for new replies only at
  a pull, and planets and small surprises stand still. No setting of the user's is changed by it. "Data use" says that it
  is on.

**Chosen here:**

- A list slows down after about half a second in which nothing happened.
- In Low Power Mode pictures still load by themselves, and Home, Mentions and Messages get new posts as always.
- All relays are asked whether they are still there at the same moment, every two minutes, so the phone wakes once for all.

## Data use

- Settings have "Data use", beside "Storage": what went over the network today or this month, in both directions
  together, as a number, a bar and a list of its parts (relays, pictures and link pages, videos, the preview server, push
  servers), with Wi-Fi and mobile data apart.
- **Every relay has a row**, the heaviest first: its address, how many events it sent and how many of them were new to
  this device ("12,300 events, 9% new"), what was received and sent, and a thin bar for its part of all relays. A relay
  that sends a lot and little of it new brings what others bring too.
- A tap opens the relay: its events, how many were new, what was received and sent, how much on mobile data, what it is
  used for, how many times it was connected, how many times that failed or was lost, and since when it is counted.
- The numbers are of all accounts together, since accounts share relays and pictures. They stay on this device. Days
  older than 13 months go by themselves, and "Reset" deletes everything counted, after a question. There is nothing
  else to set.
- **"Measured by iOS" is what iOS itself says the app used**, for the newest day it told of: Wi-Fi, mobile data,
  processor time and time on the screen. "Earlier days" has the others. iOS tells once a day, of 24 hours that begin
  when it likes and of everything the app did, so these numbers stand apart and do not add up with the others. What it
  did not say has no row, and before its first report there is "No measurements yet". The app keeps them on this device
  and sends them to nobody.
- In Low Power Mode a line at the top says so, and what the app does less of.

**Chosen here:**

- What a relay sends and gets is counted by the size of its messages. Of a relay that compresses them on the way, the
  first 100 of a connection are compressed again on the phone, and the rest is counted by how small those got: iOS does
  not say what a connection really took. The page says that sizes are about right. Days counted before the app did this
  were counted in full.
  Pictures, link pages and the preview server are counted as the system measured them, videos as the player says.
- The pictures of a post count with the pictures as they are uploaded, whatever the server. The composer's suggestions
  cost only the pictures of the people and emoji in them, and the account's sets of emoji, once a day while the app runs.
- The page opens with "This month", whatever it showed the last time. "Preview server" and "NIP-05 and lightning addresses" have a row once there is
  something to say.
- New is what the account's store did not have. An event that comes for two accounts of this device is new for both. A
  stored profile that is asked for again counts like any other question: one that did not change is an event, but no new
  one.
- What a relay is used for is told by what it was asked and sent: one of the user's own relays, posts of and to other
  people, profiles and lists, messages, search, a remote signer, a wallet. A signer on this device is not counted, since
  nothing goes over a network.
- The numbers are kept in memory and written once a minute and when the app is left. If iOS ends the app in between,
  up to a minute is not counted, and around midnight up to a minute counts for the next day.
- A video counts when it is left, with the network used at that moment. What still comes of it while its last frame
  goes back to its place in the list counts too.
- When the last account is removed from this device, everything counted goes too.

## Tabs

- Settings have "Tabs", a list of the tabs to drag into the wanted order. It is one order for the whole app, whatever
  account is shown.
- Every tab can be moved, and none can be lost: one can make room for the button for a new post ("The compose button"),
  and is then in the menu of the account's picture. The order starts as Home, Mentions, Messages, Search, Profile.
- **A tap on the tab that is shown** goes back to the tab's first screen. There it takes the list to its top, and at the
  top back to where the reader was, with what was unread there. It is the same in every tab.
- **"Hide the tab bar while scrolling"**, on the page "Tabs" and off at first: the bar slides away while a finger, or the
  swing it gave, moves a list, and comes back once the list rests. Nothing in the list moves for it, the button for a
  new post stays where it floats, and a tap on the bar counts wherever it is on its way. Under Reduce Motion it fades.
  While VoiceOver or Switch Control runs, it stays.
- **Home's tab has a dot** while another tab is shown and posts wait above the place in Home. It has no number: Home's pill
  counts.

**Chosen here:**

- The app opens on Home wherever Home stands. A tab that comes with a later version takes its default place in an order
  made before, and one that is gone, as Settings are, leaves it.
- The bar goes for every list that stands over it: the timelines, a post's conversation, profiles, Messages, Search and
  the lists of people and posts. It waits a quarter of a second once the list rests, so that it does not come between
  two swipes. A finger that holds the list keeps it away. On an iPad, where the tabs stand at the top, it stays.
- In a timeline the way back works after the pill and the status bar as well. What came meanwhile is unread too. The place
  is forgotten once the reader scrolls on from elsewhere, and when the app ends. When its post is gone, the next older one
  takes its place.
- Messages and Search go back to the same distance from the top. They forget it in the same way, and Search with other
  words in its field too.
- The dot is there for posts by others alone, and for the timeline that Home shows, also one the user made. It stays until
  Home is shown.

### The compose button

- It is a filled circle in the accent colour with a white pencil, 56 points wide, and no larger with large text: the
  system shows it large while a finger rests on it. The end of a list keeps room for it, so that it never covers the last
  post's buttons where it stands to begin with.
- "Compose button" in the settings chooses between **Floating**, which is the default, and **In the tab bar**. It counts
  for every list and every account on this device.
- **Floating**, it stands at the bottom right until it is moved. "Move it" shows it over a sample list: dragged and let
  go, it goes to the nearer edge of the screen, at that height. It is never in the middle, where it would cover the posts,
  never under a bar, and never over the unread pill. "Put it back" returns it to the bottom right. VoiceOver moves it up,
  down and to the other edge with actions. Only there does a drag move it.
- **A drag from it, up or to the side, opens its fan**: round buttons in an arc on the free side of the screen, for photos,
  the camera, the drafts and the last draft. The one the finger slides onto grows, shows its word and is felt, and
  lifting the finger opens it. Lifted anywhere else, the fan closes and nothing happens. A tap stays "new post".
- **Held, it opens the same as a menu**, for whoever cannot drag, and VoiceOver has them as actions of the button.
- **From the right edge of the screen**, for whoever turns that on: a swipe that begins in the outermost 20 points of a
  timeline, in the lower half of the screen, opens the fan at the height of the finger. No post is swiped from that strip
  then, and the list scrolls from it as before.
- **In the tab bar**, it is the left, the middle or the right one of the five places the bar has. A tap opens the composer,
  and the tab that is shown stays. One tab makes room, Profile until another is chosen. It is then the first entry in the
  menu of the account's picture on Home, with its dot or number, and opens over Home with a way back, at the place where
  it was left as in the bar. Whatever leads to that tab leads there: a tapped notification, a link, "Requests" in
  Messages.

**Chosen here:**

- Kept is the edge and the share of the height between the pill's place and the bar below, so the place holds with
  another text size, on another phone and held sideways. At the left edge it goes no higher than at the right one.
- A banner at the bottom has the whole width, and stays on the free side of the button only where the two would meet.
- Home cannot make room: its menu leads to the tab that did. "Tabs" goes on listing that tab, with a line that says
  where it is, and remembers its place in the order.
- In the bar the button is a disc of 44 points without a word under it. Messages keep the floating one, which writes a
  message and no post.
- The room at the end of a list is the same whatever is chosen, so that choosing moves nothing in an open list.
- Whoever has the tab open that makes room finds Home in its place. Any other tab stays open when the bar changes, and
  each timeline, profile and list of posts stays where it was. Messages and Search begin at their top then, and also each
  time they are opened over Home.
- The fan has only what leads somewhere: no drafts where there are none, no camera on a device without one, and nothing
  at all on a read-only account. Photos and the camera begin with the new post a tap would open, and the camera asks for
  its permission only when it is chosen. "Drafts" are all of them, and the last one is the one written last, of any
  kind. A picture that was added, described or taken away counts as writing.
- The fan stands above the hand, which comes from below. Only near the top of the screen does it turn downwards, as far as
  it must. A finger that slips less than 16 points and is lifted was a tap. With Reduce Motion the buttons are at their
  places at once.
- In the tab bar the button has the tap alone: iOS gives a tab on the iPhone no menu and no drag. From the right edge the
  fan opens there too.
- The switch for the right edge is off at first, and is beside the button's place in the settings. It counts for Home,
  Mentions, profiles, hashtags and an opened post, the lists whose swipes are the app's own, and not for Search and
  Messages. On a phone held sideways it is the edge of the list.

## Zen mode

- "Zen mode" in the menu of Home's title leaves the posts alone on the screen: no buttons under posts, no number or dot on
  a tab, no pill for unread posts, no floating button for a new post, and the tab bar goes away while a list moves
  ("Tabs"). It holds for every list and every account on this device.
- The same entry ends it, and is ticked as long as it lasts. It goes on when the app is opened again.
- **It writes over nothing that was chosen.** "Display", "Tabs" and "Compose button" keep what is set there and can be
  changed meanwhile: it counts once Zen mode ends. The two pages whose choices do not show then say so.
- **What is urgent still shows**: a signer that waits, a relay that asks who is reading, a problem, and "Not sent", on the
  post, at the bottom of the list and as the number on the account's picture.
- What the buttons under a post do is in the menu of a long press and in the swipes, as where they are hidden ("A post in a
  list"). An opened post has its buttons. A tap on the status bar or on Home's tab goes to the top as always, and the post
  being read stays where it is when Zen mode begins or ends.

**Chosen here:** a button for a new post that stands in the tab bar stays there, since a bar without it would be another
bar, and everything in it would be made anew. So does "New message" in Messages, which has no other way to write to
somebody new. What a pull brought is said as always: somebody asked. The number on the app's icon is for when the app is
left, and stays.

## Language

- The app speaks English and Japanese, all of it: every screen, what goes wrong, and what VoiceOver says. Dates, numbers,
  sizes, lists and times are written the way of the language and region.
- It follows the language iOS has for the app. "Language" in Settings says which one that is, and leads to the app's page
  in the iPhone's settings, where another one is chosen.
- What people wrote, names, addresses and what relays say stay as they are.
- [localisation.md](localisation.md) says how the Japanese should sound, and which word stands for what.

**Chosen here:** the technical words of "Relay diagnostics", such as AUTH and the numbers of event kinds, are the same in
both languages. What the app writes into signed events for a server or a signer to read, such as what an upload is for,
stays English. iOS shows the choice of a language on the app's page only when the iPhone has more than one language in
its list; with another one than these two, the app speaks English.

## Icon and colour

- The app's icon is a ringed planet in large pixels, a relative of the planets that stand for people without a picture. It
  is drawn for a light, a dark, a clear and a tinted home screen, and iOS picks the one that fits.
- "App icon" in Settings shows six to choose from, each with its name: that one, a striped planet, an A with a ring, a
  comet, a sunrise and a speech bubble with a ring. The one in use has a check, and a tap on another one changes it. iOS
  says so itself. It is one choice for the whole app, whatever account is shown.
- The app's own colour is the icon's violet, unless another one is chosen under "Display": links, people's names in a
  text, what can be tapped, what is chosen, and the filled buttons. Each of the five is a dark one on light screens and
  a light one on dark screens, readable as text on all of them. The choice counts at once in the whole app: in an open
  sheet, for the planet that turns, for the start and for the drawings of a pull.

**Chosen here:** what has a meaning of its own keeps its colour: green for a repost, orange for a zap and for a warning,
pink for a like, red for what went wrong and for what deletes, and the system's green for switches. The signs of the
swipes have the app's colour, but for the one that reposts, the one that reacts and the one that zaps. A filled button
has a deeper colour on dark screens than a text, so that the words on it can be read. The bars of "Storage" and "Data
use" begin with the violet whichever colour is chosen; the others in them were picked so that every two can be told
apart, by people who see few colours too, and every part has its name and its size below the bar. The planet that turns
while something loads is the one of the app's own icon, whichever icon was chosen. The app that is built for working on
the code is called "Astrenza Dev" and has the same planet in other colours, so that it stands beside the one for every
day.

### Letters, colours and sheets

- **No text is smaller than 11 points** at the usual text size, and none shrinks below it to fit: a line with no room is
  cut. Numbers in a small place, as in the ring of a sent post, are short instead.
- **What is said beside something else is a grey that can be read**, darker than the system's on light screens and lighter
  on dark ones. Words in a colour, as an error or a warning, have a darker one than the signs beside them, and with iOS'
  "Increase Contrast" all of them stand out more. No colour says something alone: a sign or a word says it too.
- **What can be tapped is at least 44 points high where it stands alone**, 32 where several stand beside each other, and
  28 within a post.
- **"Done" stands at the right on every sheet that only shows**, the settings and the drafts too; there "Edit" is at the
  left, and while something is edited "Done" ends that first. A sheet that does something has "Cancel" at the left and
  what it does at the right.
- **There are four kinds of button and no more.** The main one is what the screen is there for: white words on the app's
  deeper colour (Post, Save, Zap, Follow, the one that opens an account). A quiet one has words in the app's colour, or
  a grey capsule where it stands beside others. One that takes something away is red. A sign stands in a bar or over a
  picture, where it is white on a dark ground. Each looks the same everywhere, also while it is pressed and while it is
  off. What iOS draws, as the buttons in a bar, menus, questions and the rows of a form, stays as iOS has it.
- **Something is taken off a list as iOS does it**: a swipe to the left and "Delete", or "Edit", which shows a minus at
  every row. No list shows a minus at rest. So it is with the account's relays and the bootstrap relays, the mutes, the
  people on a list and those whose new posts are told, and the relays and people of a timeline. "Save" and "Revert" of
  the relays stay as they are.
- **"Undo" stands at the bottom for six seconds** after a mute was lifted and after somebody was taken off a list,
  in place of a question before it. It puts back exactly what was there: a mute until when it was and paused if it was,
  the person in their place on the list, which is written again on top of its newest version, whatever another app
  changed meanwhile. Nothing is sent when it is not used. It goes with the next change of that kind. With VoiceOver on it
  has no end of its own: it is read out, the next touch is on it, and it goes when that moves on.
- **The same thing looks the same everywhere**: a banner at the bottom, a few words over a list, a row that loads, a card,
  what went wrong, and a list with nothing in it. A banner says its whole sentence, however large the text is.

**Chosen here:** an empty list says "No … yet" when it fills in time and "No … found" when it was looked for. What went
wrong has a triangle, what was typed and is refused an octagon, what was not sent a circle. [design-system.md](design-system.md)
has the measures and when to use what. On a page that has more than the one list, "Edit" stands in the heading of that
list, since the bar has "Save" and "Revert" already. "Edit timelines" and the order of the tabs are there for nothing
else, so they show their signs at once, and an account in the settings keeps its minus, which asks first. "Show again" of
a hidden post has no "Undo": the post's menu hides it again.

## After the first release

In this order unless daily use says otherwise. Each starts from a short look at what the owner wants then.

1. **Writing**, above. All of it is there.
2. **Search, hashtags and tabs the user can reorder**, above.
3. **Direct messages** (NIP-17), above, with a key or a remote signer: done but for files and reactions. **Zaps** (NIP-57,
   NIP-47), above: done.
4. **Conditions for timelines**, and timelines from lists, relays and own filters, see "Timelines" and "Lists": done. Left
   are columns: the same timelines, several beside each other where the screen is wide enough for them, on an iPad or an
   unfolded iPhone. A phone goes on showing one, with the menu in Home's title. Also left: reading the private part of
   the account's own lists, and lists of hashtags and of relays.
5. **A preview server the user can host**, see "Preview server": pictures, their shapes and link cards come through it.
   Done; what was decided for later is under "More from the preview server" below.
6. **The drawn avatar and header image as one's own:** a button in the profile editor uploads them as they are. The
   header image then has more kinds to choose from, the planet from a low orbit and its star system among them, and a dice
   for another place.
7. **A new account made in the app**, with its key shown once to be kept. Today an account has to exist already.
8. **Locking the app** with Face ID.
9. **Pictures for videos from the preview server**, for the many videos whose post brings none.
10. **Ideas to research first:** Negentropy (NIP-77) for more than the daily look, and COUNT (NIP-45) to sync faster,
    with nostrwire, a library in Rust, as a reference to read and not to link; and a model on the device that judges
    spam, such as Laya or OpenJev, only if the rules under "Search and hashtags" are not enough.

### More from the preview server

Decided by the owner up to 2026-12-24: what stays as it is, and what may come. What there is, see "Preview server".

- Direct from the phone stay: the original in full screen, uploads, the check of NIP-05 addresses, zap addresses and
  relays.
- Whoever runs the server chooses who may use it: only themself, people they name (until a date, if they like), people
  they follow, or everybody. Paying may come later, on the server's own web page and never from the app.
- Several accounts on one phone each sign in for themselves. One may later use another's sign-in, if the user says so.
- The server is a program of its own, in Go, in a container that is easy to start on a hosting service with one click. It
  takes the place of two that exist, imagor for pictures and summaly for link previews, which together do most of this.
  The app asks it for few things only: a picture, a link's preview, how much it sent, and what is known of a picture.
- Bluesky does it otherwise: there the author's app fetches the link preview and writes it and the picture's shape into
  the post, so readers ask nobody. No NIP says how to write a preview into a post. For the pictures it uploads the app
  writes their shape and blurhash (NIP-92).

Not in v1: several timelines beside each other, long-form posts, communities, comments (kind 1111) and picture posts
(kind 20) as rows of a list or among the replies to a post, generic reposts (kind 16) as rows.
