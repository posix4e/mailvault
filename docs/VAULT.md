# The vault's server: what is stored, and why that way

The spec says what must hold ([SPEC.md](SPEC.md)); this says how the Worker makes it hold. It is deployed as `mailvault-v3`, the owner's vault.

## Storing a message

| Step | If it fails |
|---|---|
| 1. `derive/` parses it: envelope, body, attachments, identity. Mail no parser can read is kept too, with its original | |
| 2. Its id is `HMAC(MARK_SECRET, identity)`. The identity is everything that makes it that message: Message-ID, sender, date, subject, words, files. Not how it travelled | |
| 3. One sealed object goes to R2 at `m/<id>` | Not accepted: the sender's server tries again |
| 4. Its row and its place in the log go to D1 in one batch | A note goes to R2 at `pending/<id>`, and the next tick writes the row. If that fails too, not accepted |

**The id being the message's mark** is what makes "kept once" simple. The same message always has the same id, so two deliveries at one moment write the same key and the same row, and a retry leaves nothing behind. When a message is erased its row keeps the id alone, so it is known when it comes again. `MARK_SECRET` is a Worker secret: with the stored data alone nobody can test a guess. **Losing or changing it means mail that comes again is stored again.**

**What a message yields**, worked out once, while the Worker has it in the clear, since nothing later can open it there:

| | Where | For |
|---|---|---|
| Its envelope | `messages.envelope`, sealed | Lists, and what marks on a row need: an invitation, whether it is automatic, how large it is if only its headers are here |
| Its parts: text, HTML, all headers, each file, the original | The object in R2, sealed | Reading it, and whatever is thought of later: a device can always begin again from the original |
| Its search card: the words of the people, subject, list, file names and the first 4,096 characters of the writer's own text, folded | `cards`, sealed, until a device puts a month's together | Search |
| The mark of its event's UID | `events`, scrambled | Finding the later version of an invitation |
| Which of the owner's addresses it was for | `messages.addresses` | Boxes, and answering from the right one. Mail fetched from an account names them only in its headers, and `owned` says which of those names are the owner's |

**One object a message**, so storing and erasing are each one step. Its parts are sealed in pieces of 1 MiB under a key made for that object, so a device fetches one attachment without the others, and the Worker seals as it uploads instead of holding a sealed copy as well. The layout is in `src/seal/item.ts`. The original is in it, so anything can be worked out again on a device if `derive/` improves; attachments therefore take their room twice.

## The log

`changes` holds each item once. A change takes the item's entry out and puts it back at the head, in the same batch as the change. So the log never grows past the number of items, a device that was away a year is told of each item once, and no clock is involved. A new device loads the newest 500 and follows from there.

## The lists

`src/sync/lists.ts`. Each list has an index in its own order, with the id last, so a page goes on correctly between two messages of one instant. A device holds recent mail and asks for older pages. **Counts are kept, not counted**: a trigger changes `tallies` with every change to a message, in the same batch, and the small lists that depend on the clock are counted from their index. A test does 400 actions at random and holds every list and count to a plain reading of all the rows.

"Done all" is told its count first, and is refused whole if the number is no longer that one.

## Actions

Each has an id the device made. The row in `ops` is written first in the batch, so a second request with that id fails as a whole and is told what the first did. `op_items` holds each mark before and after. Undo puts a mark back only if it is still what that operation made it.

`POST /api/ops` takes `op` and `do`: `act`, `ids` (at most 500), and what the act needs. It answers `changed` and `skipped: [{id, why}]`, `why` one of `unknown`, `expired`, `too-late`, `cannot-snooze`, `not-yours`, `nothing-to-do`, `spared`. `done`, `expire` and `junk` take an optional `spare`, any of `kept`, `toread`, `snoozed` (a snooze not yet over) and `boxed`: those are left alone, as the vault finds them when the op runs, and come back skipped as `spared` (BULK-03); one already done is `nothing-to-do`. Spared mail is not in `op_items`, so Undo does not touch it. Without `spare` they take all, as before.

## Keys

Mail is sealed to the newest **epoch**'s public key. Its private half is locked, by the device that made it, to each **holder** that reads: each device, each assistant with `read`, the passphrase, and the recovery kit. Each holder has a key pair of its own, and the vault has only public and locked halves.

| From the passphrase | How | Where it goes |
|---|---|---|
| A master key | Spaces around it taken off; PBKDF2-HMAC-SHA256 with the vault's salt, 600,000 rounds | Stays on the device |
| The holder's private key | HKDF of the master key | Stays on the device |
| The proof | HKDF of the master key, for another purpose | Sent; the vault keeps its SHA-256. It opens nothing |

The kit is 160 random bits, so it goes through HKDF alone. PBKDF2 because Apple has it built in: no cipher or hash is written for this. It is slow to guess against, not impossible, which is why setup refuses a passphrase under 60 bits (KEY-01).

- **Revoking**, and a new passphrase or kit, start a new epoch in the same batch that shuts the old holder out. What it held opens what it already could, and nothing that arrives later.
- **The batch checks itself** (`COMPLETE` in `src/keys/holders.ts`): if it would leave anyone without a key they need, or anyone who left with one, it is refused whole and the device asks again who is there. So a device that joins during a revoke is not left out.
- **Wrong passphrases** are counted before they are looked at, so a hundred sent at once are still three free tries (KEY-06). The right one waits as well: an answer during the wait would tell a guesser.
- **What a dishonest Worker could do:** name a false holder, and be given the next epoch's key by a device that believes it. It sees arriving mail anyway, so this gains it nothing; keys to older mail are only ever locked by a device to a holder the person is making there and then.

## `mvault`

In `lean/`: `Vault` is what every device does (keys, opening mail, the requests) and is for the app too; `Mvault` is the commands; `native/mac.m` is the network, the hidden typing and the Keychain.

**The owner's commands keep nothing on the Mac.** Each asks for the passphrase or the kit, and the vault gives that run ten minutes as the owner (`sessions`). There is no owner's credential for an assistant or another program to take (CLI-13). The price is typing the passphrase each time, and Touch ID is not offered.

**An assistant's credential is in the login Keychain**, with its key. Another program running as the owner may be able to take it, which making one says first (CLI-15).

