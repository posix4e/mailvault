import LeanNative.Journey
import LeanNative.Journey.English

/-! # The walking spec's words

A walking spec is end-to-end journeys that pass on the system there is, before the one that replaces it exists, and
then run unchanged against that one. So a journey here may know only what a person can: the words on the screen, and
what arrives from outside. This file has no identifier of the app's, and `scripts/check-walking` refuses one.
What differs between the systems (how one is started, how mail is handed to it) is a `System`. -/

namespace Day
open LeanNative.Journey LeanNative.Journey.English

/-- How the phone is, when the app is opened on it. -/
structure Phone where
  /-- Nothing of the app's is on it. -/
  new : Bool := false
  /-- The first download stays after its first page until a message is opened, so that a person can be seen reading meanwhile. -/
  slowDownload : Bool := false
  /-- A message waits this many seconds before it goes, so that Undo can be seen. -/
  sendWaits : Option Nat := none
  /-- The file that choosing one gives: the system's own sheet cannot be tapped by a test. -/
  chooses : Option String := none
  /-- Where the app asks for the person (Face ID, Touch ID, the passcode), the test stands for them: the system's own
  sheet cannot be typed in by a test. -/
  person : Bool := false

/-- A running system with fifteen messages in it, and nobody else's. -/
structure System where
  passphrase : String
  openOn : Phone → UI Unit
  /-- Mail (RFC 822, CRLF lines) from outside: sender, recipient, message. -/
  deliver : String → String → String → IO Unit
  /-- Whether the browser is in front of the app, and the app brought back in front of it. -/
  browserInFront : IO Bool
  leaveBrowser : UI Unit
  /-- The vault cannot be reached, and then can again, as it was. -/
  lose : UI Unit := pure ()
  regain : UI Unit := pure ()
  /-- The owner, at a Mac, with `mvault`: what it was told, and what it answered. -/
  owner : List String → IO String := fun _ => pure ""
  /-- An assistant of this name, at that Mac, asks with `mvault --as NAME ask`, and waits for the owner: what it is
  answered in the end comes from what this returns. -/
  asker : String → List String → IO (IO String) := fun _ _ => pure (pure "")
  /-- What left the vault for other people, newest first, as they get it. -/
  outbox : IO String := pure ""
  /-- How the next message sent from the vault ends: refused, or with no answer. -/
  nextSending : String → IO Unit := fun _ => pure ()

/-! ## Looking -/

/-- A text that is these words and no others. -/
def exactly (words : String) : Find := .text ("^" ++ escapeRegex words ++ "$")
/-- A text that starts with these words. -/
def starting (words : String) : Find := .text ("^" ++ escapeRegex words)

/-- These words, and only these, stand somewhere on the screen. -/
def reads (words : String) (within : Float := 30) : UI Unit := do
  recordAction s!"read \"{words}\""
  unless ← exists? (exactly words) within do failure s!"expected a line that reads \"{words}\" within {within} s"

/-- A text that starts so is on the screen. -/
def readsFrom (words : String) (within : Float := 30) : UI Unit := do
  recordAction s!"read \"{words}\"…"
  unless ← exists? (starting words) within do failure s!"expected a line that starts \"{words}\" within {within} s"

/-- No line reads so, or none any more. -/
def gone (words : String) (within : Float := 10) : UI Unit := do
  recordAction s!"no \"{words}\""
  unless ← gone? (exactly words) within do failure s!"\"{words}\" was still on the screen after {within} s"

/-- A button with this label is there. -/
def offers (label : String) (within : Float := 20) : UI Unit := do
  recordAction s!"offered \"{label}\""
  unless ← exists? (.button label) within do failure s!"expected a button \"{label}\" within {within} s"

/-- No button with this label is there. -/
def offersNo (label : String) (within : Float := 5) : UI Unit := do
  recordAction s!"not offered \"{label}\""
  unless ← gone? (.button label) within do failure s!"the button \"{label}\" was still there after {within} s"

/-- The screen's title. -/
def titled (title : String) (within : Float := 30) : UI Unit := do
  recordAction s!"titled \"{title}\""
  unless ← exists? (.nav title) within do failure s!"expected the screen \"{title}\" within {within} s"

/-- A field has this in it. -/
def holds (field words : String) (within : Float := 20) : UI Unit := seeContains (Find.field field) words (within := within)

/-- Brought into view, however far down it is. -/
def findDown (f : Find) (words : String) : UI Unit := do
  recordAction s!"scroll to \"{words}\""
  unless ← scrollTo f do failure s!"\"{words}\" cannot be scrolled into view"

