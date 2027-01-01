# MailVault: the spec

MailVault is one person's mail. Mail to their own domains and their Gmail arrives in a
vault on their Cloudflare account, sealed so that only their own devices can open it. They use it
from an app on iPhone, iPad and Mac. A command line tool, `mvault`, sets the vault up and lets
assistants work in it within limits.

This file says what MailVault does, as a person, a correspondent or an assistant can observe it. It
does not say how; that is [VAULT.md](VAULT.md) and [APP.md](APP.md). When this file and the code disagree, one of them has
a bug. [COVERAGE.md](COVERAGE.md) lists what proves each entry.

**Reading an entry.** Each has a permanent id and the phase that must deliver it: `p2` vault core,
`p3` app, `p4` search and send, `p5` Gmail, invitations, boxes, junk and health, `p6`
migration, `p7` the switch and the three weeks after, `p8` the Gmail purge, `p9` everything from a
sender, rules, quick controls and split inboxes. Everything up to `p6` is required before the owner
switches from v1. Where an entry names something a later phase delivers,
such as a list, a mark or a filter, that part is due with the later phase. An id is never used again:
an entry that no longer holds stays, marked `withdrawn`.

Phases finished: none

## What it is not

- Not for more than one person. There are no shared mailboxes or accounts.
- Not readable in a browser. A page that unlocks the vault would run code the server sends.
- Not hidden from Cloudflare as mail passes through. See the next section.
- Not a chat client: it has no unread counts and no conversation view. Mail is dealt with or it is not.

## Who could see what

| Someone who | Can | Cannot |
|---|---|---|
| copies the stored data | see the clear facts listed below; guess at a weak passphrase without limit | read any mail, draft or sender |
| controls the Worker, or may deploy it | see mail while it arrives or is sent; read and change every connected Gmail account, old mail included; send as the owner; add false records, alter or delete real ones | open mail in the vault, though the same mail may still be in Gmail |
| holds a device where MailVault is locked | see that there is new mail | open anything in the app or its files |
| holds a device where it is unlocked | read everything, mark mail and send as the owner, until it is revoked; afterwards, read what it already had | revoke a device or make an assistant without Face ID, Touch ID or the passphrase; approve a request without Face ID, Touch ID or the device's passcode |
| runs an assistant with `read` | read the mail the assistant asks for | send, delete, or change settings |
| runs an assistant with `ask` | read the answers the owner allowed, and nothing else | open any mail by itself, or learn anything before the owner allows it |
| writes mail to the owner | put words in front of the owner and their assistants, and an unanswered invitation in its message | make the vault send, delete or change a setting |

An assistant that believes a hostile message can still misuse whatever the owner allowed it. That is
why its acts are listed, can be undone, and never leave the vault without the owner.

**The clear facts**, all that is stored unsealed:

- For a message: its id, when and whether by Gmail it arrived, when it expires, its size, its folder, which of the owner's
  addresses it was for, its id in Gmail, its marks (done, snoozed until, to read, junk and which kind,
  kept), how far its sending has got, its verdict (the level, whether rules, a model or PCC gave it, and
  how sure; the reasons are sealed), which list it came from, and which block or rule caught it.
- For a draft: its id, its version and when it changed.
- For recognising what comes again: scrambled marks of messages, invitations, lists, and senders the
  owner blocked, knows or made a rule for. They are made with a secret that is not in the stored data, so they cannot be
  tested against a guess. A message's mark stays after the message is gone.
- For access: the locked keys, what checks each device's and assistant's credential, where devices are
  notified, and the Gmail credential, locked with a secret that is not in the stored data.
- For the vault: the owner's addresses, domains and boxes; names of devices and
  assistants and when they were seen; what each assistant did, to which item and when; for each request of
  an assistant, when it came, how many queries it says it has, what became of it and on which device (its words are sealed);
  preferences; for each list, how much came, how many in a row were never opened, its newest message,
  until when it is muted, when and how the owner left it, whether the list took it and where its later mail
  goes; for each rule, where it sends mail, whether it covers a whole domain and when it was made; how many splits
  there are and when each was pinned; counts, times
  and error codes of background work, and which device did it.

## Words

- **Inbox**: mail that is not done, not snoozed, not sent, not junk and not boxed. Mail the owner
  sends to themself is the one exception (RTE-12).
- **Done**: dealt with. It leaves the Inbox and stays in the vault until it expires.
- **Kept**: given a later expiry than usual, or none.
- **Box**: one of the owner's addresses, set aside with its own list.
- **Owner's act**: something only the person can do, never an assistant.
- **Locked**: MailVault was locked on the device and needs the passphrase. A phone showing its own lock
  screen is not locked in this sense: whoever can open the phone can open the app.

## SEAL: what is sealed

- **SEAL-01** `p2` Everything a message says is sealed before it is stored: sender, subject, text,
  attachments and invitation. So are drafts, the names of blocked senders and the search index.
  Only the owner's devices can open them.
- **SEAL-02** `p2` Nothing is stored unsealed beyond the clear facts listed above.
- **SEAL-03** `p2` No key that opens stored mail is ever sent to the server, in setup, use, recovery or
  migration.
- **SEAL-04** `p2` A sealed item opens only as the item it was made for. One that was damaged, moved or
  cut short is shown as "could not be opened", and never hides the mail around it.
- **SEAL-05** `p2` A copy of the stored data cannot be used to check a guess at what a message says, such
  as a login code.
- **SEAL-06** `p3` On a device, mail is stored only sealed, and a copy of the app's files or backup reads
  nothing. An attachment opened for preview or sharing is the one exception: its copy is kept out of
  backups, and removed when the message closes and sharing has ended, or at the next start.
- **SEAL-07** `p2` Logs, notifications and error reports never contain an address, a subject or a word of
  mail.
- **SEAL-08** `p5` The vault's credential for Gmail is never shown again once given, by any screen,
  command or error.
- **SEAL-09** `p4` Nothing is sent from a domain while Cloudflare keeps the full text of its sent mail
  ("Email preview"); `mvault` turns that off. Setup says that Cloudflare still keeps the sender,
  recipients and subject of sent mail for about 30 days.

## KEY: passphrase, devices and recovery

- **KEY-01** `p2` A vault is set up once, with `mvault` on a Mac. Setup offers a generated passphrase of
  six random words, and refuses one of the owner's that it rates below 60 bits.
- **KEY-02** `p2` Setup gives a recovery kit to print, with the vault's address and the name of the
  sign-in account, never its password or codes, and asks for part of it back before finishing. It says
  plainly that whoever holds the kit can read all the mail if they can also sign in as the owner or have a
  copy of the stored data. It also says that losing both kit and passphrase loses the mail.
