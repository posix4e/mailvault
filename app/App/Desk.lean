import App.Store
import Vault.Write

/-! # What the owner writes, as a device holds it

Pure. A `Paper` is a draft with what this device knows of it: which version the vault has, what was changed here since, and
whether it is on its way out. The vault takes a change only from the version it was made from, and sends a draft only once
(src/send), so whatever is lost or repeated here, nothing is written over and nothing goes twice. -/

namespace MV
open Lean Vault

inductive Fate where
  | draft
  /-- It was sent by the owner, and the vault has not been asked: for some seconds it can be taken back (SEND-10), and then it goes as
  soon as it can (`due`) (SEND-10, SEND-14). -/
  | leaving (sending : String) (due : Bool)
  /-- The vault was asked, or may have been. Only its answer decides now (SEND-11). -/
  | asked (sending : String)
  /-- Nobody knows whether it was sent (SEND-13). -/
  | unknown (sending : String)
  deriving Repr, BEq, Inhabited

structure Paper where
  id : String
  draft : Draft
  /-- The vault's version it was made from; 0: the vault has none. -/
  version : Nat := 0
  /-- Changes made here, and how many of them the vault has. -/
  edits : Nat := 0
  saved : Nat := 0
  fate : Fate := .draft
  /-- Why it was not sent, in words. -/
  why : String := ""
  changed : Nat := 0
  /-- What was last given to the vault, until it answers: found there, it is this device's own and no second version. -/
  tried : Option Draft := none
  deriving Repr, Inhabited

def Paper.dirty (p : Paper) : Bool := p.edits != p.saved

/-- A draft as the vault lists it (src/send/drafts.ts). -/
structure Theirs where
  id : String
  sending : Bool
  version : Nat
  changed : Nat
  /-- `none`: it could not be opened. -/
  draft : Option Draft
  /-- What came of sending it: the sending, its state and its code. -/
  send : Option (String × String × String) := none
  deriving Inhabited

def Theirs.ofJson? (ring : Ring) (j : Json) : Option Theirs := do
  let get (α) [FromJson α] (o : Json) (k : String) : Option α := (o.getObjValAs? α k).toOption
  let id ← get String j "id"
  let draft := do openDraft ring id (← get Nat j "epoch") (← ofBase64? (← get String j "sealed"))
  let send := do
    let s ← (j.getObjVal? "send").toOption
    return (← get String s "id", ← get String s "state", (get String s "code").getD "")
  return { id, sending := (← get String j "state") == "sending", version := ← get Nat j "version", changed := (get Nat j "changed").getD 0, draft, send }

/-- Why a message was not sent, and what to do. -/
def whyNot (code : String) : String :=
  match code with
  | "" | "again" => ""
  | "E_RECIPIENT_SUPPRESSED" => "Cloudflare does not deliver to one of these addresses, since mail to it bounced before or was reported."
  | "E_RATE_LIMIT_EXCEEDED" | "E_DAILY_LIMIT_EXCEEDED" => "Cloudflare takes no more mail from this account for now. Try again later."
  | "wait" => "The vault sends 200 messages a day, and has sent them."
  | "cannot-send-as" | "E_SENDER_DOMAIN_NOT_AVAILABLE" | "E_SENDER_DOMAIN_NOT_CONFIGURED" | "E_SENDER_NOT_VERIFIED" | "E_EMAIL_SENDING_NOT_READY" =>
    "Nothing can be sent from this address yet. Choose another, or run `mvault sending` on your Mac."
  | "reconnect" => "Google no longer accepts the connection to this account. On your Mac, run `mvault gmail connect` again."
  | "file-missing" => "One of its files did not reach the vault. Remove it and attach it again."
  | "too-large" | "E_CONTENT_TOO_LARGE" => "It is too large to send."
  | "address" => "One of the addresses is none."
  | "nobody" => "It is addressed to nobody."
  | "too-many-people" => "It is addressed to too many people."
  | "subject" => "The subject cannot be sent as it is."
  | "stopped" | "not-stored" | "later" => "Something stopped it on the way, and it was not sent. Send it again."
  | _ => "It was refused, and was not sent."

/-! ## What the vault says, put beside what is here -/

structure Merged where
  papers : List Paper := []
  /-- A paper that had to take another id, so that an editor that has it open goes on with it. -/
  moved : List (String × String) := []
  /-- Those that are the vault's alone or not at all any more: to be put down on disk, and to be forgotten there. -/
  put : List Paper := []
  gone : List Paper := []
  said : String := ""

