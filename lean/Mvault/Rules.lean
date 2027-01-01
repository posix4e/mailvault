import Mvault.Commands

/-! # `mvault rules`: rules for future mail (docs/SPEC.md, RULE)

A sender's, or a whole domain's, new mail arrives done, or done and expiring 30 days after the vault received it
(RULE-01). Rules are the owner's alone: `--as` is refused before anything is asked, and the vault refuses an assistant's
credential too (RULE-03, CLI-03, CLI-06). Whom a rule is for is sealed for the owner's devices, as a ruling's sender is,
and opened here with the vault's keys. -/

namespace Mvault
open Lean Vault

structure Rule where
  mark : String
  /-- An address, or `@domain`; `none`: it could not be opened. -/
  sender : Option String
  json : Json

/-- Every rule, newest first, a page at a time (the vault gives 500 to a page). -/
def allRules (s : Server) (me : Session) : Ask (Array Rule) := do
  let mut out := #[]
  let mut after : Option String := none
  for _ in [0:1000] do
    let j ← s.json "GET" ("/api/rules" ++ (after.map (s!"?after={·}")).getD "") me.credential
    for r in (← field (α := Array Json) j "rules") do
      let mark ← field (α := String) r "mark"
      out := out.push { mark, json := r, sender := openSender me.ring mark (← field r "epoch") (← bytesField r "sealed") }
    match (j.getObjValAs? String "next").toOption with
    | some n => if after == some n then break else after := some n
    | none => break
  return out

def ruleJson (r : Rule) : Json :=
  let facts := ["goesTo", "whole", "made", "caught"].filterMap fun k => (r.json.getObjVal? k).toOption.map (k, ·)
  Json.mkObj ([("mark", Json.str r.mark)] ++ (match r.sender with
    | some x => [("sender", Json.str x)]
    | none => [("error", Json.str "could-not-be-opened")]) ++ facts)

/-- What a rule is for, as the vault takes it: an address, or `@domain` for that domain and those under it. A name with
no `@` is a domain. `none`: it is neither. -/
def ruleSender? (said : String) : Option String :=
  let t := said.trimAscii.toString.toLower
  if t.startsWith "@" || !t.contains '@' then
    match Bulk.Target.ofDomain? t with
    | some (.domain d) => some ("@" ++ d)
    | _ => none
  else match t.splitOn "@" with
    | [a, d] => if !a.isEmpty && d.contains '.' && !d.startsWith "." && !d.endsWith "." && !t.any (fun c => c.isWhitespace || c == '<' || c == '>') then some t else none
    | _ => none

/-- A domain can be ruled whole unless anyone can have an address there, or it is the owner's, or it is above or under
either: what `Bulk.offerDomain?` says of a domain to offer (RULE-02, BULK-01). `own`: the owner's addresses and domains. -/
def ruleableDomain (own : List String) (d : String) : Bool :=
  d.contains '.' && Bulk.SHARED.all (Bulk.apart d ·) && own.all fun o => Bulk.apart d (Bulk.domainIn o)

def SHARED_ADVICE : String := "Anybody can have an address there, so it cannot be ruled whole. Make a rule for the address."
def OWN_ADVICE : String := "That is one of your own addresses or domains, or holds one: its mail is never ruled."

def listRules (s : Server) (o : Options) : Ask Json := do
  let me ← session s o
  return Json.mkObj [("ok", true), ("rules", Json.arr ((← allRules s me).map ruleJson))]

