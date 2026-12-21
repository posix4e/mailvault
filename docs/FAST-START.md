# Starting fast: the plan for LST-21

(This plan builds on `docs/SPEC.md` and `docs/APP.md`. Code was read at `origin/main` 0ca1d54. Nothing here
is built yet.)

## What was measured

TestFlight 0.3.0 build 161 on the owner's Mac, 20 December 2026, two launches:

- One thread at full use for about 43 seconds of processor time before the app went quiet. Memory peaked
  at 718 MB.
- Of that thread's time: 52% in Apple's elliptic-curve code, 38% in the app's own compiled code, 6% in
  allocation.
- About half of the elliptic-curve time was working out the public key from the private key again, once
  for every row opened.

Not measured: the same vault on a build made with Clang, and how many lines the owner's journal holds
against how many messages. Build 161 was compiled with lean-silicon, so the 38% may be larger than it
would be otherwise.

## What a test with real sealing showed afterwards

`app-tests/Load.lean` now makes 600 really sealed messages with three journal lines each and starts from
them (20 December 2026, this Mac, built with the usual toolchain):

- the first start, opening 60: 23 ms;
- the other 540, each once: 95 ms, so about 0.18 ms for an open;
- the next start, from the one sealed file, opening none: 7 ms.

At that rate 3,000 rows are about half a second, even at ten lines each about five. **Opening the held
rows does not explain 43 seconds.** Something else that starts with the app opens on the order of a
hundred thousand sealed things, or the installed build is far slower at each one. Not yet known which.
What also runs after a start and opens sealed things one at a time, from reading the code:

- `tidyIndex` (`app/App/Perform.lean`): its "once in an hour" is kept in memory, so it runs at every
  start; up to ten rounds, each opening a page of loose search cards one by one.
- the first sync after the start, and All mail by sender's counts over the newest 25,000 cards;
- sender rulings and drafts in the journal.

So what follows makes the list show at once and takes the rows out of the start, which LST-21 asks for,
but the busy 43 seconds are still to be found.

## What the start log said on the owner's Mac

Build 163, 20 December 2026, started from a shell:

```
33 rows kept from before: 0 ms, 0
35970 journal read, rows held: 35937 ms, 3279
35970 rows left to open afterwards: 0 ms, 3219
35970 senders ruled on, opened: 0 ms, 112
35970 drafts, opened: 0 ms, 5
36834 rows opened afterwards: 859 ms, 3219
38337 job sync: 2364 ms
38517 search cards put together: 169 ms, 0
```

The 36 seconds are inside `load`, before any row beyond the first 60 is opened. The 3,219 other rows took
0.9 seconds, and the search cards were not it. `load` opened the senders ruled on at **every** journal
line that holds them, and such a line, with all 112 sealed senders, is written again at each sync
(`app/App/Perform.lean`, where "rulings" is appended); it opened every line of every draft too. Now only
the last line of the senders and the last of each draft is opened. A test with 200 such lines of 50
senders takes 36 ms.

Not yet confirmed on the owner's Mac: how many such lines their journal has. The log now counts them.

## Why the rows were slow to show

1. **Every start opens every kept row again.** `load` (`app/App/Perform.lean:232`) reads the journal,
   decides which messages to keep without opening them (the newest 3,000, `KEEP` in
   `app/App/Store.lean:432`, plus whatever a list or a waiting action needs), then calls `Held.line` on
   every remaining line. Each row line is one HPKE open (`Row.ofItem?`, `app/App/Store.lean:110`).
2. **A message is opened once for each of its lines.** The journal is append-only and tidied only when
   it passes twice the kept rows plus 500 with nothing acknowledged since
   (`app/App/Perform.lean:260`). Until then a message with ten lines costs ten opens.
3. **Each open rebuilds the key.** `ck_hpke_open` (`libs/cryptokit/native/CryptoKitBridge.swift:102`)
   makes the private key from its 32 bytes on every call, which costs a second scalar multiplication.
4. **Nothing opened is kept.** What a start opens is thrown away when the app ends.

## The change

Decided with the owner on 20 December 2026: open only what is on the screen first, then list pieces.
The search cards cannot draw a list as they are: the vault folds them (lower case, no accents, no
punctuation) so that they can be compared, and they lack what a row needs to be answered.