- **KEY-03** `p2` The recovery kit and the owner's sign-in open the vault on a clean Mac without the
  passphrase or any other device, and set a new passphrase. Setup refuses a sign-in whose codes or
  recovery would arrive only in this vault.
- **KEY-04** `p3` A new device needs the vault's address, the owner's sign-in and the passphrase, once. It
  then appears in the list of devices with its name and when it was last seen.
- **KEY-05** `p2` The passphrase is never stored, logged or sent. Spaces around it do not matter, and it
  works the same on every device; setup refuses one for which that cannot be promised.
- **KEY-06** `p2` Three wrong passphrases are free; then the vault makes each further try wait, from 2
  seconds doubling to an hour, counting tries from all devices together. Setup says that these waits do
  not bind someone who has copied the stored data: against them only the strength of the passphrase
  counts.
- **KEY-07** `p3` A device that is unlocked stays so through restarts, updates and lost connections, until
  it is locked or revoked. Being offline never asks for the passphrase.
- **KEY-08** `p3` Lock takes effect at once and keeps the mail, sealed. Until the passphrase is given
  nothing in the app can be read, and unlocking shows the same mail without fetching it again. Unlocking
  needs the vault to be reachable, so a copied device cannot be guessed against.
- **KEY-09** `p3` Sign out asks first, then removes the mail, the keys and everything else the app stored,
  and ends the device's access at the vault. It says if something written there has not reached the vault
  yet. Done offline, it says that the device must still be revoked from another one.
- **KEY-10** `p2` The owner can revoke one device, or all others. It can do nothing at the vault from that
  moment, and what it holds cannot open mail that arrives afterwards. It erases itself when the app on it
  next connects.
- **KEY-11** `p2` The revoke question says what revoking cannot do: a lost device may still show the mail
  it already had.
- **KEY-12** `p2` Changing the passphrase needs the current one or the kit; all mail stays readable and
  devices already unlocked stay unlocked. The old passphrase stops working at the vault at once and, even
  with an earlier copy of the stored data, cannot open mail that arrives afterwards. The change says that
  with such a copy the old one still opens the mail that came before the change.
- **KEY-13** `p2` Only people on an explicit list, and assistants whose credential the owner made, can
  reach the vault at all. An empty list admits nobody, and neither does a sign-in that cannot be checked.
- **KEY-14** `p2` Someone who is not admitted learns only that a vault answers there.
- **KEY-15** `p2` With the passphrase or the kit the owner can make a new kit; the old one stops working
  at the vault at once and cannot open mail that arrives afterwards. Revoking a device or changing the
  passphrase leaves the kit working. With both lost, a device still unlocked goes on reading, but the
  vault cannot be recovered.
- **KEY-16** `p3` When the owner's sign-in has run out, about once a month, the app says that, not "no
  connection", and offers to sign in again. Meanwhile its mail can be read, actions wait, and the
  passphrase is not asked for.
- **KEY-17** `p3` Only the vault's own answer that a device is revoked locks or erases it. Any other
  refusal, such as one from the sign-in in front of the vault, erases nothing.
- **KEY-18** `p3` Revoking a device, and making or widening an assistant's credential, need Face ID, Touch
  ID or the passphrase each time. Revoking a Mac withdraws the assistants set up on it, and revoking all
  others offers to withdraw every assistant.

## LST: lists and reading

- **LST-01** `p3` The app opens on the Inbox, newest first. The other lists are Expiring, To read,
  Snoozed, Sent, Done, Junk, Drafts, All mail, one for each box and one for each split.
- **LST-02** `p3` A new device shows its newest mail within 10 seconds of unlocking on an ordinary
  connection, and can read, search and act at once. It never has to download the whole archive.
- **LST-03** `p3` Counts are the vault's, for all its mail, not only what the device holds. A pinned split's is that of
  its last whole search, with when; a built-in split's is of what the device shows, and says so if there may be more.
- **LST-04** `p3` Scrolling reaches all the way back. Each message appears exactly once, also when mail
  arrives meanwhile, and the list says when it has ended.
- **LST-05** `p3` A row shows the sender's name, the subject, the start of the text and when it came: a
  time today, a date before. Marks show an attachment, an invitation, "to read", a spam label, and expiry
  within 7 days.
- **LST-06** `p3` New mail appears by itself while the app is running, within a minute, and when the list
  is pulled or, on a Mac, its Refresh is clicked. On a Mac that holds with its window closed too. The list keeps its place through syncs,
  actions and opened messages.
- **LST-07** `p3` Every message in the vault can be found in its list and opened on every connected
  device, and one deleted from the vault leaves each device when it next connects. This holds after any
  time away and any interruption.
- **LST-08** `p3` A message opens at once with its header, and the body follows. The header shows all
  recipients, which of the owner's addresses it reached, and whether it is an automatic reply or a
  delivery report.
- **LST-09** `p3` Formatted mail shows formatted, with the pictures sent inside it. "Show as text" is
  always there.
- **LST-10** `p3` Opening a message contacts nobody, whatever it contains. Remote images are counted and
  replaced, and load only for that message when the owner asks.
- **LST-11** `p3` A link opens only when tapped, outside the app, after showing its real host, with Copy
  beside it. Only web and mail addresses become links, in messages and invitations; anything else is shown
  as text.
- **LST-12** `p5` In a message that reads as phishing, a link asks once more before it opens, naming the
  host.
- **LST-13** `p3` Names, subjects and file names show decoded in any script. What cannot be decoded shows
  as it arrived.
- **LST-14** `p3` No message up to the arrival limit, however malformed, can stop other mail arriving or
  keep the app from answering a tap within a second.
- **LST-15** `p3` Attachments are listed with name, kind and size, and can be previewed, saved or shared.
  The whole original message can be shared as a file.
- **LST-16** `p5` A message too large for the vault shows its headers and says the rest is in Gmail. The
  owner can fetch it, and an incomplete fetch stores nothing. The app may show such a message only as
  text, with its attachments to save one at a time.
- **LST-17** `p3` On an iPad or Mac the list stays beside the message. After an action the next message
  opens; on a phone the list returns.
- **LST-18** `p3` On a keyboard, every action on a message, and new message, search, sync, send and moving
  to the previous or next message, has a shortcut that does what its button does. The Mac's menus list
  them.
- **LST-19** `p3` Text can be selected, copied and enlarged to the system's largest size, and nothing is
  cut off or broken mid-word. Every control has a name for VoiceOver.
- **LST-20** `p3` A vault that has never held mail says so in its Inbox, and names the command that brings
  mail over from v1. Nothing is brought over until the owner runs it.
- **LST-21** `p3` It starts fast. An unlocked device shows its list within 2 seconds of being opened,
  however much mail the vault holds and however long the device has been used, with or without a
  connection. Starting never waits on mail that is not on the screen.

