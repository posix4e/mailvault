# The app: how it is made

One app for iPhone, iPad and Mac, in Lean on LeanNative. The spec says what it must do ([SPEC.md](SPEC.md)).

| File | Holds |
|---|---|
| `app/App/Store.lean` | What a device has: messages as the vault last said they are, and what the person did that the vault has not answered yet |
| `app/App/Step.lean` | What each tap and each answer does: a message and the model in, the next model and the commands out |
| `app/App/View.lean`, `Compose.lean`, `SortView.lean`, `BulkView.lean`, `RulesView.lean` | The screens: lists and Settings; the editor and Drafts; junk, senders, boxes and invitations; Everything from…; Rules |
| `app/App/Bulk.lean`, `Rules.lean` | Everything from a sender, unsubscribing, and rules for future mail |
| `app/App/Command.lean` | ⌘K's bar: its entries, what it finds as one types, and mail named in it |
| `app/App/Desk.lean`, `Write.lean` | Drafts as a device holds them, how two devices' are put together, and a message's way out |
| `app/App/Meeting.lean`, `Sort.lean` | What opening a message finds out, and what is done about it |
| `app/App/Perform.lean` | The network, the Keychain and the files: the only part that touches anything |
| `app/App/Access.lean` | The owner's sign-in through Cloudflare |
| `lean/Vault` | Keys, opening mail and the requests, shared with `mvault` |

**An action is never undone by hand.** The screen shows the vault's rows with the waiting operations done to them. So an action shows at once, a refusal is taken back by forgetting the operation, and a lost connection changes nothing. Operations go one at a time, in order, each with an id the vault does once.

**One file of lines, only ever added to** (`journal`): rows as the vault sent them, sealed; how far the log was followed; what waits; what was answered. A crash cuts short at most the last line, which is then left out. The test does 600 random taps and answers and holds the file to the screen after each.

**Lock destroys this device's key and credential** and keeps the sealed mail. The passphrase makes it a device again, the same one in the list.

**A notice wakes the app** to fetch, and iOS is answered when the mail is here. Behind a locked screen iOS gives an app no keys, so one that was not running waits for them instead of asking for the passphrase, and the sign-in is never renewed when the new one could not be kept.

**A list never shows a gap.** The device knows down to which message it holds everything (`floor`), and shows nothing from below it until the vault has given the pages between.

## Writing

**A draft** (`Paper`) knows the vault's version it was made from and whether it changed here since. It goes to disk, sealed, a second after the last letter, and to the vault then too. The vault's list is merged with what is here (`merge`): what changed in both places becomes two drafts. One request about drafts at a time, the list first, so a refused change is never sent the same again.

**Send** puts the draft on its way (`leaving`) and closes the editor. For the seconds chosen in Settings (`undoSeconds`, 5 to 30, 8 at first) Undo brings it back; then, or when the app is left, it is asked of the vault, and only the vault's answer decides from there (`asked`). With no connection it waits in Drafts and says so.

**No field of the editor moves while somebody types**: what comes and goes, like the people offered, is in a column that is always there. A field that moves loses the keyboard.

`app-tests/Desk.lean` runs two devices and a vault by chance: nothing typed is lost, and nothing goes twice.

## Invitations

`lean/Vault/Invite.lean` reads the calendar part the server kept whole, so a better reader never needs a new import. It
asks nothing of the system and never fails as a whole: what it cannot read it leaves out and says (`Calendar.trouble`,
`Event.problems`).

| The app calls | For |
|---|---|
| `read bytes method` | The events, each with its time, place, organizer, guests, join links and repeat in words |
| `Event.startAt`, `endAt` | Where it is in time: an instant, a day, a floating time, an unknown zone, or a question for the shell |
| `verdict copies c`, `overtakenBy` | Current, overtaken (and by which), cancelled, or a claim not tied to the organizer (CAL-01) |
| `Event.mine owner`, `reply` | Which guest is the owner, and the answer to send as an ordinary mail (CAL-04) |
| `addable` | The event alone, for the device's calendar |

