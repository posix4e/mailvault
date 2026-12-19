# Where v1 went

Every heading of v1's tests, notes and theorems, and what became of it. v1 is the old repository's `main` as of
2026-12-15, where these files are. Made by reading each heading against [SPEC.md](../SPEC.md) on 2026-12-15; not generated, so
an entry that changes later may leave a row here behind.

- **kept**: the named entries say it.
- **changed**: the spec deliberately says otherwise.
- **dropped**: gone, for the reason given.
- **internal**: nobody could observe it.

532 headings: 308 kept, 86 changed, 61 dropped, 77 internal.

## docs/SPEC.md

| Heading | What it covered | Fate | Entries | Note |
|---|---|---|---|---|
| the formatters | Ages, expiry tone, sizes, address and day labels, grouping of lists | kept | LST-05, LST-15 |  |
| openVerdict | Opens an overnight verdict a device sealed and stored beside the row | dropped |  | Dropped table: verdicts and notes stored with mail; nothing feeds the list. |
| verdictChip | A chip on the row for urgent or worth-knowing mail | dropped |  | Dropped table: stored verdicts and the Needs you list. |
| cold index agrees with the hot index | Old mail is found by the same words, filters and dates, newest first | kept | SRCH-01, SRCH-02, SRCH-03, SRCH-04, SRCH-10 |  |
| where it is allowed to differ | In old mail phrases were only an AND; from: and subject: matched whole tokens | changed | SRCH-03, SRCH-10 | The spec allows no difference: phrases need their words together everywhere. |
| building (cold index) | Two-pass build, token length limits, indexed fields, refusal out of order | internal |  | How an index is built. Searching a whole address is SRCH-04. |
| An index as one buffer (what a segment holds before it is sealed) | Index bytes round-trip; bytes that are not an index are refused | internal |  | Storage format. |
| byte helpers | base64url round-trips | internal |  | Encoding helper. |
| ulid | Time-ordered ids | internal |  | Id format. |
| ECIES | A sealed item opens only as the row and purpose it was made for | kept | SEAL-04 |  |
| STREAM | Large sealed items detect truncation, reordering and swapping | kept | SEAL-04 |  |
| KDF and bundle | The passphrase wraps the identity, with a floor on derivation cost | internal |  | Key derivation; KEY-02, KEY-03 and KEY-12 hold what is observable. |
| Message-ID canon | Message-IDs are normalized so that repeats are recognised | kept | RTE-03 |  |
| pageDesc | Paging shows every message once, newest first, also on equal times | kept | LST-04 |  |
| forEachBatchDesc | Walks the index in order and stops when told | internal |  | Iteration helper. |
| decoding encoded words | Encoded subjects show decoded; what cannot be decoded stays as it arrived | kept | LST-13 |  |
| parsing address headers | Names and addresses read correctly, including encoded names and quoted commas | kept | LST-13, LST-08 |  |
| the envelope built from headers alone | Mail too large to store still shows real sender, subject and recipients | kept | LST-16, LST-13 |  |
| what a message says | The same message by two routes is one; any change in content makes two | kept | RTE-03, RTE-04 |  |
| a fingerprint as it is stored | A stored copy cannot check a guess, and rotating secrets neither duplicates nor revives mail | kept | SEAL-05, RTE-03, LIFE-08 |  |
| whether two messages are known to be one | A claim of identity needs two equal comparable hashes | kept | GML-12, RTE-04 |  |
| whether two messages under one Message-ID are one (different content) | Different messages under one Message-ID are both kept, each with its own key | kept | RTE-04 |  |
| whether two messages under one Message-ID are one (nothing to compare) | With nothing to compare, including sent and too-large mail, the id decides | changed | RTE-04, LIFE-08 | In doubt both are kept, except mail the vault sent and Gmail's copy of mail that left. |
| whether the Mac can make the hash the Worker would have made | The Mac refuses to hash mail that its runtime reads differently | internal |  | v1 backfill tool; v3 runs one derive in workerd. |
| scripts/forget-stamps.mjs | One-off script that clears untrusted Gmail ids | internal |  | v1 repair. GML-12 and the plan's migration step 3 hold its purpose. |
| the patched htmlToText | Hostile HTML cannot stall arrival or opening | kept | LST-14 |  |
| the envelope's own preview text | The preview is made in linear time from hostile text | kept | LST-14, LST-05 |  |
| the envelope's address list | A huge malformed address header takes no time | kept | LST-14 |  |
| content lines | Folded and quoted iCalendar lines are read | kept | CAL-06 |  |
| value types | Dates, durations and repeat rules are read; what cannot be expanded is reported | kept | CAL-05, CAL-06 |  |
| parseICalendar | Google, Outlook and Apple invitations, cancellations, overrides and malformed input | kept | CAL-01, CAL-05, CAL-06 |  |
| parseICalendar (all-day events, unknown zones) | All-day events are dates; an unknown time zone is flagged | kept | CAL-10 |  |
| eventRowKey | A stable key for an event | internal |  | CAL-01 holds its effect. |
| findCalendarText | Finds an invitation by MIME type or .ics name | kept | CAL-06 |  |
| test/unit/ical.test.ts | The record type is usable from TypeScript | internal |  | Type check. |
| the spam and phishing check vectors a port reproduces | Every implementation of the check gives the same verdict and words | kept | JUNK-02 |  |
| checking a message for spam and phishing (verdict and reasons) | Verdict with every reason in words, nothing found in ordinary mail | kept | JUNK-02, LST-14 |  |
| checking a message for spam and phishing (what it trusts) | Only the receiving server's verdict counts; unproven own-domain mail is phishing | kept | JUNK-09 |  |
| the MCP server's search | Same words, phrases and filters as the search box, newest first | kept | SRCH-10, CLI-03 |  |
| the MCP server's tools | Search with coverage, reading bodies, errors, over MCP | changed | CLI-03, CLI-11, CLI-12, SRCH-06 | mvault replaces MCP (dropped table); coverage and errors remain. |
| the vault's sync loop | Sync resumes after failure and misses no page | kept | LST-07 |  |
| the archive index the Mac builds | A Mac builds the index of old mail | changed | SRCH-08, WORK-03, WORK-04 | No device has to be left open for old mail to stay searchable. |
| the parts the Mac fills in for old mail | The Mac backfills parsed bodies of old mail | internal |  | v1 backfill; the migration derives every message. |
| the content hashes the Mac fills in for old mail | The Mac backfills content hashes, resumably, counting failures | internal |  | v1 backfill; the migration derives every message (MIG-01, MIG-03). |
| MCP response framing | Reads JSON and SSE answers of an MCP server | dropped |  | Client of a group-inbox integration, which is dropped. |
| MCP client | Calls an outside MCP server without leaking its errors | dropped |  | Client of a group-inbox integration, which is dropped. |
| the MIME vectors a port is checked against | Attachments, inline images, charsets and attached messages parse correctly | kept | LST-09, LST-13, LST-15 |  |
| outgoing multipart attachments | Sent files arrive intact with readable names; Bcc is left off the wire | kept | SEND-09, SEND-12 |  |
| the postinstall patch | Patches a dependency after installation | internal |  | Build step. |
| the plan | Cloudflare's changes listed first, catch-all first, foreign rules and unverified targets shown | kept | RTE-08, RTE-09, RTE-10, RTE-06, HLT-02 |  |
| the plan (vault not storing, zone unreadable) | Never hands mail to a vault not storing; unreadable zones are left and named | kept | RTE-09 |  |
| a plan's identity | Only the list that was shown is applied | kept | RTE-08 |  |
| what the vault decides for an address | Exact address, then without tag, then domain, then keep | kept | RTE-01 |  |
| normalizeText | Case, width and spacing do not matter in search | kept | SRCH-02 |  |
| tokenize | Words in any script; an address also found by its parts; token cap | changed | SRCH-02, SRCH-04, SRCH-07 | Accents now fold, and the limit is 4,096 characters. |
| parseQuery | Words, phrases, filters, negation, inclusive days; unknown input stays text | kept | SRCH-02, SRCH-03, SRCH-04, SRCH-05 |  |
| passesBooleanFilters | Sent, attachment, invitation and expiry filters also work on old mail | kept | SRCH-04, SRCH-01 |  |
| passesBooleanFilters (source) | source: filters by how the mail arrived | dropped |  | Dropped table: of no use once Gmail is drained. |
| reading Gmail's raw answer as it arrives | A large body comes exactly from Gmail; an answer without one is an error | kept | LST-16 |  |
| sealing a stream of known length | A source shorter or longer than promised is refused | kept | LST-16 |  |
| the recurrence vectors a port reproduces | Ports expand repeating events alike | internal |  | Port check; CAL-05 holds the behaviour. |
| resolveTzid | IANA, Windows and Outlook zone names are understood | kept | CAL-05, CAL-06 |  |
| zone math | Wall-clock times convert correctly across clock changes | kept | CAL-05 |  |
| expandOccurrences | Repeats keep local time; moved, skipped and added dates; fallback to first date | kept | CAL-05 |  |
| expiry helpers | 30 days after the end but at least 90 from receipt; two years when unbounded | kept | CAL-09 |  |
| whether this runtime reads a message as the Worker does | The Mac refuses to hash under an unsuitable runtime | internal |  | v1 backfill guard; v3 has one runtime for derive. |
| the gmail seam | Gmail code stays behind one module | internal |  | Code structure. |
| the one route that skips Access | Only Gmail's push webhook is reachable without sign-in | kept | KEY-13, KEY-14 |  |
| filters | from:, to: with Cc, subject:, list:, has:, is:, in: and dates combine | kept | SRCH-04 |  |
| terms, prefixes, negations, phrases | AND of words, prefixes from 3 letters, negation, verbatim phrases | kept | SRCH-02, SRCH-03 |  |
| ranking | Subject and exact matches ranked above newer body matches | changed | SRCH-01 | Results are newest first on every device. |
| maintenance | Removed mail leaves the index; postings stay consistent | kept | SRCH-09 |  |
| scale | Indexes 20,000 messages in two seconds | internal |  | A benchmark; the index design is new. |
| normalizing a pasted credential | Strips header names and quotes from pasted Cloudflare credentials | internal |  | Operator convenience for v1's setup files; mvault makes its own credentials (CLI-01). |
| accepting the secret formats Cloudflare actually issues | Accepts both secret formats and never shows the value in an error | kept | CLI-12 |  |
| may the vault send as this address | Any address on a sending domain may send; otherwise one reason is named | kept | SEND-06 |  |
| Group-inbox endpoint configuration | Configures group inboxes and hides their tokens | dropped |  | Dropped table: third-party group inboxes. |
| Group-inbox reads | Lists and searches group inboxes | dropped |  | Dropped table: third-party group inboxes. |
| group mail is never stored | Group mail never enters the vault | dropped |  | Dropped table: third-party group inboxes. |
| Group-inbox thread actions | Assigns, notes and closes group threads | dropped |  | Dropped table: third-party group inboxes. |
| the routes a tool token can write | A script's credential cannot change settings, routing or the purge | kept | CLI-02, CLI-06, CLI-13 |  |
| the vectors a port is checked against | Ports open and make the same sealed formats | internal |  | Cross-language format check; v3 formats are new. |
| the Worker's entry and the paths it answers before the static assets | Some paths reach the Worker rather than the web app's page | internal |  | Hosting of the web app, which is dropped. |
| a Google account whose refresh is refused | The account says when Google refuses it, and clears at the next refresh | kept | GML-09, HLT-02 |  |
| import.include_spam_trash | Import takes Trash and Spam unless told to leave them out | kept | GML-05 |  |
| purge.expired_counts | A switch decided whether expired mail counts as held for the purge | changed | GML-12 | Expired mail never counts; the switch is listed as dropped. |
| purge.expired_counts (body still in Gmail) | A message whose body is only in Gmail never counts as held | kept | GML-12 |  |
| a Gmail label and filter for each box | With the switch on, each box has one label and filter; release removes only ours | kept | BOX-05, GML-07 |  |
| a Gmail label and filter for each box (switch off, earlier mail) | Switching off removes the filters; mail from before the switch is untouched | kept | BOX-05 |  |
| telling Gmail what the person reported | A report marks spam in Gmail; Not junk undoes only what the report did | kept | JUNK-04, GML-09 |  |
| telling Gmail what the person reported (only when asked) | Gmail was told only when the person ticked it on the report | changed | JUNK-04 | A report now always marks it spam in Gmail if it is there. |
| forgetting the Gmail ids the vault cannot vouch for | One-time clearing of untrusted Gmail ids before the purge could start | internal |  | One-time repair of v1 data; the plan re-proves ids, and GML-12 states the outcome. |
| the Google client and its authorisation link | Re-saving the client keeps the connection; an authorisation link lapses after ten minutes | internal |  | Setup plumbing, now inside mvault under SET-02. |
| an insert that errors | A lost database answer never leaves a message without its body | kept | RTE-02, GML-02, GML-12 |  |
| two messages under one Message-ID | Different messages under one id are both kept; true repeats are one, recipients added | kept | RTE-03, RTE-04 |  |
| two messages under one Message-ID (ids of mail that is gone) | New mail reusing the id of expired or deleted mail is stored | kept | LIFE-08, RTE-04 |  |
| two messages under one Message-ID (hash secrecy) | A copy of the database cannot confirm a guess at a message | kept | SEAL-05 |  |
| which of my addresses received this | The message knows which owner addresses it reached | kept | LST-08, RTE-03 |  |
| which of my addresses received this (GitHub header) | GitHub's own header names the address when To and Cc do not | kept | BOX-01 |  |
| The login throttle | Three free tries, doubling waits to an hour, simultaneous guesses and every route counted | kept | KEY-06 |  |
| the page a browser lands on after signing the Mac in | A page showing a sign-in code to paste in the terminal | internal |  | A step inside the old Mac tool's sign-in; no served web pages in v3. |
| objects that are somebody's already | Concurrent uploads of search segments and parts never damage each other | internal |  | Storage races in v1's tool uploads; SRCH-01 and SRCH-08 state the outcome. |
| the owner's preferences | Typed defaults, changed all or none | kept | SET-03, SET-04 |  |
| the preferences route | A bad key or value is refused by field and changes nothing | kept | SET-04 |  |
| migration 0010 | Copied old preference strings into typed values | internal |  | v1 schema migration. |
| bounded JSON requests | Request bodies are capped by bytes while streaming | internal |  | HTTP parsing; the limits a person meets are in Limits. |
| filling the vault's routing from what decided it before | One-time seed of domains, choices and recovery addresses kept at Cloudflare | kept | MIG-02, RTE-10 |  |
| planning the vault's routing against Cloudflare | Reads Cloudflare without writing, lists differences, reports them in Health | kept | RTE-08, HLT-02 |  |
| the routing routes | Assistants can read routing; only the owner plans; counts reach Health | kept | CLI-03, CLI-06, HLT-02 |  |
| changing the vault's routing | Owner-only choices take effect at once; forwards to own or unverified addresses refused | kept | RTE-01, RTE-06, RTE-08, CLI-06 |  |
| changing the vault's routing (domains) | The owner adds, changes and takes away a domain, typing its name to remove it | kept | RTE-09 |  |
| mail, decided by the vault's routing | Forward-only keeps nothing; the address beats the domain's default; tags followed | kept | RTE-01, RTE-07 |  |
| mail, decided by the vault's routing (address left elsewhere) | Mail for an address another Worker answers is kept if it arrives anyway | kept | RTE-01 |  |
| applying a plan | Applies exactly the list shown, stops safely, removes foreign rules only when picked | kept | RTE-08, RTE-09, RTE-10 |  |
| what the editor asks for | Lists verified forwarding targets and addresses receiving mail without a choice | kept | RTE-11, RTE-06 |  |
| what compose may send as | The list of sendable addresses keeps its wire shape for the phone | internal |  | API shape; SEND-06 states who may be sent as. |
| what workerd makes of the messages the Mac checks its own runtime with | Node and workerd make the same fingerprints | internal |  | Runtime parity; v3 derives in workerd only. |
| the scheduler's steps | One failing background step does not stop the others | kept | HLT-03 |  |
| addresses that received mail | Counts each address's mail, refreshed at most hourly | kept | RTE-11 |  |
| a reply from a connected Gmail address | Goes through Gmail into its thread, once, with a reason on refusal | kept | SEND-06, SEND-07, SEND-11, SEND-13, RTE-03 |  |
| what the Settings pages read | Names the Gmail account needing authorisation; purge starts only when conditions hold | kept | GML-09, GML-11 |  |
| updated_at is D1's clock when the row is written | Slow or late writes still reach every device; a keep beats expiry | kept | LST-07, LIFE-03 |  |
| the daily job that settles sends stuck in 'sending' | A stuck send's settled state reaches devices | kept | SEND-13 |  |
| The feed's cursor for a stream that has been quiet | A quiet calendar or mailbox does not make devices start over | kept | LST-07 |  |
| changes the feed has to carry | A resent failure leaves devices; bulk changes cut short still reach them | kept | LST-07, ACT-03 |  |
| changes the feed has to carry (archiving every import) | Archiving all imported mail at once | dropped |  | Dropped table: imports arrive done. |
| The fetch helper in front of Cloudflare Access | A lapsed Cloudflare sign-in is told apart from no connection, with a way back | kept | KEY-16 |  |
| A refused credential that is not the vault's own | Only the vault's own answer ends the session | kept | KEY-17 |  |
| Chosen outgoing files | Files shown with size, removable; ten files and 3 MiB, refused before reading | kept | SEND-09 |  |
| Sending chosen files | Only chosen files go; failure keeps everything; repeats send once | kept | SEND-02, SEND-11, SEND-13 |  |
| the original under a reply | The original is quoted, and no message can freeze the quoting | kept | SEND-01, LST-14 |  |
| the Join link of an invitation | A join link is a link only when it is a web address | kept | CAL-03, LST-11 |  |
| drafts | Nothing written was kept on the device | changed | SEND-03 | Drafts are now saved, sealed. |
| The From chooser on a catch-all zone | One box, a few suggestions, any address on a sending domain accepted | kept | SEND-06 |  |
| Which address a reply goes from | The address written to, except one used only once and never set up | kept | SEND-05 |  |
| Replying over Gmail | Mail written to the Gmail address is answered from it, not mail merely forwarded there | kept | SEND-05, SEND-07 |  |
| The suggestions themselves | Ranks default, set-up addresses, then recent, with how much mail each took | changed | SEND-06 | The order is kept; how much mail each address took is not shown. |
| a connection closed by another tab's wipe | A browser tab recovers after another tab wipes the store | dropped |  | The web app is dropped. |
| The rows that go when an event is removed | Any row of a series removes the whole series | kept | CAL-08 |  |
| Removing an event from the vault and this device | Removes everywhere; a failure can be finished later | kept | CAL-08, ACT-04, ACT-05 |  |
| The Remove button on an event's page | Asks first, says it takes the whole series, reports failure | kept | CAL-08, SET-05, ACT-05 |  |
| the event store's calendar window | Repeats, moved and cancelled dates fall right; bad records are skipped | kept | CAL-05, CAL-06 |  |
| The calendar and a sync that changes it | An open calendar changes when mail changes it | kept | CAL-02 |  |
| Changing how long many messages stay | Keep all works however many are shown, and admits refusal | kept | LIFE-02, ACT-05 |  |
| A shared thread's page | Showed a group-inbox thread | dropped |  | Dropped table: third-party group inboxes. |
| The group-inbox normaliser | Read the group-inbox service's data | dropped |  | Dropped table: third-party group inboxes. |
| A shared thread as a list row | Listed group threads beside mail | dropped |  | Dropped table: third-party group inboxes. |
| The feed of shared threads | Fetched and searched group threads | dropped |  | Dropped table: third-party group inboxes. |
| what the feed says about junk | The junk mark reaches each device | kept | ACT-03, JUNK-08 |  |
| the check's input | The check reads the raw headers and knows the owner's domains | internal |  | How the check is fed; JUNK-02 states what it answers. |
| the Check button on a message | Shows findings, moves nothing, sends nothing | kept | JUNK-01, JUNK-02 |  |
| the Check button on a message (body not readable) | Says its links were not checked when the body cannot be opened | kept | JUNK-02 |  |
| reporting | Files in Junk, offers a block with sealed name, no shared or own domain | kept | JUNK-04, JUNK-06, SEAL-01 |  |
| reporting (APWG) | Asked before forwarding the report to APWG | dropped |  | Dropped table: it gives a whole message to a third party. |
| the copy to APWG | Sent the original attached from the address reached | dropped |  | Dropped table: reports to the Anti-Phishing Working Group. |
| the Junk list | Junk shows only in Junk; Not junk returns it | kept | JUNK-04, JUNK-08 |  |
| Settings → Blocked senders | Lists blocks, how much each caught, and lifts them | kept | JUNK-06 |  |
| the passphrase | Spaces around the passphrase do not matter anywhere | kept | KEY-05 |  |
| the app shell | The browser's cached app is forgotten on a wipe | dropped |  | The web app is dropped. |
| a device signed out everywhere while its token was stale | A revoked device clears everything when it next connects | kept | KEY-10 |  |
| the id a ciphertext is bound to | A sealed item opens only under its own id | kept | SEAL-04 |  |
| A device that stays unlocked, when its session token has run out | Stays unlocked, opens on its stored mail, ends only if revoked | kept | KEY-07, KEY-10 |  |
| A device that stays unlocked, when its session token has run out (passphrase changed) | A changed passphrase signed every other device out | changed | KEY-12 | Unlocked devices now stay unlocked; revoking is its own act. |
| The list's order | After an action the next message follows | kept | LST-17, LST-06 |  |
| the device another device revoked | A revoked device erases its stored mail and app copy | kept | KEY-10 |  |
| sanitizeHtml | Nothing runs or loads; inline pictures show; remote images are counted and replaced | kept | LST-09, LST-10, LST-11 |  |
| sanitizeCss | Styles cannot fetch or run anything | kept | LST-10 |  |
| textToHtml | Plain text shows safely with links and quotes marked | kept | LST-11, LST-10 |  |
| sanitizeCss, in time and in what it joins | Disguised stylesheets still load nothing and cannot stall the reader | kept | LST-10, LST-14 |  |
| what a frame that shows a stranger's HTML may load | Only held images, or the web's when chosen for one message | kept | LST-10 |  |
| the sanitizer's file | The source file is text, so diffs show | internal |  | Repository hygiene. |
| A search over the archive | Opens hits a page at a time with a total, and reads on | kept | SRCH-06 |  |
| History hits are held to the facts the archive's index does not know | A filter such as Sent holds for old mail too | kept | SRCH-01, SRCH-04 |  |
| History hits held to a fact are read on until a page of them passes | Never says no matches while hits are untried | kept | SRCH-06 |  |
| A search view that is no longer on the screen | A closed search stops working | internal |  | Web view lifetime. |
| the search worker | Background message loop over the search index | internal |  | Web worker protocol. |
| Settings → Gmail | Account state, import progress and retention, mirror, purge conditions | changed | GML-04, GML-05, GML-08, GML-09, GML-11, SET-02 | Import and purge are run from mvault; the app shows their state. |
| Settings → Gmail (Gmail's own forwarding) | Showed and changed Gmail's own forwarding setting after asking | dropped |  | Dropped table: it needs the right to redirect Gmail. |
| Settings pages | Each settings page opens by its web address | dropped |  | The web app is dropped; SET-01 lists what Settings holds. |
| Mail routing | Domains, choices, review and typed names in the web Settings | changed | RTE-08, RTE-09, RTE-10, RTE-11, SET-02 | Same rules, now in mvault rather than a screen. |
| what a refusal is said as | Refusals are said in words | kept | ACT-05, SET-04, CLI-12 |  |
| where an old screen's address leads now | Old web addresses lead to the new pages | dropped |  | The web app is dropped. |
| what the Settings home says needs you | Names each thing to fix, worst first, with its fix | kept | HLT-01 |  |
| the archive mirror's line | Says off, on, or paused with what waits | kept | GML-08, GML-09, SET-01 |  |
| the settings kit | Asks before acting, and puts a switch back when saving fails | kept | SET-04, SET-05, RTE-09 |  |
| Health | Says plainly when mail is not being stored | kept | HLT-01, HLT-02 |  |
| the routing check on Health | Says how far Cloudflare differs from the vault's routing | kept | HLT-02 |  |
| docFromEnvelope | Turns a sealed row into the shape views read | internal |  | Data mapping. |
| the one-time replay for marks | Old caches fetched to-read marks again once | internal |  | One-time upgrade of v1 caches. |
| a device that holds a window | Starts from newest mail; a lock during sync loses nothing | kept | LST-02, LST-07, KEY-08 |  |
| Show more, past the window | Scrolling fills every gap and never skips mail | kept | LST-04 |  |
| Marking a message to read | Sets the mark, undoable, also by swipe, reverts on refusal | kept | ACT-02, ACT-05, ACT-08, ACT-09 |  |
| The list, with marks | Bookmark on rows; To read lists them | kept | LST-01, LST-05, ACT-08 |  |
| The list, narrowed to what is marked | Search words combine with the to-read filter | kept | SRCH-04 |  |
| Sweeping the list | Done all counts first, asks, and can be undone | kept | ACT-06, OFF-04 |  |
| What a sweep does to the mail this device holds | Leaves mail newer than the newest shown on the screen | kept | ACT-06 |  |
| The message | A bookmark button shows and changes the mark | kept | ACT-02, ACT-08 |  |
| h, the element builder | Builds web page elements | internal |  | Web code helper. |
| the formatters | Ages, expiry, sizes and day labels | kept | LST-05, LST-15 |  |
| Mail for a vault address | Mail stored sealed once, recipient address clear, invitation files event, duplicates counted, drop stores nothing | kept | SEAL-01, RTE-02, RTE-03, RTE-07, RTE-11, CAL-01, HLT-04 |  |
| Unlocking with the passphrase | Passphrase opens mail, attachments and HTML with plain text; unknown id is answered as such | kept | KEY-04, LST-08, LST-09, LST-15, CLI-12 |  |
| Searching the mailbox | Body words, sender, attachment, invitation, recipient, phrase, minus; newest first | kept | SRCH-01, SRCH-02, SRCH-03, SRCH-04 |  |
| Dealing with a message (done, snooze, keep) | Done and back, snooze and back, keep a year or forever, singly or in bulk | kept | ACT-01, ACT-02, LIFE-02, LIFE-06 |  |
| Dealing with a message (expire now) | Expire now removes the body at once | changed | LIFE-04, LIFE-05 | Expired mail is now restorable for 7 days before it is erased. |
| Where mail for an address goes (choices) | Per-address choice at once, domain default, forward to own domain refused, sendable addresses known | kept | RTE-01, RTE-06, RTE-08, SEND-06 |  |
| Where mail for an address goes (forget an address; no Cloudflare token) | A choice can be removed so the address follows its domain; says when Cloudflare was not asked | kept | RTE-01, HLT-02 |  |
| The tool token | A script's token reads only, and cannot change, expire, send or reroute mail | changed | CLI-01, CLI-02, CLI-03, CLI-06 | Replaced by a credential per assistant with read, draft and act abilities. |
| Nobody, and the setup token | A stranger gets public parameters only; a vault cannot be set up twice | kept | KEY-01, KEY-14 |  |
| The owner's session | Cross-site requests cannot act as the owner | dropped |  | Browser concern; the web app is dropped. |
| Claude over MCP | Assistant searches, reads, lists recent and expiring mail, sees status and routing; errors, not crashes | changed | CLI-03, CLI-11, CLI-12, SRCH-10 | MCP is dropped; mvault gives the same reading. |
| The app in a browser (mail behaviours) | Lists, swipes, to read, done all with Undo, remote images held, phishing check, junk, fits a phone | kept | LST-01, LST-10, LST-19, ACT-06, ACT-08, ACT-09, JUNK-02, JUNK-04, JUNK-07 |  |
| The app in a browser (the web app) | The mailbox in a browser page | dropped |  | Listed under Dropped: a served page could take the passphrase. |
| The app in a browser (staying unlocked, Lock now) | Stays unlocked over reloads and session expiry; Lock asks for the passphrase | kept | KEY-07, KEY-08 |  |
| The app in a browser (clear imported mail) | Settings offers to mark all imported mail done | dropped |  | Listed under Dropped: imports arrive done. |
| The archive's index | The Mac indexes old mail so any device can find it; message text not covered | changed | SRCH-01, SRCH-02, SRCH-07, SRCH-08 | Text is searchable too, and no particular Mac is needed. |
| The archive's index, in the browser | Search offers the archive, says what it covers; unsynced mail opens by id | changed | SRCH-01, SRCH-06, LST-02 | The archive is always part of search; a stopped search says how far it looked. |
| A device opening for the first time | Newest mail first without walking the archive; vault's own total shown | kept | LST-02, LST-03 |  |
| Old mail's parts | The Mac backfills parsed bodies for old mail once | internal |  | v1 storage backfill; migration makes complete messages. |
| A wrong passphrase | Three free tries, then waiting | kept | KEY-06 |  |
| Paths the Worker answers before the web app | OAuth callback page versus web app fallback | dropped |  | No web app. |
| the Access assertion in front of the vault (people) | Unverifiable, foreign, expired or unlisted sign-ins refused; fails closed | kept | KEY-13, KEY-14 |  |
| the Access assertion in front of the vault (service tokens) | Listed machine credentials admitted to the machine's routes only | changed | KEY-13, CLI-01, CLI-02 | One scoped credential for each assistant. |
| who Access may let in | Nobody on an empty list; exactly the listed addresses; a wildcard admitted anyone | changed | KEY-13 | The explicit list is always required; the wildcard goes. |
| account API | Set up once, sign in, log out everywhere, change passphrase, throttle failures | kept | KEY-01, KEY-06, KEY-10, KEY-12 |  |
| the content hashes the Mac puts up for old mail | Hashes tell repeats from different mail sharing an id | internal |  | v1 backfill; the outcome is RTE-03 and RTE-04. |
| reporting junk and blocking senders (report, Not junk) | Report moves to Junk everywhere; Not junk restores exactly what the report changed | kept | JUNK-04, JUNK-08, ACT-03 |  |
| reporting junk and blocking senders (telling Gmail) | Each report chooses whether Gmail is told | changed | JUNK-04 | Gmail is always told if the message is there. |
| reporting junk and blocking senders (blocks) | Block address or domain, sealed names, counted, not forwarded, own domains refused, can be lifted | kept | JUNK-06, JUNK-07, SEAL-01 |  |
| reporting junk and blocking senders (after lifting; sent mail) | Lifting leaves filed mail in Junk; blocks and reports never touch sent mail | kept | JUNK-06 |  |
| what a block is kept under | One spelling per address; a domain block covers its subdomains | kept | JUNK-06 |  |
| a fast metadata feed for confirmed mail actions | Flag changes reach a device without downloading mail | internal |  | Transport; seen only as ACT-03 and LST-06. |
| messages API + expiry | Changes and deletions sync; expiry works; strangers refused | kept | LST-07, LIFE-03, KEY-13 |  |
| archive, snooze and expire are separate things | Independent marks; counted sweep sparing to-read and later mail; own Undo; snooze bounds | kept | ACT-01, ACT-02, ACT-03, ACT-06 |  |
| archive, snooze and expire are separate things (every import done) | Marks every import done at once | dropped |  | Listed under Dropped: imports arrive done. |
| what the sync actually carries | A snooze reaches every device | kept | ACT-03, LIFE-07 |  |
| a refused body write | Storage refusals retried; a real failure keeps the message unaccepted and logged | kept | RTE-02, HLT-03 |  |
| settings, status | Preferences and counts | kept | SET-01, LST-03, HLT-04 |  |
| swipe preferences | Only real swipe actions can be chosen | kept | ACT-09 |  |
| the parsed body, sealed beside the raw one | Parsed text and attachments stored beside the raw message, removed with it | internal |  | Storage layout; erasure of everything derived is LIFE-04. |
| telling the phone that mail arrived | One push per message per device, id only, none for duplicates, gone devices forgotten | changed | NTF-01, NTF-02, NTF-03, SEAL-07 | Shows only "New mail"; the sender's name is planned after the switch. |
| Search segments on the server | Sealed index slices stored, listed, guarded and rebuilt | internal |  | Index plumbing. |
| Envelopes by id | Rows fetched by id in bounded batches | internal |  | Transport. |
| The newest mail | Newest first, stable paging while mail arrives, total count, no deleted mail | kept | LST-02, LST-03, LST-04 |  |
| The newest mail by received date | Newest first, stops at the end, live total | kept | LST-03, LST-04 |  |
| sending file attachments | Ten files, 3 MiB, 5 MiB message; bad files refused; sealed copy in Sent | kept | SEND-09, SEND-12 |  |
| sending file attachments (phishing report) | The original attached as a message in a phishing report | dropped |  | Anti-Phishing reports are listed under Dropped. |
| POST /api/send | Sealed copy first, sent once, threaded | kept | SEND-01, SEND-11, SEND-12 |  |
| POST /api/send (daily cap) | Refused attempts do not use up the day's sends | kept | SEND-13 | In the limits table. |
| what the tool token may do with mail | Reads but no writes; not shown sweep counts or blocked senders | changed | CLI-02, CLI-03, CLI-05, CLI-06 | Blocked senders stay hidden; act may now mark and count. |
| what the tool token may not change about Gmail | Reads where Gmail stands, changes nothing; the owner can | kept | CLI-03, CLI-06, CLI-13 |  |
| the session token in its own header | Alternative header for the session | internal |  | Transport. |
| what a device made of a message, sealed for the others | AI verdicts stored with mail and shared between devices | dropped |  | Listed under Dropped. |
| the file that tells iOS the native app may act for this hostname | App sign-in callback association | internal |  | Platform plumbing for sign-in. |
| calendar extraction and events API | Invitation becomes a sealed event; updates, cancels, syncs, keeps | kept | CAL-01, CAL-02, CAL-09, SEAL-01 |  |
| stored credentials | Gmail secret sealed and never shown again | kept | SEAL-08 |  |
| replacing a stored credential | Reconnecting replaces the credential and clears the error | kept | GML-09 |  |
| forwarding a message that arrives once per recipient | One copy per target however many addresses or deliveries; failed forwards made later | kept | RTE-03, RTE-05 |  |
| email() handler (store, dedupe, guards) | Stored sealed, deduped, recipients merged, loop guards, never forwards to own domains, drop stores nothing | kept | RTE-02, RTE-03, RTE-06, RTE-07 |  |
| email() handler (forward-only) | Forward-only is forwarded or, if no target takes it, not accepted | changed | RTE-07 | A message no target takes is kept in the vault instead of not accepted. |
| email() handler (backup address) | Mail goes to a backup address when storing fails | dropped |  | Dropped table. Returns if a spike shows that a failure drops mail silently. |
| an event is only ever written to the row whose id it was sealed to | Simultaneous versions of one invitation leave one readable, newest event | kept | CAL-01, SEAL-04 |  |
| Expiry and the R2 purge, held to D1's limit on parameters | Any backlog of due mail and events is worked off | kept | LIFE-03, CAL-09 |  |
| orphanGc | Stray stored objects are cleaned up | internal |  | Cleanup nobody sees. |
| Gmail history backfill over the API (import) | Every message stored once, resumable, finished with counts, forever if asked | kept | GML-04, GML-05 |  |
| Gmail history backfill over the API (retention from import day) | Usual expiry counts from import day, never the message's own date | kept | GML-05 |  |
| how much work the backfill thinks there is | Total from the mailbox's real count, or none shown | kept | GML-04 |  |
| repairing a total that was wrong from the start | An overtaken estimate is replaced | internal |  | Repair of old v1 jobs. |
| a page the step could not finish | Interrupted import loses nothing and doubles nothing | kept | GML-04 |  |
| the lease and the step budget | One import step at a time within its time window | internal |  | Scheduling. |
| when Google says not now | Rate limits are retried, unreadable messages counted and passed | kept | GML-02, GML-04 |  |
| counting only what the cursor covers | Replayed pages are not counted twice | kept | GML-04 |  |
| surviving a bad moment unattended | Continues after a wobble, stops for what needs a person, names the failure | kept | HLT-01, HLT-03, GML-09 |  |
| a page that fails the same way every time | Import pauses rather than retrying one page forever | changed | GML-02, HLT-03 | The failing message is listed and never holds up the others. |
| what the reconciliation claims | Honest account: oversize counts as missing, drafts do not | kept | GML-04, GML-06 |  |
| removing a Google account | Forgets the credential; mail stays | kept | GML-10 |  |
| removing a Google account (import running) | Refused while an import is using the account | kept | GML-10 |  |
| mail too large to store | Headers kept, visible and searchable, counted as not held | kept | LST-16, GML-04 |  |
| recording what failed | Each failed message is listed once | kept | GML-02, HLT-03 |  |
| storing a client for an account that already exists | Updates the account instead of adding a second | internal |  | Setup detail. |
| a body left in Gmail, fetched | Large body fetched on request up to a limit; incomplete fetch stores nothing | kept | LST-16 |  |
| what counts as accounted for | Only a complete stored message counts as held | kept | GML-12, GML-13 |  |
| POST /api/history without a Google account | Import without an account is refused with the reason | kept | CLI-12 |  |
| the archive mirror, switched off | Nothing changes in Gmail | kept | GML-07 |  |
| the archive mirror | Done leaves Gmail's inbox, undo restores, earlier marks untouched, pauses and resumes | kept | GML-08, GML-09 |  |
| the archive mirror with two mailboxes | A message both mailboxes hold is left alone | kept | GML-08 |  |
| where the mirror stands | A script can read what waits and what was done | kept | CLI-03, SET-02 |  |
| the archive mirror, at the moment of the mark | Gmail follows a mark, a sweep or their undo at once | kept | GML-08 |  |
| the live poll | Untakeable mail retried then listed, accounts independent, gaps filled, oversize keeps headers | kept | GML-01, GML-02, GML-03, LST-16, HLT-03 |  |
| addedSince | An interrupted check never skips Gmail mail it did not read | kept | GML-02, GML-03 |  |
| the purge gate (switch and import) | Needs the owner's switch and a complete import | kept | GML-11 |  |
| the purge gate (quiet poll) | Refuses when new Gmail mail has stopped arriving | kept | GML-11 |  |
| the purge | Trashes only held mail, reports the rest, stops quickly, one-message trial | kept | GML-11, GML-12, GML-13 |  |
| purge routes | Only the owner can start it; refusals give the reason | kept | GML-11, CLI-06, CLI-12 |  |
| Gmail push | Forged Google pushes refused, real ones recorded | internal |  | Transport; the observable part is GML-01. |
| Gmail settings | Assistants can read but not write Gmail settings; narrow permissions asked | kept | CLI-06, GML-07 |  |
| a Google account whose refresh is refused | The account says Google refused it and why | kept | GML-09, HLT-02 |  |

## HANDOFF.md

| Heading | What it covered | Fate | Entries | Note |
|---|---|---|---|---|
| A negation is one thing not to match | -alerts@bank.com hid every .com message | kept | SRCH-03 |  |
| An assistant's verdicts, and its Mac checking in | Assistant verdicts stored with mail; alert when its Mac is silent | dropped |  | Listed as dropped: verdicts and notes by assistants. |
| Home | The console opens on what needs the owner, each with a fix | kept | HLT-01, NTF-05 |  |
| Google's sign-in no longer lapses; Problem alerts | A refused Gmail sign-in or quiet vault notifies at once, then daily | kept | GML-09, HLT-02, NTF-05 |  |
| Spam and phishing: a check, and reports | Reporting, blocking, keyed blocks, authentication read only from the receiver | changed | JUNK-04, JUNK-06, JUNK-07, JUNK-08 | APWG dropped; report is a mark of its own and no longer marks mail done. |
| Archive in Gmail at the moment of the mark; Archiving here archives in Gmail | Off by default, at once, only later marks, Undo restores only its own | kept | GML-07, GML-08, GML-09 |  |
| The cutover; The vault's own routing | Vault decides by address, tag, domain; plan shown, matched, then applied | kept | RTE-01, RTE-08, RTE-09, RTE-10, RTE-11 |  |
| Settings is one place | One settings home; a failed switch goes back and says why | changed | SET-01, SET-02, SET-04 | Split between the app and mvault. |
| The owner's preferences are typed | Preferences follow the account; a Gmail refusal must not lock the app | kept | SET-03, KEY-07 |  |
| Outgoing attachments in compose | 10 files, 3 MiB; replies never attach; sealed copy first; Bcc private | kept | SEND-02, SEND-09, SEND-12 |  |
| Confirmed iPhone actions while the feed is behind | A confirmed action shows even while sync is behind | kept | ACT-02, ACT-05 |  |
| What a stranger's HTML could do | Crafted mail froze the app; crafted styles loaded trackers | kept | LST-10, LST-14 |  |
| What a wiped cache and a revocation left | Unsealed drafts and caches survived Lock; padded passphrases were refused | kept | SEAL-06, KEY-05, KEY-09 |  |
| What a cold review found (F1, purge by wrong stamps) | Gmail's only copy could be trashed on a wrong identity | kept | GML-12 |  |
| What a cold review found (F7, reused id after expiry) | New mail was dropped as a repeat of an expired message | kept | RTE-04, RTE-02 |  |
| What a cold review found (F5, guessable hash) | A copy of the database could confirm a guessed login code | kept | SEAL-05 |  |
| What a cold review found (F2, F6, charsets, F8) | Forwards lost on retry, huge part counts refused, runtimes disagreeing | kept | RTE-05, RTE-02, LST-14 |  |
| Hardening what a URL or the tool token can reach | Scripts cannot overwrite events or routing; rules of other Workers are left | kept | CLI-02, CLI-06, RTE-10 |  |
| Three mail-handling fixes | Each target gets one copy; a sent Gmail message is not sent again | kept | RTE-05, SEND-11, SEND-07 |  |
| A row is stamped when it is written; The feed's cursor | Slow writes were never synced; quiet calendars forced full resyncs; Keep lost to expiry | kept | LST-07, LIFE-03 |  |
| Old mail gets its content hash from the Mac | A one-time pass to tell old messages apart | internal |  | Repair of v1 data; the migration recomputes it. |
| The poll no longer forgets | Failures retried five days then listed; gaps found and filled | kept | GML-02, GML-03 |  |
| A lost answer is not a failed insert | Bodies must not be deleted when the outcome is unknown | kept | RTE-02 |  |
| Two messages under one Message-ID | Different content under one id is kept as two messages | kept | RTE-03, RTE-04 |  |
| The tool token and Gmail | No script can switch on the purge or disconnect Gmail | kept | CLI-06, GML-11 |  |
| Expiry stalled at a hundred due | Large batches stopped expiry and broke Keep all | kept | LIFE-03, LIFE-02 |  |
| The login throttle counts before it compares | Guesses sent together all count, in every place that asks | kept | KEY-06 |  |
| Removing a recurring event | Whole series goes, after asking; a later update brings it back | kept | CAL-08, CAL-02 |  |
| To read, then sweep | Count first, to-read mail stays, later mail untouched, one Undo | kept | ACT-06, ACT-08 |  |
| Replying over Gmail | Gmail mail answered from Gmail, in its conversation | kept | SEND-05, SEND-06, SEND-07 |  |
| One main again | Two ingests at once made unopenable events; a rolled token silenced routing checks | kept | CAL-06, HLT-03 |  |
| Search on a phone; The client at scale | Typing stays responsive and the list opens fast at any size | kept | LST-02, LST-04, LST-14 |  |
| The rewrite; The switch | Rebuild of resources; some messages remain only in the old bucket | kept | MIG-01 |  |
| The Gmail drain | Import resumes and counts failures; purge only to Trash, trial first | kept | GML-04, GML-11, GML-12, GML-13 |  |
| The mail map and the one Addresses screen | Where each address's mail goes, who can send, once-used addresses, Gmail's own forwards | changed | RTE-11, SEND-05, SEND-06 | Changing Gmail's own forwarding is dropped. |
| Searching the archive; Searching the whole archive | Old mail searched after a tap, words not phrases, headers only | changed | SRCH-01, SRCH-02, SRCH-03, SRCH-06 | One search over all mail, with phrases and text. |
| Group-inbox integration (all parts) | Group inboxes shown in the list | dropped |  | Listed as dropped: not mail of the owner's. |
| Swipe, snooze and archive | Independent states, a button for every gesture, chosen swipes follow the account | kept | ACT-01, ACT-09, LIFE-05, LST-17 |  |
| Swipe, snooze and archive (no restore) | Expired mail could not be restored from the app | changed | LIFE-04 | Recently expired restores for 7 days. |
| Cloudflare Access is live; Sessions and Access | Anyone Access admits reached unlock; unlocked devices stay unlocked; lapse said plainly | changed | KEY-07, KEY-13, KEY-14, KEY-16 | An explicit list replaces admitting anyone. |
| Mail too large to store | Headers kept, body fetched on demand, purge waits for it | kept | LST-16, GML-12 |  |
| Claude over MCP | A local assistant server whose answers say how far they looked | changed | CLI-03, CLI-11, SRCH-06 | mvault replaces the server; saying when an answer is incomplete is kept. |
| The native app | Notices with sender and subject, shared verdicts, a moved morning alarm | dropped |  | Sender on notices is listed as later, verdicts as dropped; the alarm was the old Swift app's. |
| The vault from Lean; What exists; Still open; Cutover progress; Conventions; Local dev | State of builds, resources and procedures | internal |  | Project status; no lasting rule beyond those mapped above. |

## LeanApp/JOURNEYS_SPEC.md

| Heading | What it covered | Fate | Entries | Note |
|---|---|---|---|---|
| 1. A day with the vault on a phone (unlock, read, check, search) | Unlock, read while syncing, check a message, filtered search | kept | KEY-04, LST-02, LST-19, JUNK-02, SRCH-04 |  |
| 1. A day (done, snooze, Done all, to read) | Each action and its Undo; counts; bookmark and To read list | kept | ACT-01, ACT-02, ACT-06, ACT-08, LIFE-06 |  |
| 1. A day (Settings, iCloud, recent syncs, sign out) | Switches, iCloud's answer, recent syncs, Sign out asked and cancelled | kept | SET-01, HLT-05, KEY-09 | The iCloud line is dropped. |
| 1. A day (report, label, Not junk) | Report and undo, Spam? label, Move 1 to Junk, Not junk returns | kept | JUNK-01, JUNK-04, JUNK-05 |  |
| 1. A day (Not junk clears a label) | Not junk on a labelled Inbox message removes its label | kept | JUNK-10 |  |
| 1. A day (attachment, box, unsubscribe) | Save an attachment, box and release an address, unsubscribe in the browser | kept | LST-15, BOX-01, BOX-03, ACT-07, UNS-01, UNS-02 |  |
| 1. A day (reopen, background, search all) | List at once on reopening, sync by itself, search offers all mail | kept | LST-06, KEY-07, OFF-01, SRCH-06 |  |
| 1. A day (reply, new message, drafts) | Undo a send, name completion, text survives restart, sent draft leaves Drafts | changed | SEND-03, SEND-08, SEND-10 | Drafts save by themselves; the Save to Drafts question is not stated. |
| 1. A day (index, lock, sign out) | Device indexes the archive; Lock keeps mail; Sign out removes it | changed | SRCH-08, KEY-08, KEY-09 | Indexing by a chosen device is gone; Lock and Sign out are as before. |
| 2. Mail saved to iCloud comes back on an empty phone | Save to iCloud, restore on an empty phone, save again by itself | dropped |  | Listed under Dropped: a new device no longer downloads the archive. |

## LeanApp/JOURNEYS_SPEC_WIDE.md

| Heading | What it covered | Fate | Entries | Note |
|---|---|---|---|---|
| A wide window on an iPad (list, Done opens next) | Message beside the list; Done opens the next message | kept | LST-17 |  |
| A wide window on an iPad (leaving a reply) | Clicking away from a reply asks and never loses it; empty reply closes | changed | SEND-03 | Saved as it is written, so nothing need be asked. |

## LeanApp/MailVaultApp/Proofs.lean

| Heading | What it covered | Fate | Entries | Note |
|---|---|---|---|---|
| 1. The passphrase | Never in a command's record; held only while the lock screen is up | kept | KEY-05 |  |
| 2. One task at a time | One piece of work and one sync; none while signing out | internal |  | Concurrency inside the app. |
| 3. The replica | Last line about a row wins; tombstones remove | kept | ACT-03, LST-07 |  |
| 4. Intents | View converges with the vault; undo takes back only the action named | kept | ACT-02, ACT-03, ACT-04, OFF-02 |  |
| 5. The cursor | Sync never goes backwards or claims to be complete early | kept | LST-04, LST-07 |  |
| 5. The cursor (iCloud restore, lists and waits) | Restore cursor, best list, retries, when pieces may be removed | dropped |  | iCloud saving is dropped. |
| 6. The lock | Lock removes the identity and keeps the mail | kept | KEY-08 |  |
| A changed group's content; a group's rows; the list in runs; several pieces at once | iCloud piece format is complete and resends nothing needlessly | dropped |  | iCloud saving is dropped. |
| 5 (editor and third column theorems) | Leaving keeps the text; saved draft sent as itself; Settings never behind a message | kept | SEND-03, SEND-11 |  |
| 8. The outbox | Sent once, not early; refusal keeps the text; busy is not refusal | kept | SEND-10, SEND-11, SEND-13, SEND-14, ACT-05 |  |
| 8 (pages and links opened) | Pages open only on a tap; no unsubscribe on suspicious mail | kept | LST-10, LST-11, UNS-01 |  |
| 8 (link_not_offered_when_off) | Links withheld when the check says phishing or off | changed | LST-12 | Phishing links ask once more instead. |
| 6b. The check for spam, by itself | Labels move nothing, only in the Inbox, only spam or phishing, switchable | kept | JUNK-01, JUNK-03 |  |
| 6b (spam_labelled_even_when_unsubscribable) | Spam? is shown even when the message offers an unsubscribe | kept | JUNK-03 |  |
| 6b (a_report_forgets_not_junk) | Not junk is remembered until the message is reported again | kept | JUNK-10 |  |
| 6c. Move N to Junk | Set fixed by the first tap, moved by the confirmation, returned by Undo | kept | JUNK-05 |  |
| 6c (mass_unsub_only_by_confirmation) | Mass unsubscribe only after a confirmed scan; could also move to Junk | changed | UNS-03, UNS-04 | Unsubscribing changes nothing else; links in the text are never used. |
| 6d. A labelled message opened with its reasons | Opening a labelled row shows why, with nothing pressed | kept | JUNK-01 |  |
| 6d (next message, arrows) | Next message opens only after an action, never on a phone | kept | LST-17 |  |
| 6e. A snooze to a later day | A later-day snooze is later and lands on the hour | kept | LIFE-06 |  |
| 6f. A message being written is kept | Draft written to the device on leaving the app | changed | SEND-03 | Saved as it is written. |
| 7. The background task | Background tasks are answered; large downloads offered to continue | internal |  | iOS scheduling; the large download is gone. |
| The sync readout | Bounded log with cause, error words and state | kept | HLT-05 |  |
| Sign out asks first | Only the confirmation signs out; the question removes nothing | kept | KEY-09, SET-05 |  |
| Mail in iCloud, in Settings | What Settings says iCloud holds | dropped |  | iCloud saving is dropped. |
| The Mac's timer | A Mac behind other windows still syncs; a phone does not | kept | LST-06 |  |
| A Mac's saves to iCloud, half an hour apart | Mac saves at most every thirty minutes | dropped |  | iCloud saving is dropped. |
| An address's box | Inbox and box share nothing; release restores; no message changed | kept | BOX-01, BOX-02, BOX-03, ACT-07 |  |
| An address's box (index theorems) | Only a whole Mac indexes, one pass at a time | changed | SRCH-08 | No particular device indexes. |

## README.md

| Heading | What it covered | Fate | Entries | Note |
|---|---|---|---|---|
| Cloudflare sees plaintext transiently | Mail is readable as it passes; Email preview kept off; 30-day activity log | kept | SEAL-09 |  |
| The Cloudflare token can repoint mail | Only a plan the owner has just seen is applied; drift is reported | kept | RTE-08, HLT-02 |  |
| A hostile Cloudflare could serve tampered JavaScript | A served page could take the passphrase | dropped |  | No web app; stated under What it is not and in the dropped table. |
| Workers Logs | Logs hold only counts, enums and booleans | kept | SEAL-07 |  |
| A device that stays unlocked is the vault | Sign out everywhere did not revoke; only a passphrase change did | changed | KEY-10, KEY-11, KEY-12 | Each device is really revocable; a passphrase change no longer locks devices. |
| The tool token reads ciphertext and configuration | Scripts read everything but cannot change settings, routing or Gmail | changed | CLI-02, CLI-03, CLI-06 | Replaced by abilities for each assistant. |
| What you report as junk is metadata | Junk marks are clear; blocked senders are kept as keyed codes | kept | SEAL-01, SEAL-02 |  |
| Search segments, a bad one can hide old mail | A planted index piece could silently hide old mail from search | changed | SRCH-06, SRCH-08 | A search may not say nothing found while mail is unexamined. |
| The stored Gmail refresh token | Whoever controls the Worker could use Gmail, even redirect it | kept | SEAL-08 | The rest is in "Who could see what". |
| Losing the passphrase without the recovery string | Total loss | kept | KEY-02 |  |

## docs/ai-connections.md

| Heading | What it covered | Fate | Entries | Note |
|---|---|---|---|---|
| Native connection | Hosted OAuth connection approved in the app, 90-day grants | dropped |  | Assistants over MCP are listed as dropped; CLI-01 replaces the grant. |
| Taking a draft from a conversation | Same draft twice makes one; review on the phone; status can be read | kept | CLI-04, CLI-07, CLI-10 |  |
| Hosted deployment | A public host that exposes only the assistant endpoint | dropped |  | Goes with MCP. |
| Run locally | Separate read, draft and send permissions, checked by the helper | changed | CLI-01, CLI-02, CLI-06 | The vault enforces abilities, and send no longer exists. |
| ChatGPT and other assistants; Claude desktop and remote Claude | Tunnels and bearer adapters for MCP clients | dropped |  | Listed as dropped with MCP. |
| Draft workflow | Drafts by revision, conflicts refused, saved only when asked, assistant may send | changed | SEND-03, SEND-04, CLI-04, CLI-06, CLI-09 | Drafts save themselves; assistants change only their own and cannot send. |
| Rollout and verification | Deployment order and tests | internal |  | Process. |

## docs/box-design.md

| Heading | What it covered | Fate | Entries | Note |
|---|---|---|---|---|
| Asked for; Answers | One box per own address, on every device, past mail included, no notice, named by address | kept | BOX-01, BOX-04, NTF-02 |  |
| 1. What exists today | Clear recipients, folders worked out on device, blocks, where Sent mail shows | internal |  | Background to the design; the outcomes are mapped in the next rows. |
| 2. An address's box (lists, release, notice, Done all) | Boxed mail leaves the Inbox; release returns what is not done; Done all covers one box | kept | BOX-01, BOX-02, BOX-03, BOX-04, ACT-06, ACT-07 |  |
| 2. An address's box (web app and assistant tools) | The web app and assistant tools still showed boxed mail as Inbox mail | changed | BOX-01, SRCH-04 | The Inbox excludes boxed mail everywhere, and in:box finds it. |
| 3. What I sent | Gmail mail only under Sent is filed in Sent; mail in both stays in Inbox | kept | GML-06 |  |
| 4. Order; Questions | Build order, and an unbuilt question about a box for a sender | internal |  | Process only; boxes for a sender are listed as possible later. |

## docs/contacts-design.md

| Heading | What it covered | Fate | Entries | Note |
|---|---|---|---|---|
| Decided already; 2. The proposal | Learn contact details from signatures and add them to Apple Contacts | dropped |  | Never built; saving contacts from mail is listed as planned after the switch. |
| 1. What exists today | Typing offers people from the mail, written-to first, no lists or mailers | kept | SEND-08 |  |
| 3. Details from signatures | Rules for reading phone numbers, titles and addresses from signatures | dropped |  | Never built; planned later. |
| 4. Better suggestions | Ageing order, usual groups, Apple Contacts as a source | dropped |  | Never built; SEND-08 holds what v1 had. |
| 5. Apple Contacts | Cards updated by itself, and a prompt to create a contact | dropped |  | Never built; planned after the switch. |
| 6 to 9 and Questions | Promises, platform work, proofs, order | internal |  | Design process for an unbuilt feature. |

## docs/icloud-design.md

| Heading | What it covered | Fate | Entries | Note |
|---|---|---|---|---|
| Decided already; 1; 2 | Sealed mail kept in the person's iCloud to fill other devices | dropped |  | Listed as dropped: a new device no longer downloads the archive (LST-02). |
| 3. A block | Sealed pieces; one that does not open is passed over | dropped |  | Format goes with iCloud; the tolerance for unopenable items lives on in SEAL-04. |
| 4. The list of blocks | Restore newest first, resume, and never bring back deleted mail | dropped |  | Goes with iCloud; LST-02 and LST-07 state the aim for the new sync. |
| 5. Two areas: Recent and Older | The phone keeps all mail, as the teammate chose | changed | LST-02, OFF-01 | Devices hold recent and opened mail; older mail needs a connection. |
| 6. Expiry | The vault decides what is gone; pieces of deleted mail linger in iCloud | changed | LIFE-04, LST-07 | Expired mail is erased with everything made from it. |
| 7. Sign out, and managing what iCloud holds | Sign out asks, clears the device and leaves iCloud; Settings lists copies | changed | KEY-09 | Asking and clearing are kept; the iCloud screen goes. |
| 8. New mail over iCloud | A Mac would feed new mail to the other devices | dropped |  | Never built; the vault's push was chosen (NTF-01). |
| 9. Bodies | Opened bodies shared through iCloud | dropped |  | Never built. |
| 10. What is never put in iCloud | Keys, drafts and the passphrase never go to iCloud | dropped |  | Moot without iCloud; KEY-05 and SEAL-06 cover device data. |
| 11. What the documents promise | The replica on the device and in its backup was not sealed | changed | SEAL-06 | On the device and in its backup mail is now stored only sealed. |
| 12 to 15. LeanNative, teammate steps, proofs, order | Platform and process work | internal |  | Not observable. |
| 16. A restore to rely on | Retries with reasons shown in Recent syncs; one tap of Sign out lost a restore | changed | HLT-05, KEY-09 | Restore is gone; visible sync reasons and Sign out asking first remain. |
| Questions; Answers | Sign out clears the device; Mac menu bar item; labels shared sealed | dropped |  | Choices about iCloud; clearing the device is KEY-09. The menu bar item was not built. |

## docs/lean-app.md

| Heading | What it covered | Fate | Entries | Note |
|---|---|---|---|---|
| 1. What the vault is, to a phone | Phone unlocks once, replicates every envelope, shows views, acts and fetches bodies on demand | changed | KEY-04, LST-02, LST-08 | A device loads its newest mail only and never downloads the whole archive. |
| 2. The principles (two keys, lock) | Identity sealed; replica in the clear under iOS protection and readable after Lock | changed | SEAL-06, KEY-05, KEY-08 | Mail on a device is stored only sealed; nothing can be read after Lock. |
| 2. The principles (writes are intents) | Taps show at once, queue durably, go in order, are withdrawn and shown if refused | kept | ACT-02, ACT-03, ACT-04, ACT-05, OFF-02, OFF-03 |  |
| 2. The principles (search on the phone) | Text search runs over the phone's replica plus archive segments | changed | SRCH-01, SRCH-10 | Search covers the whole vault on every device without a local replica. |
| 2. The principles (tasks, crypto, costs) | Tasks scoped to the account; one crypto implementation; slow crypto shown as progress | internal |  | Architecture and implementation choice; PLAN.md covers it. |
| 3. The shape (modules, scope) | Module layout, effect scope and the model's work field | internal |  | Code structure only. |
| 3. The shape (identity) | Same bundle id as the Swift app, installed over it | internal |  | Distribution; PLAN.md asks for a second TestFlight app beside v1. |
| 3. The shape (Access) | Sign-in through Access; a refused refresh shows the sign-in again | changed | KEY-04, KEY-07, KEY-13 | Sign-in is needed once; an unlocked device stays so until it is locked or revoked. |
| 4. The screens (views and counts) | Recent, Expiring, folders, message view, actions, counts computed on the phone | changed | LST-01, LST-03, LIFE-02 | Counts are the vault's, not the device's; All mail is added. |
| 4. The screens (Needs you) | List and chips from verdicts by assistants | dropped |  | Listed under Dropped: nothing feeds the list. |
| 4. Looked at, not only tested (rows, status) | Row shows name, subject, day, preview, paperclip; expiry within two weeks | changed | LST-05 | Expiry is marked within 7 days, not two weeks. |
| 4. One list, no tabs; Inbox bar | Inbox is the root; other lists in a sheet; bar has Done all, New, Settings | kept | LST-01, LST-06, ACT-06 |  |
| 4. A report tells Gmail; Not junk | Report marks spam in Gmail; Not junk reverses it and restores the message | kept | JUNK-04 |  |
| 4. What was sent from here is not in the Inbox | Sent mail stays out of Inbox and Done all, but is in Sent and search | kept | LST-01, ACT-06, SRCH-01 |  |
| 4. The check for spam runs by itself (labels, switch) | Inbox rows labelled Spam? or Phishing? on device, moves nothing, can be switched off | kept | JUNK-01, JUNK-02 |  |
| 4. The check for spam runs by itself (Not junk remembered, why on open) | Not junk clears a label for good; opening a labelled message shows the reasons | kept | JUNK-01, JUNK-10 |  |
| 4. Move N to Junk | Counts labelled rows, asks, moves exactly those, one Undo returns them | kept | JUNK-05 |  |
| 4. Mail that can be unsubscribed from is not called spam | List mail with a usable way out gets no Spam? label; Phishing? always shown | changed | JUNK-03 | The owner's earlier rule; v1 later reversed it and the spec follows that. |
| 4. A scrolled list stays where it is | Syncs, actions and opened messages do not move the list | kept | LST-06 |  |
| 4. Wide window: next message opens, list stays beside, upright | Acting opens the next message; list stays beside it; phone returns to list | kept | LST-17 |  |
| 4. A wide window's third column holds one thing | Message, Settings and Drafts replace each other, whichever was asked for last | internal |  | Layout detail from a bug; any correct three-pane app does it. |
| 4. A restore from iCloud waits on iCloud | Restore retries through iCloud failures and says what happened | dropped |  | Listed under Dropped: mail saved to and restored from iCloud. |
| 4. A snooze to a later day comes back at 08:00 | Later today 3 hours; tomorrow, 3 days, week, month at 08:00 | changed | LIFE-06 | Choices are tomorrow, Saturday, Monday or a chosen time; 08:00 follows the owner's current zone. |
| 4. A message being written is kept | Draft kept on the phone in the clear when leaving the app or locking | changed | SEND-03 | Saved sealed as it is written, in the app and the vault. |
| 4. Done all | Vault counts first, asks, leaves to-read mail, offers Undo, needs a connection | kept | ACT-06, OFF-04 |  |
| 4. Swipes; a row's menu | Swipe actions are the owner's choice for all devices; menu offers every action | kept | ACT-09 |  |
| 4. Keys | Shortcuts for message actions, new message, search, send, previous and next | kept | LST-18 |  |
| 4. Settings from the gear; the count is a person's | This device first, then preferences; readable counts | changed | SET-01, HLT-01, LST-03 | Settings opens with what needs the owner. |
| 5. What to prove | List of invariants and their theorem names | internal |  | Mapped theme by theme in the Proofs.lean rows. |
| 6. What the shell still lacks (push) | No push; mail learned of when opened or on background refresh | changed | NTF-01, NTF-04 | Push is required. |
| 6. What the shell still lacks (clock, swipes, menus) | Local times, swipe actions, row menus, shortcuts in the Mac's menu | kept | LST-05, LST-18, ACT-09 |  |
| 6. What the shell still lacks (selectable text, links) | Text selectable; links listed with host, opened in browser, Copy beside | kept | LST-11, LST-19 |  |
| 6. What the shell still lacks (links of a bad message) | No link offered once the check reads the message as phishing or off | changed | LST-12 | Links in phishing-like mail ask once more and name the host. |
| 6. What the shell still lacks (HTML, share, backup) | HTML shown as text; attachments shared through a temporary file; replica in backup | changed | LST-09, LST-10, LST-15, SEAL-06 | Formatted mail is shown; a backup reads nothing. |
| 7. Order of work (steps 1 to 7) | Build order: intents, views, search, bodies, one app | internal |  | History; the behaviours are mapped under their own headings. |
| 7. Order of work, step 8 Compose (send, undo, refusal) | Held eight seconds, Undo, sent once, refusal reopens editor, offline waits | kept | SEND-01, SEND-10, SEND-11, SEND-13, SEND-14 |  |
| 7. Order of work, step 8 Compose (From address) | From is typed; catch-all alias passed over with a note | changed | SEND-05, SEND-06 | Rule stated; an address that cannot send is refused before writing. |
| 7. Order of work, step 8 Compose (later: attachments, completion, forward) | Planned, not in v1's first cut | changed | SEND-02, SEND-08, SEND-09 | Now required. |
| 8. What is not decided | No Face ID for the list; only the passphrase after Lock; no assistant screens | changed | KEY-07, KEY-08, CLI-07 | Lock is kept as it was; approving an assistant's request on the phone is new. |
| 9. What the first real sync measured | Timings that led to the second format | internal |  | Measurements. |
| 9. What the replica should be | Device backup restores the mail; expired mail leaves the device's files | changed | LST-02, LST-07, LIFE-04, SEAL-06 | A backup reads nothing; expired mail still leaves every device. |
| 9. The format | Packs, row log, crash-safe write order, scrubbing of deleted mail | internal |  | Storage format; its promises are LST-07 and OFF-03. |
| 9. What changes with it | Opened mail readable on a locked vault and in an unsealed backup | changed | SEAL-06, KEY-08 | Reversed: stored only sealed. |
| 9. What it does not fix: the first sync | First sync opens every message, about an hour | changed | LST-02 | Newest mail within seconds; no full download. |
| 9. Order (a PR each) | Build order of the second format | internal |  | History. |
| 9. The newest mail first | Newest page first, then changes, then the walk back; resumes after a cut | kept | LST-02, LST-04, LST-07 |  |
| 9. A sync beside the person | Reading and acting work while a sync runs; the list fills | kept | LST-02, LST-06 |  |
| 9. A sync beside the person (Sign out asks first) | Sign out asks, says what is lost, and that Lock keeps the mail | kept | KEY-08, KEY-09, SET-05 |  |
| 9. Away from the front (interrupted sync, refresh) | A cut-off sync resumes on return; background refresh when iOS allows | kept | LST-06, LST-07, NTF-04 |  |
| 9. Away from the front (Keep going in the background) | Large downloads offered as a background task with a Live Activity | changed | LST-02 | No large download exists any more. |
| 9. What the last syncs did | Recent syncs list when, why, how much, how ended; nothing about messages | kept | HLT-05 |  |
| 9. What the last syncs did (survives Sign out) | The sync record stays on the device after Sign out | changed | KEY-09 | Sign out removes everything the app stored. |
| 9. Drafts, and a message being written that is left | Closing asks Save, Keep writing or Discard; drafts can be opened and removed | changed | SEND-03, SEND-15 | Saved as it is written, so closing no longer asks. |
| 9. Drafts (sent as that draft) | A sent draft is locked to one send, so no other device sends it again | kept | SEND-11 |  |
| 9. Faults found by looking at every screen | Words broken mid-word, text cut off, Settings losing its place | kept | LST-19 |  |
| 9. An address's box | Boxed mail leaves the Inbox; own list; release; own Done all; no notice | kept | BOX-01, BOX-02, BOX-03, BOX-04, ACT-07 |  |
| 9. Settings, 'Mail in iCloud' | Which devices saved, restore progress, pieces kept | dropped |  | iCloud saving is dropped. |
| 9. Mail in iCloud (saves, restores, lists) | Sealed pieces saved to and restored from private iCloud | dropped |  | iCloud saving is dropped. |
| 9. Mail in iCloud (a Mac left open syncs) | A Mac syncs each minute with its window behind others or minimised | kept | LST-06 |  |
| 9. A Mac indexes the archive for every device | A Mac builds the search index hourly; phones wait for it | changed | SRCH-08 | No device has to be left open. |
| 9. A search that answers, and one that reads everything | Bounded search says how far it read and offers all mail | kept | SRCH-06 |  |
| 9. A search that answers (search of one list) | A search covers the list it was typed in first | changed | SRCH-01 | Search always covers all mail except Junk. |
| 9. Measured again, as built | Timings, and store checks in CI | internal |  | Measurements. |
| 9. UI journeys instead of the XCTest file | How UI journeys run in CI | internal |  | Test tooling. |
| 10. Trying a pull request on a phone | TestFlight build for each pull request | internal |  | Release process. |

## docs/lean-cli.md

| Heading | What it covered | Fate | Entries | Note |
|---|---|---|---|---|
| What it is, and is not | Terminal client; diagnostics are counts, never mail | kept | SEAL-07, CLI-12 |  |
| What Lean already has; Two costs to measure | Crypto primitives and timings; ASCII-only passphrases | changed | KEY-05 | Any passphrase setup accepts works on every device; the rest is implementation. |
| Reaching the Worker | Machine or person sign-in; a wrong passphrase fails once; writes need a person | changed | CLI-01, CLI-02, KEY-06, KEY-13 | Named credentials per assistant replace the shared tool token and service token. |
| Signing in (mvault login) | Browser sign-in, renewed silently, no secret printed | changed | KEY-16, CLI-12 | A lapsed sign-in is named as such. |
| What the machine keeps | Keys in the Keychain, opened envelopes in plain files | changed | KEY-05, SEAL-06 | Mail on a device is stored only sealed; the passphrase is still never stored. |
| Commands | List, search, show, config, act; text by default, JSON on request | changed | CLI-03, CLI-04, CLI-05, CLI-11 | JSON is the default and text is asked for. |
| Commands (mvault send) | The command line could send with --yes | changed | CLI-06, CLI-07 | No assistant sends; the phone does after Face ID. |
| Tests and the oracle; Where it lives | Vectors, end-to-end tests, repository layout | internal |  | Development. |
| The app (2026-11-08) | Unlock, list, read, search, timed sync, lock keeps mail, sign out clears | kept | LST-01, LST-06, KEY-08, KEY-09 |  |
| Security stance | Unopenable blobs are refused without a panic; credentials never echoed | kept | SEAL-04, CLI-12 |  |
| Order of work | Build steps | internal |  | Process. |

## docs/previews.md

| Heading | What it covered | Fate | Entries | Note |
|---|---|---|---|---|
| whole file | Throwaway vaults for pull requests, and where CI credentials live | internal |  | Development infrastructure; no owner or correspondent sees it. |

## docs/push-design.md

| Heading | What it covered | Fate | Entries | Note |
|---|---|---|---|---|
| Decided already | New mail is announced by the vault's push, not through iCloud | kept | NTF-01 |  |
| 1. What exists today | Generic notices for new mail, a ready draft and a vault problem | changed | NTF-01, NTF-05, CLI-10 | The draft notice becomes a notice of an assistant's request. |
| 2. The proposal in one paragraph | A notice wakes the app to fetch, so mail is there when it opens | kept | NTF-04 |  |
| 3. Who is told what | Apple never gets a sender, a subject or a word of mail | kept | SEAL-07, NTF-01 |  |
| 4. What the app does when a notice arrives | Keys readable after first unlock, so a locked phone could fetch and open | changed | NTF-04 | A locked device may fetch but cannot open mail, which is stricter than v1. |
| 5. The notice a person sees | It says only New mail, and a tap opens that message | kept | NTF-01 |  |
| 6. Signing out, locking, another vault | A signed-out device hears nothing; a locked one still does | kept | NTF-03, NTF-01 |  |
| 7 to 10. LeanNative, teammate steps, proofs, order | Build steps, Apple set-up, tests | internal |  | Process and platform work. |
| Questions; Answers | Plain notice, Mac included, the tap opens the message | kept | NTF-01, NTF-04 |  |

## docs/search-index-design.md

| Heading | What it covered | Fate | Entries | Note |
|---|---|---|---|---|
| Asked for; Answers | Search everything on a phone without syncing it all | kept | SRCH-01, LST-02 |  |
| 1. What exists today | Old mail searched by headers only, through an index one Mac builds | changed | SRCH-02, SRCH-07, SRCH-08 | Text is searched too, and no particular device builds the index. |
| 2. The design (Mac indexes continuously) | New mail becomes searchable as the Mac app indexes it | changed | SRCH-08 | New mail is found as soon as it is listed, without a Mac. |
| 2. The design (Apple's model chooses terms) | A model picks index terms, maybe on Apple's servers | dropped |  | Never built; conflicts with sealing. SRCH-07 states a fixed opening part. |
| 2. The design (rows for all, envelopes for what matters) | Counts right for all mail while only some is held | kept | LST-03, LST-04, OFF-01 |  |
| 3 and 4. Order; not known yet | Build order and measurements to make | internal |  | Process. |

## docs/spam-design.md

| Heading | What it covered | Fate | Entries | Note |
|---|---|---|---|---|
| Decided already | Labels move nothing, one counted sweep with Undo, no unsubscribe on suspicious mail | kept | JUNK-01, JUNK-05, UNS-01 |  |
| 1. What exists today (the check) | Same verdict in words on every device, with nothing sent | kept | JUNK-02 |  |
| 1. What exists today (reports, APWG) | Report to Junk and Gmail, Not junk undoes it, phishing can go to APWG | changed | JUNK-04 | Gmail is always told; forwarding to the Anti-Phishing Working Group is listed as dropped. |
| 1. What exists today (unsubscribe) | The page opens in the browser; a mailto-only list is only named | changed | UNS-01, UNS-02, UNS-03 | One-tap unsubscribe and a ready message to the list's address are added. |
| 2. Apple's on-device options | Survey of Apple's model frameworks | internal |  | Research, no behaviour. |
| 3. The proposal in one paragraph | Rules plus a classifier that can only raise a verdict | dropped |  | Never shipped. Not in this version keeps the rule that a model may add a warning, never remove one. |
| 4. What runs on the device, and what it reads | Inbox is labelled from mail on the device; nothing is sent; can be switched off | kept | JUNK-01, JUNK-02 |  |
| 5. Beside today's check, or instead of it | Combining rules and model; unsubscribe follows the stricter | dropped |  | No model in this version; the rules' half is JUNK-02 and UNS-01. |
| 6 and 6a. The model, measured | The first classifier called too much ordinary mail spam and was not shipped | dropped |  | Not shipped in v1; better checks are listed as wanted later. |
| 7. How a verdict and its reasons are shown | Row chips Spam? and Phishing?, reasons in words, no chip for suspicious | kept | JUNK-01, JUNK-02, JUNK-03 |  |
| 8. The sweep button, and its Undo | Moves exactly the counted messages, with Undo, and Not junk afterwards | kept | JUNK-05, JUNK-04 |  |
| 9. What "report" could mean | A report tells the vault and Gmail, never a third party from a sweep | kept | JUNK-04 |  |
| 10. What would be proved | No move without a tap; labels change nothing; Undo is exact | kept | JUNK-01, JUNK-05, ACT-02, UNS-01 |  |
| 11. Adding the capability to LeanNative | How a model bridge would be added | internal |  | Build design. |
| 12 and 13. What is tested; order of work | Test plan and build order | internal |  | Process. |
| 14. Revision (personal model, Private Cloud Compute) | A personal model, then Apple's models, with a switch and daily limit | dropped |  | Never built. JUNK-02 says the check sends nothing anywhere; on-device models are listed as later. |
| Answers | Runs by itself with an off switch; labels not kept; Not junk button; Gmail told | kept | JUNK-01, JUNK-04, JUNK-05 |  |