private def ofTheirs (t : Theirs) (was : Option Paper) : Paper :=
  let draft := t.draft.getD ((was.map (·.draft)).getD { note := "This draft could not be opened." })
  let (fate, why) : Fate × String := match t.send with
    | some (id, "unknown", _) => (.unknown id, "")
    | some (_, "refused", code) => (.draft, whyNot code)
    | some (id, _, _) => if t.sending then (.asked id, "") else (.draft, "")
    | none => (.draft, "")
  let edits := (was.map (·.edits)).getD 0
  { id := t.id, draft, version := t.version, edits, saved := edits, fate, why, changed := t.changed }

/-- The vault's whole list of drafts. `next n`: an id nobody has. What was changed here and there is kept as two (SEND-04). -/
def merge (here : List Paper) (theirs : List Theirs) (next : Nat → String) : Merged := Id.run do
  let mut m : Merged := {}
  let mut n := 0
  for p in here do
    match theirs.find? (·.id == p.id) with
    | some t =>
      -- the vault has what this device gave it, and its answer was lost
      let ours := !t.sending && t.version == p.version + 1 && t.draft.isSome && (t.draft == p.tried || t.draft == some p.draft)
      if ours then
        let q := { p with version := t.version, tried := none, saved := if t.draft == some p.draft then p.edits else p.saved }
        m := { m with papers := m.papers ++ [q], put := m.put ++ [q] }
      else if !p.dirty then
        -- waiting here to go out, and the same there
        let same := t.version == p.version && !t.sending && (match p.fate with | .leaving .. => true | _ => false)
        let q := if same || t.version < p.version then p else ofTheirs t (some p)
        m := { m with papers := m.papers ++ [q], put := if same then m.put else m.put ++ [q] }
      else if t.version == p.version && !t.sending then m := { m with papers := m.papers ++ [p] }
      else
        let id := next n
        n := n + 1
        let mine := { p with id, version := 0, tried := none, fate := Fate.draft, why := "" }
        let q := ofTheirs t none
        m := { m with papers := m.papers ++ [mine, q], put := m.put ++ [mine, q], moved := (p.id, id) :: m.moved
                      said := "A draft was changed on another device too. Both are in Drafts." }
    | none =>
      if p.version == 0 then m := { m with papers := m.papers ++ [p] }
      else if p.dirty then
        let id := next n
        n := n + 1
        let mine := { p with id, version := 0, tried := none, fate := Fate.draft, why := "" }
        m := { m with papers := m.papers ++ [mine], put := m.put ++ [mine], gone := p :: m.gone, moved := (p.id, id) :: m.moved
                      said := "A draft was sent or deleted on another device. What you wrote here since is in Drafts." }
      else m := { m with gone := p :: m.gone }
  for t in theirs do
    unless here.any (·.id == t.id) do
      let q := ofTheirs t none
      m := { m with papers := m.papers ++ [q], put := m.put ++ [q] }
  return m

/-! ## Whom it is from, and whom it may be to -/

/-- What the vault can send from. -/
structure Senders where
  domains : List String := []
  /-- Gmail accounts, and whether each is connected. -/
  accounts : List (String × Bool) := []
  /-- Every address of the owner's that mail has come to. -/
  addresses : List String := []
  deriving BEq, Repr, Inhabited

def Senders.can (s : Senders) (address : String) : Bool :=
  s.domains.contains (domainOf address) || s.accounts.any fun (a, on) => on && sameAddress a address

/-- The owner's own, whether or not it can send: never written to by answering all. -/
def Senders.mine (s : Senders) (address : String) : Bool := s.domains.contains (domainOf address) || s.addresses.any (sameAddress address) || s.accounts.any fun (a, _) => sameAddress a address

/-- The owner's own domains: those that can send, and those that mail comes to, but none that everybody has addresses at. -/
def Senders.own (s : Senders) : List String :=
  let shared := ["gmail.com", "googlemail.com", "outlook.com", "hotmail.com", "live.com", "icloud.com", "me.com", "mac.com", "yahoo.com", "aol.com", "proton.me", "protonmail.com"]
  (s.domains ++ s.addresses.map domainOf).eraseDups.filter (!shared.contains ·)

def Person.box (p : Person) : Mailbox := ⟨p.name, p.address⟩