/-- A switch with this label is on, or off. -/
def switched (label : String) (on : Bool) (within : Float := 15) : UI Unit := do
  let word := if on then "on" else "off"
  recordAction s!"\"{label}\" is {word}"
  waitUntil within s!"\"{label}\" is not {word}" do
    return ((← describe (.toggle label)).getObjValAs? String "value").toOption == some (if on then "1" else "0")

/-! ## Doing -/

/-- Nothing is being fetched. -/
def settled (within : Float := 120) : UI Unit := do
  recordAction "wait until nothing is being fetched"
  unless ← gone? (.text "^(Syncing|Fetching mail)") within do failure s!"it was still fetching after {within} s"

/-- Nothing can be done before the passphrase is given. -/
def asksPassphrase (within : Float := 60) : UI Unit := do
  recordAction "asked for the \"Passphrase\""
  waitFor (.field "Passphrase") within

/-- The passphrase typed, and Unlock pressed unless Return already did. -/
def unlock (s : System) : UI Unit := do
  recordAction "enter the passphrase into \"Passphrase\", and \"Unlock\""
  waitFor (.field "Passphrase") 120
  type (.field "Passphrase") s.passphrase
  let u ← state (.button "Unlock")
  if u.present && u.enabled then tap (.button "Unlock")

/-- Left for another app and come back to, which fetches what is new. -/
def leaveAndReturn : UI Unit := do
  recordAction "leave the app and come back"
  home
  pause 2
  activate
  pause 3
  settled

/-- Opens the message with this subject. It is open when Expire now is offered, which a list offers only in a menu; the tap is made again if the list was
changing under it. -/
def openMessage (subject : String) : UI Unit := do
  recordAction s!"open \"{subject}\""
  for attempt in [0:4] do
    if ← exists? (exactly subject) (if attempt == 0 then 20 else 5) then
      unless ← scrollTo (exactly subject) do failure s!"\"{subject}\" cannot be scrolled into view"
      try tap (exactly subject) catch _ => pure ()
    if ← exists? (.button "Expire now") (if attempt == 0 then 30 else 15) then return
  failure s!"\"{subject}\" did not open"

/-- Presses long on a row, for its menu. -/
def holdRow (subject expecting : String) : UI Unit := do
  recordAction s!"press long on \"{subject}\""
  for _ in [0:4] do
    unless ← scrollTo (exactly subject) do failure s!"\"{subject}\" cannot be scrolled into view"
    press (exactly subject) 1.0
    if ← exists? (.button expecting) 5 then return
  failure s!"the menu of \"{subject}\" did not open with \"{expecting}\""

/-- An action on the open message: on its bar, or under More when the bar has no room. -/
def act (label : String) : UI Unit := do
  if !(← exists? (.button label) 2) then
    recordAction "click \"More\""
    tap (.button "More")
  click label

def back : UI Unit := click Find.back

/-- Goes to a list by its name, as Mailboxes shows it (with its count behind it). -/
def goTo (mailbox : String) : UI Unit := do
  click "Mailboxes"
  recordAction s!"click \"{mailbox}\" among the mailboxes"
  let it : Find := .text ("^" ++ escapeRegex mailbox ++ "( ·.*)?$")
  unless ← scrollTo it do failure s!"\"{mailbox}\" is not among the mailboxes"
  tap it
  titled mailbox

def searchFor (words : String) : UI Unit := do
  enter words into "Search mail"
  if (← state (.button "Search")).enabled then click "Search"

/-- A choice of a sheet that opens at half height, with the sheet pulled up by its title first: the driver takes a
title bar that low on the screen for one along the bottom, and what is under it as out of sight. -/
def chooseIn (sheet : String) (f : Find) (words : String) : UI Unit := do
  recordAction s!"choose \"{words}\""
  waitFor f
  unless (← state f).hittable do drag (exactly sheet) 0 (-300)
  tap f

/-- Back, until the Inbox is there with its Mailboxes: from however deep a page was. -/
def toInbox : UI Unit := do
  for _ in [0:5] do
    if ← exists? (.button "Mailboxes") 2 then return
    click Find.back
  unless ← exists? (.button "Mailboxes") 10 do failure "the Inbox did not come back"

/-- Scrolled to, and seen: a line over a list that was scrolled down. -/
def seeAt (words : String) : UI Unit := do
  unless ← scrollTo (exactly words) do failure s!"\"{words}\" cannot be scrolled into view"
  see words