**The owner's sign-in from `mvault`** (`mvault sign-in`, `lean/Mvault/SignIn.lean`, CLI-29) is the app's: `lean/Vault/Access.lean`, OAuth 2.1 against Cloudflare Access with PKCE. Where the app comes back to an address that Apple hands to it alone, `mvault` listens on `127.0.0.1`, on a port that is open for that one sign-in, and takes only an answer with that sign-in's state (RFC 8252). What comes of it is kept in the login Keychain under "MailVault sign-in", by the vault's address: a token for `Authorization`, and one to renew it, which is good for one use. Two `mvault`s renewing at once would end the sign-in for one of them, so the one that is refused reads the Keychain again and takes what the other kept. Neither token opens mail: every owner's command still asks for the passphrase. `mvault sign-in --off` forgets it on that Mac.

For this the vault's Access application must manage OAuth, as it does for the app, and allow clients that come back to the Mac itself: `oauth_configuration.dynamic_client_registration.allow_any_on_loopback`, in Zero Trust under the application's OAuth settings. Until it does, `mvault sign-in` says so (the sign-in server answers `invalid_redirect_uri`). What that setting lets in is a program on the owner's own Mac that the owner then signs in for in their browser; a page elsewhere cannot receive what comes back to `127.0.0.1`. Tried against Access itself on 2027-01-01, from an `mvault` built here: signed in, kept, and the vault answered to it. Its renewal a month on has not been seen.

A Mac that signed in with `cloudflared` before goes on as it did: with nothing kept by `mvault sign-in`, `mvault` asks `cloudflared` for the token.

**`mvault` inside the Mac app** (CLI-30). The Mac app from TestFlight carries it at `MailVault.app/Contents/Helpers/mvault`, so a Mac with only the app has it:

    alias mvault=/Applications/MailVault.app/Contents/Helpers/mvault
    mvault --origin https://vault.example.com sign-in

