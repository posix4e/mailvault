import MailVault
import Std.Sync.Mutex

/-! # What today's vault has, read for the move

It asks v1 for pages and messages, opens them with the owner's key, and hands them on through standard output. It has no
request in it that changes anything: every one is a GET of `auth`'s tier.

A line of JSON comes in for each question, with a number of its own; an answer is a line of JSON with that number, and
when it says `bytes`, as many bytes after it. Answers come as they are ready, not in order.

  {"n":1,"page":{"before":1700000000000,"id":"01…"}}   the mail older than that, newest first; without them, the newest
  {"n":2,"feed":{"since":1700000000000,"after":"01…"}} what changed since, also what left
  {"n":3,"raw":"01…"}                                  a message as it came
  {"n":4,"headers":"01…","env":"…"}                    a message whose body is not in v1: what its envelope says

`v1-reader check` says whether it can read, and `unlock` takes today's passphrase from the environment, once.

Cloudflare's sign-in is `cloudflared`'s to keep, in a folder of the import's own: the new vault may be signed in to with another
address, and the two must not take each other's place. -/

open Lean MailVault MailVault.Client

/-- Only what the move needs of a row; its envelope only when there is no more of it than that. -/
def fact (m : Json) : Json :=
  let keep := ["id", "message_id", "source", "folder", "received_at", "expires_at", "snoozed_until", "archived_at", "to_read_at", "junk_at", "junk_kind", "body_state", "size",
    "rcpts", "updated_at", "deleted"].map fun k => (k, m.getObjValD k)
  Json.mkObj (keep ++ if (m.getObjValD "body_state") == .null then [] else [("env", m.getObjValD "env")])

/-- Where `cloudflared` keeps the sign-in to today's vault, apart from any other. -/
def signInHome : IO System.FilePath := do
  return (System.FilePath.mk ((← IO.getEnv "HOME").getD "/tmp")) / "Library" / "Application Support" / "MailVault import"

