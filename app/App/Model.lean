import LeanNative.Native
import App.Meeting
import Vault.Search
import Vault.Bulk
import App.Command

/-! # The app: what it knows, and what each tap and each answer does

`step` is the whole of it: a message and the model in, the next model and the commands out. It is pure. The commands are
run in `App.Perform`, and what they find out comes back as a `Host` message. -/

namespace MV
open Lean LeanNative

/-- A message opened: what its screen shows besides its row. -/
structure Letter where
  id : String
  text : String
  html : String
  date : String
  /-- An automatic reply, or a delivery report (LST-08); "" for a person's message. -/
  auto : String
  /-- Everyone it names in To and Cc. -/
  named : List String := []
  /-- Images the HTML would fetch from the web. -/
  remote : Nat
  /-- Web and mail addresses in the text. -/
  links : List String
  /-- There is more of it than is shown. -/
  cut : Bool := false
  /-- The shell has its HTML (`document.put`). -/
  ready : Bool := false
  /-- What the junk check makes of it, the way off its list, and its invitation. -/
  looks : Option Vault.Junk.Result := none
  label : String := ""
  offer : Option Vault.Unsubscribe.Offer := none
  meeting : Option Meeting := none
  deriving Inhabited

/-- What stands between the app and the vault. -/
inductive Net where
  | ok | offline
  /-- Cloudflare Access wants the owner to sign in again (KEY-16). -/
  | signIn
  deriving BEq, Repr, Inhabited

inductive Phase where
  | starting
  /-- Nothing can be read: a new device, or one that was locked. -/
  | locked
  | opened
  deriving BEq, Repr, Inhabited

/-- A question on the screen. -/
inductive Question where
  | none | sweep (count toread : Nat) | signOut | expire (ids : List String) | link (url : String) (sure : Bool := true) | revoke (id name : String)
  | late (id : String) (til : Nat)
  | toJunk (phishing ids : List String) | block (sender : String) | box (address : String) (on : Bool) | leaveList (goesTo : String) | leaveAll
  /-- A draft to throw away; one nobody knows of, and sending that one again. -/
  | discard (id : String) | unsure (id : String) | again (id : String)
  /-- On a Mac, once: whether the login starts MailVault (WORK-01). -/
  | startAtLogin
  /-- Expire this many, from whom (BULK-05); restore all of Recently expired. -/
  | bulk (n : Nat) (target : String) | restoreAll (n : Nat)
  /-- Unsubscribed from these senders: what to do with their mail already here, as "After unsubscribing" says (UNS-08).
  `choose`: asked each time, Mark done or Expire; otherwise Expire, asked first. -/
  | afterLeave (target : String) (senders : List String) (choose : Bool)
  /-- Return what a rule caught to the Inbox, or remove the rule, leaving its mail where it is (RULE-03). -/
  | returnRule (mark sender : String) | removeRule (mark sender : String)
  deriving BEq, Repr, Inhabited

structure Peer where
  id : String
  kind : String
  name : String
  seen : Option Nat
  abilities : List String
  /-- An assistant: the device it was set up on, and goes with (KEY-18). -/
  on : Option String := none
  deriving BEq, Repr, Inhabited

structure Prefs where
  expiryDays : Nat := 90
  swipeLeft : String := "snooze"
  swipeRight : String := "done"
  /-- Marking done takes a message out of Gmail's inbox as well (GML-08). -/
  gmailArchive : Bool := false
  /-- What is fetched from Gmail leaves Gmail's inbox as soon as it is here (GML-14). -/
  gmailArrive : Bool := false
  /-- Inbox mail is looked at for spam and phishing, on this device and each other (JUNK-01). -/
  junkCheck : Bool := true
  /-- What a judge is sure is spam goes to Junk by itself (JUNK-01). -/
  junkAuto : Bool := true
  /-- The address a new message is sent from, when nothing says another. -/
  sender : String := ""
  /-- What unsubscribing also does with the sender's mail already here: "done", "expire" (asked first) or "ask" (UNS-08). -/
  afterLeave : String := "done"
  /-- With Archive in Gmail on, what the owner expires goes to Gmail's Trash, and Undo or Restore takes it out (GML-16). -/
  gmailTrash : Bool := false
  /-- How many seconds a sent message can be taken back (SEND-10). -/
  undoSeconds : Nat := 8
  /-- What a reply or a forward answers is marked done once it was sent (SEND-19). -/
  sendDone : Bool := false
  deriving BEq, Repr, Inhabited, FromJson

/-- A connected Gmail account, as the vault says it is. -/
structure Gmail where
  address : String
  /-- Google takes the connection no more, until it is made again (GML-09). -/
  lapsed : Bool
  fetched : Option Nat
  /-- Messages it could not fetch for five days, and ones that may be mail that had left the vault. -/
  listed : Nat
  doubts : Nat
  deriving BEq, Repr, Inhabited

/-- Something that needs the owner, as the vault says it: a code, whom or what it is about, since when, and how many. -/
structure Need where
  what : String
  which : String := ""
  since : Option Nat := none
  n : Nat := 0
  deriving BEq, Repr, Inhabited

structure Health where
  needs : List Need := []
  /-- When the vault last looked after itself, and when this was asked. -/
  checked : Option Nat := none
  asked : Nat := 0
  held : Nat := 0
  expiring : Nat := 0
  /-- What came this week: "direct", "gmail", "import", "again". -/
  week : List (String × Nat) := []
  deriving BEq, Repr, Inhabited

/-- One fetch of mail, for Settings (HLT-05): when, why, how much, how it ended. Nothing of any message. -/
structure SyncNote where
  at' : Nat
  why : String
  got : Nat
  ended : String
  deriving BEq, Repr, Inhabited

/-- A search, and how far it has come. -/
structure Look where
  typed : String := ""
  /-- What was asked for, and which asking it was; an answer to another is not listened to. -/
  asked : String := ""
  token : Nat := 0
  running : Bool := false
  ids : Array String := #[]
  looked : Nat := 0
  total : Nat := 0
  oldest : Option Nat := none
  whole : Bool := false
  want : Nat := 50
  /-- Begun from Junk, it looks in Junk (SRCH-01). -/
  junk : Bool := false
  /-- How many of the rows found are drawn: 100 more at a time. -/
  window : Nat := 100
  /-- What the bar under the results says: how many Done and Expire would change, and how many lists the senders are
  (BULK-08). Worked out when what was found or what is held changed (`barVer`), never for a drawing. -/
  bar : Option (Nat × Nat × Nat) := none
  barVer : Nat := 0
  /-- It is this pinned split on the screen: only what is still in the Inbox is drawn (SPL-04). -/
  split : Option String := none
  deriving Inhabited

/-- A sender the owner has ruled on: blocked, or known (src/sort/senders.ts). -/
structure Ruling where
  mark : String
  /-- An address, or `@domain` for all of it. -/
  sender : String
  block : Bool
  caught : Nat
  deriving BEq, Repr, Inhabited

/-- What opening a message needs to know of the rest: whose addresses are whose. -/
structure Around where
  senders : Senders := {}
  known : List String := []
  /-- The owner has written to its sender. -/
  wrote : Bool := false
  deriving Inhabited

/-- One way off a list, and what came of it (UNS-04). -/
structure Leaving where
  id : String
  who : String
  offer : Vault.Unsubscribe.Offer
  result : String := ""
  /-- Where what the list sends after a few days goes: "junk", "done" or "expire30" (UNS-05). -/
  after : String := "junk"
  deriving Repr, Inhabited

/-- One thing an assistant did (CLI-14): when, what, to how many, and some of which. -/
structure Deed where
  at' : Nat
  act : String
  n : Nat
  ids : List String
  /-- A request (CLI-26): what it said it was doing, and each query in words. -/
  why : String := ""
  queries : List String := []
  abouts : List String := []
  deriving BEq, Repr, Inhabited