## SRCH: search

- **SRCH-01** `p4` Search covers all mail in the vault except Junk, on every device, newest first. From
  the Junk list, or with `in:junk`, it searches Junk instead.
- **SRCH-02** `p4` Plain words must all be present, in the subject, people, list, attachment names or
  text. Case, accents and width do not matter, and three letters or more match the start of a word.
- **SRCH-03** `p4` `"A phrase"` needs its words together. `-word` leaves out mail that has it, and a
  negated address or phrase leaves out only mail that has all of it.
- **SRCH-04** `p4` `from:`, `to:` (also Cc), `subject:`, `list:`, `has:attachment`, `has:invite`,
  `is:done`, `is:snoozed`, `is:toread`, `is:kept`, `is:expiring`, `in:inbox`, `in:sent`, `in:junk`,
  `in:box`, `before:` and `after:` narrow a search. Each can be negated, and both dates include their day.
  `from:` and `to:` match a name, a whole address, the part before the @, or a domain.
- **SRCH-05** `p4` A filter the search does not know is searched for as text, never ignored.
- **SRCH-06** `p4` A search says how far it looked. One that stopped early offers to go on, and never says
  "nothing found" while some mail is unexamined.
- **SRCH-07** `p4` Long texts are searched only in their opening part, and the search screen says so.
- **SRCH-08** `p4` New mail can be found as soon as it is listed. Mail stays searchable when no device
  has been open for a long time, though the first search after that may take longer and says so.
- **SRCH-09** `p4` Mail that is gone from the vault, or in "Recently expired", is never found and does not
  count.
- **SRCH-10** `p4` The app and `mvault` find the same mail for the same words.

## ACT: dealing with mail

- **ACT-01** `p2` Done takes a message out of the Inbox, takes off its to-read mark and any snooze, and
  does not change its expiry. Undo puts all of it back. Snoozing a done message takes off done; Sent and
  Junk mail cannot be snoozed.
- **ACT-02** `p3` An action shows at once and offers Undo, which takes back exactly that action and
  nothing else. It stays until the next action. Done, snooze, to read, keep and junk can also be taken
  back at any later time from the message.
- **ACT-03** `p2` An action reaches every device. When two devices change the same mark, the one that
  reaches the vault last wins.
- **ACT-04** `p2` Repeating a request, or losing its answer, never applies an action twice.
- **ACT-05** `p3` If the vault refuses an action, the screen goes back and says why. A busy or unreachable
  vault is not a refusal: the action waits.
- **ACT-06** `p3` "Done all" first asks the vault how many, and shows the number and how many to-read
  messages stay. It leaves alone mail marked to read, snoozed, sent or boxed, and any that entered or
  returned to the Inbox after the list on the screen was loaded, whatever its date. One Undo restores all
  of it.
- **ACT-07** `p5` In a box, "Done all" covers that box and nothing else.
- **ACT-08** `p3` To read puts a bookmark on a message and leaves it where it is. The mark goes when it is
  taken off or the message is done.
- **ACT-09** `p3` Every action has a button or menu item. The owner chooses what a swipe each way does,
  for all devices: snooze (left, at first), done (right, at first), to read, keep, expire or nothing.

## BULK: everything from a sender

- **BULK-01** `p9` "Everything from…" a sender, a domain or chosen lists looks through all mail but Junk, Sent and mail
  the owner sent to themself. A domain covers its subdomains, and is never offered for shared providers or the owner's
  own domains. Before acting it names the count, each address, where the mail is and what it leaves alone.
- **BULK-02** `p9` It acts only once the search is whole, and only on the messages it showed. Each button names how
  many messages it will change, not counting those already so.
- **BULK-03** `p9` Mail marked to read, snoozed, kept or boxed, and a contact's mail in a domain action, is left alone
  unless the owner ticks it, also when it changed after the search. Expire never takes kept mail.
- **BULK-04** `p9` One Undo takes back a whole action, however many parts it was sent in, after later actions and
  after a restart, for 7 days. If the vault refuses a part, the rest are not sent and the app says how many were done.
- **BULK-05** `p9` Expire asks first, naming the number and the 7 days to restore them. "Recently expired" can
  restore them all at once.
- **BULK-06** `p9` A confirmed action finishes even if the app is closed. Single actions taken meanwhile are not held
  up behind it.
- **BULK-07** `p9` "Unsubscribe and mark done" and "Unsubscribe and expire" leave by the list's header, then mark the
  mail, even if the list refuses. Mail that looks off or like phishing is never written to.
- **BULK-08** `p9` Any search can act on all its results, up to 25,000.
- **BULK-09** `p9` The Inbox can be grouped by sender, each with its count and a way to act on everything from it.
  Senders show as they are counted, the most so far first, under how far the count came. Done all and Unsubscribe on a
  group act on its counted mail, so they wait for the whole count; everything from a sender does not.
- **BULK-12** `p9` By sender can also group all mail, not only the Inbox: the newest 25,000 messages that are not Junk,
  expired or the owner's own Sent mail, each sender with how many it sent and how many are still in the Inbox, the most
  first; a tap shows everything from that sender. Grouping does not keep the rest of the app waiting, and senders show as
  they are counted, the most so far first. An action on either list, or on the sheet a row opens, takes what it changed
  off both at once, and its Undo puts it back; one on a list's counted mail waits for the whole count.
- **BULK-13** `p9` From "Everything from…" one sender or domain, "Block and move N to Junk" does both in one step. One
  Undo returns the mail, and the block stays until it is lifted. It is not offered for a contact, or for a domain when
  that would also catch a contact or an address the owner unticked.
- **BULK-10** `p9` A large action does not make a device hold more: after 20,000 messages expire at once, it holds
  about as much as before.
- **BULK-11** `p9` With "Archive in Gmail" on, expiring in bulk also takes the mail out of Gmail's inbox.

## RULE: rules for future mail

- **RULE-01** `p9` A sender, or a whole domain, can be ruled "done" or "expire in 30 days". Its new mail then arrives
  done, with no notification, and with the second also expiring 30 days after the vault received it, whatever date
  it carries. With "Archive in Gmail" on, ruled mail fetched from Gmail also leaves Gmail's inbox.
- **RULE-02** `p9` Junk of any kind beats a rule, and a contact's own address beats a rule on its domain. Mail that
  claims one of the owner's domains is never ruled, and a shared provider or one of the owner's domains cannot be
  ruled whole.
- **RULE-03** `p9` Settings lists each rule with when it was made and what it caught. Return sends what it caught
  back to the Inbox, with one Undo, and Remove stops the rule and leaves the caught mail where it is. Rules are the
  owner's alone: no assistant sees or makes one.
- **RULE-04** `p9` A message from a ruled sender says so, with Remove.

