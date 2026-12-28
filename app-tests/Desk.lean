import App.View

/-! # Drafts on two devices and a vault, with everything that can be lost being lost

A vault in a few lines, with the rules of src/send; two devices that are the app's own steps; and chance, the same each
time. Nothing typed may be lost, and nothing sent twice (SEND-03, SEND-04, SEND-11). -/

namespace DeskTest
open MV Vault

structure Kept where
  id : String
  version : Nat
  draft : Draft
  sending : Bool := false
  gone : Bool := false
  deriving Inhabited

structure V where
  ds : List Kept := []
  /-- Each sending, its draft, and what came of it. -/
  sends : List (String × String × String) := []
  /-- What left, as often as it left. -/
  left : List (String × Draft) := []
  deriving Inhabited

structure Dev where
  m : Model
  disk : List Paper := []
  dropped : List (String × Nat) := []
  todo : List Cmd := []
  deriving Inhabited

structure W where
  v : V := {}
  a : Dev
  b : Dev
  r : Nat := 7
  typed : List String := []
  thrown : List String := []
  deriving Inhabited

abbrev Sim := StateM W

def roll (n : Nat) : Sim Nat := modifyGet fun w => let r := (w.r * 1103515245 + 12345) % 2147483648; ((r / 65536) % n, { w with r })

def tell (d : Dev) (msg : Msg) : Dev := let (m, cs) := step msg d.m; { d with m, todo := d.todo ++ cs }

def V.put (v : V) (id : String) (f : Kept → Kept) : V := { v with ds := v.ds.map fun x => if x.id == id then f x else x }

def V.save (v : V) (id : String) (was : Nat) (d : Draft) : V × Except String Nat :=
  match v.ds.find? (·.id == id) with
  | none => if was == 0 then ({ v with ds := v.ds ++ [{ id, version := 1, draft := d }] }, .ok 1) else (v, .error "unknown")
  | some k =>
    if k.gone then (v, .error "gone") else if k.sending || k.version != was then (v, .error "changed")
    else (v.put id fun x => { x with version := was + 1, draft := d }, .ok (was + 1))

/-- `how`: what Cloudflare makes of it. -/
def V.send (v : V) (id : String) (was : Nat) (sending : String) (d : Draft) (how : String) : V × Except String String :=
  match v.sends.lookup sending with
  | some (_, st) => (v, .ok st)
  | none => match v.ds.find? (·.id == id) with
    | none => (v, .error "unknown")
    | some k => if k.gone || k.sending then (v, .error "already") else if k.version != was then (v, .error "changed") else
      let v := { v with sends := (sending, id, how) :: v.sends }
      let out := { v with left := (sending, d) :: v.left }
      match how with
      | "sent" => (out.put id fun x => { x with gone := true }, .ok how)
      | "refused" => (v.put id fun x => { x with version := x.version + 1 }, .ok how)
      -- it left, and nobody heard
      | _ => (out.put id fun x => { x with sending := true }, .ok how)

def V.list (v : V) : List Theirs :=
  (v.ds.filter (!·.gone)).map fun k =>
    let send := (v.sends.find? (·.2.1 == k.id)).bind fun (s, _, st) => if st == "sent" then none else some (s, st, "")
    { id := k.id, sending := k.sending, version := k.version, changed := 1, draft := some k.draft, send }

/-- One command of a device's. `bad`: requests may be lost, and answers. -/
def run (d : Dev) (c : Cmd) (bad : Bool) : Sim Dev := do
  let lost ← if bad then roll 5 else pure 4
  let no (what : String) : Dev := tell d (.host (.failed d.m.gen what "no-connection" ""))
  let answer (what : String) (f : V → V × Except String Host) : Sim Dev := do
    if lost == 0 then return no what
    let (v, r) := f (← get).v
    modify ({ · with v })
    if lost == 1 then return no what
    return match r with | .ok h => tell d (.host h) | .error e => tell d (.host (.failed d.m.gen what e ""))
  match c with
  | .keep ps => return { d with disk := ps ++ d.disk.filter fun q => !ps.any (·.id == q.id) }
  | .toss ps => return { d with disk := d.disk.filter fun q => !ps.any (·.id == q.id) }
  | .keepDropped ds => return { d with dropped := ds }
  | .settle id n => return tell d (.host (.settled id n))
  | .leave s _ => return tell d (.host (.due s))
  | .again g n _ => return tell d (.host (.again g n))
  | .drafts g => answer "drafts" fun v => (v, .ok (.drafts g v.list))
  | .post g p => answer "post" fun v => let (v, r) := v.save p.id p.version p.draft; (v, r.map (.posted g p.id p.edits))
  | .drop g id n => answer "drop" fun v => match v.ds.find? (·.id == id) with
      | some k => if k.gone then (v, .ok (.dropped g id)) else if k.version != n || k.sending then (v, .error "changed")
        else ({ v with ds := v.ds.map fun x => if x.id == id then { x with gone := true } else x }, .ok (.dropped g id))
      | none => (v, .error "unknown")
  | .deliver g p s => do
      let n ← roll 4
      let how := if bad then #["sent", "sent", "refused", "unknown"][n]! else "sent"
      answer "deliver" fun v => let (v, r) := v.send p.id p.version s p.draft how; (v, r.map fun st => .sent g p.id s st "")
  | .say g id s was => answer "say" fun v =>
      let ds := v.ds.map fun x => if x.id == id then (if was then { x with gone := true } else { x with sending := false, version := x.version + 1 }) else x
      let st := if was then "sent" else "refused"
      ({ v with ds, sends := v.sends.map fun (a, b, c) => if a == s then (a, b, st) else (a, b, c) }, .ok (.sent g id s st "again"))
  | _ => return d