/-- What an assistant asks to be allowed (CLI-20): who it is, what it says it is doing and why, each query in words, and
what a model made of the two. Nothing here is mail. -/
structure Asking where
  id : String
  who : String
  name : String
  why : String
  queries : List String
  /-- Beside each query that names a message: whose it is and its subject, as this device opened it, or that it cannot
  find it; "" for the others. Mail's words: the owner reads them, and no model is shown them (CLI-22). -/
  abouts : List String := []
  /-- It would do something, and not only read: it is asked each time, whatever was allowed for ten minutes (CLI-32). -/
  changes : Bool := false
  /-- "": a model is being asked. `fits`, `differs`, `unsure`; `none`: it could not be checked (CLI-22). -/
  verdict : String := ""
  reason : String := ""
  /-- Allow was chosen though the description does not fit: it is asked once more (CLI-24). -/
  sure : Bool := false
  /-- Allowed here, and being answered. -/
  going : Bool := false
  deriving BEq, Repr, Inhabited

/-- A list the owner gets mail from, as the vault counts it (UNS-07). -/
structure ListInfo where
  mark : String
  sender : String
  came : Nat
  /-- How many in a row were never opened. -/
  unopened : Nat
  last : Nat
  lastMsg : String
  muted : Bool := false
  left : Option Nat := none
  accepted : Option Bool := none
  /-- What came of its one-tap request: "accepted", "refused" or "silent"; none: none was sent (UNS-09). -/
  result : Option String := none
  /-- Where what it sends after it was left goes: "junk", "done" or "expire30" (UNS-05). -/
  goesTo : Option String := none
  deriving Repr, BEq, Inhabited

/-- A rule for a sender's, or a whole domain's, future mail (RULE-01): it arrives done, or done and expiring in 30 days. -/
structure Rule where
  mark : String
  /-- An address, or `@domain` for all of it. -/
  sender : String
  /-- "done" or "expire30". -/
  goesTo : String
  whole : Bool := false
  made : Nat := 0
  /-- How many messages it caught that are still in the vault. -/
  caught : Nat := 0
  deriving Repr, BEq, Inhabited

/-- A search pinned beside the Inbox (SPL-01): what was typed, opened from what the vault keeps sealed. -/
structure Split where
  id : String
  line : String
  deriving Repr, BEq, Inhabited

/-- What a split looks for: its words, in the Inbox. -/
def Split.query (s : Split) : String :=
  if (Vault.parse 0 s.line).any (·.term == .inn "inbox") then s.line else "in:inbox " ++ s.line

/-- A built-in split's rows, kept from one step to the next as the list they come from is (`keepReady`). -/
structure CutRows where
  cut : Cut
  ver : Nat
  at' : Nat
  edge : Edge
  rulings : List Ruling
  rows : Array (Row × Marks)
  deriving Inhabited

/-- What a rule's kind does, in words. -/
def Rule.does (r : Rule) : String := if r.goesTo == "expire30" then "marked done and expires in 30 days" else "marked done"

/-- How many in a row unopened before leaving a list is suggested (UNS-07). -/
def UNOPENED : Nat := 6

/-- The lists never opened that are not left or kept, the most unopened first (UNS-07). -/
def suggestions (ls : List ListInfo) : List ListInfo :=
  ((ls.filter fun l => l.unopened ≥ UNOPENED && !l.muted && l.left.isNone).toArray.qsort (fun a b => a.unopened > b.unopened)).toList

/-- "Everything from…" (BULK-01): what is looked for, how far the search came, what it found, and what each button would
change. -/
structure Finding where
  targets : List Vault.Bulk.Target
  /-- How the sheet names it: an address, a domain, "3 lists". -/
  label : String
  /-- Which asking it is: an answer to another is not listened to. -/
  token : Nat
  /-- Each list's newest message, for its way off (UNS-04); none: the newest found of each sender. -/
  newest : List (String × String) := []
  /-- "The whole shop.example": never a shared provider or the owner's own domain (BULK-01). -/
  wider : Option Vault.Bulk.Target := none
  looked : Nat := 0
  total : Nat := 0
  found : Nat := 0
  running : Bool := true
  whole : Bool := false
  /-- It stopped at 25,000: an action takes only what is shown. -/
  capped : Bool := false
  /-- What was found, the newest first, each with its row as the vault has it. -/
  hits : List (Vault.Bulk.Hit × Vault.Bulk.Marks) := []
  ticked : Vault.Bulk.Include := {}
  /-- Senders the owner unticked. -/
  off : List String := []
  /-- What Done and Expire would change, worked out when what was found or ticked changed, never for a drawing. -/
  marking : Vault.Bulk.Selection := { ids := [] }
  expiring : Vault.Bulk.Selection := { ids := [] }
  /-- What "Block and move N to Junk" would move (BULK-13). -/
  blocking : Vault.Bulk.Selection := { ids := [] }
  /-- It was opened to block its sender: that button stands with the first ones. -/
  toBlock : Bool := false
  /-- The newest three subjects, and the way off each sender's newest message, once those were looked at. -/
  subjects : List String := []
  offers : List Leaving := []
  /-- Newest messages with no way off because they look off or like phishing: never written to (BULK-07). -/
  wrong : Nat := 0
  looksIn : Bool := false
  /-- Every sender found, ticked or not, with how many: the sheet's checkboxes. -/
  everyone : List (String × Nat) := []
  /-- It is a search's results (BULK-08): nothing wider is offered. -/
  results : Bool := false
  /-- The ways off that the Unsubscribe buttons take: those of senders still ticked, and of contacts in a domain only when
  they are ticked in (BULK-02). Worked out with `marking`. -/
  leaving : List Leaving := []
  /-- How many senders have a checkbox drawn: 100 more at a time. -/
  window : Nat := 50
  /-- Senders whose newest message was not looked at for its way off: more than are looked at once. -/
  unlooked : Nat := 0
  /-- "And from now on": "" for nothing, "done" or "expire30", a rule made with the action (RULE-01). -/
  fromNow : String := ""
  deriving Inhabited

/-- One sender of Inbox mail, as the vault has the Inbox (BULK-09). -/
structure Group where
  address : String
  name : String
  /-- Its messages in the Inbox, the newest first. -/
  ids : Array String
  newest : Nat
  deriving Repr, BEq, Inhabited

/-- Why the whole Inbox is asked of the vault: for an action begun on what is held, to add the rest of those senders'
mail to it (UNS-03); or to group it by sender (BULK-09), as the grouping with this token, so that an earlier one's answer
is not listened to. -/
inductive Paging where
  | leave (bulk : String) (senders : List String)
  | group (token : Nat)
  deriving Repr, BEq, Inhabited

inductive Page where
  | none | settings | devices | syncs | did | blocked | caught | boxes | leave | lists
  /-- The Inbox by sender (BULK-09). -/
  | bySender
  /-- Rules for future mail, and what one caught (RULE-03). -/
  | rules | ruled
  deriving BEq, Repr, Inhabited

/-- A line of the editor. -/
inductive Part where
  | to | cc | bcc | subject | text | name
  deriving BEq, Repr, Inhabited

