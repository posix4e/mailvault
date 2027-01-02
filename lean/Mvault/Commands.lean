import Mvault.Mac
import Mvault.SignIn
import Vault.Search
import Vault.Ask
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
    assistant NAME --ask [--act] [--draft]
                                     one that has no key and reads nothing by itself: each thing it asks to read waits
                                     until you allow it in the app on your phone or Mac, or here with `allow`
    asks                             what assistants are asking to read right now
    allow ID [--within SECONDS] | deny ID
                                     allows one request, which is then run here and answered (in 75 seconds at most,
                                     or fewer), or refuses it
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
    --as ASSISTANT ask [--why TEXT] [--search WORDS]... [--show ID]... [--list] [--drafts] [-n N] [--with-text]
                                     for one made with --ask: asks the owner to let it read that, and waits for the
                                     answer. More than one query is a batch, and must say with --why what it is doing
                                     and why. --with-text: the text of what a search or the list finds, 10 at most.
                                     --show ID --part N: an attachment
    --as ASSISTANT ask --why TEXT [--mark WHAT=ID]... [--until TIME] [--undo OPERATION]...
                       [--draft --body FILE|- [--to WHO] [--cc WHO] [--subject TEXT] [--reply ID [--all]]]
                                     asks the owner to have that done: nothing is changed until they allow it, and then
                                     their device does it. WHAT is done, undone, toread, untoread, snooze, unsnooze,
                                     keep or unkeep. A draft waits in Drafts, and only the owner sends it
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
private def withValue : List String := ["-n", "--part", "--to", "--until", "--try", "--from", "--client", "--cc", "--subject", "--body", "--on", "--reply", "--why", "--search", "--show", "--within", "--mark", "--undo"]
private def alone : List String := ["--own", "--all", "--read", "--act", "--draft", "--sign-in", "--off", "--preview-off", "--done", "--expire30", "--ask", "--list", "--drafts", "--with-text"]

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
  let abilities := ["read", "ask", "draft", "act"].filter fun a => o.flags.contains ("--" ++ a)
  if abilities.isEmpty then fail "bad-request" "Say what it may do: --read or --ask, --draft, --act."
  -- one that asks has no key, so it cannot also read by itself (CLI-19)
  if abilities.contains "read" && abilities.contains "ask" then fail "bad-request" "--read or --ask, not both: with --ask it reads only what you allow, each time."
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
  if abilities.contains "ask" then tell "It has no key. What it asks to read waits for you in the app, or for `mvault allow`, each time."
  tell <| match on with
    | some d => s!"If \"{d.name}\" is removed from the vault, this assistant goes with it."
    | none => "It belongs to none of the vault's devices: it stays until you remove it by itself."
  let kept := Json.mkObj [("id", h.id), ("secret", toBase64 h.secret), ("key", toBase64 h.key.toBytes)]
  Mac.keychainPut (service s) name kept.compress.toUTF8
  return Json.mkObj [("ok", true), ("assistant", name), ("id", h.id), ("abilities", toJson abilities)]

/-! ## Mail -/

export SignIn (nowMs)

def list (s : Server) (o : Options) : Ask Json := do
  let n := ((o.values.lookup "-n").bind (·.toNat?)).getD 20
  Ask.listed s (← session s o) (← (nowMs : IO _)) n

