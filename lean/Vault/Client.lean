import Vault.Write

/-! # Talking to the vault

The network is given: the command's is `Mvault.Mac.http`, the app's is LeanNative's. Every refusal has a code of the
vault's own or one of this file's, and nothing of what was sent is in it. -/

namespace Vault
open CryptoKit Lean

/-- What went wrong: a fixed code, and what the person can do (CLI-12). -/
structure Failure where
  code : String
  advice : String

abbrev Ask := ExceptT Failure IO

structure Server where
  origin : String
  http : (method url : String) → (headers : Array String) → (body : ByteArray) → IO (Nat × ByteArray)
  /-- What Cloudflare Access is shown: the owner's sign-in, or an assistant's service token. -/
  access : Array String

/-- `x`, and `other` when it throws. In `Ask` a `try` sees only the vault's own refusals: an exception of `IO`, such as a
connection that is not there, goes past it. -/
def orElse (x : IO α) (other : Ask α) : Ask α := do
  match ← (show IO (Option α) from try some <$> x catch _ => pure none) with
  | some a => return a
  | none => other

def fail (code advice : String) : Ask α := throw { code, advice }

private def adviceFor (code : String) (j : Json) : String :=
  match code with
  | "wrong" => "That is not the passphrase (or the kit) of this vault. Three wrong ones are free; then each further try has to wait."
  | "wait" => s!"Too many wrong tries, from all devices together. Try again after {(j.getObjValAs? Nat "until").toOption.getD 0} (milliseconds since 1970)."
  | "not-set-up" => "This vault is not set up. Run `mvault setup`."
  | "already-set-up" => "This vault is set up already."
  | "raced" => "Something changed at the vault meanwhile, such as a device that joined. Nothing was done: run it again."
  | "revoked" => "This credential was withdrawn. Ask the owner for another."
  | "no-credential" => "The vault does not know this credential."
  | "not-allowed" => "This credential does not allow that."
  | "not-yours" => "An assistant can take back only what it did itself."
  | "unknown" => "The vault has no such message or holder."
  | "unknown-op" => "There is no such operation to undo."
  | "refused" => "Cloudflare Access let this through, but the vault does not know the sign-in. Check the vault's allow list."
  | "changed" => "It was changed elsewhere meanwhile. Nothing was written over."
  | "too-large" => "It is larger than the vault takes."
  | "shared" => "Everybody has addresses there, so it cannot be blocked whole. Block the address."
  | "own" => "That is one of your own addresses or domains."
  | "not-mine" => "No mail has come to that address, and it is in none of your domains."
  | "too-many" => "There can be 50 boxes."
  | "splits-full" => "There can be 50 splits. Unpin one first."
  | "unavailable" => "The vault could not do it just now. Try again."
  | "invalid_token" => "The sign-in to the vault is over. Sign in again."
  | _ => "The vault did not take the request."

/-- Whether it goes in by a service token, as an assistant may (CLI-17). -/
def Server.byToken (s : Server) : Bool := s.access.contains "cf-access-client-id"

/-- What to do when Cloudflare Access lets nobody through: the owner signs in again, an assistant's token is replaced. -/
def Server.shut (s : Server) : Ask α :=
  if s.byToken then
    fail "service-token" "Cloudflare Access did not take the service token. It may have run out or been deleted, or the vault's Access application has no Service Auth policy for it. The owner gives a new one with `mvault --as NAME token`."
  else fail "sign-in" "Cloudflare Access wants a sign-in: run `cloudflared access login` with the vault's address."