structure Model where
  phase : Phase := .starting
  /-- "phone", "pad" or "mac" -/
  idiom : String := "phone"
  origin : String := ""
  /-- The vault's address can be typed only on a device that has none. -/
  fixedOrigin : Bool := false
  passphrase : String := ""
  /-- This device's id at the vault, and its name in the list of devices. -/
  me : String := ""
  name : String := ""
  /-- What the app is busy with, in words; a second tap waits. -/
  busy : String := ""
  error : String := ""
  /-- The clock, in milliseconds, as of the last tick; and how far the device's is ahead of UTC. -/
  now : Nat := 0
  zone : Int := 0
  /-- Goes up at every lock, sign-out and unlock: an answer to a question asked before is not listened to. -/
  gen : Nat := 0
  /-- Makes the operations' ids: random letters of this launch, and a count. -/
  nonce : String := "0000000000000000"
  next : Nat := 0
  held : Held := {}
  /-- The vault's own numbers. -/
  counts : List (String × Nat) := []
  prefs : Prefs := {}
  lst : Lst := .inbox
  /-- The part of the Inbox on the screen: a split that is built in (SPL-05). -/
  cut : Option Cut := none
  cutRows : Option CutRows := none
  /-- The pinned splits, the first pinned first; and how many each found when it last looked through everything, and when
  that was (SPL-01). -/
  splits : List Split := []
  splitCounts : List (String × Nat × Nat) := []
  /-- Lists that were paged further than the device holds everything: where each ends now; `none` inside: it has ended. -/
  edges : List (Lst × Edge) := []
  window : Nat := 100
  mailboxes : Bool := false
  open' : Option String := none
  letter : Option Letter := none
  asText : Bool := false
  remote : Bool := false
  /-- An attachment saved for sharing: which, its name and its file. -/
  saved : Option (Nat × String × String) := none
  /-- The last action: its operation, its words, and the marks it found (ACT-02). -/
  undoable : Option (String × String × List (String × Marks)) := none
  /-- Choosing when these come back, and the times offered. -/
  snoozing : List String := []
  times : List (String × Nat) := []
  days : Nat := 1
  hour : Nat := 8
  keeping : List String := []
  /-- What is to be kept is then snoozed until here: it would have expired before (LIFE-07). -/
  thenSnooze : Option Nat := none
  ask : Question := .none
  net : Net := .ok
  /-- How often the vault was tried since it last answered: the next try waits 5 seconds, then twice as long, to a minute. -/
  tries : Nat := 0
  syncing : Bool := false
  /-- The first mail is here and the rest of the recent mail still arrives. -/
  fetching : Bool := false
  paging : Bool := false
  /-- The operation the vault is being asked for. -/
  sending : Option String := none
  page : Page := .none
  devices : List Peer := []
  syncs : List SyncNote := []
  /-- The assistant being looked at, and what it did; `none`: the vault has not said yet. -/
  whose : String := ""
  deeds : Option (List Deed) := none
  /-- `none`: the vault has not said yet. -/
  gmail : Option (List Gmail) := none
  health : Option Health := none
  /-- On a Mac: what the menu bar's icon says now, and whether the login starts MailVault. -/
  bar : String := ""
  /-- The list on the screen, and whom mail came from and to, kept between one step and the next (`keepReady`). -/
  listed : Option InOrder := none
  circle : Option Circle := none
  login : Option Bool := none
  /-- "Tell me about new mail" is on, on this device; and iOS was told since not to show it. -/
  notices : Bool := false
  unshown : Bool := false
  /-- The message whose notice was tapped, until it is on the screen (NTF-01). -/
  wanted : Option String := none
  /-- An assistant's request on the screen, waiting for Allow or Deny (CLI-22). -/
  request : Option Asking := none
  /-- "Allow for 10 minutes": the assistant, by name too, and until when. Kept here alone, and gone when this locks (CLI-24). -/
  trusted : Option (String × String × Nat) := none
  /-- Notices that woke the app, which iOS wants answered when their mail is here; and one came while mail was being
  fetched, which may have been asked for before that mail came. -/
  owed : List Nat := []
  late : Bool := false
  /-- What the owner writes: every draft, also those on their way out. -/
  papers : List Paper := []
  /-- The list of drafts is on the screen; and the draft in the editor, with how it began if it began there: one that nobody
  wrote in is nothing (SEND-15). -/
  atDrafts : Bool := false
  editing : Option (String × Option Vault.Draft) := none
  /-- The copies for others and the sender are shown; another address is being typed; which line was typed in last. -/
  lines : Bool := false
  other : Bool := false
  part : Part := .to
  /-- People it may be to, worked out when the editor opens. -/
  known : List Vault.Mailbox := []
  senders : Senders := {}
  /-- What the app asks the vault about drafts, one thing at a time: a paper's id, or "" for the list of them. -/
  posting : Option String := none
  /-- The vault's list of drafts may have changed. -/
  stale : Bool := false
  /-- Thrown away here, and not yet at the vault. -/
  dropped : List (String × Nat) := []
  look : Option Look := none
  /-- What this device judged in this run and the vault has not sent back yet: "spam", "phishing", or "" for nothing. What
  the vault keeps for every device is the row's `verdict` (JUNK-01). -/
  labels : Std.HashMap String String := {}
  checking : Bool := false
  /-- Some of the mail held here is not opened yet (LST-21): nothing is judged by who has been written to until it is. -/
  opening : Bool := false
  lists : List ListInfo := []
  /-- The Mac told the vault, this run, whom the Sent mail it holds was written to (JUNK-10). -/
  knownSent : Bool := false
  rulings : List Ruling := []
  boxes : List String := []
  /-- What the opened block has caught. -/
  caught : List String := []
  /-- The check's words, and what can be done about the sender, are shown. -/
  checked : Bool := false
  /-- All of a message's many recipients are shown. -/
  everyone : Bool := false
  more : Bool := false
  /-- Lists to leave, and how many messages were left out of that for looking wrong. -/
  leaving' : List Leaving := []
  leftOut : Nat := 0
  /-- An action on many messages, asked about before it goes (BULK-05): whom it is about, what, which, what is spared. -/
  asking : Option (String × Act × List String × List String) := none
  /-- Lists to leave once that action is sure (BULK-07). -/
  askingLeave : List Leaving := []
  /-- "Everything from…" on the screen (BULK-01). -/
  finding : Option Finding := none
  /-- The Inbox grouped by sender, the most first, as the vault had it when asked (BULK-09); and whether that was only the
  newest 25,000 of it. -/
  grouped : Option (Array Group) := none
  groupedPart : Bool := false
  /-- `grouped` is only what was counted so far: the Inbox is still being paged, or that stopped. Acting on a group's
  mail waits for the whole count (BULK-09). -/
  groupedSoFar : Bool := false
  /-- The Inbox grouping listened to, so that an earlier one's answer is not. -/
  inboxToken : Nat := 0
  /-- That grouping is still paging the Inbox: apart from `busy`, which other actions take meanwhile (BULK-09). -/
  inboxGrouping : Bool := false
  /-- How many of the Inbox's messages it counted so far. -/
  inboxCounted : Nat := 0
  /-- What each action since that grouping began took off the Inbox, by the action's id, the latest first: the grouping
  may have read it before the action, so it is taken off each list it sends too, as that action's (BULK-09). -/
  inboxActed : List (String × Std.HashSet String) := []
  /-- By sender groups all mail, not only the Inbox, for as long as the app runs (BULK-12). -/
  bySenderAll : Bool := false
  /-- All mail grouped by sender, the most first (BULK-12); whether it stopped at the newest 25,000; and the grouping
  listened to, so that an earlier one's answer, or one for the other choice, is not. -/
  allSenders : Option (Array Vault.Bulk.Sender) := none
  allSendersPart : Bool := false
  /-- `allSenders` is only what was counted so far: grouping all mail is under way, or it stopped (BULK-12). Apart from
  `allSendersPart`, which says the whole count stopped at 25,000. -/
  allSendersSoFar : Bool := false
  allToken : Nat := 0
  /-- How far grouping all mail has come, while it does; not the app's `busy` line, since it can take a while and
  nothing else waits for it (BULK-12). -/
  allGrouping : String := ""
  /-- What each action begun since By sender's lists were grouped took off them, by the action's id, so that its Undo
  puts it back: each Inbox group as it was with the ids taken from it, and each sender's counts taken (BULK-09,
  BULK-12). A list grouped again forgets what was taken off the one before. -/
  settled : List (String × List (Group × List String) × List Vault.Bulk.Sender) := []
  /-- Operations handed to the vault at least once since this device opened, and those that waited on disk before: an
  Undo may drop only one that never went, since the vault may have done one whose answer was lost (BULK-04). -/
  tried : Std.HashSet String := {}
  /-- Actions on many messages whose senders' Inbox at the vault is being looked for (UNS-03). -/
  seekingInbox : List String := []
  /-- The vault's list of lists stopped at 500: there are more (UNS-09). -/
  listsMore : Bool := false
  /-- Where a list's mail goes after it was left, for the next Unsubscribe: "junk", "done" or "expire30" (UNS-05). -/
  writeAgain : String := "junk"
  /-- Rules for future mail, newest first; `none`: the vault has not said yet (RULE-03). -/
  rules : Option (List Rule) := none
  /-- What the rule on the screen caught: its mark, the messages so far, newest first, and where the next page begins. -/
  ruled : Option (String × Array String × Option String) := none
  /-- Messages chosen together: by ⌘-click, ⇧-click, x, "Choose all shown", "Select all from here", or Select on a phone
  (QCK-03). One action on them is one Undo. -/
  picked : Std.HashSet String := {}
  /-- The row a ⇧-click counts from, and "Select all from here" when no message is open: the last one chosen. -/
  anchor : Option String := none
  /-- A phone's Select: a tap on a row chooses it instead of opening it. -/
  selecting : Bool := false
  /-- Single-letter keys, for this device only: e, #, u, j, k and the others (QCK-01). On at first. -/
  letters : Bool := true
  /-- ⌘K's bar, while it is up (QCK-04). -/
  command : Option Command := none
  deriving Inhabited