## QCK: quick controls

- **QCK-01** `p9` With a keyboard, single letters act on the chosen message, each as its button does: e done, # expire,
  u everything from, h snooze, l to read, j and k next and previous, x choose, r, a and f reply, to all and forward. The
  chords stay, and a switch for this device only turns the letters off.
- **QCK-02** `p9` A letter typed into a field, such as Search or a draft, goes into the field and never acts.
- **QCK-03** `p9` Several messages can be chosen, one at a time, all shown at once, or the chosen one and all below
  it. One action on them is one Undo, and Esc lets go of the choice.
- **QCK-04** `p9` On an iPad or a Mac, ⌘K finds any action or place by its name. A sender, list or query typed there
  opens the "Everything from…" preview, and never acts on it directly.
- **QCK-05** `p9` The chosen row stays in view as the choice moves.
- **QCK-06** `p9` With a keyboard, Esc always goes one step back, also while a field is typed in: it closes the sheet or the
  question that is up, else what is being written, which stays a draft, else it lets go of the choice, else it closes the
  open message, else Search or the page that is open. It never sends, discards or marks anything.

## SPL: splits

- **SPL-01** `p9` A search can be pinned as a split beside the Inbox, on every device, with how many its last whole search
  found and when.
- **SPL-02** `p9` A split's Done all opens the "Everything from…" preview over its Inbox mail, and never acts at once.
- **SPL-03** `p9` What a split searches for is sealed. The vault knows how many there are and when each was pinned.
- **SPL-04** `p9` A pinned split shows the Inbox mail that Search finds for its words, and nothing else.
- **SPL-05** `p9` Three splits are built in: People, the Inbox mail from contacts; Automated, what no person wrote; and
  Invitations. Splits take nothing out of the Inbox itself.

## LIFE: snooze, keep and expire

- **LIFE-01** `p2` Mail expires 90 days after it arrives, or was sent, unless it is kept. The owner can
  change the number for mail still to come.
- **LIFE-02** `p3` Keep offers a year, forever or a date, for one message or many, and never makes mail
  expire sooner than it would have. "Expiring" lists what goes within 7 days, soonest first, with Keep
  all.
- **LIFE-03** `p2` Mail expires within a day of its date, however much is due. A keep made before then
  always wins, and one made offline in time brings the message back if it reaches the vault within 7 days;
  after that the app says it came too late.
- **LIFE-04** `p3` Expired mail leaves every list and can be restored from "Recently expired" for 7 days.
  After that it is erased, and no device, search or command can show it again. What remains is the
  scrambled mark that keeps it from coming back, and, sealed, its header for up
  to 30 days in Cloudflare's own database history and its words in the search index until one of the
  owner's devices next tidies it.
- **LIFE-05** `p3` "Expire now" asks first, then treats the message as expired.
- **LIFE-06** `p3` Snooze offers later today (3 hours), tomorrow, Saturday, Monday, or a chosen date and
  time. Except the first and the last, it returns at 08:00 by the clock of the device it was set on.
- **LIFE-07** `p3` A snoozed message returns to the Inbox at its time on every device, and still expires
  on its date. Choosing a time after that date says so and offers Keep; without it the snooze is not set.
- **LIFE-08** `p5` Mail that left the vault does not come back when Gmail or a sender delivers the same
  message again. If it cannot be told whether it is the same, one arriving directly is kept as new, and
  Gmail's copy is not stored but is listed for the owner, who can take it in. This is the one exception to
  keeping both in doubt (RTE-04).
- **LIFE-09** `p3` Taking back a keep leaves a message at least 7 days. Undo or restore returns a message
  to the list it left with its earlier expiry, or the usual number of days from then if that is later.

## SEND: writing and sending

- **SEND-01** `p4` New message, Reply, Reply all and Forward. Mail is sent as plain text, and a reply
  quotes the original and joins its conversation.
- **SEND-02** `p4` Forward carries the original's text and attachments, and says what it left out if they
  are too large. A reply never carries them.
- **SEND-03** `p4` What is written is saved as it is written, sealed, in the app and then the vault. It
  survives closing, locking and restarting, can be continued on another device, and does not expire.
- **SEND-04** `p4` A draft changed in two places is never silently overwritten: both versions are kept and
  the owner is told.
- **SEND-05** `p4` A reply comes from the address the mail was sent to. If that address has been used only
  once and was never set up, the owner's default is used instead, with a note and the other one tap away.
  A reply to a sender that looks automatic says that it may not be read.
- **SEND-06** `p4` The owner may send as any address on their sending domains, or as a connected Gmail
  address. Choosing offers the default, then addresses that were set up, then recent ones. An address that
  cannot send is refused with the reason when it is chosen.
- **SEND-07** `p5` A reply from a Gmail address goes out through Gmail, and joins the conversation there
  if the original is still in that account.
- **SEND-08** `p4` Typing a name offers people from the owner's mail, those written to first. Mailing
  lists and automatic senders are not offered.
- **SEND-09** `p4` Files and photos can be attached, seen with their sizes and removed. Anything over a
  limit is refused at once, naming the limit, and what is written stays.
- **SEND-10** `p4` A sent message waits the 5 to 30 seconds the owner chose, 8 at first, during which Undo returns it to the editor. If the app
  is left in that time, the message goes then if the system allows, otherwise when the app next runs, and
  shows as waiting until it has gone.
- **SEND-11** `p4` A message is sent at most once, whatever is retried, restarted or lost, and also when
  the same draft is sent from two devices. Once sent it leaves Drafts everywhere.
- **SEND-12** `p4` The sealed copy in Sent exists before the message leaves. Bcc recipients are in that
  copy and in nobody else's.
- **SEND-13** `p4` A message shows as waiting, sent, refused or unknown, for each recipient where they
  differ. Refused returns it to the editor with the reason, addressed only to those it did not reach.
  Unknown is never resent by itself: the owner can mark it sent, or send again after a warning that it may
  arrive twice.
- **SEND-14** `p4` A message written offline waits and goes the next time the app runs and can reach the
  vault. It says that the app has to be opened for that.
- **SEND-15** `p4` Closing the editor, or going elsewhere, keeps what was written in Drafts, and an empty
  editor leaves nothing. Only Discard removes a draft, and it asks first.
- **SEND-19** `p9` With "Send and mark done" on, the message a reply or a forward answers is marked done once
  that was sent, with an Undo of its own. If it was refused, or nobody knows whether it was sent, the message stays
  where it was. It is off at first, and an answer to an invitation never does it.

## CAL: invitations

- **CAL-01** `p5` An invitation shows at the head of its message. One that a newer version or a
  cancellation has overtaken says so and opens the newer one, also when they arrived out of order. A
  change that cannot be tied to the event's organizer is shown as a claim, and changes nothing about the
  others.
