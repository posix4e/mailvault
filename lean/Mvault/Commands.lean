import Mvault.Mac
import Mvault.SignIn
import Vault.Search
import Std.Time

/-! # `mvault`

Answers go to standard output, as JSON or with `--text` as text. What a person is asked, and the two things shown to them
once, go to standard error. Nothing is kept on the Mac but an assistant's credential, in the Keychain. -/

namespace Mvault
open Lean Vault CryptoKit

def USAGE : String := "mvault [--origin URL] [--text] [--stdin] [--as ASSISTANT] COMMAND

  sign-in                            signs in to the vault in the browser, as the app does; kept in this Mac's Keychain and
                                     renewed by itself for about a month. It opens no mail: the passphrase does
  sign-in --off                      forgets the sign-in here

  The owner, who is asked for the passphrase each time (--kit: for the recovery kit instead):
    setup [--own]                    sets up an empty vault, with a passphrase made for you (--own: yours)
    passphrase [--own]               a new passphrase; the old one stops at once
    kit                              a new recovery kit; the old one stops at once
    devices                          who can open the vault
    revoke ID... | --all             shuts devices or assistants out
    assistant NAME --read --act --draft [--on DEVICE]
                                     makes an assistant's credential, with those abilities, in this Mac's Keychain
                                     (--on: what `devices` calls this Mac; when that is shut out, so is the assistant)
    import --sign-in                 signs in to the MailVault used until now, to read from it
    import --try N                   reads N messages there from all the years, sends nothing, and says how long all would take
    import                           brings all of its mail here; stopped, or run again later, it goes on where it was
    gmail                            the connected Gmail accounts, and how they are
    gmail connect --client FILE      connects one, with a Google project of your own (run `gmail` first: it says how)
                                     (--client -: the file on standard input)
    gmail disconnect ADDRESS         stops fetching from it; the mail already here stays
    gmail retry                      tries again what could not be fetched
    tidy                             puts the search words of recent mail together, as the app does by itself now and then
    sending DOMAIN...                lets mail be sent from domains of yours at Cloudflare, once they keep no text of it
    sending DOMAIN... --preview-off  the same, the owner saying Email preview is off, so only the passphrase is asked
    sending DOMAIN... --off          and no longer
    did ASSISTANT                    what an assistant did, and when
    --as ASSISTANT token             gives that assistant a service token of Cloudflare Access's, so that it goes on when
                                     your own sign-in has run out; it is typed, tried and kept in this Mac's Keychain
    --as ASSISTANT token --off       forgets it here (Cloudflare still knows it: delete it there too)
    expiry [DAYS]                    how long mail is kept when nobody keeps it; a change is for mail still to come
    rules                            the rules for future mail, newest first: whom each is for, what it does, when it was
                                     made and how much it caught
    rule ADDRESS|@DOMAIN --done|--expire30
                                     from now on its new mail arrives done, with no notification, or done and expiring 30
                                     days after it came (@DOMAIN: all of it and the domains under it, never a provider
                                     anyone can have an address at, nor your own); Junk and a contact's address come first
    rule ADDRESS|@DOMAIN --off       no rule any more; what it caught stays where it is
    ruled ADDRESS|@DOMAIN [-n N]     what that rule caught, newest first, expired mail too

  The owner, or with --as an assistant:
    list [-n N]                      the newest mail in the Inbox
    search WORDS [-n N]              all mail but Junk, newest first: words, \"a phrase\", -word, from: to: subject: list: before:
                                     after: has:attachment has:invite is:done in:sent ... as in the app
    show ID [--part N --to FILE]     a message, or one of its attachments into a file (--to -: to standard output)
    done|undone|toread|untoread|unsnooze|unkeep ID...
    snooze ID... --until TIME        TIME as 2026-12-24T08:00 here, or milliseconds since 1970
    keep ID... [--until TIME]        for ever, or until then
    junk|phishing|notjunk ID...      reports messages, or takes that back
    boxes                            your addresses that are set aside in boxes
    box ADDRESS [--off]              sets one aside, or releases it
    health                           what needs you, and how much mail there is
    undo OPERATION                   takes back exactly that one
    drafts                           what is written and not sent
    draft --from A --to WHO [--cc WHO] [--subject S] --body FILE
                                     writes a draft, which only the owner can send, in the app (--body -: from standard input)
    draft --reply ID [--all] --body FILE
                                     answers that message: whom it goes to, the subject and the quoted text are filled in
                                     (--all: everybody it went to)
    draft ID ...                     changes that one, the same way; what is not named stays
    undraft ID                       deletes it

  An assistant alone:
    --as ASSISTANT mcp               its commands as tools for a program on this Mac, such as Claude Code, over MCP on
                                     standard input and output; none of them sends

  selftest                           checks this build's encryption against published vectors