### A. Open the first screen, and the rest afterwards (this pull request)

`load` reads every line without opening anything, keeps each message's last word from the vault, opens
the Inbox's first 60 rows (`FIRST`), and hands back the rest unopened. `openLater` opens those on a
thread of its own, 100 at a time, in the Inbox's order and then newest first, and posts them
(`Host.opened`). A row that waits has `later := true` and shows as on its way, not as damaged.

- No message is opened more than once at a start, however many lines the journal has for it.
- The thread stops when the device is locked or signed out, and a locked device takes in nothing it
  posts (KEY-08).
- Nothing is judged for junk until all are opened: who the owner has written to is read from the rows.
- A row that changed or went while it waited is left as it is.
- Lists that need every row (All mail by sender, the Sent list's people) fill in as the rows arrive.

What this does not do: the whole of the opening still happens, one row at a time, after the list is up.
The device is busy in the background for as long as before; it no longer waits for it.

### B. What was opened, kept in one sealed file (built)

`rows`, beside the journal: every held message's envelope and findings as they were opened, each beside
its sealed text as the vault gave it, packed and sealed once (AES-256-GCM) with a key made by HKDF from
this device's own key. A start reads that one file (`readOpened`), and a message whose sealed text is in
it is not opened again. `openRest` writes it after it has opened what was missing.

- The envelopes are kept as they are, not folded.
- No new key is stored: the file's key is nowhere but in the device's key, which leaves the Keychain at
  lock and sign out, so a locked device cannot read the file (KEY-08). Sign out removes the folder.
- The journal stays the truth. A file that does not open, or lacks a message, only means that message
  is opened as before. Mail that came since the file was written is opened after the list is up, and
  the file is written again.
- Only held messages are written: what has left the device leaves the file.
- It stays on the device. Giving it to the vault, so that a new device starts from it, is not done.

### Also worth doing, small

- **Make the key once.** `ck_hpke_open` rebuilds the private key from its 32 bytes at every call; a handle
  made once for each epoch halves the curve work for A's background thread and for every sync.

## Build 165 on the owner's Mac, 21 December 2026

After #8 (the senders ruled on and each draft opened once, from their last line):

```
rows kept from before: 184 ms, 3587
journal read: 3154 ms, 44879
journal lines of senders ruled on: 0 ms, 4060
journal lines of drafts: 0 ms, 392
journal read, rows held: 3415 ms, 3307
senders ruled on, opened: 112
drafts, opened: 5
```

The list is ready about 3.6 seconds after launch, against 36 to 38 seconds on build 163. Processor time
for the whole start fell from about 43 seconds to 4.5. That confirms the cause: 4,060 lines of senders
ruled on, each opened at every start.

What is left is the journal itself: 44,879 lines for 3,307 messages, and 3.15 of the 3.4 seconds is
reading and parsing them. The journal was written again without its dead lines only when no answer of
the vault's was in it, because a message's marks after an answer lived in the answer's line. A journal
in use always has one, so it was never tidied.

### C. A tidied journal says each message's marks itself (this pull request)

`Row.itemNow` writes a message's line with its marks as they are held, so the answers can go with the
other dead lines. A start now tidies whenever the journal is more than twice its messages and 500 lines,
unless a line was added while it was read. The first start after the update still reads the long
journal; the one after it reads about 3,400 lines. `loadtest` shows it with a journal that has an answer
and a waiting action in it. Not yet measured on the owner's Mac.

## How LST-21 is shown

- A journey on the Simulator: unlock, end the app, start it again with a journal of 3,000 messages at ten
  lines each, and the Inbox's first row is on the screen within 2 seconds, offline.
- `scripts/mac-check` times the same on the Mac's build.
- A test that counts opens through the bridge at start, so a later change that opens everything again
  fails without a stopwatch.

## Still to decide

- **The 2 seconds.** It is a first figure. A journey on a loaded CI machine may need its own allowance.
- **Whether lean-silicon builds meet it.** A takes the opens out of the start on either compiler; reading
  and parsing the journal is then what is left to compare.
- **Sender rulings and drafts** are still opened before the list shows. If the owner has many, they are
  next.
