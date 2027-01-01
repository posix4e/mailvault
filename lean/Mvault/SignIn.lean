import Mvault.Mac
import Vault.Access
import Std.Async.TCP
import Std.Async.Timer
import Std.Time

/-! # `mvault sign-in`: the owner's sign-in to the vault, without another program (CLI-29)

The sign-in is `Vault/Access.lean`'s, as the app's is. The browser comes back to this Mac itself, at an address that only
this Mac can reach and that is open for this one sign-in (RFC 8252). What is kept is in the Keychain: a token that
Cloudflare Access lets through, and one to renew it. Neither opens any mail. -/

namespace Mvault.SignIn
open Lean Vault Std.Async

def WAIT : Nat := 5 * 60 * 1000

/-! ## Where a browser comes back to -/

/-- The code in a request's first line, if it is this sign-in coming back; `some none`: it came back without one. -/
def codeIn? (state line : String) : Option (Option String) :=
  match line.trimAscii.toString.splitOn " " with
  | ["GET", target, _] =>
    let q := Form.query target
    if (target.splitOn "?").headD "" == "/" && q.lookup "state" == some state then some (q.lookup "code") else none
  | _ => none

private def page (status title : String) : ByteArray :=
  let body := s!"<!doctype html><meta charset=utf-8><title>MailVault</title><body style=\"font:17px system-ui;margin:20vh auto;max-width:30em\"><p>{title}</p>"
  s!"HTTP/1.1 {status}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {body.utf8ByteSize}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n{body}".toUTF8

private def millis (n : Nat) : Std.Time.Millisecond.Offset := .ofNat n

/-- The first line a connection says, if it says one soon: a browser opens some that it never uses. -/
private partial def firstLine (c : TCP.Socket.Client) (by' : Nat) (soFar : ByteArray := .empty) : Async String := do
  if soFar.data.contains 10 || soFar.size > 16384 then return ((String.fromUTF8? soFar).getD "").splitOn "\n" |>.headD ""
  let now ← IO.monoMsNow
  if now ≥ by' then return ""
  match ← Selectable.one #[.case (c.recvSelector 4096) (fun b => pure b), .case (← Selector.sleep (millis (by' - now))) (fun _ => pure none)] with
  | some b => firstLine c by' (soFar ++ b)
  | none => return ""

/-- Whoever comes back with this sign-in's state, and what they brought; `none`: nobody in time. -/
partial def await (server : TCP.Socket.Server) (state : String) (deadline : Nat) : Async (Option (Option String)) := do
  let now ← IO.monoMsNow
  if now ≥ deadline then return none
  let some c ← Selectable.one #[.case server.acceptSelector (fun c => pure (some c)), .case (← Selector.sleep (millis (deadline - now))) (fun _ => pure none)] | return none
  let got ← try pure (codeIn? state (← firstLine c ((← IO.monoMsNow) + 3000))) catch _ => pure none
  try
    c.send (match got with
      | some (some _) => page "200 OK" "Signed in. This page can be closed: the rest is in the terminal."
      | some none => page "200 OK" "The sign-in was not completed. This page can be closed."
      | none => page "404 Not Found" "Nothing is here.")
    c.shutdown
  catch _ => pure ()
  match got with | some g => return some g | none => await server state deadline

/-- A port on this Mac that only this Mac reaches, and its address. -/
def listen : Ask (TCP.Socket.Server × String) := do
  let none' {α : Type} : Ask α := fail "no-port" "This Mac gave no port to come back to."
  let server ← orElse TCP.Socket.Server.mk none'
  orElse (server.bind (.v4 { addr := .ofParts 127 0 0 1, port := 0 })) none'
  orElse (server.listen 16) none'
  let port := (← orElse server.getSockName none').port.toNat
  return (server, s!"http://127.0.0.1:{port}/")

/-- Shows the page in the browser, unless a check is the browser (`MAILVAULT_NO_BROWSER`). -/
def browse (url : String) : IO Unit := do
  if (← IO.getEnv "MAILVAULT_NO_BROWSER").isNone then
    discard <| (try some <$> IO.Process.output { cmd := "/usr/bin/open", args := #[url] } catch _ => pure none : IO _)

/-! ## What is kept -/

def SERVICE : String := "MailVault sign-in"

def nowMs : IO Nat := do
  let t ← Std.Time.Timestamp.now
  return t.toMillisecondsSinceUnixEpoch.val.toNat

def kept (origin : String) : IO (Option Access.Tokens) := do
  let some b ← Mac.keychainGet SERVICE origin | return none
  return ((String.fromUTF8? b).bind (Json.parse · |>.toOption)).bind fun j => (fromJson? j : Except String Access.Tokens).toOption

def keep (origin : String) (t : Access.Tokens) : IO Unit := Mac.keychainPut SERVICE origin (toJson t).compress.toUTF8

initialize held : IO.Ref (Option Access.Tokens) ← IO.mkRef none
initialize renewing : Std.BaseMutex ← Std.BaseMutex.new

/-- The sign-in as it is now, renewed if it is about to run out. A renewal is good for one use, and another `mvault` may
have used it a moment ago: then what that one kept is taken. `none`: there is none, or it is over. -/
def current (origin : String) : IO (Option Access.Tokens) := do
  renewing.lock
  try
    let now ← nowMs
    if let some t ← held.get then
      if !t.stale now then return some t
    let some t ← kept origin | return none
    if !t.stale now then
      held.set (some t)
      return some t
    match ← Access.renew Mac.http t now with
    | some fresh =>
      keep origin fresh
      held.set (some fresh)
      return some fresh
    | none =>
      match ← kept origin with
      | some other =>
        if other.access != t.access && !other.stale now then
          held.set (some other)
          return some other
        else return none
      | none => return none
  finally renewing.unlock

/-- Requests that show the sign-in. One that has run out answers as Cloudflare Access does to nobody: a redirect. -/
def http (origin : String) : Access.Http := fun method url headers body => do
  let some t ← current origin | return (302, .empty)
  let (status, got) ← Mac.http method url (#["authorization", s!"Bearer {t.access}"] ++ headers) body
  -- a 401 that is not the vault's own words is Cloudflare Access saying that the sign-in is over
  let ours := (String.fromUTF8? got).any (·.startsWith "{\"ok\":")
  return (if status == 401 && !ours then 302 else status, got)

/-- Signs in, in the browser, and keeps what came of it. -/
def signIn (origin : String) (here : Bool) (tell : String → IO Unit) : Ask Unit := do
  let (server, redirect) ← listen
  let p ← orElse (Access.start Mac.http origin redirect "MailVault on a Mac (mvault)" here)
    (fail "sign-in" "The vault's sign-in did not take this program. Its Cloudflare Access application must manage OAuth and allow clients that come back to 127.0.0.1 (docs/VAULT.md, \"The owner's sign-in from mvault\").")
  tell s!"Sign in to your vault in the browser. If no page opened, open this one:\n{p.url}"
  browse p.url
  let code ← match ← ((await server p.state ((← IO.monoMsNow) + WAIT)).block : IO _) with
    | some (some c) => pure c
    | some none => fail "sign-in" "The sign-in was not completed. Nothing was kept."
    | none => fail "sign-in" "Nobody came back from the sign-in in five minutes. Nothing was kept."
  let t ← orElse (do Access.trade Mac.http p code (← nowMs)) (fail "sign-in" "The sign-in was not completed. Nothing was kept.")
  orElse (keep origin t) (fail "failed" "The Keychain did not keep the sign-in.")

end Mvault.SignIn