/-- What a device's judge made of one message, to tell the vault (JUNK-01). `move`: confident spam, to Junk. -/
structure Judgment where
  id : String
  level : String
  label : String
  reasons : List String
  move : Bool
  /-- Moved, and its list offers one proven tap: it is left too (UNS-06). -/
  leave : Option Leaving := none
  deriving Inhabited

inductive Host where
  | signedIn
  | booted (idiom origin name me : String) (fixed : Bool) (nonce : String) (held : Option Held) (counts : List (String × Nat)) (prefs : Prefs) (now : Nat) (zone : Int)
  | tick (now : Nat) (zone : Int)
  | again (gen tries : Nat)
  | front (now : Nat)
  | back
  /-- No longer in front, and not yet in the background: another app's window, the app switcher, a call. -/
  | aside
  /-- The requests that wait, as the vault says now; the first is the oldest (CLI-23). -/
  | asks (gen now : Nat) (waiting : List Asking)
  | verdict (id verdict reason : String)
  /-- A request was answered here, or could not be: `why` says so. -/
  | allowed (gen : Nat) (id : String) (ten : Bool) (why : String)
  /-- The notice "An assistant is asking" was tapped. -/
  | askTapped
  /-- Every five seconds while this device is in front. -/
  | pulse
  | unlocked (gen : Nat) (me : String) (held : Held)
  /-- Rows opened after the start, some at a time, and whether these are the last (LST-21). -/
  | opened (rows : List Row) (whole : Bool)
  | failed (gen : Nat) (what code advice : String)
  /-- Mail from the vault: rows or ids that are gone, how far the log is followed now, where the device's own mail ends
  (`some none`: it has everything), and whether more is on its way. -/
  | mail (gen : Nat) (rows : List (Except String Row)) (lines : List Json) (seq : Option Nat) (floor : Option Edge) (more : Bool)
  /-- So far behind the vault that the device begins again from the newest mail: what it holds goes, and what waits stays. -/
  | anew (gen : Nat)
  | facts (gen : Nat) (counts : List (String × Nat)) (prefs : Prefs)
  | synced (gen : Nat) (note : SyncNote)
  | paged (gen : Nat) (l : Lst) (rows : List (Except String Row)) (lines : List Json) (edge : Edge)
  | acked (gen : Nat) (op : String) (changed : List String) (skipped : Nat) (why : String)
  /-- The vault refused an operation: it did none of it. -/
  | refused (gen : Nat) (op code advice : String)
  /-- Every message of a list, as the vault has it, for `why` ("restore"). -/
  | everyId (gen : Nat) (why : String) (ids : List String)
  | swept (gen : Nat) (op : String) (changed : List String)
  | sweepable (gen : Nat) (count toread : Nat)
  | letter (gen : Nat) (l : Letter)
  | ready (id : String)
  | saved (i : Nat) (name path : String)
  | times (ts : List (String × Nat))
  | devices (ds : List Peer) | did (ds : List Deed)
  | prefs (p : Prefs)
  | gmail (accounts : List Gmail) | health (gen : Nat) (h : Health)
  /-- The notice of a problem was tapped (NTF-05). -/
  | problem
  | said (text : String)
  | revoked
  | closed
  /-- The menu bar's menu: an item was chosen. -/
  | menu (id : String)
  | login (on : Option Bool)
  /-- This Mac's login does not start MailVault, and the owner was never asked whether it should. -/
  | offerLogin
  | notices (on shown : Bool)
  /-- A notice came (with the number iOS wants back), iOS waits no longer for one, or one was tapped. -/
  | noticed (tag : Option Nat) | overdue (tag : Nat) | tapped (id : String)
  /-- What is on this device of drafts; what can send; the vault's list of drafts, or that it changed. -/
  | desk (papers : List Paper) (dropped : List (String × Nat)) (senders : Senders)
  | senders (gen : Nat) (s : Senders) | drafts (gen : Nat) (ds : List Theirs) | stale (gen : Nat)
  /-- Nothing was typed for a second since this many changes; the seconds it can be taken back passed. -/
  | settled (id : String) (edits : Nat) | due (sending : String)
  | posted (gen : Nat) (id : String) (edits version : Nat) | dropped (gen : Nat) (id : String)
  | sent (gen : Nat) (id sending state code : String)
  | meeting (gen : Nat) (id : String) (m : Meeting) | labels (gen : Nat) (js : List Judgment)
  | sortedBefore (rulings : List Ruling) (boxes : List String)
  /-- The pinned splits, and how many each had found: as this device kept them; and as the vault has them now (SPL-01). -/
  | splitsBefore (ss : List Split) (counts : List (String × Nat × Nat)) | splits (gen : Nat) (ss : List Split)
  /-- Something at the vault changed many messages: they are asked for. -/
  | nudge (gen : Nat)
  | sorted (gen : Nat) (rulings : List Ruling) (boxes : List String) | caught (gen : Nat) (rows : List Row)
  /-- The lists the owner gets mail from (UNS-07); and whether there were more than the 500 said (UNS-09). -/
  | lists (gen : Nat) (ls : List ListInfo) (more : Bool)
  /-- The rules for future mail (RULE-03). `counted` false: asked without what each caught, as a sync asks (RULE-04). -/
  | rules (gen : Nat) (rs : List Rule) (counted : Bool := true)
  /-- A page of what a rule caught, newest first: `after` the page it follows; and where the next begins (RULE-03). -/
  | ruled (gen : Nat) (mark : String) (after : Option String) (rows : List Row) (next : Option String)
  /-- What a rule caught went back to the Inbox: by which operations, and which messages (RULE-03). -/
  | returned (gen : Nat) (sender : String) (ops : List String) (changed : List String)
  /-- A list's page, from its newest message, for one whose request was refused (UNS-09). -/
  | listPage (url : Option String)
  /-- Ways off these lists, found by opening their newest message: left at once (UNS-02). -/
  | leaveNow (gen : Nat) (ls : List Leaving)
  | offers (gen : Nat) (ls : List Leaving) (left : Nat) | leftList (id result : String)
  | found (gen token : Nat) (rows : List Row) (looked total : Nat) (oldest : Option Nat) (whole ended : Bool)
  /-- "Everything from…": how far it has looked; then everything it found, with each row, once it looked through all of it or
  found 25,000 (BULK-01). -/
  | finding (gen token looked total found : Nat)
  | foundAll (gen token : Nat) (hits : List (Vault.Bulk.Hit × Vault.Bulk.Marks)) (looked total : Nat) (capped : Bool)
  /-- The newest subjects found, the ways off the senders' newest messages, and how many looked wrong (BULK-07). -/
  | looks (gen token : Nat) (subjects : List String) (offers : List Leaving) (wrong : Nat)
  /-- The Inbox at the vault, for `p`: each message's id, sender's address and name, and when it came; and whether it
  stopped at 25,000. -/
  | inbox (gen : Nat) (p : Paging) (rows : List (String × String × String × Nat)) (part : Bool)
  /-- The Inbox grouping with this token, while it pages: its senders so far, the most first, grouped where it pages, and
  how many messages it counted; after its first page, then at most about once a second (BULK-09). -/
  | inboxSoFar (gen token : Nat) (groups : Array Group) (counted : Nat)
  /-- All mail by sender: how many cards it has looked through of all, and how many messages it counted; the senders
  counted so far, the most first, at most about once a second; then each sender with its counts, and whether it
  stopped at 25,000 (BULK-12). -/
  | groupingAll (gen token looked total counted : Nat)
  | allSendersSoFar (gen token : Nat) (senders : List Vault.Bulk.Sender)
  | allSenders (gen token : Nat) (senders : List Vault.Bulk.Sender) (part : Bool)
  | enclosed (id : String) (files : List Vault.Enclosure) (left : String)
  /-- Whether single-letter keys are off on this device, as it was told last (QCK-01). -/
  | letters (on : Bool)
  /-- A Debug build's own test, where nobody is there to tap. -/
  | test (what arg : String)
  deriving Inhabited