$MAILVAULT_ORIGIN names the vault when --origin does not. --stdin reads what would be typed from standard input."

structure Options where
  origin : String := ""
  text : Bool := false
  stdin : Bool := false
  kit : Bool := false
  as' : Option String := none
  flags : List String := []
  values : List (String × String) := []
  words : List String := []
  /-- A draft's text, when it did not come from the file that `--body` names (Mvault/Mcp.lean). -/
  written : Option String := none

/-- `--name` with a value, or alone. -/
private def withValue : List String := ["-n", "--part", "--to", "--until", "--try", "--from", "--client", "--cc", "--subject", "--body", "--on", "--reply"]
private def alone : List String := ["--own", "--all", "--read", "--act", "--draft", "--sign-in", "--off", "--preview-off", "--done", "--expire30"]

def parse (args : List String) (o : Options := {}) : Except String Options :=
  match args with
  | [] => .ok { o with words := o.words.reverse }
  | "--text" :: r => parse r { o with text := true }
  | "--stdin" :: r => parse r { o with stdin := true }
  | "--kit" :: r => parse r { o with kit := true }
  | "--origin" :: v :: r => parse r { o with origin := v }
  | "--as" :: v :: r => parse r { o with as' := some v }
  | a :: r =>
    if alone.contains a then parse r { o with flags := a :: o.flags }
    else if withValue.contains a then
      match r with
      | v :: r => parse r { o with values := (a, v) :: o.values }
      | [] => .error s!"{a} needs a value."
    -- what comes after `search` is what is looked for, also when it begins with a minus
    else if a.startsWith "-" && o.words.getLast? != some "search" then .error s!"There is no option {a}."
    else parse r { o with words := a :: o.words }

def ask (o : Options) (prompt : String) : Ask String := do
  orElse (Mac.readSecret o.stdin prompt)
    (fail "no-terminal" "Run this in a terminal: the passphrase is typed, never given on the command line.")

def tell (s : String) : Ask Unit := IO.eprintln s

/-! ## Reaching the vault -/

/-- The vault's address, and whether it is on this Mac itself. HTTPS, except to there. -/
def vaultAt (o : Options) : Ask (String × Bool) := do
  let named ← (IO.getEnv "MAILVAULT_ORIGIN" : IO _)
  let origin := if o.origin.isEmpty then named.getD "" else o.origin
  let origin := (origin.dropEndWhile (· == '/')).toString
  let host := ((origin.splitOn "://").getD 1 "")
  let here := host.startsWith "localhost:" || host.startsWith "127.0.0.1:"
  if origin.isEmpty then fail "no-vault" "Name the vault: --origin https://… or $MAILVAULT_ORIGIN."
  unless origin.startsWith "https://" || (here && origin.startsWith "http://") do fail "no-vault" "The vault's address begins with https://."
  if host.any fun c => c == '/' || c == '@' || c == '?' || c == '#' then fail "no-vault" "Give the vault's address alone, with nothing after the name."
  return (origin, here)

private def tokens (origin : String) : String := "MailVault service token " ++ origin

/-- What shows a service token to Cloudflare Access. -/
private def showing (id secret : String) : Array String := #["cf-access-client-id", id, "cf-access-client-secret", secret]

/-- The service token this Mac keeps for an assistant, if the owner gave it one. -/
private def tokenOf (origin name : String) : Ask (Option (Array String)) := do
  let some kept ← (Mac.keychainGet (tokens origin) name : IO _) | return none
  let some j := (String.fromUTF8? kept).bind (Json.parse · |>.toOption) | fail "bad-token" s!"The service token cannot be read. Give it again: `mvault --as {name} token`."
  return some (showing (← field j "id") (← field j "secret"))

def server (o : Options) : Ask Server := do
  let (origin, here) ← vaultAt o
  if let some name := o.as' then
    if let some access ← tokenOf origin name then return { origin, http := Mac.http, access }
  -- The owner's sign-in, kept by `mvault sign-in`. An assistant with no service token goes in by it too.
  if (← (SignIn.kept origin : IO _)).isSome then return { origin, http := SignIn.http origin, access := #[] }
  if here then return { origin, http := Mac.http, access := if o.as'.isSome then showing "local.access" "local.secret" else #[] }
  -- Without one, Cloudflare's own program's, where there is one: a Mac that signed in with it before goes on
  let out ← orElse (IO.Process.output { cmd := "cloudflared", args := #["access", "token", "-app=" ++ origin] })
    (fail "sign-in" "Sign in first: run `mvault sign-in`.")
  let token := out.stdout.trimAscii.toString
  if out.exitCode != 0 ∨ (token.splitOn ".").length != 3 then
    fail "sign-in" "Sign in first: run `mvault sign-in`."
  return { origin, http := Mac.http, access := #["cf-access-token", token] }

/-- The owner's sign-in (CLI-29). `--off`: forgets it here. -/
def ownSignIn (o : Options) : Ask Json := do
  let (origin, here) ← vaultAt o
  if o.flags.contains "--off" then
    Mac.keychainDelete SignIn.SERVICE origin
    return Json.mkObj [("ok", true), ("signed in", false)]
  SignIn.signIn origin here (IO.eprintln ·)
  return Json.mkObj [("ok", true), ("signed in", true)]

private def service (s : Server) : String := "MailVault assistant " ++ s.origin

/-- The passphrase or the kit, typed and worked into what opens the vault. -/
def opener (s : Server) (o : Options) : Ask Opener := do
  if o.kit then
    match (kitOf? (← ask o "Recovery kit: ")).bind Opener.ofKit with
    | some k => return k
    | none => fail "bad-kit" "That is not a recovery kit: 36 letters and digits in nine groups. Look for one that was read wrongly."
  else
    let (salt, rounds) ← recipe s
    match settle (← ask o "Passphrase: ") with
    | .error e => fail "bad-passphrase" e
    | .ok p => match Opener.ofPassphrase p salt rounds with
      | some w => return w
      | none => fail "unavailable" "The passphrase could not be worked into a key."

/-- What this Mac keeps for an assistant: its credential, and its key. -/
def keptFor (s : Server) (name : String) : Ask Json := do
  let some kept ← (Mac.keychainGet (service s) name : IO _) | fail "no-assistant" s!"This Mac has no assistant \"{name}\" for this vault. The owner makes one with `mvault assistant`."
  let some j := (String.fromUTF8? kept).bind (Json.parse · |>.toOption) | fail "no-assistant" "Its credential cannot be read. Make it again."
  return j

def credentialOf (s : Server) (o : Options) : Ask ByteArray := do bytesField (← keptFor s (o.as'.getD "")) "secret"

/-- One half of a service token as Cloudflare shows it, with or without the name of its header. It goes into a header, so
nothing is taken but visible ASCII. -/
def tokenPart (typed : String) : Option String :=
  let part := ((typed.splitOn ":").getLastD "").trimAscii.toString
  if part.isEmpty || part.length > 256 || part.any (fun c => c.toNat ≤ 32 || c.toNat ≥ 127) then none else some part

/-- A service token for an assistant (CLI-17). It is kept only once the vault has answered to it. It opens no mail, and
the vault does not take it for the owner. -/
def token (o : Options) : Ask Json := do
  let some name := o.as' | fail "bad-request" "Say whose: `mvault --as NAME token`."
  let (origin, _) ← vaultAt o
  if o.flags.contains "--off" then
    Mac.keychainDelete (tokens origin) name
    return Json.mkObj [("ok", true), ("assistant", name), ("token", false)]
  let credential ← bytesField (← keptFor { origin, http := Mac.http, access := #[] } name) "secret"
  let some id := tokenPart (← ask o "Service token's Client ID: ") | fail "bad-token" "That is not a Client ID. Copy it as Cloudflare shows it."
  let some secret := tokenPart (← ask o "Its Client Secret: ") | fail "bad-token" "That is not a Client Secret. Copy it as Cloudflare shows it."
  let s : Server := { origin, http := Mac.http, access := showing id secret }
  let _ ← s.json "GET" "/api/me" credential
  Mac.keychainPut (tokens origin) name (Json.mkObj [("id", id), ("secret", secret)]).compress.toUTF8
  return Json.mkObj [("ok", true), ("assistant", name), ("token", true)]

/-- The owner, who gives the passphrase now (CLI-13); or the assistant that `--as` names. -/
def session (s : Server) (o : Options) : Ask Session := do
  match o.as' with
  | none => unlock s (← opener s o)
  | some name =>
    let j ← keptFor s name
    let credential ← bytesField j "secret"
    let me ← s.json "GET" "/api/me" credential
    unless (← field (α := List String) me "abilities").contains "read" do return { credential, ring := [] }
    let some key := PrivateKey.ofBytes? (← bytesField j "key") | fail "no-assistant" "Its credential cannot be read. Make it again."
    return { credential, ring := ← openRing (← s.json "GET" "/api/keys" credential) (← field j "id") key }

/-! ## The owner's acts -/

/-- A passphrase made here, or the owner's own if it is strong enough (KEY-01). -/
def choose (o : Options) (salt : ByteArray) : Ask Opener := do
  let p ← if o.flags.contains "--own" then
      match settle (← ask o "New passphrase: ") with
      | .error e => fail "bad-passphrase" e
      | .ok p =>
        if worth p < LEAST_WORTH then
          fail "weak-passphrase" "That passphrase could be guessed by someone who copied the stored data. Use six or more random words, or let `mvault` make one."
        pure p
    else do
      let p ← (generated : IO _)
      tell s!"\nYour passphrase, shown this once:\n\n    {p}\n\nWrite it down, or put it in your password manager, before you go on."
      pure p
  match settle (← ask o "Type it again: ") with
  | .ok q => unless q == p do fail "no-match" "The two are not the same. Nothing was changed."
  | .error e => fail "bad-passphrase" e
  match Opener.ofPassphrase p salt ROUNDS with
  | some w => return w
  | none => fail "unavailable" "The passphrase could not be worked into a key."

/-- A new kit, shown once. Two of its groups are asked back, so that what was written down is known to be it (KEY-02). -/
def newKit (s : Server) (o : Options) : Ask Opener := do
  let k ← (random 20 : IO _)
  let text := kitText k
  tell s!"\nRecovery kit, shown this once. Print it or write it down, and keep it away from this Mac.\n
    Vault    {s.origin}
    Sign-in  the account you use with Cloudflare Access for this vault
    Kit      {text}\n
Whoever holds it can read all your mail, if they can also sign in as you or have a copy of the stored data.
If you lose both the kit and the passphrase, the mail is lost: nobody can open it for you."
  let parts := text.splitOn "-"
  let a ← (below 4 : IO _)
  let b := 4 + (← (below 5 : IO _))
  for i in [a, b] do
    let got ← ask o s!"From your copy, group {i + 1} of 9: "
    unless got.trimAscii.toString.toUpper == parts.getD i "" do fail "no-match" "That is not what the kit says. Nothing was changed: run it again, and copy the kit first."
  match Opener.ofKit k with
  | some w => return w
  | none => fail "unavailable" "The kit could not be worked into a key."

/-- Whether a domain's mail is taken in by Cloudflare's Email Routing, which is how it reaches a vault: what `dig` says of
its MX records. -/
def routedHere (mx : String) : Bool :=
  (mx.splitOn "\n").any fun l => (((l.trimAscii.toString.toLower.splitOn " ").getLastD "").dropEndWhile (· == '.')).toString.endsWith ".mx.cloudflare.net"

/-- A sign-in whose codes come by mail to this very vault opens nothing on the day the vault cannot be opened (KEY-03). -/
def checkSignIn (email : String) : Ask Unit := do
  let domain := ((email.splitOn "@").getLastD "").toLower
  unless domain.any (· == '.') && domain.all fun c => c.isAlphanum || c == '.' || c == '-' do
    fail "sign-in" "The vault could not say which address you signed in with."
  let out ← orElse (IO.Process.output { cmd := "/usr/bin/dig", args := #["+short", "+time=5", "+tries=2", "MX", domain ++ "."] })
    (fail "no-connection" s!"Where mail to {domain} goes could not be looked up. Nothing was set up.")
  if out.exitCode != 0 then fail "no-connection" s!"Where mail to {domain} goes could not be looked up. Nothing was set up."
  if routedHere out.stdout then
    fail "sign-in-in-vault" s!"You signed in as {email}, and mail to {domain} goes through Cloudflare, as this vault's own mail does. If you lost your devices, the code to sign in could arrive only in the vault you cannot open. Sign in with an address somewhere else, and run this again."

def setup (s : Server) (o : Options) : Ask Json := do
  let vault ← s.json "GET" "/api/vault"
  if ← field (α := Bool) vault "setUp" then fail "already-set-up" "This vault is set up already. `mvault passphrase` changes the passphrase."
  checkSignIn (← field vault "signIn")
  tell "A vault's mail can be opened with its passphrase or its recovery kit, and with nothing else.
Someone who copied the stored data could guess at the passphrase without limit: only its strength stops them."
  let salt ← (random 16 : IO _)
  let w ← choose o salt
  let k ← newKit s o
  Vault.setUp s w k salt ROUNDS
  return Json.mkObj [("ok", true), ("vault", s.origin)]

def change (s : Server) (o : Options) (kit : Bool) : Ask Json := do
  let by' ← opener s o
  let me ← unlock s by'
  let salt ← (random 16 : IO _)
  let next ← if kit then newKit s o else choose o salt
  Vault.replace s me by' next (if kit then [] else [("salt", toBase64 salt), ("rounds", ROUNDS)])
  tell (if kit then "The old kit no longer opens the vault. With an earlier copy of the stored data it still opens the mail that came before now."
    else "The old passphrase no longer opens the vault. With an earlier copy of the stored data it still opens the mail that came before now.")
  return Json.mkObj [("ok", true), ("changed", if kit then "kit" else "passphrase")]

def devices (s : Server) (me : Session) : Ask Json := do
  let (n, all) ← holders s me.credential
  return Json.mkObj [("ok", true), ("key", n), ("holders", Json.arr (all.map fun h =>
    Json.mkObj [("id", h.id), ("kind", h.kind), ("name", h.name), ("abilities", toJson h.abilities), ("made", h.made), ("seen", toJson h.seen)]))]

def shutOut (s : Server) (o : Options) (ids : List String) : Ask Json := do
  let me ← session s o
  let all := (← holders s me.credential).2.toList.filter fun h => h.kind == "device" || h.kind == "assistant"
  let ids := if o.flags.contains "--all" then all.map (·.id) else ids
  if ids.isEmpty then fail "bad-request" "Name who to shut out, by the id that `mvault devices` gives."
  Vault.revoke s me.credential ids
  let with' := goWith all ids
  unless with'.isEmpty do tell s!"With it went the assistants set up there: {", ".intercalate (with'.map (·.name))}."
  let ids := ids ++ with'.map (·.id)
  -- What this Mac kept for an assistant that is shut out is of no more use.
  for h in all do
    if ids.contains h.id && h.kind == "assistant" then
      let kept ← (Mac.keychainGet (service s) h.name : IO _)
      if ((kept.bind String.fromUTF8?).bind (Json.parse · |>.toOption)).any fun j => (j.getObjValAs? String "id").toOption == some h.id then
        Mac.keychainDelete (service s) h.name
        Mac.keychainDelete (tokens s.origin) h.name
  tell "Shut out. It can do nothing at the vault, and opens no mail that arrives from now on.
A lost device may still show the mail it already had: this cannot take that back."
  return Json.mkObj [("ok", true), ("revoked", toJson ids)]

def assistant (s : Server) (o : Options) (name : String) : Ask Json := do
  let abilities := ["read", "draft", "act"].filter fun a => o.flags.contains ("--" ++ a)
  if abilities.isEmpty then fail "bad-request" "Say what it may do: --read, --draft, --act."
  if (← (Mac.keychainGet (service s) name : IO _)).isSome then fail "name-taken" "This Mac has an assistant of that name for this vault. Revoke it first, or choose another name."
  if abilities.contains "read" then
    tell "With --read, the service that runs this assistant will see whatever it reads.
A hostile program running as you on this Mac could take its key, and read the mail with it."
    if (← ask o "Type yes to go on: ").trimAscii.toString != "yes" then fail "declined" "Nothing was made."
  let me ← session s o
  let devices := (← holders s me.credential).2.toList.filter (·.kind == "device")
  -- which of them this Mac is: what it is told, or the only one that goes by the name a Mac has at first
  let on ← match o.values.lookup "--on" with
    | some d => match devices.filter fun h => h.id == d || h.name == d with
      | [h] => pure (some h)
      | [] => fail "unknown" s!"The vault has no device \"{d}\". `mvault devices` lists them."
      | _ => fail "bad-request" s!"The vault has several devices called \"{d}\". Give its id, from `mvault devices`."
    | none => match devices.filter (·.name == "Mac") with | [h] => pure (some h) | _ => pure none
  let h ← addAssistant s me name abilities (on.map (·.id))
  tell <| match on with
    | some d => s!"If \"{d.name}\" is removed from the vault, this assistant goes with it."
    | none => "It belongs to none of the vault's devices: it stays until you remove it by itself."
  let kept := Json.mkObj [("id", h.id), ("secret", toBase64 h.secret), ("key", toBase64 h.key.toBytes)]
  Mac.keychainPut (service s) name kept.compress.toUTF8
  return Json.mkObj [("ok", true), ("assistant", name), ("id", h.id), ("abilities", toJson abilities)]

/-! ## Mail -/

private def nat (j : Json) (n : String) : Option Nat := (j.getObjValAs? Nat n).toOption

export SignIn (nowMs)

/-- What came from outside is under `untrusted` and nowhere else (CLI-11). -/
def itemJson (i : Item) : Json :=
  let facts := ["arrived", "expires", "done", "snooze", "toread", "junk", "kept", "addresses"].filterMap fun k => ((i.json.getObjVal? k).toOption.map (k, ·))
  Json.mkObj ([("id", Json.str i.id)] ++ facts ++ match i.envelope with
    | some e => [("untrusted", Json.mkObj (["from", "subject", "preview", "attachments"].filterMap fun k => (e.getObjVal? k).toOption.map (k, ·)))]
    | none => [("error", "could-not-be-opened")])

def list (s : Server) (o : Options) : Ask Json := do
  let n := ((o.values.lookup "-n").bind (·.toNat?)).getD 20
  let me ← session s o
  let all ← newest s me
  let now ← (nowMs : IO _)
  let inbox := all.filter fun i =>
    ((i.json.getObjValAs? String "folder").toOption == some "in" || (i.json.getObjValAs? Bool "returned").toOption == some true) && (i.json.getObjValAs? Bool "boxed").toOption != some true && (nat i.json "done").isNone && (nat i.json "snooze").all (· ≤ now)
      && (i.json.getObjValAs? String "junk").toOption.isNone && (nat i.json "expires").all (· > now)
  return Json.mkObj [("ok", true), ("messages", Json.arr ((inbox.extract 0 n).map itemJson)),
    -- The vault gives its newest 500: older mail may be in the Inbox too, and the answer says so.
    ("incomplete", Json.bool (inbox.size > n || all.size ≥ 500))]

/-- How far this Mac's clock is ahead of UTC. -/
private def zone : IO Int := do
  let z := (← IO.Process.output { cmd := "/bin/date", args := #["+%z"] }).stdout.trimAscii.toString
  let n := ((z.drop 1).toString.toNat?).getD 0
  let ms : Int := ((n / 100 * 60 + n % 100) * 60000 : Nat)
  return if z.startsWith "-" then -ms else ms

/-- The same search as the app's (SRCH-10). -/
def findLine (s : Server) (o : Options) (line : String) (shelf : Shelf := {}) (told : Progress → IO Bool := fun _ => pure true) : Ask Json := do
  let n := ((o.values.lookup "-n").bind (·.toNat?)).getD 20
  let q := Vault.parse (← (zone : IO _)) line
  if q.isEmpty then fail "bad-request" "Say what to look for."
  let me ← session s o
  let p ← Vault.search s me q (← (nowMs : IO _)) n shelf told
  let items ← (p.items.extract 0 n).mapM fun i => do
    let id ← field (α := String) i "id"
    return itemJson { id, json := i, envelope := openEnvelope me.ring id (← field i "epoch") (← bytesField i "envelope") }
  -- it says how far it looked, and never that there is nothing while there is more to look through (SRCH-06)
  return Json.mkObj ([("ok", Json.bool true), ("messages", Json.arr items), ("incomplete", Json.bool (!p.whole || p.items.size > n)), ("looked", toJson p.looked), ("of", toJson p.total)] ++
    (p.oldest.map fun t => ("lookedBackTo", toJson t)).toList)

def find (s : Server) (o : Options) (said : List String) : Ask Json :=
  -- the shell has taken the quotes away from what stood in them
  findLine s o <| " ".intercalate (said.map fun w => if w.contains ' ' && !w.contains '"' then
    (match w.splitOn ":" with | [f, v] => if f.contains ' ' then s!"\"{w}\"" else s!"{f}:\"{v}\"" | _ => s!"\"{w}\"") else w)

private def TEXT_LIMIT : Nat := 100000

def «show» (s : Server) (o : Options) (id : String) : Ask Json := do
  let me ← session s o
  let m ← message s me id
  match o.values.lookup "--part" with
  | some n =>
    let some file := o.values.lookup "--to" | fail "bad-request" "Say which file to write it to: --to FILE."
    let some i := n.toNat? | fail "bad-request" "--part takes the number that `mvault show` gives."
    let some bytes := (if i + 1 < m.parts.size then m.part i else none) | fail "unknown" "This message has no such part."
    -- standard output is the attachment's alone then, and the answer is standard error's
    if file == "-" then
      (do let out ← IO.getStdout; out.write bytes; out.flush : IO _)
      tell (Json.mkObj [("ok", true), ("bytes", bytes.size)]).compress
      return Json.null
    if ← System.FilePath.pathExists file then fail "file-exists" "There is a file of that name already. Choose another."
    orElse (IO.FS.writeBinFile file bytes) (fail "no-file" "That file could not be written. The `mvault` inside the Mac app writes no file of yours: give --to - and send its output where you want it.")
    return Json.mkObj [("ok", true), ("file", file), ("bytes", bytes.size)]
  | none =>
    let some body := ((m.part 0).bind String.fromUTF8?).bind (Json.parse · |>.toOption) | fail "damaged" "This message could not be opened. The others are not touched."
    let text := (body.getObjValAs? String "text").toOption.getD ""
    let header (n : String) := ((body.getObjValAs? (Array (Array String)) "headers").toOption.getD #[]).findSome? fun h => if h.getD 0 "" == n then h[1]? else none
    let parts := (m.parts.extract 1 (m.parts.size - 1)).mapIdx fun i p => Json.mkObj [("part", toJson (i + 1)), ("name", p.name), ("type", p.type), ("bytes", p.bytes)]
    return Json.mkObj [("ok", true), ("id", id), ("cut", Json.bool (text.length > TEXT_LIMIT)), ("untrusted", Json.mkObj
      [("from", toJson (header "from")), ("to", toJson (header "to")), ("date", toJson (header "date")), ("subject", toJson (header "subject")),
       ("text", (text.take TEXT_LIMIT).toString), ("attachments", Json.arr parts)])]

/-- A time as a person here writes it, or milliseconds. -/
def timeOf (t : String) : Ask Nat := do
  if let some n := t.toNat? then return n
  let out ← (IO.Process.output { cmd := "/bin/date", args := #["-j", "-f", "%Y-%m-%dT%H:%M", t, "+%s"] } : IO _)
  match out.exitCode, out.stdout.trimAscii.toString.toNat? with
  | 0, some n => return n * 1000
  | _, _ => fail "bad-request" "Write a time as 2026-12-24T08:00."

def act (s : Server) (o : Options) (what : String) (ids : List String) : Ask Json := do
  let until' ← (o.values.lookup "--until").mapM timeOf
  let body ← match what, ids, until' with
    | "undo", [op], none => pure [("act", Json.str what), ("of", op)]
    | "undo", _, _ => fail "bad-request" "Name one operation to take back, as the command that made it said."
    | _, [], _ => fail "bad-request" "Name the messages, by the ids that `mvault list` gives."
    | "snooze", _, none => fail "bad-request" "Say until when: --until 2026-12-24T08:00."
    | "snooze", _, some t => pure [("act", Json.str what), ("ids", toJson ids), ("until", t)]
    | "keep", _, t => pure [("act", Json.str what), ("ids", toJson ids), ("until", toJson t)]
    | _, _, some _ => fail "bad-request" s!"{what} takes no --until."
    | "junk", _, none => pure [("act", Json.str "junk"), ("ids", toJson ids), ("as", "spam")]
    | "phishing", _, none => pure [("act", Json.str "junk"), ("ids", toJson ids), ("as", "phishing")]
    | _, _, none => pure [("act", Json.str what), ("ids", toJson ids)]
  let me ← session s o
  let op := hexOf (← (random 16 : IO _))
  let j ← s.json "POST" "/api/ops" me.credential (Json.mkObj [("op", op), ("do", Json.mkObj body)])
  return Json.mkObj [("ok", true), ("operation", op), ("changed", ← field (α := Json) j "changed"), ("skipped", ← field (α := Json) j "skipped")]

end Mvault