/-- One request. The answer's body, when the vault said yes. `bytes`: a body that is not JSON. -/
def Server.raw (s : Server) (method path : String) (credential : Option ByteArray := none) (body : Option Json := none)
    (more : Array String := #[]) (bytes : ByteArray := .empty) : Ask ByteArray := do
  let auth := (credential.map fun c => #["x-mailvault-credential", "Vault " ++ toBase64 c]).getD #[]
  let sent := (body.map fun b => b.compress.toUTF8).getD bytes
  let type := if body.isSome then #["content-type", "application/json"] else #[]
  let (status, got) ← orElse (s.http method (s.origin ++ path) (s.access ++ auth ++ type ++ more) sent)
    (fail "no-connection" "The vault did not answer. Check the address and the connection.")
  if status == 200 ∨ status == 206 then return got
  if 300 ≤ status ∧ status < 400 then s.shut
  match (String.fromUTF8? got).bind (Json.parse · |>.toOption) with
  | some j => let code := (j.getObjValAs? String "error").toOption.getD "unavailable"; fail code (adviceFor code j)
  -- the vault refuses in JSON; a page is Access's own refusal of a token
  | none => if s.byToken ∧ (status == 401 ∨ status == 403) then s.shut else fail "unavailable" "What answered is not the vault, or the vault could not do it just now."

def Server.json (s : Server) (method path : String) (credential : Option ByteArray := none) (body : Option Json := none) : Ask Json := do
  match (String.fromUTF8? (← s.raw method path credential body)).bind (Json.parse · |>.toOption) with
  | some j => return j
  | none => fail "unavailable" "What answered is not the vault."

def field [FromJson α] (j : Json) (name : String) : Ask α :=
  match j.getObjValAs? α name with
  | .ok v => return v
  | .error _ => fail "unavailable" "The vault answered in a form this version does not know. Update it."

def bytesField (j : Json) (name : String) : Ask ByteArray := do
  match ofBase64? (← field j name) with
  | some b => return b
  | none => fail "unavailable" "The vault answered in a form this version does not know. Update it."

/-! ## Opening the vault -/

/-- The keys in an answer, opened by `key`. One that does not open is an error here: it would hide mail. -/
def openRing (j : Json) (holder : String) (key : PrivateKey) : Ask Ring := do
  let mut ring : Ring := []
  for k in (← field (α := Array Json) j "keys") do
    let n ← field (α := Nat) k "epoch"
    match Epoch.unlock n ⟨← bytesField k "public"⟩ holder key (← bytesField k "sealed") with
    | some e => ring := e :: ring
    | none => fail "damaged" s!"The vault's key {n} does not open with this passphrase or credential, although the vault took it."
  return ring

/-- Who acts: what the vault knows them by, and the keys they hold. -/
structure Session where
  credential : ByteArray
  ring : Ring

structure Holder where
  id : String
  kind : String
  name : String
  pub : PublicKey
  abilities : List String
  made : Nat
  seen : Option Nat
  /-- An assistant: the device it was set up on, or else the passphrase that made it. -/
  madeBy : Option String := none

def Holder.reads (h : Holder) : Bool := h.kind != "assistant" || h.abilities.contains "read"

def holders (s : Server) (c : ByteArray) : Ask (Nat × Array Holder) := do
  let j ← s.json "GET" "/api/holders" c
  let list ← (← field (α := Array Json) j "holders").mapM fun h => do
    return { id := ← field h "id", kind := ← field h "kind", name := ← field h "name", pub := ⟨← bytesField h "public"⟩,
             abilities := ← field h "abilities", made := ← field h "made", seen := (h.getObjValAs? Nat "seen").toOption,
             madeBy := (h.getObjValAs? String "madeBy").toOption }
  return (← field j "epoch", list)

/-- How this vault works its passphrase into a key. A vault that asks for less work than it should is not believed. -/
def recipe (s : Server) : Ask (ByteArray × Nat) := do
  let j ← s.json "GET" "/api/recipe"
  let rounds ← field (α := Nat) j "rounds"
  if rounds < FEWEST_ROUNDS then fail "unsafe" "The vault asked for the passphrase in a form that is easy to guess. Nothing was sent. Do not go on until you know why."
  return (← bytesField j "salt", rounds)

/-- Gives the passphrase or the kit, and has ten minutes as the owner. -/
def unlock (s : Server) (o : Opener) : Ask Session := do
  let credential ← (random 32 : IO _)
  let j ← s.json "POST" "/api/unlock" none (Json.mkObj [("by", o.by'), ("proof", toBase64 o.proof), ("session", toBase64 credential)])
  return { credential, ring := ← openRing j (← field j "holder") o.key }

/-! ## Making and locking keys -/

def newId : IO String := return hexOf (← random 16)

def noteOf (id name : String) (pub : PublicKey) (secret : ByteArray) (more : List (String × Json) := []) : Json :=
  let own : List (String × Json) := [("id", id), ("name", name), ("public", toBase64 pub.bytes), ("secret", toBase64 secret)]
  Json.mkObj (own ++ more)

def lockAll (es : List Epoch) (to : List (String × PublicKey)) : Ask (Array Json) := do
  let mut out := #[]
  for e in es do
    for (id, pub) in to do
      match ← (e.lock id pub : IO _) with
      | some b => out := out.push (Json.mkObj [("epoch", e.number), ("holder", id), ("sealed", toBase64 b)])
      | none => fail "damaged" "The vault named a holder whose key is none. Nothing was done."
  return out

def Epoch.begin (number : Nat) : IO Epoch := return { number, key := ← PrivateKey.generate }
def Epoch.note (e : Epoch) : Json := Json.mkObj [("epoch", e.number), ("public", toBase64 e.key.publicKey.bytes)]

def setUp (s : Server) (words kit : Opener) (salt : ByteArray) (rounds : Nat) : Ask Unit := do
  let e ← (Epoch.begin 1 : IO _)
  let (w, k) := (← (newId : IO _), ← (newId : IO _))
  let keys ← lockAll [e] [(w, words.key.publicKey), (k, kit.key.publicKey)]
  discard <| s.json "POST" "/api/setup" none <| Json.mkObj [("epoch", e.note), ("keys", Json.arr keys),
    ("passphrase", noteOf w "Passphrase" words.key.publicKey words.proof [("salt", toBase64 salt), ("rounds", rounds)]),
    ("kit", noteOf k "Recovery kit" kit.key.publicKey kit.proof)]

/-- Who goes when these go: an assistant goes with the device it was set up on (KEY-18). -/
def goWith (all : List Holder) (ids : List String) : List Holder :=
  all.filter fun h => h.kind == "assistant" && !ids.contains h.id && h.madeBy.any fun b => ids.contains b && all.any fun d => d.id == b && d.kind == "device"

def revoke (s : Server) (c : ByteArray) (ids : List String) : Ask Unit := do
  let (n, all) ← holders s c
  let ids := ids ++ (goWith all.toList ids).map (·.id)
  let e ← (Epoch.begin (n + 1) : IO _)
  let stay := all.toList.filter fun h => h.reads && !ids.contains h.id
  let keys ← lockAll [e] (stay.map fun h => (h.id, h.pub))
  discard <| s.json "POST" "/api/revoke" c (Json.mkObj [("ids", toJson ids), ("epoch", e.note), ("keys", Json.arr keys)])

/-- A new passphrase or kit (`next`), by someone who has proved one of them (`by'`). -/
def replace (s : Server) (me : Session) (by' next : Opener) (more : List (String × Json)) : Ask Unit := do
  let (n, all) ← holders s me.credential
  let e ← (Epoch.begin (n + 1) : IO _)
  let id ← (newId : IO _)
  let stay := all.toList.filter fun h => h.reads && h.kind != next.by'
  let keys ← lockAll [e] ((id, next.key.publicKey) :: stay.map fun h => (h.id, h.pub))
  let older ← lockAll me.ring [(id, next.key.publicKey)]
  discard <| s.json "POST" "/api/replace" none <| Json.mkObj [("by", by'.by'), ("proof", toBase64 by'.proof), ("what", next.by'),
    ("next", noteOf id (if next.by' == "kit" then "Recovery kit" else "Passphrase") next.key.publicKey next.proof more),
    ("epoch", e.note), ("keys", Json.arr (keys ++ older))]

/-- A device of the owner's: its id, its credential, its key, and the vault's keys it holds. -/
structure Device where
  id : String
  secret : ByteArray
  key : PrivateKey
  ring : Ring

def keysOf (s : Server) (d : Device) : Ask Json := s.json "GET" "/api/keys" d.secret

/-- Makes this device one of the vault's: with the passphrase or the kit, each of the vault's keys is opened and locked
again to the device (KEY-04). `was`: its id before it was locked, so that it stays the same device. -/
def enrol (s : Server) (o : Opener) (name : String) (was : Option String) : Ask Device := do
  let me ← unlock s o
  let d : Device := { id := ← (newId : IO _), secret := ← (random 32 : IO _), key := ← (PrivateKey.generate : IO _), ring := me.ring }
  let keys ← lockAll me.ring [(d.id, d.key.publicKey)]
  discard <| s.json "POST" "/api/devices" none <| Json.mkObj <| [("by", Json.str o.by'), ("proof", toBase64 o.proof),
    ("device", noteOf d.id name d.key.publicKey d.secret), ("keys", Json.arr keys)] ++ (was.map fun w => ("was", Json.str w)).toList
  return d

/-- What an assistant is given: its id, its credential and its key. -/
structure Helper where
  id : String
  secret : ByteArray
  key : PrivateKey

def addAssistant (s : Server) (me : Session) (name : String) (abilities : List String) (on : Option String := none) : Ask Helper := do
  let h : Helper := { id := ← (newId : IO _), secret := ← (random 32 : IO _), key := ← (PrivateKey.generate : IO _) }
  let keys ← if abilities.contains "read" then lockAll me.ring [(h.id, h.key.publicKey)] else pure #[]
  discard <| s.json "POST" "/api/assistants" me.credential <| Json.mkObj <|
    [("assistant", noteOf h.id name h.key.publicKey h.secret), ("abilities", toJson abilities), ("keys", Json.arr keys)] ++ (on.map fun d => ("on", Json.str d)).toList
  return h

/-! ## Mail -/

structure Item where
  id : String
  json : Json
  /-- `none`: it could not be opened. -/
  envelope : Option Json

def newest (s : Server) (me : Session) (limit : Nat := 500) : Ask (Array Item) := do
  let j ← s.json "GET" s!"/api/mail?limit={limit}" me.credential
  (← field (α := Array Json) j "items").mapM fun i => do
    let id ← field (α := String) i "id"
    let envelope := openEnvelope me.ring id (← field i "epoch") (← bytesField i "envelope")
    return { id, json := i, envelope }

private def validId (id : String) : Ask Unit := do
  unless id.length == 32 ∧ id.all (fun c => c.isDigit || ('a' ≤ c ∧ c ≤ 'f')) do fail "bad-id" "A message's id is 32 digits and letters a to f, as `mvault list` gives it."

def message (s : Server) (me : Session) (id : String) : Ask Opened := do
  validId id
  match openObject me.ring id (← s.raw "GET" s!"/api/mail/{id}" me.credential) with
  | some o => return o
  | none => fail "damaged" "This message could not be opened: it was changed, or cut short. The others are not touched."

private def damaged : Ask α := fail "damaged" "This message could not be opened: it was changed, or cut short. The others are not touched."

private def range (s : Server) (me : Session) (id : String) (start length : Nat) : Ask ByteArray :=
  s.raw "GET" s!"/api/mail/{id}" me.credential none #["range", s!"bytes={start}-{start + length - 1}"]

/-- A message as far as its words: the beginning of its object with the body in it, which is what a device keeps. The
attachments and the original stay at the vault until they are asked for. -/
def opening (s : Server) (me : Session) (id : String) (first : Nat := 262144) : Ask Opened := do
  validId id
  let beginning ← range s me id 0 first
  -- the table is longer than the first bytes only for a message of very many parts
  let need := HEAD + (if beginning.size > 12 then ofBe32 beginning 8 else 0)
  let beginning ← if beginning.size < need then range s me id 0 need else pure beginning
  let some o := openBeginning me.ring id beginning | damaged
  let some (start, length) := o.span 0 | damaged
  if start + length ≤ beginning.size then return { o with object := beginning.extract 0 (start + length) }
  let rest ← range s me id beginning.size (start + length - beginning.size)
  return { o with object := beginning ++ rest }

/-- One part, fetched alone. -/
def partOf (s : Server) (me : Session) (id : String) (o : Opened) (i : Nat) : Ask ByteArray := do
  let some (start, length) := o.span i | damaged
  let some bytes := o.partFrom i (← range s me id start length) | damaged
  return bytes

end Vault