- **CAL-02** `withdrawn` Left out on 2026-12-17: there is no calendar of MailVault's own. An invitation
  can be added to the device's calendar (CAL-03).
- **CAL-03** `p5` It shows the time here, and in its own zone if different, whether it repeats, the
  place, the organizer, the guests and their answers. An all-day event stays on its date in every zone,
  and a time zone that is not known is said to be. It can be added to the device's own calendar, and a
  join link opens like any link.
- **CAL-04** `p5` Yes, No and Maybe send the organizer an answer from the invited address, which can be taken back as long as a
  message can (SEND-10); if that address cannot send, the event says so. It shows whether the answer is waiting, sent or failed, and cannot tell
  whether the organizer's calendar took it.
- **CAL-05** `withdrawn` Left out on 2026-12-17: there is no calendar of MailVault's own. An invitation
  can be added to the device's calendar (CAL-03).
- **CAL-06** `p5` Invitations from Google, Outlook and Apple all work, inline or attached. A malformed
  one never hides its message.
- **CAL-07** `withdrawn` Left out on 2026-12-17: there is no calendar of MailVault's own. An invitation
  can be added to the device's calendar (CAL-03).
- **CAL-08** `withdrawn` Left out on 2026-12-17: there is no calendar of MailVault's own. An invitation
  can be added to the device's calendar (CAL-03).
- **CAL-09** `withdrawn` Left out on 2026-12-17: there is no calendar of MailVault's own. An invitation
  can be added to the device's calendar (CAL-03).
- **CAL-10** `withdrawn` Left out on 2026-12-17: there is no calendar of MailVault's own. An invitation
  can be added to the device's calendar (CAL-03).

## BOX: addresses set aside

- **BOX-01** `p5` From a message or Settings, one of the owner's addresses can be set aside in a box. Its
  mail, past and future, leaves the Inbox for the box's own list on every device. This holds also for mail
  from Gmail that names the address only in its delivery headers, as GitHub's does.
- **BOX-02** `p5` Mail that also reached an address with no box is in the Inbox and not in the box,
  whichever copy came first. The Gmail account it came through counts only if no other address of the
  owner's is named. Mail that reached two boxes is in both.
- **BOX-03** `p5` Releasing a box returns to the Inbox what is not done. Neither boxing nor releasing
  changes any message.
- **BOX-04** `p5` Boxed mail sends no notification. It is stored, searched and expires like other mail.
- **BOX-05** `withdrawn` Left out on 2026-12-17: a box is the vault's own, and changes nothing in Gmail.

## JUNK: spam, phishing and blocked senders

- **JUNK-01** `p5` New Inbox mail is judged on a device, and the vault keeps one verdict for each message, so every
  device shows the same. What is surely spam goes to Junk by
  itself, by an ordinary operation that Undo and "Not junk" take back, while phishing is labelled "Phishing?" and never
  moved, unsure spam "Spam?", and either switch can be turned off.
- **JUNK-02** `p5` A labelled message, or one in Junk, says at its head why, with every reason in words; mail that
  looks right says nothing. The rules send nothing anywhere and give every device the same answer. If the text or its
  links could not be read it says so, and never that nothing looks wrong.
- **JUNK-03** `p5` A message that looks like spam is labelled also when it offers a proper way to
  unsubscribe, and Unsubscribe is then offered beside Move to Junk. "Phishing?" is always shown.
- **JUNK-04** `p5` Reporting spam or phishing moves a message to Junk, and marks it spam in Gmail if it is
  there. "Not junk" returns it to where it was, or to the Inbox or its box if it arrived in Junk, and
  undoes in Gmail only what the report did.
- **JUNK-05** `p5` "Move N to Junk" names the number, asks, and moves exactly the labelled messages
  counted. One Undo returns them.
- **JUNK-06** `p5` The owner can block a sender or a whole domain, see what each block has caught, and
  lift it. Their own domains and shared providers such as gmail.com cannot be blocked whole. Lifting a
  block leaves in Junk what it caught, and no block touches mail the owner sent.
- **JUNK-07** `p5` A blocked sender's mail goes to Junk with no notification, and is never refused or
  lost.
- **JUNK-08** `p5` Junk appears only in Junk, with why it is there.
- **JUNK-09** `p5` The check believes only what the server that received the mail found, never a result
  the sender wrote into the message. Mail that claims one of the owner's domains without proof reads as
  phishing.
- **JUNK-10** `p5` Everyone the owner writes to becomes a contact by itself: from MailVault, from Gmail's Sent, and from
  the Sent mail on the Mac; "Add to contacts", and "Not junk" on mail proven to be its sender's, add one too. A contact's
  mail that proves to be theirs is never labelled "Spam?" or moved as spam, though "Phishing?" still shows, and "Not
  junk" keeps a message from being labelled or moved again.
- **JUNK-11** `p5` Mail that fails its sender's own checks is in Junk as it arrives, with no notification, before any
  device has judged it: DMARC failed and the sender asks that such mail be refused or set aside, unless a forwarder
  vouches for it; or it claims one of the owner's domains and nothing proves it. Only the receiving server's own findings
  count, and the vault and the app read them alike.

## UNS: leaving a list

- **UNS-01** `p5` Unsubscribe is offered where the sender's list header offers it, and shows where it goes
  before anything is sent. It is never offered on mail that looks off or like phishing, and links in the
  text are never used.
- **UNS-02** `p5` Unsubscribe stands beside the sender, and one tap does it, asking nothing. Where the list supports
  it the vault sends the request and says whether it was accepted; otherwise the page opens in the browser, or an
  ordinary message to the list's address opens ready to send. Every way is remembered by the vault.
- **UNS-03** `p5` Unsubscribing, by any way, marks done all of the sender's mail in the Inbox, also what this device
  has not fetched, with one Undo; what else it does follows UNS-08.
- **UNS-04** `p5` "Lists" in Settings names every list mail comes from, with how many came and how many in a row were
  not opened, the ones never opened first, and leaves one or all of those at once. Leaving all lists, or the never-opened
  ones, can also mark all their mail done, after one preview. Mail that looks off or like phishing is never written to,
  and the page says so.
- **UNS-05** `p5` What a list sends more than three days after it was left goes where the owner chose on leaving: to
  Junk, saying so, which is the default, or to Done, or to Expiring for 30 days. It never notifies. "Not junk" on mail
  that is in Junk for this joins the list again: what it sends after comes to the Inbox.
- **UNS-06** `p5` Moving a list's mail to Junk, by the owner or by itself, also leaves the list when its one tap is
  proven to be the sender's own. Never for phishing, or mail that looks off.
