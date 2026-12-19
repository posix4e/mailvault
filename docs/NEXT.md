# Everything from a sender, unsubscribe and quick controls: the next version of v3

(This plan builds on `docs/SPEC.md`, `docs/VAULT.md` and `docs/APP.md`. It sets the order of work and what approving it allows. Code was read at v3's `main` of 2026-12-18. LeanNative was read at the app's pin (`app/lake-manifest.json:16-19`).)

## Context

You asked for v3 to work more like Superhuman: quick controls, and above all a way to power through cruft. That means finding everything from a sender, a list or a category and archiving it, or unsubscribing in one command, with "unsubscribe + archive", "unsubscribe + delete" and "always" as the choices. Split inboxes come after that.

What v3 has today:
- Done all for the Inbox or a box (ACT-06/07). It is a count-checked server op named `sweep` (`src/ops/act.ts:19,249-258`).
- One-tap Unsubscribe, which marks the sender's held Inbox mail done (UNS-02/03).
- A Lists page that leaves never-opened lists (UNS-04).
- Move N to Junk, blocks by address or domain.
- Search with `from:` and `list:`.
- Chord shortcuts.

What it lacks:
- An action on "everything from X".
- Multi-select, a command bar, single-letter keys.
- Unsubscribe + delete.
- Any rule for future mail other than Junk.

Faults in the code that stand in the way, checked at v3's `main` of 2026-12-18:

1. **Ops over 500 ids are lost.** The vault refuses them (`src/ops/act.ts:31,49`). `sendOp` turns the refusal into an empty ack, so the action is dropped (`app/App/Perform.lean:756-760`). Paths that can pass 500 today:
   - `leaveNow` after "Unsubscribe from all N": all the lists' Inbox ids go as one op (`app/App/Step.lean:90-94`).
   - Keep all in Expiring (`app/App/View.lean:230`).
   - `leaveOne` for a big sender (`app/App/Sort.lean:69-92`).
   - `mvault act`, which sends every id as one op (`lean/Mvault/Commands.lean:357-377`).
2. **The app can act only on mail it holds.** `applies` drops ids it does not hold (`app/App/Model.lean:548-551`). It holds the newest 3,000 to 6,000 of a vault of about 400,000 messages (`app/App/Store.lean:376-378`).
3. **Undo is one slot in memory.** It is `undoable` (`app/App/Model.lean:245`). Every `perform` overwrites it (`:545`), and it is never journaled.
4. **Pending ops are scanned as lists.**
   - `Held.marks` folds every pending op with `List.contains` for each row (`app/App/Store.lean:247-251,287`).
   - `Held.drift` runs `eraseDups` over every pending id for each count (`:402-407`).
   - With 40 parts of 500 pending, that is hundreds of millions of comparisons per redraw.
5. **Expired mail is always held.** `Row.always` keeps anything expired, or with an expiry, whatever its age (`app/App/Store.lean:382-383`). Log replay puts every changed row into `held` (`app/App/Step.lean:18-19`). So a 9,000-message Expire would add 9,000 rows to every device for 7 days.
6. **Search is not built for bulk.**
   - `needles` skips `from:`/`to:` terms (`lean/Vault/Search.lean:208-212`), so a `from:` search JSON-parses every card of every piece (`:214-226`).
   - The app's search sink opens every found envelope at every progress step (`app/App/Perform.lean:535-542`).
   - It also puts every found row into `held` (`app/App/Step.lean:101-105`).
   - Search matches by prefix and by display name, and a domain term also matches subdomains (`lean/Vault/Search.lean:118-133`).
7. **The protections exist only on the device.** The vault's `done` clears to-read and snooze. Its `expire` takes any live mail, kept mail included (`src/ops/act.ts:99,132`).

Two facts shape what is worth building:
- **Imports arrive done** (`docs/SPEC.md:623`). The vault's `done` skips mail that is already done (`src/ops/act.ts:99`). So for most senders, "mark everything done" changes only Inbox and box mail. A search of the whole archive matters mainly for Expire.
- **`list_of(msg, mark)` already maps each list message since migration 0012 to its sender's mark** (`migrations/0012_lists.sql:17-20`, `src/sort/lists.ts:36-39`). So the server can already tell which messages share a list sender. Imported mail is not in it.

**Outcome:** press u (or long-press a row) and "Everything from news@shop.example" opens. It counts as it looks, then shows, for example, "Mark 37 done (2,177 already done)" and "Expire 2,214". One more press runs it, unsubscribing too if you want. One Undo covers it, and that Undo survives later actions and a restart. Then come rules so the mail stays gone, then single keys, ⌘K and multi-select, then `mvault`, then split inboxes.

## What you get

- **Everything from…** You choose "this sender", "anyone at this domain" or "all these lists". The places to start are a message, a row's menu, a search, the Lists page, or the new By sender view.
  - The app looks through all your mail except Junk and Sent.
  - It shows how many it found, from which addresses, where they are, and what it leaves alone.
  - Each button names the number it will actually change.
  - Archive is MailVault's Done. Delete is Expire: the mail goes to Recently expired for 7 days, then is erased.