inductive Msg where
  | host (h : Host)
  | origin (s : String) | passphrase (s : String) | unlock
  | signIn | refresh | openMailboxes | closeMailboxes | goTo (l : Lst) | older
  | select (id : String) | close
  /-- The message below the open one in the list, or above it (LST-18). -/
  | move (next : Bool)
  | act (a : Act) (ids : List String) | undo
  | snooze (ids : List String) | closeSnooze | snoozeAt (til : Nat) | days (n : Nat) | hour (n : Nat)
  | keep (ids : List String) | keepToSnooze | closeKeep | keepFor (days : Option Nat)
  | sweepAsk | sweep | dismiss | expireAsk (ids : List String)
  | asText | images | link (url : String) | openLink | copyLink | save (i : Nat) | original
  | settings | page (p : Page) | did (id name : String) | lock | signOutAsk | signOut
  | atLogin (on : Bool) | tellMe (on : Bool)
  | checkAsk | showEveryone | moreAbout | report (phishing : Bool) (ids : List String) | labelled | toJunk | notJunk (ids : List String)
  | blockAsk (sender : String) | block | unrule (mark sender : String) | know (sender : String) | seeCaught (mark : String)
  | boxAsk (address : String) (on : Bool) | box | junkCheck (on : Bool) | junkAuto (on : Bool)
  | leaveAsk | leave | leaveMany (ids : List String) | leaveAllAsk | leaveAll
  /-- From a suggestion or the Lists page: leave this list, keep it, or leave every list never opened (UNS-07). -/
  | leaveListOf (mark : String) | keepListOf (mark : String) | leaveUnopened | listsPage
  | meet (a : Vault.Invite.Answer) | addToCalendar | openOther (id : String)
  | find | findText (s : String) | findNow | findMore | findEnd
  | drafts | write | answer (all : Bool) | pass | edit (id : String) | type (p : Part) (s : String) | choose (who : Vault.Mailbox)
  | lines | from' (address : String) | otherFrom | makeDefault
  | attach (photos : Bool) | unfile (i : Nat) | put | send | discardAsk | discard | wasSent | againAsk | again
  | revokeAsk (id name : String) | revoke | sender (address : String) | swipe (left : Bool) (i : Nat) | expiry (i : Nat) | archive (on : Bool) | arrive (on : Bool)
  /-- A confirmed action on many messages: whom it is about, what, which, and what the vault leaves alone ("kept",
  "toread", "snoozed", "boxed"). Expire asks first (BULK-05). -/
  | bulk (target : String) (a : Act) (ids : List String) (spare : List String)
  | bulkSure | bulkUndo (id : String) | bulkDismiss (id : String)
  /-- Restore all of Recently expired, asked first. -/
  | bulkRestoreAsk | bulkRestore
  /-- "Everything from…" these, named so on the sheet; from a sender's address; from these lists, by their marks; the whole
  of the sender's site instead (BULK-01). -/
  | findAll (ts : List Vault.Bulk.Target) (label : String) | findFrom (address : String) | findLists (marks : List String) | findWider
  /-- What is ticked in; a sender ticked or not; a button of the sheet; closing it. -/
  | findInclude (inc : Vault.Bulk.Include) | findSender (address : String) (on : Bool) | findGo (a : Vault.Bulk.Action) | findClose
  /-- The Inbox by sender (BULK-09); Done all of one sender there; unsubscribe from one, which marks its mail done (UNS-03). -/
  | groupInbox | groupDone (address : String) | groupLeave (address : String)
  /-- By sender's choice: the Inbox, or all mail (BULK-12); and grouping again what is on the screen, pulled down. -/
  | bySenderMode (all : Bool) | regroup
  /-- Everything in this box, by ACT-07's count at the vault. -/
  | boxAll (address : String)
  /-- A search's results: all of them on the sheet, as "Everything from…" shows its own (BULK-08); looking through all mail
  first, up to 25,000 found; 100 more of its rows drawn. -/
  | findResults | lookAll | lookWindow
  /-- 100 more of the sheet's addresses with a checkbox. -/
  | findMoreSenders
  /-- "And from now on" on the sheet: "" for nothing, "done" or "expire30" (RULE-01). -/
  | findFromNow (goes : String)
  /-- Where what a list sends after it was left goes, for the next Unsubscribe: "junk", "done" or "expire30" (UNS-05). -/
  | writeAgain (goes : String)
  /-- Settings: what unsubscribing also does (UNS-08), by its place; Gmail's Trash for what is expired (GML-16). -/
  | afterLeave (i : Nat) | gmailTrash (on : Bool)
  /-- How long a sent message can be taken back, by its place among `undoTimes`; "Send and mark done" (SEND-10, SEND-19). -/
  | undoFor (i : Nat) | sendDone (on : Bool)
  /-- Everything from this address on the sheet, to block it and move that to Junk (BULK-13). -/
  | findBlock (address : String)
  /-- Unsubscribed, and asked what about the mail already here: expire it, or mark it done (UNS-08). -/
  | leaveThen (expire : Bool)
  /-- Rules for future mail: the page; what one caught, and more of it; Return, Remove, each asked first; made from a
  message's sender (RULE-03, RULE-04). -/
  | rulesPage | showRuled (mark : String) | moreRuled | returnRuleAsk (mark sender : String) | removeRuleAsk (mark sender : String)
  | ruleSure
  /-- The page of a list whose request was refused (UNS-09). -/
  | listPageOf (mark : String)
  /-- Choosing several (QCK-03): one row more or less (⌘-click, x); the rows from the last chosen to this one (⇧-click);
  every row shown (⌘A); the current row and every row below it (⇧⌘A); none (Esc); a phone's Select. -/
  | pick (id : String) | pickTo (id : String) | pickAll | pickFromHere | letGo | selectMode
  /-- That row and every row below it, from its menu. -/
  | pickFrom (id : String)
  /-- The chosen rows' bar: Done, or Not done in Done and Restore in Recently expired; Expire (asked first); Unsubscribe
  from their lists; Everything from their senders. -/
  | pickedDone | pickedUndone | pickedRestore | pickedExpire | pickedLeave | pickedEverything
  /-- Single-letter keys on this device or not (QCK-01). -/
  | letters (on : Bool)
  /-- ⌘K's bar (QCK-04): opened; what is typed; the chosen line down or up; Return, or a line clicked; closed. -/
  | command | commandText (s : String) | commandMove (down : Bool) | commandRun | commandPick (i : Nat) | commandClose
  /-- Splits (SPL): a built-in one; a pinned one; all of the built-in one on the screen, on the preview; the search on the
  screen pinned, and one unpinned. -/
  | cutTo (c : Cut) | openSplit (id : String) | cutAll | pinSplit | unpinSplit (id : String)
  /-- Everything a query finds, on the "Everything from…" preview, from ⌘K's bar (QCK-04, BULK-08). -/
  | findQuery (line : String)
  /-- An assistant's request: allowed, also for ten minutes, or denied (CLI-24). -/
  | askAllow (ten : Bool) | askDeny | endTrust
  deriving Inhabited