**Times.** The part's own VTIMEZONE comes first: the sender's calendar wrote the time by it. Where there is none, a zone's
name (Windows' through a table) becomes a `ZoneAsk`, and `ZoneAsk.step` says which instants to ask the offset of, at most
three. The shell's `timezone` answers for a zone by its name. A day stays that
date in every zone.

**Versions** are judged from the set alone, never the order of arrival (`verdict_perm`, proved). A copy counts only if
the receiving server proved its sender and that sender is the organizer; one tied to someone else who names themself
organizer is a chain of its own, and `contested` says so.

## Spam, phishing and Unsubscribe

`lean/Vault/Junk.lean` checks one message from what the device holds: the envelope, the body with every header in order, the owner's domains and whom they cleared. `check` gives a verdict and every reason in a sentence, the same on every device, and `label` the row's "Spam?" or "Phishing?". `lean/Vault/Unsubscribe.lean` reads the list headers and returns where Unsubscribe goes; the app sends it. `lake exe junktest` holds both to 48 made-up messages.

| Rule | Weighs |
|---|---|
| The owner's domain with nothing to prove it | phishing alone |
| A password field; a program dressed as a document; DMARC failed under a policy to refuse; a brand's name with a look-alike letter | phishing alone |
| A link showing one site and going to another; a host behind a user name; a link's or the sender's host in look-alike letters; a brand's name from elsewhere; another address in the sender's name | 3 of the 4 phishing needs |
| DMARC failed with no policy; a link to a bare address or that runs code; a page attached; replies to a free mail account; account words with a link, from someone unproven | 2 |
| SPF or DKIM failed; replies elsewhere; a shortener; a form | 1 |
| Spam's words (once from a proven sender); a hidden recipient; a reply to nothing; bulk with no way out; a shouting subject; nothing proving the sender | 1 or 2 towards spam's 3 |

**Only the receiving server is believed.** The topmost `Authentication-Results` counts, and only when Cloudflare (`mx.cloudflare.net`) or Google (`mx.google.com`, for mail fetched from Gmail) signed it. It is proved that findings written lower change nothing. This trusts those two servers to write theirs on every message, as both do; if one ever did not, a sender's header naming it would be the topmost.

**Precision first.** Words never make spam alone, account words from a proven sender linking to its own site are a notice, not a lure, and a proven sender showing its own site behind a click counter is not a mismatch. "Some things look off" labels no row. What could not be read in full is never "nothing looks wrong" (proved), and the HTML is read in one pass: 10 MB with 100,000 links takes 0.3 to 0.45 s on this Mac under heavy load, and links past the first 10,000 are counted, not read.

**Unsubscribe** is one tap only with `List-Unsubscribe-Post` and a DKIM signature of the sender's own domain that the receiving server passed; otherwise the `https` page, otherwise a mail. Never under "off" or "phishing", never from the text (both proved).

## Everything from a sender

`lean/Vault/Bulk.lean` is what "Everything from…" finds and changes, the same for the app and `mvault` (BULK).

- **Finding.** `scan` looks once through the loose cards and the pieces for any number of targets: addresses, lists by their sender, or a domain with the domains under it. A piece's line is read only if a target's needle (the folded address, or the domain) stands in it, and every card read is held to its sender exactly. A display name or the start of an address never counts. It stops at 25,000 (`LIMIT`). `scanQuery` does the same for a search's query, by its cards (`mayBe`, and `Vault.scan` for pieces). `rows` then asks the vault for the marks of what was found, 200 at a time and only those (`marks`, no envelope comes), with what is in Recently expired when asked (`expired`), and only the rows `keep` says (a search's `isFound`). `scanSenders` reads every card and asks the marks of each that may be among the newest 25,000 that count for By sender (BULK-12).
- **Choosing.** `select` gives the ids an action would change and the sheet's counts: already so, left alone by reason, where the mail is, and each sender. Junk, Sent and the owner's own mail are never taken. To read, snoozed, kept and boxed mail, and contacts' mail in a domain action, are left alone unless ticked; a contact is an address or a whole `@domain` (`Who.knows`). Expire never takes kept mail.
- **Offering.** `offerDomain?` never offers a shared provider or the owner's own domains. `unsubscribeFor` never offers Unsubscribe from mail that looks off or like phishing.
- **Sending.** `chunks PART` cuts the ids into parts of 500 at most.

Each of these is proved: `needle_keeps_matches`, `select_only_changes`, `never_expires_kept`, `spared_unless_included`, `never_shared_domain`, `bulk_never_offers_phishing` and `chunks_cover`. `lake exe bulktest` tries them on made-up cards; 40,000 messages, looked through for 51 senders, take about 0.4 s on this Mac.

Search's `from:` and `to:` use the same kind of needle: a line is read only if it holds the address part, or every word of a name.