- **By sender view.** The Inbox is grouped by sender, with a count for each and the biggest first. Each row has Done all, Unsubscribe + Done and Everything from…. This is the "sort everything from a sender" view.
- **Category actions with no format change.**
  - "Everything automated in the Inbox" uses the envelope's existing `auto` flag (`src/derive/index.ts:192`, `app/App/Store.lean:41,52`).
  - "Everything from all N lists" and "from the N never opened" work from the Lists page.
- **One Undo per bulk action**, however many parts it takes. It stays in its own bar for 7 days and survives a restart. Recently expired gets "Restore all". Unsubscribing itself cannot be undone, and the Undo says so.
- **Safe by default.**
  - Left alone unless you tick them in: mail you marked To read, Snoozed or Keep, boxed mail, and your contacts' mail in a domain action.
  - Expire never takes kept mail.
  - The vault enforces these rules itself, so a change made on another device in the meantime is respected.
  - Shared providers (gmail.com and the like) and your own domains are never offered as a domain.
  - Expire always asks first.
- **Act on all results.** Any search gets a bar: "Done 37 · Expire 2,214 · Unsubscribe from 12 lists".
- **Always (phase 2).** "And from now on" sends a sender's or a domain's new mail straight to Done, or to Expiring, instead of the Inbox. Every rule is listed with what it caught.
- **Quick controls (phase 3).** On iPad and Mac:
  - e: Done
  - #: Expire (asks first)
  - u: Everything from…
  - h: Snooze
  - l: To read
  - j/k: next/previous
  - /: Search
  - x: choose a row
  - c: compose
  - r/a/f: reply, reply all, forward
  - Return: open
  - Esc: back
  - z: Undo
  - ⌘K: command bar

  Cmd-click and shift-click choose rows. A phone gets a Select button.
- **`mvault bulk` (phase 4).** A dry run, then an act that runs only if the typed count still matches.
- **Split inboxes (phase 5).** Pinned searches, plus a built-in "People" and "Automated".

## Decisions this plan proposes

| Question | Proposed |
|---|---|
| What "archive" is | Done. It also archives in Gmail when "Archive in Gmail" is on |
| What "delete" is | Expire: restorable for 7 days. Each part is sent as Done then Expire, so Gmail archives it too |
| Where it looks | Every list but Junk and Sent. Mail you sent to yourself is excluded |
| What is left alone unless ticked | To read, Snoozed, Kept, boxed mail, and contacts' mail in a domain action. The vault checks these when the op runs (`spare`) |
| What counts as "from X" | The card's sender address exactly, or for a domain, the domain and its subdomains. Search only finds candidates |
| The number on each button | What that action would change, from the row marks. "Already done" is a separate line |
| Count first | The sheet fills in as the search runs. The buttons work once the search is whole, and only on the ids shown |
| Upper bound | 25,000 found. A query made only of `in:`/`is:` terms is refused |
| One-tap Unsubscribe (⇧⌘U) | Still one tap. It marks the held Inbox mail done at once, then pages the rest of the Inbox from the vault and adds it to the same Undo. No archive-wide search |
| Undo | A journaled record per bulk action, with its own bar. Later actions do not replace it |
| Code name | `Bulk`. The SPEC area is `BULK`, because `sweep` is taken by ACT-06 (`app/App/Model.lean:54,413,459-460`) |

## What is left out

| Left out | Why | Instead |
|---|---|---|
| A new server index of all mail by sender (`sent_by`), with an `mvault marks` backfill | It would extend to every message a clear fact that today covers only list mail since 0012 (`list_of`) and blocked mail (`caught`) | Device search with an address needle. Option (decision 10): a count-checked server `bulk` by list mark over `list_of`, which adds no new clear fact |
| Resumable server jobs, a thin change log, raising FAR | The cap and would-change counts keep most actions far below 10,000 | Above 10,000 changed, the sheet warns that every device, this one included, will reload from the newest mail (`app/App/Perform.lean:723-737`) |
| Unsubscribing by links in the text | Confirms the address to spammers (`docs/SPEC.md:621`) | List headers only |
| Immediate or permanent delete | LIFE-04/05; `gmail.modify` cannot delete outright | Expire. Optional Gmail Trash switch in phase 2 |
| Categories from Gmail labels or the Apple model | A new clear fact; the judge bridge does not pick categories | `Env.auto`, the Lists page and pinned searches |
| `is:list`/`is:auto` across the whole archive | Cards carry only List-Id words (`src/derive/card.ts:76`) | `auto` on rows covers held mail, the Inbox and found rows. Whole-archive search would need a card change (decision 11) |
| An 8-second hold before unsubscribing | Friction | Expire asks first. One-tap stays one tap |
| Unread counts or badges on splits | `docs/SPEC.md:26` | A total from the last whole search, with its date |
| Unsubscribe, expire or rules by assistants | CLI-06 | Assistants keep CLI-05: done after a count |
| Touch ID or cached sessions for `mvault` | CLI-13 | One passphrase per run |

## Stages

**Spec first, in every stage.** Each stage starts with its SPEC entries and ends when they are cited in `docs/COVERAGE.md`.

### Spec mechanics and spike (before stage 1)