inductive Cmd where
  | boot
  | signIn (origin : String)
  | persist (lines : List Json)
  | unlock (gen : Nat) (origin passphrase was name : String)
  /-- The first mail of a device that has none. -/
  | first (gen : Nat)
  /-- The mail on disk goes, for `Host.anew`: what waits and the drafts stay. -/
  | anew
  | again (gen tries seconds : Nat)
  | sync (gen : Nat) (why : String) (seq now : Nat)
  | send (gen : Nat) (op : Op)
  | more (gen : Nat) (l : Lst) (after : Edge)
  | fetch (gen : Nat) (r : Row) (a : Around)
  /-- Looks at Inbox mail for spam and phishing. -/
  | check (gen : Nat) (rows : List (Row × Around)) | rule (gen : Nat) (sender : String) (what : Option String) | setBox (gen : Nat) (address : String) (on : Bool)
  | caught (gen : Nat) (mark : String) | offers (gen : Nat) (rows : List (Row × Around)) | leaveLists (ls : List Leaving) | addEvent (m : Meeting)
  /-- What the judge made of these, for the vault to keep for every device (JUNK-01). -/
  | verdicts (gen : Nat) (js : List Judgment)
  /-- Everyone the Sent mail here was written to, for the vault to know (JUNK-10). -/
  | knowSent (gen : Nat) (addresses : List String)
  /-- Opens each list's newest message for its way off, and leaves it (UNS-02). -/
  | leaveFrom (gen : Nat) (rows : List (Row × Around))
  /-- "Keep" on a suggestion to leave a list (UNS-07). -/
  | keepList (gen : Nat) (mark : String)
  | save (gen : Nat) (id : String) (i : Nat) (name : String)
  | forget
  | times (now : Nat) (zone : Int)
  | sweepCount (gen seq : Nat) (box : Option String)
  | sweep (gen : Nat) (op : String) (seq count : Nat) (box : Option String)
  | open' (url : String) | copy (text : String)
  | lock | signOut (me : String) (online : Bool) | erase
  /-- A draft as it is now, to disk; and off it. -/
  | keep (ps : List Paper) | toss (ps : List Paper) | keepSenders (s : Senders) | keepDropped (ds : List (String × Nat))
  | settle (id : String) (edits : Nat) | leave (sending : String) (seconds : Nat)
  | search (gen token : Nat) (line : String) (zone : Int) (now want : Nat)
  | drafts (gen : Nat) | post (gen : Nat) (p : Paper) | drop (gen : Nat) (id : String) (version : Nat)
  | deliver (gen : Nat) (p : Paper) (sending : String) | say (gen : Nat) (id sending : String) (sent : Bool)
  | pick (photos : Bool) (id : String) (d : Vault.Draft) | carry (gen : Nat) (id msg : String) (d : Vault.Draft) (files : List (Nat × Note))
  | health (gen : Nat) | gmail (gen : Nat) | devices (gen : Nat) | did (gen : Nat) (id : String) | revoke (gen : Nat) (id name : String) | setPref (gen : Nat) (j : Json)
  | bar (status : String) (needs locked : Bool) (login : Option Bool) | window | atLogin (on : Bool) | quit
  /-- The question whether the login starts MailVault is on the screen: it is not asked again. -/
  | offered
  /-- Whether this device is in use: unlocked and in front (CLI-23). -/
  | presence (front : Bool)
  /-- Asks the vault which requests wait: `Host.asks`. Nothing is said when it cannot. -/
  | asks (gen : Nat)
  /-- Asks a model whether the description fits the queries: `Host.verdict` (CLI-22). -/
  | judge (a : Asking)
  /-- Allows a request, after Face ID, Touch ID or the passcode when `person`; runs it and seals the answer to its
  assistant: `Host.allowed` (CLI-24, CLI-25). -/
  | allow (gen : Nat) (a : Asking) (person ten : Bool)
  | deny (gen : Nat) (id verdict : String)
  | tellMe (gen : Nat) (on : Bool) | seeNotices | answer (tags : List Nat) (got : Bool)
  /-- Every message of a list at the vault, paged whole: `Host.everyId`. -/
  | everyId (gen : Nat) (l : Lst) (why : String)
  /-- Looks through all mail for these (`Vault.Bulk.scan`), then asks for the rows of what it found: `Host.finding`,
  `Host.foundAll`. No envelope is opened, and nothing comes to be held. No targets: the search before stops. -/
  | findAll (gen token : Nat) (ts : List Vault.Bulk.Target)
  /-- Opens these messages' envelopes for their subjects, and these for their way off: `Host.looks`. -/
  | looks (gen token : Nat) (subjects : List String) (offers : List (String × Around))
  /-- The Inbox at the vault, nothing held: `Host.inbox`. For `.leave`, those senders' Inbox mail by the cards alone; for
  `.group`, all of it a page at a time with envelopes opened, up to 25,000, and `Host.inboxSoFar` meanwhile, or
  `Host.failed` as `inbox:group:token`. -/
  | inbox (gen : Nat) (p : Paging)
  /-- All a search would find, up to 25,000, by the cards alone; then the rows of what it found (`Vault.Bulk.scanQuery`):
  `Host.finding`, `Host.foundAll`. Nothing comes to be held (BULK-08). -/
  | findQuery (gen token : Nat) (line : String) (zone : Int) (now : Nat)
  /-- All mail by sender, by the cards and what can change about each (`Vault.Bulk.scanSenders`, `Vault.Bulk.bySender`):
  `Host.groupingAll` and `Host.allSendersSoFar`, then `Host.allSenders`, or `Host.failed` as `group:token`. Nothing comes
  to be held. A grouping before it stops at its next request (BULK-12). -/
  | groupAll (gen token : Nat)
  /-- As `leaveFrom`, for messages this device may not hold: their rows are asked for first. -/
  | leaveLast (gen : Nat) (picks : List (String × Around))
  /-- The rules, all of them: `Host.rules`. -/
  | rules (gen : Nat)
  /-- Makes rules, or with `none` removes them: a sender or `@domain`, and "done" or "expire30"; then the rules again. -/
  | setRules (gen : Nat) (rs : List (String × Option String))
  /-- Pins what was typed as a split, sealed here; takes one away; then the splits again: `Host.splits` (SPL-01, SPL-03). -/
  | pinSplit (gen : Nat) (line : String) | unpinSplit (gen : Nat) (id : String)
  /-- A page of what a rule caught: `Host.ruled`. -/
  | ruled (gen : Nat) (mark : String) (after : Option String)
  /-- What a rule caught back to the Inbox, 500 to an operation, these ids for them: `Host.returned`. -/
  | returnRuled (gen : Nat) (mark sender : String) (ops : List String)
  /-- Opens a list's newest message for its page: `Host.listPage`. -/
  | listPage (gen : Nat) (id : String) (a : Around)
  /-- Single-letter keys on this device or not, kept on it for the next start (QCK-01). -/
  | letters (on : Bool)

/-- Never written out: one holds the passphrase. -/
instance : ToJson Cmd := ⟨fun _ => .null⟩

/-! ## What the screen says -/

/-- Where a list ends before the vault was asked for any of it: above everything. -/
def UNPAGED : Nat × String := (2 ^ 62, "")
/-- The same for a list in ascending order: below everything. -/
def UNBEGUN : Nat × String := (0, "")

/-- Lists that page from the vault before anything of them shows: nothing makes a device hold them whole (BULK-10). -/
def Lst.paged (l : Lst) : Bool := l == .expired || l == .expiring

def Model.edge (m : Model) (l : Lst) : Edge :=
  -- with no connection there is nothing more to page to: what is held is shown, and the list says so (OFF-01)
  if m.net != .ok then none else
  match m.edges.lookup l with
  | some e => e
  -- Recently expired and Expiring are not held whole: nothing of them shows until the vault's first page says where
  -- each begins (BULK-10)
  | none => if l == .expired then some UNPAGED else if l == .expiring then some UNBEGUN else if l.ascending || (match l with | .box _ => true | _ => false) then none else m.held.floor

/-- The list itself, before a split takes its part of it. -/
def Model.list (m : Model) : Array (Row × Marks) :=
  match m.listed with
  | some s => if s.ver == m.held.ver && s.holds m.lst (m.edge m.lst) m.now then s.rows else m.held.shown m.lst (m.edge m.lst) m.now
  | none => m.held.shown m.lst (m.edge m.lst) m.now

/-- The built-in split on the screen: a part of the Inbox, and of no other list. -/
def Model.cutNow (m : Model) : Option Cut := if m.lst == .inbox then m.cut else none

def Model.cutting (m : Model) (c : Cut) : Array (Row × Marks) :=
  let contacts : Std.HashSet String := m.rulings.foldl (fun s r => if r.block then s else s.insert (Vault.fold r.sender)) {}
  m.list.filter fun (r, _) => c.takes contacts r

/-- What the list on the screen shows: all of it, or the split's part (SPL-05). -/
def Model.shown (m : Model) : Array (Row × Marks) :=
  match m.cutNow with
  | none => m.list
  | some c => match m.cutRows, m.listed with
    | some k, some s => if k.cut == c && k.ver == m.held.ver && k.ver == s.ver && k.at' == s.at' && k.edge == s.edge && s.holds m.lst (m.edge m.lst) m.now then k.rows else m.cutting c
    | _, _ => m.cutting c

/-- The vault's number with what waits counted in, or, before the vault has said one, what is here. -/
def Model.count (m : Model) (l : Lst) : Nat :=
  match m.counts.lookup l.key with
  | some n => ((n : Int) + m.held.drift m.now l).toNat
  | none => if l == m.lst && (m.edge l).isNone then m.list.size else (m.held.shown l none m.now).size

