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

Four steps, each its own pull request, in this order. The first two are small and help at once.

### 1. Open only a message's last line

In `load`, before the second pass, keep for each message id only its last row line. Marks acknowledged in
later lines still apply, as `tidied` already works out.

- Files: `app/App/Perform.lean`, a test beside the journal's tests in `app-tests`.
- Done when: a journal with ten lines for one message does one open for it, and the held rows are the
  same as before.

### 2. Make the key once

Hold the private key behind a handle made once per ring epoch, and pass the handle to open.

- Files: `libs/cryptokit/native/CryptoKitBridge.swift`, `libs/cryptokit/CryptoKit.lean`, and both
  bridges (`native/cryptokit_lean.c`; `native/CryptoKitLeanBridge.lean` is on the
  `testflight/lean-silicon` branch only).
- Done when: the RFC 9180 vectors still pass and opening 1,000 rows does 1,000 scalar multiplications,
  not 2,000.

### 3. Keep what was opened, sealed once

After a start has opened its rows, write them as one file sealed with a 256-bit key that lives in the
Keychain beside the device key (AES-GCM, already in the bridge as `ck_aes_seal`). The next start opens
that one file and then only the journal lines written after it.

- The file names the journal offset it covers. A file that does not open, or does not match, is ignored
  and written again: the journal stays the truth.
- Lock and sign out remove the file's key with the rest (KEY-08, KEY-09). A locked device shows nothing.
- It is left out of backups, as the journal is.
- Who can read what does not change: a device that is unlocked already holds the key that opens every
  row.

- Files: `app/App/Perform.lean`, `app/App/Store.lean`, `docs/APP.md`.
- Done when: a second start does one symmetric open and no HPKE opens for rows it already had.

### 4. Open the rest when it is looked at

Hold only the rows a list is showing, and open others as scrolling, search or an action reaches them.
This is the largest step and changes how `Held` is kept; it is planned in detail only after step 3 is
measured, because step 3 may be enough.

## How LST-21 is shown

- A journey on the Simulator: unlock, end the app, start it again with a journal of 3,000 messages at ten
  lines each, and the Inbox's first row is on the screen within 2 seconds, offline.
- `scripts/mac-check` times the same on the Mac's build.
- A test that counts opens through the bridge at start, so a later change that opens everything again
  fails without a stopwatch.

## Still to decide

- **The 2 seconds.** It is a first figure. A journey on a loaded CI machine may need its own allowance.
- **Whether lean-silicon builds meet it.** Steps 1 to 3 remove most of the opens on either compiler; the
  app's own 38% is then what is left to compare.
