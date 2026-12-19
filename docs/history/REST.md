# Write the rest of v3, made simpler

(The design stays in `docs/history/PLAN.md`, and what each part must do in `docs/SPEC.md`. This plan is the order of work and what is allowed. It follows `docs/history/TESTFLIGHT.md`, whose first build shipped on 2026-12-17.)

## Context

v3 runs on your iPhone and opens your real, empty vault. It can read and sort mail, but it has no mail in it, and it can't search, write, or handle Gmail, invitations, boxes or junk. You asked for all of that, then for what could be left out.

**Outcome:** your mail is in v3 and stays current, and v3 does everything you'd need before switching. 66 spec entries are proven today. This plan drops 27 entries and builds about 90.

## Your decisions

| Question | Decision |
|---|---|
| How much to import | Everything at once, newest first. Stop and resume any time |
| Deploys and uploads | After each stage, without asking, once every test has passed |
| Speed | Parallel where it's separate |
| Gmail | Right after the import: most recent mail arrives through Gmail |
| Copying new mail from today's app | Not answered, so **not included**. Gmail and a second run of the import cover it |

## What is left out

Each entry stays in the spec, marked withdrawn, so it can come back.

| Left out | Entries | Instead |
|---|---|---|
| The Mac's background work system | WORK-03 to 08, and Pause in WORK-02 | The import builds the search index, and any open device adds new mail |
| A full calendar | CAL-02, 05, 07 to 10 | An invitation shows in its message, with Yes/No/Maybe and Add to Apple Calendar |
| Mail routing | RTE-01, 05 to 11 | Cloudflare's dashboard. v3 keeps all mail that reaches it |
| Assistants' send requests | CLI-07 to 10 | An assistant leaves a draft. You open it and send it |
| Gmail history import, labels for boxes | GML-04, 05, BOX-05 | Your Gmail history comes with the import |

**Kept, as you chose:** blocked senders, unsubscribing from several lists at once, and boxes. Entries that mention something dropped are reworded to match (among them SRCH-08, HLT-02, HLT-04, JUNK-07, MIG-02, SET-02).

**One thing to know before the switch:** some forwarding rules may live in the old vault, and must move to Cloudflare's dashboard first.

## Stages

**Everything worked out from a message comes before the import.** The server can't open stored mail. If search words or invitations were added afterwards, your Mac would have to go through the whole archive again.

