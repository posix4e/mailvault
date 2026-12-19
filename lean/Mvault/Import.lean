import Mvault.Commands

/-! # `mvault import`: bringing the mail over from today's vault

The work is migrate/import.mjs, which runs the vault's own code on this Mac. Here the owner is asked once, and what it needs is
handed to it through a pipe: a credential that can add mail and nothing else, and the secret that makes the same message the
same one whichever way it came. Neither is ever on a command line, in a file or on the screen. -/

namespace Mvault
open Lean Vault

/-- `migrate/`, beside `lean/` in the folder this command was built in. -/
def migrateDir : IO System.FilePath := do
  let mut dir ← IO.appPath
  for _ in [0:5] do dir := dir.parent.getD dir
  return dir / "migrate"

/-- The copy that setup left in this Mac's Keychain. -/
def markSecret (origin : String) : Ask String := do
  if let some s ← (IO.getEnv "MAILVAULT_MARK_SECRET" : IO _) then return s
  let name := if origin == "https://vault.example.com" then "mailvault-v3 MARK_SECRET" else s!"{origin} MARK_SECRET"
  let out ← (IO.Process.output { cmd := "/usr/bin/security", args := #["find-generic-password", "-s", name, "-w"] } : IO _)
  let s := out.stdout.trimAscii.toString
  if out.exitCode != 0 || s.length < 32 then
    fail "no-mark-secret" s!"This Mac's Keychain has no \"{name}\". Without it the same message would be stored twice, so nothing was brought."
  return s

/-- The MailVault used until now. -/
def TODAY : String := "https://app.example.com"

/-- Signs in to today's vault: at Cloudflare in the browser, then with today's passphrase, which v1's own code turns into the
keys it keeps in this Mac's Keychain. Nothing is asked of who is signed in already. -/
def signIn (reader : System.FilePath) (source : String) (o : Options) : Ask Json := do
  let run (command : String) (pass : Option String := none) : IO UInt32 := do
    let p ← IO.Process.spawn { cmd := reader.toString, args := #[command, "--origin", source], stdout := .null, stderr := .null, env := #[("MAILVAULT_PASSPHRASE", pass)] }
    p.wait
  -- what it says when it will not: a refused passphrase is one thing, having to wait and no connection are others
  let unlock (pass : String) : IO (UInt32 × String) := do
    let out ← IO.Process.output { cmd := reader.toString, args := #["unlock", "--origin", source], env := #[("MAILVAULT_PASSPHRASE", some pass)] }
    return (out.exitCode, out.stderr.trimAscii.toString)
  let done := Json.mkObj [("ok", true), ("signedIn", Json.str source)]
  if (← (run "check" : IO _)) == 0 then return done
  let home := (System.FilePath.mk ((← (IO.getEnv "HOME" : IO _)).getD "/tmp")) / "Library" / "Application Support" / "MailVault import"
  (IO.FS.createDirAll home : IO _)
  (IO.setAccessRights home { user := { read := true, write := true, execution := true } } : IO _)
  let cloudflared (args : Array String) : IO (UInt32 × String) := do
    let out ← IO.Process.output { cmd := "cloudflared", args, env := #[("HOME", some home.toString)] }
    return (out.exitCode, out.stdout)
  if source.startsWith "https://" then
    let (code, _) ← orElse (cloudflared #["access", "token", "-app=" ++ source]) (fail "sign-in" "Install `cloudflared` first: brew install cloudflared")
    if code != 0 then
      tell "
Sign in to today's MailVault in the browser page that opens now, the way you usually do (GitHub is fine here)."
      -- the browser may remember the address the new vault was signed in to with, which today's does not know
      discard <| (IO.Process.output { cmd := "/usr/bin/open", args := #[source ++ "/cdn-cgi/access/logout"] } : IO _)
      (IO.sleep 6000 : IO _)
      tell s!"If no page opens, or you lose it, open the link that is shown here. The page is {source}'s; it waits a few minutes."
      -- what it says goes to the terminal: the link, and (--quiet) not the token
      let code ← orElse (do
        let p ← IO.Process.spawn { cmd := "cloudflared", args := #["access", "login", "--quiet", source], stdout := .null, env := #[("HOME", some home.toString)] }
        p.wait) (fail "sign-in" "The sign-in page could not be opened.")
      if code != 0 then fail "sign-in" "The sign-in in the browser was not completed. Nothing was brought."
  for i in [0:3] do
    let pass ← ask o (if i == 0 then "
The passphrase of today's MailVault, the one you have used until now (not the new one; it is not shown as you type): " else "Today's passphrase again: ")
    let mut left := 8
    while left > 0 do
      left := left - 1
      let (code, why) ← orElse (unlock pass) (fail "sign-in" "Today's vault could not be asked.")
      if code == 0 then return done
      -- after a wrong one today's vault takes none for a while, not the right one either
      if (why.splitOn "answered 429").length > 1 then
        tell "Today's vault wants a moment between tries. Waiting 20 seconds, then trying the same one again."
        (IO.sleep 20000 : IO _)
      else if (why.splitOn "rejected that passphrase").length > 1 then
        tell "Today's vault says that is not its passphrase."
        left := 0
      else fail "sign-in" s!"Today's vault could not be unlocked, and not for the passphrase: {why}"
  fail "sign-in" "Today's MailVault did not take the passphrase. Nothing was brought."

/-- What came of a request, to go on from either way. -/
private def tried (x : Ask Json) : Ask (Except Failure Json) := ExceptT.mk do return .ok (← x.run)

/-- A draft's id here, from the one it had there: brought twice it is one. -/
private def idOf (old : String) : String := hexOf ((CryptoKit.sha256 s!"draft of v1\n{old}".toUTF8).extract 0 16)

/-- Boxes, blocked senders and drafts, before the mail: so boxed mail arrives in its box (MIG-02). Brought again they are the
same; one that the owner changed or let go here since then stays as it is. Files of a draft stay behind, and it says so. -/
def bringRest (reader : System.FilePath) (source : String) (s : Server) (me : Session) : Ask (List String) := do
  let out ← orElse (IO.Process.output { cmd := reader.toString, args := #["rest", "--origin", source] }) (fail "sign-in" "Today's vault could not be read.")
  let some j := (Json.parse out.stdout).toOption | fail "signed-out" "Today's vault did not say which boxes, blocked senders and drafts there are. Open Import my mail again."
  let strs (k : String) : List String := (j.getObjValAs? (List String) k).toOption.getD []
  -- what was brought before and is gone here was let go by the owner
  let done ← field (α := List String) (← s.json "GET" "/api/prefs" me.credential) "broughtBefore"
  let mut said : List String := []
  let mut now' := done
  for a in strs "boxes" do
    unless done.contains ("box " ++ a) do
      discard <| s.json "POST" "/api/boxes" me.credential (Json.mkObj [("address", Json.str a), ("on", Json.bool true), ("mine", Json.bool true)])
      now' := ("box " ++ a) :: now'
  let mut blocked := 0
  for b in strs "blocks" do
    let mark := "block " ++ hexOf ((CryptoKit.sha256 b.toUTF8).extract 0 16)
    unless done.contains mark do
      match ← tried (s.json "POST" "/api/rulings" me.credential (Json.mkObj [("sender", Json.str b), ("what", "block")])) with
      | .ok _ => blocked := blocked + 1; now' := mark :: now'
      | .error f => if f.code == "no-connection" then throw f
  let some e := me.ring.newest | fail "damaged" "This vault has no key."
  let mut written := 0
  for d in (j.getObjValAs? (List Json) "drafts").toOption.getD [] do
    let str (k : String) : String := (d.getObjValAs? String k).toOption.getD ""
    let boxes (k : String) : String := line (((d.getObjValAs? (List Json) k).toOption.getD []).filterMap fun m => match m with
      | .str a => some { address := a }
      | m => (m.getObjValAs? String "email").toOption.map fun a => { address := a, name := (m.getObjValAs? String "name").toOption.getD "" })
    let old := str "id"
    if old.isEmpty || done.contains ("draft " ++ old) then continue
    let files := ((d.getObjValAs? (Array Json) "attachments").toOption.getD #[]).size
    let draft : Draft := { sender := { address := str "from" }, to := boxes "to", cc := boxes "cc", bcc := boxes "bcc", subject := str "subject", text := str "text", inReplyTo := str "inReplyTo"
                           references := (d.getObjValAs? (List String) "references").toOption.getD [], note := if files == 0 then "" else s!"It had {files} {if files == 1 then "file" else "files"} in the old MailVault, which did not come along. Attach them again." }
    let some sealed ← (sealDraft e.number e.key.publicKey (idOf old) draft : IO _) | continue
    match ← tried (s.json "POST" "/api/drafts" me.credential (Json.mkObj [("id", idOf old), ("was", toJson (0 : Nat)), ("epoch", e.number), ("sealed", toBase64 sealed)])) with
    | .ok _ => written := written + 1; now' := ("draft " ++ old) :: now'
    | .error f => if f.code == "no-connection" then throw f else now' := ("draft " ++ old) :: now'
  discard <| s.json "POST" "/api/prefs" me.credential (Json.mkObj [("broughtBefore", toJson now')])
  let boxed := now'.length - done.length - blocked - written
  if boxed + blocked + written > 0 then said := [s!"Brought: {boxed} boxes, {blocked} blocked senders, {written} drafts."]
  if let .ok n := j.getObjValAs? Nat "lost" then if n > 0 then said := said ++ [s!"{n} of these could not be opened in today's vault and were left there."]
  return said

def bring (s : Server) (o : Options) : Ask Json := do
  let dir ← (migrateDir : IO _)
  let reader := dir / "reader/.lake/build/bin/v1-reader"
  unless ← (reader.pathExists : IO _) do
    tell "Building what reads today's vault. This is needed once."
    let built ← (IO.Process.spawn { cmd := (dir / "build").toString, stdout := .null } : IO _)
    if (← (built.wait : IO _)) != 0 then fail "not-built" "What reads today's vault could not be built."
  let source := (o.values.lookup "--from").getD TODAY
  if o.flags.contains "--sign-in" then return ← signIn reader source o
  let given ← match o.values.lookup "--try" with
    | some n =>
      let some n := n.toNat? | fail "bad-request" "Say how many messages to try: --try 1000."
      pure [("try", toJson (max 1 n))]
    | none => do
      let me ← session s o
      let j ← bringRest reader source s me
      for l in j do tell l
      let h ← addAssistant s me "The import from the old MailVault" ["import"]
      tell "The import begins. It can be stopped with Control-C at any time, and goes on where it was when it is run again.
Keep this Mac awake and on power; the rest of MailVault can be used meanwhile."
      pure [("credential", Json.str (toBase64 h.secret)), ("secret", Json.str (← markSecret s.origin))]
  let j := Json.mkObj (given ++ [("origin", Json.str s.origin), ("from", Json.str source)])
  -- it must not sleep in the middle of it: `caffeinate` for as long as it runs
  let child ← orElse (IO.Process.spawn { cmd := "/usr/bin/caffeinate", args := #["-i", "/usr/bin/env", "node", (dir / "import.mjs").toString], stdin := .piped, stdout := .piped })
    (fail "no-node" "Node is needed for the import: install it with `brew install node`.")
  let (stdin, child) ← (child.takeStdin : IO _)
  (stdin.putStr j.compress : IO _)
  (stdin.flush : IO _)
  let said ← (child.stdout.readToEnd : IO _)
  discard <| (child.wait : IO _)
  match Json.parse said with
  | .ok j =>
    if (j.getObjValAs? Bool "ok").toOption == some true then return j
    fail ((j.getObjValAs? String "error").toOption.getD "stopped") ((j.getObjValAs? String "advice").toOption.getD "It stopped. Run the import again: it goes on where it was.")
  | .error _ => fail "stopped" "It stopped. Run the import again: it goes on where it was."

end Mvault