/-- Makes a rule, changes what it does, or with `--off` takes it away and leaves what it caught where it is (RULE-03). -/
def setRule (s : Server) (o : Options) (said : String) : Ask Json := do
  let goes ← match o.flags.contains "--done", o.flags.contains "--expire30", o.flags.contains "--off" with
    | true, false, false => pure (Json.str "done")
    | false, true, false => pure (Json.str "expire30")
    | false, false, true => pure Json.null
    | _, _, _ => fail "bad-request" "Say one of: --done (its new mail arrives done), --expire30 (done, and expiring 30 days after it came), --off (no rule)."
  let some sender := ruleSender? said | fail "bad-request" "Name an address, or @domain for all of a domain and the domains under it."
  let whole := sender.startsWith "@"
  let me ← session s o
  if goes.isNull then
    let was := (← allRules s me).find? (·.sender == some sender)
    discard <| s.json "POST" "/api/rules" me.credential (Json.mkObj [("sender", Json.str sender), ("goesTo", Json.null)])
    return Json.mkObj [("ok", true), ("sender", Json.str sender), ("removed", Json.bool was.isSome),
      ("left", toJson ((was.bind fun r => (r.json.getObjValAs? Nat "caught").toOption).getD 0)),
      ("note", Json.str "What it caught stays where it is.")]
  -- refused here first, for the same reasons the vault refuses it (RULE-02)
  let j ← s.json "GET" "/api/senders" me.credential
  let domains := (j.getObjValAs? (List String) "domains").toOption.getD []
  let addresses := (j.getObjValAs? (List String) "addresses").toOption.getD []
  let accounts := ((j.getObjValAs? (List Json) "accounts").toOption.getD []).filterMap fun a => (a.getObjValAs? String "address").toOption
  let domain := (sender.splitOn "@").getLastD ""
  if whole then
    if Bulk.SHARED.any (fun x => !Bulk.apart domain x) then fail "shared" SHARED_ADVICE
    unless ruleableDomain (domains ++ addresses ++ accounts) domain do fail "own" OWN_ADVICE
  else if (addresses ++ accounts).any (·.toLower == sender) || domains.any (Links.within domain ·) then fail "own" OWN_ADVICE
  try discard <| s.json "POST" "/api/rules" me.credential (Json.mkObj [("sender", Json.str sender), ("goesTo", goes)])
  catch f => match f.code with
    | "shared" => fail "shared" SHARED_ADVICE
    | "own" => fail "own" OWN_ADVICE
    | _ => throw f
  return Json.mkObj [("ok", true), ("sender", Json.str sender), ("whole", Json.bool whole), ("goesTo", goes),
    ("note", Json.str "Mail still to come: what is here already stays where it is. Junk, and a contact's own address, come before a rule.")]

/-- What a rule caught, newest first, also what expired and may still come back. -/
def ruled (s : Server) (o : Options) (said : String) : Ask Json := do
  let n := max 1 (((o.values.lookup "-n").bind (·.toNat?)).getD 20)
  let some sender := ruleSender? said | fail "bad-request" "Name an address, or @domain, as `mvault rules` gives it."
  let me ← session s o
  let some r := (← allRules s me).find? (·.sender == some sender) | fail "unknown" s!"There is no rule for {sender}. `mvault rules` lists them."
  let mut items : Array Json := #[]
  let mut after : Option String := none
  let mut more := false
  for _ in [0:1000] do
    let j ← s.json "GET" (s!"/api/ruled/{r.mark}?limit={min 200 (n - items.size)}" ++ (after.map (s!"&after={·}")).getD "") me.credential
    for i in (← field (α := Array Json) j "items") do
      let id ← field (α := String) i "id"
      let one := Ask.itemJson { id, json := i, envelope := openEnvelope me.ring id (← field i "epoch") (← bytesField i "envelope") }
      items := items.push (one.setObjVal! "state" ((i.getObjVal? "state").toOption.getD .null))
    match (j.getObjValAs? String "next").toOption with
    | some x =>
      if items.size ≥ n then more := true; break
      if after == some x then break
      after := some x
    | none => break
  return Json.mkObj [("ok", true), ("sender", Json.str sender), ("goesTo", (r.json.getObjVal? "goesTo").toOption.getD .null),
    ("caught", (r.json.getObjVal? "caught").toOption.getD .null), ("messages", Json.arr items), ("incomplete", Json.bool more)]

end Mvault
