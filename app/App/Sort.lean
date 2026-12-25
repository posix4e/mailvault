import App.Write

/-! # Junk, senders, boxes, lists to leave, and invitations: what each tap does -/

namespace MV
open Lean Vault

/-- What a row says the judge made of it: the vault's verdict, the same on every device, or what this device judged and the
vault has not sent back yet. "Not junk" ends "Spam?" for a message, and nothing ends "Phishing?" (JUNK-01, JUNK-10). -/
def Model.label (m : Model) (r : Row) (k : Marks) : String :=
  if !m.prefs.junkCheck || k.junk.isSome || r.onlySent then "" else
  let l := match r.verdict with
    | some v => if v.level == "spam" || v.level == "phishing" then v.level else ""
    | none => (m.labels[r.id]?).getD ""
  if l == "spam" && k.cleared then "" else l

/-- The labelled ones of the list on the screen, in its order. -/
def Model.labelled (m : Model) : List (String × String) :=
  m.shown.toList.filterMap fun (r, k) => let l := m.label r k; if l.isEmpty then none else some (r.id, l)

/-- Inbox mail no judge has looked at yet, the newest first, some at a time. The rules run on any device at once and send
nothing anywhere; a model's verdict, later, takes the place of theirs (JUNK-01). -/
def checkSome (s : Step) : Step :=
  let (m, cs) := s
  if !m.prefs.junkCheck || m.checking || m.opening || m.net != .ok || m.phase != .opened then s else
  let some' := m.held.rows.fold (init := #[]) fun acc _ r =>
    if r.onlySent || r.env.isNone || r.verdict.isSome || m.labels.contains r.id then acc else
    let k := m.held.marks r
    if r.isIn k m.now .inbox then acc.push (r, k) else acc
  let rows := (some'.qsort (inOrder .inbox)).extract 0 20
  if rows.isEmpty then s else
  let wrote := written m
  ({ m with checking := true }, cs ++ [.check m.gen (rows.toList.map fun (r, k) => ({ r with marks := k }, around m wrote r))])

def Model.openRow (m : Model) : Option (Row × Env) := do
  let r ← m.held.rows[← m.open']?
  return (r, ← r.env)

/-- The answer to an invitation goes as a message does: for as many seconds it can be taken back, and then once (CAL-04). -/
def meet (m : Model) (a : Invite.Answer) : Step :=
  match m.openRow, m.letter.bind (·.meeting) with
  | some (r, e), some mt =>
    match answerDraft mt r e a (nameFor m.held (mt.invited.getD "")) m.now with
    | .error why => ({ m with error := why }, [])
    | .ok d =>
      if !m.senders.can d.sender.address then ({ m with error := s!"You were invited as {d.sender.address}, and that address cannot send. On your Mac, `mvault sending` lets it." }, []) else
      -- a later answer takes the place of one that has not gone
      let old := m.papers.filter fun p => p.draft.answers == some r.id && p.draft.calendar.isSome && (match p.fate with | .draft | .leaving _ _ => true | _ => false)
      let m := { m with papers := m.papers.filter fun p => !old.any (·.id == p.id), dropped := m.dropped ++ old.filterMap fun (p : Paper) => if p.version == 0 then none else some (p.id, p.version) }
      let p : Paper := { id := m.fresh, draft := d, changed := m.now, edits := 1, fate := .leaving (m.fresh 1) false }
      let m := { m with next := m.next + 2, error := "", undoable := none }
      tidy (m.setPaper p, (if old.isEmpty then [] else [.toss old, .keepDropped m.dropped]) ++ [.keep [p], .leave (m.nonce ++ hex16 (m.next - 1)) m.undoSeconds])
  | _, _ => (m, [])

/-- Spam reported from an open message whose proven list offers one tap: the list is left too (UNS-06). Never phishing,
and never mail the check found off or like phishing, whose headers a stranger may have written. -/
def leaveReported (m : Model) (phishing : Bool) (ids : List String) : List Cmd :=
  if phishing then [] else
  match m.openRow, m.letter with
  | some (r, e), some l =>
    match l.offer, l.looks with
    | some o, some v =>
      if ids.contains r.id && (v.verdict == .clean || v.verdict == .spam) && (match o.way with | .oneClick _ => true | _ => false)
      then [.leaveLists [{ id := r.id, who := e.sender.address, offer := o }]] else []
    | _, _ => []
  | _, _ => []

end MV
