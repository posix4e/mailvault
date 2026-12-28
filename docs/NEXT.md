# Everything from a sender, unsubscribe and quick controls: the next version of v3

(This plan builds on `docs/SPEC.md`, `docs/VAULT.md` and `docs/APP.md`. It sets the order of work and what approving it allows. Code was read at v3's `main` of 2026-12-18. LeanNative was read at the app's pin (`app/lake-manifest.json:16-19`).)

## Status

(Checked at v3's `main` on 2026-12-20. Stages 6 to 13 were read there too.)

- **Shipped:** stage 1 (Everything from…), stage 2 (rules and unsubscribe fixes) and BULK-12 (All mail by sender), on TestFlight for iPhone, iPad and the Mac.
- **Built, not shipped:** stage 3 (single keys, ⌘K, multi-select), with QCK-01 to QCK-05 in SPEC. The app pins LeanNative's `mailvault-qck` branch, which joins the five LeanNative changes of stage 3; it ships once they are merged there.
- **Built, not shipped:** stage 5 (split inboxes), with SPL-01 to SPL-05 in SPEC and migration 0016. Hiding what splits take from the Inbox, which was optional, is left out. Migrations of later stages move up one.
- **Not started:** stage 4 (`mvault bulk`).
- **Undo send already exists, on the device (SEND-10).** Send closes the editor, the app waits 8 s (`app/App/Perform.lean:1278`), and Undo reopens the draft (`docs/SPEC.md:331-333`). One message at a time can be taken back (`app/App/Write.lean:93-94`). Leaving the app sends it at once (`app/App/Step.lean:183-187`).
- **Stages 6 to 13** add the rest of Superhuman (see "Beyond the first plan"). Their questions were decided on 2026-12-20. Each stage still starts only on the owner's go.

## Context

v3 should work more like Superhuman: quick controls, and above all a way to power through cruft. That means finding everything from a sender, a list or a category and archiving it, or unsubscribing in one command, with "unsubscribe + archive", "unsubscribe + delete" and "always" as the choices. Split inboxes come after that.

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
- **Split inboxes (phase 5).** Pinned searches, plus a built-in "People", "Automated" and "Invitations".
- **The rest of Superhuman (stages 6 to 13).** Small wins and control of trackers, snippets, replies and reminders, read statuses, arrival choices, send later, Apple Intelligence and calendar times. See "Beyond the first plan".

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

**Stages 6 to 13.** The rows marked decided were decided on 2026-12-20. The rest is proposed.

| Question | Decided or proposed |
|---|---|
| Order | Decided on 2026-12-20: left to this plan. Small wins, writing, replies, read statuses, arrival choices, send later, AI, calendar. Cheap and safe first |
| Trackers in mail you get | Decided on 2026-12-20: never fetched by default, with full control. You can allow them for one message (it asks first), for a sender, or everywhere. Pictures and trackers are separate choices |
| When the classifier is unsure | Proposed: it says tracker |
| Read statuses | Decided on 2026-12-20: a tracking pixel in SPEC, served by the Worker. On by default, with a Settings switch and a per-message switch in the editor |
| Pixel token | Proposed: one per message, not per recipient. No IP or full user agent stored; at most 50 opens kept per message |
| Your own opens | Proposed: a Sent copy never carries the pixel, the app never fetches its own vault's pixel, and the Worker does not count a fetch carrying a device's credential |
| Send later | Decided on 2026-12-20: accept the sealed exception. The Worker can read a scheduled message while it waits. It is sealed with `LATER_SECRET` in R2, deleted on send or cancel, at most 1 year ahead, and written into SEAL-01 and "Who could see what" |
| AI | Decided on 2026-12-20: PCC by default on iPhone and iPad, falling back to the device model where PCC is not there (iOS below 27, or no answer). The Mac uses only the device model. A per-device switch turns PCC off. SPEC:660 and "Who could see what" name PCC |
| The PCC switch | Proposed: it covers the junk judge too, so one switch says whether mail goes to Apple's cloud |
| AI output | Proposed: never stored, never made on open, never acts; marked as written by a model from mail |
| Reminders and mute | Decided on 2026-12-20: build both. What they store goes into "Who could see what" |
| Arrival choices | Decided on 2026-12-20: build both, each off by default. Contacts and invitations never arrive done |
| Calendar | Decided on 2026-12-20: Insert times, and a conflict count when an invitation opens. Full calendar access is asked for on first use. CAL-11 says when the calendar is read |
| Phase and areas | Proposed: `p10`; SNIP, FUP, LATER and AI added; the lint takes two-digit phases; `MAX_LINES` 900 |
| Undo window | Proposed: 5 to 30 s, 8 at first, synced, still on the device. It also governs invitation answers |
| Send and mark done | Proposed: synced, off at first. It marks done when the vault says sent, so Undo send leaves the message where it was |
| Block and junk | Proposed: one step, one Undo; the block stays |
| Snippets | Proposed: a sealed versioned table, owner only, kept out of `changes`. `;` plus a tap, and a sheet. Signatures are a kind of snippet |
| Caret PR | Proposed: merged before snippets, signatures and Intro ship |
| Replied | Proposed: on the device only; nothing below the floor; "No reply found", not "No reply yet" |
| What counts as an answer | Proposed: any arriving message, not junk or automatic, naming the sent one in In-Reply-To or References |
| Reminder clearing | Proposed: in a later batch, so the change log does not link reply and sent message |
| Send-later timing | Proposed: a 1-minute cron for this job alone; no Durable Object |
| Edit while scheduled | Proposed: takes it off the schedule first |
| Late or offline schedule | Proposed: goes at once and says it was late |
| Daily cap hit by a schedule | Proposed: waits for the next day, then fails visibly |
| Scheduled-send failure | Proposed: notifies with no content (a change from `src/health/index.ts:73`) |
| Revoke | Proposed: cancels what that device scheduled |
| Ask retrieval | Proposed: keyword search returning card text; no embedding index |
| AI in `mvault` | Proposed: no |
| Calendar family | Proposed: a separate `events.busy` family, busy times only |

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
| Read-receipt requests (MDN), and answering others' | Few answer; widens SEND-01's headers | Never sent, never answered (LST-10). Stage 9's pixel tells opens |
| Per-recipient pixels | One copy goes to everyone; a send per recipient would multiply the 200-a-day cap | One token per message: "opened", not "opened by whom" |
| AI categories, Auto Labels, Auto Reminders | A new clear fact, or a model on all mail | `auto`, rules, splits, reminders you set |
| Summaries made automatically or kept | A model on every message opened; notes with mail were dropped (`docs/SPEC.md:675`) | Summarize on tap |
| Calendar view, creating events, booking links, team scheduling | Dropped (`docs/SPEC.md:669`); a served page could take the passphrase (`:672`) | Add to Calendar (CAL-03); Insert times |
| Dates from plain mail into the calendar | Needs a date detector in LeanNative | Copy the date |
| Contact enrichment (photos, LinkedIn) | Sends addresses to a third party | The sender panel and Everything from… |
| Labels, Move, Star | Would be new sealed tags | To read, boxes, splits |
| Team features: shared snippets, shared drafts, comments | One person (`docs/SPEC.md:24`) | Nothing |
| Snippet attachments | Files are sealed per draft (`lean/Vault/Write.lean:63-72`) | Later, by copying |
| Hosted MCP, assistants sending or scheduling | The Worker cannot open mail; CLI-06 | `mvault --as NAME mcp` on the owner's Mac: read, draft and act (CLI-18) |
| Auto Bcc, CRM | Not one person's mail | Nothing |
| A Mac as outbox for send later | WORK-03..08 were withdrawn (`docs/SPEC.md:572-583`) | The Worker cron |
| Server-side undo send | Hands the Worker clear text earlier, on every message | The device's window, 5 to 30 s |

## Beyond the first plan: the rest of Superhuman

This section says how much of Superhuman v3 has, and adds the rest to this plan. The table maps each current Superhuman mail feature to where it stands. Stages 6 to 13 below build what is new.

| Superhuman feature | Here | Where |
|---|---|---|
| Split inbox | Planned | Stage 5, now with a built-in Invitations split |
| Keyboard shortcuts, ⌘K | Built, not shipped | Stage 3 (QCK-01, QCK-02, QCK-04); ⌘K on an iPad and a Mac |
| Select all, select all from here, mass archive | Built, not shipped | Stage 3 (QCK-03), with "Select all from here" |
| Snooze | Shipped | LIFE-06/07 (`docs/SPEC.md:298-301`) |
| Undo send | Shipped, 8 s fixed | SEND-10. A 5 to 30 s setting in stage 6 |
| Send + Mark Done | New | Stage 6 |
| Get Me To Zero | Shipped | Done all (ACT-06) and the results bar (BULK-08). A "Done all older than 30 days" preset in stage 6 |
| Block, and junk what is here | Half shipped | Block is JUNK-06. Both in one step in stage 6 |
| Unsubscribe, and archive their mail | Shipped | UNS-02/03/08, BULK-07 |
| Auto Archive (a list of senders) | Shipped | RULE-01/02 |
| Auto Archive (automated mail) | New | Stage 10, without a model, off by default |
| VIP / important-only notifications | New | Stage 10: notify for contacts only, off by default |
| Invitations: answer, add to calendar | Shipped | CAL-01/03/04/06. Stage 6 makes answers land with organizers (CAL-13) |
| Block tracking pixels, show other images | Shipped, made finer | LST-10 holds back every remote image today. Stage 6 tells trackers from pictures, and never fetches a tracker unless you allow it |
| Snippets | New | Stage 7 |
| Signatures | New | Stage 7 |
| Instant Intro | New | Stage 7 |
| Follow-up reminders | New | Stage 8 |
| Mute conversation | New | Stage 8, as a rule kind |
| Read statuses (opens) | New | Stage 9: a pixel served by the Worker, on by default. Stage 8 adds "Replied / No reply found" beside it |
| Send later | New | Stage 11 |
| Instant Reply, Auto Drafts, Write with AI | New | Stage 12, on tap. PCC on iPhone and iPad, the device model on the Mac |
| Auto Summarize | New, on tap only | Stage 12. Summaries made on open are left out |
| Ask AI | New | Stage 12 |
| Share availability, conflicts | New | Stage 13: Insert times, and a conflict count when an invitation opens |
| Calendar sidebar, day view, create event, booking links, team scheduling | Left out | See What is left out |
| Auto Labels, AI categories, Auto Reminders | Left out | See What is left out |
| Contact pane: history | Shipped | The sender panel and Everything from… (`app/App/SortView.lean:88-100`) |
| Contact pane: social enrichment | Left out | See What is left out |
| Offline | Shipped | OFF-01..04 |
| Swipes, auto-advance | Shipped | ACT-09, LST-17 |
| Several accounts | Shipped, one vault | GML-01 |
| Autocorrect | From the system | The letter field has it on (LeanNative `LeanNativeShell/Render.lean:620`) |
| Labels, Move, Star | Left out | To read and boxes cover it |
| Mail MCP | On the owner's Mac | `mvault --as NAME mcp` (CLI-18), without sending |
| Team features, shared snippets | Left out | One person (`docs/SPEC.md:24`) |
| Auto Bcc, CRM | Left out | Not one person's mail |
| Formatted writing, conversation view, read-receipt requests | Left out | See What is left out and `docs/SPEC.md:27,662` |
| Go agents, Daily Briefs, Docs | Left out | Not mail |

**The order.** It was decided on 2026-12-20 to leave the order to this plan, so the cheapest and safest stages come first.

| Stage | What | Size | New clear fact | Migration | LeanNative |
|---|---|---|---|---|---|
| 6 Small wins and tracker control | Undo-send window 5 to 30 s; Send and mark done; block and junk in one step; "Done all older than 30 days"; read notices named; invitation answers inline (CAL-13); you decide every tracker fetch | 1 to 1.5 weeks | none | none | 1 PR (letter images by list) |
| 7 Writing fast | Snippets, signatures, Instant Intro | 1.5 to 2 weeks | snippet id, version, time | 0016 | 1 PR (caret kept when text is set) |
| 8 Replies | "Replied by X / No reply found" (device only); "Come back if nobody answers"; Mute conversation | 2 weeks | reminder due; a rule for a conversation | 0017 | none |
| 9 Read statuses | Your sent mail carries a pixel served by the Worker | 1.5 to 2 weeks | which sent message was opened, when, by which kind of fetcher | 0018 | none |
| 10 Arrival choices | "Automated mail arrives done" and "Notify for contacts only", both off by default | 3 to 4 days | what `ruled` and `notices` imply | none | none |
| 11 Send later | Scheduled send by a 1-minute cron; a sealed copy in R2 while it waits | 2 weeks | due time; a Worker-readable copy while waiting | 0019 | none |
| 12 Apple Intelligence | Summarize, Draft a reply, Rewrite, Ask; only on tap, never stored, never acts. PCC by default on iPhone and iPad, the device model on the Mac | 3 to 4 weeks | none (PCC sees what you ask about) | none | none |
| 13 Calendar | "Insert times" from busy times; an invitation says "2 other things at this time" | 2 weeks | none | none | 1 PR (`events.busy`) |

Stage 6 first sketched no LeanNative change. Control of trackers needs one: see stage 6.

Migration numbers assume stage 5's `splits` migration is not in yet. If it lands first, it takes 0016, and stages 7, 8, 9 and 11 move up one, to 0017 to 0020.

## Stages

**Spec first, in every stage.** Each stage starts with its SPEC entries and ends when they are cited in `docs/COVERAGE.md`.

### Spec mechanics and spike (before stage 1)

The spec mechanics are done, with stage 1. The spike's results are not in `docs/VAULT.md` yet.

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

Shipped.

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

Shipped.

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

**What the person does.** Single keys as listed above; the chords stay. ⌘-click and ⇧-click choose rows, and a bottom bar says "37 chosen: Done · Expire · Unsubscribe from 12 · Everything from these senders…". A phone gets Select. ⌘A chooses every row shown, and "Select all from here" (⇧⌘A, or in the bar) chooses the current row and every row below it. Neither acts while a field is being typed in. ⌘K opens a field: "unsub", "done from:@linkedin.com", "go lists".

**How it works.**
- **Keys.** A node has one key today (`LeanNative/Html.lean:102-110`). The shell makes one `UIKeyCommand` per node (`LeanNativeShell/Render.lean:2407-2418`).
  - Message-bar buttons already carry chords (`app/App/View.lean:262-275`), so letters need several keys per node.
  - Keys without cmd or ctrl are refused while a field is being typed in (`Render.lean:2455-2465`).
  - j/k go beside ↓/↑ on the existing arrow buttons (`app/App/View.lean:225-227`).
- **Multi-select.** `picked : Std.HashSet String`, drawn with `Html.chosen`, added with `Html.onClickWith` (`Html.lean:373-381`). Actions go through the stage 1 bulk path, so one Undo. "Everything from these senders" opens one multi-target sheet.
- **Select all from here.** A pure range over `Model.shown` from the current row to the end. It chooses only rows shown; for mail beyond them, the bar offers "Everything from…" or the results bar.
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
- Built-in splits: People (contacts), Automated (`Env.auto`) and Invitations (mail with an invitation, as `has:invite` finds it).
- Splits appear in the sidebar on iPad and Mac, and as a picker on a phone.
- Each split's Done all opens the bulk sheet over `in:inbox <terms>`.
- Optionally, the Inbox hides what splits take.

**How it works.**
- **Storage.** A split is a sealed stored query in a new `splits(id, epoch, sealed, at)` table.
- **Drawing.** A matcher over held Inbox rows handles `from:`, `list:`, `auto`, invitations and known contacts. It is computed once per change.
- **Invitations.** The built-in split reads the envelope's `invite` on held rows (`app/App/Store.lean:44`), the same mark `has:invite` uses (`lean/Vault/Search.lean:82`). It costs no server change.
- **Counts.** The total is from the split's last whole search, with its date (LST-03). When splits hide mail, the Inbox count is labelled "of which N in splits".
- **Notifications.** The server cannot tell sealed splits apart, so split mail notifies as Inbox mail does. There is no per-split notification choice.

**Changes by part.**
- **Server:** a migration (`0016_splits.sql` if it lands before stage 7), `src/sort/splits.ts`, and `plans.test.ts` lookups.
- **App:** `app/App/Store.lean` (`Lst.split`), `app/App/Model.lean`, `app/App/View.lean` (:146-154, the picker, Pin as split), a Splits page.
- **LeanNative:** none.
- **Ships as:** a Worker deploy, then TestFlight.

### Spec mechanics for p10

- `p10` is "the rest of Superhuman". The lint accepts one-digit phases only, so widen it:
  - the ENTRY regex, `p\d` to `p\d+` (`scripts/spec-lib.mjs:18`);
  - the finished-phases test (`:53`);
  - the phase note (`docs/SPEC.md:12-15`).
- Add `SNIP`, `FUP`, `LATER` and `AI` to `AREAS` (`scripts/spec-lib.mjs:9-13`). IDs allow 2 to 5 letters (`:17`), so `REMIND` cannot be used. Everything else extends existing areas.
- Raise `MAX_LINES` from 720 to 900 (`:14`). SPEC has 683 lines. QCK and SPL still have to go in, and stages 6 to 13 add about 45 entries and reword about 15.
- Add a `test/node/spec-lint.test.ts` case for `p10`.
- Each stage that stores something new amends the clear facts (`docs/SPEC.md:43-60`) and "Who could see what" (`:29-38`) in the same PR.

### 6. Small wins and tracker control (app, prefs, one Worker fix, one LeanNative PR)

**What the person does.**
- Built first, on their own: the undo-send time, "Send and mark done", and "Block and move N to Junk" (SEND-10, SEND-19,
  BULK-13). The rest of this stage is still to do.
- Settings → Sending:
  - "Undo send for: 5 / 8 / 10 / 20 / 30 seconds".
  - "Send and mark done": once a reply or a forward has gone, the message it answers is marked done.
- On a sender panel: "Block and move 214 to Junk", in one step with one Undo.
- On the Inbox: a "Done all older than 30 days" preset.
- A read notice from someone's mail program says "A read notice", not "A delivery report".
- Answers to invitations land in Google, Outlook and Apple calendars.
- **You decide every tracker fetch.** Never is the default.
  - "Show 3 images from the web" (⌥⌘I) now loads pictures only. The bar then reads "3 pictures loaded · 2 trackers never loaded".
  - This message: "Load trackers too (the sender will know you opened it)". It asks first.
  - This sender: "Always load pictures from news@shop.example". Trackers stay off unless "and trackers" is also ticked.
  - Everywhere (Settings → Privacy): Trackers "Never (default) / Ask each time / Allow". Pictures "Ask (default) / Always from contacts / Always".
  - Each choice shows on the message it changes, and can be taken back there.

**How it works.**
- **Undo window.**
  - Add a synced `undoSeconds` to `Prefs` and `CHECKS` (`src/store/prefs.ts:8-44`). Values are 5 to 30; 0 is refused (SET-05, `docs/SPEC.md:525`).
  - Perform's `.leave` sleeps that long instead of 8 s (`app/App/Perform.lean:1278`). Invitation answers take the same path, so CAL-04 follows it too (`app/App/Sort.lean:39-52`).
  - Leaving the app still sends at once (`app/App/Step.lean:183-187`). The setting's text says so: on an iPhone a long window helps little.
- **Send and mark done.**
  - Add a synced `sendDone` pref.
  - When the vault says "sent" (`app/App/Write.lean:141`) and `draft.answers` is set (`lean/Vault/Write.lean:84,184,188`), the app performs `done` on that id through the usual op, with its own Undo.
  - Undo send, a refused send or an unknown result leave the message where it was.
  - If the message is not held, `applies` drops it (`app/App/Model.lean:927-930`), so nothing happens and nothing is said.
- **Block and junk.**
  - Block (`app/App/SortView.lean:99`), then the stage 1 scan for that sender or domain.
  - Then Move N to Junk over the chunked path, with one Bulk record and one Undo.
  - The block stays until it is removed on its own.
- **Preset.** It opens the bulk sheet over `in:inbox before:<30 days ago>`, which already works (`app/App/Bulk.lean:449-491`).
- **Read notice.** Today any `multipart/report` is "A delivery report" (`app/App/Letter.lean:31-33`). Test the content type for `report-type=disposition-notification`.
- **Trackers told apart from pictures.**
  - Today LST-10 loads no remote content until you ask, and counts what it held back (`app/App/Letter.lean:19`, `app/App/View.lean:329`). One tap then lets every remote image load, trackers included. The letter view takes a yes or no (LeanNative `LeanNative/Html.lean:231-233`), and yes opens all of `http:` and `https:` to images (`LeanNativeShell/Render.lean:772-775`).
  - A pure `Vault.Trackers.classify` in new `lean/Vault/Trackers.lean` lists each remote image of the HTML and marks it a tracker when any of these is true:
    - it is 1×1 or 0×0, or hidden by style;
    - its host is on a bundled list of known tracking hosts;
    - its URL carries a per-recipient token (a long opaque path or query on an `open`/`track`/`pixel`-style path).
  - When it cannot tell, it says tracker.
  - `Vault.Trackers.fetchList` takes the classified images and the allowances (this message, this sender, everywhere) and returns the URLs that may load. Theorem `fetched_only_allowed`: a tracker is never in the fetch list unless its own allowance is on.
  - **The LeanNative PR:** the letter view takes that list instead of a yes or no. The shell blocks every fetch but those exact URLs, so an image the classifier never saw is not fetched either. Taking trackers out of the HTML in the app would not be enough: whatever that missed would load.
  - The one count `remoteImages` (`app/App/Letter.lean:19`) becomes two, pictures and trackers, from the classifier.
- **Where the choices live.**
  - Trackers and Pictures everywhere are two synced prefs. A missing value means Never and Ask, so no build loads more than today.
  - Per-sender allowances are one synced pref holding a list sealed on the device, as a draft is. The vault stores it and cannot read it. It carries a version. A stale write is refused as `changed`, and one sealed under an old key as `raced`, as drafts are (`src/send/drafts.ts:63-117`). There is no per-sender image choice today; SPEC lists one as possible later (`docs/SPEC.md:662-663`).
  - A per-message choice lasts while the message is open, as `remote` does today (`app/App/Model.lean:932,967`).
  - The classifier is shared Lean, so `mvault show` can name trackers the same way.
- **Your own pixels never count you.** Stage 9's pixel is a tracker to the classifier, and the app never fetches its own vault's pixel host. A Sent copy never carries the pixel.
- **Invitation answers (CAL-13).**
  - Today the REPLY goes as an attached `invite.ics` (`src/send/mime.ts:30-33,102-107`; `src/send/send.ts:202-207`), and nobody has checked that organizers record it (`docs/APP.md:207`).
  - Send multipart/alternative instead: text/plain plus `text/calendar; method=REPLY`. Change Gmail's raw MIME and Cloudflare's fields together.
  - First check that Cloudflare's binding takes an inline part that is not an image. If not, keep the attachment on Cloudflare only.
  - The METHOD:REPLY-only guard stays (`src/send/send.ts:103-105`).
  - Rewrite `test/workers/send.test.ts:337-348` with the title `[CAL-13]`.
  - Hand-check against three test organizers, and record the result in APP.md.

**Changes by part.**
- **Server:**
  - `src/store/prefs.ts`: `undoSeconds`, `sendDone`, `trackers`, `pictures`, `pictureSenders`. `trackers`, `pictures` and `pictureSenders` load more only when set to, like `gmailTrash` (`:16-19`). Stage 9's pixel is the one choice that is on when unset, as decided on 2026-12-20.
  - `src/send/mime.ts` and `src/send/send.ts` (CAL-13).
- **Shared Lean:** `lean/Vault/Trackers.lean` (classify, fetchList, theorems), the host list beside it, and tests.
- **App:**
  - `Perform.lean`, `Write.lean`, `Sort.lean`, `SortView.lean`, `Letter.lean`, `Bulk.lean`.
  - `View.lean`: the image bar (:329) and the tracker choices.
  - The Settings view.
  - A journey with a test letter holding pictures and trackers.
- **LeanNative:** 1 PR: the letter view takes the URLs it may fetch, with a testkit test that nothing else loads. Then a pin bump.

**SPEC entries (p10).**
- SEND-10 reworded in place (stays p4): "waits the owner's chosen 5 to 30 seconds, 8 at first".
- CAL-04 gains: an answer waits the same 5 to 30 seconds as a message, and Undo takes it back in that time.
- SEND-19: Send and mark done.
- BULK-13: block and junk in one step, with one Undo.
- LST-08 amended: names read notices.
- LST-10 reworded (stays p3): "Opening a message contacts nobody the owner did not allow, and never answers a request for a read receipt. Remote pictures and trackers are counted apart and replaced, and load only where the owner allowed them (LST-21); a tracker never loads by default."
- LST-21: trackers and pictures can be allowed for this message, this sender or everywhere. Each choice shows where it applies and can be taken back.
- LST-22: a tracker is fetched only when its allowance is on. Proved by Lean `fetched_only_allowed` and the testkit test.
- `docs/SPEC.md:662-663` reworded: "always showing images from a sender" leaves the possible-later list, because LST-21 does it.
- CAL-13: the answer is an inline METHOD:REPLY part.
- SET-01 amended: Settings also covers the undo-send time, Send and mark done, and images and trackers.

**Ships as:** the LeanNative PR (you merge it), a Worker deploy, then TestFlight, each on your yes.

**Size:** 1 to 1.5 weeks and about 900 to 1,200 lines, plus hand tests with three test organizers.

### 7. Writing fast: snippets, signatures, Instant Intro (one LeanNative PR, migration 0016)

**What the person does.**
- In the editor, type `;thx` and choose a snippet with a tap. Or press Snippet in the toolbar (⌥⌘;) and pick one.
- A snippet can add To, Cc, Bcc and a subject. It fills in {first}, {last}, {name}, {email}, {me} and {today}. A missing value stays visible as `[first name]`, and a note says so.
- Settings → Snippets: New, Edit, Remove (asked first), and "Save as snippet" from the editor.
- Settings → Signature: per sending address, or one for all. It goes at the end of new messages and above a reply's quote.
- Instant Intro: in a reply all to an introduction, one button (⇧⌘I, free in `docs/APP.md:156-166`) does three things:
  - moves the introducer to Bcc;
  - moves Cc to To;
  - puts "Moving Ana to Bcc." first.

**How it works.**
- **Storage.**
  - `migrations/0016_snippets.sql`: `snippets(id, state, version, changed_at, epoch, sealed, kind 'snippet'|'signature')`, copied from `drafts` (`migrations/0008_drafts.sql:5-16`).
  - New `src/store/snippets.ts`:
    - `GET /api/snippets?since=`;
    - `POST /api/snippets {id, was, epoch, sealed}`, with drafts' version and `raced` checks (`src/send/drafts.ts:63-117`);
    - `POST /api/snippets/drop`.
  - All routes are `who: "owner"`. Nothing goes into `changes`, which `read` assistants can page (`src/api.ts:145-152`).
  - Seed the table in the sealing test (`test/workers/ingest.test.ts:52-59`).
- **Shared Lean.** New `lean/Vault/Snippet.lean`:
  - Sealing is bound to `"snippet\n{id}\n{epoch}"`.
  - `fill` adds people with its own lowercase duplicate check. `completed` does no such check (`lean/Vault/Write.lean:57-59`).
  - It refuses to go past 20 people (`:100-117`), sets only an empty subject, never touches sender or files, and appends to `note` (`:88-89`).
  - Also `insertAt`, `trigger?` (only in the text field, never in address lines, where `;` separates people, `:33-36`), and `intro`.
  - Theorem: `intro` keeps the same set of people, with the introducer only in Bcc.
- **Caret (LeanNative PR).**
  - When the app sets a field's text, the shell assigns all of it, which sends the caret and the scroll to the end (`LeanNativeShell/Render.lean:518-520,646-649`).
  - The PR keeps the caret after the changed range, still skipped while marked text is open, with a testkit test.
  - Snippets, signatures above a quote, and Intro's first line all need it, because a reply's typing point is above the quote (`lean/Vault/Write.lean:183`).
- **App.**
  - Snippets are fetched after sync with `since`.
  - The journal keeps them sealed, one line per id: `tidied` needs a per-id key (`app/App/Perform.lean:151-167,208-212`).
  - Suggestions sit in a column that is always there (`app/App/Compose.lean:16-17`).
  - Inserting works offline. Editing a snippet needs a connection and says so (SET-04).
- **mvault:** `snippets` and `snippet NAME --body FILE [--to] [--cc] [--subject] [--off]`, owner only, refusing `--as`.

**Changes by part.**
- **Server:** the migration, `src/store/snippets.ts`, routes in `src/api.ts`, tests.
- **Shared Lean:** `lean/Vault/Snippet.lean` and its tests.
- **App:** Model, Step, Compose, View (Settings pages), Perform, and a Writing journey.
- **mvault:** `lean/Mvault/Snippets.lean`.
- **LeanNative:** 1 PR, then a pin bump.

**SPEC entries (p10).**
- SNIP-01..06: sealed; never expire; `;` trigger with a tap, and a sheet; variables; lines merged within 20 people; owner only.
- SNIP-07: signatures.
- SEND-20: Instant Intro.
- The clear facts gain "for a snippet: its id, its version and when it changed". SEAL-01's list gains snippets.
- Limits: 200 snippets, 20 KB each.

**Ships as:** the LeanNative PR (you merge it), a Worker deploy with 0016, then TestFlight.

**Size:** 1.5 to 2 weeks and 1,600 to 2,000 lines.

### 8. Replies: "Replied", follow-up reminders, mute (migration 0017)

**What the person does.**
- A Sent message says "Replied by Nadia, 12 Dec" or "No reply found".
- When sending, or later on a Sent message, choose "Come back if nobody answers": 1 day, 3 days, a week, or a chosen time.
  - Until then it sits in Snoozed, marked "waiting".
  - If no answer arrives, it returns to the Inbox marked "No answer since 12 Dec".
  - Sending a follow-up clears it and offers the same interval again.
- On any message: "Mute conversation". Later replies in it arrive done, with no notice.

**How it works.**
- **Replied (device only).**
  - A pure `answersTo(held, sentRow)` returns held rows, not sent, whose In-Reply-To or References name the Sent row's Message-ID. Envelopes already carry these (`src/derive/index.ts:32-34`; `app/App/Store.lean:38-42`).
  - It is defined only for a Sent row at or above `Held.floor` (`app/App/Store.lean:299-300`). Snoozed and to-read rows are held below the floor (`:438-441`), so being held is not enough.
  - The header line is worked out on open, as `written` is (`app/App/Model.lean:953`).
  - No server change. It is not a conversation view (`docs/SPEC.md:27`).
- **Reminders.**
  - Add `messages.remind_at` and `b_remind`/`a_remind` in `op_items`, ADD COLUMN only.
  - Op `remind {ids, until}` applies when the message is live, Sent, not junk and `returned=0`, up to 5 years ahead. It sets `remind_at` and `snooze_until` and leaves `done_at` alone, so no Gmail archive is queued.
  - `unremind` undoes it. Unsnooze on a reminder is unremind.
  - Due reminders reach the Inbox as a second page from `messages_snoozed` by `remind_at`, with a count term. `returned` stays untouched: today it drives the Inbox, junk, the judge, sweep, search and By sender (`src/ops/act.ts:128-133,210,234`; `lean/Vault/Search.lean:160`).
  - `/api/send` takes `remind` in the Sent-row INSERT (`src/send/send.ts:263-266`). The reminder rides in the sealed draft (`lean/Vault/Write.lean:74-91,129-135`).
- **Answer detection, on arrival.**
  - It runs only when a reminder or mute count is above 0, as the rules count gates rules (`src/store/ingest.ts:160,165`).
  - It skips mail with no In-Reply-To or References, and junk.
  - It normalizes ids as claims do (`src/derive/index.ts:217`), HMACs them with `MARK_SECRET` (`src/seal/marks.ts:23-35`), and looks them up in `claims`.
  - Clearing happens in a later batch at the next tick, so `changes.seq` does not put the reply next to the Sent message. It is guarded against replays from pending/.
  - Add the missing claim for Gmail's Sent copy in the echo path (`src/store/ingest.ts:145-147`), and test it against real Gmail.
- **Mute.**
  - `rules` gains `kind 'sender'|'talk'`. The mark is the conversation's first Message-ID, scrambled. The subject is sealed for the Rules page.
  - Arrival uses the same detection. A match arrives done, with no notice, written to `ruled` (`migrations/0014_rules.sql:19-25`).
  - It is listed and removable on the Rules page.

**Changes by part.**
- **Server:**
  - `migrations/0017_replies.sql`.
  - `src/ops/act.ts`, `src/store/ingest.ts`, `src/send/send.ts`, `src/sync/log.ts`, `src/sync/lists.ts`, `src/sort/rules.ts`, `src/jobs/tick.ts`.
- **Shared Lean:**
  - `answersTo`, `Draft.remind`, `Marks.remind`.
  - `is:waiting` (`lean/Vault/Search.lean:83,157-158`).
  - `mvault remind/unremind`, copied from snooze (`lean/Mvault/Commands.lean:51-52,373-374`).
- **App:** Model, View (the header line, and "waiting" beside "back …" at `app/App/View.lean:71`), Compose (the Remind button), Step, and the Rules page.
- **LeanNative:** none.

**SPEC entries (p10).**
- SEND-18: Replied / No reply found.
- FUP-01..07: set when sending or on Sent; waits in Snoozed; what counts as an answer; a follow-up carries it; only due times are stored; Gmail too; `act` assistants on mail already sent.
- RULE-05: mute a conversation.
- Words for the Inbox gain due reminders as a second exception beside RTE-12.
- The clear facts gain "when a reminder is due" and "a rule for a conversation". "Who could see what" says that the time a reminder was cleared is visible, and so roughly when an answer came.
- SRCH-04 gains `is:waiting`.

**Ships as:** the migration, a Worker deploy, then TestFlight.

**Size:** about 2 weeks. Replied is 2 to 5 days, reminders 1 to 1.5 weeks, and mute about 3 days on the same detection.

### 9. Read statuses: a pixel served by the Worker (Worker and app, migration 0018)

**What the person does.**
- A Sent message says "Opened 3 times, first Tue 14:02", or "Not opened yet".
- The Sent list shows a small "opened" mark.
- In the editor, a switch "Know when it is opened" turns the pixel off for this message. It starts as Settings says.
- Settings → Sending: "Know when my mail is opened", on by default.
- When Apple's proxy fetched it, the line says "Opened (Apple Mail may open mail by itself)".

**How it works.**
- **Sending.**
  - Sent mail becomes multipart/alternative: the plain text as today (`src/send/mime.ts:101`), plus a plain HTML copy of the same words with one `<img>` at the end. No styling and no other remote content.
  - Both ways change: Gmail's raw MIME (`compose`, `src/send/mime.ts:95-108`) and the Cloudflare binding's fields (`src/send/send.ts:202-207`). If the binding refuses an HTML part, mail sent through Cloudflare goes without the pixel, and its Sent message says "Opens are not known for this one".
  - An invitation answer (sent as CAL-13 says), an unsubscribe request (UNS-10), or a message with the switch off carries no pixel and no HTML copy.
  - The sealed Sent copy is made before the pixel is added, so opening your own Sent mail never counts.
- **The pixel.**
  - One random 128-bit token per sent message. There are no per-recipient tokens: one copy goes to everyone, and a send per recipient would multiply the 200-a-day cap. So it says "opened", never "opened by whom".
  - It is served at `/p/<token>.gif` on a hostname of its own, such as `px.mail.example`, which Cloudflare Access does not cover. The route is matched before the Access check, as `/health` is (`src/index.ts:12-27`, KEY-14). The vault's own hostname (`wrangler.jsonc:17`) never appears in sent mail.
  - It returns the same 43-byte GIF with `no-store` for any token, known or not, and does nothing else. A fetch carrying an Access assertion or a device's credential is not counted.
- **What is stored.** Migration `0018_opens.sql`:
  - `pixels(token PK, msg)`, with an index on `msg`;
  - `opens(token, at, via)`, where `via` is only `direct`, `apple`, `google` or `other-proxy`, read from known proxy ranges and user agents;
  - no IP and no full user agent;
  - rate-limited, with at most 50 opens kept per message;
  - erase deletes both with their message (`src/jobs/tick.ts`).
- **Reading.** Sent rows from `/api/rows` carry the first open and the count, for the owner only. Assistants with `read` do not see opens.
- **Honesty about proxies.** Apple Mail Privacy Protection fetches images when mail arrives, opened or not. Gmail fetches once through its proxy and caches. So `via=apple` is said as above, and a Gmail reader's later opens may not show. Mail sent through Gmail keeps the pixel in Gmail's own Sent folder. Opening it there fetches the pixel through Google's proxy and counts as an open by `google`, and the Sent line says this can be you.

**Changes by part.**
- **Server:**
  - `migrations/0018_opens.sql`.
  - New `src/send/opens.ts`: the public route, the token check, `via`, the rate limit.
  - `src/index.ts`: the route before Access, beside `/health`.
  - `src/send/mime.ts`, `src/send/send.ts`: the HTML copy and the token; the Sent copy without it.
  - `src/store/prefs.ts`: `pixel`, on unless set off.
  - `src/api.ts`: opens on Sent rows, owner only.
  - `src/jobs/tick.ts`: erase.
  - `wrangler.jsonc`: the pixel hostname as a second custom domain, with no Access application.
  - `docs/VAULT.md`: an Opens section.
- **Shared Lean:** `lean/Vault/Write.lean`: `Draft.pixel`, sent in `Draft.request` (`:129-135`). A request without `pixel` (an older build, `mvault`) goes without one, so no build adds a pixel it cannot show.
- **App:** Compose (the switch), View (the Sent line and the list mark), Settings, Model and Step.
- **mvault:** `mvault show` of a Sent message prints the same line.
- **LeanNative:** none.

**SPEC entries (p10).**
- SEND-01 reworded (stays p4): mail is sent as plain text, with an HTML copy of the same words when it carries a pixel. Writing formatted mail stays out (`docs/SPEC.md:662`).
- SEND-16: sent mail carries an open pixel unless it is turned off in Settings or for that message. The Sent message says how often and when it was opened, and by which kind of fetcher.
- SEND-17: for opens, only when and by which kind of fetcher is stored: no address, IP or user agent. The owner's own fetches never count.
- KEY-14 amended: the pixel's hostname answers anyone with the same image, and says nothing else.
- The clear facts gain "for a sent message with a pixel: when it was fetched, and by which kind of fetcher".
- "Who could see what" gains a row: whoever gets the owner's mail and loads its images tells the vault when it was opened.

**Ships as:** migration 0018, the pixel hostname, a Worker deploy, then TestFlight, each on your yes.

**Size:** 1.5 to 2 weeks and about 800 lines, half Worker.

### 10. Arrival choices: automated mail, quieter notifications (Worker and app, no migration)

**What the person does.**
- Settings → Rules: "Automated mail arrives done". This covers list, bulk and Auto-Submitted mail from people not in your contacts. It starts off.
- Settings → Notifications: "Notify for: all new mail / only my contacts". It starts at all new mail.

**How it works.**
- **Automated mail.**
  - The Worker already works out `auto` on arrival (`src/derive/index.ts:191-192`).
  - With the pref on, such mail that is not junk, not from a contact and not an invitation arrives done. It sends no notice and is written to `ruled` under a fixed mark, so the Rules page shows it and Return works.
  - Receipts and sign-in codes are automated too, which is why it starts off.
- **Notify for contacts only.**
  - The notices INSERT (`src/store/ingest.ts:286-292`) adds a check against `rulings` with `what='known'` (`migrations/0009_sorted.sql:12-19`).
  - Sender marks are used during arrival and not kept per message. So a notice row then says, while it stays, that the sender is a contact. That is a new inference.

**Changes by part.** `src/store/prefs.ts`, `src/store/ingest.ts`, `src/sort/ruled.ts`, Settings in the app, and tests in `rules.test.ts` and `ingest.test.ts`.

**SPEC entries (p10).**
- RULE-06: automated mail can arrive done.
- NTF-06: notify for contacts only.
- NTF-01 reworded. The clear facts say what `ruled` and `notices` now imply.

**Ships as:** a Worker deploy, then TestFlight.

**Size:** 3 to 4 days.

### 11. Send later (Worker, migration 0019, a new secret)

**What the person does.**
- In the editor, press "Send later" (⌥⌘D, beside ⇧⌘D for Send; ⇧⌘L is To read, `docs/APP.md:159`). Choose tomorrow 08:00, Monday 08:00, or a day, hour and minute. The zone is shown.
- A Scheduled section at the top of Drafts, the same on every device, lists rows like "Sends Tue 08:00 · To Maya". Each has Send now, Change time, Edit and Cancel.
- The message goes at its time with every device asleep. If it fails, it returns to Drafts and you are notified "MailVault needs you", with nothing about the message.

**How it works.**
- **Scheduling.**
  - `POST /api/later` is for owner devices only. It takes the `/api/send` body plus `due`, and runs `read()` and `wayOf` (`src/send/send.ts:83-122`).
  - It seals the JSON with AES-GCM, using an HKDF key from a new `LATER_SECRET` bound to `later\n<id>`. This is the `GMAIL_SECRET` pattern (`src/gmail/accounts.ts:27-53`).
  - The sealed copy goes to R2 at `l/<id>`. It is never in D1 or Durable Object storage, because both keep history (LIFE-04).
  - One batch takes the draft at `was`, sets `drafts.due_at` and inserts `later(id, draft, by, due_at, state waiting|sending|done|failed|cancelled, code)`.
- **Frozen while scheduled.** `save`, `drop`, `putFile`, `dropFile` (`src/send/drafts.ts:147-157`, which has no state check today) and the `/api/send` claim all add `due_at IS NULL` and answer `scheduled`. The app tells that apart from SEND-04's `changed`.
- **Timing.**
  - A second cron runs every minute for this job alone. Today `src/index.ts:34` ignores `event.cron` and runs every job (`src/jobs/tick.ts:105-126`), so it must dispatch on it.
  - No Durable Object is needed for "within a minute".
- **Leaving.**
  - The job claims due rows, opens `l/<id>` and calls `send()`. Its claim now accepts a scheduled draft and clears `due_at`.
  - Failures before the claim (`wait` from the 200-a-day cap, `reconnect`, `file-missing`, `cannot-send-as`; `src/send/send.ts:218-253`) write no `sends` row. The row handles them itself: the cap waits for the next day; the others are marked failed with a code and returned to Drafts.
  - Refused and unknown follow SEND-13. `l/<id>` is deleted when the row ends.
  - A failure raises a health need that notifies. That deliberately reverses `src/health/index.ts:73`.
- **Cancel.**
  - `POST /api/later/cancel` moves a row from waiting to cancelled, clears `due_at`, bumps the version and deletes `l/<id>`. Once sending has begun it answers `already`.
  - Edit and Change time cancel first.
- **Revoke.** `revoke()` (`src/keys/holders.ts:296-323`) cancels, in the same batch, the waiting rows whose `by` is the revoked device (KEY-10, `docs/SPEC.md:123`).
- **mvault.** `drafts` shows `due`. Owner-only `unschedule`. No scheduling from the command line (CLI-06).

**Changes by part.**
- **Server:**
  - New `src/send/later.ts`.
  - `send.ts`, `drafts.ts`, `api.ts`, `index.ts` (cron dispatch), `health/index.ts`, `keys/holders.ts`.
  - `wrangler.jsonc`: the cron (`:21`) and `LATER_SECRET`. Staging has no `send_email` (`:53-71`).
- **App:** a `.later` fate in `Desk.lean`, Write, Compose, a send-time sheet with its own state (the snooze sheet is tied to snooze and has no minutes, `app/App/View.lean:84-95`), Step and Perform.
- **Shared Lean:** `lean/Vault/Write.lean`.
- **LeanNative:** none.

**SPEC entries (p10).**
- LATER-01..07: schedule, list, change and cancel on every device; goes with every device asleep; a failure returns it to Drafts and notifies with no content; late goes at once and says so; revoking a device cancels what it scheduled; the copy is sealed with its own secret, deleted on send or cancel.
- SEAL-01, the clear facts, SEAL-03 and the row for whoever controls the Worker (`docs/SPEC.md:34`) amended in place (they stay p2): a scheduled message is readable by the Worker while it waits.
- `docs/SPEC.md:3-4`, `docs/VAULT.md:195` and `wrangler.jsonc:18-19` reworded.
- Limits: "Send later | 1 year ahead".

**Ships as:** a Worker deploy with the new secret and cron, then TestFlight.

**Size:** about 2 weeks.

### 12. Apple Intelligence: summarize, draft a reply, rewrite, Ask (app only)

**What the person does.**
- On an open message: "Summarize" gives 3 to 5 lines. It says which model wrote them ("Apple's cloud" or "this device"), and "only the first part was read" when cut.
- "Draft a reply", with an optional line ("yes, Tuesday works"), opens the editor filled in.
- In the editor, rewrite: shorter, friendlier, formal, fix.
- Ask: "When does the lease renew?" The answer names each message it used, a tap away, and says how far it looked.
- Settings → This device: "Use Apple's cloud (Private Cloud Compute)", on by default on iPhone and iPad. The Mac has no such switch.

**How it works.**
- **Which model.**
  - iPhone and iPad ask Private Cloud Compute first, and fall back to the device model where PCC is not there (iOS below 27, or no answer in time). The junk judge does this today (`app/ios/JunkJudge.swift:128-157`), with the same deadlines.
  - The Mac uses only the device model. Its build does not claim PCC (`app/App/Project.lean:30-37`; `app/ios/JunkJudge.swift:75-77`).
  - The per-device switch turns PCC off; then only the device model answers. It covers the junk judge too, so one switch says whether mail goes to Apple's cloud.
  - Below iOS 26 there is no model, and the buttons are not shown (`app/ios/JunkJudge.swift:9-12`).
- **Bridge.**
  - The one bridge class (`app/ios/JunkJudge.swift:1-11`) gains `ai.*` ops with `@Generable` answers. Errors are told by name only (`:12-13`).
  - New `app/App/Ai.lean` mirrors `app/App/Judge.lean`.
- **Only when tapped.** Nothing is made on open (LST-10, `docs/SPEC.md:171`). Nothing is kept: answers live in memory for the open message.
- **Ask.**
  - The model writes queries, which are checked against SRCH-04's filters. Unknown filters would turn into required words (SRCH-05).
  - `Vault.search` must also return each hit's cut card text. Today it returns rows only (`lean/Vault/Search.lean:243-244,283-291`). It is shared with `mvault`, so they stay in step (SRCH-10).
  - It never posts `/api/seen` (`docs/VAULT.md:233`). It follows SRCH-06's wording and needs a connection (OFF-01).
- **Rewrite.**
  - First test Apple's Writing Tools in the letter field, on a device and on the Mac. The shell's text reconciliation guards only marked text (`LeanNativeShell/Render.lean:646`).
  - Build buttons if Writing Tools fight the shell, or if the PCC switch must cover rewriting.
- **Output never acts.** It only fills text you see. It is marked as written by a model from mail (CLI-11), and a Phishing label stays above any summary.
- **Model junk judging stays separate.** It needs `src/sort/verdicts.ts:26-37` fixed so a model can never lower a rules warning (`docs/SPEC.md:660`).

**Changes by part.**
- **App:** `app/ios/JunkJudge.swift` (extended), `Ai.lean`, an Ask screen (not called `ask`, which names alerts at `app/App/View.lean:113-117`), View, Model, Step, Perform, Compose, and the switch in Settings, for this device (SET-03). Entry points also go through stage 3's ⌘K.
- **Shared Lean:** `lean/Vault/Search.lean`.
- **Server:** none. The switch is for one device.
- **LeanNative:** none required.

**SPEC entries (p10).**
- AI-01..09: on tap only; never made on open; never stored; says which model; output only fills text the owner sees, marked as from a model; Ask names what it used and how far it looked, and posts no openings; PCC on iPhone and iPad unless turned off for that device; the Mac uses only the device model.
- SET-01 amended: the PCC switch, for this device.
- `docs/SPEC.md:659-660` reworded: Apple's models, on the device, or Private Cloud Compute on iPhone and iPad unless it is turned off. A model may still add a warning, never remove one.
- "Who could see what" gains a row: Apple's Private Cloud Compute reads the text of what the owner asks about, and of what the junk judge looks at, while it answers, on an iPhone or iPad with the switch on.

**Ships as:** TestFlight for iPhone and iPad, then the Mac build, each on your yes.

**Size:** 3 to 4 weeks. The simulator cannot generate text, so the model paths need device runs.

### 13. Calendar: Insert times and conflicts (one LeanNative PR)

**What the person does.**
- In the editor, press "Insert times": choose 30 or 60 minutes and the next 3, 5 or 10 working days. Free slots go into the body as plain text.
- An invitation says "2 other things at this time", with no titles.
- iOS asks for full calendar access the first time either is used. Until it is granted, an invitation shows "Check my calendar" instead of the count, so a stranger's mail never brings up the prompt.

**How it works.**
- **LeanNative.**
  - A new family, `events.busy`, apart from `calendar.add` (`LeanNativeShell/Capabilities.lean:338`), because requirements are checked per family (`LeanNativeShell/Manifest.lean:376-379`).
  - It takes a time range and returns only start, end and all-day for busy events. No titles, places or people.
  - The app adds the usage text (`app/App/Project.lean:29`) and the Mac entitlement (`:37`).
  - A Debug fixture works like `LEANNATIVE_PICK` (`app/Journeys/Host.lean:24`).
- **Shared Lean.** A pure `lean/Vault/Free.lean`:
  - `slots`, with theorems: slots lie within working hours, overlap no busy time, and are long enough.
  - `conflicts`: how many busy events overlap an invitation's time.
- **When the calendar is read.** When Insert times is pressed, and when an invitation opens once access is granted. For an invitation, only that day's busy times are read.
- **Nothing leaves the device** except the text you send. No Worker, D1 or `mvault` change.

**Changes by part.**
- **LeanNative:** 1 PR (`events.busy`, with a testkit test), then a pin bump.
- **Shared Lean:** `lean/Vault/Free.lean`.
- **App:** Compose (Insert times), the invitation view (`app/App/SortView.lean:106-126`), `Project.lean`, Perform and Step.

**SPEC entries (p10).**
- CAL-11: Insert times puts free times in as plain text. The calendar is read for busy times only: when Insert times is pressed, and when an invitation opens once access is granted. Nothing of it leaves the device but the text sent.
- CAL-12: an invitation shows how many other events are at its time, with no titles.

**Ships as:** the LeanNative PR (you merge it), then TestFlight and the Mac build, each on your yes.

**Size:** about 2 weeks.

## New and changed SPEC entries

The tables below are stages 1 to 5, and all their new entries are `p9`. Stages 6 to 13 list their entries in their own sections, all `p10`. Each is proved by a test or journey step whose title ends in `[ID]`.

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
| QCK-02 | Letters typed in a field never act | Journey typing "exit#" in Search and a draft [QCK-02] |
| QCK-03 | Several messages can be chosen, also all shown at once or all from here down; one action on them is one Undo | Journey [QCK-03] |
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
| SPL-04 | A pinned split shows the held mail Search finds for its words (People, Automated and Invitations are built in, outside this) | app-tests property [SPL-04] |
| SPL-05 | Three splits are built in: People, Automated and Invitations | Journey [SPL-05] |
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
| Before stage 1 | Done: decisions 1 to 18 decided on 2026-12-18, each as proposed. The spike's results are not in `docs/VAULT.md` yet |
| Stage 1 | Done: stage 1 shipped, with its Worker deploy and TestFlight builds |
| Stage 2 | Done: stage 2 shipped, with migrations 0014 and 0015, the Gmail Trash switch (GML-16) and TestFlight builds |
| Stage 3 | Merge each LeanNative PR; approve each pin bump and the Mac upload |
| Before each of stages 6 to 13 | Say go. Nothing in a stage starts before that |
| Stage 6 | Merge the LeanNative PR (letter images by list); hand-check invitation answers with three test organizers |
| Stage 7 | Merge the caret LeanNative PR; approve migration 0016 |
| Stage 8 | Approve migration 0017; check "Replied" and the Gmail Sent claim against real Gmail |
| Stage 9 | Add the pixel hostname to the Worker, with no Access application on it; approve migration 0018 |
| Stage 11 | Set `LATER_SECRET`; approve the 1-minute cron and migration 0019 |
| Stage 12 | Try each AI action on an iPhone, an iPad and a Mac, with the PCC switch on and off |
| Stage 13 | Merge the `events.busy` LeanNative PR; grant calendar access on the test devices |
| Each stage | Approve each Worker deploy, each TestFlight upload and each merge to `main` |

## What approving this plan allows

- Commits and pushes to a branch per stage, pull requests to `main`, and LeanNative pull requests.
- The SPEC changes listed, including the new areas, `p9`, `MAX_LINES` 720, and the SEAL-02 fix.
- Running tests, journeys, the local vault, and the spike on a throwaway branch.
- For stages 6 to 13: the SPEC changes listed there, including `p10`, the areas SNIP, FUP, LATER and AI, and `MAX_LINES` 900; and the LeanNative pull requests named there. Each of these stages still starts only on your go.

**It does not allow:** merging into `main` or LeanNative, deploying the Worker or running a migration on the live D1, setting a Worker secret, adding a hostname or changing Cloudflare Access, TestFlight uploads, any change to Gmail behaviour, or acting on, unsubscribing from or expiring your real mail. Each of these is your yes, each time. (This covers the plan's own stages.)

## Cost and time

- **Stage 1:** about 2,500 to 3,500 lines, mostly app Lean, plus about 150 lines of Worker.
- **Stage 2:** about 1,200 lines, half Worker.
- **Stages 3 to 5:** about 1,500 lines, plus four or five small LeanNative PRs.
- **Stage 6:** 1 to 1.5 weeks; about 900 to 1,200 lines, plus one LeanNative PR and hand tests with three test organizers.
- **Stage 7:** 1.5 to 2 weeks; 1,600 to 2,000 lines, plus one LeanNative PR.
- **Stage 8:** about 2 weeks.
- **Stage 9:** 1.5 to 2 weeks; about 800 lines, half Worker. D1 gains one row per open, at most 50 per message.
- **Stage 10:** 3 to 4 days.
- **Stage 11:** about 2 weeks. R2 holds one object per waiting message. The 1-minute cron adds about 43,000 Worker runs a month, most finding nothing.
- **Stage 12:** 3 to 4 weeks, with device runs, since the simulator cannot generate text.
- **Stage 13:** about 2 weeks, plus one LeanNative PR.
- **Stages 6 to 13 in all:** about 15 weeks, one stage at a time.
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
- **A tracker the classifier misses loads with pictures.** The host list, the shape checks and "unsure means tracker" are the guards. The letter view fetches nothing outside the list, so an image the classifier never saw stays unloaded.
- **Opens are not proof.** Apple Mail Privacy Protection fetches images when mail arrives, opened or not, and Gmail's proxy fetches once and caches. "Opened" can be false, and later opens can be missed. The app says so when `via=apple`.
- **The pixel route is public, outside Access.** It answers anyone with the same 43-byte GIF and stores only the open. A bug there is reachable from the internet. Its hostname is in every message you send, so it must not be the vault's own. Some spam filters count a tracking image against a message; the per-message switch turns it off.
- **PCC needs iOS 27.** Below that, and on the Mac, the device model answers, which is weaker on long mail. Below iOS 26 there is no model at all (`app/ios/JunkJudge.swift:9-12`). PCC's availability and limits are Apple's.
- **Send later gives the Worker a readable copy while it waits.** Whoever controls the Worker can read scheduled mail early, for up to a year ahead. The copy is sealed with `LATER_SECRET` and deleted on send or cancel, so a copy of R2 alone opens nothing.
- **Reminders and mute read arriving headers.** The time a reminder was cleared shows roughly when an answer came.
- **Calendar access is full access.** iOS has no read-only grant, even though the app reads busy times only.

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
- **Trackers:** a test letter with pictures, 1×1 images, hidden images, known tracking hosts and odd forms. With every choice, the testkit sees no fetch outside the fetch list.
- **Pixel:** a sent message opened directly, through a fake Apple proxy and a fake Google proxy; unknown tokens; 60 opens for one message; the owner's own Sent copy opened. Only kinds of fetcher and times are stored.
- **Snippets:** `;` in an address line never triggers; a snippet that would pass 20 people is refused; a stale save answers `changed`.
- **Reminders and mute:** an answer naming the Sent message clears the reminder at the next tick, not in its arrival batch; a junk or automatic answer does not; a muted conversation's reply arrives done, with no notice.
- **Arrival choices:** with both on, a contact's automated mail and a stranger's invitation still reach the Inbox, and only the contact's mail notifies.
- **Calendar:** the `slots` theorems; a stranger's invitation brings up no calendar prompt.
- **Send later:** due with every device off; the daily cap reached; cancel during sending; revoke the device that scheduled it.
- **AI:** each action with PCC, with the switch off, on iOS below 27, and on the Mac.

## Not in this plan

- Categories worked out by the Apple model or PCC.
- Conversations as one row, unread marks, formatted mail.
- Retrying silent one-tap requests, and v1's GET fallback.
- The Gmail purge (`p8`).
- For stages 6 to 13, see the rows added to "What is left out".

## Decisions for the owner

Decisions 1 to 18 were decided on 2026-12-18, each as proposed. Stages 1 and 2 shipped on them. They stay here as the record.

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
17. **Splits:** pinned searches plus built-in People, Automated and Invitations (proposed)? Should the Inbox hide what splits take?
18. **Spec mechanics:** new areas BULK, RULE, QCK and SPL, tagged `p9`, with `MAX_LINES` 720 (proposed)? And fix SEAL-02 for lists, `caught` and verdicts now?
19. **Stages 6 to 13:** decided on 2026-12-20 (send later, AI, read statuses, reminders and mute, arrival choices, calendar, order, and full control of trackers) and written in above as decided. The rows marked proposed in "Decisions this plan proposes" stand unless the owner says otherwise. One change from the first sketch: stage 6 needs a LeanNative PR, so the letter view fetches only the images allowed.