### 1. What each message yields (`src/derive/`, `src/seal/`, `src/store/ingest.ts`, `docs/SPEC.md`)
- The spec changes above, first.
- **Search card:** normalised words of the subject, people, list, file names and the first 4,096 characters. Sealed. (Built in D1 instead of R2: a card is there only until a device joins a month's into one piece, so it stays small, and a device fetches 500 at a time.)
- **Invitation:** the calendar part, whole and sealed, however it was attached. Reading it is the device's work, so a better reader never needs a new import.
- **Sender facts:** what the receiving server found, unsubscribe headers, delivery addresses. Sealed.
- The test that reads every table and object for words of mail covers each new item.

### 2. Import (new `migrate/`, `src/api.ts`, `lean/Mvault/Commands.lean`)
- `migrate/reader`: a small Lean program linked to today's `MailVault` library at the commit `migrate/build` names. It opens today's messages on your Mac through routes that exist (`/api/recent`, `/api/sync`, `/api/msg/:id/raw`) and passes them on through a pipe. **It only reads.**
- `mvault import` runs v3's real `derive` and sealing in a local workerd and uploads only sealed results. Nothing readable is written to disk or sent.
- It also builds the search index for old mail, a sealed piece for each month.
- Its credential can add mail and nothing else, not even read it. It lives in the Keychain and ends with the import.
- Dates, marks, expiry, junk and what was deleted come along. A second run adds what is new and never undoes what you did in v3.
- `mvault import --try 1000` first: it measures speed, sizes and unreadable messages on your own mail, and changes nothing.
- Ends with a count: taken, headers only, and not taken with the reason.
- With real mail coming, also LST-07 (nothing lost after time away) and LST-14 (huge or broken mail).
- **TestFlight build.**

### 3. Gmail (new `src/gmail/`)
- Connect from `mvault`, fetch new mail within five minutes, fill gaps, retry and list failures, reconnect from the phone.
- It reads only. "Archive in Gmail" and reporting spam there stay off until you turn them on.
- The same message by Gmail, by the import or directly is stored once: `ingest` already knows it by its content.
- Notifications are then tried with real mail. **TestFlight build.**

### 4. Writing mail (new `src/send/`, `app/App/Compose.lean`)
- New, reply, reply all, forward. Drafts sealed and saved as you type, both versions kept if they differ.
- Sending through Cloudflare, or through Gmail from a Gmail address. The sealed copy comes first, and one id for each send means it goes at most once. Undo for 8 seconds.
- `mvault draft`, and what each assistant did (CLI-03, 04, 06, 14).
- **LeanNative, each its own pull request:** uploads above 1 MiB, and a file and photo picker.
- Tests send to a stand-in. **The first real message from v3 is sent by you. TestFlight build.**

### 5. Search (new `lean/Vault/Search.lean`)
- One search in Lean, used by the app and `mvault`.
- New mail is found from its card at once. When a month has many loose cards, the first device that is open on Wi-Fi makes them a piece. Putting it up names what it replaces, so if two devices do it, the second is refused and nothing is lost. **TestFlight build.**

### 6. Invitations, junk, unsubscribe, boxes
- `lean/Vault/Invite.lean`: time here and in the sender's zone, place, guests, whether it repeats, changes and cancellations. The answer is an ordinary mail.
- `lean/Vault/Junk.lean`: the same verdict and reasons on every device. Blocks, "Move N to Junk", and Unsubscribe, one or several.
- A box is a condition in `src/sync/lists.ts` and `app/App/Store.lean`; no message changes. **TestFlight build.**

### 7. Health and polish
- Health on top of Settings, and the notice for problems (HLT, NTF-05, SET-01).
- What the app phase still lacks: KEY-18, LST-06, LST-08, LST-18, LST-19, LIFE-09, SEAL-06, WORK-01. **TestFlight build.**

## The three agents

Started after stage 1, while I build the import. They run on Opus 5.5, as you decided for the bulk.

| Agent | Builds | Own branch |
|---|---|---|
| Gmail | `src/gmail/`, against a stand-in for Google | `v3-gmail` |
| Junk | `lean/Vault/Junk.lean`, tested on made-up mail | `v3-junk` |
| Invitations | `lean/Vault/Invite.lean`, tested on Google, Outlook and Apple samples | `v3-invite` |

Each has its own worktree, touches only its own files, and runs no Simulator. I read each change before joining it to `v3`, and build all the screens myself, because they share the same few files.

## Reused

- Server: `ingest` and `replayPending` (`src/store/ingest.ts`), `sealObject` (`src/seal/item.ts`), operations and Undo (`src/ops/act.ts`), `JOBS` (`src/jobs/tick.ts`), abilities (`src/keys/holders.ts`), `src/notify/apple.ts`.
- App: `Held`, `Op` and `perform` (`app/App/Store.lean`, `Model.lean`), so new actions work offline as the others do; `vaulted` (`Perform.lean`).
- Tests: `unreliable` (`test/support/vault.ts`), `scripts/local-vault`, `scripts/journeys`, `scripts/mac-check`.

## Only you can do

| When | What |
|---|---|
| Stage 2 | Sign in to today's vault on this Mac and start the import. Keep the Mac awake and on power |
| Stage 3 | Make the Google project and connect Gmail. Add Apple's push key from your `.p8` file |
| Stage 4 | Send the first real message. Run the command that turns off Cloudflare's "Email preview" |
| Any time | Merge the LeanNative pull requests: 129, 130, 131, 133 and the new ones |

I'll give exact steps at each point, and go on with the next stage meanwhile.

## What approving this plan allows

- Commits and pushes to `v3` and the agents' branches, joining those into `v3`, and LeanNative pull requests.
- Deploying to the `mailvault-v3` Worker, its database and bucket after each stage.
- Uploading v3 for iPhone and iPad as `0.0.300` after stages 2 to 7.

**It does not allow:** merging into `main` or LeanNative, any change to today's app, server, mail routing or Gmail, starting your import, sending real mail, uploading the Mac build, or the switch.

## Cost and time

- **Storage:** attachments are kept twice (as files and in the original), so for a large mailbox expect around 100 GB in R2: roughly $1.50 a month at Cloudflare's list price as I know it, plus a few dollars once for the writes. Envelopes take about 2 GB of D1's 10 GB.
- **The import:** probably a day or more, set by your upload speed. `--try 1000` gives a real estimate.
- **My work:** my guess is 10,000 to 13,000 lines, about a third less than before the cuts. Writing them is a few hours of my own time. Test runs are the slow part: each takes about 15 minutes on this Mac, and there will be dozens.

## Checking it works

- **Every push:** server, app and spec tests, then journeys on iPhone and iPad Simulators and the Mac check, each on a throwaway vault.
- **Each stage ends** when its entries are proven in `docs/COVERAGE.md`. A test that shows only a part isn't counted.
- **Import:** a made-up v1 vault with marks, junk, deleted and unreadable mail. Stop it at random points and resume: every message is there once, or on the list. Then compare counts by month with today's vault.
- **Gmail:** lost answers, a gap of days, the same message by three ways; nothing in Gmail changes while the switches are off.
- **Sending:** lost answers, two devices and restarts at every step never send twice.
- **Search:** the app and `mvault` find the same mail for the same words, checked against a plain reading of every message.
- **Load:** no routine query reads a whole table at 400,000 messages, the new tables included.
- **Hostile input:** malformed invitations, HTML and headers, and mail that gives orders to assistants.

## Not in this plan

- The switch, today's vault copying mail to v3, going back, and retiring today's vault (phases 6 to 8).
- The Gmail purge, and a Mac build on TestFlight.
