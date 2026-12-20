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

## Why it is slow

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

### B. List pieces

After the rows have been opened once, keep them as sealed bundles of a few thousand, as search keeps its
cards in pieces (`lean/Vault/Search.lean`, `openPiece`): one open for the bundle, not one for each row.
The next start opens the bundle for the newest rows and only the journal lines written after it.

- The bundle holds the envelopes as they are, not folded.
- It names the journal offset it covers; one that does not open or does not match is ignored and made
  again. The journal stays the truth.
- To decide when B is planned in detail: whether the bundle stays on the device, sealed with a key in
  the Keychain that goes at lock and sign out, or goes to the vault as search's pieces do, so that a new
  device starts from it too.

### Also worth doing, small

- **Make the key once.** `ck_hpke_open` rebuilds the private key from its 32 bytes at every call; a handle
  made once for each epoch halves the curve work for A's background thread and for every sync.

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
