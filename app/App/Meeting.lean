import App.Desk
import Vault.Invite
import Vault.Unsubscribe

/-! # What opening a message finds out about it: an invitation, whether it is junk, and the way off a list

Pure, from what was fetched. -/

namespace MV
open Lean Vault

/-! ## Junk -/

def headersOf (body : Json) : List Junk.Header := ((body.getObjValAs? (Array (Array String)) "headers").toOption.getD #[]).toList.filterMap fun h => do return (Links.lower (← h[0]?), ← h[1]?)

/-- What the check is told of a message: the row, its opened body, and what this device knows of the sender. -/
def junkInput (s : Senders) (known : List String) (wroteTo : Bool) (r : Row) (e : Env) (body : Json) : Junk.Input :=
  let who (p : Person) : Junk.Addr := ⟨p.name, p.address⟩
  ({ sender := who e.sender, replyTo := e.replyTo.map who, to := e.to.map who, cc := e.cc.map who, subject := e.subject, attachments := e.attachments.map (·.name)
     reached := r.addresses, whole := !e.unparsed && e.missing.isNone, via := if r.gmail then .gmail else .direct, domains := s.own, wroteTo, cleared := known, kept := r.marks.cleared
     byOwner := r.sent } : Junk.Input).withBody body

/-- Whether the server that took the mail in found that it is from whom it says. Google Calendar writes from its own
address in the organizer's name, so there Google's word is what counts. -/
def provenSender (r : Row) (e : Env) (body : Json) : Bool :=
  let f := Junk.Facts.of (headersOf body)
  let found := Junk.receiverFound (if r.gmail then .gmail else .direct) f
  Junk.provenFor found (Links.domainOf e.sender.address) ||
    (Junk.dkimFor found "google.com" && ((headersOf body).any fun (k, v) => k == "sender" && (v.splitOn "calendar-notification@google.com").length > 1))

/-! ## Invitations -/

/-- An invitation as the head of its message shows it (CAL-01, CAL-03). -/
structure Meeting where
  title : String
  /-- The time here, and as written when its zone is another. -/
  time : String
  there : String := ""
  repeats : String := ""
  place : String := ""
  organizer : String := ""
  guests : List (String × String) := []
  more : Nat := 0
  links : List String := []
  notes : List String := []
  /-- What it is among the others about the same event, and the message that took its place. -/
  standing : String := ""
  newer : Option String := none
  /-- The owner among its guests: the address invited. -/
  invited : Option String := none
  cannot : String := ""
  calendar : Invite.Calendar := default
  event : Invite.Event := default
  /-- When it is, for the calendar: `none` if the time is not known. -/
  start : Option Int := none
  finish : Option Int := none
  deriving Inhabited

/-- The clock of another zone at a moment: asked of the device beforehand, since nothing here can. -/
abbrev Clocks := List (Invite.ZoneAsk × List Int)

def momentOf (clocks : Clocks) (r : Invite.Resolved) : Option Int :=
  match r.instant with
  | .known ms _ => some ms
  | .ask q => match q.step ((clocks.lookup q).getD []) with | .done ms => some ms | .ask _ => none
  | .day d => some (d.days * Invite.DAY)
  | .floating _ | .unknown .. => none

/-- The zones still to be asked of the device, and for which moment. -/
def asksOf (clocks : Clocks) (c : Invite.Calendar) (e : Invite.Event) : List (Invite.ZoneAsk × Int) :=
  ([e.startAt c, e.endAt c].filterMap id).filterMap fun r => match r.instant with
    | .ask q => match q.step ((clocks.lookup q).getD []) with | .ask t => some (q, t) | .done _ => none
    | _ => none

private def wallText (w : Int) : String := let c := civil 0 (w.toNat); s!"{c.weekdayName} {c.date} {c.year}, {c.clock}"

/-- When, in words, here and there. `zone`: this device's clock at that moment. -/
def whenWords (clocks : Clocks) (zoneAt : Int → Int) (c : Invite.Calendar) (e : Invite.Event) : String × String × List String :=
  match e.startAt c with
  | none => ("At a time that could not be read", "", [])
  | some s =>
    let f := (e.endAt c).getD s
    match s.instant, momentOf clocks s, momentOf clocks f with
    | .day d, _, _ =>
      let last : Int := match f.instant with | .day x => x.days - 1 | _ => d.days
      let words (n : Int) : String := let x := civil 0 ((n * Invite.DAY).toNat); s!"{x.weekdayName} {x.date} {x.year}"
      (if last > d.days then s!"{words d.days} to {words last}" else s!"{words d.days}, all day", "", [s.note].filter (!·.isEmpty))
    | .floating w, _, _ => (wallText w, "The same clock time wherever you are.", [])
    | .unknown z w, _, _ => (wallText w, "", [s!"It names a time zone that is not known here ({z}), so this is the time as written."])
    | _, some a, some b =>
      let (la, lb) := (civil (zoneAt a) a.toNat, civil (zoneAt b) b.toNat)
      let here := s!"{la.weekdayName} {la.date} {la.year}, {la.clock}" ++ (if b ≤ a then "" else if la.date == lb.date && la.year == lb.year then s!"–{lb.clock}" else s!" to {lb.date} {lb.year}, {lb.clock}")
      -- the clock as its own calendar wrote it, when that is another than here
      let there := match e.start with
        | some (.wall w _) => if w == a + zoneAt a then "" else let x := civil 0 w.toNat; s!"{x.weekdayName} {x.clock} in {((e.zoneName.splitOn "/").getLastD e.zoneName).replace "_" " "}"
        | _ => ""
      (here, there, [s.note].filter (!·.isEmpty))
    | _, _, _ => ("", "", ["Its time zone could not be worked out here."])

/-- One message's invitation among all about its event. `others`: the messages, and each one's copy. -/
def meetingOf (clocks : Clocks) (zoneAt : Int → Int) (mine : List String) (c : Invite.Calendar) (self : Invite.Copy) (others : List (String × Invite.Copy)) (looked : Bool) : Meeting :=
  let e := self.event
  let all := self :: others.map (·.2)
  let (time, there, notes) := whenWords clocks zoneAt c e
  let verdict := Invite.verdict all self
  let newer := match Invite.overtakenBy all self with | some (i + 1) => (others[i]?).map (·.1) | _ => none
  let me := e.mine mine
  let invited := match me with | .guest i _ => (e.guests[i]?).map (·.who.address) | .none => none
  let person (p : Invite.Person) : String := if p.name.isEmpty then (if p.email.isEmpty then p.address else p.email) else p.name
  let cannot := if verdict == .cancelled || verdict == .overtaken || c.method == "CANCEL" || c.method == "REPLY" || c.method == "PUBLISH" then "asks nothing"
    else match Invite.reply c e .yes "you@x.example" "" 0 with | .error why => why | .ok _ => if invited.isNone then Invite.mineWords me else ""
  { title := if e.summary.isEmpty then "An event" else e.summary, time, there, repeats := e.repeats.getD "", place := e.place
    organizer := (e.organizer.map person).getD "", guests := (e.guests.toList.take 30).map fun g => (person g.who ++ (if g.kind.isEmpty then "" else s!" ({g.kind.toLower})"), Invite.answerWords g.partstat)
    more := e.moreGuests + (e.guests.size - min 30 e.guests.size), links := (e.links.toList.map (·.url)).take 3
    notes := notes ++ e.problems.toList ++ c.notes.toList ++ (if c.events.size > 1 then [s!"{c.events.size - 1} more {if c.events.size == 2 then "date is" else "dates are"} in the same invitation."] else []) ++
      (if looked then [] else ["Whether a newer version came could not be looked up just now."]) ++ (if Invite.contested all then ["Two different people say that they organize this event."] else [])
    standing := Invite.verdictWords verdict, newer, invited, cannot, calendar := c, event := e
    start := (e.startAt c).bind (momentOf clocks), finish := (e.endAt c).bind (momentOf clocks) }

/-- The main event of a calendar part: the series, or the only date that is in it. -/
def mainEvent (c : Invite.Calendar) : Option Invite.Event := (c.events.find? (·.scope == "")) <|> c.events[0]?

/-- The owner's answer, as a draft that is sent as it is (CAL-04). -/
def answerDraft (mt : Meeting) (r : Row) (e : Env) (a : Invite.Answer) (name : String) (now : Int) : Except String Draft := do
  let some me := mt.invited | throw "None of your addresses is among its guests."
  let p ← Invite.reply mt.calendar mt.event a me name now
  return { sender := ⟨name, me⟩, to := p.to, subject := p.subject, text := p.text, inReplyTo := if isMessageId e.messageId then e.messageId else "", references := if isMessageId e.messageId then [e.messageId] else []
           answers := some r.id, calendar := some p.ics }

/-- What the owner answered, as far as this device knows: on its way, refused, or in Sent. -/
def answerState (papers : List Paper) (held : Held) (r : Row) (e : Env) : String :=
  let said (subject : String) : String := if subject.startsWith "Accepted:" then "Yes" else if subject.startsWith "Declined:" then "No" else if subject.startsWith "Tentative:" then "Maybe" else ""
  match papers.find? fun p => p.draft.answers == some r.id && p.draft.calendar.isSome with
  | some p =>
    let a := said p.draft.subject
    match p.fate with
    | .draft => if p.why.isEmpty then "" else s!"Your answer, {a}, was not sent: {p.why}"
    | .leaving .. | .asked _ => s!"Your answer, {a}, is on its way."
    | .unknown _ => s!"Nobody knows whether your answer, {a}, was sent. It is in Drafts."
  | none =>
    let sent := held.rows.fold (init := none) fun (best : Option (Nat × String)) _ x => match x.env with
      | some y => if x.sent && !e.messageId.isEmpty && y.inReplyTo == e.messageId && !(said y.subject).isEmpty && best.all (·.1 < x.arrived) then some (x.arrived, said y.subject) else best
      | none => best
    match sent with | some (_, a) => s!"You answered {a}. Whether the organizer's calendar took it cannot be told." | none => ""

end MV