- Add `BULK`, `RULE`, `QCK` and `SPL` to `AREAS` (`scripts/spec-lib.mjs:9-12`).
- Tag the new entries `p9`, the phase after `p8`. Add it to the phase note (`docs/SPEC.md:12-15`).
- Raise `MAX_LINES` from 640 to 720. SPEC.md has 626 lines.
- **Fix SEAL-02 now.** The clear facts (`docs/SPEC.md:43-49`) do not name list marks and counts (`lists`, `list_of`, `left_lists`), `caught`, or verdicts (`migrations/0011_verdicts.sql`). These are stored today, so SEAL-02 already fails on `main`.
- **Timing spike on the iPhone 16e** (a throwaway branch, nothing shipped):
  - A whole-archive `from:` scan, with and without an address needle.
  - The first download of all ~100 pieces of a 400,000-message vault on cellular. They are "some hundred megabytes" (`app/App/Perform.lean:524-531`).
  - D1 timings for 500-id `done`/`expire` ops on staging while mail arrives.

  The results go into `docs/VAULT.md`. If the 16e scan takes over about 30 s, decision 10 comes back before stage 1.

### 1. Everything from… (small Worker change, then app)

**What the person does.**
- On Mac or iPad, press u on an open message.
- On a phone, long-press a row and choose "Everything from this sender…".
- Other ways in: a Lists row, "all N lists" on the Lists page, the By sender view, and the bar under search results.

**The sheet.** It shows "Looked through 212,000 of 400,000" as the search runs. Once the search is whole, it shows:
- Each address with its count and a checkbox.
- Where the mail is (Inbox, boxes, done, to read, kept).
- What it leaves alone, each with an Include switch.
- The newest and oldest dates, and three subjects.
- How each address can be unsubscribed from.

**The buttons.** Each names the number it will change. Keys 1-4 pick one, Return runs the first, Esc closes the sheet.
- "Mark 37 done (2,177 already done)"
- "Unsubscribe and mark 37 done"
- "Unsubscribe and expire 2,214…"
- "Expire 2,214…"

"The whole shop.example" widens to the domain. It is never offered for shared providers or your own domains.

**How it works.**
- **Finding.**
  - A new `Vault.Bulk.scan` in `lean/Vault/Bulk.lean` makes one pass over cards and pieces for any number of targets (addresses, domains). Each target gets a byte needle: its folded address, or `@domain`, which the card stores as is (`src/derive/card.ts:71`).
  - Each hit is re-checked exactly against the card's sender. The display name and prefix rules play no part.
  - Theorem `needle_keeps_matches`: the needle never drops an exact match.
  - Only the rows of hits are fetched, 200 per `/api/rows` call (`src/api.ts:253-262`).
  - Kept per hit: id, card sender, arrival, and the row's marks (state, done, to read, snooze, kept, boxed, folder, junk).
  - No envelope is opened and nothing goes into `held`. Only increments are posted.
  - It stops at 25,000.
  - Lists rows use `from:<ListInfo.sender>` (`app/App/Model.lean:178-189`). They fetch `lastMsg` directly for the offer, which ends "Its newest message is not on this device" (`app/App/Step.lean:346`).
- **Selecting.** `Bulk.select` takes the action and the Include switches. It returns the ids the action would change:
  - For Done: not done.
  - For Expire: live and not kept.

  It excludes Sent and mail you sent to yourself. Theorems:
  - `never_expires_kept`
  - `spared_unless_included`
  - `never_shared_domain`
  - `select_only_changes`

  Contacts come from `/api/rulings`, which is now paged. Today it stops at 2,000 (`src/sort/senders.ts:84`).
- **Vault guards (Worker).** `done` and `expire` accept an optional `spare: ["kept","toread","snoozed","boxed"]`. It adds the matching conditions to `change()`'s WHERE (`src/ops/act.ts:97-133`). Spared ids come back skipped with the reason `spared`. A Keep made on another device between the search and the send is therefore respected.
- **Sending.**
  - A confirmed action becomes one journaled `Bulk` record: target, action, ids, parts sent, and op ids.
  - A pure `chunks 500` cuts the parts. Only one part at a time enters `held.ops`, and the next goes after the previous is acked.
  - Single actions taken meanwhile go ahead of the next part.
  - `Held.drift` uses a HashSet in place of `eraseDups`.
  - An Expire part goes as `done` then `expire` (both with `spare`), so `queueArchive` archives in Gmail (`src/gmail/mirror.ts:22-35`).
  - If a part is refused, the rest stop: "Did 1,500 of 2,214; Undo takes those back."
- **Undo.** The record keeps its op ids. "Undo: 2,214 expired from shop.example" stays in its own bar for 7 days, or until dismissed. It survives a restart. It sends `undo` for the sent parts, newest first, and drops the parts not yet sent. The vault restores only marks still as the op left them (`src/ops/act.ts:284-309`). Recently expired gets a chunked "Restore all".
- **Held rows.**
  - Recently expired pages from the vault, as All mail does, and `.expired` leaves `Row.always`.
  - Log replay skips a row that is not held, is older than the floor, and has no pending action.
  - So a large action does not grow any device.
- **Gmail load.** After an op, `mirror()` runs only if no run holds a lease (`src/api.ts:186`). Google's 429 waits without counting as a try (`src/gmail/mirror.ts:121-131`).
- **Unsubscribe.** It reuses `judged` / `offersFor` / `Unsubscribe.offer` on the newest found message (`app/App/Perform.lean:814-863`).
  - One tap goes at once.
  - A page or a mail opens after the action.
  - Phishing and off mail never get an offer.
  - If the request is refused or meets silence, the marking still happens, and the result is shown with the page link.