- **UNS-07** `p5` A list whose last six messages were not opened is suggested at the head of the Inbox, one at a time,
  with Unsubscribe and Keep; Keep asks no more for 90 days. A judge looking at a message is not an opening.
- **UNS-08** `p9` The owner chooses what unsubscribing also does with the sender's mail already here: mark it done,
  which is the default, expire it after asking, or ask each time. The choice is the same on every device.
- **UNS-09** `p9` The Lists page says whether each one-tap request was accepted, refused or met silence, with the
  list's page when it was refused. It says that it counts only list mail since lists were first counted, and at most
  500 lists.
- **UNS-10** `p9` Sending the message a list asks for to unsubscribe does not make the list a contact.

## GML: Gmail

- **GML-01** `p5` The owner can connect one or more Gmail accounts, each through a Google project made
  from that account, which `mvault` walks through. New mail there appears in the vault within five minutes
  while Google answers.
- **GML-02** `p5` No Gmail message is skipped silently. One that cannot be taken is retried for about five
  days, then listed for the owner, who can try again, and never holds up the others.
- **GML-03** `p5` A gap, such as days without a connection, is found and filled.
- **GML-04** `withdrawn` Left out on 2026-12-17: what Gmail had before is in v1, and comes with the move
  (MIG-01).
- **GML-05** `withdrawn` Left out on 2026-12-17: what Gmail had before is in v1, and comes with the move (MIG-01).
- **GML-06** `p5` Mail Gmail has only under Sent is filed in Sent, and mail in its Spam is filed in Junk.
  Its drafts, and new mail already in its Trash, are not copied.
- **GML-07** `p5` Connecting, importing and reading change nothing in Gmail. Each switch that does is off
  until the owner turns it on. Without a switch, only two acts of the owner's change Gmail: sending from a
  Gmail address, and reporting junk or taking that back.
- **GML-08** `p5` With "Archive in Gmail" on, marking a message done takes it out of Gmail's inbox within
  a minute while Google answers, and Undo puts it back if MailVault took it out. Mail marked before the
  switch is not touched. A message in two connected accounts is left alone in both.
- **GML-09** `p5` When Google stops accepting the connection, the app says so and names the command that
  reconnects it. Nothing is lost meanwhile, and waiting changes are made afterwards.
- **GML-10** `p5` Disconnecting an account keeps the mail already here. While a purge of that account
  runs it is refused, and says to cancel that first.
- **GML-11** `p8` The purge moves mail to Gmail's Trash and never deletes it. It starts only as an owner's
  act, after an import that left nothing behind and while new Gmail mail is arriving normally. A trial
  moves one message and names it.
- **GML-12** `p8` The purge touches a message only if the vault holds that same message, complete, now.
  Expired mail does not count as held.
- **GML-13** `p8` The purge reports what it left and why, and stops within five minutes when switched off.
- **GML-14** `p5` With "Archive in Gmail as it arrives" on, which is the owner's to turn on, each new
  message fetched from Gmail leaves Gmail's inbox once the vault has all of it. One that is too large to
  hold, or could not be stored, stays there. Mail fetched before the switch is not touched, and marking done
  here then changes nothing there.
- **GML-15** `p9` Gmail follows a large action within minutes while Google answers, checking each message's labels
  first. Only mail still in its inbox is taken out; mail in its Trash or Spam, or in two connected accounts, is left alone.
- **GML-16** `p9` "Move to Gmail's Trash what I expire" starts off, and acts only with "Archive in Gmail" on: then
  expiring a message moves it to Gmail's Trash, never deleting it. Undo and Restore take it back out, to the inbox only
  if it was there.

## RTE: what happens to arriving mail

- **RTE-01** `withdrawn` Left out on 2026-12-17: which mail reaches the vault, and what is forwarded, is
  set at Cloudflare.
- **RTE-02** `p2` A message the vault accepts to keep is never lost. If it cannot be stored it is not
  accepted, so that the sender's server tries again or tells the sender.
- **RTE-03** `p2` A message delivered more than once, by any path, is kept once, with every address it
  reached. A copy whose words or files were changed on the way counts as another message.
- **RTE-04** `p2` Two different messages are both kept even if they claim the same identity, and in doubt
  both are kept. The exception is mail the vault itself sent: a copy that comes back is that message and
  is not stored again.
- **RTE-05** `withdrawn` Left out on 2026-12-17: which mail reaches the vault, and what is forwarded, is
  set at Cloudflare.
- **RTE-06** `withdrawn` Left out on 2026-12-17: which mail reaches the vault, and what is forwarded, is
  set at Cloudflare.
- **RTE-07** `withdrawn` Left out on 2026-12-17: which mail reaches the vault, and what is forwarded, is
  set at Cloudflare.
- **RTE-08** `withdrawn` Left out on 2026-12-17: which mail reaches the vault, and what is forwarded, is
  set at Cloudflare.
- **RTE-09** `withdrawn` Left out on 2026-12-17: which mail reaches the vault, and what is forwarded, is
  set at Cloudflare.
- **RTE-10** `withdrawn` Left out on 2026-12-17: which mail reaches the vault, and what is forwarded, is
  set at Cloudflare.
- **RTE-11** `withdrawn` Left out on 2026-12-17: which mail reaches the vault, and what is forwarded, is
  set at Cloudflare.
- **RTE-12** `p5` Mail the owner sends to themself is one message, in Sent and, once it arrives, in the
  Inbox or that address's box. There it is dealt with like any arriving mail, but does not notify.

## SET: settings

- **SET-01** `p3` Settings in the app covers this device, other devices, assistants, boxes, blocked
  senders, swipes, expiry, the sending name and address, the time to undo a send, Send and mark done, notifications and Gmail's switches.
- **SET-02** `p5` Setup, recovery, connecting a Gmail account, the import and the purge are in `mvault`.
  The app shows their state and names the command.
- **SET-03** `p3` A setting is the same on every device, unless it says it is for this one.
- **SET-04** `p3` A setting that could not be saved goes back and says so. Settings saved together are
  saved all or none.
- **SET-05** `p3` Whatever destroys something or contacts someone either asks first, naming what will
  happen, or can be undone before it takes effect. Only the button that names it does it.

## HLT: health

- **HLT-01** `p5` Settings opens with what needs the owner, worst first, in words, each leading to its
  fix. When nothing does, it says all is well and when that was last checked.
- **HLT-02** `p5` It says when mail is not being stored, when none has come for 12 hours, and when Gmail
  needs reconnecting.
- **HLT-03** `p5` Every background failure is recorded with its reason and shown until it is settled. One
  failing task does not stop the others.
- **HLT-04** `p5` It shows how much mail is held, came this week by each path, was a duplicate and will
  expire.
- **HLT-05** `p3` Each device shows its recent syncs: when, why, how much and how each ended. They
  contain nothing about any message.
