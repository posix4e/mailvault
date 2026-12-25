import App.Sort

/-! # Everything from a sender: what is found, what each button would change, unsubscribing, and the Inbox by sender

What `Vault.Bulk` finds and chooses, on the screen. The search runs in `App.Perform` and says how far it came; once it has
looked through everything, or found 25,000, the rows come and the sheet's numbers are worked out once, here, and again only
when something is ticked (BULK-01, BULK-02). Unsubscribing, by any way, marks done all of the senders' Inbox mail: what is
held at once, then what the vault has that this device does not, as one action with one Undo (UNS-03). -/

namespace MV
open Lean
open Vault.Bulk (Target Action Include Who Selection)

/-- What the vault may leave alone, by name (BULK-03). -/
def SPARES : List String := ["kept", "toread", "snoozed", "boxed"]

/-- What the vault is to leave alone: what was not ticked in. Expire never takes kept mail, ticked or not (BULK-03). -/
def spareOf (inc : Include) (a : Action) : List String :=
  (if inc.kept && !a.expires then [] else ["kept"]) ++ (if inc.toread then [] else ["toread"]) ++
  (if inc.snoozed then [] else ["snoozed"]) ++ (if inc.boxed then [] else ["boxed"])

/-- The contacts: senders the owner said they know. -/
def Model.contacts (m : Model) : List String := m.rulings.filterMap fun r => if r.block then none else some r.sender

/-- Whom `select` must know: the owner's own addresses among these senders, and the contacts. -/
def Model.who (m : Model) (senders : List String) : Who := Who.of (senders.filter m.senders.mine) m.contacts

/-- The owner's addresses and domains, none of which is offered as "the whole" of anything (BULK-01). -/
def Model.ownDomains (m : Model) : List String := m.senders.domains ++ m.senders.addresses ++ m.senders.accounts.map (·.1)

/-! ## Rules for future mail (RULE-01, RULE-02) -/

/-- What a target is ruled by: an address or a list's, or `@domain` for a whole domain. Never the owner's own address, and
never a shared provider or the owner's own domain as a whole, by `Vault.Bulk.offerDomain?` (RULE-02, `never_shared_domain`). -/
def Model.ruleSender (m : Model) : Target → Option String
  | .address a | .list a => if a.isEmpty || m.senders.mine a then none else some a
  | .domain d => match Vault.Bulk.offerDomain? m.ownDomains ("a@" ++ d) with
    | some _ => some ("@" ++ d)
    | none => none

/-- The most addresses ruled one by one in place of a whole domain that has some unticked (RULE-01). -/
def RULE_EACH : Nat := 50

/-- A whole domain with an address in it unticked: a rule on the domain would take that address's mail too, so each
address ticked in it is ruled alone instead, as `select` would mark it, never a contact left out. `none`: nothing in it is
unticked, so the domain is ruled whole (RULE-01). -/
def Finding.eachIn (f : Finding) (m : Model) (d : String) : Option (List String) :=
  let inD (a : String) := Vault.Links.within (Vault.domainOf a) d
  if !f.off.any inD then none else
  let contacts := m.contacts.map Vault.fold
  some ((f.everyone.map (·.1)).filter fun a => inD a && !f.off.contains a && !m.senders.mine a && (f.ticked.contacts || !contacts.contains (Vault.fold a)))

/-- Whom "And from now on" rules: for each target, the address or `@domain`, or each address ticked in a domain with
some unticked; none for an address unticked, nor for a search's results (RULE-01). -/
def Finding.rulable (f : Finding) (m : Model) : List String :=
  if f.results then [] else
  f.targets.flatMap fun t => match t with
    | .domain d => match f.eachIn m d with
      | none => (m.ruleSender t).toList
      | some as => if as.length > RULE_EACH then [] else as.filterMap (m.ruleSender <| .address ·)
    | _ => if f.off.contains t.label then [] else (m.ruleSender t).toList

/-- What the sheet says of "And from now on" for a domain with some unticked, if any. -/
def Finding.eachWords (f : Finding) (m : Model) : String :=
  if f.results then "" else
  match f.targets.findSome? (fun t => match t with | .domain d => (f.eachIn m d).map (d, ·) | _ => none) with
  | some (d, as) =>
    if as.length > RULE_EACH then s!"With an address unticked, {d} is not ruled whole, and {num as.length} addresses are too many to rule one by one: tick them all in to rule it whole."
    else s!"With an address unticked, each address ticked is ruled, not the whole {d}: new addresses there are not."
  | none => ""

/-- The rules "And from now on" makes with a sheet's action. -/
def Finding.rules (f : Finding) (m : Model) : List (String × Option String) :=
  if f.fromNow.isEmpty then [] else (f.rulable m).map (·, some f.fromNow)

/-- The commands that make them, if any. -/
def rulesCmd (m : Model) (rs : List (String × Option String)) : List Cmd := if rs.isEmpty then [] else [.setRules m.gen rs]

/-- Where what a list sends after it was left goes, as the next Unsubscribe asks the vault (UNS-05). -/
def Model.away (m : Model) (ls : List Leaving) : List Leaving := ls.map ({ · with after := m.writeAgain })

/-- The ways off the Unsubscribe buttons take: never a sender the owner unticked, nor the owner's own, nor in a domain a
contact who is not ticked in, so that what is left is what is marked (BULK-02, BULK-07). -/
def Finding.ways (f : Finding) (m : Model) : Finding :=
  let off : Std.HashSet String := f.off.foldl (·.insert ·) {}
  let who := m.who (f.offers.map fun l => Vault.fold l.who)
  let domain := f.targets.any (·.isDomain)
  { f with leaving := f.offers.filter fun l =>
      let a := Vault.fold l.who
      !off.contains a && !who.own.contains a && (f.ticked.contacts || !domain || !who.knows a) }