**In the app** (`app/App/Model.lean`, `Step.lean`, `Store.lean`). A confirmed action is one `Bulk` record in the journal: whom it is about, the act, what the vault spares, every id, the parts that went and their operations. Its parts go one at a time: the next enters what waits only once the vault answered the last, so whatever is done meanwhile goes first (BULK-06). An Expire part goes as Done and then Expire, both with `spare` and never taking kept mail. A refused part stops the rest and says how much was done, also when an Expire part's Done went and its Expire was refused. Its Undo is a bar of its own for 7 days, apart from the last single action's: it drops only what was never handed to the vault (`Model.tried`; what waited on disk at a start counts as handed), and takes back the rest newest first, after it if it still waits, since an operation whose answer was lost may have been done (BULK-04). Any action the app takes on more than 500 messages goes this way: leaving lists, Keep all, Move N to Junk, Restore all.

| The screens call | For |
|---|---|
| `Msg.bulk target act ids spare` | A confirmed action; Expire asks first (`Question.bulk`), then `Msg.bulkSure` |
| `Msg.bulkUndo id`, `Msg.bulkDismiss id` | The bar's Undo and Dismiss |
| `Model.bulkBar`, `Bulk.words`, `Bulk.going`, `Bulk.did` | The bar: the newest action that can still be taken back, and what it says |
| `Msg.bulkRestoreAsk`, `Msg.bulkRestore` | Restore all of Recently expired, asked first |

**Finding and unsubscribing in the app** (`app/App/Bulk.lean`, `Perform.lean`). "Everything from…" runs `Vault.Bulk.scan` over the pieces as Search does, and says how far it came; nothing is opened and nothing comes to be held. Once it has looked through everything, or found 25,000, the rows of what it found come 200 to a request, and `select` works out each button's number, once, and again only when something is ticked. Contacts are every ruling the vault has, a page of 2,000 at a time. The three newest messages are opened for their subjects, and every chosen list's own newest, or the newest of each of the 200 senders with the most mail (`LOOKS`), for its way off: one tap goes at once, a page or a mail opens after the action, and what looks off or like phishing, or the vault holds as so, is never written to (BULK-07). The Unsubscribe buttons leave only `Finding.leaving`: the ways off of senders still ticked, never the owner's own, and in a domain never a contact not ticked in. Lists that unsubscribe through the same host are each left. A button works out the selection again with the contacts the device knows then. Unsubscribing, by any way and from anywhere, marks done what is held of the senders' Inbox at once, then finds the rest of their Inbox at the vault by the cards (`Vault.Bulk.scan`, no envelope opened, however large the Inbox) and adds it to the same action and its one Undo, which shows again if it was dismissed. Without a connection the record owes it (`Bulk.owed`, on disk) and it is asked for after the next sync (UNS-03). The Inbox by sender pages the vault's whole Inbox with envelopes opened, the newest 25,000 at most, and says when it stopped there (BULK-09). Its "All mail" choice (`Cmd.groupAll`, `Perform.allSenders`) looks through every card at the vault by `Vault.Bulk.scanSenders`, loose cards first and then the pieces newest first by their `high`, and asks the row of each card that may still be among the newest 25,000 that count, 200 to a request and only what can change about it (`/api/rows` with `marks`, no envelope): Junk, expired, erased and the owner's own Sent mail do not count, so they never take the place of mail that does. Since a piece can reach back years (the importer keeps kept mail apart), it stops only when no piece left can hold anything newer than the 25,000th, and fetches nothing older. `Vault.Bulk.bySender` then counts each sender's mail and how much of it is still in the Inbox, the most first. No envelope is opened or fetched and nothing comes to be held; a name is the one an envelope held here has, else the address. It says after each part and request how many it counted and how far it looked, on By sender's own line (`Model.allGrouping`), not the app's busy one, so the rest of the app goes on meanwhile. The choice lasts while the app runs (`Model.bySenderAll`); going back to the Inbox does not stop or restart the grouping, whose answer is kept for when All mail is chosen again; an earlier grouping, or one under way when the app locks, stops at its next request, and its answer or failure (`group:token`) is not listened to (`Model.allToken`). A choice is grouped when it is first chosen, and again when pulled down; an action begun on either list, or on the sheet a row opens, takes what it changes off both at once, the Inbox group's ids and each sender's counts (`Model.settle`), and its Undo puts that back (`Model.unsettle`, by the action's id in `Model.settled`) unless that list was grouped again since. All mail is said to be from the newest 25,000 only when it counted that many and a card older than all it counted, with a sender, was not asked for (`Tally.capped`): only its row would say whether it is Junk, expired or Sent (BULK-12).