- **One-tap ⇧⌘U.** Marks the held Inbox mail done through the bulk path, which fixes the >500 loss. It then pages the Inbox from the vault, filters it by sender, and adds the rest to the same record. Every way (one tap, page, mail) marks done (decision 5). Today the mail way marks nothing done (`app/App/Sort.lean:89-91`).
- **Other paths over 500.** `leaveNow`, Keep all and Move N to Junk move onto the chunked path, with a test each.
- **By sender view.** Groups the Inbox, paged whole from the vault with envelopes opened, by sender address. Each row has a count and an "Everything from…" button. It is computed once per change, never per render.
- **Boxes.** "Everything in this box" reuses ACT-07's server op.

**Changes by part.**
- **Server:**
  - `src/ops/act.ts`: `spare`, and the `spared` reason.
  - `src/sort/senders.ts` and `src/api.ts`: paged `/api/rulings`.
  - `src/gmail/mirror.ts`: the lease and 429 handling.
- **App:**
  - New `app/App/Bulk.lean` and `app/App/BulkView.lean`.
  - `app/App/Model.lean`: the bulk record, the bar, and messages named `bulk*`.
  - `app/App/Step.lean`: handlers, chunking, and log replay skipping.
  - `app/App/Store.lean`: the bulk journal line, `drift`, `Row.always`.
  - `app/App/Sort.lean`: `leaveOne`, and paging the Inbox.
  - `app/App/Perform.lean`: the bulk search sink, and fetching rows for offers.
  - `app/App/View.lean`: the row menu (:37-55), u on the message bar (:255-275), the results bar (:204-220) with a window of 100 rows, the By sender view, and Restore all.
  - `app/App/SortView.lean`: the Lists page (:132-150).
- **Shared Lean:** `lean/Vault/Bulk.lean` (scan, select, chunks, theorems), and the person needle in `lean/Vault/Search.lean`.
- **LeanNative:** none.
- **Ships as:** a Worker deploy, then a TestFlight build, each on your yes. The swipe choice waits for stage 2, because `SWIPES` is checked on the server (`src/store/prefs.ts:2,25-26`).

### 2. Always: rules for future mail, and unsubscribe fixes (Worker and app)

**What the person does.** The sheet gets "And from now on": mark new mail done, or put it in Expiring for 30 days. Unsubscribe gets "If they write again: Junk (as today) / Done / Expiring". Settings gets:
- A Rules page: who, what, since when, how many caught; Show, Return them to Inbox, Remove.
- "After unsubscribing": mark done (the default), expire, or ask.
- A bulk swipe choice.

**How it works.**
- **Migration `0014_rules.sql`** (Stage 1 took `0013_leases.sql`):
  - `rules(mark PK, goes_to CHECK IN ('done','expire30'), whole, epoch, sealed, made_at)`.
  - `ruled(mark, at, msg)`, keyed (mark, at, msg), with `CREATE INDEX ruled_msg ON ruled(msg)`.
  - `left_lists.goes_to` (`junk`|`done`|`expire30`, default `junk`).
  - `THEN` is reserved in SQLite, hence `goes_to`.
  - It adds `bulk` to `SWIPES`.
- **At arrival** (`src/store/ingest.ts:113,147-149,254-266`). The order of precedence:
  1. Junk of any kind wins.
  2. A contact's exact address beats a domain rule.
  3. Mail claiming your own domains is never ruled.
  4. Domain rules refuse shared providers and your own domains (`src/sort/senders.ts:40-46`).
- **What a rule does.**
  - Done is set at the time the vault received the mail, not Gmail's date.
  - expire30 counts 30 days from that receipt.
  - Each caught message is written to `ruled`, and no notice is sent.
  - For Gmail-fetched mail with "Archive in Gmail" on, `writeRow` queues an archive, as `queueArrived` does.
- **Before expire30 ships**, Expiring pages from the vault as Recently expired does. Otherwise every caught message would be held for 30 days (`app/App/Store.lean:383`).
- **`afterLeave`** joins prefs (SET-03). UNS-03 is reworded to follow it.
- **Unsubscribe fixes.**
  - `lists()` returns the result: accepted, refused or silent (`src/sort/lists.ts:79-91`).
  - A mailto unsubscribe is flagged so it does not make the list a contact (`src/send/send.ts:296-299`).
  - The Lists page notes that it covers only mail since 0012, and at most 500 lists.
- **Erase** also deletes `ruled` and `list_of` rows of mail that is gone (`src/jobs/tick.ts:55-70`).
- **Gmail at scale.**
  - Labels are read with Gmail's HTTP batch, up to 100 GETs per call.
  - `batchModify` runs only on ids confirmed in INBOX, grouped by account, with `gmail_did` written first.
  - Mail in two accounts, or in TRASH or SPAM, is still left alone (`src/gmail/mirror.ts:150-183`).
- **Optional Trash switch** (decision 9). It rebuilds `gmail_queue`/`gmail_did` for a `trash` kind (`migrations/0005_gmail.sql:46,59`). How it works with the p8 purge is part of that decision.
- **Who sees rules.** `/api/rules` and `mvault rules` are owner-only, like rulings (`src/api.ts:192`; CLI-03).

