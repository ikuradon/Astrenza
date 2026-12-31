# 0018: Doing nothing when nothing happens: resting frames, pings together, Low Power Mode, and what iOS measured

Status: accepted (docs/spec.md, "Using little power" and "Data use").
Date: 2026-12-31.

A list on the screen ran its source in every frame of the display, 60 to 120 times a second, also while somebody read
one post for a minute and nothing came. Every relay had a ping of its own, each at a time of its own. This is what the
app leaves out now, and how it learns what the rest costs.

## Frames that rest

`FrameRest` counts the ticks of a list's source that found nothing to do while the list stood still. After 30 of them
the display link goes down to about ten frames a second; anything that happens wakes it.

- **Slow, not stopped.** A tick is what applies batches and lets go of what a momentum held (TL-1). With a link that
  stops, everything that can give a tick something to do has to say so, now and in every later change, and one that is
  forgotten leaves posts unseen for good. At ten frames a second one that is forgotten waits a tenth of a second.
- **No change of what a tick does.** It polls the hold and applies in one go, at any rate, so nothing about where rows
  are placed depends on how often it runs. It runs at full speed as long as anything moves the list or is left to end:
  `CollectionTimelineController.isAtRest` names the momentum and the closing hold (`MomentumLatch.isHolding`), a running
  scroll animation, the band of a pull, a refresh, a rebuild that waits and a move of the user's that has not ended.
- **What wakes it.** In the source everything that a tick would take up (batches, a jump, a restore, a pull, a gap, the
  growth hold, the end row). In the list a finger that comes down (`TimelineCollectionView.hitTest`: no recogniser of
  our own beside UIKit's, and it is asked before the scroll view knows of the touch), every change of the offset
  (`scrollViewDidScroll`: a drag, the keyboard, VoiceOver's three fingers, the status bar, a jump) and every layout.
- **A new display link at a wake.** One whose rate is raised still has its next frame where the slow rate put it, up to
  a tenth of a second away. A new one ticks with the next frame.
- **The unread posts are counted when they can have changed:** the posts, the reader's place, the range shown. Before,
  each tick counted them all.
- The link that measures rows ahead of a scroll (`+Prefetch`) rests by the same rule, on its own count.

A minute at rest on Home with 1,000 unread synthetic posts took 19.3 to 20.4 s of processor time in the simulator
before and 0.9 to 1.1 s after; with the same posts all read, 5.1 to 5.6 s before and 0.9 to 1.0 s after. A debug build
in a simulator says nothing of a phone's battery, only that the work is gone.

## Pings together

`ConnectionConfig.pingInterval` (120 s, decision 0002) stays, but a ping goes out at the next whole multiple of it on
one clock for the whole process (`SystemMonotonicClock`), not 120 s after the connection opened. So all relays of all
accounts are asked at one moment, and the radio and the processor wake once in two minutes and not once for each of up
to 60 connections. The first ping of a connection comes after less than 120 s, never later. What asks a socket that may
be dead at once is as it was. A question or a sign of life does not put a ping off, or the beat would be lost again.

So a ping may now come right after a connection opened, while the relay sends all the missed posts, and its answer
stands behind them. A relay from which anything came within the 15 seconds after a ping is alive, answer or not, and is
pinged again at the next beat.

## Low Power Mode

`LowPower` follows it while the app runs, and `Sync` reads it through its environment as it did for the daily look.
Nothing is written into a setting, so nothing has to be put back.

- **Relays:** it counts as Low Data Mode does (`NetworkBudget.isSmall`): the numbers of "Limit relays", 20 and 8 on
  mobile data. A change of network settles for a minute first, this does not: the user did it.
- **An open post** asks for nothing by the clock. A pull asks.
- **Stillness:** `Stillness.isOn` is "Reduce Motion" or Low Power Mode. It is asked by what moves only to please: the
  planets, the drawings of a pull, the small surprises, the start screen. A scroll to a place or a picture that goes
  back to its post tells the user something and goes by "Reduce Motion" alone.
- **Not:** pictures wait for no tap, and Home, Mentions and Messages go on as they are. Somebody with 20 percent left
  still wants to read. What is added later and costs much by itself, such as pictures of videos made on the phone, asks
  `LowPower` first.

## What went over the network, compressed

Many relays agree on compressing messages (RFC 7692), which iOS always offers. It hands over the unpacked text and says
the packed size nowhere, so "Data use" counted 1.4 to 2.5 times too much there.

`WireSize` packs the first 100 messages of a connection with the system's zlib as the relay did, message after message
in each direction, and counts the later ones by how small those got. What the relay agreed to is in its answer to the
upgrade.

- **On made-up posts** the sum is 9 percent off at most, and nearly exact when the relay packs every message alone. No
  real relay was measured. The page says that sizes are about right.
- **Not all messages:** packing them all costs power, for a number.
- **Not the bytes of the socket:** URLSession has none. A WebSocket of our own over Network.framework would, and would
  have to do everything again that URLSession does.
- Days counted before this were counted in full and stay as they are.

## Measured by iOS

`PhoneReports` listens to MetricKit's daily report, takes the processor time, the time on the screen and what went over
Wi-Fi and mobile data, and `DataUseLog` keeps them beside the app's own count, for 13 months, on this device. Nothing
else of a report is kept, and nobody gets it.

- **Its own numbers, never mixed with ours.** iOS counts 24 hours that begin when it likes, and everything the app did.
  A value a report leaves out has no row: that is not zero.
- The longest stretch of a report is its day. States of our own, by which a report could be divided, are not set.
- The simulator gets no reports. A made-up one in iOS' own JSON form is read in a test, since a report has no other way
  to be made.
