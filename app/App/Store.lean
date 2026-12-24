import Std.Data.HashMap
import Vault.Client
import Vault.Fold
import App.Time

/-! # What a device holds, and what each action does to it

Pure. `Row` is a message as the vault last said it is; `Op` is something the person did that the vault has not answered
yet. What is on the screen is the rows with the waiting operations done to them (`Held.shown`), so an action shows at
once, a refusal takes it back by forgetting the operation, and nothing has to be undone by hand (ACT-02, ACT-05). -/

namespace MV
open Lean Std

structure Person where
  name : String
  address : String
  deriving FromJson, Repr, BEq, Inhabited

structure Note where
  name : String
  type : String
  bytes : Nat
  cid : Option String := none
  deriving FromJson, Repr, BEq, Inhabited

/-- What a list shows of a message: the vault's `Envelope` (src/derive/index.ts), opened. -/
structure Env where
  sender : Person
  to : List Person
  cc : List Person
  more : Nat
  subject : String
  preview : String
  attachments : List Note
  unparsed : Bool
  /-- For an answer to it (SEND-01): where that goes, and what joins it to the conversation. -/
  replyTo : List Person := []
  messageId : String := ""
  references : List String := []
  /-- Nobody wrote it: a list, a notice, an automatic reply (SEND-05, SEND-08). -/
  auto : Bool := false
  inReplyTo : String := ""
  /-- Which attachment is an invitation; and how large the whole is, when only its headers are here (LST-16). -/
  invite : Option Nat := none
  missing : Option Nat := none
  deriving Repr, BEq, Inhabited

def Env.ofJson? (j : Json) : Option Env := do
  let get {α} [FromJson α] (k : String) (d : α) : α := (j.getObjValAs? α k).toOption.getD d
  let sender ← (j.getObjValAs? Person "from").toOption
  return { sender, to := get "to" [], cc := get "cc" [], more := get "more" 0, subject := get "subject" "", preview := get "preview" "",
           attachments := get "attachments" [], unparsed := get "unparsed" false, replyTo := get "replyTo" [], messageId := get "messageId" "",
           references := get "references" [], auto := get "auto" false, inReplyTo := get "inReplyTo" ""
           invite := (j.getObjValAs? Nat "invite").toOption, missing := (j.getObjValAs? Nat "missing").toOption }

inductive State where
  | live | expired
  deriving Repr, BEq, DecidableEq, Inhabited

/-- What can change about a message. -/
structure Marks where
  state : State := .live
  done : Option Nat := none
  snooze : Option Nat := none
  toread : Option Nat := none
  junk : Option String := none
  kept : Bool := false
  expires : Option Nat := none
  left : Option Nat := none
  /-- "Not junk": it is not labelled again (JUNK-10). -/
  cleared : Bool := false
  deriving Repr, BEq, DecidableEq, Inhabited