def plural (n : Nat) (one many : String) : String := if n == 1 then s!"1 {one}" else s!"{n} {many}"

def Model.subject (m : Model) (id : String) : String :=
  match (m.held.rows[id]?).bind (·.env) with
  | some e => if e.subject.isEmpty then "(no subject)" else e.subject
  | none => "message"

def Act.word : Act → String
  | .done => "Done" | .undone => "Back in the Inbox" | .snooze _ => "Snoozed" | .unsnooze => "Not snoozed" | .toread => "To read" | .untoread => "Not to read"
  | .junk .. | .judged => "Moved to Junk" | .notjunk => "Not junk"
  | .keep _ => "Kept" | .unkeep => "No longer kept" | .expire => "Expired" | .restore => "Restored"

/-- Whether the message leaves the list it was acted on in, so that on a phone its screen closes. -/
def Act.leaves : Act → Bool
  | .done | .snooze _ | .expire | .restore | .junk .. | .judged => true
  | _ => false

/-! ## Steps -/

abbrev Step := Model × List Cmd

def usual (m : Model) : Nat := m.now + m.prefs.expiryDays * DAY

/-- A fetch of mail, unless one runs. -/
def sync (why : String) (m : Model) : Step :=
  if m.phase != .opened || m.syncing || m.fetching then (m, []) else
  ({ m with syncing := true }, [.sync m.gen why m.held.seq m.now])

/-- How long a sent message waits: 5 to 30 seconds whatever was said, since what cannot be taken back is never sent at once
(SET-05, SEND-10). -/
def Model.undoSeconds (m : Model) : Nat := min 30 (max 5 m.prefs.undoSeconds)

def newOp (m : Model) (what : What) : Model × Op :=
  ({ m with next := m.next + 1 }, { id := s!"{m.nonce}-{m.next}", what, made := m.now, usual := usual m })

/-- An operation into what waits, leaving the last Undo as it was. -/
def queue (m : Model) (what : What) (spare : List String := []) : Model × Op :=
  let (m, o) := newOp m what
  let o := { o with spare }
  ({ m with held := m.held.setOps (m.held.ops ++ [o]) o.what.ids }, o)

/-! ## Actions on many messages (BULK) -/

/-- A number as it is read: 2,214. -/
def num (n : Nat) : String :=
  String.ofList ((toString n).toList.reverse.zipIdx.foldl (init := []) fun acc (c, i) => if i > 0 && i % 3 == 0 then c :: ',' :: acc else c :: acc)

/-- How many of its messages went into parts so far. -/
def Bulk.gone (b : Bulk) : Nat := b.ends.getLast?.getD 0
/-- The next part: the 500 after those that went. -/
def Bulk.next (b : Bulk) : List String := (b.ids.extract b.gone (b.gone + Vault.Bulk.PART)).toList
/-- How many parts it takes: those that went, and those still to go. -/
def Bulk.count (b : Bulk) : Nat := b.sent + (b.ids.size - b.gone + Vault.Bulk.PART - 1) / Vault.Bulk.PART
/-- How many messages are in the parts the vault answered. -/
def Bulk.did (b : Bulk) : Nat := if b.answered == 0 then 0 else b.ends.getD (b.answered - 1) b.ids.size
/-- Parts are still to go: none was refused, and it was not taken back. -/
def Bulk.going (b : Bulk) : Bool := !b.undone && b.stopped.isNone && b.answered < b.count
def Bulk.inFlight (b : Bulk) (h : Held) : Bool := b.ops.any fun o => h.ops.any (·.id == o)
/-- Its Undo is on the screen for 7 days, or until it is dismissed or used (BULK-04). -/
def Bulk.shown (b : Bulk) (now : Nat) : Bool := !b.undone && !b.dismissed && now < b.made + WEEK && b.ids.size > 0

/-- The operations one part goes as. An Expire goes as Done and then Expire, so that Gmail archives it too, and never
takes kept mail (BULK-03, BULK-11). -/
def Bulk.partActs (b : Bulk) (part : List String) : List (Act × List String) :=
  match b.act with
  | .expire => let s := if b.spare.contains "kept" then b.spare else "kept" :: b.spare; [(.done, s), (.expire, s)]
  | .done => [(.done, b.spare)]
  | .junk ph spam => let these := Std.HashSet.ofList part; [(.junk (ph.filter these.contains) spam, b.spare)]
  | a => [(a, [])]

def Act.bulkWord : Act → String
  | .done => "marked done" | .expire => "expired" | .restore => "restored" | .keep _ => "kept" | .junk .. | .judged => "moved to Junk"
  | .undone => "returned to the Inbox"
  | a => a.word.toLower

def Act.bulkDoing : Act → String
  | .done => "Marking done" | .expire => "Expiring" | .restore => "Restoring" | .keep _ => "Keeping" | .junk .. | .judged => "Moving to Junk"
  | a => a.word

/-- What its bar says: how far it has come, what it did, or why it stopped. -/
def Bulk.words (b : Bulk) : String :=
  let whom := if b.target.isEmpty then "" else s!" from {b.target}"
  match b.stopped with
  | some w => w
  | none => if b.going then s!"{b.act.bulkDoing} {num b.ids.size}{whom}: {num b.did} so far" else s!"{num b.ids.size} {b.act.bulkWord}{whom}"

/-- The action on many messages whose Undo is shown: the newest that may still be taken back. -/
def Model.bulkBar (m : Model) : Option Bulk := m.held.bulks.reverse.find? (·.shown m.now)

def bulkOf (h : Held) (op : String) : Option Bulk := h.bulks.find? (·.ops.contains op)

