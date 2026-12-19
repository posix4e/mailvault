import Mvault.Commands
import Std.Async.TCP
import Std.Async.Timer
import Vault.Form

/-! # `mvault gmail`: connecting a Gmail account (GML-01)

Google lets a person's own project read their mail without Google's review, so each owner has a project of their own, with a
client of the "Desktop app" kind. Google's sign-in is in the browser, and comes back to this Mac at an address only it can
reach. What comes back is a code, worth nothing without the verifier made here; both go to the vault, which trades them for
the lasting credential. That one is never on this Mac. -/

namespace Mvault.Google
open Lean Vault Std.Async CryptoKit

def SCOPE : String := "https://www.googleapis.com/auth/gmail.modify"
def AUTHORIZE : String := "https://accounts.google.com/o/oauth2/v2/auth"
def WAIT : Nat := 5 * 60 * 1000

def HOW : String := "To connect Gmail, the vault needs a Google project of yours, made once:

  1. Open https://console.cloud.google.com/auth/overview signed in as the Gmail account to connect. A project whose audience is
     \"Personal\" works for that account alone and its sign-in does not run out; the one your old MailVault uses will do.
  2. In that project, turn on the Gmail API: https://console.cloud.google.com/apis/library/gmail.googleapis.com
  3. Under Clients, create a client of the type \"Desktop app\", and download its JSON file.
  4. Run:  mvault gmail connect --client ~/Downloads/client_secret_….json
     The file can be deleted afterwards."

/-- The client's id and secret out of the file Google gives. -/
def clientOf? (text : String) : Option (String × String) := do
  let j ← (Json.parse text).toOption
  let c ← (j.getObjVal? "installed").toOption
  return (← (c.getObjValAs? String "client_id").toOption, ← (c.getObjValAs? String "client_secret").toOption)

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

private partial def await (server : TCP.Socket.Server) (state : String) (deadline : Nat) : Async (Option (Option String)) := do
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

def connect (s : Server) (o : Options) : Ask Json := do
  let some file := o.values.lookup "--client" | fail "no-client" HOW
  let some text ← (try some <$> IO.FS.readFile file catch _ => pure none : IO _) | fail "no-client" s!"There is no file {file}."
  let some (client, secret) := clientOf? text | fail "no-client" "That is not the file of a \"Desktop app\" client. Google also makes \"Web application\" clients, which do not work here."
  let me ← session s o
  let verifier := Form.url64 (← (random 48 : IO _))
  let state := Form.url64 (← (random 24 : IO _))
  let server ← orElse TCP.Socket.Server.mk (fail "no-port" "This Mac gave no port to come back to.")
  orElse (server.bind (.v4 { addr := .ofParts 127 0 0 1, port := 0 })) (fail "no-port" "This Mac gave no port to come back to.")
  orElse (server.listen 16) (fail "no-port" "This Mac gave no port to come back to.")
  let port := (← orElse server.getSockName (fail "no-port" "This Mac gave no port to come back to.")).port.toNat
  let redirect := s!"http://127.0.0.1:{port}/"
  let url := AUTHORIZE ++ "?" ++ Form.form [("client_id", client), ("redirect_uri", redirect), ("response_type", "code"), ("scope", SCOPE), ("state", state),
    ("access_type", "offline"), ("prompt", "consent"), ("code_challenge", Form.url64 (CryptoKit.sha256 verifier.toUTF8)), ("code_challenge_method", "S256")]
  tell s!"Sign in to Google in the browser, as the account to connect. If no page opened, open this one:\n{url}"
  if (← (IO.getEnv "MAILVAULT_NO_BROWSER" : IO _)).isNone then
    discard <| (try some <$> IO.Process.output { cmd := "/usr/bin/open", args := #[url] } catch _ => pure none : IO _)
  let code ← match ← ((await server state ((← IO.monoMsNow) + WAIT)).block : IO _) with
    | some (some c) => pure c
    | some none => fail "sign-in" "The sign-in to Google was not completed. Nothing was connected."
    | none => fail "sign-in" "Nobody came back from Google in five minutes. Nothing was connected."
  let j ← match ← ((attemptJson s me.credential (Json.mkObj [("client", client), ("secret", secret), ("code", code), ("verifier", verifier), ("redirect", redirect)])) : IO (Json ⊕ Failure)) with
    | .inl j => pure j
    | .inr f => match f.code with
      | "scope" => fail "scope" "The box that lets MailVault read and change mail was not ticked at Google. Run it again, and tick it."
      | "refused" => fail "refused" "Google did not accept this client. Check that the file is of a \"Desktop app\" client and that the Gmail API is turned on in its project."
      | "not-configured" => fail "not-configured" "The vault has no secret to seal Gmail's credential with: GMAIL_SECRET is not set on its Worker."
      | _ => throw f
  return Json.mkObj [("ok", true), ("connected", ← field (α := String) j "address"), ("next", "New mail there is fetched every five minutes. Nothing in Gmail is changed.")]
where
  -- a sum and not an `Except`, which `Ask` would take for an answer of its own
  attemptJson (s : Server) (credential : ByteArray) (body : Json) : IO (Json ⊕ Failure) := do
    match ← (s.json "POST" "/api/gmail/connect" credential body).run with
    | .ok j => return .inl j
    | .error f => return .inr f

def status (s : Server) (o : Options) : Ask Json := do
  let j ← s.json "GET" "/api/gmail" (← session s o).credential
  let accounts ← field (α := Array Json) j "accounts"
  return Json.mkObj ([("ok", Json.bool true), ("accounts", Json.arr accounts)] ++ if accounts.isEmpty then [("next", Json.str HOW)] else [])

def disconnect (s : Server) (o : Options) (address : String) : Ask Json := do
  let j ← s.json "POST" "/api/gmail/disconnect" (← session s o).credential (Json.mkObj [("address", address)])
  let revoked ← field (α := Bool) j "revoked"
  return Json.mkObj ([("ok", Json.bool true), ("disconnected", Json.str address), ("note", Json.str "The mail already here stays.")]
    ++ if revoked then [] else [("next", Json.str "Google could not be told. Remove MailVault yourself at https://myaccount.google.com/permissions")])

end Mvault.Google