/-- What a device's judge made of a message, as the vault keeps it for every device (JUNK-01). -/
structure Judged where
  /-- `clean`, `off`, `spam` or `phishing`. -/
  level : String
  /-- `rules`, `model` (on the device) or `pcc` (Apple's Private Cloud Compute). -/
  how : String := "rules"
  sure : Bool := false
  reasons : List String := []
  deriving Repr, BEq, Inhabited

structure Row where
  id : String
  seq : Nat
  sent : Bool
  /-- Sent by the owner and come back to them: in the Inbox as well (RTE-12). -/
  returned : Bool := false
  /-- Only in boxes (BOX-01). -/
  boxed : Bool := false
  /-- Fetched from Gmail: Google's findings about its sender are the ones to believe. -/
  gmail : Bool := false
  arrived : Nat
  size : Nat
  addresses : List String
  marks : Marks
  /-- `none`: it could not be opened, or not yet (`locked`). -/
  env : Option Env
  /-- Its envelope as it came, while no key here opens it: which epoch, and the sealed bytes in base64. -/
  locked : Option (Nat × String) := none
  /-- What a judge made of it; `none`: not judged yet. -/
  verdict : Option Judged := none
  /-- Not opened yet: at a start only what the screen shows is opened first, and the rest follows (LST-21). -/
  later : Bool := false
  deriving Inhabited

/-- Nothing to deal with: it went out, and did not come back (RTE-12). -/
def Row.onlySent (r : Row) : Bool := r.sent && !r.returned

/-- What was opened before, by its sealed text as the vault gave it: an envelope, or what a judge found (LST-21). -/
abbrev Had := Std.HashMap String Json

/-- A message's sealed parts beside what they say, opened here unless `had` has them: its envelope, and what a judge found. -/
def Row.plain (ring : Vault.Ring) (j : Json) (had : Had := {}) : List (String × Json) := Id.run do
  let some id := (j.getObjValAs? String "id").toOption | return []
  let env := do
    let epoch ← (j.getObjValAs? Nat "epoch").toOption
    let sealed ← (j.getObjValAs? String "envelope").toOption
    return (sealed, ← had[sealed]? <|> (Vault.ofBase64? sealed).bind (Vault.openEnvelope ring id epoch))
  let why := do
    let v ← (j.getObjVal? "verdict").toOption
    let sealed ← (v.getObjValAs? String "why").toOption
    let reasons := had[sealed]? <|> (((Vault.ofBase64? sealed).bind (Vault.openWhy ring id ((v.getObjValAs? Nat "epoch").toOption.getD 0))).map toJson)
    return (sealed, ← reasons)
  return env.toList ++ why.toList

/-- What the vault says of a message: a row, or that it is gone. What `had` has is not opened again, and without `openIt`
nothing else is opened: the row waits (`later`). -/
def Row.ofItem? (ring : Vault.Ring) (j : Json) (openIt : Bool := true) (had : Had := {}) : Option (Except String Row) := do
  let get (α) [FromJson α] (k : String) : Option α := (j.getObjValAs? α k).toOption
  let id ← get String "id"
  let state ← get String "state"
  if state == "gone" then return .error id
  let epoch ← get Nat "epoch"
  let sealed ← get String "envelope"
  -- `openIt` false: what the vault says of it, to decide whether to keep it, before the slow part
  let env := (had[sealed]? <|> (if openIt then (Vault.ofBase64? sealed).bind (Vault.openEnvelope ring id epoch) else none)).bind Env.ofJson?
  -- what a judge found is sealed apart: a row whose envelope was had and whose findings were not still waits
  let found := ((j.getObjVal? "verdict").toOption.bind fun v => (v.getObjValAs? String "why").toOption).all had.contains
  return .ok
    { id, seq := (get Nat "seq").getD 0, sent := get String "folder" == some "sent", returned := (get Bool "returned").getD false, boxed := (get Bool "boxed").getD false,
      gmail := (get Bool "gmail").getD false, arrived := ← get Nat "arrived", size := (get Nat "size").getD 0,
      addresses := (get (List String) "addresses").getD [], env, locked := if env.isSome then none else some (epoch, sealed), later := !openIt && (env.isNone || !found)
      marks := { state := if state == "expired" then .expired else .live, done := get Nat "done", snooze := get Nat "snooze", toread := get Nat "toread"
                 junk := get String "junk", kept := (get Bool "kept").getD false, expires := get Nat "expires", left := get Nat "left"
                 cleared := (get Bool "cleared").getD false }
      verdict := (j.getObjVal? "verdict").toOption.bind fun v => do
        let g (α) [FromJson α] (k : String) : Option α := (v.getObjValAs? α k).toOption
        let reasons := (g String "why").bind fun w =>
          (had[w]?.bind fun x => (fromJson? x : Except String (List String)).toOption) <|>
            (if openIt then (Vault.ofBase64? w).bind (Vault.openWhy ring id ((g Nat "epoch").getD 0)) else none)
        return { level := ← g String "level", how := (g String "how").getD "rules", sure := (g Bool "sure").getD false, reasons := reasons.getD [] } }

/-- What the vault said of a message, with its marks as they are held now. A tidied journal keeps this of it, so that what
the vault answered since the line was written is not lost with the answer (LST-21). -/
def Row.itemNow (item : Json) (m : Marks) : Json :=
  let n (o : Option Nat) : Json := toJson o
  let was := (item.getObjValAs? String "state").toOption.getD "live"
  let state := if m.state == .expired then "expired" else if was == "expired" then "live" else was
  [("state", Json.str state), ("done", n m.done), ("snooze", n m.snooze), ("toread", n m.toread), ("junk", toJson m.junk), ("kept", Json.bool m.kept),
   ("expires", n m.expires), ("left", n m.left), ("cleared", Json.bool m.cleared)].foldl (fun j (k, v) => j.setObjVal! k v) item

/-! ## Lists -/

inductive Lst where
  | inbox | expiring | toread | snoozed | sent | done | junk | all | expired
  /-- One of the owner's addresses, set aside (BOX-01). -/
  | box (address : String)
  deriving Repr, BEq, DecidableEq, Inhabited

def Lst.every : List Lst := [.inbox, .expiring, .toread, .snoozed, .sent, .done, .junk, .all, .expired]

/-- The vault's name for it. -/
def Lst.key : Lst → String
  | .inbox => "inbox" | .expiring => "expiring" | .toread => "toread" | .snoozed => "snoozed" | .sent => "sent" | .done => "done" | .junk => "junk"
  | .all => "all" | .expired => "expired" | .box a => s!"box&address={(a.replace "+" "%2B").replace "&" "%26"}"

def Lst.title : Lst → String
  | .inbox => "Inbox" | .expiring => "Expiring" | .toread => "To read" | .snoozed => "Snoozed" | .sent => "Sent" | .done => "Done" | .junk => "Junk"
  | .all => "All mail" | .expired => "Recently expired" | .box a => a

/-- The splits that are built in: parts of the Inbox, told by what this device holds of each message (SPL-05). -/
inductive Cut where
  /-- From the owner's contacts; written by no person; with an invitation. -/
  | people | automated | invites
  deriving Repr, BEq, DecidableEq, Inhabited

def Cut.every : List Cut := [.people, .automated, .invites]
def Cut.key : Cut → String | .people => "people" | .automated => "automated" | .invites => "invitations"
def Cut.title : Cut → String | .people => "People" | .automated => "Automated" | .invites => "Invitations"

/-- Whether a message of the Inbox is in it. `contacts`: their addresses, folded. -/
def Cut.takes (c : Cut) (contacts : Std.HashSet String) (r : Row) : Bool :=
  r.env.any fun e => match c with
    | .people => contacts.contains (Vault.fold e.sender.address)
    | .automated => e.auto
    | .invites => e.invite.isSome

def WEEK : Nat := 7 * DAY

/-- The same lists as src/sync/lists.ts has. -/
def Row.isIn (r : Row) (m : Marks) (now : Nat) : Lst → Bool
  | .expired => m.state == .expired
  | l => m.state == .live && match l with
    | .inbox => (!r.sent || r.returned) && !r.boxed && m.done.isNone && m.junk.isNone && m.snooze.all (· ≤ now)
    | .toread => m.toread.isSome
    | .done => m.done.isSome
    | .sent => r.sent
    | .junk => m.junk.isSome
    | .snoozed => m.snooze.any (· > now)
    | .expiring => m.expires.any (· ≤ now + WEEK)
    | .box a => r.boxed && r.addresses.contains a && m.done.isNone && m.junk.isNone && m.snooze.all (· ≤ now)
    | _ => true

/-- What a list is in the order of, and whether the smallest comes first. -/
def Lst.ascending : Lst → Bool
  | .snoozed | .expiring => true
  | _ => false

def Row.place (r : Row) (m : Marks) : Lst → Nat
  | .snoozed => m.snooze.getD 0
  | .expiring => m.expires.getD 0
  | .expired => m.left.getD 0
  | _ => r.arrived

/-! ## Actions -/

inductive Act where
  | done | undone | snooze (til : Nat) | unsnooze | toread | untoread | keep (til : Option Nat) | unkeep | expire | restore
  /-- To Junk as spam, or as phishing if it is among those; and "Not junk". -/
  | junk (phishing : List String) (spam : Bool) | notjunk
  /-- To Junk by a device's judge, as confident spam: never what "Not junk" kept out, or what is done (JUNK-01). -/
  | judged
  deriving Repr, BEq, DecidableEq, Inhabited

/-- What the vault will make of it (src/ops/act.ts), so the screen need not wait. `usual` is now and the usual number of
days. An action that does not apply leaves the message as it was. -/
def Act.on (a : Act) (now usual : Nat) (sent : Bool) (m : Marks) : Marks :=
  match a with
  | .restore => if m.state == .expired then { m with state := .live, left := none, expires := m.expires.map (max · usual) } else m
  | .keep til =>
    let more := match til, m.expires with
      | some t, some e => some (max t e)
      | _, _ => none
    if m.state == .live then { m with kept := true, expires := more } else m
  | a => if m.state != .live then m else match a with
    | .done => if m.done.isSome then m else { m with done := some now, toread := none, snooze := none }
    | .undone => { m with done := none }
    | .snooze t => if sent || m.junk.isSome then m else { m with snooze := some t, done := none }
    | .unsnooze => { m with snooze := none }
    | .toread => if m.toread.isSome then m else { m with toread := some now }
    | .untoread => { m with toread := none }
    | .unkeep => if m.kept then { m with kept := false, expires := m.expires.map fun _ => usual } else m
    | .expire => { m with state := .expired, left := some now }
    | .junk _ spam => if sent || m.junk.isSome then m else { m with junk := some (if spam then "spam" else "phishing"), cleared := false }
    | .notjunk => if sent then m else { m with junk := none, cleared := true }
    | .judged => if sent || m.junk.isSome || m.cleared || m.done.isSome then m else { m with junk := some "judged" }
    | _ => m

def Act.json (a : Act) (ids : List String) (made : Nat) : Json :=
  let j (name : String) (more : List (String × Json) := []) := Json.mkObj ([("act", Json.str name), ("ids", toJson ids)] ++ more)
  match a with
  | .done => j "done" | .undone => j "undone" | .unsnooze => j "unsnooze" | .toread => j "toread" | .untoread => j "untoread"
  | .junk phishing spam => j "junk" ([("as", Json.str (if spam then "spam" else "phishing"))] ++ if phishing.isEmpty then [] else [("phishing", toJson phishing)])
  | .notjunk => j "notjunk"
  | .judged => j "junk" [("as", "judged")]
  | .unkeep => j "unkeep" | .expire => j "expire" | .restore => j "restore"
  | .snooze t => j "snooze" [("until", t)]
  -- when it was made: a keep made offline in time counts, though it reaches the vault late (LIFE-03)
  | .keep t => j "keep" [("until", toJson t), ("made", made)]

/-- What the person did, as it waits for the vault. -/
inductive What where
  | act (a : Act) (ids : List String)
  /-- Takes back `of`; `marks` are those the messages had before it, for the screen. -/
  | undo (of : String) (marks : List (String × Marks))
  deriving Repr, BEq, Inhabited

structure Op where
  id : String
  what : What
  made : Nat
  usual : Nat
  /-- What a Done or Expire leaves alone, judged at the vault when it runs: "kept", "toread", "snoozed", "boxed" (BULK-03). -/
  spare : List String := []
  deriving Repr, BEq, Inhabited

def What.ids : What → List String
  | .act _ ids => ids
  | .undo _ marks => marks.map (·.1)

def Op.json (o : Op) : Json :=
  Json.mkObj [("op", Json.str o.id), ("do", match o.what with
    | .act a ids => if o.spare.isEmpty then a.json ids o.made else a.json ids o.made |>.setObjVal! "spare" (toJson o.spare)
    | .undo of _ => Json.mkObj [("act", "undo"), ("of", Json.str of)])]

/-- What the vault would leave alone of this message, as the screen guesses it until the vault answers (BULK-03). -/
def Op.spares (o : Op) (r : Row) (m : Marks) : Bool :=
  o.spare.any fun s => match s with
    | "kept" => m.kept | "toread" => m.toread.isSome | "snoozed" => m.snooze.any (· > o.made) | "boxed" => r.boxed | _ => false

/-- One waiting operation done to the marks of a message it is about. `spare` false: the vault said it changed it. -/
def Op.onIt (o : Op) (r : Row) (m : Marks) (spare : Bool := true) : Marks :=
  if spare && o.spares r m then m else
  match o.what with
  | .act (.junk ph _) _ => (Act.junk [] !(ph.contains r.id)).on o.made o.usual r.onlySent m
  | .act a _ => a.on o.made o.usual r.onlySent m
  | .undo _ before => (before.lookup r.id).getD m

/-- One action on more messages than the vault takes at once: sent in parts of 500, one part at a time, with the
operations of each named here, so that one Undo takes all of it back, after later actions and after a restart (BULK-04,
BULK-06). -/
structure Bulk where
  id : String
  /-- Whom or what it was about, in words: an address, a domain, "3 lists"; "" for none. -/
  target : String
  act : Act
  /-- What the vault leaves alone when each part runs (BULK-03). -/
  spare : List String := []
  ids : Array String
  made : Nat
  /-- How many parts went into what waits, and how many of those the vault answered. -/
  sent : Nat := 0
  answered : Nat := 0
  /-- Where each part that went ends among `ids`: more may be added later, so a part is not where 500 would put it. -/
  ends : List Nat := []
  /-- The operations of the parts that went, in order. -/
  ops : List String := []
  /-- How many messages the vault changed. -/
  changed : Nat := 0
  /-- The marks held messages had before each operation changed them, so that Undo shows at once. -/
  was : List (String × List (String × Marks)) := []
  /-- A part was refused, and the rest was not sent: what was said. -/
  stopped : Option String := none
  undone : Bool := false
  dismissed : Bool := false
  /-- Senders whose Inbox at the vault is still to be added (`extendBulk`): asked for once there is a connection (UNS-03). -/
  owed : List String := []
  deriving Repr, BEq, Inhabited

/-! ## All of it together -/

structure Held where
  rows : HashMap String Row := {}
  ops : List Op := []
  /-- How far the vault's log has been followed. -/
  seq : Nat := 0
  /-- Every message from the newest down to this one (when it came, its id) is here; `none`: every message there is. -/
  floor : Option (Nat × String) := none
  /-- Goes up with every change of a message here or of what waits; and the messages of the last changes, newest first, so
  that a list is brought up to date and not made anew (`InOrder`). -/
  ver : Nat := 0
  touched : List (Nat × String) := []
  /-- For each message, the waiting operations about it, in order: made again whenever what waits changes, so that a
  message's marks are found without going through every operation's ids (`Held.marks`). -/
  waiting : HashMap String (Array Op) := {}
  /-- Actions on many messages, sent in parts (`Bulk`). -/
  bulks : List Bulk := []
  deriving Inhabited

/-- More changes than this at once, and a list is made anew. -/
def TOUCHED : Nat := 600

/-- Cut now and then, and never to less than `Held.since` may give. -/
private def noted (v : Nat) (l : List (Nat × String)) : List (Nat × String) := if v % TOUCHED == 0 then l.take (2 * TOUCHED) else l

/-- These messages may look different from now on. -/
def Held.touch (h : Held) (ids : List String) : Held :=
  let v := h.ver + 1
  { h with ver := v, touched := (ids.take (TOUCHED + 1)).foldl (fun l id => (v, id) :: l) (noted v h.touched) }

/-- The messages changed after `v`; `none`: too many to say. -/
def Held.since (h : Held) (v : Nat) : Option (List String) :=
  let ids := (h.touched.takeWhile (·.1 > v)).map (·.2)
  if v > h.ver || ids.length > TOUCHED then none else some ids

/-- Which waiting operations are about each message, each once and in order. -/
def waitingOf (ops : List Op) : HashMap String (Array Op) :=
  ops.foldl (init := {}) fun w o => o.what.ids.foldl (init := w) fun w id =>
    let os := w.getD id #[]
    if (os.back?.map (·.id)) == some o.id then w else w.insert id (os.push o)

def Held.setOps (h : Held) (ops : List Op) (ids : List String) : Held := { h with ops, waiting := waitingOf ops }.touch ids

/-- A message's marks with everything that waits done to them. -/
def Held.marks (h : Held) (r : Row) : Marks :=
  match h.waiting[r.id]? with
  | none => r.marks
  | some os => os.foldl (fun m o => o.onIt r m) r.marks

def Held.setBulk (h : Held) (b : Bulk) : Held :=
  { h with bulks := if h.bulks.any (·.id == b.id) then h.bulks.map fun x => if x.id == b.id then b else x else h.bulks ++ [b] }

/-- Where a list ends on this device, when the vault has more of it. -/
abbrev Edge := Option (Nat × String)

private def beyond (asc : Bool) (edge : Edge) (place : Nat) (id : String) : Bool :=
  match edge with
  | none => false
  | some (p, i) => if asc then place > p || (place == p && id > i) else place < p || (place == p && id < i)

/-- Which of two comes first in a list. -/
def inOrder (l : Lst) (x y : Row × Marks) : Bool :=
  let (pa, pb) := (x.1.place x.2 l, y.1.place y.2 l)
  if pa == pb then (if l.ascending then x.1.id < y.1.id else x.1.id > y.1.id) else if l.ascending then pa < pb else pa > pb

/-- A list as the screen has it: in order, each message once, and nothing from below where the device stops holding
everything, since what is missing there would not show (LST-04). -/
def Held.shown (h : Held) (l : Lst) (edge : Edge) (now : Nat) : Array (Row × Marks) :=
  let all := h.rows.fold (init := #[]) fun acc _ r =>
    let m := h.marks r
    if r.isIn m now l && !beyond l.ascending edge (r.place m l) r.id then acc.push (r, m) else acc
  all.qsort (inOrder l)

/-- When a message next comes to a list or leaves it only because time passes. -/
def turns (l : Lst) (m : Marks) (now : Nat) : Option Nat :=
  match l with
  | .inbox | .box _ | .snoozed => m.snooze.filter (· > now)
  | .expiring => (m.expires.filter (· > now + WEEK)).map (· - WEEK)
  | _ => none

private def sooner (a : Option Nat) (b : Option Nat) : Option Nat := match a, b with | some x, some y => some (min x y) | a, none => a | none, b => b

/-- A list kept from one moment to the next. A vault of 400,000 messages: putting them in order takes a tenth of a
second, and was done five times for every letter typed. -/
structure InOrder where
  lst : Lst
  edge : Edge
  ver : Nat
  /-- It holds from `at'` until `til`, when a snooze ends or a message begins to expire. -/
  at' : Nat
  til : Option Nat
  rows : Array (Row × Marks)
  deriving Inhabited

def InOrder.make (h : Held) (lst : Lst) (edge : Edge) (now : Nat) : InOrder :=
  let til := match lst with
    | .inbox | .box _ | .snoozed | .expiring => h.rows.fold (init := none) fun t _ r => sooner t (turns lst (h.marks r) now)
    | _ => none
  { lst, edge, ver := h.ver, at' := now, til, rows := h.shown lst edge now }

def InOrder.holds (s : InOrder) (lst : Lst) (edge : Edge) (now : Nat) : Bool := s.lst == lst && s.edge == edge && s.at' ≤ now && s.til.all (now < ·)

/-- Where in a list, from `lo` on, something belongs. -/
private def placeIn (l : Lst) (rows : Array (Row × Marks)) (x : Row × Marks) (lo : Nat) : Nat := Id.run do
  let mut (a, b) := (lo, rows.size)
  while a < b do
    let mid := (a + b) / 2
    if (rows[mid]?).any (inOrder l · x) then a := mid + 1 else b := mid
  return a

/-- The same list after some messages changed: those are taken out, and put where they belong now. -/
def InOrder.mend (s : InOrder) (h : Held) (ids : List String) (now : Nat) : InOrder :=
  let gone : Std.HashSet String := Std.HashSet.ofList ids
  let rows := s.rows.filter fun (r, _) => !gone.contains r.id
  let news := gone.toArray.filterMap fun id => (h.rows[id]?).map fun r => (r, h.marks r)
  let til := news.foldl (init := s.til) fun t (_, m) => sooner t (turns s.lst m now)
  let news := (news.filter fun (r, m) => r.isIn m now s.lst && !beyond s.lst.ascending s.edge (r.place m s.lst) r.id).qsort (inOrder s.lst)
  let (out, done) := news.foldl (init := ((#[] : Array (Row × Marks)), 0)) fun (out, done) x =>
    let here := placeIn s.lst rows x done
    ((out ++ rows.extract done here).push x, here)
  { s with ver := h.ver, at' := now, til, rows := if news.isEmpty then rows else out ++ rows.extract done rows.size }

/-- The list as it is now: the one kept if nothing changed, or that mended, or a new one. -/
def InOrder.next (s : Option InOrder) (h : Held) (lst : Lst) (edge : Edge) (now : Nat) : InOrder :=
  match s with
  | none => .make h lst edge now
  | some s =>
    if !s.holds lst edge now then .make h lst edge now
    else if s.ver == h.ver then s
    else match h.since s.ver with
      | some ids => s.mend h ids now
      | none => .make h lst edge now

/-! ### Only recent mail on a device

With 400,000 messages, a phone that held them all took minutes to start and gigabytes of memory, and a Mac a
minute and a half. A device holds the newest `KEEP`, and whatever a list needs whole; the rest stays at the vault, where a
list pages to it and search finds it (LST-04, OFF-01). -/

def KEEP : Nat := 3000
/-- Above `KEEP` by this much before it is cut again: not at every sync. -/
def ROOM : Nat := 3000

/-- Held whatever its age: what the lists that are shown whole hold, not from the newest down (`Model.edge`), and To read.
The Inbox is not one of them: it pages from where the device stops, as All mail does. -/
def Row.always (r : Row) (m : Marks) : Bool :=
  -- Recently expired and Expiring page from the vault: a large Expire would otherwise stay on every device for 7 days,
  -- and what a rule sends to Expiring for 30 (BULK-10, RULE-01)
  m.state == .live && (r.boxed || m.toread.isSome || m.snooze.isSome)

/-- Lets go of what is older than the newest `KEEP`, unless a list needs it whole, an action waits on it, or it is in `keep` (a search on the screen, BULK-08). `none`:
nothing to let go yet. -/
def Held.trim (h : Held) (now : Nat) (room : Nat := ROOM) (keep : Std.HashSet String := {}) : Option Held :=
  let others := h.rows.fold (init := (#[] : Array (Nat × String))) fun acc _ r =>
    if h.waiting.contains r.id || r.always (h.marks r) || keep.contains r.id then acc else acc.push (r.arrived, r.id)
  if others.size ≤ KEEP + room then none else
  let others := others.qsort fun a b => if a.1 == b.1 then a.2 > b.2 else a.1 > b.1
  let gone : Array (Nat × String) := others.extract KEEP others.size
  let edge := others[KEEP - 1]?
  -- held from the newest down to the floor, and never further than before
  let floor := match edge, h.floor with
    | some e, some f => some (if e.1 > f.1 || (e.1 == f.1 && e.2 > f.2) then e else f)
    | e, _ => e
  let rows := gone.foldl (init := h.rows) fun rows x => rows.erase x.2
  some ({ h with rows, floor }.touch (gone.toList.map fun (x : Nat × String) => x.2))

/-- What the waiting operations change about a list's count: the vault's number is of before them (LST-03). -/
def Held.drift (h : Held) (now : Nat) (l : Lst) : Int :=
  h.waiting.fold (init := 0) fun n id _ => match h.rows[id]? with
    | some r => n + (if r.isIn (h.marks r) now l then 1 else 0) - (if r.isIn r.marks now l then 1 else 0)
    | none => n

/-- Whether a row the log brings is kept: one that is not here, is older than where the device holds everything, has
nothing waiting on it, and no list needs whole, stays at the vault, so that a large action does not grow a device that
never held its mail (BULK-10). -/
def Held.wants (h : Held) (r : Row) : Bool :=
  h.rows.contains r.id || h.waiting.contains r.id || r.always r.marks ||
  match h.floor with
  | none => true
  | some (p, i) => r.arrived > p || (r.arrived == p && r.id ≥ i)

-- written out, so that the rows are changed where they are and not copied
def Held.put (h : Held) (r : Row) : Held := { h with rows := h.rows.insert r.id r, ver := h.ver + 1, touched := (h.ver + 1, r.id) :: noted (h.ver + 1) h.touched }
/-- Rows that were opened after the start, put where the same rows wait unopened. One that changed or went meanwhile is
left as it is: what came since is newer than what was read from the journal (LST-21). -/
def Held.opened (h : Held) (rows : List Row) : Held :=
  rows.foldl (init := h) fun h r => match h.rows[r.id]? with
    | some cur => if cur.later && cur.seq == r.seq then h.put { cur with env := r.env, locked := r.locked, verdict := r.verdict, later := false } else h
    | none => h

/-- How many wait to be opened. -/
def Held.later (h : Held) : Nat := h.rows.fold (init := 0) fun n _ r => if r.later then n + 1 else n

def Held.drop (h : Held) (id : String) : Held := { h with rows := h.rows.erase id, ver := h.ver + 1, touched := (h.ver + 1, id) :: noted (h.ver + 1) h.touched }

/-- The vault did it, to these messages: the rows take it on at once, so nothing flickers until the log says the same. -/
def Held.acked (h : Held) (op : String) (changed : List String) : Held :=
  match h.ops.find? (·.id == op) with
  | none => h
  | some o =>
    let rows := changed.foldl (init := h.rows) fun rows id => match rows[id]? with
      | some r => rows.insert id { r with marks := o.onIt r r.marks (spare := false) }
      | none => rows
    let ops := h.ops.filter (·.id != op)
    { h with rows, ops, waiting := waitingOf ops }.touch (o.what.ids ++ changed)

/-- The vault refused it: it is forgotten, and the screen is as if it had never been. -/
def Held.refused (h : Held) (op : String) : Held := h.setOps (h.ops.filter (·.id != op)) ((h.ops.filter (·.id == op)).flatMap (·.what.ids))

/-! ## On disk

One file of lines, only ever added to: each is one thing that became so, whole or not there at all. What a crash cut
short is the last line, which is then no JSON and is left out (OFF-03). Messages are in it as the vault sent them,
sealed (SEAL-06). -/

def Marks.toJson (m : Marks) : Json :=
  let n (o : Option Nat) : Json := Lean.toJson o
  Json.arr #[m.state == .expired, n m.done, n m.snooze, n m.toread, Lean.toJson m.junk, m.kept, n m.expires, n m.left, m.cleared]

def Marks.ofJson? (j : Json) : Option Marks := do
  let a ← j.getArr?.toOption
  let n (i : Nat) : Option (Option Nat) := (fromJson? (a.getD i .null) : Except String (Option Nat)).toOption
  return { state := if a.getD 0 .null == .bool true then .expired else .live, done := ← n 1, snooze := ← n 2, toread := ← n 3,
           junk := (a.getD 4 .null).getStr?.toOption, kept := a.getD 5 .null == .bool true, expires := ← n 6, left := ← n 7, cleared := a.getD 8 .null == .bool true }

/-- An action from the request it makes. -/
def Act.ofJson? (j : Json) : Option (Act × List String) := do
  let ids ← (j.getObjValAs? (List String) "ids").toOption
  let til := (j.getObjValAs? Nat "until").toOption
  let a ← match (j.getObjValAs? String "act").toOption with
    | some "done" => some .done | some "undone" => some .undone | some "unsnooze" => some .unsnooze | some "toread" => some .toread
    | some "untoread" => some .untoread | some "unkeep" => some .unkeep | some "expire" => some .expire | some "restore" => some .restore
    | some "snooze" => til.map .snooze
    | some "notjunk" => some .notjunk
    | some "junk" => if (j.getObjValAs? String "as").toOption == some "judged" then some .judged else
        some (.junk ((j.getObjValAs? (List String) "phishing").toOption.getD []) ((j.getObjValAs? String "as").toOption != some "phishing"))
    | some "keep" => some (.keep til)
    | _ => none
  return (a, ids)

def Op.line (o : Op) : Json :=
  let marks := match o.what with
    | .undo _ ms => Json.arr (ms.map fun (i, m) => Json.arr #[i, m.toJson]).toArray
    | _ => .null
  Json.mkObj [("op", o.json), ("made", o.made), ("usual", o.usual), ("before", marks)]

def Op.ofLine? (j : Json) : Option Op := do
  let body ← (j.getObjVal? "op").toOption
  let id ← (body.getObjValAs? String "op").toOption
  let d ← (body.getObjVal? "do").toOption
  let made ← (j.getObjValAs? Nat "made").toOption
  let usual ← (j.getObjValAs? Nat "usual").toOption
  let what ← match (d.getObjValAs? String "act").toOption with
    | some "undo" => do
      let ms ← ((j.getObjVal? "before").toOption.bind (·.getArr?.toOption))
      let ms ← ms.toList.mapM fun p => do return (← ((p.getArr?.toOption.getD #[]).getD 0 .null).getStr?.toOption, ← Marks.ofJson? ((p.getArr?.toOption.getD #[]).getD 1 .null))
      some (What.undo (← (d.getObjValAs? String "of").toOption) ms)
    | _ => (Act.ofJson? d).map fun (a, ids) => .act a ids
  return { id, what, made, usual, spare := (d.getObjValAs? (List String) "spare").toOption.getD [] }

/-! ### Bulk actions on disk

Its messages are written once, when it begins; how far it has come, as it goes, in a short line; and the marks it found,
once for each operation. -/

def marksJson (ms : List (String × Marks)) : Json := Json.arr (ms.map fun (i, m) => Json.arr #[i, m.toJson]).toArray

def marksOf? (j : Json) : Option (List (String × Marks)) := do
  (← j.getArr?.toOption).toList.mapM fun p => do
    let a ← p.getArr?.toOption
    return (← (a.getD 0 .null).getStr?.toOption, ← Marks.ofJson? (a.getD 1 .null))

def Bulk.at (b : Bulk) : Json :=
  Json.mkObj [("id", b.id), ("sent", b.sent), ("answered", b.answered), ("ends", toJson b.ends), ("ops", toJson b.ops), ("changed", b.changed),
    ("stopped", toJson b.stopped), ("undone", b.undone), ("dismissed", b.dismissed), ("owed", toJson b.owed)]

/-- The line it begins with. -/
def Bulk.line (b : Bulk) : Json :=
  Json.mkObj [("bulk", (b.at.setObjVal! "target" b.target).setObjVal! "act" (b.act.json [] b.made) |>.setObjVal! "spare" (toJson b.spare)
    |>.setObjVal! "ids" (toJson b.ids) |>.setObjVal! "made" (toJson b.made))]

def Bulk.atLine (b : Bulk) : Json := Json.mkObj [("bulkAt", b.at)]

/-- More messages for it, found after it began (UNS-03): `from` is how many it had before, which also tells the lines apart. -/
def Bulk.moreLine (b : Bulk) (ids : Array String) : Json :=
  Json.mkObj [("bulkMore", Json.mkObj [("id", b.id), ("op", toString b.ids.size), ("ids", toJson ids)])]

/-- These added, each once. -/
def Bulk.more (b : Bulk) (ids : Array String) : Array String :=
  let have' : Std.HashSet String := b.ids.foldl (·.insert ·) {}
  (ids.foldl (init := ((#[] : Array String), have')) fun (out, seen) id => if seen.contains id then (out, seen) else (out.push id, seen.insert id)).1

def Bulk.wasLine (b : Bulk) (op : String) (ms : List (String × Marks)) : Json :=
  Json.mkObj [("bulkWas", Json.mkObj [("id", b.id), ("op", op), ("marks", marksJson ms)])]

/-- How far it has come, from a line. -/
def Bulk.from (b : Bulk) (j : Json) : Bulk :=
  let get {α} [FromJson α] (k : String) (d : α) : α := (j.getObjValAs? α k).toOption.getD d
  let sent := get "sent" b.sent
  -- a line from before parts were noted by where they end: each of 500
  let ends := get "ends" ((List.range sent).map fun i => min ((i + 1) * 500) b.ids.size)
  { b with sent, answered := get "answered" b.answered, ends, ops := get "ops" b.ops, changed := get "changed" b.changed,
           stopped := get "stopped" b.stopped, undone := get "undone" b.undone, dismissed := get "dismissed" b.dismissed, owed := get "owed" b.owed }

def Bulk.ofJson? (j : Json) : Option Bulk := do
  let (act, _) ← Act.ofJson? (← (j.getObjVal? "act").toOption)
  let b : Bulk := { id := ← (j.getObjValAs? String "id").toOption, target := (j.getObjValAs? String "target").toOption.getD "", act,
                    spare := (j.getObjValAs? (List String) "spare").toOption.getD [], ids := ← (j.getObjValAs? (Array String) "ids").toOption,
                    made := ← (j.getObjValAs? Nat "made").toOption }
  return b.from j

def floorJson : Option (Nat × String) → Json
  | none => .null
  | some (p, i) => Json.arr #[p, i]

/-- One line's effect. A line this version does not know changes nothing. -/
def Held.line (ring : Vault.Ring) (h : Held) (j : Json) (openIt : Bool := true) (had : Had := {}) : Held :=
  if let some item := (j.getObjVal? "row").toOption then
    match Row.ofItem? ring item openIt had with
    | some (.ok r) => h.put r
    | some (.error id) => h.drop id
    | none => h
  else if let some n := (j.getObjValAs? Nat "seq").toOption then { h with seq := n }
  else if let some f := (j.getObjVal? "floor").toOption then
    { h with floor := do
        let a ← f.getArr?.toOption
        return (← (a.getD 0 .null).getNat?.toOption, ← (a.getD 1 .null).getStr?.toOption) }
  else if let some a := (j.getObjVal? "acked").toOption then
    h.acked ((a.getObjValAs? String "op").toOption.getD "") ((a.getObjValAs? (List String) "changed").toOption.getD [])
  else if let some op := (j.getObjValAs? String "refused").toOption then h.refused op
  else if (j.getObjVal? "op").toOption.isSome then
    match Op.ofLine? j with
    | some o => if h.ops.any (·.id == o.id) then h else h.setOps (h.ops ++ [o]) o.what.ids
    | none => h
  else if let some b := (j.getObjVal? "bulk").toOption then
    match Bulk.ofJson? b with
    | some b => h.setBulk b
    | none => h
  else if let some a := (j.getObjVal? "bulkAt").toOption then
    let id := (a.getObjValAs? String "id").toOption.getD ""
    { h with bulks := h.bulks.map fun b => if b.id == id then b.from a else b }
  else if let some x := (j.getObjVal? "bulkMore").toOption then
    let id := (x.getObjValAs? String "id").toOption.getD ""
    let ids := (x.getObjValAs? (Array String) "ids").toOption.getD #[]
    { h with bulks := h.bulks.map fun b => if b.id == id then { b with ids := b.ids ++ b.more ids } else b }
  else if let some w := (j.getObjVal? "bulkWas").toOption then
    let id := (w.getObjValAs? String "id").toOption.getD ""
    match (w.getObjValAs? String "op").toOption, (w.getObjVal? "marks").toOption.bind marksOf? with
    | some op, some ms => { h with bulks := h.bulks.map fun b => if b.id == id && !b.was.any (·.1 == op) then { b with was := b.was ++ [(op, ms)] } else b }
    | _, _ => h
  else h

end MV