- **HLT-06** `p2` Nothing the vault does in the background makes a device wait or turns it away, or delays
  mail arriving, however much mail it holds.

## NTF: notifications

- **NTF-01** `p3` New Inbox mail sends each of the owner's devices one notification, saying only "New
  mail"; Apple may delay or drop some. Tapping it opens that message after any unlock.
- **NTF-02** `p5` Boxed, junk, imported, sent and duplicate mail does not notify. A message that a second
  delivery brings into the Inbox notifies once.
- **NTF-03** `p3` Notifications are asked for only after the owner turns them on. A signed-out or revoked
  device gets none.
- **NTF-04** `p3` On an iPhone or iPad, mail that was notified is often there already when the app opens,
  and otherwise comes within seconds. While the screen or the app is locked, mail may be fetched but stays
  sealed.
- **NTF-05** `p5` A problem with the vault notifies once, then daily until it is fixed, and opens its fix.

## OFF: without a connection

- **OFF-01** `p3` Offline, the app shows its recent mail and what was opened before, and says that older
  mail needs a connection.
- **OFF-02** `p3` Actions made offline show at once, wait, and go in order. Each applies once.
- **OFF-03** `p3` Closing the app, locking, restarting or losing the connection at any moment loses
  nothing that was shown as done.
- **OFF-04** `p3` "Done all" and other counted actions need a connection and say so.

## WORK: what a Mac does in the background

- **WORK-01** `p3` On a Mac, MailVault offers once to start at login, and then starts without opening a
  window. Closing the window leaves it working; Quit stops it until it is opened or the Mac starts again.
- **WORK-02** `p3` An icon in the Mac's menu bar shows whether MailVault is up to date, working, locked
  or needs the owner. Its menu opens the window, locks, and quits. It never shows a sender, a subject or
  a word of mail.
- **WORK-03** `withdrawn` Left out on 2026-12-17. No work is shared between devices; search is kept up
  by whichever device is open (SRCH-08).
- **WORK-04** `withdrawn` Left out on 2026-12-17. No work is shared between devices; search is kept up
  by whichever device is open (SRCH-08).
- **WORK-05** `withdrawn` Left out on 2026-12-17. No work is shared between devices; search is kept up
  by whichever device is open (SRCH-08).
- **WORK-06** `withdrawn` Left out on 2026-12-17. No work is shared between devices; search is kept up
  by whichever device is open (SRCH-08).
- **WORK-07** `withdrawn` Left out on 2026-12-17. No work is shared between devices; search is kept up
  by whichever device is open (SRCH-08).
- **WORK-08** `withdrawn` Left out on 2026-12-17. No work is shared between devices; search is kept up
  by whichever device is open (SRCH-08).

## CLI: `mvault` and assistants

- **CLI-01** `p2` Each assistant has a credential of its own, made by the owner, with only the abilities
  they picked: `read` or `ask`, `draft`, `act`. It is named in Settings and can be withdrawn there at once. What a
  withdrawn assistant held cannot open mail that arrives afterwards.
- **CLI-02** `p2` The vault itself refuses whatever a credential does not allow, whichever program asks.
- **CLI-03** `p4` With `read` an assistant can list, search and open mail, attachments, invitations and
  drafts, and see health. It cannot see blocked senders, or fetch anything from a link.
- **CLI-04** `p4` With `draft` it can create drafts, and change or delete only its own that the owner has
  not edited. Creating the same draft twice makes one.
- **CLI-05** `p5` With `act` it can also box and report junk, and take back each mark; it can take back
  only a keep that it made. Acting on many needs a count first. What it does changes the vault only, and
  nothing in Gmail until the owner confirms it in the app.
- **CLI-06** `p4` No assistant can send, answer an invitation, unsubscribe, expire, block, or change
  settings, devices or Gmail, whatever it was given. A draft it made is sent only by the owner, who
  opens it and sends it as their own.
- **CLI-07** `withdrawn` Left out on 2026-12-17: an assistant leaves a draft, and the owner sends it as
  their own (CLI-06).
- **CLI-08** `withdrawn` Left out on 2026-12-17: an assistant leaves a draft, and the owner sends it as
  their own (CLI-06).
- **CLI-09** `withdrawn` Left out on 2026-12-17: an assistant leaves a draft, and the owner sends it as
  their own (CLI-06).
- **CLI-10** `withdrawn` Left out on 2026-12-17: an assistant leaves a draft, and the owner sends it as
  their own (CLI-06).
- **CLI-11** `p2` Answers are JSON, or readable text with `--text`. Text that came from mail is always
  apart and marked untrusted, and an answer says when it is incomplete or cut.
- **CLI-12** `p2` Failures have fixed codes and say what to do. No output ever contains a key, a
  credential or the passphrase, except a generated passphrase and a new recovery kit, each shown once to
  the owner when made.
- **CLI-13** `p2` Commands that are the owner's act, and any command run without an assistant's
  credential, need Touch ID or the passphrase each time, and the vault refuses them without it. An
  assistant using `mvault` cannot pass that.
- **CLI-14** `p4` The owner can see what each assistant did, and when.
- **CLI-15** `p2` Giving an assistant `read` says first that its service will see whatever it reads, and
  that a hostile program running as the owner on that Mac could take the key that reads mail.
- **CLI-16** `p2` With `mvault` the owner, or an assistant with the ability, can list and open mail and
  mark it done, snoozed, to read or kept, and take each back. An assistant can take back only a keep that
  it made itself.
- **CLI-17** `p9` The owner can give an assistant a service token of Cloudflare Access's, so that it goes on
  when the owner's sign-in has run out. It is typed, never shown, and kept in this Mac's Keychain only once the
  vault has answered to it; alone it opens nothing. When it stops working the assistant says so and does not use the
  owner's sign-in instead; revoking the assistant on that Mac removes it there.
- **CLI-18** `p9` A program on the owner's Mac can have an assistant's abilities as tools, over MCP: listing, searching,
  opening, drafting (also as an answer) and marking, each as CLI-02 to CLI-06 allow. It never runs as the owner, and no
  tool sends, or reads or writes a file on that Mac.
- **CLI-19** `p9` An assistant made with `ask` instead of `read` holds no key to any mail, and the vault refuses it
  every list, search and message. All it can read is an answer that one of the owner's devices made for it.
- **CLI-20** `p9` Such an assistant asks with one query, or a batch of up to 20: the Inbox, a search, a message, an
  attachment or the drafts. One request is one approval, and until the owner allows it the assistant gets nothing.
- **CLI-21** `p9` A batch must say what the assistant is doing and why. `mvault`, the vault and the owner's device each
  refuse a batch that does not, and the device never shows one.