/-- What Done and Expire would change of what was found and is ticked, worked out once for each change. -/
def Finding.again (f : Finding) (m : Model) : Finding :=
  let off : Std.HashSet String := f.off.foldl (·.insert ·) {}
  let hs := if off.isEmpty then f.hits else f.hits.filter fun (h, _) => !off.contains h.sender
  let senders : Std.HashSet String := f.hits.foldl (fun s (h, _) => s.insert h.sender) {}
  let who := m.who senders.toList
  -- every sender, ticked or not, as `select` counts them: not Junk, Sent or the owner's own
  let counts : Std.HashMap String Nat := f.hits.foldl (init := {}) fun c (h, k) =>
    if k.junk.isSome || k.sent || who.own.contains h.sender then c else c.insert h.sender ((c.getD h.sender 0) + 1)
  ({ f with marking := Vault.Bulk.select .done f.ticked who m.now hs, expiring := Vault.Bulk.select .expire f.ticked who m.now hs
            blocking := Vault.Bulk.select .block f.ticked who m.now hs
            everyone := (counts.toArray.qsort fun x y => x.2 > y.2 || (x.2 == y.2 && x.1 < y.1)).toList } : Finding).ways m

/-- The buttons can act: everything was looked through, or 25,000 were found (BULK-02). -/
def Finding.ready (f : Finding) : Bool := !f.running && (f.whole || f.capped)

/-- How far it has come, in words. -/
def Finding.words (f : Finding) : String :=
  if f.running then s!"Looked through {num f.looked} of {num f.total}: {num f.found} found"
  else if f.capped then s!"Found {num f.found}, the most for one action: an action takes only these"
  else s!"{num f.found} found from {plural f.marking.senders.length "address" "addresses"}"

/-- The sheet's buttons, in their order: what each would do, saying how many it changes and apart from those already so,
and whether it can be pressed (BULK-02). -/
def Finding.buttons (f : Finding) : List (Action × String × Bool) :=
  let d := f.marking
  let e := f.expiring
  let already := if d.already == 0 then "" else s!" ({num d.already} already done)"
  let way := !f.leaving.isEmpty
  -- with "And from now on" ticked, Done makes the rule even when nothing found is left to mark
  [(.done, s!"Mark {num d.change} done{already}", f.ready && (d.change > 0 || !f.fromNow.isEmpty)),
   (.unsubscribeDone, s!"Unsubscribe and mark {num d.change} done", f.ready && way),
   (.unsubscribeExpire, s!"Unsubscribe and expire {num e.change}…", f.ready && way),
   (.expire, s!"Expire {num e.change}…", f.ready && e.change > 0)]

/-- What Return does: Unsubscribe and mark done where there is a way off, otherwise Done (decision 6). -/
def Finding.first (f : Finding) : Action := if f.leaving.isEmpty then .done else .unsubscribeDone

/-- Begins looking through all mail for these. It needs the vault: the archive is there, not here. -/
def findStart (m : Model) (ts : List Target) (label : String) (newest : List (String × String) := []) (wider : Option Target := none) : Step :=
  if ts.isEmpty then (m, []) else
  if m.net != .ok then ({ m with error := "Everything from… needs a connection: it looks through all your mail at the vault." }, []) else
  let f : Finding := { targets := ts, label, token := m.next, newest, wider }
  ({ m with next := m.next + 1, finding := some f, error := "" }, [.findAll m.gen m.next ts])

/-- Everything from this address; the whole of its site is offered, unless that is a shared provider or the owner's own. -/
def findFrom (m : Model) (address : String) : Step :=
  let t := Target.ofAddress address
  findStart m [t] t.label (wider := Vault.Bulk.offerDomain? m.ownDomains address)

/-- Everything from these lists, by the address each sends from; each list's newest message gives its way off (UNS-04). -/
def findLists (m : Model) (marks : List String) : Step :=
  let ls := m.lists.filter fun l => marks.contains l.mark
  let label := match ls with | [l] => l.sender | _ => s!"{ls.length} lists"
  findStart m (ls.map fun l => Target.ofList l.sender) label (ls.filterMap fun l => if l.lastMsg.isEmpty then none else some (l.lastMsg, l.sender))

/-- What opening a message needs, for one this device may not hold. -/
def aroundOf (m : Model) (wrote : Std.HashSet String) (sender : String) : Around :=
  { senders := m.senders, known := m.contacts, wrote := wrote.contains sender.toLower }

/-- The most senders whose newest message is opened for its way off, the most mail first. Every list chosen is looked at. -/
def LOOKS : Nat := 200

/-- All of it, with each row: the numbers are worked out, and the newest messages are asked for their subjects and their
way off: every list's, or the newest of each sender (UNS-04, BULK-07). -/
def foundAll (m : Model) (token : Nat) (hits : List (Vault.Bulk.Hit × Vault.Bulk.Marks)) (looked total : Nat) (capped : Bool) : Step :=
  match m.finding with
  | some f =>
    if f.token != token then (m, []) else
    let f := ({ f with hits, looked, total, found := hits.length, whole := !capped, capped, running := false } : Finding).again m
    -- the newest of each sender, not Junk or Sent; the senders with the most mail first
    let firsts : Std.HashMap String String := hits.foldl (init := {}) fun out (h, k) =>
      if k.junk.isSome || k.sent || out.contains h.sender then out else out.insert h.sender h.id
    let picks := if !f.newest.isEmpty then f.newest else
      (f.everyone.filterMap fun (a, _) => (firsts[a]?).map (·, a)).take LOOKS
    let f := { f with unlooked := if f.newest.isEmpty then f.everyone.length - picks.length else 0 }
    let wrote := written m
    ({ m with finding := some f, net := .ok }, [.looks m.gen token ((hits.take 3).map (·.1.id)) (picks.map fun (id, s) => (id, aroundOf m wrote s))])
  | none => (m, [])