TestFlight takes a Mac app only if every program in it is in the App Sandbox, so this one is (`scripts/bundle-mvault`, `lean/native/mvault.entitlements`: outgoing connections, and listening, for the sign-in's way back). Its sandbox is its own, `~/Library/Containers/com.example.mailvault.mvault`, and it keeps nothing there. It uses the login Keychain as the `mvault` built from here does, and on the Mac where both were tried each read the assistants the other had made. What the sandbox takes away:

| | In the app's `mvault` |
|---|---|
| `show ID --part N --to FILE` | writes no file of the owner's: `--to -` sends the attachment to standard output (`… --to - > file`), and the answer to standard error |
| `draft --body FILE` | reads no file of the owner's: `--body -` (`… --body - < file`) |
| `gmail connect --client FILE` | the same: `--client - < file` |
| `import` | not there: it runs `cloudflared`, and a sandboxed program can run nothing outside its app |
| `cloudflared`'s sign-in | not there, for the same reason: `mvault sign-in` |

The command is 95 MB of the app: Lean's libraries are linked into it whole. The sandbox starts no program that carries no name, so `lean/lakefile.lean` links an Info.plist into every `mvault`; the name its sandbox goes by is the one it is signed under, the app's id with `.mvault`. `scripts/mac-check` runs it from the built app.

**An assistant can have a service token instead** (CLI-17), since the owner's sign-in runs out about monthly. The owner makes one in Cloudflare Zero Trust for each assistant, adds a Service Auth policy for it to the vault's Access application, and puts its Client ID in the Worker's secret `ACCESS_SERVICE_CLIENT_IDS` (several are separated by commas). Then `mvault --as NAME token` asks for both halves, tries them on `/api/me`, and keeps them in the login Keychain. It passes Access and nothing more: every route still wants the assistant's own credential, and `person` routes refuse a service token. Revoking the assistant does not delete the token at Cloudflare: the owner does that. Not tried yet against Access itself.

**An assistant's tools over MCP** (`mvault --as NAME mcp`, `lean/Mvault/Mcp.lean`, CLI-18) are for a program on the same Mac, which starts it and speaks to it on standard input and output. Each call is one of the commands with the assistant's credential, and asks the vault for its keys again, so a revoked one stops at its next call. The pieces of the search index stay in memory, sealed, up to 256 MB, while it runs; a search answers after 45 seconds with what it has and `incomplete`. For Claude Code, with the vault's address:

    claude mcp add mailvault -- /path/to/mvault --origin https://vault.example.com --as claude mcp

`scripts/mvault-check` runs every command against the real Worker on a vault that is thrown away, at a real terminal where something is shown once, and then searches all that was stored for the passphrase, the kit and the mail's words.

## Asking

`src/ask/asks.ts`, migration 0017, `lean/Vault/Ask.lean` (CLI-19 to CLI-26). An assistant made with `ask` (`mvault assistant NAME --ask`, never with `read`) is locked no key, so every list, search and message refuses it as the vault refuses any assistant without `read`. What it reads, a device of the owner's reads for it:

1. **It asks.** `mvault --as NAME ask`, or the MCP tool `ask_mail`, builds `{why, queries}`: up to 20 of `list`, `search`, `open`, `attachment` and `drafts`. It is sealed to the newest epoch's public key (`GET /api/asks/key`), bound to the request's id and the epoch, and posted (`POST /api/asks`). In the clear the vault is told how many queries there are and whether a description came, and keeps who asked and when.
2. **A batch says what and why.** `mvault` refuses one that does not before it is sent, the vault refuses one that says it has more than one query and no description (`undescribed`), and a device denies, and never shows, one whose opened content says other than the vault was told (`Request.agrees`).
3. **A device in use shows it.** The app asks `GET /api/asks?front=1` every five seconds while it is unlocked and in front, and that asking is what tells the vault so (`fronts`; a device counts for 15 seconds, and `?front=0` takes it out at once). A new request with no device in use queues the notice "An assistant is asking" for every device that has notices on. So does one that no device has fetched ten seconds on, and one that still waits after thirty whoever fetched it (`TELL_ALL`): a Mac left awake with MailVault in front and nobody at it is in use as far as the vault can tell, and would otherwise let every request run out in silence. Each request is told once (`pushed`). The waiting assistant's own `GET /api/asks/{id}` is the clock, so nothing runs for it.
4. **The owner decides.** The sheet shows the assistant's name, its description and each query in words (`Query.inWords`), and what a model made of the two (below). A query that names a message shows only the start of its id in those words, so the device opens that message and shows its sender and subject beside the query (`Ask.abouts`), or "This device cannot find or open that message."; `mvault asks`, `allow` and `did` give the same under `untrusted.about`. They are mail's words, for the owner alone: the model is given the words without them. Allow needs Face ID, Touch ID or the passcode. `POST /api/asks/decide` claims it for one device or denies it, and the first to say so counts (`already` for the others).
5. **That device answers.** It runs the queries with the code `mvault list`, `search` and `show` use (`Ask.answerOf`), seals the answer to the assistant's own public key, bound to the request's id and the assistant's, and uploads it (`POST /api/answers?id=`, R2 `a/<id>`, 8 MiB at most). The assistant fetches it (`GET /api/answers/{id}`) and opens it with its private key. Mail's words are under `untrusted`, as everywhere.

**An allowed batch has 75 seconds** (`Ask.RUN`, CLI-28), from when the device begins: the vault takes no answer two minutes after the decision, so one deadline well inside that covers the whole batch. A search still running then stops and answers with what it found and `incomplete: true`; a query not yet begun is answered `timed-out`, with the advice to ask for it again by itself. `mvault allow ID --within SECONDS` gives it less, which is how `scripts/mvault-check` shows it.

**Asking is rationed** (`make`, CLI-27), since each request costs the owner a look. An assistant may ask 200 times in a day (`too-many-today`). When its three newest denials fall within ten minutes, it is refused with `wait` until ten minutes after the last. One that a device denied because it did not open counts as a denial. `mvault` and the MCP tools say both in words that tell the assistant to stop and say so.

**It fails closed.** Two minutes after it was asked a request that nobody allowed is `expired`, and so is one allowed and not answered two minutes after that; the times are worked out when asked, and nothing is stored to make them so. An answer is erased ten minutes after it was made, by the tick. `mvault ask` waits five minutes at most; the MCP tool answers `waiting` with the request's id after 45 seconds, and `ask_result` collects it.

**It can ask to have something done** (CLI-31, CLI-32). Three more kinds of query go in the same request: `mark` (one message `done`, `toread`, `snooze`, `keep`, or each taken back: `Ask.MARKS`), `undo` (the operation a `mark`'s answer named) and `draft` (`to`, `cc`, `subject`, `body`; with `reply` an answer begun as the app begins one, its words above what it quotes). The vault cannot tell them from reading: the request is sealed, and it is the owner's device that does them once allowed, with its own credential (`Ask.marked` posts to `/api/ops`, `Ask.written` to `/api/drafts`), so the vault counts them as that device's and "What it did" lists them under the request. A request with one of these must say why even when it is one query (`Request.wrong`), the sheet says that it changes mail (`Asking.changes`), and "Allow for 10 minutes" neither is offered for it nor lets it through (`asksNow`). There is no kind that sends, expires, blocks or reports. An assistant made with `--ask --act` or `--ask --draft` can still mark or draft by itself, without asking, as any assistant with those abilities can: one that is to ask for everything is made with `--ask` alone.

**"Allow for 10 minutes"** is kept in the approving app's memory alone (`Model.trusted`): that assistant's requests are answered without the sheet until then, every screen says so with a Stop, and locking or closing the app ends it. Each is still a request at the vault, listed like any other.

**The model's check** (`app/App/Judge.lean`, op `ask.check` in `app/ios/JunkJudge.swift`) is shown the description and the queries in words, and no mail: Private Cloud Compute on an iPhone or iPad whose build may ask it, the model on the device otherwise, twenty seconds at most. It answers `fits`, `differs` or `unsure`; no model, an error or an answer of another shape is "Could not be checked", never "fits". The assistant wrote both parts and may write them to talk a model round, so the verdict allows and denies nothing: `differs` only makes Allow ask once more. It is kept with the request (`verdict`).

**What the vault could do.** It gives the assistant the epoch's public key and the device the assistant's, as it gives every holder's, so a vault that lied about either could read a request or an answer. That is the limit "Who could see what" already states for whoever runs the Worker; nothing here adds a way to read stored mail.

**The owner at a Mac** has `mvault asks`, `allow ID` and `deny ID`, with the passphrase as ever. `scripts/mvault-check` proves the whole path with them, with no simulator, and searches what was stored for the request's words.

| Route | Who | |
| --- | --- | --- |
| `GET /api/asks/key` | `ask` | the newest epoch and its public key |
| `POST /api/asks` | `ask` | `id, epoch, sealed, queries, described` → `id, until`; `undescribed`, `too-many` (5 waiting), `wait`, `too-many-today` |
| `GET /api/asks/{id}` | `ask`, its own | `state` (`pending`, `claimed`, `answered`, `denied`, `expired`), `until` |
| `GET /api/answers/{id}` | `ask`, its own | the sealed answer |
| `GET /api/asks` | a device | what waits: `id, who, name, public, at, until, epoch, sealed, queries, described` |
| `POST /api/asks/decide` | a device | `id, allow, verdict` |
| `POST /api/answers?id=` | the device that allowed it | the sealed answer |

`GET /api/did?who=` also gives `asked`: each request with when, how many queries, what became of it, by which device and the verdict, and its sealed words for the device to open.

## The ways in

One table, `ROUTES` in `src/api.ts`, with who may use each. Access is checked first, then the caller's own credential. One test tries every route with every kind of credential and holds the whole answer to a list, so a new route cannot be added without saying who it is for (CLI-02).

## The move from v1

`mvault import` (`lean/Mvault/Import.lean`, `migrate/`), on the owner's Mac. Nothing in v1 is changed and v1 needs no new version.

| Step | What |
|---|---|
| `migrate/reader` | A small Lean program linked to v1's own library, taken from the v1 repository (not part of this one) at the commit `migrate/build` names. It asks v1 with GET alone, opens a message with v1's key, and hands it on through a pipe |
| `migrate/worker.ts` | The vault's own `know` and `rowOf` in a local workerd, behind a socket that is a file of the owner's. What comes out is sealed, and the same message has the id it would have had by arriving |
| `src/move/` | Takes up to 100 sealed messages in one request, streams each object into R2, then writes the rows in one batch. A message that is here by another way stays as it is |

- **Boxes, blocked senders and drafts** come first, by the owner's own session, so that boxed mail arrives in its box. What was brought is noted (`broughtBefore`), so a second run does not bring back what the owner let go here. A draft's files stay behind, and the draft says so.
- **Its credential** can add mail and read nothing. There is one at a time, and it ends itself.
- **It can be killed at any moment.** `moved` has a row for each of v1's messages: taken, or not and why. A run starts by asking for those. Search words go into a piece once 4,000 messages are stored; if it was killed before that, they alone are worked out again.
- **Run again**, it asks v1 what changed since the last whole run. v1 can say so for 60 days; after that it goes through everything again. Marks changed in v1 are taken over only where the owner has not changed them here.
- **What left v1** in the last 60 days is known by its Message-ID, so that Gmail does not bring it back (LIFE-08). What left before that is not known.
- `scripts/import-check` does all of it between throwaway copies of both vaults, and kills it on the way.

## Search

The vault cannot search. A device does (`lean/Vault/Search.lean`, the same in the app and `mvault`): it fetches the loose cards and then the pieces, newest first, opens them, and looks for the words in their bytes before it reads any line as JSON. 40,000 messages take about half a second on the owner's Mac. What a card cannot say (done, kept, junk, in which list) the rows of what was found say, as they are now (`POST /api/rows`), so what is gone is never found. With `expired: true` it gives what is in Recently expired too, for "Everything from…" to say where all of it is (BULK-01). With `marks: true` it gives only what can change about each message, without its envelope, addresses or verdict: what an action on all a search found, and all mail by sender, read of up to 25,000 rows (BULK-12). The app keeps the pieces, sealed, since they never change.

Each message yields a card (above). Many cards make a **piece**: one sealed object at `i/<id>`, of lines of JSON packed with deflate. A piece never changes. A new one names those it takes the place of, and loses if one of them is gone already, so two devices cannot both tidy the same ones. The import makes pieces of 4,000; mail that arrives has loose cards until a device tidies them.

## Notices

`src/notify/`. A device that wants to be told of new mail gives the vault the address Apple gave it (`POST /api/notify`), and again each time it is opened.

- **What Apple learns:** "New mail", and the message's id, which is a mark nobody can read anything from. No sender, subject or address.
- **Once each.** A notice for each device is written in the batch that stores a new message, and taken out before it is sent. So a second delivery, a repeat or two senders at once never tell a device twice. If Apple's answer is lost the notice goes again under the same collapse id, and takes the first one's place on the screen.
- **Mail never waits for Apple.** The sender's server is answered first. What Apple cannot take now is sent by the next tick, for an hour, and then dropped: so imported mail, which is older, is not told of.
- **Who is not told:** a device that was shut out or signed out, in the same step; an address Apple says is dead. A locked device still is.
- **The key** is two secrets, `APNS_KEY_P8` (the .p8 file's text) and `APNS_KEY_ID`. Without them nobody is told and all else is the same.

## Gmail

`src/gmail/`, against a stand-in for Google (`test/support/google.ts`). It reads, and changes nothing in Gmail unless a switch is on or the owner reports junk (GML-07).

**Connecting** (`POST /api/gmail/connect`). `mvault` runs Google's sign-in for the owner's own installed-app client on the Mac, with PKCE and a loopback redirect, and sends the Worker the client's id and secret, the code, the verifier and the redirect. The Worker trades the code for the refresh token itself, asks Gmail whose account it is and where its history stands, and fetches from then on. So the refresh token never exists on the Mac, which keeps nothing (CLI-13); the price is that a code whose answer from Google is lost is spent, and `mvault` signs in again. Connected again, an account keeps its cursor, so nothing is missed.

**The scope is `gmail.modify`**, and only that: it reads, and covers archiving, reporting spam and moving to the Trash and out later, without connecting again. It cannot delete anything outright. `gmail.readonly` would need a second sign-in when a switch is turned on. Sending from a Gmail address is covered by it too.

**The credential**, the refresh token and the client's secret, is sealed with AES-GCM under a key made from the Worker secret `GMAIL_SECRET`, with the account's address as additional data. A copy of D1 opens nothing, and a sealed credential moved to another row does not open. No route, answer, error or log gives it back (SEAL-08). Losing or changing the secret means connecting each account again, which the account says.

**Fetching**, each five minutes (`drain`, the job `gmail`):

| Step | Why |
|---|---|
| Gmail's history from the cursor, message ids only | What was added since, drafts left out by their label |
| Each id into `gmail_todo`, in the batch that moves the cursor | The cursor never passes what is neither stored nor written down |
| Each due id: its labels and size, then the message as it was sent | Only in Sent: filed in Sent. In Spam: `junk` is `gmail`. A draft, or new mail already in Trash: not copied (GML-06) |
| `ingest`, as fetched for that account, at Gmail's date | The same message from Gmail, the import or directly is stored once (RTE-03) |
| `gmail_ids`, in the batch that takes it off the list | One that Gmail names again is not fetched again |

- **Larger than 25 MiB**, the most the Worker takes directly, a message is kept as its headers, with its size (LST-16).
- **A gap** (GML-03): Gmail keeps history for about a week and answers 404 for an older cursor. The cursor then moves to where the mailbox is now, in the batch that starts the gap, and Gmail's list of messages since a day before the cursor was last read through is written down page by page, the place kept between runs. History that still answers is complete, however many days it covers.
- **A run is bounded**: 600 requests, 96 MiB and a minute, shared out among the accounts, and 100 messages from each. What is left waits for the next.
- **Claimed before work**: a run moves each message's next try two minutes on before it starts, so two runs at once fetch each once.

**What cannot be taken** (GML-02) stays in its own row and holds up nothing. It is tried again after 15 minutes, then 30, doubling to six hours, and from five days after its first failure only when the owner asks (`POST /api/gmail/retry`). A refused grant, or a run out of requests, is no message's failure and is not counted. Gmail no longer having a message is not a failure either: there is nothing to take.

**Mail that left the vault** (LIFE-08): a copy with the same content is known by its id, and stays where it went. A copy with only the same Message-ID, whose mark belongs to mail that expired, was erased, or was deleted in v1 (the import writes those marks to `claims`), may be the same message or not. It is not stored, and waits in `gmail_doubts` with its Gmail id, so the app can open it in Gmail; the owner can take it in (`POST /api/gmail/take`). Arriving directly, the same message is kept as new. `ingest` does the check, with `unlessLeft`, before anything is stored.

**Changing Gmail** (`mirror`, the job `gmail-changes`): with "Archive in Gmail as it arrives" (`prefs.gmailArrive`) on, the batch that writes down that a fetched message is here also asks for it to leave Gmail's inbox (GML-14); not when only its headers are here. with "Archive in Gmail" (`prefs.gmailArchive`) on, a mark of done or not done on Gmail mail writes a row to `gmail_queue` in the act's own batch, so it is never lost. The route runs it after answering, so Gmail follows within moments, and each tick runs what Google did not take then (GML-08). One run at a time asks Google: a run takes the lease `gmail-changes` in `leases` and gives it back when it ends, a run that finds it held does nothing, and a run that stopped on the way holds it two minutes at most. So that what was queued meanwhile does not wait for the cron, the holder looks again before it gives the lease back: three rounds of 500 at most, and no new round after 20 seconds or a 429. Bulk Expire goes as `done` then `expire`, so it archives in Gmail too (BULK-11).

**Many at a time** (GML-15). A round claims up to 500 rows and works account by account, in a few requests:

| Step | Request |
|---|---|
| A token for the account | one |
| The labels of each message not asked about before | Gmail's HTTP batch (`POST https://gmail.googleapis.com/batch/gmail/v1`, `multipart/mixed`), up to 100 `GET …/messages/{id}?format=minimal&fields=id,labelIds` in each |
| `gmail_did` rows, `sending`, for what is to change | none: one D1 statement, before anything is changed |
| Archive, spam, and their undoing | `users.messages.batchModify`, up to 1000 ids, one call for each set of labels on and off |
| To the Trash and out of it | the HTTP batch again, up to 100 `POST …/messages/{id}/trash` or `/untrash`; then one `batchModify` puts INBOX back where it was |
| What became of each row | one D1 batch: what was done goes, what Google refused waits |

- A label read costs 5 of Google's units, and Gmail allows each account 15,000 a minute: three rounds of 500 leave room for fetching. 20,000 messages expired at once follow within a quarter of an hour, sooner as each part's act runs its own round.
- Each call in a batch is answered alone. A 404 is a message Gmail no longer has; a 500 is that message's try; a 429 waits a minute, uncounted, and nothing more is read in that run, though what was read is still changed. A whole batch or `batchModify` answered 429 waits a minute for every row in it.
- `batchModify` is refused as a whole if Gmail no longer has one of its ids (a 400 or 404): it is then asked one message at a time, at most 200 requests a round.
- Mail in Gmail's Trash or Spam, mail in two connected accounts, and, for archiving, mail not in Gmail's inbox, is left alone, as before.

**"Move to Gmail's Trash what I expire"** (`prefs.gmailTrash`, the pref `gmail_trash`; GML-16) starts off. Only `true` turns it on, under a name no earlier build knew, so an older app or Worker cannot. With it and "Archive in Gmail" both on, the owner's Expire on Gmail mail queues a `trash` row in the act's batch (`queueArchive`); Undo or Restore of that mail queues it taken back, if MailVault trashed it or was about to. Mail that expires by its date, an assistant's act and mail expired before the switches were on are never asked for.
- Trash is `users.messages.trash`: Gmail keeps it 30 days, longer than Restore's seven, and nothing is ever deleted outright. Gmail takes INBOX off what goes to the Trash; `gmail_did.inbox` says whether it was there, so coming out (`untrash`) puts it back in the inbox only then. Mail archived in the same round is not put back.
- The p8 purge is separate and not built: it would trash what the vault holds whole, not what the owner expires.
- `migrations/0015_gmail_trash.sql` makes `gmail_queue` and `gmail_did` again, with their rows and indexes, so their CHECK allows `trash`. A Worker from before it would take a `trash` row for `spam`: before rolling the Worker back past it, turn the switch off and wait until `SELECT count(*) FROM gmail_queue WHERE what = 'trash'` is 0.

- **Only what MailVault did is undone.** A message's labels are read first; one not in Gmail's inbox is left alone. `gmail_did` is written before Google is asked, so an answer that is lost still counts, and the change is sent again without looking. Undo adds INBOX back only where that row says MailVault took it out.
- Mail marked done before the switch was on is never asked for, so neither is its Undo. A message in two connected accounts is left alone in both.
- **Junk** (JUNK-04) goes through the same queue: `queueJunk` is for the junk action's batch. A report adds SPAM and takes INBOX off; Not junk takes SPAM off, and puts INBOX back only if the report took it.
- A refused grant keeps the changes waiting, uncounted, until the account is reconnected (GML-09). Google's not-now is tried again on the same schedule as fetching. A 429 waits a minute and is not counted as a try, and the run reads nothing more; the rest it claimed wait their two minutes, also uncounted.

**Google's answers**: `invalid_grant`, `invalid_client` or a missing scope mean the account needs reconnecting, and nothing more is asked of Google for it until then. A 5xx, a 429, a rate-limit 403 or a lost answer is tried again. Every answer may be lost, repeated or late; the tests do each.

**Reconnecting from the phone** (GML-09): `POST /api/gmail/reconnect` gives the address of Google's sign-in with a PKCE challenge and a state, and keeps the verifier sealed for 15 minutes; `POST /api/gmail/reconnected` takes the state and the code, once, and refuses another account than the one asked for. The client is an installed app's, and Google sends the person back only to a loopback address, so the app must listen on one while the sign-in is open. That is not tried on an iPhone. A redirect to the vault's own address would take a second client in the same Google project, of the web kind, with that address registered, and the account would then use that client; and the page Google sends the person back to is behind Access, so the browser must be signed in there.

**Health** (`health` in `src/gmail/accounts.ts`, in `GET /api/gmail`): for each account, whether it is connected or needs reconnecting, when it last fetched, the last error's code, what is being tried again, what waits for the owner, and what may be mail that left. Changes Google has not taken for five days are counted beside them.

| Route | Body | Answer |
|---|---|---|
| `GET /api/gmail` | | `accounts: [{address, state: "on" \| "reconnect", connectedAt, okAt, error, failing, listed, doubts}], changesStuck` |
| `POST /api/gmail/connect` | `client, secret, code, verifier, redirect` | `address`; or `refused`, `scope` (422), `later` (503), `not-configured` (409) |
| `POST /api/gmail/disconnect` | `address` | `revoked`: false if Google could not be reached, and the grant may still stand |
| `POST /api/gmail/reconnect` | `address, redirect` | `url, state` |
| `POST /api/gmail/reconnected` | `state, code` | `address`; or `wrong-account` (409), `unknown` (404) |
| `GET /api/gmail/failures` | | `failures: [{account, gid, tries, code, firstAt, nextAt, listed}]` |
| `POST /api/gmail/retry` | nothing, or `account, gid` | `due`: how many are due now |
| `GET /api/gmail/doubts` | | `doubts: [{account, gid, at}]` |
| `POST /api/gmail/take` | `account, gid` | `id`; or `reconnect` (409), `gone` (404), `later` (503) |

All are the owner's devices' only. `redirect` is `http://127.0.0.1:<port>/…`, `[::1]` or `localhost`.

## Drafts and sending

`src/send/`, `lean/Vault/Write.lean`. A device seals a draft to the vault's newest key, so the vault knows that there is one, its version and who made it, and no word of it.

**Two devices.** A change names the version it was made from, and the vault takes it only from that one (`changed` otherwise). The device then keeps both: the vault's under its id, its own as a new draft. A change whose answer was lost is found again by its content, and is no second version. `app-tests/Desk.lean` runs two devices against a vault by chance, with requests and answers lost and apps ended.

**Files.** Each is sealed on the device under a key of its own, which only the draft says, in pieces of 900,000 bytes at `f/<draft>/<file>/<piece>`. They go with the draft.

**Sending, at most once** (`POST /api/send`). To send a message the vault has to see it, as it does a message that arrives; it keeps nothing of it but the sealed copy. The order is the whole of it:

1. The draft goes from `draft` to `sending`, at the version the owner sees, and a row in `sends` is made. One device wins.
2. The sealed copy is stored in Sent, with Bcc. Nothing leaves without it.
3. The message leaves, once. Nothing tries again.
4. What came of it is written down: `sent`, `refused` or `unknown`.

A call with the same id is told what came of it. Two at once both get to step 2, where one line decides which of them goes on. Stopped before step 3, the draft comes back after 15 minutes; after it, the answer is `unknown`, and only the owner says what that was (`POST /api/send/settle`). Cloudflare's codes that come before it takes a message mean `refused`. `E_DELIVERY_FAILED`, `E_INTERNAL_SERVER_ERROR` and no answer mean `unknown`, since its documents do not say otherwise.

**From where.** A domain of the owner's that `mvault sending` has set up, or a connected Gmail account. `mvault sending` turns Cloudflare's "Email preview" off first, which would keep the text of sent mail for a week, and looks that it is off. Through Gmail a reply joins the conversation there.

**Its Message-ID** is Cloudflare's, told only afterwards. The copy's envelope is then sealed again with it, so that a later reply names the id that went out.

**What comes back** (RTE-12). Every message sent has `X-MailVault-Id`, and `echoes` keeps a scrambled mark of that id and all the message says. An arriving message with the same mark is the one in Sent, which is then in the Inbox too. Whoever got the message knows the id, but with one word changed it is another message.

| Route | Body | Answer |
|---|---|---|
| `GET /api/drafts` | | `drafts: [{id, state, version, changed, epoch, sealed, by, send?}]` |
| `POST /api/drafts` | `id, was, epoch, sealed` | `version`; or `changed` (409), `gone`, `raced`, `not-yours` |
| `POST /api/drafts/drop` | `id, was` | |
| `GET`, `POST /api/files?draft&file&piece` | the sealed piece | `too-large` (413) |
| `GET`, `POST /api/senders` | `domain, sends` | `domains, accounts` |
| `POST /api/send` | the message, `id, draft, was` | `state, code, msg`; or `already`, `changed`, `wait`, `cannot-send-as`, `file-missing` … |
| `POST /api/send/settle` | `id, sent` | the same |
| `GET /api/did?who=` | | `did: [{at, act, n, ids}]`: what an assistant did |

Reading drafts needs `read`, writing them `draft`; sending is the owner's devices' alone.

## Junk, blocks and boxes

`src/sort/`. **Junk** is a mark like done (`junk`, `notjunk` in `src/ops/act.ts`), so it has the same Undo. What the owner reports is marked in Gmail too; what an assistant reports is not. What it says why is the mark's value: `gmail`, `blocked`, `spam`, `phishing`, `judged` (a device's judge), `auth` (failed its sender's own checks), `left` (from a list the owner left).

**Failed checks** (`src/sort/auth.ts`). As mail arrives, the receiving server's own findings are read as `lean/Vault/Junk.lean` reads them, and two cases go to Junk with no notice: DMARC failed and the sender asks for refusal or quarantine, with no forwarder vouching; or the mail claims one of the owner's domains with nothing to prove it. `test/fixtures/auth-cases.json` holds both readings to the same cases.

**Verdicts** (`src/sort/verdicts.ts`). A device judges new Inbox mail (`lean/Vault/Junk.lean`) and says what it found: `verdict` on the message is clear (`clean`, `off`, `spam`, `phishing`, with how and whether it is sure), and the reasons in words are sealed by that device (`verdict_why`). The first verdict stands; a model's takes the place of one by the rules alone. The log carries it with the message, so every device shows the same. Confident spam is moved by the device as an ordinary `junk` operation with `as: judged`, which leaves alone what "Not junk" kept out (`cleared`) or what is done; a notice not yet sent for it is dropped.

**Contacts.** Everyone the owner sends to, from the vault or from Gmail's Sent, gets a `known` ruling, and a device names the recipients of the Sent mail it holds (`POST /api/known`). No `known` ruling takes the place of a block.

**Lists** (`src/sort/lists.ts`). Mail with list headers is counted for its sender's mark (`lists`, `list_of`): how much came, how many in a row were never opened, and its newest message, which a device opens for the way off. An opening is said by `POST /api/seen` when the owner opens a message; a judge's look is not one. Leaving a list (`POST /api/leave`) is remembered (`left_lists`); for one tap the vault sends RFC 8058's request itself, to a named `https` host only, and keeps what came of it: `accepted`, `refused` or `silent` (no answer in 10 s). What the list sends three days after goes where the owner chose on leaving (`left_lists.goes_to`): Junk, the default, or Done or Expiring as a rule would send it (see Rules), written in `ruled` under the list's mark. `GET /api/lists` counts only list mail since migration 0012 made `lists`, and gives at most 500, newest first: `more` says there were others. An unsubscribe sent as a message carries `unsubscribe: true` to `POST /api/send`, and makes no `known` ruling of the list's address (UNS-10).

**Senders** (`rulings`) the owner blocked or knows are a scrambled mark, for the vault to know their mail by, and the sender sealed, for the devices. Arriving mail is looked up by the marks of its sender's address, its domain and each domain above. A blocked sender's mail is stored as any other and is in Junk; `caught` says which block did it.

**Boxes.** `in_box` has a row for each address a message reached, so an address can be set aside without going through all mail. `boxed` on a message says that every address it reached is a box. Setting one aside goes through that address's mail, 500 at a time, and tells the log of each message whose list changes; stopped on the way, the next tick goes on. A later delivery to an address with no box brings the message into the Inbox, and is told of then.

**One event** (`GET /api/events/{id}`): every message with the same scrambled UID. Which of them counts is the device's to say (`lean/Vault/Invite.lean`).

| Route | Body | Answer |
|---|---|---|
| `GET /api/rulings?after=&limit=` | | `rulings: [{mark, what, whole, epoch, sealed, made, caught}]`, newest first, at most 2,000 a page (the default), and `next`: the `after` for the next page, null on the last. Without `after`, the first page |
| `POST /api/rulings` | `sender` (an address, or `@domain`), `what`: `block`, `known` or null | `shared`, `own` (409) when it cannot be blocked |
| `GET /api/caught/{mark}` | | `items` |
| `POST /api/verdicts` | `items`: `id, level, how, sure, epoch, why` (sealed, base64), at most 100 | `kept`: those that were the first, or a model's |
| `POST /api/known` | `known`: up to 500 addresses | `known`: how many were new |
| `POST /api/leave` | `sender, how` (`oneclick`, `page`, `mail`), `url` for one tap, `goesTo` (`junk`, the default, `done`, `expire30`) | `accepted` and `result` (`accepted`, `refused`, `silent`) for one tap |
| `POST /api/seen` | `id` | |
| `GET`, `POST /api/lists` | `mark` to keep it for 90 days | `lists: [{mark, came, unopened, last, lastMsg, muted, left, accepted, result, goesTo, epoch, sealed}]`, `more`, `most` (500), `covers: "since-counted"` |
| `GET`, `POST /api/boxes` | `address, on` | `working`: more is still being moved; `not-mine`, `too-many` (409) |
| `GET /api/list?name=box&address=` | | a page may be short, or empty, and not be the last |

## Rules

`src/sort/rules.ts`, `src/sort/ruled.ts`, migration 0014. A rule sends a sender's new mail, or a whole domain's with what is under it, to Done (`done`) or to Done and expiring in 30 days (`expire30`), instead of the Inbox (RULE-01). Like a block it is a scrambled mark with the sender sealed (`rules`), and like `caught`, `ruled` says which messages each caught, by `(mark, at, msg)` with an index by message for erasing. They are the owner's alone: no assistant can read or make one (CLI-03).

**At arrival** (`src/store/ingest.ts`), for new mail to the Inbox only, in this order (RULE-02):
1. Junk of any kind wins: Gmail's Spam, failed checks, a block on the address or any domain above it, a left list sent to Junk. A ruled message is never Junk as well.
2. Mail claiming one of the owner's domains, or a domain under one, is never ruled; but a list the owner left still sends it where they chose (UNS-05).
3. The address's own rule, then the nearest domain's. A `known` ruling on the exact address beats every domain rule.
4. Then a left list's choice, if it was not Junk (UNS-05).

One look (`ruleFor`) by the keys of `rules` and `rulings` decides, before the row's batch. It is made only when there are rules, which arriving mail learns by key from `prefs` (`rules`, the count, written in each batch that changes them, and never sent to a device), or for a left list's mail: so with no rules an arrival reads what it read before (`test/workers/large.test.ts`). The row carries the decision, so a row that waits in `pending/` is written the same later. A ruled message gets `done_at` = when the vault received it, not the date it carries: so a Gmail message fetched late is still done now. With `expire30` its `expires_at` is 30 days from then, or its usual expiry if that is sooner; `usual_expiry` stays as it was. Its `ruled` row is written in the same batch, and no notice is made for it: the notices statement asks `done_at IS NULL`. For mail fetched whole from Gmail with "Archive in Gmail" on, `src/gmail/drain.ts` queues an archive in the batch that writes its `gmail_ids` (`queueRuled`), as `queueArrived` does for GML-14: also when the vault had it first by another way (outcome `again` or `address`), but only when that batch linked the Gmail copy, and for a row written later from `pending/` (`replayPending`), unless only its headers are here (`part`). What arrives again adds an address and is not ruled again.

**The Rules page** (`GET /api/rules?after=&limit=`, 500 a page, newest first) gives each rule's `caught`, a count of its `ruled` rows; `?caught=no` leaves that out, for a sync, which needs only the rules (RULE-04). `GET /api/ruled/{mark}?after=&limit=` pages what one caught, 200 a page; `next` is null on the last page.

**Return them** (`POST /api/ruled/return`) is an operation, `act: "return"`, which only the vault makes, from the newest 500 of what the rule caught that is done, expiring sooner than usual, or expired in the last 7 days. It makes them not done, live again, and expiring no sooner than usual and not within 7 days. The device gives the op id, so the log tells every device, Undo takes it back as any operation, and Gmail is told to put back what MailVault archived. Asked again with the same op it answers the same; `more` says there is more for another op, and `next` (`at.msg`, the oldest that op reached) is where it goes on: the next call gives it as `after` and looks only below it, so a long Return reads each `ruled` row once. Without `after` it starts from the newest. The app takes at most 50 ops (25,000 messages) a Return, and says so when `more` is still true. **Remove** (`goesTo: null`) deletes the rule and its `ruled` rows and leaves the mail where it is.

**`mvault`** (`lean/Mvault/Rules.lean`), for the owner, one passphrase a run: `rules` lists every rule, a page of 500 at a time, with whom it is for opened from `sealed` (`Vault.openSender`, the same "sender" item a ruling is); `rule ADDRESS|@DOMAIN --done|--expire30` makes or changes one, and `--off` removes it; `ruled ADDRESS|@DOMAIN [-n N]` pages through `/api/ruled/{mark}`. Before asking the vault it refuses a whole shared provider and the owner's own addresses and domains, or one above or under them, as `Vault.Bulk` decides what Everything from… offers (RULE-02); the vault refuses the same, by `nearShared` over one list kept as `Vault.Bulk.SHARED` is (`test/workers/rules.test.ts` compares them). `--as` is refused for all three before anything is asked (`scripts/mvault-check`).

**Afterwards.** `afterLeave` in prefs (SET-03) is what unsubscribing also does with the sender's mail already here: `done` (the default), `expire` or `ask`; the device acts on it (UNS-08). Erasing mail deletes its `ruled` and `list_of` rows too. The swipe choices include `bulk`, which opens Everything from… on the device.

**Sending** (SET-03). `undoSeconds` in prefs is how long a device waits before it asks for a message to be sent, a whole number from 5 to 30, 8 when none was chosen; anything else is refused, so nothing is ever sent at once (SEND-10). `sendDone`, off at first, has the device mark done what a reply or a forward answers once the vault said it was sent (SEND-19). The vault only keeps both.

| Route | Body | Answer |
|---|---|---|
| `GET /api/rules?after=&limit=&caught=` | | `rules: [{mark, goesTo, whole, epoch, sealed, made, caught}]`, newest first, at most 500 a page, and `next`, null on the last; `caught=no` leaves out `caught` |
| `POST /api/rules` | `sender` (an address, or `@domain`), `goesTo`: `done`, `expire30` or null to remove | `shared` (a whole shared provider, or a domain above or under one), `own` (the owner's domain, one under it, or an owned address) (409) |
| `GET /api/ruled/{mark}?after=&limit=` | | `items`, newest first, live and expired, at most 200 a page, and `next` (`at.msg`), null on the last |
| `POST /api/ruled/return` | `mark`, `op`, `after` (optional: the last answer's `next`) | as `/api/ops`, and `more` and `next` (`at.msg`, null when nothing more) |

## Splits

`src/sort/splits.ts`, migration 0016. A split is a search pinned beside the Inbox. The device seals its words to the newest key with `split`, its id and the epoch as what it is bound to, so the vault keeps only that, its id and when it was made (SPL-03). There can be 50, of at most 2,048 bytes sealed. For the owner's devices only: no assistant sees them.

| Request | Body | Answer |
|---|---|---|
| `GET /api/splits` | | `splits: [{id, epoch, sealed, made}]`, the first pinned first |
| `POST /api/splits` | `id` (32 hex digits, the device's), `epoch`, `sealed`; or `sealed` null to unpin | `ok`; `splits-full` with 50 there already |

## Health

`src/health/`. `GET /api/health` gives what needs the owner, worst first, as codes: mail not stored, the vault's clock stopped, Gmail to be connected again, no mail for 12 hours where 14 came in the week before, a job that failed three times running, Gmail mail and changes given up on, messages nobody knows of. Also how much is held, will expire, and came this week by each way (`came`). The words are the device's. A problem is told of by a notice that says only "MailVault needs you": once, and then each day until it is put right (`told`).

## What runs by itself

`src/jobs/tick.ts`, each five minutes: write what waits in `pending/`, settle sendings that were stopped, move mail into boxes, see whether something needs the owner, send the notices that are left, fetch Gmail and make its waiting changes, expire, erase, forget operations older than 400 days. Each does at most 500 and stops. A failure is recorded by the job's name and nothing else, since an error's own text can quote mail.

**No query may go through the mail** (HLT-06). Two tests hold every statement the vault runs to that: one asks SQLite for its plan, and one counts rows on 400,000 messages. Both are needed. The first let through two queries that named an index and still read everything; the second found them.

| At 400,000 messages | Rows read | Before |
|---|---|---|
| A message arrives; arrives again | 20; 2 | |
| A message arrives with rules made | 21 | |
| A new device: the newest 500 | 1,001 | 1,200,004 |
| A page of 500 changes; nothing new | 1,000; 1 | 800,003 |
| Mark one; mark 500; undo 500 | 16; 6,506; 7,004 | |
| A tick with nothing due; with 392,000 due | 4; 4,505 | |

Local SQLite, 2026-12-16. D1's own times are still to be taken on staging.

## Tests and the spec

A test title ends with `[ACT-04]` when the test shows all of that entry, and starts with `LIFE-03:` when it shows only the server's part. Only the first kind counts in [COVERAGE.md](COVERAGE.md).

Two entries are about all the vault ever stores (SEAL-01, SEAL-02). Their test reads every table and every object for what a message said, so it covers what is there today. Drafts, events and the search index each add their own mail to that test when they come.

## Not done yet

- **Asking.** A search that is stopped by the 75 seconds has not been seen: the check gives a batch no time at all, and the stopping itself is the search's own, as at the MCP tool's 45 seconds. No real notice "An assistant is asking" has been sent through Apple, and no model has answered `ask.check` on a device: a simulator shows "Could not be checked" or whatever the Mac's own model says. The statements on `asks` are not in the test that no query reads a whole table; they go by `asks_open`, `asks_who`, `asks_kept` and `asks_old`.
- **Six entries of phase 2 have a half that only a later phase can show**, and stay unproven until then: SEAL-03 (the import), SEAL-07 (notifications), KEY-10 (the app erases itself), LIFE-03 (the app says a keep came too late), RTE-04 (mail the vault sent), CLI-01 (withdrawn from Settings). The vault's half of each is tested.
- Setup looks up where mail to the sign-in's domain goes, and refuses if that is Cloudflare's Email Routing (KEY-03). It cannot see a code that another provider forwards to the vault.
- A message of the full 25 MiB has not been put through a deployed Worker, whose memory is 128 MB.
- A vault that has begun a new epoch takes a moment to use it: mail being sealed at that instant goes to the old key.
- Cloudflare's Email Sending has been tried only against a stand-in; what it does to the words of a message on the way is not known. If it changes them, mail to oneself arrives as a second message.
- What a sender is told when the Worker throws is still not tested against real servers ([SPIKES.md](history/SPIKES.md)).
- Gmail has been tried only against a stand-in. Fetching a large message's whole body on the owner's request (LST-16, up to 50 MiB) is not built; its headers are kept.