/-- The owner's addresses that can send, the ones mail came to last first. -/
def recent (s : Senders) (held : Held) : List String :=
  let last : Std.HashMap String (Nat × Nat) := held.rows.fold (init := {}) fun acc _ r =>
    r.addresses.zipIdx.foldl (init := acc) fun acc (a, i) => match acc[a]? with
      | some (t, _) => if t < r.arrived then acc.insert a (r.arrived, i) else acc
      | none => acc.insert a (r.arrived, i)
  ((last.toArray.filter fun (a, _) => s.can a).qsort fun x y => if x.2.1 == y.2.1 then (if x.2.2 == y.2.2 then x.1 < y.1 else x.2.2 < y.2.2) else x.2.1 > y.2.1).toList.map (·.1) |>.take 50

/-- The addresses offered to send from: the default, those of Gmail, then the ones mail came to last (SEND-06). -/
def offered (s : Senders) (first : String) (recent : List String) (also : List String) : List String :=
  ((first :: s.accounts.map (·.1)) ++ also ++ recent |>.filter s.can).foldl (fun out a => if out.any (sameAddress a) then out else out ++ [a]) [] |>.take 10

/-- The addresses to send from, worked out from all the mail when a sync brought some, and not for each letter typed. -/
structure Circle where
  ver : Nat
  senders : Senders
  recent : List String
  deriving Inhabited

/-- The name the owner last sent mail under, from this address if there was any. -/
def nameFor (held : Held) (address : String) : String :=
  let sent := (held.rows.fold (init := #[]) fun acc _ r => match r.env with
    | some e => if r.sent && !e.sender.name.isEmpty then acc.push (sameAddress e.sender.address address, r.arrived, e.sender.name) else acc
    | none => acc).qsort fun a b => if a.1 == b.1 then a.2.1 > b.2.1 else a.1
  ((sent[0]?).map (·.2.2)).getD ""

/-- Whom a reply comes from, and what to say of it: the address it was sent to, unless that has been used only once and was
never set up (SEND-05). -/
def answering (s : Senders) (first : String) (held : Held) (r : Row) : String × String :=
  match r.addresses.find? s.can with
  | none => (first, if r.addresses.isEmpty || r.sent then "" else s!"It was sent to {r.addresses.headD ""}, which cannot send.")
  | some a =>
    -- as far as the second, which comes soon for an address that is used
    let often := Id.run do
      let mut n := 0
      for (_, x) in held.rows do
        if x.addresses.contains a then
          n := n + 1
          if n > 1 then return true
      return false
    if often || sameAddress a first || s.accounts.any (sameAddress ·.1 a) || first.isEmpty then (a, "")
    else (first, s!"It was sent to {a}, an address used only this once. Your default is used instead; the other is under From.")

/-- People from the owner's mail, those written to first; no lists and no machines (SEND-08). -/
def acquaintances (s : Senders) (held : Held) : List Mailbox := Id.run do
  -- first by the address as it is written, and then what costs more, once for each and not for each message
  let add (seen : Std.HashMap String (Nat × Nat × Mailbox)) (k : String) (w t : Nat) (p : Mailbox) : Std.HashMap String (Nat × Nat × Mailbox) := match seen[k]? with
    | none => seen.insert k (w, t, p)
    | some (w', t', was) =>
      let name := if p.name.isEmpty || (was.name != "" && t < t') then was.name else p.name
      seen.insert k (w + w', max t t', { p with name })
  let mut raw : Std.HashMap String (Nat × Nat × Mailbox) := {}
  for (_, r) in held.rows do
    if let some e := r.env then
      if r.sent then for p in e.to ++ e.cc do raw := add raw p.address 1 r.arrived p.box
      else if !e.auto && r.marks.junk.isNone then raw := add raw e.sender.address 0 r.arrived e.sender.box
  let mut seen : Std.HashMap String (Nat × Nat × Mailbox) := {}
  for (a, w, t, p) in raw do
    if isAddress a && !s.mine a then seen := add seen a.toLower w t p
  let all := (seen.toArray.map (·.2)).qsort fun a b => if a.1 == b.1 then a.2.1 > b.2.1 else a.1 > b.1
  return all.toList.map (·.2.2)

/-- Who may be meant by what is being typed at the end of a line. -/
def meant (known : List Mailbox) (l : String) : List Mailbox :=
  let t := (typing l).toLower
  if t.isEmpty || t.any (· == '<') then [] else
  let there := ((people (", ".intercalate (pieces l).dropLast)).toOption.getD []).map (·.address.toLower)
  (known.filter fun p => !there.contains p.address.toLower && (p.address.toLower.startsWith t || (p.name.toLower.splitOn " ").any (·.startsWith t) || p.name.toLower.startsWith t)).take 5

end MV
