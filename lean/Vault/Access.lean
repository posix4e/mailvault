import Lean.Data.Json
import CryptoKit
import Vault.Bytes
import Vault.Form
import Std.Sync.Mutex

/-! # The owner's sign-in, through Cloudflare Access

As any program does that asks a person to sign in with a browser (OAuth 2.1): the vault's address says who signs people in
(RFC 9728), that server says where (RFC 8414), the app registers itself (RFC 7591), and the browser comes back with a code
that is worth nothing without the secret this device kept (PKCE). What is kept is a token for `Authorization` and one to
renew it. Neither opens any mail.

Where the browser comes back to is the caller's: the app has an address that Apple hands to it alone (`App/Access.lean`),
and `mvault` one on the Mac itself that nothing else can reach (`Mvault/SignIn.lean`). -/

namespace Vault.Access
open Lean Vault CryptoKit

/-- method, address, headers, body: the status and the answer. -/
abbrev Http := String → String → Array String → ByteArray → IO (Nat × ByteArray)

structure Tokens where
  access : String
  refresh : Option String := none
  expires : Option Nat := none
  client : String
  endpoint : String
  resource : Option String := none
  deriving ToJson, FromJson, BEq, Inhabited

def Tokens.stale (t : Tokens) (now : Nat) : Bool := t.expires.any (· ≤ now + 60000)

export Vault.Form (url64 encode form decode query)

private def get (http : Http) (url : String) : IO Json := do
  let (status, body) ← http "GET" url #["accept", "application/json"] .empty
  unless status == 200 do throw (IO.userError s!"the sign-in server answered {status}")
  match (String.fromUTF8? body).bind (Json.parse · |>.toOption) with
  | some j => return j
  | none => throw (IO.userError "the sign-in server answered something else")

private def str? (j : Json) (k : String) : Option String := (j.getObjValAs? String k).toOption

/-- Only over HTTPS: what is sent there ends up being the owner's sign-in. `here`: a vault on this Mac itself, which signs
people in at its own address and nowhere else. -/
private def secure (here : Option String) (u : String) : IO String := do
  unless u.startsWith "https://" || here.any (fun o => u == o || u.startsWith (o ++ "/")) do throw (IO.userError "the sign-in server is not a secure address")
  return u

structure Pending where
  url : String
  state : String
  verifier : String
  client : String
  endpoint : String
  resource : Option String
  redirect : String

/-- `redirect`: where the browser comes back to. `name`: what the sign-in server calls this program. -/
def start (http : Http) (origin redirect : String) (name : String := "MailVault") (here : Bool := false) : IO Pending := do
  let secure := secure (if here then some origin else none)
  let who ← get http s!"{origin}/.well-known/oauth-protected-resource"
  let server ← secure (((who.getObjValAs? (List String) "authorization_servers").toOption.bind (·.head?)).getD origin)
  let host := "/".intercalate ((server.splitOn "/").take 3)
  let path := "/".intercalate ((server.splitOn "/").drop 3)
  let j ← get http s!"{host}/.well-known/oauth-authorization-server{if path.isEmpty then "" else "/" ++ path}"
  let some authorize := str? j "authorization_endpoint" | throw (IO.userError "the sign-in server names no page")
  let some endpoint := str? j "token_endpoint" | throw (IO.userError "the sign-in server names no token address")
  let some register := str? j "registration_endpoint" | throw (IO.userError "the sign-in server takes no new app")
  let (_, _, _) := (← secure authorize, ← secure endpoint, ← secure register)
  let body := Json.mkObj [("client_name", Json.str name), ("redirect_uris", toJson [redirect]), ("grant_types", toJson ["authorization_code", "refresh_token"]),
    ("response_types", toJson ["code"]), ("token_endpoint_auth_method", "none")]
  let (status, got) ← http "POST" register #["content-type", "application/json", "accept", "application/json"] body.compress.toUTF8
  let some client := ((String.fromUTF8? got).bind (Json.parse · |>.toOption)).bind (str? · "client_id") | throw (IO.userError s!"the sign-in server did not take this app ({status})")
  let verifier := url64 (← random 32)
  let state := url64 (← random 24)
  let resource := str? who "resource"
  let q := form ([("response_type", "code"), ("client_id", client), ("redirect_uri", redirect), ("state", state), ("code_challenge", url64 (sha256 verifier.toUTF8)),
    ("code_challenge_method", "S256")] ++ (resource.map (("resource", ·))).toList)
  return { url := authorize ++ (if authorize.any (· == '?') then "&" else "?") ++ q, state, verifier, client, endpoint, resource, redirect }

private def tokens (http : Http) (endpoint client : String) (resource : Option String) (now : Nat) (old : Option String) (fields : List (String × String)) : IO (Option Tokens) := do
  let body := form (fields ++ [("client_id", client)] ++ (resource.map (("resource", ·))).toList)
  let (status, got) ← http "POST" endpoint #["content-type", "application/x-www-form-urlencoded", "accept", "application/json"] body.toUTF8
  -- a refusal is an answer: this sign-in is over. Anything else is a fault, and says nothing about it
  if status == 400 || status == 401 then return none
  unless status == 200 do throw (IO.userError s!"the sign-in server answered {status}")
  let some j := (String.fromUTF8? got).bind (Json.parse · |>.toOption) | throw (IO.userError "the sign-in server answered something else")
  let some access := str? j "access_token" | throw (IO.userError "the sign-in server gave no token")
  return some { access, refresh := str? j "refresh_token" <|> old, expires := ((j.getObjValAs? Nat "expires_in").toOption).map fun s => now + s * 1000, client, endpoint, resource }

/-- The code the browser came back with, for the sign-in itself. -/
def trade (http : Http) (p : Pending) (code : String) (now : Nat) : IO Tokens := do
  match ← tokens http p.endpoint p.client p.resource now none [("grant_type", "authorization_code"), ("code", code), ("redirect_uri", p.redirect), ("code_verifier", p.verifier)] with
  | some t => return t
  | none => throw (IO.userError "the sign-in server did not take the answer")

/-- What the browser came back with. The state says that it is this sign-in's answer, and nobody else's. -/
def finish (http : Http) (p : Pending) (callback : String) (now : Nat) : IO Tokens := do
  let q := query callback
  unless q.lookup "state" == some p.state do throw (IO.userError "the browser came back from another sign-in")
  let some code := q.lookup "code" | throw (IO.userError "the sign-in was not completed")
  trade http p code now

/-- A new token from the old one's renewal. `none`: the sign-in has run out, and the person has to do it again (KEY-16). -/
def renew (http : Http) (t : Tokens) (now : Nat) : IO (Option Tokens) := do
  let some r := t.refresh | return none
  tokens http t.endpoint t.client t.resource now (some r) [("grant_type", "refresh_token"), ("refresh_token", r)]

/-- The sign-in as it is now, renewed if it is about to run out: by one at a time, since a renewal is good for one use.
Several requests at once each gave the same one, and all but the first were told that the sign-in had run out. Whoever
waited takes what the one before brought. `none`: there is none, or it is over. -/
def current (lock : Std.BaseMutex) (read : IO (Option Tokens)) (keep : Tokens → IO Unit) (http : Http) (now : IO Nat) : IO (Option Tokens) := do
  lock.lock
  try
    let some t ← read | return none
    if !t.stale (← now) then return some t
    let some fresh ← renew http t (← now) | return none
    keep fresh
    return some fresh
  finally lock.unlock

end Vault.Access
