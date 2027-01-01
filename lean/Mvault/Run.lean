import Mvault.Gmail
import Mvault.Import
import Mvault.Write
import Mvault.Rules
import Mvault.Mcp

namespace Mvault
open Lean Vault CryptoKit

/-! ## Running -/

def ACTS : List String := ["done", "undone", "snooze", "unsnooze", "toread", "untoread", "keep", "unkeep", "undo", "junk", "phishing", "notjunk"]

def ownersOnly : List String := ["sign-in", "expiry", "setup", "passphrase", "kit", "devices", "revoke", "assistant", "import", "gmail", "sending", "did", "tidy", "rules", "rule", "ruled", "asks", "allow", "deny"]

def run (o : Options) : Ask Json := do
  let (command, rest) := (o.words.headD "", o.words.drop 1)
  if o.as'.isSome && ownersOnly.contains command then fail "not-allowed" "Only the owner can do that."
  -- before anything is asked of Cloudflare: the sign-in it takes the place of may have run out
  if command == "token" && rest.isEmpty then return ← token o
  if command == "sign-in" && rest.isEmpty then return ← ownSignIn o
  let s ← server o
  match command, rest with
  | "setup", [] => setup s o
  | "passphrase", [] => change s o false
  | "kit", [] => change s o true
  | "devices", [] => devices s (← session s o)
  | "revoke", ids => shutOut s o ids
  | "assistant", [name] => assistant s o name
  | "import", [] => bring s o
  | "gmail", [] => Google.status s o
  | "gmail", ["connect"] => Google.connect s o
  | "gmail", ["disconnect", address] => Google.disconnect s o address
  | "gmail", ["retry"] => s.json "POST" "/api/gmail/retry" (← session s o).credential (Json.mkObj [])
  | "expiry", [] => s.json "GET" "/api/prefs" (← session s o).credential
  | "expiry", [n] =>
    let some n := n.toNat? | fail "bad-request" "Give a number of days, from 1 to 3650."
    s.json "POST" "/api/prefs" (← session s o).credential (Json.mkObj [("expiryDays", n)])
  | "tidy", [] =>
    let me ← session s o
    let mut n := 0
    for _ in [0:1000] do
      let k ← tidyCards s me 2
      n := n + k
      if k == 0 then break
    return Json.mkObj [("ok", true), ("put together", n)]
  | "sending", d :: ds => sending s o (d :: ds)
  | "did", [name] => did s o name
  | "rules", [] => listRules s o
  | "rule", [who] => setRule s o who
  | "ruled", [who] => ruled s o who
  | "drafts", [] => drafts s o
  | "draft", [] => draft s o none
  | "draft", [id] => draft s o (some id)
  | "undraft", [id] => undraft s o id
  | "boxes", [] => s.json "GET" "/api/boxes" (← session s o).credential
  | "box", [address] => s.json "POST" "/api/boxes" (← session s o).credential (Json.mkObj [("address", Json.str address), ("on", Json.bool (!o.flags.contains "--off"))])
  | "health", [] => s.json "GET" "/api/health" (← session s o).credential
  | "ask", [] => askFor s o
  | "asks", [] => asks s o
  | "allow", [id] => decide s o id true
  | "deny", [id] => decide s o id false
  | "list", [] => list s o
  | "search", what => find s o what
  | "show", [id] => «show» s o id
  | c, ids => if ACTS.contains c then act s o c ids else fail "bad-request" "There is no such command. Run `mvault` alone to see them."

/-- JSON as lines a person can read. Mail's own words stay apart, behind a bar, and cannot move the cursor or colour the
screen: what is not a letter or a sign is left out. -/
partial def asText (j : Json) (indent : String := "") : String :=
  let clean (s : String) := String.ofList (s.toList.filter fun c => c == '\n' || (c.toNat ≥ 32 && c.toNat != 127 && !(0x80 ≤ c.toNat && c.toNat < 0xa0)
    && !(0x202a ≤ c.toNat && c.toNat ≤ 0x202e) && !(0x2066 ≤ c.toNat && c.toNat ≤ 0x2069)))
  match j with
  | .obj kvs => String.join <| kvs.toList.map fun (k, v) =>
      match v with
      | .obj _ | .arr _ => s!"{indent}{k}:\n{asText v (indent ++ (if k == "untrusted" then "  | " else "  "))}"
      | .null => ""
      | _ => s!"{indent}{k}: {asText v indent}\n"
  | .arr xs => String.join <| xs.toList.map fun v => match v with
      | .obj _ | .arr _ => s!"{asText v indent}{indent}\n"
      | _ => s!"{indent}{asText v indent}\n"
  | .str s => (clean s).replace "\n" ("\n" ++ indent ++ "  ")
  | v => v.compress

def main (args : List String) : IO UInt32 := do
  let answer (o : Options) (j : Json) : IO Unit := if o.text then IO.print (asText j) else IO.println j.compress
  let failed (o : Options) (f : Failure) : IO UInt32 := do
    answer o (Json.mkObj [("ok", false), ("error", f.code), ("advice", f.advice)])
    return 1
  match parse args with
  | .error e => failed {} ⟨"bad-request", e⟩
  | .ok o =>
    if o.words.isEmpty then
      IO.println USAGE
      return 2
    -- An error's own words could hold what was being worked on: only what is written here is shown.
    -- the one that goes on: standard output is the protocol's alone
    if o.words == ["mcp"] then
      return ← match ← (Mcp.start o).run with
        | .ok () => pure 0
        | .error f => do IO.eprintln s!"{f.code}: {f.advice}"; return 1
    let got ← try (run o).run catch _ => pure (.error ⟨"failed", "Something went wrong on this Mac. Nothing more is known."⟩)
    match got with
    -- nothing: the answer went elsewhere (`show --to -`)
    | .ok j => (unless j.isNull do answer o j); return 0
    | .error f => failed o f

end Mvault
