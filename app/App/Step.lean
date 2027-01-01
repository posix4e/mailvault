import App.Splits

/-! # Each message's step -/

namespace MV
open Lean LeanNative
open Vault (reply forward completed sameAddress Draft Mailbox people pieces)

/-- A message that is on its way at the vault itself is asked after at each turn of the clock (`reach`).

What to do when there may be a way to the vault again: what waits goes first, then the mail is asked for. -/
def reach (why : String) (m : Model) : Step :=
  let m := if m.net == .offline then { m with net := .ok } else m
  let (m, cs) := tidy (pump (m, []))
  let (m, cs') := sync why m
  (m, cs ++ cs')

def takeRows (h : Held) (rows : List (Except String Row)) : Held :=
  rows.foldl (init := h) fun h r => match r with | .ok r => h.put r | .error id => h.drop id

/-- The log's rows, less those the device has no need of (`Held.wants`), and their lines the same. -/
def fromLog (h : Held) (rows : List (Except String Row)) (lines : List Json) : List (Except String Row) × List Json :=
  let skip : Std.HashSet String := rows.foldl (init := {}) fun s r => match r with | .ok r => if h.wants r then s else s.insert r.id | .error _ => s
  if skip.isEmpty then (rows, lines) else
  (rows.filter (fun r => match r with | .ok r => !skip.contains r.id | .error _ => true),
   lines.filter fun l => !skip.contains ((l.getObjValAs? String "id").toOption.getD ""))

/-- The vault answered an operation of a part. What it spared, or found already so, is no error (BULK-03); the next part
goes once all of this one is answered. -/
def ackedPart (m : Model) (b : Bulk) (op : String) (changed : List String) (line : Json) : Step :=
  -- an Expire's Done is not what it is counted by
  let counts : Bool := match m.held.ops.find? (·.id == op) with
    | some { what := .act .done _, .. } => b.act != .expire
    | _ => true
  let was := changed.filterMap fun id => (m.held.rows[id]?).map fun r => (id, r.marks)
  let m := { m with sending := none, net := .ok, held := m.held.acked op changed }
  let b := { b with changed := b.changed + (bif counts then changed.length else 0), was := if was.isEmpty then b.was else b.was ++ [(op, was)] }
  let b := if b.inFlight m.held then b else { b with answered := b.sent }
  let (m, cs) := pump ({ m with held := m.held.setBulk b }, [.persist ([line] ++ (if was.isEmpty then [] else [b.wasLine op was]) ++ [b.atLine])])
  let (m, cs') := if m.sending.isNone then sync "after an action" m else (m, [])
  (m, cs ++ cs')

/-- The vault refused an operation. One of a part stops the rest of that action, and says how much was done, which
Undo takes back (BULK-04); any other is forgotten, and the screen is as it was (ACT-05). -/
def refusedOp (m : Model) (op advice : String) : Step :=
  let m := { m with sending := none, net := .ok }
  match bulkOf m.held op with
  | none =>
    let m := { m with held := m.held.refused op, error := s!"The vault did not do that. {advice}", undoable := if (m.undoable.map (·.1)) == some op then none else m.undoable }
    pump (m, [.persist [Json.mkObj [("refused", op)]]])
  | some b =>
    let gone := b.ops.filter fun o => m.held.ops.any (·.id == o)
    -- a part goes as one operation or more (an Expire as Done, then Expire): some of the refused part may be done
    let half := b.ops.length - gone.length > b.answered * (b.partActs []).length
    let part := b.ends.getD b.answered b.ids.size - b.did
    let words :=
      if half then
        if b.act == .expire then s!"Expired {num b.did} of {num b.ids.size}, and marked {num part} more done that the vault would not expire; Undo takes those back."
        else s!"Did {num b.did} of {num b.ids.size}, and some of the next {num part}; Undo takes those back."
      else if b.answered == 0 then s!"The vault did not do that. {advice}" else s!"Did {num b.did} of {num b.ids.size}; Undo takes those back."
    let b := { b with stopped := some words, ops := b.ops.filter (!gone.contains ·) }
    pump ({ m with held := (gone.foldl Held.refused m.held).setBulk b, error := words }, [.persist (gone.map (fun o => Json.mkObj [("refused", Json.str o)]) ++ [b.atLine])])

/-- The message whose notice was tapped goes on the screen as soon as it is here, whatever was there before (NTF-01). -/
def seek (s : Step) : Step :=
  let (m, cs) := s
  match m.wanted with
  | some id => if m.phase == .opened && m.held.rows.contains id then
      let (m, cs') := openMessage { m with wanted := none, page := .none, mailboxes := false, ask := .none, snoozing := [], keeping := [], thenSnooze := none } id
      (m, cs ++ cs')
    else s
  | none => s

/-- New mail is at the vault. If mail is being fetched already it is fetched once more after that: the vault may have
been asked before this came. -/
def hurry (m : Model) : Step :=
  if m.syncing || m.fetching then ({ m with late := true }, []) else reach "a notification" m

/-- Mail was fetched, or could not be: what iOS waits for is answered. -/
def answered (got : Bool) (s : Step) : Step :=
  let (m, cs) := s
  if m.owed.isEmpty then s else ({ m with owed := [] }, cs ++ [.answer m.owed got])

/-- An answer is listened to only if it is to a question of this unlocking. -/
def fresh (m : Model) (gen : Nat) (s : Model → Step) : Step := if gen == m.gen && m.phase == .opened then s m else (m, [])

/-- A message that came back, or that nobody knows of: its owner has to look at it. -/
def unsent (m : Model) : Bool := m.papers.any fun p => !p.why.isEmpty || (match p.fate with | .unknown _ => true | _ => false)

/-- How long "Allow for 10 minutes" lasts (CLI-24). -/
def TRUST : Nat := 600000

/-- The requests that wait. One is on the screen at a time, the oldest first, and only on an unlocked device; one of an
assistant allowed for ten minutes is answered without asking (CLI-22, CLI-24). -/
def asksNow (m : Model) (waiting : List Asking) : Step :=
  let m := if m.trusted.any (fun (_, _, til) => til ≤ m.now) then { m with trusted := none } else m
  let busy := m.request.any fun a => a.going || waiting.any (·.id == a.id)
  if busy then (m, []) else
  let m := match m.request with
    | some a => { m with request := none, error := s!"What {a.name} asked was answered on another device, or waited too long." }
    | none => m
  match waiting with
  | [] => (m, [])
  | a :: _ =>
    -- one that would do something is asked each time (CLI-32)
    if !a.changes && m.trusted.any (·.1 == a.who) then ({ m with request := some { a with going := true } }, [.allow m.gen a false false])
    else ({ m with request := some a }, [.judge a])

def onHost (h : Host) (m : Model) : Step :=
  match h with
  | .booted idiom origin name me fixed nonce held counts prefs now zone =>
    let m := { m with idiom, origin, name, me, fixedOrigin := fixed, nonce, counts, prefs, now, zone }
    match held with
    | none => answered false ({ m with phase := .locked }, [])
    | some held => seek <|
      -- what waited on disk may have gone before the app ended: an Undo does not drop it (BULK-04)
      let m := { m with phase := .opened, held, opening := held.later > 0, tried := held.ops.foldl (fun t o => t.insert o.id) m.tried }
      -- a device that was closed before its first mail came begins again
      if held.seq == 0 then ({ m with fetching := true }, [.first m.gen]) else reach "opened" m
  | .desk papers dropped senders =>
    -- it was sent, and the app ended before it went: it goes now (SEND-10)
    ({ m with dropped, senders, stale := true, papers := papers.map fun p => match p.fate with | .leaving s _ => { p with fate := .leaving s true } | _ => p }, [])
  | .senders gen s => fresh m gen fun m => if s == m.senders then (m, []) else ({ m with senders := s }, [.keepSenders s])
  | .stale gen => fresh m gen fun m => tidy ({ m with stale := true }, [])
  | .drafts gen ds => fresh m gen fun m => onDrafts { m with net := .ok } ds
  | .settled id edits => match m.paper id with
    | some p => if p.edits == edits && p.dirty then tidy (m, [.keep [p]]) else (m, [])
    | none => (m, [])
  | .due s => due m (some s)
  | .posted gen id edits version => fresh m gen fun m =>
    let m := { m with posting := none, net := .ok }
    match m.paper id with
    | none => tidy ({ m with dropped := m.dropped.map fun (i, v) => if i == id then (i, version) else (i, v) }, [])
    | some p =>
      let p := { p with version, saved := edits, tried := none, draft := { p.draft with files := p.draft.files.map fun f => { f with home := id } } }
      tidy (m.setPaper p, [.keep [p]])
  | .dropped gen id => fresh m gen fun m =>
    let m := { m with posting := none, net := .ok, dropped := m.dropped.filter (·.1 != id) }
    tidy (m, [.keepDropped m.dropped])
  | .sent gen id sending state code => fresh m gen fun m => onSent { m with net := .ok } id sending state code
  | .meeting gen id mt => fresh m gen fun m => ({ m with letter := m.letter.map fun l => if l.id == id then { l with meeting := some mt } else l }, [])
  | .labels gen js => fresh m gen fun m =>
    let m := { m with checking := false, labels := js.foldl (fun acc j => acc.insert j.id j.label) m.labels }
    -- confident spam goes to Junk by an ordinary operation, so that Undo and "Not junk" work on it (JUNK-01)
    let moving := js.filterMap fun j => if j.move then some j.id else none
    let (m, cs0) := if moving.isEmpty || !m.prefs.junkAuto then (m, []) else perform m (.act .judged moving) none
    -- and the next ones, until the Inbox was looked at
    let (m, cs) := if js.isEmpty then (m, []) else checkSome (m, [])
    let leaving := if m.prefs.junkAuto then js.filterMap (·.leave) else []
    (m, (if js.isEmpty then [] else [.verdicts m.gen js]) ++ cs0 ++ (if leaving.isEmpty then [] else [.leaveLists leaving]) ++ cs)
  | .sortedBefore rulings boxes => ({ m with rulings, boxes }, [])
  | .splitsBefore ss counts => ({ m with splits := ss, splitCounts := counts }, [])
  | .splits gen ss => fresh m gen fun m => onSplits m ss
  | .lists gen ls more => fresh m gen fun m => ({ m with lists := ls, listsMore := more }, [])
  | .rules gen rs counted => fresh m gen fun m =>
    -- what each caught, as last counted, when this answer did not count it
    let was := m.rules.getD []
    let rs := if counted then rs else rs.map fun r => { r with caught := ((was.find? (·.mark == r.mark)).map (·.caught)).getD 0 }
    ({ m with rules := some rs, net := .ok }, [])
  | .ruled gen mark after rows next => fresh m gen fun m => onRuled m mark after rows next
  | .returned gen sender ops changed => fresh m gen fun m => onReturned m sender ops changed
  | .letters on => ({ m with letters := on }, [])
  | .listPage url => match url with
    | some u => ({ m with busy := "" }, [.open' u])
    | none => ({ m with busy := "", error := "Its newest message offers no page to unsubscribe on, or looks wrong." }, [])
  | .leaveNow gen ls => fresh m gen fun m =>
    -- each list left at the vault, and all of its mail in the Inbox done, also what is not held here, with one Undo (UNS-02, UNS-03)
    if ls.isEmpty then ({ m with busy := "", error := "No way to unsubscribe was found in its mail." }, []) else
    let whom := match ls with | [l] => l.who | _ => s!"{ls.length} lists"
    let (m, cs) := leaveAndMark { m with busy := "Unsubscribing" } ls whom
    (m, [.leaveLists (m.away ls)] ++ cs)
  | .nudge gen => fresh m gen fun m => sync "a box changed" m
  | .sorted gen rulings boxes => fresh m gen fun m => ({ m with rulings, boxes, busy := if m.page == .blocked || m.page == .boxes then "" else m.busy }, [])
  | .caught gen rows => fresh m gen fun m =>
    ({ m with busy := "", page := .caught, caught := rows.map (·.id), held := rows.foldl (init := m.held) fun h r => if h.rows.contains r.id then h else h.put r }, [])
  | .offers gen ls left => fresh m gen fun m => ({ m with busy := "", page := .leave, leaving' := ls, leftOut := left }, [])
  | .leftList id result => ({ m with busy := "", leaving' := m.leaving'.map fun l => if l.id == id then { l with result } else l, error := if m.page == .leave then m.error else result }, [])
  | .found gen token rows looked total oldest whole ended => fresh m gen fun m => match m.look with
    | some l => if l.token != token then (m, []) else
      -- a row that is here already is as new as this one, or newer
      let held := rows.foldl (init := m.held) fun h r => if h.rows.contains r.id then h else h.put r
      countSplit { m with held, net := .ok, look := some { l with ids := (rows.map (·.id)).toArray, looked, total, oldest, whole, running := !ended } }
    | none => (m, [])
  | .finding gen token looked total found => fresh m gen fun m =>
    ({ m with finding := m.finding.map fun f => if f.token == token then { f with looked, total, found } else f }, [])
  | .foundAll gen token hits looked total capped => fresh m gen fun m => foundAll m token hits looked total capped
  | .looks gen token subjects offers wrong => fresh m gen fun m =>
    ({ m with finding := m.finding.map fun f => if f.token == token then ({ f with subjects, offers, wrong, looksIn := true } : Finding).ways m else f }, [])
  | .inbox gen p rows part => fresh m gen fun m => onInbox m p rows part
  | .groupingAll gen token looked total counted => fresh m gen fun m => groupingAll m token looked total counted
  | .inboxSoFar gen token gs counted => fresh m gen fun m => onInboxSoFar m token gs counted
  | .allSendersSoFar gen token senders => fresh m gen fun m => onAllSendersSoFar m token senders
  | .allSenders gen token senders part => fresh m gen fun m => onAllSenders m token senders part
  | .enclosed id files left =>
    let m := { m with busy := "", error := left }
    match m.paper id with
    | some p =>
      if files.isEmpty then (m, []) else
      let p := { p with draft := { p.draft with files := p.draft.files ++ files.filter fun f => !p.draft.files.any (·.file == f.file) }, edits := p.edits + 1, changed := m.now }
      tidy (m.setPaper p, [.keep [p]])
    | none => (m, [])
  | .signedIn => reach "signed in" { m with net := .ok, busy := "", error := "" }
  | .tick now zone =>
    let m := { m with now, zone }
    if m.phase == .opened then (let (m, cs) := reach "each minute" m; (m, cs ++ [.asks m.gen])) else (m, [])
  -- only the last one asked for: a try that was overtaken is none
  | .again gen tries => if gen == m.gen && tries == m.tries && m.net == .offline && m.phase == .opened then reach "back again" m else (m, [])
  | .front now =>
    let m := { m with now := max now m.now }
    if m.phase == .opened then (let (m, cs) := reach "opened" m; (m, cs ++ [.presence true, .asks m.gen])) else (m, [.presence true])
  | .aside => (m, [.presence false])
  | .asks gen now waiting => fresh m gen fun m => asksNow { m with now := max now m.now } waiting
  | .verdict id verdict reason => ({ m with request := m.request.map fun a => if a.id == id && a.verdict.isEmpty then { a with verdict, reason } else a }, [])
  | .allowed gen id ten why => fresh m gen fun m =>
    let a := m.request.filter (·.id == id)
    let m := if a.isSome then { m with request := none } else m
    if !why.isEmpty then ({ m with error := why }, [.asks m.gen]) else
    let m := { m with trusted := if ten then (a.map fun a => (a.who, a.name, m.now + TRUST)) <|> m.trusted else m.trusted }
    -- what it had done is shown: the vault is asked for what changed (CLI-31)
    if a.any (·.changes) then (let (m, cs) := reach "an assistant's request was done" m; (m, cs ++ [.asks m.gen])) else (m, [.asks m.gen])
  | .pulse => if m.phase == .opened then (m, [.asks m.gen]) else (m, [])
  | .askTapped => if m.phase == .opened then (m, [.asks m.gen]) else (m, [])
  -- a message waiting to be taken back goes now, if the system still lets it (SEND-10); what is being written is kept
  | .back =>
    let ps := m.papers.filter Paper.dirty
    let (m, cs) := due m none
    (m, (if ps.isEmpty || m.phase != .opened then [] else [.keep ps]) ++ cs ++ [.presence false])
  | .unlocked gen me held =>
    if gen != m.gen || m.phase == .opened then (m, []) else
    let m := { m with phase := .opened, passphrase := "", busy := "", error := "", me, held, opening := held.later > 0, net := .ok, listed := none, circle := none,
                      tried := held.ops.foldl (fun t o => t.insert o.id) m.tried }
    let (m, cs) := seek (if held.seq == 0 then ({ m with fetching := true }, [.first m.gen]) else reach "unlocked" m)
    (m, cs ++ [.asks m.gen])
  | .opened rows whole =>
    -- a locked device takes nothing in; rows of a vault that was left are not found and change nothing
    if m.phase != .opened then (m, []) else
    let m := { m with held := m.held.opened rows, opening := m.opening && !whole }
    if whole then checkSome (m, []) else (m, [])
  | .failed gen what code advice =>
    if gen != m.gen then (m, []) else
    let m := unreached m code
    let (m, retry) : Model × List Cmd := if m.net == .offline && m.phase == .opened && (what == "send" || what == "sync" || what == "post" || what == "deliver" || what == "drop" || what == "drafts") then
        ({ m with tries := m.tries + 1 }, [.again m.gen (m.tries + 1) (min 60 (5 * 2 ^ m.tries))]) else (m, [])
    match what with
    | "unlock" => ({ m with busy := "", net := .ok, error := advice }, [])
    -- it waits, and goes when the vault can be reached; nothing is taken back (ACT-05)
    | "send" => ({ m with sending := none }, retry)
    | "sync" =>
      let error := if !waits code then advice else if m.wanted.isSome then "The message is not on this device yet. It needs a connection." else ""
      answered false ({ m with syncing := false, late := false, error }, retry)
    -- a draft waits and goes when the vault can be reached; one it has another version of is looked at with the list
    | "post" | "drop" | "drafts" =>
      let m := { m with posting := none, stale := m.stale || what == "drafts" || !waits code, error := if waits code || ["changed", "gone", "unknown", "already"].contains code then m.error else advice }
      -- the vault said no to what it cannot take back: it is not asked the same again
      let m := if what == "drop" && !waits code then { m with dropped := m.dropped.drop 1 } else m
      if m.net == .ok && what != "drafts" && ["changed", "gone", "unknown", "already"].contains code then tidy (m, retry) else (m, retry)
    | "deliver" =>
      let id := m.posting.getD ""
      let m := { m with posting := none }
      if waits code && code != "wait" then (m, retry) else if ["changed", "already", "unknown"].contains code then
        match m.paper id with
        | some p => let p := { p with fate := .draft }; tidy ({ m.setPaper p with stale := true }, [.keep [p]])
        | none => (m, [])
      else onSent m id "" "refused" code
    | "first" => answered false ({ m with fetching := false, late := false, error := advice }, [])
    -- Settings shows what it knows; that it cannot ask now is said elsewhere
    | "gmail" | "health" => (m, [])
    | "search" => ({ m with look := m.look.map ({ · with running := false }), error := if waits code then "Searching needs a connection." else advice }, [])
    | "find" => ({ m with finding := m.finding.map ({ · with running := false }), error := if waits code then "Everything from… needs a connection." else advice }, [])
    -- the sheet works without its subjects and ways off; Unsubscribe is then not offered
    | "looks" => ({ m with finding := m.finding.map ({ · with looksIn := true }) }, [])
    -- an action's senders' Inbox is asked for again at the next sync (UNS-03)
    | "inbox" => ({ m with busy := "", seekingInbox := [], error := if waits code then m.error else advice }, [])
    | "more" => ({ m with paging := false, error := if waits code then "" else advice }, [])
    | "letter" => ({ m with error := if waits code then "This message is not on this device yet. It needs a connection." else advice }, [])
    | _ => (groupFailed? m what code advice).getD ({ m with busy := "", error := advice }, [])
  | .mail gen rows lines seq floor more => fresh m gen fun m =>
    -- a page of the newest mail brings its own floor, lower than the last page's: its rows are wanted by the new one
    let (rows, lines) := fromLog { m.held with floor := floor.getD m.held.floor } rows lines
    let held := takeRows m.held rows
    let held := { held with seq := seq.getD held.seq, floor := floor.getD held.floor }
    -- what is older than recent mail goes: a list pages to it, and search finds it
    -- a search's results stay while it is on the screen: its bar and its sheet act on them (BULK-08)
    let keep : Std.HashSet String := match m.look with | some l => l.ids.foldl (·.insert ·) {} | none => {}
    let (held, cut) := match held.trim m.now (keep := keep) with | some h => (h, true) | none => (held, false)
    let lines := lines.map (fun l => Json.mkObj [("row", l)]) ++ (seq.map fun n => Json.mkObj [("seq", n)]).toList ++
      ((if cut then some held.floor else floor).map fun f => Json.mkObj [("floor", floorJson f)]).toList
    let m := { m with held, net := .ok, fetching := m.fetching && more, edges := if cut then [] else m.edges }
    -- Recently expired or Expiring on the screen is asked for again from its beginning
    let (m, again) := if cut && m.lst.paged && !m.paging && m.net == .ok then ({ m with paging := true }, [Cmd.more m.gen m.lst none]) else (m, [])
    seek (m, (if lines.isEmpty then [] else [.persist lines]) ++ again)
  | .anew gen => fresh m gen fun m =>
    -- what waits is kept, and done again to the rows as they come
    let held := { m.held with rows := {}, seq := 0, floor := none, ver := m.held.ver + 1, touched := [] }
    ({ m with held, edges := [], listed := none, fetching := true }, [.anew])
  | .facts gen counts prefs => fresh m gen fun m =>
    ({ m with counts, prefs }, [.persist [Json.mkObj [("counts", Json.mkObj (counts.map fun (k, n) => (k, toJson n)))],
      Json.mkObj [("prefs", Json.mkObj [("expiryDays", prefs.expiryDays), ("swipeLeft", prefs.swipeLeft), ("swipeRight", prefs.swipeRight), ("gmailArchive", prefs.gmailArchive), ("gmailArrive", prefs.gmailArrive), ("junkCheck", prefs.junkCheck), ("junkAuto", prefs.junkAuto), ("sender", prefs.sender),
        ("afterLeave", prefs.afterLeave), ("gmailTrash", prefs.gmailTrash), ("undoSeconds", prefs.undoSeconds), ("sendDone", prefs.sendDone)])]]])
  | .synced gen note => fresh m gen fun m =>
    let m := { m with syncing := false, fetching := false, tries := 0, syncs := (note :: m.syncs).take 30 }
    let (m, cs0) := checkSome (tidy (m, []))
    -- an Unsubscribe made offline marks done the rest of the sender's Inbox now (UNS-03)
    let (m, cs0) := let (m, cs) := owedInbox m; (m, cs0 ++ cs)
    -- once a run, the Mac names whom its Sent mail went to: people the owner knows (JUNK-10)
    let (m, cs0) := if m.idiom != "mac" || m.knownSent then (m, cs0) else
      let people := m.held.rows.fold (init := ({} : Std.HashSet String)) fun acc _ r =>
        if !r.sent then acc else match r.env with
          | some e => (e.to ++ e.cc).foldl (fun a p => a.insert p.address.toLower) acc
          | none => acc
      ({ m with knownSent := true }, cs0 ++ (if people.isEmpty then [] else [.knowSent m.gen people.toList]))
    (fun ((m', cs') : Step) => (m', cs0 ++ cs')) <|
    if m.late then reach "a notification" { m with late := false } else
    -- all the vault has to say was heard: a message that is still not here is there no more
    let m := if m.wanted.isSome then { m with wanted := none, error := "That message is not in the vault any more." } else m
    answered (note.got > 0) (pump (m, []))
  | .paged gen l rows lines edge => fresh m gen fun m =>
    ({ m with paging := false, net := .ok, held := takeRows m.held rows, edges := (l, edge) :: m.edges.filter (·.1 != l), window := m.window + 100 },
     [.persist (lines.map fun l => Json.mkObj [("row", l)])])
  | .acked gen op changed skipped why => fresh m gen fun m =>
    let line := Json.mkObj [("acked", Json.mkObj [("op", op), ("changed", toJson changed)])]
    if let some b := bulkOf m.held op then ackedPart m b op changed line else
    let m := { m with sending := none, net := .ok, held := m.held.acked op changed }
    -- the vault did none of it, or not all: the screen is already as it was, and says why
    let m := if skipped == 0 then m else { m with error := why, undoable := if changed.isEmpty then none else m.undoable }
    let (m, cs) := pump (m, [.persist [line]])
    let (m, cs') := if m.sending.isNone then sync "after an action" m else (m, [])
    (m, cs ++ cs')
  | .refused gen op _ advice => fresh m gen fun m => refusedOp m op advice
  | .everyId gen why ids => fresh m gen fun m =>
    let m := { m with busy := "" }
    match why with
    -- what expired here and has not reached the vault yet is restored too
    | "restore" =>
      let (m, cs) := startBulk m "Recently expired" .restore (ids ++ (m.held.shown .expired none m.now).toList.map (·.1.id))
      -- one action takes 25,000 at most: the rest stay for the next (BULK-05)
      (if ids.length ≥ Vault.Bulk.LIMIT then { m with error := s!"The newest {num Vault.Bulk.LIMIT} are restored. Restore all again for the rest." } else m, cs)
    | _ => (m, [])
  | .swept gen op changed => fresh m gen fun m =>
    let was := before m changed
    let rows := changed.foldl (init := m.held.rows) fun rows id => match rows[id]? with
      | some r => rows.insert id { r with marks := { r.marks with done := some m.now, snooze := none } }
      | none => rows
    let m := { m with busy := "", held := { m.held with rows }.touch changed, undoable := some (op, s!"{changed.length} marked done", was) }
    -- the numbers are the vault's; until it says the new ones, this one is known to be less by as many
    let m := { m with counts := m.counts.map fun (k, n) => if k == "inbox" then (k, n - changed.length) else if k == "done" then (k, n + changed.length) else (k, n) }
    sync "after an action" m
  | .sweepable gen count toread => fresh m gen fun m =>
    ({ m with busy := "", ask := .sweep count toread, error := "" }, [])
  | .letter gen l => fresh m gen fun m =>
    if m.open' == some l.id then ({ m with letter := some { l with ready := l.ready || (m.letter.map (·.ready)).getD false }, error := "" }, []) else (m, [])
  | .ready id => ({ m with letter := m.letter.map fun l => if l.id == id then { l with ready := true } else l }, [])
  | .saved i name path => ({ m with busy := "", saved := some (i, name, path) }, [])
  | .times ts => ({ m with times := ts }, [])
  | .devices ds => ({ m with busy := "", devices := ds }, [])
  | .did ds => ({ m with deeds := some ds }, [])
  | .prefs p => ({ m with busy := "", prefs := p, error := "" }, [])
  | .health gen h => fresh m gen fun m => ({ m with health := some h }, [])
  | .problem => if m.phase == .opened then ({ m with page := .settings, mailboxes := false, error := "" }, [.health m.gen, .gmail m.gen]) else (m, [])
  | .gmail accounts => ({ m with gmail := some accounts }, [])
  | .said t => ({ m with busy := "", error := t }, [])
  -- the vault's own word, and only that, makes a device erase itself (KEY-10, KEY-17)
  | .revoked => ({ clean m with me := "", notices := false, unshown := false, error := "This device was removed from the vault, so its mail has been erased." }, [.erase])
  | .closed => ({ m with busy := "" }, [])
  | .login on => ({ m with login := on }, [])
  -- it counts as asked only when it is on the screen
  | .offerLogin => if m.phase == .opened && m.ask == .none then ({ m with ask := .startAtLogin }, [.offered]) else (m, [])
  | .notices on shown => ({ m with busy := "", notices := on, unshown := on && !shown }, [])
  | .noticed tag =>
    let m := { m with owed := m.owed ++ tag.toList }
    match m.phase with
    | .opened => hurry m
    -- it is asked for as soon as the app has read what it keeps
    | .starting => (m, [])
    -- nothing can be fetched without the passphrase: this device's credential is gone
    | .locked => answered false (m, [])
  | .overdue tag => ({ m with owed := m.owed.filter (· != tag) }, [])
  | .tapped id =>
    let m := { m with wanted := some id }
    if m.phase != .opened then (m, []) else if m.held.rows.contains id then seek (m, []) else hurry m
  | .menu id => match id with
    | "show" => (m, [.window])
    -- what needs the owner, where it can be put right
    | "status" =>
      let m := { m with mailboxes := false }
      if m.request.isSome then (m, [.window]) else
      if m.net == .signIn then ({ m with page := .none }, [.window])
      else if unsent m then ({ m with page := .none, atDrafts := true, look := none }, [.window])
      else ({ m with page := .settings }, [.window])
    | "lock" => if m.phase == .opened then ({ clean m with me := m.me, login := m.login }, (if m.papers.any (·.dirty) then [.keep (m.papers.filter (·.dirty))] else []) ++ [.lock]) else (m, [])
    | "login" => (m, [.atLogin (m.login != some true)])
    | "quit" => (m, [.quit])
    | _ => (m, [])
  | .test .. => (m, [])

/-! ## Choosing several (QCK-03) -/

/-- The row the keys act from: the open message, else the last one chosen. -/
def Model.current (m : Model) : Option String := m.open' <|> m.anchor

/-- The rows the list draws: its first `window`, as far as it was scrolled and paged. Only these are chosen (QCK-03). -/
def Model.drawn (m : Model) : Array (Row × Marks) := m.shown.extract 0 m.window

/-- The rows from this one to the end of the list, this one included; from the top when there is none; none when it is
not in the list (a message opened from elsewhere, or just snoozed out of it). -/
def fromHere (rows : Array (Row × Marks)) (id : Option String) : List String :=
  match id with
  | none => rows.toList.map (·.1.id)
  | some id => match rows.findIdx? (·.1.id == id) with
    | some i => (rows.extract i rows.size).toList.map (·.1.id)
    | none => []

/-- The rows between two, both included, in either order; only the second when the first is not in the list. -/
def between (rows : Array (Row × Marks)) (a b : String) : List String :=
  match rows.findIdx? (·.1.id == a), rows.findIdx? (·.1.id == b) with
  | some i, some j => (rows.extract (min i j) (max i j + 1)).toList.map (·.1.id)
  | none, some _ => [b]
  | _, none => []

/-- The chosen messages that are still in the list as it is drawn, in its order. -/
def Model.chosen (m : Model) : List String :=
  if m.picked.isEmpty then [] else (m.drawn.filter fun (r, _) => m.picked.contains r.id).toList.map (·.1.id)

/-- The chosen messages' senders, each once, in the list's order; never the owner's own sent mail. -/
def Model.chosenSenders (m : Model) : List (String × String) :=
  let (out, _) := m.chosen.foldl (init := (([] : List (String × String)), ({} : Std.HashSet String))) fun (out, seen) id =>
    match m.held.rows[id]? with
    | some r => match r.env with
      | some e => let a := Vault.fold e.sender.address
        if r.onlySent || a.isEmpty || seen.contains a then (out, seen) else (out ++ [(id, e.sender.address)], seen.insert a)
      | none => (out, seen)
    | none => (out, seen)
  out

/-- Of the chosen messages' senders, those that are lists this device knows: what "Unsubscribe from N" leaves. -/
def Model.chosenLists (m : Model) : List (String × String) :=
  let lists : Std.HashSet String := m.lists.foldl (fun s x => s.insert (Vault.fold x.sender)) {}
  m.chosenSenders.filter fun (_, a) => lists.contains (Vault.fold a)

def Model.letGo (m : Model) : Model := { m with picked := {}, anchor := none, selecting := false }

/-- What is said when an action changes none of the chosen: they stay chosen. -/
def noneApplies (n : Nat) : Act → String
  | .done => if n == 1 then "It is already done." else s!"All {n} are already done."
  | .undone => if n == 1 then "It is not done." else s!"None of the {n} is done."
  | .restore => if n == 1 then "It has not expired." else s!"None of the {n} has expired."
  | .expire => if n == 1 then "It cannot be expired: it is kept, or expired already." else s!"None of the {n} can be expired: they are kept, or expired already."
  | _ => "That changes none of them."

/-- One action on the chosen messages: what it changes goes as one action on many, with one Undo (QCK-03, BULK-04).
When it changes none of them, they stay chosen and it says why. -/
def pickedAct (m : Model) (a : Act) : Step :=
  let on := applies m a m.chosen
  if on.isEmpty then ({ m with error := noneApplies m.chosen.length a }, []) else startBulk m.letGo "" a on

def chooseStep (msg : Msg) (m : Model) : Step :=
  match msg with
  | .pick id => ({ m with picked := if m.picked.contains id then m.picked.erase id else m.picked.insert id, anchor := some id }, [])
  | .pickTo id => match m.anchor <|> m.open' with
    | some a => ({ m with picked := (between m.drawn a id).foldl (·.insert ·) m.picked, anchor := some id }, [])
    | none => ({ m with picked := m.picked.insert id, anchor := some id }, [])
  | .pickAll => ({ m with picked := m.drawn.foldl (fun s (r, _) => s.insert r.id) m.picked }, [])
  | .pickFromHere => ({ m with picked := (fromHere m.drawn m.current).foldl (·.insert ·) m.picked }, [])
  | .pickFrom id => ({ m with picked := (fromHere m.drawn (some id)).foldl (·.insert ·) m.picked, anchor := some id }, [])
  | .letGo => (m.letGo, [])
  | .selectMode => if m.selecting then (m.letGo, []) else ({ m with selecting := true }, [])
  | .pickedDone => pickedAct m .done
  | .pickedUndone => pickedAct m .undone
  | .pickedRestore => pickedAct m .restore
  -- Expire asks first, naming the number and the 7 days (BULK-05); what is chosen is let go once it is sure
  | .pickedExpire => match applies m .expire m.chosen with
    | [] => ({ m with error := noneApplies m.chosen.length .expire }, [])
    | on => ({ m with asking := some ("", .expire, on, []), askingLeave := [], ask := .bulk on.length "" }, [])
  | .pickedLeave => match m.chosenLists with
    | [] => (m, [])
    | picks => leaveVia m.letGo picks
  | .pickedEverything => match m.chosenSenders with
    | [] => (m, [])
    | [(_, a)] => findFrom m.letGo a
    | ss => findStart m.letGo (ss.map fun (_, a) => Vault.Bulk.Target.ofAddress a) s!"{ss.length} senders"
  | _ => (m, [])

/-! ## ⌘K (QCK-04) -/

def commandStep (msg : Msg) (m : Model) : Step :=
  let pinned := m.splits.map fun s => ({ label := s.line, words := ["go", "split"], go := .split s.id } : Entry)
  let typedNow (s : String) : Command := { typed := s, shown := filter m.zone s m.open'.isSome pinned }
  match msg with
  | .command => ({ m with command := some (typedNow "") }, [])
  | .commandText s => ({ m with command := m.command.map fun _ => typedNow s }, [])
  | .commandMove down => ({ m with command := m.command.map (·.move down) }, [])
  | .commandClose => ({ m with command := none }, [])
  | _ => (m, [])

/-- What a line of the bar stands for, as the message its button or key sends. -/
def Model.goes (m : Model) (g : Go) : List Msg :=
  let one := m.open'.toList
  let sender := ((m.open'.bind (m.held.rows[·]?)).bind (·.env)).map (·.sender.address)
  match g with
  | .done => one.map fun id => .act .done [id]
  | .expire => [.expireAsk one]
  | .everything => sender.toList.map Msg.findFrom
  | .snooze => [.snooze one]
  | .toread => [.act .toread one]
  | .keep => [.keep one]
  | .reply => [.answer false] | .replyAll => [.answer true] | .forward => [.pass]
  | .unsubscribe => [.leaveAsk]
  | .junk => [.report ((m.letter.map (·.label)).getD "" == "phishing") one]
  | .next => [.move true] | .previous => [.move false]
  | .compose => [.write] | .search => [.find] | .undo => [.undo]
  | .chooseAll => [.pickAll] | .chooseFromHere => [.pickFromHere] | .letGo => [.letGo]
  | .fetch => [.refresh] | .doneAll => [.sweepAsk]
  | .cut c => [.cutTo c] | .split id => [.openSplit id]
  | .place l => [.goTo l] | .drafts => [.drafts] | .bySender => [.groupInbox] | .lists => [.listsPage]
  | .rules => [.rulesPage] | .blocked => [.page .blocked] | .boxes => [.page .boxes] | .settings => [.settings]
  | .devices => [.page .devices]
  -- what the bar names is shown on the preview, never acted on from here (QCK-04)
  | .aim _ (.inl t) => match t with
    | .address a => [.findFrom a]
    | t => [.findAll [t] t.label]
  | .aim _ (.inr q) => [.findQuery q]

/-- Return or a click on a line: the bar closes, then the line does what it stands for. -/
def Model.commandMsgs (m : Model) (i : Option Nat) : List Msg :=
  match m.command with
  | none => []
  | some c => match c.shown[i.getD c.at']? with
    | some e => .commandClose :: m.goes e.go
    | none => []

/-- Looks for it, from the newest mail again; what was fetched for the last search is still here. -/
def look (m : Model) (l : Look) : Step :=
  let line := if l.junk && (l.asked.splitOn "in:junk").length == 1 then l.asked ++ " in:junk" else l.asked
  if (Vault.parse m.zone l.asked).isEmpty then (m, []) else
  ({ m with next := m.next + 1, look := some { l with token := m.next, running := true, ids := if l.want == 50 then #[] else l.ids, looked := 0, total := 0, oldest := none, whole := false }, error := "" },
   [.search m.gen m.next line m.zone m.now l.want])

/-- The box on the screen: Done all there is of that box alone (ACT-07). -/
def boxOf (m : Model) : Option String := match m.lst with | .box a => some a | _ => none

/-- "bulk" opens Everything from… for the row's sender. -/
def swipes : List String := ["snooze", "done", "toread", "keep", "expire", "nothing", "bulk"]
/-- What unsubscribing also does, in the order Settings offers it (UNS-08). -/
def afterLeaves : List String := ["done", "expire", "ask"]
/-- How long a sent message can be taken back, in seconds, as Settings offers it (SEND-10). -/
def undoTimes : List Nat := [5, 8, 10, 20, 30]
def expiries : List Nat := [30, 60, 90, 180, 365]

def step (msg : Msg) (m : Model) : Step :=
  -- while the app is at something that must not be done twice, only the mail can be looked at
  let idle (s : Step) : Step := if m.busy.isEmpty then s else (m, [])
  match msg with
  | .host h => onHost h m
  | .origin s => if m.fixedOrigin then (m, []) else ({ m with origin := s, error := "" }, [])
  | .passphrase s => ({ m with passphrase := s, error := "" }, [])
  | .unlock => idle <| if m.passphrase.isEmpty || m.origin.isEmpty || m.phase != .locked then (m, []) else
      ({ m with busy := "Unlocking", error := "" }, [.unlock m.gen m.origin m.passphrase m.me m.name])
  | .signIn => idle ({ m with busy := "Signing in", error := "" }, [.signIn m.origin])
  | .refresh => let m := if m.net == .signIn then { m with net := .ok } else m; reach "asked for" m
  | .openMailboxes => ({ m with mailboxes := true }, [])
  | .closeMailboxes => ({ m with mailboxes := false }, [])
  | .goTo l =>
    let (m, put) := putAway m.letGo
    let m := { m with lst := l, cut := none, mailboxes := false, atDrafts := false, look := none, window := 100, open' := none, letter := none, page := .none, wanted := none }
    (fun ((m', cs) : Step) => (m', put ++ cs)) <|
    -- what is in these lists may be older than the mail this device holds
    if (l.ascending || l == .expired || l == .toread || (match l with | .box _ => true | _ => false)) && m.net == .ok && !m.paging then ({ m with paging := true }, [.forget, .more m.gen l none]) else (m, [.forget])
  | .older =>
    if m.shown.size > m.window then ({ m with window := m.window + 100 }, [])
    else if m.lst.paged && (m.edges.lookup m.lst).isNone && m.net == .ok then
      if m.paging then (m, []) else ({ m with paging := true }, [.more m.gen m.lst none])
    else match m.edge m.lst with
      | some e => if m.paging then (m, []) else ({ m with paging := true }, [.more m.gen m.lst (some e)])
      | none => (m, [])
  | .select id => let (m, put) := putAway m; let (m, cs) := openMessage { m with wanted := none } id; (m, put ++ cs)
  | .move next => match m.beside next with
    | some (i, id) => openMessage { m with wanted := none, window := max m.window (i + 1) } id
    | none => (m, [])
  | .close => closeMessage m
  | .act a ids =>
    -- a snooze past the day a message expires is asked about, with Keep beside it (LIFE-07)
    doAct { m with snoozing := [], keeping := [], ask := .none } a ids
  | .undo => match m.leaving with
    | some p => edit m p
    | none => undo m
  | .checkAsk => ({ m with checked := !m.checked }, [])
  | .showEveryone => ({ m with everyone := !m.everyone }, [])
  | .moreAbout => ({ m with more := !m.more }, [])
  | .report phishing ids =>
    let (m', cs) := doAct m (.junk (if phishing then ids else []) !phishing) ids
    (m', cs ++ leaveReported m phishing ids)
  | .labelled => match m.labelled with
    | [] => (m, [])
    | ls => ({ m with ask := .toJunk ((ls.filter (·.2 == "phishing")).map (·.1)) (ls.map (·.1)) }, [])
  | .toJunk => match m.ask with
    | .toJunk ph ids => doAct { m with ask := .none } (.junk ph true) ids
    | _ => (m, [])
  | .notJunk ids =>
    -- the sender of proven mail kept out of Junk is someone the owner knows from now on (JUNK-10)
    let knows := match m.openRow, m.letter.bind (·.looks) with
      | some (r, e), some v => if ids.contains r.id && v.proven && !(m.knows e.sender.address) then [Cmd.rule m.gen e.sender.address (some "known")] else []
      | _, _ => []
    let (m, cs) := doAct m .notjunk ids
    (m, cs ++ knows)
  | .blockAsk sender => ({ m with ask := .block sender }, [])
  | .block => match m.ask with
    | .block sender =>
      let m := { m with ask := .none, busy := s!"Blocking {sender}" }
      let (m, cs) := match m.open' with | some id => doAct m (.junk [] true) [id] | none => (m, [])
      (m, cs ++ [.rule m.gen sender (some "block")])
    | _ => (m, [])
  | .unrule _ sender => idle ({ m with busy := "Saving" }, [.rule m.gen sender none])
  | .know sender => idle ({ m with busy := "Saving" }, [.rule m.gen sender (some "known")])
  | .seeCaught mark => idle ({ m with busy := "Asking the vault" }, [.caught m.gen mark])
  | .boxAsk a on => ({ m with ask := .box a on }, [])
  | .box => match m.ask with
    | .box a on => ({ m with ask := .none, busy := if on then s!"Setting {a} aside" else s!"Releasing {a}" }, [.setBox m.gen a on])
    | _ => (m, [])
  | .junkCheck on => idle ({ m with busy := "Saving" }, [.setPref m.gen (Json.mkObj [("junkCheck", on)])])
  | .junkAuto on => idle ({ m with busy := "Saving" }, [.setPref m.gen (Json.mkObj [("junkAuto", on)])])
  | .leaveListOf mark => idle <|
    -- its newest message, held here or asked of the vault
    match m.lists.find? (·.mark == mark) with
    | some l => if l.lastMsg.isEmpty then ({ m with error := "No message of it is known. Open one of its messages and tap Unsubscribe." }, []) else leaveVia m [(l.lastMsg, l.sender)]
    | none => (m, [])
  | .listsPage => ({ m with page := .lists, error := "" }, [])
  | .keepListOf mark => idle ({ m with lists := m.lists.map fun l => if l.mark == mark then { l with muted := true } else l }, [.keepList m.gen mark])
  | .leaveUnopened => idle <| leaveVia m ((suggestions m.lists).filterMap fun l => if l.lastMsg.isEmpty then none else some (l.lastMsg, l.sender))
  -- one tap, nothing asked (UNS-02)
  | .leaveAsk => leaveOne m
  | .leave => leaveOne m
  | .leaveMany ids => idle <|
    let wrote := written m
    ({ m with busy := "Looking for ways to unsubscribe", error := "" }, [.offers m.gen ((ids.take 200).filterMap fun i => (m.held.rows[i]?).map fun r => ({ r with marks := m.held.marks r }, around m wrote r))])
  | .leaveAllAsk => ({ m with ask := .leaveAll }, [])
  | .leaveAll => match m.ask with
    | .leaveAll => ({ m with ask := .none, leaving' := m.leaving'.map fun l => match l.offer.way with | .oneClick _ => { l with result := "Asking" } | _ => l }, [.leaveLists (m.away (m.leaving'.filter fun l => match l.offer.way with | .oneClick _ => true | _ => false))])
    | _ => (m, [])
  | .meet a => meet m a
  | .addToCalendar => match m.letter.bind (·.meeting) with | some mt => (m, [.addEvent mt]) | none => (m, [])
  | .openOther id => openMessage m id
  | .find => let (m, cs) := putAway m.letGo
    ({ m with look := some (m.look.getD { junk := m.lst == .junk }), atDrafts := false, mailboxes := false, open' := none, letter := none, page := .none, error := "" }, cs ++ [.forget])
  | .findText s => ({ m with look := m.look.map ({ · with typed := s }), error := "" }, [])
  | .findNow => match m.look with
    -- other words typed into a split are a search of their own (SPL-04)
    | some l => look m { l with asked := l.typed, want := 50, window := 100, bar := none, split := if l.typed == l.asked then l.split else none }
    | none => (m, [])
  | .findMore => match m.look with
    | some l => look m { l with want := l.want + 100 }
    | none => (m, [])
  | .findEnd => ({ m.letGo with look := none, open' := none, letter := none, error := "" }, [.forget])
  | .drafts => let (m, cs) := putAway m.letGo; tidy ({ m with atDrafts := true, look := none, mailboxes := false, open' := none, letter := none, page := .none, stale := true }, cs ++ [.forget])
  | .write => let (m, cs) := putAway m; let (m, cs') := begin' m { sender := m.from' m.first }; (m, cs ++ cs')
  | .answer all => match answered? m with
    | none => (m, [])
    | some (r, a) =>
      let (sender, note) := answering m.senders m.prefs.sender m.held r
      let note := if (r.env.map (·.auto)).getD false then (if note.isEmpty then "" else note ++ " ") ++ "This came from an automatic sender: an answer may not be read." else note
      let left := (r.env.map (·.more)).getD 0
      let note := if all && left > 0 then (if note.isEmpty then "" else note ++ " ") ++ s!"It went to {left} more people than are named here." else note
      begin' m { reply a all (fun x => m.senders.mine x || r.addresses.any (sameAddress x)) (m.from' sender) with note }
  | .pass => match answered? m with
    | none => (m, [])
    | some (r, a) =>
      let (m, cs) := begin' m (forward a (m.from' (answering m.senders m.prefs.sender m.held r).1))
      let files := ((r.env.map (·.attachments)).getD []).zipIdx.map fun (a, i) => (i, a)
      match m.editing with
      | some (id, some d) => if files.isEmpty then (m, cs) else ({ m with busy := "Fetching its files" }, cs ++ [.carry m.gen id r.id d files])
      | _ => (m, cs)
  | .edit id => match m.paper id with
    | none => (m, [])
    | some p => match p.fate with
      | .draft | .leaving .. => let (m, cs) := putAway m; let (m, cs') := edit m p; (m, cs ++ cs')
      | .unknown _ => ({ m with ask := .unsure id }, [])
      | .asked _ => (m, [])
  | .type part s =>
    let (m, cs) := change m fun d => match part with
      | .to => { d with to := s } | .cc => { d with cc := s } | .bcc => { d with bcc := s } | .subject => { d with subject := s } | .text => { d with text := s }
      | .name => if m.other then { d with sender := { d.sender with address := s.trimAscii.toString } } else { d with sender := { d.sender with name := s } }
    ({ m with part, error := "" }, cs)
  | .choose who => change { m with error := "" } (now := true) fun d => match m.part with
      | .cc => { d with cc := completed d.cc who } | .bcc => { d with bcc := completed d.bcc who } | _ => { d with to := completed d.to who }
  | .lines => ({ m with lines := !m.lines }, [])
  | .from' a => change { m with other := false } (now := true) fun d => { d with sender := { m.from' a with name := if d.sender.name.isEmpty then (m.from' a).name else d.sender.name }, note := "" }
  | .otherFrom => ({ m with other := !m.other }, [])
  | .makeDefault => match m.editing.bind (m.paper ·.1) with
    | some p => idle ({ m with busy := "Saving" }, [.setPref m.gen (Json.mkObj [("sender", p.draft.sender.address)])])
    | none => (m, [])
  | .attach photos => idle <| match m.editing.bind (m.paper ·.1) with
    | some p => match p.draft.room 0 with
      | some w => ({ m with error := w }, [])
      | none => ({ m with busy := if photos then "Choosing pictures" else "Choosing files", error := "" }, [.pick photos p.id p.draft])
    | none => (m, [])
  | .unfile i => change { m with error := "" } (now := true) fun d => { d with files := d.files.take i ++ d.files.drop (i + 1) }
  | .put => putAway m
  | .send => idle (send m)
  | .discardAsk => match m.editing with
    | some (id, began) => match m.paper id with
      | some p => if p.version == 0 && began.any p.draft.untouched then throwAway m id else ({ m with ask := .discard id }, [])
      | none => (m, [])
    | none => (m, [])
  | .discard => match m.ask with | .discard id => throwAway { m with ask := .none } id | _ => (m, [])
  | .wasSent => match m.ask with
    | .unsure id => match m.paper id with
      | some { fate := .unknown s, .. } => ({ m with ask := .none, busy := "Saving" }, [.say m.gen id s true])
      | _ => ({ m with ask := .none }, [])
    | _ => (m, [])
  | .againAsk => match m.ask with | .unsure id => ({ m with ask := .again id }, []) | _ => (m, [])
  | .again => match m.ask with
    | .again id => match m.paper id with
      | some { fate := .unknown s, .. } => ({ m with ask := .none, busy := "Saving" }, [.say m.gen id s false])
      | _ => ({ m with ask := .none }, [])
    | _ => (m, [])
  | .snooze ids => ({ m with snoozing := ids, days := 1, hour := 8, times := [] }, [.times m.now m.zone])
  | .closeSnooze => ({ m with snoozing := [] }, [])
  | .snoozeAt til =>
    let ids := m.snoozing
    let m := { m with snoozing := [] }
    match ids with
    | [id] => match (m.held.rows[id]?).bind (fun r => (m.held.marks r).expires) with
      | some e => if e ≤ til then ({ m with ask := .late id til }, []) else doAct m (.snooze til) ids
      | none => doAct m (.snooze til) ids
    | _ => doAct m (.snooze til) ids
  | .days n => ({ m with days := min 1825 (max 1 n) }, [])
  | .hour n => ({ m with hour := min 23 n }, [])
  | .keep ids => ({ m with keeping := ids, thenSnooze := none }, [])
  | .keepToSnooze => match m.ask with
    | .late id til => ({ m with ask := .none, keeping := [id], thenSnooze := some til }, [])
    | _ => (m, [])
  | .closeKeep => ({ m with keeping := [], thenSnooze := none }, [])
  | .keepFor d =>
    let (m', cs) := doAct { m with keeping := [], thenSnooze := none } (.keep (d.map fun d => m.now + d * DAY)) m.keeping
    match m.thenSnooze with
    | some til => let (m', cs') := doAct m' (.snooze til) m.keeping; (m', cs ++ cs')
    | none => (m', cs)
  | .sweepAsk => idle <|
    -- a split is done from the preview, which shows what it would take (SPL-02)
    if let some s := m.look.bind fun l => l.split.bind fun _ => m.splitOf l then findQuery m s.query else
    if m.look.isNone && m.cutNow.isSome then cutAll m else
    -- it is counted at the vault, so it needs one (OFF-04); and what waits must be there before the count is right
    if m.net != .ok || !m.held.ops.isEmpty then ({ m with error := "Done all needs a connection: the vault counts the Inbox first." }, []) else
    ({ m with busy := "Counting the list", error := "" }, [.sweepCount m.gen m.held.seq (boxOf m)])
  | .sweep => match m.ask with
    | .sweep n _ => if n == 0 then ({ m with ask := .none }, []) else
      let id := s!"{m.nonce}-{m.next}"
      ({ m with ask := .none, next := m.next + 1, busy := s!"Marking {n} done" }, [.sweep m.gen id m.held.seq n (boxOf m)])
    | _ => (m, [])
  | .dismiss => ({ m with ask := .none, asking := none, askingLeave := [] }, [])
  | .bulk target a ids spare =>
    -- Expire asks first, naming the number and the 7 days (BULK-05)
    if a == .expire then ({ m with asking := some (target, a, ids, spare), askingLeave := [], ask := .bulk (Std.HashSet.ofList ids).size target }, [])
    else startBulk m target a ids spare
  | .bulkSure => bulkSure m.letGo
  | .bulkUndo id => undoSettled m id
  | .bulkDismiss id => match m.held.bulks.find? (·.id == id) with
    | some b => let b := { b with dismissed := true }; ({ m with held := m.held.setBulk b }, [.persist [b.atLine]])
    | none => (m, [])
  | .bulkRestoreAsk => ({ m with ask := .restoreAll (m.count .expired) }, [])
  | .bulkRestore => match m.ask with
    | .restoreAll _ => idle <|
      if m.net != .ok then ({ m with ask := .none, error := "Restore all needs a connection: the vault names what expired." }, [])
      else ({ m with ask := .none, busy := "Finding what expired", error := "" }, [.everyId m.gen .expired "restore"])
    | _ => (m, [])
  | .findAll .. | .findFrom _ | .findLists _ | .findWider | .findInclude _ | .findSender .. | .findGo _ | .findClose
  | .groupInbox | .groupDone _ | .groupLeave _ | .bySenderMode _ | .regroup | .boxAll _ | .findResults | .lookWindow | .findMoreSenders | .lookAll | .findFromNow _ | .findBlock _ => findStep msg m
  | .rulesPage | .showRuled _ | .moreRuled | .returnRuleAsk .. | .removeRuleAsk .. | .ruleSure | .listPageOf _ | .writeAgain _ | .leaveThen _ => ruleStep msg m
  | .pick _ | .pickTo _ | .pickAll | .pickFromHere | .pickFrom _ | .letGo | .selectMode | .pickedDone | .pickedUndone | .pickedRestore | .pickedExpire | .pickedLeave
  | .pickedEverything => chooseStep msg m
  | .command | .commandText _ | .commandMove _ | .commandClose => commandStep msg m
  | .cutAll => idle (cutAll m)
  | .pinSplit => idle (pinSplit m)
  | .unpinSplit id => idle (unpinSplit m id)
  -- handled in `stepOne`, by the steps they begin with
  | .cutTo _ | .openSplit _ => (m, [])
  -- handled in `stepAll`, as the messages they stand for
  | .commandRun | .commandPick _ => (m, [])
  | .findQuery q => if bulkable m.zone q then findQuery m q else (m, [])
  | .letters on => ({ m with letters := on }, [.letters on])
  | .afterLeave i => idle <| match afterLeaves[i]? with
    | some s => ({ m with busy := "Saving" }, [.setPref m.gen (Json.mkObj [("afterLeave", s)])])
    | none => (m, [])
  | .undoFor i => idle <| match undoTimes[i]? with
    | some n => ({ m with busy := "Saving" }, [.setPref m.gen (Json.mkObj [("undoSeconds", n)])])
    | none => (m, [])
  | .sendDone on => idle ({ m with busy := "Saving" }, [.setPref m.gen (Json.mkObj [("sendDone", on)])])
  | .gmailTrash on => idle ({ m with busy := "Saving" }, [.setPref m.gen (Json.mkObj [("gmailTrash", on)])])
  | .expireAsk ids => ({ m with ask := .expire ids }, [])
  | .asText => ({ m with asText := !m.asText }, [])
  | .images => ({ m with remote := true }, [])
  -- in what reads as phishing it is asked once more, naming where it goes (LST-12)
  | .link url => ({ m with ask := .link url !((m.letter.bind (·.looks)).any Vault.Junk.asksAgain) }, [])
  | .openLink => match m.ask with
    | .link u true => ({ m with ask := .none }, [.open' u])
    | .link u false => ({ m with ask := .link u true }, [])
    | _ => (m, [])
  | .copyLink => match m.ask with | .link u _ => ({ m with ask := .none }, [.copy u]) | _ => (m, [])
  | .save i => idle <| match m.open', (m.open'.bind (m.held.rows[·]?)).bind (·.env) with
    | some id, some e => match e.attachments[i]? with
      | some a => ({ m with busy := s!"Saving {a.name}", error := "", saved := none }, [.save m.gen id i a.name])
      | none => (m, [])
    | _, _ => (m, [])
  | .original => idle <| match m.open' with
    | some id => ({ m with busy := "Fetching the original", error := "", saved := none }, [.save m.gen id 100000 "message.eml"])
    | none => (m, [])
  | .page .none => ({ m with page := .none, leaving' := [], error := "" }, [])
  | .settings => ({ m with page := .settings, error := "" }, [.health m.gen, .gmail m.gen] ++ if m.notices then [.seeNotices] else [])
  | .page p => ({ m with page := p, error := "" }, if p == .devices then [.devices m.gen] else [])
  | .did id name => ({ m with page := .did, whose := name, deeds := none, error := "" }, [.did m.gen id])
  | .lock => ({ clean m with me := m.me }, (if m.papers.any (·.dirty) then [.keep (m.papers.filter (·.dirty))] else []) ++ [.lock])
  | .signOutAsk => ({ m with ask := .signOut }, [])
  -- signing out wipes this device's folder, its `no-letters` with it: the letters are on again (QCK-01)
  | .signOut => ({ clean m with me := "", notices := false, unshown := false, letters := true }, [.signOut m.me (m.net == .ok)])
  | .atLogin on => ({ m with ask := .none }, [.atLogin on])
  | .tellMe on => idle ({ m with busy := if on then "Turning notifications on" else "Turning notifications off", error := "" }, [.tellMe m.gen on])
  | .askAllow ten => match m.request with
    | some a =>
      -- not before the model has answered, or was found to have no answer (CLI-22)
      if a.going || a.verdict.isEmpty then (m, [])
      -- a description a model says does not fit: once more, in other words (CLI-24)
      else if a.verdict == "differs" && !a.sure then ({ m with request := some { a with sure := true } }, [])
      else ({ m with request := some { a with going := true }, error := "" }, [.allow m.gen a true (ten && !a.changes)])
    | none => (m, [])
  | .askDeny => match m.request with
    | some a => if a.going then (m, []) else ({ m with request := none }, [.deny m.gen a.id (if a.verdict.isEmpty then "none" else a.verdict), .asks m.gen])
    | none => (m, [])
  | .endTrust => ({ m with trusted := none }, [])
  | .revokeAsk id name => ({ m with ask := .revoke id name }, [])
  | .revoke => match m.ask with
    | .revoke id name => ({ m with ask := .none, busy := s!"Removing {name}" }, [.revoke m.gen id name])
    | _ => (m, [])
  | .sender a => idle ({ m with busy := "Saving" }, [.setPref m.gen (Json.mkObj [("sender", a)])])
  | .swipe left i => idle <| match swipes[i]? with
    | some s => ({ m with busy := "Saving" }, [.setPref m.gen (Json.mkObj [(if left then "swipeLeft" else "swipeRight", s)])])
    | none => (m, [])
  | .archive on => idle ({ m with busy := "Saving" }, [.setPref m.gen (Json.mkObj [("gmailArchive", on)])])
  | .arrive on => idle ({ m with busy := "Saving" }, [.setPref m.gen (Json.mkObj [("gmailArrive", on)])])
  | .expiry i => idle <| match expiries[i]? with
    | some n => ({ m with busy := "Saving" }, [.setPref m.gen (Json.mkObj [("expiryDays", n)])])
    | none => (m, [])

/-- What a test of a Debug build may do, said by name: what a person would tap. -/
def tested (what arg : String) (m : Model) : List Msg :=
  let first := (m.shown[0]?).map (·.1.id)
  match what with
  | "unlock" => [.passphrase arg, .unlock]
  | "open" => (first.map Msg.select).toList
  | "done" => (first.map fun i => Msg.act .done [i]).toList
  | "undo" => [.undo]
  | "settings" => [.settings]
  | "list" => [.page .none]
  | "lock" => [.lock]
  | "dismiss" => [.dismiss]
  | "sign-out" => [.signOut]
  -- as when Cloudflare Access wants the owner again, which no local vault does
  | "signed-out" => [.host (.failed m.gen "sync" "sign-in" "")]
  | _ => []

/-- What only the owner can put right, in a few words (WORK-02). Having no connection is not one: it mends itself. -/
def needsOwner (m : Model) : Option String :=
  if m.phase != .opened then none
  else if m.request.any (!·.going) then some "An assistant is asking"
  else if m.net == .signIn then some "Sign in again"
  else if (m.gmail.getD []).any (·.lapsed) then some "Gmail must be connected again"
  else if unsent m then some "A message was not sent"
  else if ((m.health.map (·.needs)).getD []).any (·.what != "sends") then some "Look at Health in Settings"
  else none

/-- The menu bar's icon in words: never a sender, a subject or a word of mail (WORK-02). -/
def barStatus (m : Model) : String :=
  match m.phase with
  | .starting => "Opening"
  | .locked => "Locked"
  | .opened => if let some what := needsOwner m then what else if m.net == .offline then "No connection"
    else if m.fetching || m.syncing || m.sending.isSome || m.posting.isSome then "Working" else "Up to date"

/-- What the screen needs of all the mail, worked out once for a step that changed it, and not at all for the others. -/
def keepReady (was m : Model) : Model :=
  if m.phase != .opened then { m with listed := none, circle := none } else
  let m := { m with listed := some (InOrder.next m.listed m.held m.lst (m.edge m.lst) m.now) }
  let m := m.recut
  let stale := match m.circle with
    | some c => c.senders != m.senders || (was.syncing && !m.syncing && c.ver != m.held.ver)
    | none => true
  let m := if stale then { m with circle := some { ver := m.held.ver, senders := m.senders, recent := recent m.senders m.held } } else m
  -- what is chosen is only what the list still draws: a row that left it (done elsewhere, a refresh) is no longer chosen
  let m := if m.picked.isEmpty then m else
    let still := m.chosen
    if still.length == m.picked.size then m else { m with picked := Std.HashSet.ofList still }
  m.rebar

/-- One message's step. A split begins as another place does: the Inbox, or Search. -/
def stepOne (msg : Msg) (m : Model) : Step :=
  match msg with
  | .cutTo c => let (m, cs) := step (.goTo .inbox) m; ({ m with cut := some c }, cs)
  | .openSplit id => match m.splits.find? (·.id == id) with
    | none => (m, [])
    | some s =>
      let (m, cs) := step .find { m with lst := .inbox, cut := none, look := none }
      let (m, cs') := look m { typed := s.query, asked := s.query, split := some id }
      (m, cs ++ cs')
  | _ => step msg m

/-- A step, and on a Mac the menu bar told when what it says has changed. -/
def stepAll (msg : Msg) (m : Model) : Step :=
  let (m', cs) := match msg with
    | .host (.test what arg) => (tested what arg m).foldl (fun (m, cs) x => let (m', c) := stepOne x m; (m', cs ++ c)) (m, [])
    | .commandRun => (m.commandMsgs none).foldl (fun (m, cs) x => let (m', c) := stepOne x m; (m', cs ++ c)) (m, [])
    | .commandPick i => (m.commandMsgs (some i)).foldl (fun (m, cs) x => let (m', c) := stepOne x m; (m', cs ++ c)) (m, [])
    | _ => stepOne msg m
  let m' := keepReady m m'
  let s := barStatus m' ++ (match m'.login with | some true => " +" | some false => " -" | none => "")
  if m'.idiom == "mac" && s != m'.bar then ({ m' with bar := s }, cs ++ [.bar (barStatus m') (needsOwner m').isSome (m'.phase != .opened) m'.login]) else (m', cs)

end MV