**Changes by part.**
- **Server:**
  - `migrations/0014_rules.sql`.
  - New `src/sort/rules.ts`: POST/GET `/api/rules`, and paged `/api/ruled/{mark}`.
  - `src/store/ingest.ts`, `src/sort/lists.ts`, `src/store/prefs.ts`, `src/send/send.ts`, `src/jobs/tick.ts`, `src/gmail/*`.
  - `docs/VAULT.md`: a Rules section.
- **App:** `app/App/RulesView.lean`, the sender panel line (`app/App/SortView.lean:70-83`), the sheet checkbox, the Lists page result, the `afterLeave` picker, paging Expiring.
- **mvault:** `mvault rules`, for the owner.
- **Ships as:** the migration, a Worker deploy, then TestFlight, each on your yes.

### 3. Quick controls, ⌘K and multi-select (LeanNative PRs, then app)

**What the person does.** Single keys as listed above; the chords stay. ⌘-click and ⇧-click choose rows, and a bottom bar says "37 chosen: Done · Expire · Unsubscribe from 12 · Everything from these senders…". A phone gets Select. ⌘K opens a field: "unsub", "done from:@linkedin.com", "go lists".

**How it works.**
- **Keys.** A node has one key today (`LeanNative/Html.lean:102-110`). The shell makes one `UIKeyCommand` per node (`LeanNativeShell/Render.lean:2407-2418`).
  - Message-bar buttons already carry chords (`app/App/View.lean:262-275`), so letters need several keys per node.
  - Keys without cmd or ctrl are refused while a field is being typed in (`Render.lean:2455-2465`).
  - j/k go beside ↓/↑ on the existing arrow buttons (`app/App/View.lean:225-227`).
- **Multi-select.** `picked : Std.HashSet String`, drawn with `Html.chosen`, added with `Html.onClickWith` (`Html.lean:373-381`). Actions go through the stage 1 bulk path, so one Undo. "Everything from these senders" opens one multi-target sheet.
- **⌘K.** A sheet with a field and about 30 entries, filtered in `step`, not in the view. A target naming a sender, list or query is parsed with `Vault.parse` and opens the sheet. It never acts in bulk directly.

**Changes by part.**
- **LeanNative**, each its own PR with its own testkit test:
  - (a) **Several keys on one node** (`Decor.keys`). This is on the critical path for QCK-01.
  - (b) `Decor.autofocus`. Today focus comes only from the field's own key (`Render.lean:2486`).
  - (c) Up, down and Return claimed by a node pass over a focused field. ⌘K waits for this; it does not fall back to ctrl+n/p, which a text field takes for itself.
  - (d) Scroll the chosen row into view.
  - (e) A testkit check that `#` (Shift-3) and shifted letters match on a hardware keyboard. If not, Expire moves to another key.
  - Optional: haptics, and toolbar menus.
  - Then a pin bump.
- **App:**
  - `app/App/View.lean`: keys, `picked`, Select, the bar, `commandView`.
  - `app/App/Model.lean` and `app/App/Step.lean`: toggle, ranges over `Model.shown`, Esc.
  - New `app/App/Command.lean`.
  - `docs/APP.md:83-96`: the key table.
  - A "Single-letter keys" switch, for this device only.
- **Ships as:** the LeanNative PRs (you merge them), TestFlight for iPhone and iPad, then the Mac build on its own yes.

### 4. mvault owner commands

**What the person does.**
- `mvault bulk 'from:@shop.example' --done --dry-run` prints JSON: count, per-action would-change counts, addresses, what is left alone, `looked: whole`.
- `mvault bulk … --expire --unsubscribe --yes 1930` acts only if it finds 1,930 again.
- Also: `mvault lists [--never-opened]`, `unsubscribe`, `expire|restore`, and `rule … --always done|expire30|none`.

**How it works.**
- It uses the same `Vault.Bulk.scan/select` and the `spare` guards.
- `/api/ops` goes in parts of 500. `mvault act` gets the same chunking, which fixes its >500 loss.
- **Offers.** `judged` (`app/App/Perform.lean:814`) and `junkInput` (`app/App/Meeting.lean:17`) take app-only types. A `Vault.Junk.Input` builder from plain fields (sender, headers, known, own addresses) goes into `lean/Vault`, so both use the same `Unsubscribe.offer`.
  - Only one-tap requests run headless.
  - A page way prints the URL.
  - A mail way is refused with "send it from the app".
- **The 10-minute session.** The pieces are cached in the Mac's shelf. A dry run, then a second run to act, fits the session. Parts are idempotent, so a rerun sends only what is still unchanged.
- **Assistants (`--as`).**
  - They may dry-run, and run `--done` with `--yes N` (CLI-05).
  - Domain actions are refused, since they cannot read rulings for the contacts check (`src/api.ts:192`).
  - `--unsubscribe`, `--expire` and `rule` are refused: CLI-06, `src/api.ts:198`, `src/ops/act.ts:211`.

**Changes by part.**
- **mvault:** `lean/Mvault/Commands.lean`, `lean/Mvault/Run.lean`.
- **lean/Vault:** the Junk.Input builder. Re-read `lean/Vault/Junk.lean` after the latest junk changes first.
- **App:** uses the builder. Behaviour is unchanged.
- **Ships as:** an `mvault` release.

### 5. Split inboxes