/-- The next part of each action on many messages goes into what waits once the vault answered the last. Whatever was
done meanwhile went in before it, and so goes first (BULK-06). An action that ended over 7 days ago is forgotten. -/
def feed (m : Model) : Model × List Json := Id.run do
  if m.phase != .opened || m.held.bulks.isEmpty then return (m, [])
  let mut m := m
  if m.held.bulks.any fun b => !b.going && m.now ≥ b.made + WEEK then
    m := { m with held := { m.held with bulks := m.held.bulks.filter fun b => b.going || m.now < b.made + WEEK } }
  let mut lines : List Json := []
  for b in m.held.bulks do
    if !b.going || (b.sent > b.answered && b.inFlight m.held) then continue
    let b := { b with answered := b.sent }
    match b.next with
    | [] => m := { m with held := m.held.setBulk b }
    | part =>
      let mut os : List Op := []
      for (a, spare) in b.partActs part do
        let (m', o) := queue m (.act a part) spare
        m := m'
        os := os ++ [o]
      let b := { b with sent := b.sent + 1, ends := b.ends ++ [b.gone + part.length], ops := b.ops ++ os.map (·.id) }
      m := { m with held := m.held.setBulk b }
      lines := lines ++ os.map (·.line) ++ [b.atLine]
  return (m, lines)

/-- The next waiting operation goes to the vault: one at a time, in order (OFF-02). -/
def pump (s : Step) : Step :=
  let (m, cs) := s
  let (m, lines) := feed m
  let cs := if lines.isEmpty then cs else cs ++ [.persist lines]
  match m.sending, m.held.ops, m.phase, m.net with
  | none, o :: _, .opened, .ok => ({ m with sending := some o.id, tried := m.tried.insert o.id }, cs ++ [.send m.gen o])
  | _, _, _, _ => (m, cs)

/-- A confirmed action on many messages: written down, and sent in parts of 500 (BULK-04, BULK-06). `always`: written down
with no messages yet, for more to be added (`extendBulk`). -/
def startBulk (m : Model) (target : String) (a : Act) (ids : List String) (spare : List String := []) (always := false) (owed : List String := []) : Step :=
  let (ids, _) := ids.foldl (init := ((#[] : Array String), ({} : Std.HashSet String))) fun (out, seen) id =>
    if seen.contains id then (out, seen) else (out.push id, seen.insert id)
  if ids.isEmpty && !always then (m, []) else
  let b : Bulk := { id := s!"{m.nonce}-{m.next}", target, act := a, spare, ids, made := m.now, owed }
  pump ({ m with next := m.next + 1, error := "", held := m.held.setBulk b }, [.persist [b.line]])

/-- The id the next action on many messages will have. -/
def Model.nextBulk (m : Model) : String := s!"{m.nonce}-{m.next}"

/-- More messages for an action that began: added to it, and to its one Undo, unless it was taken back or stopped; what
it owed is paid. One that was dismissed shows its Undo again, since what it now changes must be possible to take back
(UNS-03). -/
def extendBulk (m : Model) (id : String) (ids : List String) : Step :=
  let m := { m with seekingInbox := m.seekingInbox.filter (· != id) }
  match m.held.bulks.find? (·.id == id) with
  | none => (m, [])
  | some b =>
    let paid := { b with owed := [] }
    let new := if b.undone || b.stopped.isSome then #[] else b.more ids.toArray
    if new.isEmpty then
      if b.owed.isEmpty then (m, []) else ({ m with held := m.held.setBulk paid }, [.persist [paid.atLine]])
    else
    let b := { paid with ids := b.ids ++ new, dismissed := false }
    pump ({ m with held := m.held.setBulk b }, [.persist [paid.moreLine new, b.atLine]])

/-- What actions owe of their senders' Inbox at the vault, asked for once there is a connection: an Unsubscribe made
offline marks done all of it when the device is back (UNS-03). -/
def owedInbox (m : Model) : Step :=
  if m.net != .ok || m.phase != .opened then (m, []) else
  m.held.bulks.foldl (init := (m, [])) fun (m, cs) b =>
    if b.owed.isEmpty || b.undone || b.stopped.isSome || m.seekingInbox.contains b.id then (m, cs)
    else ({ m with seekingInbox := m.seekingInbox ++ [b.id] }, cs ++ [.inbox m.gen (.leave b.id b.owed)])

/-- One Undo for all of it: what has not left this device never goes, and what the vault did is taken back there, the
newest part first. The vault puts back only marks that are still as the action left them (BULK-04). -/
def undoBulk (m : Model) (id : String) : Step :=
  match m.held.bulks.find? (·.id == id) with
  | none => (m, [])
  | some b =>
    if !b.shown m.now then (m, []) else
    let b' := { b with undone := true }
    let m := { m with held := m.held.setBulk b', error := "" }
    let (m, cs) := b.ops.reverse.foldl (init := (m, ([] : List Cmd))) fun (m, cs) o =>
      -- one that never went is dropped; one that went may have been done even if its answer was lost, so it stays, and
      -- its undo goes after it
      if m.held.ops.any (·.id == o) && m.sending != some o && !m.tried.contains o then ({ m with held := m.held.refused o }, cs ++ [.persist [Json.mkObj [("refused", o)]]])
      else let (m, u) := queue m (.undo o ((b.was.lookup o).getD [])); (m, cs ++ [.persist [u.line]])
    pump (m, [.persist [b'.atLine]] ++ cs)

/-- The marks messages have on the screen, so that an Undo shows at once too. -/
def before (m : Model) (ids : List String) : List (String × Marks) :=
  ids.filterMap fun id => (m.held.rows[id]?).map fun r => (id, m.held.marks r)

/-- Does something to messages: on the screen at once, on disk in the same step, at the vault when it can be. -/
def perform (m : Model) (what : What) (undoable : Option String) : Step :=
  let was := before m what.ids
  let (m, o) := newOp m what
  let m := { m with held := m.held.setOps (m.held.ops ++ [o]) o.what.ids, error := "", undoable := undoable.map (o.id, ·, was) }
  pump (m, [.persist [o.line]])

def applies (m : Model) (a : Act) (ids : List String) : List String :=
  ids.filter fun id => match m.held.rows[id]? with
    | some r => let k := m.held.marks r; a.on m.now (usual m) r.onlySent k != k
    | none => false

def closeMessage (m : Model) : Step := ({ m with open' := none, letter := none, saved := none, asText := false, remote := false }, [.forget])

/-- The message below the open one in the list on the screen, or above it, and how far down it is. With none open, the
first is the one below. -/
def Model.beside (m : Model) (next : Bool) : Option (Nat × String) :=
  -- while something is written the arrows are the text's
  if m.editing.isSome then none else
  let rows := m.shown
  let i := match m.open'.bind fun id => rows.findIdx? (·.1.id == id) with
    | some i => if next then some (i + 1) else if i == 0 then none else some (i - 1)
    | none => if next then some 0 else none
  i.bind fun i => rows[i]?.map fun (r, _) => (i, r.id)

/-- The message after this one in the list on the screen, for a window that keeps the list beside it (LST-17). -/
def neighbour (m : Model) (id : String) : Option String :=
  let rows := m.shown
  match rows.findIdx? (·.1.id == id) with
  | some i => ((rows[i + 1]?) <|> (if i == 0 then none else rows[i - 1]?)).map (·.1.id)
  | none => none

/-- Whom the owner has written to, as far as this device holds their sent mail. -/
def written (m : Model) : Std.HashSet String := m.held.rows.fold (init := {}) fun acc _ r => match r.env with
  | some e => if r.sent then (e.to ++ e.cc).foldl (fun a p => a.insert p.address.toLower) acc else acc
  | none => acc

/-- Whether the owner said they know this sender, or wrote to them (JUNK-10). -/
def Model.knows (m : Model) (address : String) : Bool :=
  m.rulings.any fun x => !x.block && Vault.sameAddress x.sender address

def around (m : Model) (wrote : Std.HashSet String) (r : Row) : Around :=
  { senders := m.senders, known := m.rulings.filterMap fun x => if x.block then none else some x.sender, wrote := (r.env.map fun e => wrote.contains e.sender.address.toLower).getD false }

def openMessage (m : Model) (id : String) : Step :=
  match m.held.rows[id]? with
  | none => (m, [])
  | some r => ({ m with open' := some id, letter := none, saved := none, asText := false, remote := false, checked := false, everyone := false, more := false, error := "" },
      [.forget, .fetch m.gen { r with marks := m.held.marks r } (around m (written m) r)])

/-- What follows when the open message has left: on a phone the list returns; beside the list the next message opens.
`next` is its neighbour as it was before. -/
def moveOn (next : Option (Option String)) : Step → Step
  | (m, cs) => match next with
    | none => (m, cs)
    | some n => let (m, cs') := match n, m.idiom with
        | some id, "pad" | some id, "mac" => openMessage m id
        | _, _ => closeMessage m
      (m, cs ++ cs')

def doAct (m : Model) (a : Act) (ids : List String) (target : String := "") : Step :=
  let on := applies m a ids
  if on.isEmpty then (m, []) else
  let words := match on with
    | [id] => s!"{a.word}: {m.subject id}"
    | _ => s!"{a.word}: {on.length} messages"
  let next := match m.open' with
    | some id => if on.contains id && a.leaves then some (neighbour m id) else none
    | none => none
  -- more than the vault takes at once goes in parts, with an Undo of its own (BULK-04)
  moveOn next (if on.length > Vault.Bulk.PART then startBulk m target a on else perform m (.act a on) (some words))

def undo (m : Model) : Step :=
  match m.undoable with
  | none => (m, [])
  | some (id, _, was) =>
    let m := { m with undoable := none, error := "" }
    -- never handed to the vault: it never was. One that went may have been done with its answer lost: it is undone after it
    if m.held.ops.any (·.id == id) && m.sending != some id && !m.tried.contains id then ({ m with held := m.held.refused id }, [.persist [Json.mkObj [("refused", id)]]])
    else perform m (.undo id was) none

def clean (m : Model) : Model :=
  { phase := .locked, idiom := m.idiom, now := m.now, zone := m.zone, nonce := m.nonce, next := m.next, gen := m.gen + 1, name := m.name, origin := m.origin,
    fixedOrigin := m.fixedOrigin, me := m.me, login := m.login, bar := m.bar,
    -- a locked device is still told that there is new mail (NTF-01)
    notices := m.notices, unshown := m.unshown,
    -- a setting of this device's, kept on it
    letters := m.letters }

/-- Codes that mean "not now", and nothing about what was asked (ACT-05). -/
def waits (code : String) : Bool := ["no-connection", "unavailable", "sign-in", "wait"].contains code

def unreached (m : Model) (code : String) : Model :=
  { m with net := if code == "sign-in" || code == "refused" then .signIn else if waits code then .offline else m.net }

end MV