/-- Leaves these lists: the vault sends each one tap at once and remembers every way. The first page or mail opens after
the action: those go in `after` (BULK-07, UNS-02). -/
def leaveBy (m : Model) (ls : List Leaving) : Model × List Cmd × List Cmd :=
  if ls.isEmpty then (m, [], []) else
  let told : List Cmd := [.leaveLists (m.away ls)]
  match ls.findSome? (fun l => match l.offer.way with | .oneClick _ => none | w => some (l, w) : Leaving → Option (Leaving × Vault.Unsubscribe.Way)) with
  | some (_, .page url) => (m, told, [.open' url])
  | some (l, .mail to subject body) =>
    let sender := match m.held.rows[l.id]? with
      | some r => (answering m.senders m.prefs.sender m.held r).1
      | none => m.first
    -- sent, it makes no contact of the list's address (UNS-10)
    let (m, cs) := begin' m { sender := m.from' sender, to, subject, text := body, unsubscribe := some true }
    (m, told, cs)
  | _ => (m, told, [])

/-! ## What an action takes off By sender's lists (BULK-09, BULK-12)

By sender's lists are grouped once, the Inbox when the page opens and all mail when pulled down, so an action begun on
them, or on the sheet a row opens, takes what it changes off them at once: a sender marked done no longer has mail in the
Inbox there, whichever choice is shown next, and its Undo puts that back. -/

/-- The Inbox by sender's order: the most mail first, then by address. -/
def Group.before (x y : Group) : Bool := x.ids.size > y.ids.size || (x.ids.size == y.ids.size && x.address < y.address)

/-- `ids` taken off the Inbox groups: what is left, the most first, and each group that lost any, as it was, with what it
lost. -/
def takeInbox (gs : Array Group) (ids : Std.HashSet String) : Array Group × List (Group × List String) :=
  let (out, was) := gs.foldl (init := ((#[] : Array Group), ([] : List (Group × List String)))) fun (acc : Array Group × List (Group × List String)) (g : Group) =>
    let (out, was) := acc
    let taken := g.ids.filter ids.contains
    if taken.isEmpty then (out.push g, was) else
    let left := g.ids.filter (!ids.contains ·)
    (if left.isEmpty then out else out.push { g with ids := left }, (g, taken.toList) :: was)
  (out.qsort Group.before, was)

/-- An action with this id begun: `ids` leave the Inbox groups, and each sender of all mail (folded) loses what `less`
says, as (no longer counted, no longer in the Inbox), never below none; a sender with nothing counted is gone. -/
def Model.settle (m : Model) (bid : String) (ids : Std.HashSet String) (less : Std.HashMap String (Nat × Nat)) : Model :=
  if ids.isEmpty && less.isEmpty then m else
  let (grouped, was) := match m.grouped with
    | none => (none, [])
    | some gs => let (out, was) := takeInbox gs ids; (some out, was)
  let (allSenders, took) := match m.allSenders with
    | none => (none, [])
    | some gs =>
      let (out, took) := gs.foldl (init := ((#[] : Array Vault.Bulk.Sender), ([] : List Vault.Bulk.Sender))) fun (acc : Array Vault.Bulk.Sender × List Vault.Bulk.Sender) (g : Vault.Bulk.Sender) =>
        let (out, took) := acc
        match less[g.address]? with
        | none => (out.push g, took)
        | some (s, i) =>
          let s := min s g.sent
          let i := min i g.inbox
          if s == 0 && i == 0 then (out.push g, took) else
          let g' := { g with sent := g.sent - s, inbox := g.inbox - i }
          (if g'.sent == 0 then out else out.push g', { g with sent := s, inbox := i } :: took)
      (some (out.qsort Vault.Bulk.Sender.before), took)
  -- while the Inbox is counted, what this takes off is taken off each list counted after it too
  let m := { m with grouped, allSenders, inboxActed := if m.inboxGrouping && !ids.isEmpty then (bid, ids) :: m.inboxActed else m.inboxActed }
  if was.isEmpty && took.isEmpty then m else { m with settled := ((bid, was, took) :: m.settled).take 20 }

/-- That action undone: what it took off By sender's lists is put back, as far as they were not grouped again since. -/
def Model.unsettle (m : Model) (bid : String) : Model :=
  -- and lists counted after are not to take it off any more
  let m := { m with inboxActed := m.inboxActed.filter (·.1 != bid) }
  match m.settled.find? (·.1 == bid) with
  | none => m
  | some (_, was, took) =>
    let grouped := m.grouped.map fun gs =>
      (was.foldl (init := gs) fun gs (g, taken) =>
        let back (x : String) := taken.contains x
        if gs.any (·.address == g.address) then
          gs.map fun cur => if cur.address != g.address then cur else { cur with ids := g.ids.filter fun x => cur.ids.contains x || back x }
        else gs.push { g with ids := g.ids.filter back }).qsort Group.before
    let allSenders := m.allSenders.map fun gs =>
      (took.foldl (init := gs) fun gs t =>
        if gs.any (·.address == t.address) then
          gs.map fun g => if g.address != t.address then g else { g with sent := g.sent + t.sent, inbox := g.inbox + t.inbox }
        else gs.push t).qsort Vault.Bulk.Sender.before
    { m with grouped, allSenders, settled := m.settled.filter (·.1 != bid) }

/-- What an action on these of what was found takes off By sender's lists: each that was in the Inbox, and, when it
expires or goes to Junk, each that was counted. -/
def Finding.less (f : Finding) (m : Model) (expires : Bool) (ids : List String) : Std.HashSet String × Std.HashMap String (Nat × Nat) :=
  let these : Std.HashSet String := ids.foldl (·.insert ·) {}
  f.hits.foldl (init := (these, {})) fun (ids, less) (h, k) =>
    if !these.contains h.id then (ids, less) else
    let s := if expires && k.counts then 1 else 0
    let i := if k.inInbox m.now then 1 else 0
    if s == 0 && i == 0 then (ids, less) else
    let (s', i') := less.getD h.sender (0, 0)
    (ids, less.insert h.sender (s' + s, i' + i))

/-- An action that marks done all of these senders' Inbox mail: their Inbox groups go, and none of their mail is in the
Inbox of all mail. -/
def Model.inboxGone (m : Model) (senders : List String) : Std.HashSet String × Std.HashMap String (Nat × Nat) :=
  let theirs (a : String) := senders.any (Vault.sameAddress a)
  let ids := ((m.grouped.getD #[]).filter (theirs ·.address)).foldl (fun s g => g.ids.foldl (·.insert ·) s) {}
  let less := ((m.allSenders.getD #[]).filter (theirs ·.address)).foldl (fun l g => l.insert g.address (0, g.inbox)) {}
  (ids, less)

/-- An action begun, and what it takes off By sender's lists. -/
def startSettled (m : Model) (target : String) (a : Act) (ids : List String) (spare : List String) (gone : Std.HashSet String × Std.HashMap String (Nat × Nat)) : Step :=
  let bid := m.nextBulk
  let (m', cs) := startBulk m target a ids spare
  if m'.held.bulks.any (·.id == bid) then (m'.settle bid gone.1 gone.2, cs) else (m', cs)

/-! ## Blocking a sender, and moving their mail to Junk (BULK-13) -/

/-- Whom "Block and move N to Junk" blocks: the one address or whole domain the sheet is about, as a rule would name it,
or why it cannot. Never the owner's own, a shared provider, a contact, or a domain with an address in it left out: a block
on the domain would take that one's new mail too (JUNK-06). -/
def Finding.blocks (f : Finding) (m : Model) : Except String String :=
  if f.results then .error "" else
  match f.targets with
  | [t] =>
    let who := m.who []
    match m.ruleSender t with
    | none => .error "Shared providers and your own addresses and domains are never blocked."
    | some s =>
      if !f.off.isEmpty then .error "With an address unticked there is no block: it would catch that address's new mail too." else
      let known (a : String) := who.knows (Vault.fold a)
      if t.isDomain && !f.ticked.contacts && (who.contacts.contains (Vault.fold s) || f.everyone.any fun (a, _) => known a) then .error s!"Some of {t.label} are your contacts, and a block would catch their new mail too. Include them under Left alone to block all of it."
      else if !t.isDomain && known s then .error s!"{s} is a contact. Remove it from your contacts first."
      else .ok s
  | _ => .error ""

def Model.blocked (m : Model) (sender : String) : Bool := m.rulings.any fun r => r.block && Vault.fold r.sender == Vault.fold sender

/-- The button's words, naming how many it moves; `none` when there is nothing to do or it may not. -/
def Finding.blockLabel (f : Finding) (m : Model) : Option String :=
  match f.blocks m with
  | .error _ => none
  | .ok s =>
    let n := f.blocking.change
    if !f.ready || (m.blocked s && n == 0) then none else
    some (if m.blocked s then s!"Move {num n} to Junk" else if n == 0 then "Block" else s!"Block and move {num n} to Junk")

/-- What it does, or why it is not offered. -/
def Finding.blockWords (f : Finding) (m : Model) : String :=
  match f.blocks m with
  | .error why => why
  | .ok s =>
    let whom := if s.startsWith "@" then s!"everybody at {s.drop 1}" else s
    if m.blocked s then s!"New mail from {whom} goes to Junk already. What came through Gmail is marked as spam there too."
    else s!"New mail from {whom} goes to Junk too, without a notification. What came through Gmail is marked as spam there. Undo all brings the mail back; the block stays until you lift it in Settings, under Contacts and blocked."

/-- The sender is blocked, and what was found goes to Junk as one action with one Undo, which leaves the block (BULK-13). -/
def blockGo (m : Model) (f : Finding) : Step :=
  match f.blocks m, f.blockLabel m with
  | .ok s, some _ =>
    let ids := f.blocking.ids
    let told : List Cmd := if m.blocked s then [] else [.rule m.gen s (some "block")]
    let m := { m with finding := none, busy := if told.isEmpty then m.busy else s!"Blocking {s}" }
    -- the open message goes with the rest, and the list it returns to has the Undo of all of them
    let next := m.open'.bind fun id => if ids.contains id && m.editing.isNone then some (neighbour m id) else none
    let (m, cs) := moveOn next (startSettled m f.label (.junk [] true) ids (spareOf f.ticked .block) (f.less m true ids))
    (m, told ++ cs)
  | .error why, _ => ({ m with error := why }, [])
  | _, _ => (m, [])

/-- A sheet's button: what it changes goes in parts with one Undo, sparing what was not ticked in; Unsubscribe first
leaves by the list's header, and marks whatever the list answers. Expire asks first (BULK-02, BULK-05, BULK-07). -/
def findGo (m : Model) (a : Action) : Step :=
  match m.finding with
  | none => (m, [])
  | some f =>
    if !f.ready then (m, []) else
    -- the contacts as this device knows them now, not when the search ran (BULK-03)
    let f := f.again m
    if a.blocks then blockGo m f else
    let sel := if a.expires then f.expiring else f.marking
    let act : Act := if a.expires then .expire else .done
    let spare := spareOf f.ticked a
    let leaving := if a.unsubscribes then f.leaving else []
    -- "And from now on": its rules go with the action, or with Expire once it is sure (RULE-01)
    let rules := rulesCmd m (f.rules m)
    if a.unsubscribes && leaving.isEmpty then ({ m with error := "No way to unsubscribe was found in its mail." }, []) else
    if sel.ids.isEmpty && leaving.isEmpty then ({ m with finding := none }, rules) else
    if a.expires && !sel.ids.isEmpty then
      ({ m with finding := some f, asking := some (f.label, act, sel.ids, spare), askingLeave := leaving, ask := .bulk sel.ids.length f.label }, [])
    else
      let (m, before, after) := leaveBy { m with finding := none, busy := if leaving.isEmpty then m.busy else "Unsubscribing" } leaving
      let (m, cs) := startSettled m f.label act sel.ids spare (f.less m a.expires sel.ids)
      (m, before ++ cs ++ rules ++ after)

/-- Expire asked, and sure: the lists are left, then the mail goes (BULK-05, BULK-07). -/
def bulkSure (m : Model) : Step :=
  match m.ask, m.asking with
  | .bulk .., some (target, a, ids, spare) =>
    let rules := rulesCmd m ((m.finding.map (·.rules m)).getD [])
    let gone := (m.finding.map (·.less m (a == .expire) ids)).getD ({}, {})
    let (m, before, after) := leaveBy { m with ask := .none, asking := none, askingLeave := [], finding := none } m.askingLeave
    let (m, cs) := startSettled m target a ids spare gone
    (m, before ++ cs ++ rules ++ after)
  | _, _ => (m, [])

/-- Each sender's Inbox mail, as held here. -/
def Model.inboxFrom (m : Model) (senders : List String) : List String :=
  m.held.rows.fold (init := []) fun acc _ r =>
    match r.env with
    | some e => if senders.any (Vault.sameAddress e.sender.address) && r.isIn (m.held.marks r) m.now .inbox then r.id :: acc else acc
    | none => acc

/-- Unsubscribing, by any way, marks done all of the senders' Inbox mail: what is held at once, then what the vault has and
this device does not, found by the cards alone and added to the same action and its one Undo. Without a connection
that is owed, and asked for once there is one (UNS-03). -/
def markLeft (m : Model) (senders : List String) (label : String) (a : Act) : Step :=
  let bid := m.nextBulk
  let gone := m.inboxGone senders
  let (m, cs) := startBulk m label a (m.inboxFrom senders) (always := true) (owed := senders)
  let m := if m.held.bulks.any (·.id == bid) then m.settle bid gone.1 gone.2 else m
  let (m, cs') := owedInbox m
  (m, cs ++ cs')

/-- What it does with that mail follows "After unsubscribing": mark it done, the default; expire it, asked first; or ask
each time (UNS-08). The list is left either way. -/
def leaveAndMark (m : Model) (ls : List Leaving) (label : String) : Step :=
  let senders := ls.foldl (fun out l => if out.any (Vault.sameAddress l.who) then out else out ++ [l.who]) []
  if senders.isEmpty then (m, []) else
  match m.prefs.afterLeave with
  | "expire" => ({ m with ask := .afterLeave label senders false }, [])
  | "ask" => ({ m with ask := .afterLeave label senders true }, [])
  | _ => markLeft m senders label .done

/-- Asked after unsubscribing, the owner chose: Expire, or Mark done (UNS-08). -/
def leaveThen (m : Model) (expire : Bool) : Step :=
  match m.ask with
  | .afterLeave label senders _ => markLeft { m with ask := .none } senders label (if expire then .expire else .done)
  | _ => (m, [])

/-- One tap, nothing asked: the list is left at the vault, and all of the sender's Inbox mail is done, with Undo (UNS-02,
UNS-03). A page opens in the browser and a mail ready to send opens to be sent; either way the vault remembers it was
left, and the mail is marked done all the same. -/
def leaveOne (m : Model) : Step :=
  match m.openRow, m.letter.bind (·.offer) with
  | some (r, e), some o =>
    let l : Leaving := { id := r.id, who := e.sender.address, offer := o }
    let next := neighbour m r.id
    let m := { m with ask := .none, busy := match o.way with | .oneClick _ => "Unsubscribing" | _ => m.busy }
    let (m, before, after) := leaveBy m [l]
    let (m, cs) := leaveAndMark m [l] e.sender.address
    -- the open message is done too: on a phone the list returns, beside the list the next one opens
    let (m, cs') := match o.way, next, m.idiom with
      | .mail .., _, _ => (m, [])
      | _, some id, "pad" | _, some id, "mac" => openMessage m id
      | _, _, _ => closeMessage m
    (m, before ++ cs ++ cs' ++ after)
  | _, _ => ({ m with ask := .none }, [])

/-- The way off a list, from its newest message, wherever that is: held, or asked of the vault. -/
def leaveVia (m : Model) (picks : List (String × String)) : Step :=
  let wrote := written m
  let held := picks.filterMap fun (id, _) => (m.held.rows[id]?).map fun r => ({ r with marks := m.held.marks r }, around m wrote r)
  let away := picks.filter fun (id, _) => !m.held.rows.contains id
  if picks.isEmpty then (m, []) else
  if !away.isEmpty && m.net != .ok then ({ m with error := "Its newest message is not on this device. It needs a connection." }, []) else
  ({ m with busy := "Unsubscribing", error := "" },
   (if held.isEmpty then [] else [.leaveFrom m.gen held]) ++ (if away.isEmpty then [] else [.leaveLast m.gen (away.map fun (id, s) => (id, aroundOf m wrote s))]))

/-- One more of the Inbox's messages in its sender's group, by the folded address. The group is taken out before it grows,
so that its ids are not copied for each message. -/
def Group.add (by' : Std.HashMap String Group) (row : String × String × String × Nat) : Std.HashMap String Group :=
  let (id, a, name, at') := row
  let k := a.toLower
  match by'[k]? with
  | some g =>
    let by' := by'.erase k
    by'.insert k { g with ids := g.ids.push id, newest := max g.newest at', name := if g.name.isEmpty then name else g.name }
  | none => by'.insert k { address := a, name, ids := #[id], newest := at' }

/-- Those groups, the most first; each group's ids the newest first, as the vault's Inbox is in that order. -/
def Group.sorted (by' : Std.HashMap String Group) : Array Group := (by'.toArray.map (·.2)).qsort Group.before

/-- The Inbox by sender, the most first (BULK-09). -/
def groups (rows : List (String × String × String × Nat)) : Array Group := Group.sorted (rows.foldl Group.add {})

def GROUPING_INBOX : String := "Grouping the Inbox"
def GROUPING_ALL : String := "Grouping all mail"

/-- Why Done all and Unsubscribe on an Inbox group wait: they act on the group's mail as counted (BULK-09). -/
def WAIT_INBOX : String := "Done all and Unsubscribe wait until the whole Inbox is counted."

/-- The Inbox by sender grouped again, so far or whole, in place of what was there. An action's Undo puts back nothing it
took off the list before; but what an action took off since this grouping began is taken off this list too, as that
action's, since the grouping may have read it before the action, and so that action's Undo puts it back (BULK-09). -/
def Model.inboxAgain (m : Model) (gs : Array Group) : Model :=
  let m : Model := { m with grouped := some gs, settled := m.settled.map fun (b, _, t) => (b, [], t) }
  m.inboxActed.foldr (init := m) fun (acted : String × Std.HashSet String) (m : Model) =>
    let (bid, ids) := acted
    let (gs, was) := takeInbox (m.grouped.getD #[]) ids
    let settled := if was.isEmpty then m.settled
      else if m.settled.any (·.1 == bid) then m.settled.map fun (b, w, t) => if b == bid then (b, was ++ w, t) else (b, w, t)
      else ((bid, was, []) :: m.settled).take 20
    { m with grouped := some gs, settled }

/-- The Inbox came from the vault: the senders' own, found by their cards; or all of it to group, up to 25,000, if it
is the grouping asked last. -/
def onInbox (m : Model) (p : Paging) (rows : List (String × String × String × Nat)) (part : Bool) : Step :=
  match p with
  | .leave id senders =>
    let these : Std.HashSet String := senders.foldl (fun s a => s.insert (Vault.fold a)) {}
    extendBulk { m with net := .ok } id (rows.filterMap fun (i, a, _, _) => if these.contains (Vault.fold a) then some i else none)
  -- kept with All mail chosen meanwhile too: choosing the Inbox again shows it (BULK-12)
  | .group token =>
    if token != m.inboxToken then (m, []) else
    let busy := if m.busy == GROUPING_INBOX then "" else m.busy
    let m := m.inboxAgain (groups rows)
    ({ m with busy, net := .ok, groupedPart := part, groupedSoFar := false, inboxGrouping := false, inboxCounted := rows.length,
              inboxActed := [] }, [])

/-- The Inbox's senders so far, while it is paged: shown at once, the most first, in place of what was there, if it is
the grouping asked last and still under way (BULK-09). -/
def onInboxSoFar (m : Model) (token : Nat) (gs : Array Group) (counted : Nat) : Step :=
  if token != m.inboxToken || !m.inboxGrouping then (m, []) else
  let m := m.inboxAgain gs
  ({ m with net := .ok, groupedPart := false, groupedSoFar := true, inboxCounted := counted }, [])

/-- Whether the Inbox by sender is there to be shown: whole, or still being counted. -/
def Model.inboxShown (m : Model) : Bool := m.grouped.isSome && (!m.groupedSoFar || m.inboxGrouping)

/-- Whether all mail by sender is there to be shown: whole, or still being counted. -/
def Model.allShown (m : Model) : Bool := m.allSenders.isSome && (!m.allSendersSoFar || !m.allGrouping.isEmpty)

/-! ## All mail by sender (BULK-12) -/

/-- By sender's choice grouped again: the Inbox, a page at a time (BULK-09), not while anything else is busy; or all mail
by the cards (BULK-12), on a line of its own and not the app's busy one, since it can take a while and nothing else
waits for it. Neither twice at once. -/
def regroup (m : Model) : Step :=
  if m.net != .ok then
    ({ m with error := if m.bySenderAll then "All mail by sender needs a connection: it looks through all your mail at the vault."
                       else "The Inbox by sender needs a connection: the vault has all of it." }, []) else
  -- either is counted again from none, so that the list before is not shown, whole with its actions on, until the
  -- first list so far takes its place; an Undo then adds nothing to it, as to one grouped again
  if m.bySenderAll then
    if !m.allGrouping.isEmpty then (m, []) else
    ({ m with allGrouping := GROUPING_ALL, error := "", allToken := m.next, next := m.next + 1, allSenders := none, allSendersPart := false,
              allSendersSoFar := false, settled := m.settled.map fun (b, w, _) => (b, w, []) }, [.groupAll m.gen m.next])
  else if !m.busy.isEmpty || m.inboxGrouping then (m, []) else
  ({ m with busy := GROUPING_INBOX, error := "", inboxToken := m.next, next := m.next + 1, inboxGrouping := true, inboxCounted := 0,
            inboxActed := [], grouped := none, groupedPart := false, groupedSoFar := false,
            settled := m.settled.map fun (b, _, t) => (b, [], t) }, [.inbox m.gen (.group m.next)])

/-- The Inbox, or all mail: the choice is grouped if it was not since the app opened, or its count stopped part way.
What the other is grouping goes on, and is there when it is chosen again, so going back and forth does not start it
over. -/
def bySenderMode (m : Model) (all : Bool) : Step :=
  if all == m.bySenderAll then (m, []) else
  let m := { m with bySenderAll := all, error := "" }
  if (if all then m.allShown else m.inboxShown) then (m, []) else regroup m

/-- How far grouping all mail has come: cards looked through, and messages counted. -/
def groupingAll (m : Model) (token looked total counted : Nat) : Step :=
  if token != m.allToken || m.allGrouping.isEmpty then (m, []) else
  ({ m with allGrouping := s!"{GROUPING_ALL}: {num counted} counted, looked through {num looked} of {num total}", net := .ok }, [])

/-- Grouping all mail failed, or the Inbox's: said only if it is the one asked last (`what` is `group:token`, or
`inbox:group:token`). -/
def groupFailed? (m : Model) (what code advice : String) : Option Step := do
  -- the Inbox's grouping: its own failure alone ends it, not that of an action's senders' Inbox (`inbox`)
  if let some t := (what.dropPrefix? "inbox:group:").bind (·.toString.toNat?) then
    return if t != m.inboxToken || !m.inboxGrouping then (m, []) else
      ({ m with inboxGrouping := false, busy := if m.busy == GROUPING_INBOX then "" else m.busy, error := if waits code then m.error else advice }, [])
  let t ← (what.dropPrefix? "group:").bind (·.toString.toNat?)
  if t != m.allToken || m.allGrouping.isEmpty then return (m, [])
  return ({ m with allGrouping := "", error := if waits code then "All mail by sender needs a connection." else advice }, [])

/-- Each sender's name as an envelope held here has it; a card keeps names only as folded words. -/
def Model.heldNames (m : Model) : Std.HashMap String String :=
  m.held.rows.fold (init := {}) fun acc _ r => match r.env with
    | some e => let a := Vault.fold e.sender.address; if e.sender.name.isEmpty || acc.contains a then acc else acc.insert a e.sender.name
    | none => acc

/-- Each sender named as an envelope held here names it. -/
def Model.named (m : Model) (senders : List Vault.Bulk.Sender) : Array Vault.Bulk.Sender :=
  let names := m.heldNames
  senders.toArray.map fun g => { g with name := (names[g.address]?).getD g.name }

/-- All mail by sender came: listened to only if it is the grouping asked last, and kept with the Inbox chosen meanwhile. -/
def onAllSenders (m : Model) (token : Nat) (senders : List Vault.Bulk.Sender) (part : Bool) : Step :=
  if token != m.allToken then (m, []) else
  ({ m with allGrouping := "", net := .ok, allSenders := some (m.named senders), allSendersPart := part, allSendersSoFar := false,
            settled := m.settled.map fun (b, w, _) => (b, w, []) }, [])

/-- The senders counted so far, while all mail is grouped: shown at once in place of what was there, if it is the
grouping asked last and still under way. A list grouped again forgets what was taken off the one before, as a whole
one does (BULK-12). Unlike the Inbox's, what an action took off meanwhile is not taken off again: these are counts, and
the count may have been made after the action, so it would be taken off twice; it comes back until the next list. -/
def onAllSendersSoFar (m : Model) (token : Nat) (senders : List Vault.Bulk.Sender) : Step :=
  if token != m.allToken || m.allGrouping.isEmpty then (m, []) else
  ({ m with net := .ok, allSenders := some (m.named senders), allSendersPart := false, allSendersSoFar := true,
            settled := m.settled.map fun (b, w, _) => (b, w, []) }, [])

/-! ## A search's results (BULK-08) -/

/-- A row as `Vault.Bulk` reads one, with what waits done to it. -/
def bulkMarks (r : Row) (k : Marks) : Vault.Bulk.Marks :=
  { state := if k.state == .expired then "expired" else "live", done := k.done, toread := k.toread, snooze := k.snooze,
    kept := k.kept, boxed := r.boxed, folder := if r.sent then "sent" else "in", junk := k.junk, returned := r.returned }

/-- What a search found, as hits by their sender's address: these rows are held, as a search brings them. -/
def Model.hitsOf (m : Model) (ids : Array String) : List (Vault.Bulk.Hit × Vault.Bulk.Marks) :=
  ids.toList.filterMap fun id => (m.held.rows[id]?).bind fun r => r.env.map fun e =>
    let t := Target.ofAddress e.sender.address
    ({ id, sender := t.label, at' := r.arrived, target := t }, bulkMarks r (m.held.marks r))

/-- A search can act on all it found only if it asks for more than marks and places: "is:done" alone would be all of
the done mail (decision 8). -/
def bulkable (zone : Int) (line : String) : Bool :=
  (Vault.parse zone line).any fun c => !c.no && match c.term with | .is _ | .inn _ => false | _ => true

/-- It looked through everything: what it found is all there is, and held while it is on the screen. -/
def Look.complete (l : Look) : Bool := !l.running && !l.asked.isEmpty && l.whole

/-- The bar under a search's results: what Done and Expire would change, and how many lists its senders are. Worked out
again only when what is held changed since (BULK-08). -/
def Model.rebar (m : Model) : Model :=
  match m.look with
  | none => m
  | some l =>
    if !l.complete || l.ids.isEmpty || !bulkable m.zone l.asked then
      if l.bar.isSome then { m with look := some { l with bar := none } } else m
    else if l.bar.isSome && l.barVer == m.held.ver then m
    else
      let hs := m.hitsOf l.ids
      let senders : Std.HashSet String := hs.foldl (fun s (h, _) => s.insert h.sender) {}
      let who := m.who senders.toList
      let lists : Std.HashSet String := m.lists.foldl (fun s x => s.insert (Vault.fold x.sender)) {}
      let d := (Vault.Bulk.select .done {} who m.now hs).change
      let e := (Vault.Bulk.select .expire {} who m.now hs).change
      let n := (senders.toList.filter lists.contains).length
      { m with look := some { l with bar := some (d, e, n), barVer := m.held.ver } }

/-- All a search would find, up to 25,000, looked for at the vault by the cards alone and shown on the sheet as everything
from a sender is: nothing comes to be held, so a large result grows no device (BULK-08, BULK-10). -/
def findQuery (m : Model) (line : String) : Step :=
  if m.net != .ok then ({ m with error := "Acting on all of a search needs a connection: it looks through all your mail at the vault." }, []) else
  let f : Finding := { targets := [], label := s!"“{line}”", token := m.next, results := true }
  ({ m with next := m.next + 1, finding := some f, error := "" }, [.findQuery m.gen m.next line m.zone m.now])

/-- All of a search's results on the sheet, as "Everything from…" shows what it found: the same numbers, the same
buttons, and the same way off each sender's lists. A whole search's rows are held while it is on the screen; if any is
not, the vault is asked again (BULK-08). -/
def findResults (m : Model) : Step :=
  match m.look with
  | none => (m, [])
  | some l =>
    if !l.complete || l.ids.isEmpty then (m, []) else
    if !bulkable m.zone l.asked then ({ m with error := "An action on all of a search needs words, a sender or a date, not only is: or in:." }, []) else
    let hs := m.hitsOf l.ids
    if hs.length < l.ids.size then findQuery m l.asked else
    let token := m.next
    let f : Finding := { targets := [], label := s!"“{l.asked}”", token, results := true }
    foundAll { m with next := m.next + 1, finding := some f, error := "" } token hs l.looked l.total (!l.whole)

/-- Done all of an Inbox group, or Unsubscribe and mark done, once the Inbox is counted whole (BULK-09). -/
def groupAct (msg : Msg) (m : Model) : Step :=
  match msg with
  | .groupDone a => match m.grouped.bind fun gs => gs.find? (·.address == a) with
    -- its Inbox mail leaves the group, and the Inbox of its line in all mail
    | some g => startSettled m a .done g.ids.toList SPARES (g.ids.foldl (·.insert ·) {}, ({} : Std.HashMap _ _).insert (Vault.fold a) (0, g.ids.size))
    | none => (m, [])
  | .groupLeave a => match m.grouped.bind fun gs => gs.find? (·.address == a) with
    | some g => match g.ids[0]? with
      | some id => leaveVia m [(id, a)]
      | none => (m, [])
    | none => (m, [])
  | _ => (m, [])

/-- A message of "Everything from…" and the Inbox by sender. -/
def findStep (msg : Msg) (m : Model) : Step :=
  match msg with
  | .findAll ts label => findStart m ts label
  | .findFrom address => findFrom m address
  | .findLists marks => findLists m marks
  -- the sender's own way to be blocked: all of their mail first, with what the block would move (BULK-13)
  | .findBlock address =>
    let (m, cs) := findFrom m address
    ({ m with finding := if cs.isEmpty then m.finding else m.finding.map ({ · with toBlock := true }) }, cs)
  | .findWider => match m.finding.bind (·.wider) with
    | some t =>
      let toBlock := m.finding.any (·.toBlock)
      let (m, cs) := findStart m [t] t.label
      ({ m with finding := m.finding.map ({ · with toBlock }) }, cs)
    | none => (m, [])
  | .findInclude inc => ({ m with finding := m.finding.map fun f => ({ f with ticked := inc } : Finding).again m }, [])
  | .findSender a on => ({ m with finding := m.finding.map fun f =>
      let a := Vault.fold a
      ({ f with off := if on then f.off.filter (· != a) else if f.off.contains a then f.off else a :: f.off } : Finding).again m }, [])
  | .findGo a => findGo m a
  | .findResults => findResults m
  | .lookWindow => ({ m with look := m.look.map fun l => { l with window := l.window + 100 } }, [])
  | .findMoreSenders => ({ m with finding := m.finding.map fun f => { f with window := f.window + 100 } }, [])
  | .findFromNow goes => ({ m with finding := m.finding.map fun f => { f with fromNow := if goes == "done" || goes == "expire30" then goes else "" } }, [])
  -- all of an unfinished search: looked for at the vault, on the sheet (BULK-08)
  | .lookAll => match m.look with
    | some l => if l.asked.isEmpty || l.running || !bulkable m.zone l.asked then (m, []) else findQuery m l.asked
    | none => (m, [])
  -- a late answer to it is not listened to, and the search stops at its next part
  | .findClose => ({ m with finding := none, asking := none, askingLeave := [], next := m.next + 1 }, if m.finding.isSome then [.findAll m.gen m.next []] else [])
  | .groupInbox =>
    let m := { m with page := .bySender, mailboxes := false }
    -- all mail is grouped again only when pulled down, since it looks through all of it (BULK-12)
    if m.bySenderAll && m.allShown then (m, []) else regroup m
  | .regroup => regroup m
  | .bySenderMode all => bySenderMode m all
  -- both act on the group's mail as counted, and Unsubscribe takes the busy line that the count holds
  | .groupDone _ | .groupLeave _ => if m.groupedSoFar then ({ m with error := WAIT_INBOX }, []) else groupAct msg m
  | .boxAll a =>
    -- the count is the vault's, so what waits must be there first (OFF-04)
    if m.net != .ok || !m.held.ops.isEmpty then ({ m with error := "Done all needs a connection: the vault counts the box first." }, []) else
    if !m.busy.isEmpty then (m, []) else
    ({ m with lst := .box a, page := .none, mailboxes := false, look := none, open' := none, letter := none, busy := "Counting the box", error := "" },
     [.sweepCount m.gen m.held.seq (some a)])
  | _ => (m, [])

/-- One Undo for all of an action, and what it took off By sender's lists put back (BULK-04, BULK-12). -/
def undoSettled (m : Model) (id : String) : Step :=
  let m := if m.held.bulks.any (fun b => b.id == id && b.shown m.now) then m.unsettle id else m
  undoBulk m id

end MV