**What the person does.**
- "Pin as split" from Search.
- Built-in splits: People (contacts) and Automated (`Env.auto`).
- Splits appear in the sidebar on iPad and Mac, and as a picker on a phone.
- Each split's Done all opens the bulk sheet over `in:inbox <terms>`.
- Optionally, the Inbox hides what splits take.

**How it works.**
- **Storage.** A split is a sealed stored query in a new `splits(id, epoch, sealed, at)` table.
- **Drawing.** A matcher over held Inbox rows handles `from:`, `list:`, `auto` and known contacts. It is computed once per change.
- **Counts.** The total is from the split's last whole search, with its date (LST-03). When splits hide mail, the Inbox count is labelled "of which N in splits".
- **Notifications.** The server cannot tell sealed splits apart, so split mail notifies as Inbox mail does. There is no per-split notification choice.

**Changes by part.**
- **Server:** a migration, `src/sort/splits.ts`, and `plans.test.ts` lookups.
- **App:** `app/App/Store.lean` (`Lst.split`), `app/App/Model.lean`, `app/App/View.lean` (:146-154, the picker, Pin as split), a Splits page.
- **LeanNative:** none.
- **Ships as:** a Worker deploy, then TestFlight.

## New and changed SPEC entries

All new entries are `p9`. Each is proved by a test or journey step whose title ends in `[ID]`.

**Stage 1**

| Id | Entry (short form) | Proved by |
|---|---|---|
| BULK-01 | "Everything from this sender, domain or these lists" looks through all mail but Junk, Sent and mail to yourself. A domain covers its subdomains; shared providers and your own domains are never offered. It names the count, each address, where the mail is and what is left alone | Journey "Press **u** and see **2,214 found** from **3 addresses** [BULK-01]"; Lean `never_shared_domain` |
| BULK-02 | It acts only once the search is whole, and only on the messages shown. Each button names how many it will change, apart from those already so | app-tests [BULK-02]; Lean `select_only_changes` |
| BULK-03 | To read, snoozed, kept and boxed mail, and contacts' mail in a domain action, are left alone unless ticked, also when they changed after the search. Expire never takes kept mail | `test/workers/ops.test.ts` for `spare` [BULK-03]; Lean `never_expires_kept`, `spared_unless_included`; app-tests with over 2,000 contacts |
| BULK-04 | One Undo takes back a whole action, however many parts it took, after later actions and after a restart, for 7 days. A refused part stops the rest and says how many were done | Lean `chunks_cover`; app-tests "1,234 ids as 3 ops; an `e` in between; restart; one Undo sends 3 undos [BULK-04]"; `ops.test.ts` |
| BULK-05 | Expire asks first, naming the number and the 7 days. Recently expired can restore all | app-tests [BULK-05] |
| BULK-06 | A confirmed action finishes if the app is closed. Single actions are not held up behind it | app-tests [BULK-06] |
| BULK-07 | Unsubscribe and mark done or expire leaves by the list header, then marks, even if the request is refused. Phishing and off mail are never written to | app-tests; Lean `bulk_never_offers_phishing` |
| BULK-08 | Any search can act on all its results, up to 25,000 | Journey in `app/Journeys/Finding.lean` [BULK-08] |
| BULK-09 | The Inbox can be grouped by sender with counts, each with Everything from… | Journey [BULK-09] |
| BULK-10 | A large action grows no device: the held count stays near KEEP+ROOM after 20,000 expired | app-tests [BULK-10] |
| BULK-11 | Expiring by bulk also archives in Gmail when Archive in Gmail is on | `gmail-mirror.test.ts` [BULK-11] |
| BULK-12 (added after stage 2) | By sender can also group all mail: the newest 25,000 not in Junk, expired or Sent, each sender with how many it sent and how many are in the Inbox, the most first | Lean `bySender`, `scanSenders` [BULK-12]; worker `/api/rows` with `marks` [BULK-12]; app-tests [BULK-12]; journey in `app/Journeys/Finding.lean` [BULK-12] |
| UNS-03 (reworded) | Unsubscribing, by any way, marks done all of the sender's Inbox mail, held or not, with one Undo; what else it does follows UNS-08 | app-tests: 700 Inbox messages, all three ways [UNS-03] |
| UNS-04 (reworded) | Adds: leaving all lists, or the never-opened ones, can mark all their mail done, with one preview | app-tests and journey [UNS-04] |

**Stage 2**