def accessToken (origin : String) : IO (Option String) := do
  let out ← IO.Process.output { cmd := "cloudflared", args := #["access", "token", "-app=" ++ origin], env := #[("HOME", some (← signInHome).toString)] }
  let t := out.stdout.trimAscii.toString
  return if out.exitCode == 0 && (t.splitOn ".").length == 3 then some t else none

/-- Every request with Cloudflare's token beside it. v1 then finds its own session in the header it has for that: without a
sign-in of its own it would put it where Cloudflare looks for another kind of token. -/
def signedFetch (origin : String) : IO Http.Fetch := do
  let plain : Http.Fetch := Http.curlFetch
  unless origin.startsWith "https://" do return plain
  let some token ← accessToken origin | return plain
  return fun (r : Http.Request) => plain { r with headers := [("cf-access-token", token)] ++
    (r.headers.map fun (k, v) => if k == "Authorization" && v.startsWith "Bearer " then ("X-MailVault-Session", (v.drop 7).toString) else (k, v)) }

structure Out where
  lock : Std.Mutex Unit
  out : IO.FS.Stream

def Out.say (o : Out) (n : Nat) (more : List (String × Json)) (bytes : ByteArray := .empty) : IO Unit :=
  o.lock.atomically do
    let j := Json.mkObj ([("n", toJson n)] ++ more ++ if bytes.isEmpty then [] else [("bytes", toJson bytes.size)])
    o.out.putStr (j.compress ++ "\n")
    unless bytes.isEmpty do o.out.write bytes
    o.out.flush

def nat (j : Json) (k : String) : Option Nat := (j.getObjValAs? Nat k).toOption
def str (j : Json) (k : String) : Option String := (j.getObjValAs? String k).toOption

def answer (s : Session) (o : Out) (n : Nat) (q : Json) : IO Unit := do
  if let .ok p := q.getObjVal? "page" then
    let place := match nat p "before", str p "id" with | some b, some i => s!"&before={b}&before_id={i}" | some b, none => s!"&before={b}" | _, _ => ""
    let j ← s.vault.getJson s!"/api/recent?limit={(nat p "limit").getD 500}{place}"
    let next := j.getObjValD "next"
    o.say n [("rows", Json.arr (((j.getObjValD "messages").getArr?.toOption.getD #[]).map fact)), ("live", j.getObjValD "live"),
      ("next", if next == .null then .null else Json.mkObj [("before", next.getObjValD "before"), ("id", next.getObjValD "before_id")])]
  else if let .ok p := q.getObjVal? "feed" then
    let j ← s.vault.getJson s!"/api/sync?limit=500&since={(nat p "since").getD 0}&after={(str p "after").getD ""}&since_events={(nat p "since").getD 0}"
    let next := j.getObjValD "next"
    -- v1's calendar is in the same feed and is not moved: only the mail's own place counts
    let rows := (j.getObjValD "messages").getArr?.toOption.getD #[]
    o.say n [("rows", Json.arr (rows.map fact)), ("next", if rows.isEmpty then .null else Json.mkObj [("since", next.getObjValD "since"), ("after", next.getObjValD "after")])]
  else if let some id := str q "raw" then
    match ← s.body id .raw with
    | .bytes b => o.say n [("ok", true)] b
    | .elsewhere _ size => o.say n [("elsewhere", toJson size)]
    | _ => o.say n [("missing", true)]
  else if let some id := str q "headers" then
    match ((str q "env").bind (s.openEnvelope? id ·)).bind String.fromUTF8? |>.bind (Json.parse · |>.toOption) with
    | some e => o.say n [("envelope", e)]
    | none => o.say n [("unreadable", true)]
  else o.say n [("error", "no such question")]

partial def serve (s : Session) : IO Unit := do
  let o : Out := { lock := ← Std.Mutex.new (), out := ← IO.getStdout }
  let input ← IO.getStdin
  let rec loop : IO Unit := do
    let line ← input.getLine
    if line.isEmpty then return
    if let .ok q := Json.parse line then
      let n := (nat q "n").getD 0
      discard <| IO.asTask (prio := .dedicated) do
        try answer s o n q
        catch e =>
          let (code, text) := decodeFailure (toString e)
          -- a message that does not open is that message's own trouble; anything else is the connection's
          if (text.splitOn "did not open").length > 1 then o.say n [("unreadable", true)]
          else o.say n [("error", Json.str text), ("code", toJson code.toNat)]
    loop
  loop

/-- What else the owner made there: addresses in boxes, blocked senders, and drafts. One that does not open is counted. -/
def rest (s : Session) : IO Json := do
  let settings ← s.settings
  let mut lost := 0
  let mut blocks : Array Json := #[]
  for b in ((← s.vault.getJson "/api/blocks").getObjValD "blocks").getArr?.toOption.getD #[] do
    match do (Json.parse (← String.fromUTF8? (← s.openSealed? .block (← str b "id") (← str b "label_env")))).toOption with
    | some l => blocks := blocks.push (Json.str ((if str l "scope" == some "domain" then "@" else "") ++ (str l "value").getD ""))
    | none => lost := lost + 1
  let mut drafts : Array Json := #[]
  for d in ← Drafts.list s do
    if d.state != "draft" then continue
    match (← Drafts.read s d.id).2 with
    | some c => drafts := drafts.push (c.toJson.setObjVal! "id" (Json.str d.id))
    | none => lost := lost + 1
  return Json.mkObj [("boxes", toJson settings.boxes), ("blocks", Json.arr blocks), ("drafts", Json.arr drafts), ("lost", toJson lost)]

def main (args : List String) : IO UInt32 := do
  try
    match args with
    | [command, "--origin", origin] =>
      let fetch ← signedFetch origin
      match command with
      | "serve" => serve (← (← Vault.make (some origin) fetch).session); return 0
      | "rest" => IO.println (← rest (← (← Vault.make (some origin) fetch).session)).compress; return 0
      | "check" => discard <| (← (← Vault.make (some origin) fetch).session).vault.getJson "/api/recent?limit=1"; return 0
      | "unlock" =>
        let some pass ← IO.getEnv "MAILVAULT_PASSPHRASE" | return 2
        discard <| (← Vault.make (some origin) fetch (session := false)).unlock pass.trimAscii.toString
        return 0
      | _ => return 2
    | _ => IO.eprintln "v1-reader serve|rest|check|unlock --origin URL"; return 2
  catch e =>
    let (code, text) := decodeFailure (toString e)
    IO.eprintln s!"today's vault: {text}"
    return code