| The screens call | For |
|---|---|
| `Msg.findFrom address`, `Msg.findLists marks`, `Msg.findAll targets label` | "Everything from…" a sender, these lists, or any targets |
| `Model.finding` (`Finding.words`, `.buttons`, `.first`, `.marking`, `.expiring`, `.subjects`, `.offers`, `.wider`) | The sheet: how far it came, each button with its number and whether it can be pressed, what Return does, the counts by address, place and reason |
| `Msg.findInclude inc`, `Msg.findSender address on`, `Msg.findWider` | What is ticked in, an address ticked or not, the whole of the sender's site |
| `Msg.findGo action`, `Msg.findClose` | A button (Expire asks first, then `Msg.bulkSure`); closing the sheet |
| `Msg.groupInbox`, `Model.grouped`, `Msg.groupDone address`, `Msg.groupLeave address` | The Inbox by sender, Done all of one, Unsubscribe from one |
| `Msg.bySenderMode all`, `Msg.regroup`, `Model.allSenders`, `Model.allGrouping`, `Host.groupingAll`, `Host.allSenders` | By sender's Inbox or All mail choice, grouping again when pulled down, all mail by sender and how far it came (BULK-12) |
| `Msg.findBlock address`, `Finding.blocks`, `.blocking`, `.blockLabel`, `.blockWords` | Everything from a sender, opened to block it; whom the sheet may block, or why not; what that moves to Junk. `findGo .block` sends the ruling and one `Bulk` of `junk`, whose Undo leaves the ruling (BULK-13) |
| `Msg.boxAll address` | Everything in this box, counted at the vault (ACT-07) |
| `Msg.findResults`, `Msg.lookAll`, `Msg.lookWindow`, `Look.bar` | A search's results on the sheet, looking through all mail first, 100 more rows (BULK-08) |

**On the screen** (`app/App/BulkView.lean`, `View.lean`, `SortView.lean`). The sheet is `findingSheet`: while it looks, "Looked through 212,000 of 400,000"; once whole, each address with its count and a checkbox, where the mail is, what is never touched and what is left alone with a switch to include it, the dates and three subjects, and how each address is left. Its buttons name their numbers. Return presses the first (Unsubscribe and mark done where there is a way off, otherwise Done), and 1 to 4 the others by their place. Esc closes it. Expire's question stands over the sheet. Ways in:
- a row's menu: "Everything from this sender…", only in the menu, never a swipe;
- u on an open message, where there is a keyboard (a single letter is a LeanNative key like any other, so it needs no change there);
- "By sender" among the mailboxes, a row per sender of the whole Inbox, with Done all and Unsubscribe in its menu; with "All mail" chosen at its top, a row per sender of the newest 25,000 messages that are not Junk, expired or Sent, its address with "N sent" and "M in the Inbox" on one line, which a tap opens on the sheet (BULK-12);
- "Everything from all N lists", "from the N never opened" and each list on the Lists page;
- the bar under a whole search: "Done 37 · Expire 2,214 · Unsubscribe from 12 lists" opens the same sheet over every result (BULK-08). A search that is not whole offers to look through all mail first, up to 25,000: that goes to the vault by the cards alone (`Cmd.findQuery`, `Vault.Bulk.scanQuery`) and opens the sheet, and nothing it finds comes to be held (BULK-10). A whole search's rows are kept from `Held.trim` while it is on the screen; if any is gone anyway, the sheet asks the vault again. A search of only `is:` and `in:` terms is refused. The bar's numbers are worked out in `Model.rebar` when what is held changed, never for a drawing, and a search draws its rows 100 at a time.

The bulk bar's button is "Undo all", apart from the last single action's "Undo". Recently expired has Restore all; over 25,000 it asks about the newest 25,000 and says the rest stay for the next. The sheet draws 50 addresses with a checkbox and 100 more at a time, and with Archive in Gmail on it says Gmail follows some hundreds a minute.

**What waits is looked up by message**, not by operation: `Held.waiting` is made again whenever what waits changes, so marks and counts with 20,000 ids waiting take about 40 ms for 400,000 messages (`loadtest`).

## Rules for future mail

A rule sends a sender's, or a whole domain's, new mail straight to Done, or to Done and Expiring for 30 days, at the vault as it arrives (RULE-01, docs/VAULT.md "Rules"). The app makes them, lists them and takes them back (`app/App/Rules.lean`, `RulesView.lean`).

