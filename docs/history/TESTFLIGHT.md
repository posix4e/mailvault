# Get MailVault v3 onto TestFlight

(The design stays in `docs/history/PLAN.md`. This plan is what happens next.)

## Context

v3 has a spec and almost no code: about 215 lines, and 0 of 192 spec entries proven. You want it on TestFlight. That means building the vault (phase 2, 32 entries) and the app (phase 3, 50 entries), then shipping them.

## Your decisions

| Question | Decision | What follows |
|---|---|---|
| Which app | v3 **replaces** today's app | Same app ID. v3 keeps its own folder and keys, so reinstalling v1 brings v1 back as it was |
| What mail | **None until you import** | v3 opens on an empty Inbox that says how to start the import |
| How much | **All of the app phase** | 82 spec entries before the first build |

**v3 will not install itself.** TestFlight updates apps automatically to the highest version. So v3 goes out as `0.0.x`, below the current 0.2 release, and you choose it from the version list.

## What you'll have

An iPhone and iPad app, and a Mac app with a menu bar icon that starts at login. They unlock a new, empty v3 vault, show mail formatted, and do done, snooze, keep, to read and "Done all", each with Undo. They also work offline, send notifications, lock, sign out and revoke devices.

**Not in it yet:** search and sending (phase 4), and Gmail, calendar, boxes and junk (phase 5). Until those exist, v3 is for trying, not for living in.

## Steps

### 1. Save and settle the spec
- Commit the v3 folder and the walking spec. Nothing this month is in git yet.
- Add two entries: background work never blocks a device from syncing, and an empty vault says how to import.
- Give "A day with the mail" its spec IDs. Split out the steps that belong to phases 4 and 5.

### 2. The vault (`src/`, `libs/cryptokit`, `lean/`)
- `libs/cryptokit`: one Swift file with a C interface, called from Lean, tested against the published RFC 9180 vectors. **First check:** that it runs inside a LeanNative app, through the manifest's `swiftSources`. The sealing design depends on it. *Done on 2026-12-16 in a Simulator and on the Mac ([SPIKES.md](SPIKES.md)); a phone and a signed release are still to be shown.*
- Server: one `derive/` module, sealing, ingest, the numbered change log, actions safe to repeat, expiry, devices, and the growing wait after wrong passphrases.
- `mvault` on your Mac: set up, recovery kit, devices, read and act.

### 3. What LeanNative lacks, each its own pull request
- A view for formatted mail: no scripts, no network, remote images only when asked. *LeanNative/leannative#130, open.*
  The HTML and the pictures sent inside it are handed to the shell once (`document.put`, by an id) and kept in memory only: in the view tree they would be sent again at each update, and in a file they would be mail stored unsealed. The element names the id, whether remote images may load, and what a tapped link does (an event with the address; nothing opens by itself). The base is LeanNative's `page`, which has scripts off and blocks every load. Held to a server that records every request, expecting none.
- Start at login, a menu bar icon, and closing and reopening the window. *LeanNative/leannative#131, open.*
- A Mac lane in `ios-release.yml`, with the sandbox entitlement. *LeanNative/leannative#134, open. A dry run has signed and exported the Mac build; nothing was uploaded.*
- A manifest with no capability prints a shell that does not compile: LeanNative/leannative#129, open.
- The test driver's half-height sheets: a local LeanNative branch, unproven: the new driver has never run. In this order:
  1. Compare old and new drivers on real top bars, bottom toolbars, the keyboard's Done bar and iOS 26's floating tab bar. The rule that a bar cuts a side only within a quarter of the area's height from that edge was its author's own choice.
  2. Run native-demo's journeys and UI tests with the new driver, and write `JOURNEYS_SPEC.md` from that run in place of the hand-edited one.
  3. Reword the commit's "Unfinished" title, then open the pull request.

### 4. The app (`app/`)
- Enrol, lists, reading, actions, the offline queue, settings and notifications.
- Laid out for phone, iPad and Mac.
- "Empty until import" is a real screen, not an error.
- Undo stays in sight wherever the list is scrolled (ACT-02). In v1 it is at the top of the list: after Done on a message far down, or a reply to one, it cannot be seen. The journey on v3 asks for it without scrolling.

### 5. A home for real mail
- A Worker named `mailvault-v3` with its own database and bucket. v1 keeps the name `mailvault`, your mail routing and its own stores. `scripts/guard-config.mjs` already fails if v3 binds v1's.
- Cloudflare sign-in in front of it, with only your address allowed.

### 6. Ship
- The journeys pass on iPhone and iPad Simulators, each against a throwaway vault.
- iPhone and iPad build first. **The Mac build goes last and only on your word**, because it may take over from the MailVault running on your Mac.

### 7. Your import (phase 6, moved up)
- `mvault import`, which you start on your Mac. It reads v1 and never changes it, newest mail first. It can stop and resume, and running it again picks up what has arrived since.
- It opens and reseals each message on your Mac, so only sealed mail is uploaded.
- For a large mailbox that is tens of gigabytes each way. I'd start with the last 90 days.

## Only you can do

1. **Cloudflare:** add the sign-in rule for `mailvault-v3`. I'll give you the exact values.
2. **Notifications:** store Apple's push key on the new Worker, as v1 has it. I never see it. The app ID itself looks ready: the v1 push build was signed with push.
3. **Setup:** run `mvault setup`, then keep the passphrase and the printed recovery kit.
4. **Merges:** approve the LeanNative pull requests.

## The open issues

| Issue | State | To close it |
|---|---|---|
| English UI tests | Looks finished: merged on December 13 | Check its "done when" list, then close |
| An earlier review's findings | Its comments say all are fixed or decided | Check each on main, then close |
| Secrets that pull requests can reach | Open | Move the deployment secrets into a protected environment that only `main` can use. GitHub never shows a secret again, so they are entered again there |

## What approving this plan allows

- Commits and pushes to `v3` and the walking-spec branch, and opening pull requests there and in LeanNative.
- Creating the `mailvault-v3` Worker, database and bucket, and deploying to them.
- Uploading v3's iPhone and iPad build as `0.0.x`.
- Closing the first two issues above if their checks hold.

**It does not allow** changing v1, its stores or your mail routing, merging anything, uploading the Mac build, or starting the import. Nor does it cover any purchase or new account.

## How long

Writing it is about an hour of my own time. Builds, Simulator runs and fixing what they find will take far longer, so expect at least a full day, plus the wait for your steps. The unknowns are Swift inside LeanNative and the formatted-mail view, so both come early.

You can have an earlier, thinner build at any point: just ask.

## Checking it works

- **Spec:** `npm run spec:lint` passes with phases 2 and 3 marked finished, which fails unless all 82 entries are proven. `docs/COVERAGE.md` names the test for each.
- **Sealing:** after a full journey, dump the test vault's database and bucket, and fail if any word, subject or unlisted address appears.
- **Crypto:** the same published vectors pass in the Worker and on the device.
- **Failures:** lost answers, failed writes, repeated and simultaneous deliveries. Each message is stored exactly once.
- **Load:** on 400,000 messages, no routine query reads the whole table. That is this morning's v1 fault.
- **Hostile mail:** opening it makes no network request.
- **Side by side with v1:** on a Simulator, install v1, then v3, then v1 again. v1's mail and sign-in are intact.
- **Shipped:** App Store Connect lists the build as ready to test, you install it, and it opens on the empty vault.
