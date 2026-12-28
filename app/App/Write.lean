import App.Model

/-! # Writing: each step of the editor, the drafts, and a message's way out

One request at a time (`posting`): the vault's own list when it changed, then what was sent, then what was changed. -/

namespace MV
open Lean Vault

def hex16 (n : Nat) : String := let s := String.ofList (Nat.toDigits 16 n); "".pushn '0' (16 - s.length) ++ s
/-- An id nobody has: this launch's random letters, and a count. -/
def Model.fresh (m : Model) (n : Nat := 0) : String := m.nonce ++ hex16 (m.next + n)

def Model.paper (m : Model) (id : String) : Option Paper := m.papers.find? (·.id == id)
def Model.setPaper (m : Model) (p : Paper) : Model := { m with papers := if m.papers.any (·.id == p.id) then m.papers.map fun q => if q.id == p.id then p else q else p :: m.papers }

/-- The one that can still be taken back. -/
def Model.leaving (m : Model) : Option Paper := m.papers.find? fun p => match p.fate with | .leaving _ due => !due | _ => false

/-- What goes to the vault next about drafts. -/
def tidy (s : Step) : Step :=
  let (m, cs) := s
  if m.phase != .opened || m.net != .ok || m.posting.isSome || m.fetching then s else
  -- the list first: a change that the vault refused is made from what it has now, or it would be refused for ever
  if m.stale then ({ m with posting := some "", stale := false }, cs ++ [.drafts m.gen]) else
  let out := m.papers.find? fun p => match p.fate with | .leaving _ due => due | .asked _ => true | _ => false
  match out with
  | some p =>
    let sending := match p.fate with | .leaving s _ | .asked s | .unknown s => s | .draft => ""
    -- what was written last goes first; nothing was asked yet, so offline it can still be taken back
    if p.dirty && (match p.fate with | .leaving .. => true | _ => false) then
      let p := { p with tried := some p.draft }
      ({ m.setPaper p with posting := some p.id }, cs ++ [.post m.gen p])
    else
      let p := { p with fate := .asked sending }
      ({ m.setPaper p with posting := some p.id }, cs ++ [.keep [p], .deliver m.gen p sending])
  | none =>
  match m.dropped with
  | (id, v) :: _ => ({ m with posting := some id }, cs ++ [.drop m.gen id v])
  | [] =>
  match m.papers.find? fun p => p.dirty && p.fate == .draft with
  | some p =>
    let p := { p with tried := some p.draft }
    ({ m.setPaper p with posting := some p.id }, cs ++ [.post m.gen p])
  | none => s

/-- A change to the draft in the editor. It goes to disk when nothing is typed for a second, and after twenty letters anyway. -/
def change (m : Model) (f : Draft → Draft) (now : Bool := false) : Step :=
  match m.editing.bind (m.paper ·.1) with
  | none => (m, [])
  | some p =>
    let d := f p.draft
    if d == p.draft then (m, []) else
    let p := { p with draft := d, edits := p.edits + 1, changed := m.now, why := "" }
    (m.setPaper p, (if now || p.edits % 20 == 0 then [.keep [p]] else []) ++ [.settle p.id p.edits])

def edit (m : Model) (p : Paper) : Step :=
  let p := match p.fate with | .leaving .. => { p with fate := .draft } | _ => p
  ({ m.setPaper p with editing := some (p.id, none), error := "", lines := !(p.draft.cc ++ p.draft.bcc).isEmpty, other := false, part := .to, known := acquaintances m.senders m.held, page := .none, mailboxes := false }, [.keep [p]])

def begin' (m : Model) (d : Draft) : Step :=
  let p : Paper := { id := m.fresh, draft := d, changed := m.now }
  let m := { m with next := m.next + 1 }
  ({ m.setPaper p with editing := some (p.id, some d), error := "", lines := !(d.cc ++ d.bcc).isEmpty, other := false, part := .to, known := acquaintances m.senders m.held, page := .none, mailboxes := false }, [])

/-- The default, or the first address that can send. -/
def Model.offers (m : Model) (also : List String := []) : List String :=
  let recent := match m.circle with | some c => if c.senders == m.senders then c.recent else MV.recent m.senders m.held | none => MV.recent m.senders m.held
  offered m.senders m.prefs.sender recent also
def Model.first (m : Model) : String := m.offers.headD ""
def Model.from' (m : Model) (address : String) : Mailbox := ⟨nameFor m.held address, address⟩