- **CLI-22** `p9` The request shows the assistant's name, its description, every query in words with the sender and
  subject of a message it names (or that the device cannot find it), and what one of Apple's models makes of them: the
  queries fit the description, do not fit it, or could not be checked. The model is shown the description and the
  queries, never mail nor that sender and subject, and its word neither allows nor denies.
- **CLI-23** `p9` A request pops up in MailVault on the device in use: one where the app is unlocked and in front, the
  Mac as well as the phone. When no device is in use, none takes it up within ten seconds, or it still waits after
  thirty, every device with notifications on is told "An assistant is asking" once, and tapping that opens it.
- **CLI-24** `p9` Allow needs Face ID, Touch ID or the device's passcode, and asks once more when the model said the
  queries do not fit; Deny is what Return and Escape choose. "Allow for 10 minutes" lets that one assistant's requests
  through on that device without asking until then, or until the app is locked or closed, and says so while it lasts.
- **CLI-25** `p9` A request that nobody allowed within two minutes is refused, and so is one that was allowed and not
  answered in two more. The device that allows runs the queries and seals the answer to that assistant alone; it is
  kept ten minutes.
- **CLI-26** `p9` Each request is listed with what the assistant did (CLI-14): when, its description and queries,
  whether it was allowed, denied or ran out, and on which device.
- **CLI-27** `p9` An assistant may ask 200 times a day. After the owner denied three of its requests within ten minutes it is refused until ten minutes after the last, and `mvault` tells it to stop asking and say so.
- **CLI-28** `p9` An allowed batch has 75 seconds on the device. A search still running then answers with what it found and says it is incomplete, and a query not yet begun says that it ran out of time.
- **CLI-29** `p9` The owner signs in to the vault from `mvault` itself, in the browser, as in the app, and the browser comes back to that Mac alone. What is kept is in its Keychain, opens no mail and renews itself; when it is over `mvault` says to sign in again, and `sign-in --off` forgets it.
- **CLI-30** `p9` The Mac app from TestFlight carries `mvault`, in the App Sandbox as the app is. There it signs in and does all that needs no file of the owner's and no other program: an attachment goes to standard output, a draft's text and Gmail's client file come from standard input, and v1's import is not in it.
- **CLI-31** `p9` An assistant that asks can also ask, in a request that says what it is doing and why, to have something done: one message marked done, to read, snoozed or kept, a mark of its own taken back, or a draft written, also as an answer. Nothing is changed until the owner allows it; then the device that allowed does it, as the owner's own, and the assistant is told what was done. It can ask to send, expire, block or report nothing (CLI-06).
- **CLI-32** `p9` A request that would do something says so where the owner allows it, and is asked each time: "Allow for 10 minutes" is not offered for it and does not let it through.

## MIG: moving from v1

- **MIG-01** `p6` Every message in v1 is in the new vault, complete, or is listed with why not. This
  includes any messages left only in the storage of the vault before v1, which is not removed until
  they are moved or the owner gives them up.
- **MIG-02** `p6` Marks, boxes, blocks, drafts and what was deleted or expired come along. Dates of
  arrival and expiry do not change. Mail that had already left v1 is recognised in Gmail, but a sender
  who delivers it again may make it appear once.
- **MIG-03** `p6` Moving the mail gives no server the old key or the text of old mail, and writes neither
  to disk. It can stop and go on.
- **MIG-04** `p6` Until the switch, and for three weeks after, every message received, fetched or sent
  is in both vaults; a copy that failed is listed and made again, and neither the switch nor going back
  starts while one is missing. Going back loses no mail, and is tried once before the switch. It loses
  marks, drafts and settings made since the switch, and says so first.
- **MIG-05** `p6` During the move no message is notified or changed in Gmail twice.
- **MIG-06** `p7` When v1 is retired the owner is told that its sealed copies of mail are still in their
  iCloud, and is given a way to remove them. They are removed only when the owner asks.

## Limits

| What | Limit |
|---|---|
| A message arriving | 25 MiB; larger ones are refused to the sender, or keep only headers if they are in Gmail |
| Fetching a large body from Gmail | 50 MiB |
| Files on a message | 10 files, 3 MiB in all; 5 MiB for the whole message |
| Text of a message | 512 KiB; subject 998 characters; 20 recipients |
| Sending | 200 messages a day, or fewer if Cloudflare or Google allows fewer; a refused message does not count |
| Text that is searchable | the first 4,096 characters, without quotes and signatures |
| Text of a message in one `mvault` answer | 100,000 characters, then more on request |
| Drafts from one assistant | 50 a day |
| A request from an assistant | 20 queries; a description of 1,000 characters; the text of 10 messages in one query; 2 minutes to allow it and 75 seconds to run it; 200 requests a day from one assistant, and a pause of 10 minutes after 3 denials in 10 minutes |
| Boxes | 50 |
| Snooze | 5 years ahead |

## Not in this version

Wanted, and planned after the switch: the sender's name on notifications, saving contacts from mail,
and better spam checks with on-device models. Such a model may add a warning, never remove one.

Possible later, not planned: conversations as one row, sending formatted mail, unread marks, removing
one date of a series, boxes for a sender, and always showing images from a sender.

## Dropped from v1

| v1 had | Why not now |
|---|---|
| The calendar's day, week and month, and events of one's own | Invitations were rarely answered and no events were made. The device has a calendar. |
| Choosing in MailVault which address is kept, forwarded or dropped | Cloudflare's own rules do it. The vault never forwarded a message. |
| Assistants asking the phone to send | No assistant was connected. A draft opened and sent by the owner does the same. |
| The web app | A served page could take the passphrase. Its duties are in the app and `mvault`. |
| Mail saved to and restored from iCloud | A new device no longer downloads the archive. |
| Assistants reaching the vault itself over MCP, and sending by them | The vault cannot open mail. On the owner's Mac `mvault` can, and gives its tools over MCP there (CLI-18). The phone sends. |
| Verdicts and notes by assistants stored with mail, and the "Needs you" list they filled | Nothing feeds the list. Health and requests say what needs the owner. |
| Third-party group inboxes | Not mail of the owner's. |
| Searching by how mail arrived (`source:`) | Of no use once Gmail is drained. |
| Unsubscribing by links found in the text | It confirms the address to spammers. |
| Sending reports to the Anti-Phishing Working Group | It gives a whole message to a third party. |
| "Mark all imported mail done" | Imports arrive done. |
| A switch letting the purge count expired mail as held | It never does. |
| A backup address for when the vault fails | The sender's server tries again or tells the sender (RTE-02), which is to be tested. An address that must not depend on the vault can be left to Cloudflare (RTE-10). |
| Seeing and changing Gmail's own forwarding | It needs the right to redirect Gmail. Connecting reminds the owner to look there. |