| Id | Entry (short form) | Proved by |
|---|---|---|
| RULE-01 | New mail ruled "done" arrives done, with no notice, and archived in Gmail if that switch is on. "expire30" goes to Expiring for 30 days from receipt | `test/workers/rules.test.ts` [RULE-01] |
| RULE-02 | Junk beats any rule; a contact's address beats a domain rule; shared providers and your own domains cannot be ruled whole | `rules.test.ts` [RULE-02] |
| RULE-03 | The Rules page lists each rule with what it caught; Return brings it back; Remove leaves caught mail where it is. Rules are the owner's alone | app-tests and `rules.test.ts` [RULE-03] |
| RULE-04 | A ruled sender's message says so, with Remove | Journey [RULE-04] |
| UNS-05 (reworded) | A left list's later mail goes where the owner chose: Junk (default), Done or Expiring | `lists.leave.test.ts` [UNS-05] |
| UNS-08 | The owner chooses what unsubscribing also does: mark done, expire (asks first), or ask | app-tests [UNS-08] |
| UNS-09 | The Lists page shows whether each one-tap request was accepted, refused or silent, with the page when refused | `lists.leave.test.ts` [UNS-09] |
| UNS-10 | Sending an unsubscribe mail does not make the list a contact | `send.test.ts` [UNS-10] |
| GML-15 | Gmail follows a large action in minutes, checking each message's labels first | `gmail-mirror.test.ts`: not in INBOX, in TRASH, in two accounts, 429 [GML-15] |
| GML-16 (if chosen) | "Move to Gmail's Trash what I expire" starts off; Undo and Restore take mail back out | `gmail-mirror.test.ts` [GML-16] |
| SEAL-02 (amended) | Adds rule marks and what each rule caught (the rest moved earlier) | The sealing test reads every table |

`plans.test.ts` holds every new lookup to an index (HLT-06). `large.test.ts` checks that the rows read per arrival are unchanged at 400k.

**Stage 3**

| Id | Entry (short form) | Proved by |
|---|---|---|
| QCK-01 | Single letters act on the chosen message, each as its button does | Journey "**j**, **j**, **e** [QCK-01]" |
| QCK-02 | Letters typed in a field never act | Journey typing "e#u" in Search and a draft [QCK-02] |
| QCK-03 | Several messages can be chosen; one action on them is one Undo | Journey [QCK-03] |
| QCK-04 | ⌘K finds any action or place; a sender, list or query opens the bulk preview, never acts directly | app-tests over `Command.parse`; journey [QCK-04] |
| QCK-05 | The chosen row stays in view | LeanNative testkit; journey [QCK-05] |

**Stage 4**

| Id | Entry (short form) | Proved by |
|---|---|---|
| CLI-17 | `mvault bulk` dry-runs, and acts only when the typed count still matches | `scripts/mvault-check` [CLI-17] |
| CLI-18 | The owner can unsubscribe (one tap only), expire, restore and make rules from `mvault` | `mvault-check` [CLI-18] |
| CLI-19 | For the owner, the app and `mvault` pick the same messages | Lean test over `Bulk.select` [CLI-19] |
| CLI-06 | Now also covers `bulk --unsubscribe`, `--expire`, domain actions and `rule` | `mvault-check` [CLI-06] |

**Stage 5**

| Id | Entry (short form) | Proved by |
|---|---|---|
| SPL-01 | A search can be pinned as a split beside the Inbox, with its last whole count and date | Journey [SPL-01] |
| SPL-02 | A split's Done all opens the bulk preview over its Inbox mail | app-tests [SPL-02] |
| SPL-03 | Splits are sealed | `splits.test.ts` [SPL-03] |
| SPL-04 | A pinned split shows the held mail Search finds for its words (People and Automated are built in, outside this) | app-tests property [SPL-04] |
| LST-01 / LST-03 (reworded) | One list per split; a split's count is its last search's, dated | Existing journeys |

## Reused

- **Vault:**
  - `/api/ops`, idempotent op ids, and `undo` over `op_items` (`src/ops/act.ts:208-309`).
  - The ACT-07 box op.
  - `/api/rows` (`src/api.ts:253-262`).
  - `/api/leave` and `left_lists`.
  - `SHARED` and `owned` (`src/sort/senders.ts:12-46`).
  - The `caught` pattern, and `gmail_did`.
- **Lean:** `Vault.search`, `Vault.parse`, `Unsubscribe.offer` and its theorems.
- **App:** the op journal and `pump`, `offersFor`, `judged`, `Msg.leaveMany`, the Lists page, auto-advance, `undoBar`, `mailboxesView`, `Env.auto`.
- **LeanNative:** `Html.key`, `Html.chosen`, `Html.onClickWith`, `Placement.bottom`, sheets and pickers.
- **Tests:** `scripts/journeys`, app-tests, `plans.test.ts`, `large.test.ts`, `mvault-check`, `mac-check`.

## Only you can do

| When | What |
|---|---|
| Before stage 1 | Answer the decisions below, at least 1-6; run the spike on a test iPhone 16e (plugged in, unlocked) |
| Stage 1 | Approve the Worker deploy; try a bulk action on your own mail on the iPhone 16e and the Mac |
| Stage 2 | Approve the migration and deploy; choose on Gmail Trash |
| Stage 3 | Merge each LeanNative PR; approve each pin bump and the Mac upload |
| Each stage | Approve each TestFlight upload and each merge to `main` |

## What approving this plan allows

- Commits and pushes to a branch per stage, pull requests to `main`, and LeanNative pull requests.
- The SPEC changes listed, including the new areas, `p9`, `MAX_LINES` 720, and the SEAL-02 fix.
- Running tests, journeys, the local vault, and the spike on a throwaway branch.

