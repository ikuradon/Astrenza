# 0010: The preview server is signed in to with a key of the phone, and its copies are files of their own

Status: accepted (docs/spec.md, "Preview server").
Date: 2026-12-24.

## The sign-in

The server hands pictures only to people it knows, and a timeline asks it hundreds of times a day. The account's signer
may be another device that shows every request, so it is asked once and never for a picture.

- **The phone has a key of its own** for each account and server (`MediaServerSignIn`), made when the address is typed.
- **The grant:** the account signs once, by a tap, that this key may use this server. It is dated ten years ahead, so
  no renewal can fail in the middle of reading. A server that is open or lists the phone's key needs none.
- **The pass:** the phone's key signs that it may be asked for a day. A new one is made when less than half a day is
  left, or once when the server says that it ended, with the time of the server's `Date`: a wrong clock on the phone
  does not lock its owner out.
- The Keychain keeps its items when the app is deleted. What it still has for a server that is typed anew is the phone's
  key, which the server may list. The grant is dropped, since it would name the account before the tap.
- The key and the grant are one Keychain item on this device only. They go with the account and with Disconnect. The
  pass is in memory. The types print nothing of what they hold, and `PublicHTTPSLoader.ask` follows no redirect, so the
  headers reach the host that was typed or nobody.
- **One `PictureRoute` for each account that is open** holds its sign-in. Whoever loads a picture names the route, so
  there is no current sign-in that a switch of accounts could mix up. The route has no way to a signer: it hands out
  the draft of the grant and takes what the tap had signed.

Three silences in a row, one answer that says trouble, or a limit end the asking for a minute (a limit up to an hour).
Then a single picture tries, and the others do without the server until that one was answered. One that scrolls past
before it was answered leaves the try to the next. After a refusal it is asked again after a day, or when the settings
are. In between only a tap on a picture gets through, and only where the picture's own site may not be asked.

The server's status is good also when the day's amount is used up or pictures alone fail, and so is its answer for a
page it still knows. So these end a silence and a refusal. When the server said for a picture that it hands over nothing
now, only a picture that comes ends that. When it said so for a page, a page that comes does, too: where every picture
is on the device, none may be asked for in hours.

### Why not

- **A signature of the account for each day or each server's token:** a remote signer asks its user every time, and
  pictures wait for a device that may be off.
- **A password or a token the server gives out:** the server would have to keep it, and a copy of it works from
  anywhere for as long as it lives. A stolen pass ends within a day and works on one server.
- **One key of the phone for all servers and accounts:** two servers, or one server for two accounts, could tell that
  it is the same phone.

## Two kinds of files on disk

The picture cache kept originals under a hash of their address and drew every size from them. From the server come
copies that are smaller than the original and worse.

- A copy is a file of its own beside the original's (the same name with `.small`). It begins with **the original's size
  in pixels**, which the server sends, and the longer side it was asked with. Every box is laid out by the original's
  size, never by the copy's: a copy's sides are rounded, and a row would change its height with it (TL-1).
- A copy serves every use that needs no more pixels than it has. A larger use asks again, and the larger copy takes its
  place. An original that arrives takes the place of any copy.
- Both are found by the original's address. So a picture that is on the device is shown whatever happens to the server,
  the settings or the network, and nobody is asked for it. The strength is not part of the name: a copy made for
  mobile data stays on Wi-Fi. The full screen loads the original.

### Why not

- **The copy as if it were the original:** the full screen and a larger use would find it and never load better.
- **One file for each size and strength:** the same picture up to thirty times, and each change of a setting would load
  everything again.

## Link previews

- `LinkPreviewLoader` asks by the same route as the pictures, in the same order and with the same pauses
  (`PictureRoute.sources(tapped:)`): the server first, then on Wi-Fi or after a tap the page's own site. Before a site
  is asked the route is asked again (`stillAsksSite(tapped:)`), for pictures too: a phone that leaves the Wi-Fi loses
  the server's answer by that, and would go on to the site on mobile data.
- **The server tells "names nothing" from "could not be read"**, since a site that refuses servers often lets a phone in.
  The first is remembered like a page the phone read. The second is kept in memory only, for as long as the server says
  the same again, so that a list on mobile data does not ask it in vain.
- What it says of a page goes through the same cleaning as a page's own words (`LinkPreview.readElsewhere`). The size of
  the card's picture is the original's, so the card has its shape before the picture came.
- `published` is the day an article is from, in the words of its page (`article:published_time`): the phone reads it as
  it reads a page's own (`PageDate`). A server that does not send it yet gives cards without a date.
- The card names the link's own host and not the one where the server ended (the answer has both): the tap opens the
  link, and a site can send a server to a good name and the reader elsewhere.

## Facts ahead

What the server knows of a picture, its size and blurhash, reaches the rows as results of the resolvers like all else
(`ResolveResult.facts`): a new size is a declared change of the row's layout, held while the list decelerates.

- **One question for many** (`ResolveJob.facts`): at rest, for the rows on screen and two screens around them, 50
  pictures at most, one question at a time. The rows name the pictures (`HomeResolveWindow.unknownPictures`): those they
  will load and whose size or blurhash neither the post, the page nor the memory has. What is on the device is left out.
- The server answers after 300 ms with what it knows by then and fetches the rest meanwhile. What it left out is not
  asked again for five minutes, since the picture itself is on its way: a copy's headers have the same facts.
- **It never decides about the pictures.** It is not asked where the server may not be asked or is left alone. An answer
  that fails ends only these questions for a while, an hour where an older server has no such call.
- What the post says goes first, for a card's picture what its page says. The first size and the first blurhash count as
  long as a list is there. The memory (`HomeLinkMemory`) takes the newest, for the lists after it.

### Why not

- **With the post, before it is shown:** a post would wait for a server.
- **Asking the sites for the first bytes of a picture:** each would see this phone for a row that may never be reached,
  and on mobile data it costs what waiting for a tap saves.

## In the app

- **The session owns the route** (`MediaServerModel`, one for each `AccountSession`) and closes it when the account is
  left. Lists get it with their resolvers, sheets and the full screen by the environment (`pictureRoute`). The account
  menu shows the pictures of other accounts: each is loaded by a route made for its own account.
- **"Mobile data" and "pictures wait for a tap" are two things** since then (`ResolveNetwork`). Notes ask the first,
  pictures and link pages the second. The session tells its sync both, again whenever the route says that one changed, and
  every list hears it there.
- With the server, a box on mobile data offers its load only once the picture failed. So `ResolverDisplay` remembers
  which pictures failed, for each use, and which pages; the buttons have their places, as before, and change no height.
- **The one line** (`MediaServerModel.trouble`) comes from the route's state, not from the requests, so a hundred
  pictures that fail are one line. A list with nothing left to load asks nobody, so the model asks once itself before it
  says that a server still fails: for the last picture again, or without one the last page, since a good status does not
  say it.

### Why not

- **A route for the whole app that changes with the account shown:** a load that began before a switch would end with the
  next account's sign-in.
- **An alert when the server fails:** pictures go on without it, and the user may be able to do nothing about it.