/-- What an answer to the open message needs of it. `none`: it is not open yet. -/
def answered? (m : Model) : Option (Row × Answered) := do
  let r ← m.held.rows[← m.open']?
  let e ← r.env
  let l ← m.letter
  let t := civil m.zone r.arrived
  return (r, { id := r.id, sender := e.sender.box, replyTo := e.replyTo.map (·.box), to := e.to.map (·.box), cc := e.cc.map (·.box), subject := e.subject, messageId := e.messageId
               references := e.references, date := s!"{t.date} {t.year} at {t.clock}", text := l.text })

/-- It is on its way: the editor closes, and for the seconds the owner chose it can be taken back (SEND-10). -/
def send (m : Model) : Step :=
  match m.editing.bind (m.paper ·.1) with
  | none => (m, [])
  | some p =>
    match p.draft.wrong with
    | some w => ({ m with error := w }, [])
    | none =>
      if !m.senders.can p.draft.sender.address then ({ m with error := s!"{p.draft.sender.address} cannot send. Choose another address under From." }, []) else
      let sending := m.fresh
      let p := { p with fate := .leaving sending false, why := "", changed := m.now }
      -- one at a time can be taken back: the one before goes now
      let m := { m with papers := m.papers.map fun (q : Paper) => match q.fate with | .leaving s false => { q with fate := .leaving s true } | _ => q }
      tidy ({ m.setPaper p with next := m.next + 1, editing := none, error := "", undoable := none }, [.keep [p], .leave sending m.undoSeconds])

def due (m : Model) (sending : Option String) : Step :=
  let on (p : Paper) : Bool := match p.fate with | .leaving s false => sending.all (· == s) | _ => false
  let ps := (m.papers.filter on).map fun p => { p with fate := match p.fate with | .leaving s _ => .leaving s true | f => f }
  tidy (ps.foldl Model.setPaper m, [])

/-- Away from the editor: what was written stays, and one that nobody wrote in is nothing (SEND-15). -/
def putAway (m : Model) : Step :=
  match m.editing with
  | none => (m, [])
  | some (id, began) =>
    let m := { m with editing := none, error := "" }
    match m.paper id with
    | none => (m, [])
    | some p =>
      if p.version == 0 && began.any p.draft.untouched then ({ m with papers := m.papers.filter (·.id != id) }, [.toss [p]])
      else tidy (m, if p.dirty then [.keep [p]] else [])

def throwAway (m : Model) (id : String) : Step :=
  match m.paper id with
  | none => (m, [])
  | some p =>
    let m := { m with papers := m.papers.filter (·.id != id), editing := if (m.editing.map (·.1)) == some id then none else m.editing, error := ""
                      dropped := if p.version == 0 then m.dropped else m.dropped ++ [(id, p.version)] }
    tidy (m, [.toss [p], .keepDropped m.dropped])

/-! ## The vault's answers -/

def onDrafts (m : Model) (ts : List Theirs) : Step :=
  let g := merge m.papers (ts.filter fun t => !m.dropped.any (·.1 == t.id)) (fun n => m.fresh n)
  -- an editor goes on with its own text, whatever its draft is called now; one whose draft is gone closes
  let editing := m.editing.bind fun (id, b) =>
    let id := (g.moved.lookup id).getD id
    if g.papers.any fun p => p.id == id && p.fate == .draft then some (id, b) else none
  let gone := g.gone
  let m := { m with posting := none, papers := g.papers, next := m.next + g.moved.length, editing, error := if g.said.isEmpty then m.error else g.said }
  tidy (m, (if g.put.isEmpty then [] else [.keep g.put]) ++ (if gone.isEmpty then [] else [.toss gone]))

def onSent (m : Model) (id sending state code : String) : Step :=
  let m := { m with posting := none }
  match m.paper id with
  | none => tidy (m, [])
  | some p =>
    let whom := match (people p.draft.to).toOption.getD [] with | x :: _ => if x.name.isEmpty then x.address else x.name | [] => "somebody"
    match state with
    | "sent" =>
      let m := { m with papers := m.papers.filter (·.id != id) }
      -- "Send and mark done": what it answers, only now that it was sent, with an Undo of its own (SEND-19)
      let (m, cs) := match p.draft.answers, p.draft.calendar with
        | some of, none =>
          if !m.prefs.sendDone then (m, [])
          -- while something else is written, nothing moves behind the editor
          else if m.editing.isSome then (if (applies m .done [of]).isEmpty then (m, []) else perform m (.act .done [of]) (some s!"{Act.done.word}: {m.subject of}"))
          else doAct m .done [of]
        | _, _ => (m, [])
      tidy (m, .toss [p] :: cs)
    -- still on its way there: asked again by the next turn of the clock
    | "sending" => (m.setPaper { p with fate := .asked sending }, [])
    | "unknown" =>
      let p := { p with fate := .unknown sending }
      tidy ({ m.setPaper p with error := s!"Nobody knows whether the message to {whom} was sent. It is in Drafts." }, [.keep [p]])
    | _ =>
      let p := { p with fate := .draft, why := whyNot code }
      -- the vault has made a new version of it, which the list says
      tidy ({ m.setPaper p with stale := true, error := if code == "again" then "" else s!"The message to {whom} was not sent. {p.why} It is in Drafts." }, [.keep [p]])

end MV