**It does not allow:** merging into `main` or LeanNative, deploying the Worker or running a migration on the live D1, TestFlight uploads, any change to Gmail behaviour, or acting on, unsubscribing from or expiring your real mail. Each of these is your yes, each time. (This covers the plan's own stages. Your earlier merge request is already done.)

## Cost and time

- **Stage 1:** about 2,500 to 3,500 lines, mostly app Lean, plus about 150 lines of Worker.
- **Stage 2:** about 1,200 lines, half Worker.
- **Stages 3 to 5:** about 1,500 lines, plus four or five small LeanNative PRs.
- **Undo storage:** `op_items` grows one row per changed message, kept 400 days (`src/jobs/tick.ts:14`). Expire parts write two ops, so a 20,000 expire is up to 40,000 rows.
- **Test runs:** about 15 minutes each on this Mac, dozens of them.

## Risks

- **Search time on the 16e** is unmeasured. The address needle should bring a `from:` scan near the word-query figure (`docs/VAULT.md:94`). The spike decides. The first whole download is hundreds of MB, so the sheet names the size and waits for Wi-Fi unless told otherwise.
- **An unfinished search is lost in the background.** It restarts from the saved target. Confirmed parts are journaled.
- **D1 load.** A 20,000 expire is up to 80 ops, each reading up to 500 rows. Timings come from the spike before anything ships.
- **FAR.** More than 10,000 changes sends every device, this one included, back to the newest mail. The sheet warns.
- **Gmail lags until stage 2** at about 50 per run. The sheet says so.
- **Unsubscribing cannot be undone.**
- **A rule can hide real mail.** Expiring, the Rules counts and the sender panel line are the guards.
- **Letters may misfire** if focus is lost unexpectedly. Journeys cover it; # asks first and e has Undo.
- **The Junk.Input move** touches junk code that recently landed.
- **LeanNative PRs are on the path** for letters, j/k and ⌘K. Multi-select and the bulk bar land without them.

## Checking it works

- **Every push:** server, app and spec tests; journeys on the iPhone and iPad Simulators; the Mac check; each on a throwaway vault.
- **At scale:** a local vault with 400,000 messages, one sender with 20,000, mostly done.
  - The counts separate "already done".
  - Close the app halfway: every message changes once.
  - Press e mid-action, then restart: Undo still covers the action.
  - Kill the network between parts: it stops and says how many were done.
  - A second device's held count stays near KEEP+ROOM.
- **Race:** a Keep set between search and send is spared.
- **Performance:** app-tests time `marks` and `count` with 20,000 pending ids and with one part in flight.
- **Rules:** by address, by domain, from a contact, phishing, own domains, a Gmail backfill with an old date. No notice for ruled mail.
- **Gmail:** a fake Google with partial batch failures and 429s; nothing changes with the switches off.
- **Keys:** journeys type every letter in Search and a draft; testkit checks `#`.

## Not in this plan

- Categories worked out by the Apple model or PCC.
- Conversations as one row, unread marks, formatted mail.
- Retrying silent one-tap requests, and v1's GET fallback.
- The Gmail purge (`p8`).

## Decisions for the owner

1. **Where it looks:** every list but Junk and Sent (proposed), or only the Inbox and boxes?
2. **Left alone by default:** to read, snoozed, kept, boxed, and contacts in a domain action, with the vault enforcing it (proposed)?
3. **Sender match:** exact address by default, with domain (including subdomains) and lists as wider choices (proposed), or the domain by default?
4. **Delete:** Expire with 7 days to restore (proposed), or a longer grace for bulk expiry, such as 30 days?
5. **Unsubscribe ways:** should page and mail unsubscribes also mark done, as one tap does (proposed)? Should ⇧⌘U stay one tap that asks nothing? Should marking go ahead when a request is refused (proposed yes)?
6. **The Return default in the sheet:** Unsubscribe + Done (proposed), or Done?
7. **Cap:** 25,000 found per action (proposed)? A typed count for Expire above some size?
8. **"Always" means:** a rule for a sender's future mail, the "after unsubscribing" default, or both (proposed both)? Rule kinds Done and Expiring-30 (proposed), or also immediate Expire? A left list's later mail: Junk (today), Done or Expiring?
9. **Gmail:** batched label checks and batchModify (proposed). Also a "Move to Gmail's Trash what I expire" switch, off by default, and how it should relate to the p8 purge?
10. **Server help:** device search only (proposed), or a count-checked server action by list mark over the existing `list_of` (no new clear fact, v3-era list mail only), or a full `sent_by` index (a new clear fact for all mail)?
11. **Categories across the whole archive:** a card change adding list and auto flags means re-reading all objects of a vault of about 400,000 messages on the Mac and rewriting every piece. Do it, or keep `auto` on rows only (proposed)?
12. **Big actions:** accept the reload warning above 10,000 changes (proposed), or build a thin log and raise FAR?
13. **Undo:** a 7-day bar per action (proposed) is enough, or a history of bulk actions with a server table?
14. **Keys:** the letters listed, on by default on iPad and Mac (proposed)? If `#` fails on some keyboards, which key for Expire?
15. **LeanNative:** approve the PRs for several keys per node, autofocus, arrows and Return over a field, scroll into view, and the shifted-key check? Haptics and toolbar menus too?
16. **mvault:** one passphrase per run? May an assistant run `bulk --done` after a typed count (CLI-05 allows it), or only `--dry-run`?
17. **Splits:** pinned searches plus built-in People and Automated (proposed)? Should the Inbox hide what splits take?
18. **Spec mechanics:** new areas BULK, RULE, QCK and SPL, tagged `p9`, with `MAX_LINES` 720 (proposed)? And fix SEAL-02 for lists, `caught` and verdicts now?