def T : Nat := 1797336000000
def me : Senders := { domains := ["mine.example"] }
def begun (nonce : String) (disk : List Paper := []) (dropped : List (String × Nat) := []) : Dev :=
  let m : Model := { phase := .opened, nonce, held := { seq := 9 }, prefs := { sender := "me@mine.example" } }
  -- as it is read from disk again: what was changed is known only to be changed
  tell { m, disk, dropped } (.host (.desk (disk.map fun p => { p with edits := if p.dirty then 1 else 0, saved := 0, tried := none }) dropped me))

def get' (one : Bool) : Sim Dev := do
  let w ← get
  return if one then w.a else w.b
def put' (one : Bool) (d : Dev) : Sim Unit := modify fun w => if one then { w with a := d } else { w with b := d }

/-- A device does what it has to do, until nothing is left or it was enough. -/
def work (one : Bool) (bad : Bool) (most : Nat) : Sim Unit := do
  for _ in [0:most] do
    let d ← get' one
    match d.todo with
    | [] => break
    | c :: cs => put' one (← run { d with todo := cs } c bad)

/-- A person does something on one of them. -/
def person (n : Nat) : Sim Unit := do
  let one := (← roll 2) == 0
  let d ← get' one
  let say (x : Msg) : Sim Unit := do put' one (tell (← get' one) x)
  match ← roll 12 with
  | 0 => say .write; say (.type .to "maya@press.example")
  | 1 | 2 | 3 | 4 =>
    if let some (id, _) := d.m.editing then
      if let some p := d.m.paper id then
        let w := s!"w{n}."
        say (.type .text (p.draft.text ++ w))
        modify fun s => { s with typed := w :: s.typed }
  | 5 => say .put
  | 6 => say .send
  | 7 | 8 =>
    let ps := d.m.papers
    if !ps.isEmpty then say (.edit (ps[← roll ps.length]!).id)
  | 9 => say .undo
  | 10 =>
    if (← roll 4) == 0 then
      if let some p := d.m.editing.bind (d.m.paper ·.1) then
        say .discardAsk
        if (← get' one).m.ask != .none then
          say .discard
          modify fun s => { s with thrown := p.draft.text :: s.thrown }
  | _ =>
    -- whoever asks whether it was sent is told one or the other
    match d.m.ask with
    | .unsure _ => say .againAsk; say .again
    | _ =>
      -- ended by the system and started again. What was typed in the last second was not down yet
      work one true 30
      let d ← get' one
      let down := (d.m.papers.filter Paper.dirty).all fun p => d.disk.any fun q => q.id == p.id && q.draft == p.draft
      if down && d.todo.isEmpty then put' one (begun ((d.m.nonce.drop 2).toString ++ s!"{n % 90 + 10}") d.disk d.dropped)
      else say (.host (.stale d.m.gen))

def quiet : Sim Unit := do
  for _ in [0:12] do
    for one in [true, false] do
      put' one (tell (tell (tell (← get' one) (.host (.tick T 0))) .put) (.host (.stale (← get' one).m.gen)))
      work one false 400

def holds (s : String) (w : String) : Bool := (s.splitOn w).length > 1

/-- What is wrong after `steps` things done by chance; nothing, it is to be hoped. -/
def wrong (seed steps : Nat) : List String :=
  let (_, w) := (do
    for i in [0:steps] do
      person i
      work true true (← roll 6)
      work false true (← roll 6)
    quiet : Sim Unit).run { a := begun "aaaaaaaaaaaaaaaa", b := begun "bbbbbbbbbbbbbbbb", r := seed }
  let ids := w.v.left.map (·.1)
  let twice := if ids.eraseDups.length == ids.length then [] else ["a sending left twice"]
  -- one draft leaves again only after its owner was told that nobody knows, and said so
  let texts := w.v.left.map (·.2.text) ++ (w.v.ds.filter (!·.gone)).map (·.draft.text) ++ w.thrown
  let lost := (w.typed.filter fun t => !texts.any (holds · t)).map (s!"lost: {·}")
  let same (d : Dev) : Bool := (d.m.papers.map fun p => (p.id, p.draft.text)).all ((w.v.ds.filter (!·.gone)).map fun k => (k.id, k.draft.text)).contains &&
    d.m.papers.length == (w.v.ds.filter (!·.gone)).length && d.m.papers.all (!·.dirty) && d.disk.length == d.m.papers.length
  twice ++ lost ++ (if same w.a && same w.b then [] else [s!"the devices and the vault differ: {w.a.m.papers.length}, {w.b.m.papers.length}, {(w.v.ds.filter (!·.gone)).length}"])

end DeskTest