- **Making one.** The Everything from… sheet has "And from now on": "mark new mail done" or "new mail expires in 30 days". The rule goes with the button pressed (`Finding.rules`, then `Cmd.setRules`, `POST /api/rules`); with Expire, only once Expire is sure. Done makes it even when nothing found is left to mark. An address unticked is not ruled, a search's results never are, and a domain is ruled as `@domain` only where `Vault.Bulk.offerDomain?` offers it, so never a shared provider, Apple's relay or the owner's own, nor anything above or under them (`Model.ruleSender`, RULE-02). A whole domain with an address in it unticked is not ruled as `@domain`, which would take that address's mail too: each address ticked in it is ruled alone instead, up to 50 (`RULE_EACH`, `Finding.eachIn`), and the sheet says so; with more, none is, and the sheet says to tick them all in. What the vault refuses anyway (`shared`, `own`) is said.
- **Seeing them.** Settings, under Rules (`Page.rules`): each rule with whom it is for, what it does, since when and how many it caught, asked of the vault each time the page opens and after each sync (`Cmd.rules`, `GET /api/rules`, each sender opened with the device's keys). A sync asks `?caught=no`, as only what a message says needs the rules, and keeps the counts the page last had (`Msg.rules … counted`). Show pages what it caught, 200 at a time (`Cmd.ruled`, `GET /api/ruled/{mark}`, `Page.ruled`).
- **Return** asks first, then asks the vault to return it, 500 to an operation whose ids the app made (`Cmd.returnRuled`, `POST /api/ruled/return` while it says `more`, each giving the last answer's `next` as `after`). One Return takes at most 50 operations, 25,000 messages; if the vault still says `more`, it says so, to Return again (`returnsLeft`). What came back is one `Bulk` record with those operations, so its Undo all lasts 7 days, survives a restart and takes back each operation, the newest first (RULE-03).
- **Remove** asks first, and leaves what the rule caught where it is (`POST /api/rules` with `goesTo: null`).
- **On a message.** A message whose sender, or whose domain or one above it, is ruled says so under the sender, with Remove the rule (`Model.ruleOf`, `ruleLine`, RULE-04). Not where the vault rules nothing: a sender blocked, or claiming one of the owner's domains, or a contact under a domain's rule.
- **An unsubscribe by mail** opens a draft marked `unsubscribe` (`Draft.unsubscribe`), sent to the vault as `unsubscribe: true`, so the list's address becomes no contact (UNS-10).

| The screens call | For |
|---|---|
| `Msg.findFromNow goes` | "And from now on": "", "done" or "expire30" |
| `Msg.rulesPage`, `Msg.showRuled mark`, `Msg.moreRuled` | The Rules page, what a rule caught, and more of it |
| `Msg.returnRuleAsk mark sender`, `Msg.removeRuleAsk mark sender`, `Msg.ruleSure` | Return and Remove, asked first (`Question.returnRule`, `.removeRule`) |
| `Model.rules`, `Model.ruled`, `Model.ruleOf sender`, `Rule.does` | What the vault said of the rules; the page of what one caught; the rule a sender is caught by; what it does in words |

**After unsubscribing** (`Prefs.afterLeave`, UNS-08) is a setting at the vault for every device: mark the sender's mail already here done (the default), expire it, asked first, or ask each time (`Question.afterLeave`, `Msg.leaveThen expire`). Every way of unsubscribing goes through `leaveAndMark`, so all follow it (UNS-03); the list is left whatever the answer, and "Leave it" marks nothing. **If they write again** (`Model.writeAgain`, `Msg.writeAgain`) is on the sheet's Unsubscribe and on the Lists page: Junk, the default, Done or Expiring for 30 days, sent with each `POST /api/leave` as `goesTo` (`Leaving.after`, UNS-05). For this run of the app only: it starts at Junk.

**The Lists page** says what came of each one-tap request, accepted, refused or no answer, and where the list's later mail goes; a refused or unanswered one has Open its page, which opens its newest message at the vault and opens its list page in the browser, never for mail that looks off (`Msg.listPageOf`, `Cmd.listPage`). It says it counts list mail since lists were first counted, at most 500 lists, and when there were more (UNS-09).

**Gmail's Trash** (`Prefs.gmailTrash`, GML-16) is a switch under Gmail, shown only with Archive in Gmail on, and off at first. A swipe can be Everything from… (`bulk` in `swipes`), which opens the sheet for the row's sender.

## Splits

Parts of the Inbox, in Mailboxes and the sidebar and by name in ⌘K (`app/App/Splits.lean`). They hide nothing from the Inbox.

- **Built in** (SPL-05): People, Automated and Invitations are the held Inbox rows that `Cut.takes` lets through, kept from step to step (`Model.recut`). `Model.lst` stays the Inbox, so choosing, j and k and Undo need nothing of their own. While the vault has more of the Inbox than is held, the count says "so far", and Done all names its preview "in the newest mail held here".
- **Pinned** (SPL-01, SPL-04): "Pin as split" keeps what was typed, sealed (`Vault.sealSplit`, `POST /api/splits`). Opening one is a search of `in:inbox` and its words (`Split.query`), so it needs a connection for what is not held here, and other words typed into it are a plain search. A search of marks and places alone, of Junk or of another place cannot be pinned (`pinnable`). How many it found, and when, stays on this device (`splitCounts`).
- **Done all** (SPL-02) opens the preview: over the held rows for a built-in one, over all the vault has for a pinned one (`findQuery`).
- New mail in a split notifies as Inbox mail does: the vault cannot tell what is in one.

## The Mac's build

The same app as Mac Catalyst, for Apple silicon Macs (the toolchain has no libraries for Intel ones), in the App Sandbox with outgoing connections, the files that are chosen to attach, and nothing else. Its
files are in `~/Library/Containers/com.example.mailvault/Data`, its device key in the Keychain under a service of its own.

**`mvault` is inside it**, at `MailVault.app/Contents/Helpers/mvault` (CLI-30): a Mac that has only the app from TestFlight can make an assistant and run its tools (`/Applications/MailVault.app/Contents/Helpers/mvault --as NAME mcp`). Xcode runs `scripts/bundle-mvault` after the app's own build phases (`spec` in `App/Project.lean`): it copies the command that `lake build mvault` made in `lean/`, signs it for the App Sandbox under the app's id with `.mvault`, and runs its `selftest`, so a build whose command does not start fails. It is in a sandbox of its own and shares nothing with the app but the vault: it signs in by itself (`mvault sign-in`) and reads and writes no file of the owner's. [VAULT.md](VAULT.md), "`mvault` inside the Mac app", says what it cannot do there. The app has no menu for it yet: the path is typed, or an alias made.

**Keys.** The menu "Actions" lists those of what is on the screen. The same keys work on an iPad with a keyboard. A
letter is a key beside the chord, on the same button (`Html.keys`); "Single-letter keys" in Settings turns the letters off
on that device alone (a file `no-letters` in the app's folder, which signing out wipes with the rest, so the letters are
on again), and the chords stay (QCK-01). Return, which opens the first message, is no letter and stays. A key with neither ⌘ nor ⌃
is the field's while one is typed in, so a letter typed into Search or a draft never acts (QCK-02).

| Key | Does | | Key | Does |
|---|---|---|---|---|
| ↓ ↑, j k | Next, previous message | | ⌃⌘A, e | Done, Not done, Restore |
| ⇧⌘S, h | Snooze, Not snoozed | | ⇧⌘L, l | To read, Not to read |
| ⇧⌘K | Keep, Not kept | | ⌘⌫, # | Expire now (asks first) |
| u | Everything from this sender… | | x | Choose the open message, or let it go |
| ⌘A | Choose every row shown | | ⇧⌘A | Select all from here |
| Return | Open the first message, when none is | | Esc | One step back, always (below) |
| ⌘Z, z | Undo (z: Undo all when there is no other) | | ⇧⌘N | Fetch the mail (Refresh in the bar does too) |
| ⌥⌘P | As text, or formatted | | ⌥⌘I | Images from the web |
| ⌘S | Save the first attachment | | ⌥⌘S | The whole message as a file |
| ⌘N, c | New message | | ⌘F, / | Search |
| ⌘R ⇧⌘R, r a | Reply, to all | | ⇧⌘F, f | Forward |
| ⌘K | The command bar | | ⇧⌘D | Send |
| ⌘, | Settings | | ⌘[ | Back |

`#` is written as the character it types, so it is Shift-3 on a US keyboard and whatever types `#` on another
(LeanNative's shifted keys). ⌘A and ⇧⌘A are keys only while no field is on the screen (no search, no editor, no bar), as
a field being typed in would otherwise lose its own ⌘A. With rows chosen, e, # and u are the chosen rows' bar's: it comes
first in the window, so its key is taken before the message's.

**Esc** (QCK-06) closes what is on top, one step at a time: a sheet, a question (as its Cancel), what is being written (the
draft is kept, as Back does), the choice, the open message, then Search or a page of Settings. A sheet's, a question's and
Back's are LeanNative's own, over a field being typed in too, but for a word an input method is composing; the choice's and
the open message's are the buttons "Let go" and "Close message". At a list with nothing open it does nothing.

**Choosing several** (`picked`, QCK-03). A ⌘-click or x chooses a row or lets it go, a ⇧-click chooses the rows from the
last chosen to it, ⌘A every row shown, and "Select all from here" (⇧⌘A, a row's menu, or the chosen rows' bar from the
last one chosen) that row and every row below it: pure ranges over the rows the list draws (`Model.drawn`, its first
`window`; `fromHere`, `between`), never mail that was not shown. A row that leaves the list is no longer chosen
(`keepReady`). A phone has Select, after which a tap chooses, and shows the chosen rows as selected; where the list stands
beside the message only the open message's row is selected, so that it stays in view as j and k move it, and a chosen row
says "chosen". ⌘K's button is on an iPad and a Mac. The bar at the bottom says "3 chosen" and offers what the list does:
Done (Not done in Done, Restore alone in Recently expired), Expire (asked first), "Unsubscribe from N" (the chosen senders
that are lists) and "Everything from these senders…", one sheet over all of them. Done and Expire go as one action on many
(`startBulk`), so one Undo takes all of it back (BULK-04); one that changes none of them says so and keeps them chosen. Esc
lets go (while a message is written beside the list, once that is put away), as do another list, Search and Drafts. Search's results are not
chosen this way: the bar under a whole search acts on all of them (BULK-08).

**⌘K** (`app/App/Command.lean`, QCK-04). A sheet whose field takes the keyboard as it opens (`Html.autofocus`), with
about 30 actions and places. `filter` works out the list when the text changes, in `step`; up, down and Return reach the
list over the field (`Html.keyOverField`), and Escape closes it. Text that names mail, such as "done from:@shop.example",
"unsub from:news@shop.example" or "from:maya after:2026", is read by `parse` with `Vault.parse` and is the first line:
one sender opens Everything from that sender, a domain or a list that target, anything else everything the query finds
(`findQuery`). It only opens the preview, and its line says "Everything from…" whatever the verb, as the preview is where
the action is chosen; the bar never acts in bulk. The chosen line, like the open message's row, is
`Html.chosen`, which LeanNative scrolls into view by as little as it takes (QCK-05).

**The icon** says Up to date, Working, Locked, No connection, or what it needs: "Sign in again" or "Gmail must be connected
again". It knows about Gmail only once Settings has been open, until health is built (stage 7). That line of its menu
opens the window where it can be put right.

**Starting at login** is asked once, after the first unlock, and noted in the app's folder when it is on the screen.
Signing out takes the note with the rest, so a Mac set up again is asked again.

**Releasing it:** `app-release.yml` with `mac=only`, or `mac=also` for both. Its build number is the run's plus 100: App
Store Connect already has Mac builds of an earlier app under the same id, numbered below 100, and a Mac app's numbers rise across all its versions. The lane
takes the app it archived out of macOS's list of apps again, since this laptop has MailVault in earnest.

**What it would do to the MailVault on the owner's Mac.** That one is today's app, the iPad's, with the same id.

| | |
|---|---|
| Uploading it | should change nothing on any device: it is a version in TestFlight's list. Not tried |
| Installing it | TestFlight takes the two for one app, so v3 is expected to take today's place on that Mac. Not tried |
| Today's mail and sign-in | are not touched: they are in the iPad app's own folder, and under Keychain names v3 neither reads nor removes |
| Going back | is choosing today's version in TestFlight again |

## How it is tried

| | With | Needs |
|---|---|---|
| The core | `app-tests` | nothing |
| Invitations | `cd lean && lake exe invitetest` | nothing |
| iPhone, iPad | `scripts/journeys`, `--pad`: a simulator and a vault made for the run | this Mac |
| Mac | `scripts/mac-check`: the real app under another id, in the sandbox, in a folder of its own. There is no simulator of a Mac | a small window for two minutes |
| Mac, signed | `scripts/mac-check --signed`: the same with the real Keychain and the hardened runtime | the owner's certificate and wildcard profile, on this Mac |

A build no team has signed is given no Keychain, so in the plain check files stand in for it.

## What an assistant asks

`Model.request`, `askingSheet` and `trustBanner` in `View.lean`, `askVault`, `allowAsk` and `denyAsk` in `Perform.lean` (CLI-20 to CLI-26; the vault's side is "Asking" in [VAULT.md](VAULT.md)). The sheet is put on whatever screen is shown (`over`), and waits behind another sheet or question. One request is shown at a time, the oldest first. One that would mark mail or write a draft says "This changes your mail", has no "Allow for 10 minutes", and once it is done the list is fetched again (CLI-31, CLI-32).

- **In use** is unlocked and in front: the scene is `active` (`Host.front`), and `inactive` or `background` end it (`Host.aside`, `Host.back`). While it lasts a loop posts `Host.pulse` every five seconds, which asks the vault what waits. Each minute's tick asks too, in front or not, so a Mac whose window is behind says "An assistant is asking" in its menu bar, and choosing that line opens the window.
- **A tapped notice** that carries `ask` (`asking?`) asks the vault at once; on a locked device the unlocking does.
- **Allow** runs `Client.Auth.authenticate` first, as removing a device does, then tells the vault, runs the queries with `Vault.Ask.fulfil` (never through the screen's own search, which the owner may be using) and sends the answer. The sheet says "Answering" meanwhile. Closing the sheet, Escape and Return are Deny. Deny is the first button and Allow cannot be chosen until the model has answered or failed: its answer changes the height of what is above the buttons, and on 2027-01-01 a journey's tap meant for Deny came down on Allow as it arrived.
- **The model** is asked through `app.invoke` when the request comes up (`Cmd.judge`), off the main thread; the sheet shows a spinner until it answers or twenty seconds pass.
- **A message a query names** is opened by `askVault` when the request first comes, once (`aboutsHere`), and its sender and subject stand under the query; `Cmd.judge` is given `Asking.queries` alone.
- "What it did" lists each request with what became of it, its description and its queries in words.

## Not there yet

- An assistant's request: a real verdict from Apple's models, which no simulator is sure to have, and the notice for it through Apple. On a phone with no passcode Allow cannot ask for the person, so a request can only be allowed with `mvault allow`. Whether a Mac's window that is behind another app's counts as `inactive` has not been seen.
- Apple's own delivery of a notice, and a notice on a phone whose screen is locked. In a simulator, by hand on 2026-12-17 with what the vault would have sent: iOS asks only once the switch is on, the notice says "New mail", and a tap opens its message, also when the app was not running. No journey does this: the driver cannot press what is iOS's own.
- Signing in to a deployed vault has been written and never seen to work.
- On a Mac: notices, and the sign-in's way back from the browser. Both need MailVault's own id and Apple's signature, so only the TestFlight build can show them. Nor has anyone logged in to a Mac that starts it.
- The sheets for choosing a file or a picture, and the calendar's editor, have been compiled and not tapped: they are the system's own, and a journey takes a file without them.
- Mail through Cloudflare's Email Sending, to a real recipient; and whether Google's, Outlook's or Apple's calendar takes an answer sent as an attached calendar.
- On a phone with no passcode a device cannot be removed from the app, only with `mvault` (KEY-18 allows the passphrase too).
- A real phone, VoiceOver, and the largest text size.

## What a device holds

The newest 3,000 messages (`KEEP` in app/App/Store.lean), and whatever a list shows whole however old it is: snoozed,
to read and boxes. The rest stays at the vault: a list pages to it with "Older mail", and search
finds it. Recently expired and Expiring page from the vault too, and show nothing until their first page says where each
begins (`Lst.paged`): a rule's mail in Expiring for 30 days is not held for them, nor is every message with an expiry. A
change in the log to a message that is not here, is older than where the device holds everything, has nothing waiting on
it, and no list needs whole, is left at the vault (`Held.wants`): a large action grows no device (BULK-10). A sync that brings more lets go of the oldest once there are 3,000 more (`Held.trim`), and a start decides what
to keep before it unseals anything (`load`). A 400,000-message vault had made a Mac spend 80 seconds at each start,
and a phone hold gigabytes; `app-tests` `loadtest` measures both.

A device more than 10,000 changes behind the vault (`FAR` in app/App/Perform.lean) begins again as a new one does: the
newest mail first, then it follows the vault from there. What waits to be done stays. It used to read every change in
order, and after the import a phone that was set up before it had hundreds of thousands to read, with the day's mail last of all.