/-- The vault gave this many messages away, and the newest has these words in it. -/
def left (s : System) (n : Nat) (words : List String) : UI Unit := do
  recordAction s!"{n} sent, the last with {words}"
  waitUntil 90 s!"the vault did not send {n} messages, the last with {words}" do
    let j := (Lean.Json.parse (← s.outbox)).toOption.getD .null
    let all := j.getArr?.toOption.getD #[]
    let last := (all.getD 0 .null).compress
    return all.size == n && words.all fun w => (last.splitOn w).length > 1

/-- Devices are removed from the vault, by the owner at a Mac: every phone and tablet, or the assistant of this name. -/
def removeDevices (s : System) (named : Option String := none) : IO Unit := do
  let said ← s.owner ["devices"]
  let mine := match named with | some n => s!"\"name\":\"{n}\"" | none => "\"kind\":\"device\""
  let ids := (said.splitOn "{").filterMap fun p => if p.contains mine then ((p.splitOn "\"id\":\"")[1]?).map fun r => (r.splitOn "\"").headD "" else none
  for id in ids do discard <| s.owner ["revoke", id]

/-- The message the owner's `mvault` finds first for these words: its name in the vault. -/
def idOf (s : System) (words : String) : UI String := do
  let found ← s.owner ["search", words, "-n", "1"]
  let id := (((found.splitOn "\"id\":\"")[1]?).map fun r => (r.splitOn "\"").headD "").getD ""
  expect (id.length == 32) s!"mvault did not find \"{words}\": {found.take 300}"
  return id

/-! ## The fifteen messages the journeys name -/

def WALK := "Invitation: Site walk-through (revised)"
def PROOFS := "Proof pages for the autumn catalogue"
def INVOICE := "Invoice 2026-0912"
def SIGNIN := "Sign-in from a new device"
def NEWSLETTER := "Issue #212: the long tail"
def DINNER := "Dinner Saturday?"

/-! ## Mail that comes from outside during the day -/

def lines (ls : List String) : String := "\r\n".intercalate ls ++ "\r\n"

def LETTER := "Autumn sale"

/-- Formatted, with a picture inside it, one on the web, and a link that says one place and goes to another. -/
def letterMail : String := "\r\n".intercalate
  [ "From: The shop <shop@shop.example>", "To: alex@mail.example", "Subject: " ++ LETTER, "Message-ID: <sale@shop.example>", "MIME-Version: 1.0",
    "Content-Type: multipart/related; boundary=x", "", "--x", "Content-Type: text/html; charset=utf-8", "",
    "<h2>Everything <i>must</i> go</h2><img src=\"cid:logo@shop\" width=80 height=80 alt=logo><p><img src=\"https://tracker.example/open.gif\" width=1 height=1></p>",
    "<p><a href=\"https://elsewhere.example/buy\">www.shop.example</a></p>", "--x", "Content-Type: image/png", "Content-ID: <logo@shop>", "Content-Transfer-Encoding: base64", "",
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC", "--x--", "" ]

/-- Mail whose sender the receiving server proved, with a calendar's invitation in it. -/
def invitation (version hour : Nat) : String := lines
  ["Authentication-Results: mx.cloudflare.net; dkim=pass header.d=studio-ruiz.example header.s=s1; spf=pass smtp.mailfrom=studio-ruiz.example; dmarc=pass header.from=studio-ruiz.example",
   "From: Ana Ruiz <ana@studio-ruiz.example>", "To: alex@mail.example", s!"Subject: Logo review, version {version}", s!"Message-ID: <logo-{version}@studio-ruiz.example>", "Date: Wed, 16 Dec 2026 12:00:00 +0000", "MIME-Version: 1.0",
   "Content-Type: multipart/mixed; boundary=\"b\"", "", "--b", "Content-Type: text/plain; charset=utf-8", "", "Let us look at the logos together.", "--b", "Content-Type: text/calendar; method=REQUEST; charset=utf-8", "",
   "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Studio//EN", "METHOD:REQUEST", "BEGIN:VEVENT", "UID:logo-review@studio-ruiz.example", s!"SEQUENCE:{version}", "DTSTAMP:20261201T100000Z",
   s!"DTSTART;TZID=Asia/Tokyo:20270114T{hour}0000", s!"DTEND;TZID=Asia/Tokyo:20270114T{hour}3000", "SUMMARY:Logo review", "LOCATION:Dock 4", "ORGANIZER;CN=Ana Ruiz:mailto:ana@studio-ruiz.example",
   "ATTENDEE;PARTSTAT=NEEDS-ACTION:mailto:alex@mail.example", "END:VEVENT", "END:VCALENDAR", "--b--"]

end Day