/-- How far this Mac's clock is ahead of UTC. -/
private def zone : IO Int := do
  let z := (← IO.Process.output { cmd := "/bin/date", args := #["+%z"] }).stdout.trimAscii.toString
  let n := ((z.drop 1).toString.toNat?).getD 0
  let ms : Int := ((n / 100 * 60 + n % 100) * 60000 : Nat)
  return if z.startsWith "-" then -ms else ms

/-- The same search as the app's (SRCH-10). -/
def findLine (s : Server) (o : Options) (line : String) (shelf : Shelf := {}) (told : Progress → IO Bool := fun _ => pure true) : Ask Json := do
  let n := ((o.values.lookup "-n").bind (·.toNat?)).getD 20
  if (Vault.parse 0 line).isEmpty then fail "bad-request" "Say what to look for."
  Ask.found s (← session s o) (← (zone : IO _)) line (← (nowMs : IO _)) n false shelf told

def find (s : Server) (o : Options) (said : List String) : Ask Json :=
  -- the shell has taken the quotes away from what stood in them
  findLine s o <| " ".intercalate (said.map fun w => if w.contains ' ' && !w.contains '"' then
    (match w.splitOn ":" with | [f, v] => if f.contains ' ' then s!"\"{w}\"" else s!"{f}:\"{v}\"" | _ => s!"\"{w}\"") else w)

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
  | none => Ask.shown id m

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

/-! ## Asking (CLI-19 to CLI-26)

An assistant made with `--ask` holds no key. It seals what it wants to read to the vault's newest key and waits; one of the
owner's devices, or the owner here, allows it, runs it and seals the answer to the assistant (lean/Vault/Ask.lean). -/

/-- What `ask` was told to ask for, in the order it was said: searches and messages first, then the list and the drafts. -/
def requestOf (o : Options) : Ask Ask.Request := do
  let n := ((o.values.lookup "-n").bind (·.toNat?)).getD 20
  let text := o.flags.contains "--with-text"
  let part ← match o.values.lookup "--part" with
    | none => pure none
    | some p => match p.toNat? with | some i => pure (some i) | none => fail "bad-request" "--part takes the number that the message's answer gives."
  let named := o.values.reverse.filterMap fun (k, v) =>
    if k == "--search" then some (Ask.Query.search v n text) else if k == "--show" then some (match part with | some i => Ask.Query.attachment v i 0 | none => Ask.Query.open v) else none
  -- what is to be done comes after what is to be read, in the order it was said
  let until' ← (o.values.lookup "--until").mapM timeOf
  let done ← (o.values.reverse.filter fun (k, _) => k == "--mark" || k == "--undo").mapM fun (k, v) => do
    if k == "--undo" then return Ask.Query.undo v
    match v.splitOn "=" with
    | [what, id] => return Ask.Query.mark what id (if what == "snooze" || what == "keep" then until' else none)
    | _ => fail "bad-request" "--mark takes WHAT=ID, as in --mark done=ID."
  let draft ← if !o.flags.contains "--draft" then pure [] else do
    let words ← match o.written, o.values.lookup "--body" with
      | some t, _ => pure t
      | none, none => fail "bad-request" "Say what the draft says: --body FILE, or --body - and its text on standard input."
      | none, some f => orElse (if f == "-" then do (← IO.getStdin).readToEnd else IO.FS.readFile f) (fail "bad-request" "The file that --body names cannot be read as text.")
    let get (k : String) := (o.values.lookup k).getD ""
    pure [Ask.Query.draft (get "--to") (get "--cc") (get "--subject") words (o.values.lookup "--reply") (o.flags.contains "--all")]
  return { why := (o.values.lookup "--why").getD "", queries := named ++ (if o.flags.contains "--list" then [.list n text] else []) ++ (if o.flags.contains "--drafts" then [.drafts] else []) ++ done ++ draft }

/-- What this Mac keeps for the assistant that asks: its credential, its id and its own key, which opens its answers. -/
structure Asker where
  credential : ByteArray
  id : String
  key : PrivateKey

def asker (s : Server) (o : Options) : Ask Asker := do
  let some name := o.as' | fail "not-allowed" "Say as which assistant: `mvault --as NAME ask`. The owner reads with `list`, `search` and `show`."
  let j ← keptFor s name
  let some key := PrivateKey.ofBytes? (← bytesField j "key") | fail "no-assistant" "Its credential cannot be read. Make it again."
  return { credential := ← bytesField j "secret", id := ← field j "id", key }

/-- Sends a request. Nothing comes back but its id: the answer is the owner's to allow. -/
def sendAsk (s : Server) (a : Asker) (r : Ask.Request) : Ask String := do
  -- a batch says what it is doing and why, before anything leaves this Mac (CLI-21)
  if let some w := r.wrong then fail (if r.queries.length > 1 && !r.described then "undescribed" else "bad-request") w
  let k ← orAsks (s.json "GET" "/api/asks/key" a.credential)
  let epoch ← field (α := Nat) k "epoch"
  let id ← (newId : IO _)
  let some sealed ← (Ask.sealRequest epoch ⟨← bytesField k "public"⟩ id r : IO _) | fail "unavailable" "The request could not be sealed."
  discard <| orAsks <| s.json "POST" "/api/asks" a.credential (Json.mkObj [("id", id), ("epoch", epoch), ("sealed", toBase64 sealed), ("queries", r.queries.length), ("described", Json.bool r.described)])
  return id
where
  orAsks (x : Ask Json) : Ask Json := do
    try x catch f => match f.code with
      | "not-allowed" => fail "not-allowed" "This assistant was not made with --ask. One that reads by itself uses `list`, `search` and `show`."
      | "too-many" => fail "too-many" "Five of its requests are waiting for the owner already. Wait for those."
      | "undescribed" => fail "undescribed" "A batch says what it is doing and why: give `why`."
      | "wait" => fail "wait" "The owner denied three of this assistant's requests within ten minutes, so the vault takes none from it for ten minutes. Do not ask again: tell the person you are working for that the owner said no."
      | "too-many-today" => fail "too-many-today" "This assistant has asked 200 times in a day, which is the most. Stop asking until tomorrow, and say so."
      | _ => throw f

/-- Waits for what became of a request, at most `patience` milliseconds: the answer, opened; or that it was denied or ran
out; or, when the owner has not decided by then, that it still waits. -/
partial def collect (s : Server) (a : Asker) (id : String) (patience : Nat) : Ask Json := do
  let end' := (← (IO.monoMsNow : IO _)) + patience
  let rec wait : Ask Json := do
    let j ← s.json "GET" s!"/api/asks/{id}" a.credential
    match ← field (α := String) j "state" with
    | "answered" =>
      let sealed ← try s.raw "GET" s!"/api/answers/{id}" a.credential catch _ => fail "gone" "The answer was kept ten minutes and is gone. Ask again."
      let some answer := Ask.openAnswer a.key id a.id sealed | fail "damaged" "The answer does not open with this assistant's key. Nothing of it is shown."
      return Json.mkObj [("ok", true), ("request", id), ("answers", (answer.getObjVal? "answers").toOption.getD (Json.arr #[]))]
    | "denied" => fail "denied" "The owner did not allow this. Do not ask for it again unless they say so."
    | "expired" => fail "timed-out" "Nobody allowed it within two minutes, so it was refused. The owner allows a request in MailVault on their phone or Mac."
    | _ =>
      if (← (IO.monoMsNow : IO _)) ≥ end' then
        return Json.mkObj [("ok", true), ("state", "waiting"), ("request", id), ("advice", "The owner has not answered yet. Ask for the result of this request again; do not send it anew.")]
      (IO.sleep 2000 : IO _)
      wait
  wait

/-- Five minutes: two to be allowed, two to be answered, and a little. -/
def ASK_PATIENCE : Nat := 5 * 60 * 1000

def askFor (s : Server) (o : Options) : Ask Json := do
  let a ← asker s o
  let r ← requestOf o
  let id ← sendAsk s a r
  tell "Waiting for the owner to allow it in MailVault…"
  collect s a id ASK_PATIENCE

/-- A request as the owner reads it: what it says, each query in words, and beside a query that names a message whose
it is and its subject, opened here (CLI-22). Those are mail's words. -/
private def requestJson (s : Server) (me : Session) (r : Ask.Request) : Ask (List (String × Json)) := do
  let abouts ← Ask.abouts s me r
  return [("why", Json.str r.why), ("queries", toJson (r.queries.map (·.inWords)))] ++ (if abouts.all (·.isEmpty) then [] else [("untrusted", Json.mkObj [("about", toJson abouts)])])

def asks (s : Server) (o : Options) : Ask Json := do
  let me ← session s o
  let ws ← (← Ask.waiting s me).mapM fun w => do
    return Json.mkObj <| [("id", Json.str w.id), ("assistant", Json.str w.name), ("at", toJson w.at')] ++ (← match w.request with
      | some r => requestJson s me r
      | none => pure [("error", Json.str "could-not-be-opened")])
  return Json.mkObj [("ok", true), ("asks", Json.arr ws.toArray)]

/-- The owner allows one request here, as the app does on a device: it is claimed, run, sealed to that assistant and sent.
Or denies it. One that does not open, or is a batch that does not say why, can only be denied. -/
def decide (s : Server) (o : Options) (id : String) (allow : Bool) : Ask Json := do
  let me ← session s o
  let some w := (← Ask.waiting s me).find? (·.id == id) | fail "unknown" "No such request is waiting. `mvault asks` lists them; one that waited two minutes is gone."
  let say (allow : Bool) := discard <| s.json "POST" "/api/asks/decide" me.credential (Json.mkObj [("id", id), ("allow", allow), ("verdict", "none")])
  if !allow then
    say false
    return Json.mkObj [("ok", true), ("denied", id)]
  let some r := w.request | do
    say false
    fail "bad-request" "This request does not open, or does not say what the vault was told it says. It was denied."
  let within ← match o.values.lookup "--within" with
    | none => pure Ask.RUN
    | some t => match t.toNat? with
      | some n => pure (min (n * 1000) Ask.RUN)
      | none => fail "bad-request" "--within takes seconds."
  -- read before it is allowed: what it names is the owner's to see first
  let words ← requestJson s me r
  say true
  Ask.fulfil s me w r (← (zone : IO _)) (← (nowMs : IO _)) (within := within)
  return Json.mkObj ([("ok", Json.bool true), ("allowed", Json.str id), ("assistant", Json.str w.name)] ++ words)

end Mvault
